terraform {
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
}

provider "aws" {
  region = "us-east-1"
}

variable "endpoint_name" {
  default = "northstar-churn-prod"
}

# ── Escalation: one SNS topic per tier ─────────────────────────────
# Each topic = a mailing list. In production: P1 -> PagerDuty (on-call + manager),
# P2 -> PagerDuty (on-call), P3 -> Slack + Jira, P4 -> Jira only.
resource "aws_sns_topic" "tier" {
  for_each = toset(["p1", "p2", "p3", "p4"])
  name     = "northstar-alerts-${each.key}"
}

# ── #1 P4: latency early warning ───────────────────────────────────
resource "aws_cloudwatch_metric_alarm" "latency_p95_warn" {
  alarm_name          = "northstar-churn-latency-p95-warn"
  alarm_description   = "P4: p95 ModelLatency above 200 ms (200000 microseconds) for 15 min"
  namespace           = "AWS/SageMaker"
  metric_name         = "ModelLatency"
  extended_statistic  = "p95"
  period              = 300
  evaluation_periods  = 3
  threshold           = 200000
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = { EndpointName = var.endpoint_name, VariantName = "champion" }
  alarm_actions       = [aws_sns_topic.tier["p4"].arn]
}

# ── #2 P2: latency critical (runbook B) ────────────────────────────
resource "aws_cloudwatch_metric_alarm" "latency_p95_critical" {
  alarm_name          = "northstar-churn-latency-p95-critical"
  alarm_description   = "P2: p95 ModelLatency above 500 ms (500000 microseconds) for 5 min"
  namespace           = "AWS/SageMaker"
  metric_name         = "ModelLatency"
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 5
  threshold           = 500000 # microseconds!
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = { EndpointName = var.endpoint_name, VariantName = "champion" }
  alarm_actions       = [aws_sns_topic.tier["p2"].arn]
}

resource "aws_cloudwatch_metric_alarm" "endpoint_5xx_errors" {
  alarm_name          = "northstar-churn-endpoint-5xx-errors"
  alarm_description   = "P1: server crashing with 5xx errors"
  namespace           = "AWS/SageMaker"
  metric_name         = "Invocation5XXErrors"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = { EndpointName = var.endpoint_name, VariantName = "champion" }
  alarm_actions       = [aws_sns_topic.tier["p1"].arn]
}

resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "northstar-churn-CPU-high"
  alarm_description   = "P2: CPUUtilization avg > 80 (per-core sum, 0-200 on 2 vCPU, so 40% of the box) for 15 min"
  namespace           = "/aws/sagemaker/Endpoints"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = { EndpointName = var.endpoint_name, VariantName = "champion" }
  alarm_actions       = [aws_sns_topic.tier["p2"].arn]
}

# ── #5 P3: drift — NO alarm_actions here; the composite below notifies ──
# namespace NorthStar/ChurnModel, metric DriftDetected, Maximum, >= 1
resource "aws_cloudwatch_metric_alarm" "drift" {
  alarm_name          = "northstar-churn-drift"
  alarm_description   = "P3: drift detected"
  namespace           = "NorthStar/ChurnModel"
  metric_name         = "DriftDetected"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = { EndpointName = var.endpoint_name }
}

# ── #6 P2: churn alert volume drop ─────────────────────────────────
# namespace NorthStar/ChurnModel, metric ChurnAlertVolume, LessThanThreshold.
# A static threshold here (e.g. 70% of the volume you observe today); the
# production "vs 7-day average" rule goes in ALERTS.md (TA, Discord Nov 24).
resource "aws_cloudwatch_metric_alarm" "alarm_volume_drop" {
  alarm_name          = "northstar-churn-alert-volume-drop"
  alarm_description   = "P2: ChurnAlertVolume below 195 (70 percent of the 278 observed at launch); production rule is vs 7-day avg, see ALERTS.md"
  namespace           = "NorthStar/ChurnModel"
  metric_name         = "ChurnAlertVolume"
  statistic           = "Maximum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 195
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = { EndpointName = var.endpoint_name }
  alarm_actions       = [aws_sns_topic.tier["p2"].arn]
}

# ── #7 P3: Glue job failed (EventBridge, not a metric alarm) ───────
resource "aws_cloudwatch_event_rule" "glue_failed" {
  name        = "northstar-glue-job-failed"
  description = "P3: a NorthStar Glue job ended FAILED, ERROR or TIMEOUT"
  event_pattern = jsonencode({
    source        = ["aws.glue"]
    "detail-type" = ["Glue Job State Change"]
    detail = {
      jobName = ["northstar-dev-transform", "northstar-dev-feature-engineer"]
      state   = ["FAILED", "ERROR", "TIMEOUT"]
    }
  })
}

resource "aws_cloudwatch_event_target" "glue_failed_p3" {
  rule = aws_cloudwatch_event_rule.glue_failed.name
  arn  = aws_sns_topic.tier["p3"].arn
}

# EventBridge needs permission to post to the P3 topic
resource "aws_sns_topic_policy" "p3_allow_events" {
  arn = aws_sns_topic.tier["p3"].arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "events.amazonaws.com" }
      Action    = "sns:Publish"
      Resource  = aws_sns_topic.tier["p3"].arn
    }]
  })
}

# ── Suppression rule: mute drift alerts during scheduled retraining ──
# The retraining pipeline publishes RetrainingInProgress=1 while it runs.
resource "aws_cloudwatch_metric_alarm" "retraining_window" {
  alarm_name          = "northstar-retraining-window"
  alarm_description   = "Not a page. In ALARM while retraining runs; used only to suppress drift alerts"
  namespace           = "NorthStar/ChurnModel"
  metric_name         = "RetrainingInProgress"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_composite_alarm" "drift_notify" {
  alarm_name        = "northstar-drift-notify"
  alarm_description = "P3: drift detected, suppressed while retraining runs"
  alarm_rule        = "ALARM(${aws_cloudwatch_metric_alarm.drift.alarm_name})"
  alarm_actions     = [aws_sns_topic.tier["p3"].arn]

  actions_suppressor {
    alarm            = aws_cloudwatch_metric_alarm.retraining_window.alarm_name
    extension_period = 600 # stay quiet 10 more minutes after retraining ends
    wait_period      = 120
  }
}


# Latency > 200 ms	P3	✅ Fine. Slow but working
# 2	Latency > 500 ms, 5 min	P4	⚠️ Backwards. It's the same problem as #1, but 2.5× worse and sustained. Worse can't be quieter than #1. It's also the trigger for runbook B. Should be P2
# 3	Endpoint errors	P1	✅
# 4	CPU high	P2	✅ Defensible: high CPU usually comes before latency and errors. (P3 also works if you argue "CPU alone doesn't hurt customers")
# 5	Drift	P2 or P3	Pick one. Your own reasoning says P3: worth an engineer, not worth 3 AM. Churn is scored weekly, so a few hours' delay costs nothing. And the handout's suppression example mutes "P3 model drift alerts"
# 6	Alert volume drop	P2	✅ Good catch: a sudden drop often means something upstream broke silently (bad features, empty pipeline)
# 7	Glue failed	P3	✅ Matches the handout