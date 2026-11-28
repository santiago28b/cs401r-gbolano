# NorthStar Churn Model: Alert Architecture (Lab 6 Task 3)

The alarms are defined in Terraform in `monitoring/alerts/main.tf` (a separate Terraform root, applied while the endpoint was live and destroyed before teardown). Their live thresholds and states are recorded in `docs/lab6-monitoring-output.txt`, section 10. Every alarm name contains `northstar`.

## Alerts and severity tiers

| # | Alert (AWS name) | Layer | Signal and threshold | Tier | Why this tier |
|---|---|---|---|---|---|
| 1 | `northstar-churn-endpoint-5xx-errors` | Application | `AWS/SageMaker` `Invocation5XXErrors` Sum > 0 for 2 x 1 min | **P1** | Predictions are failing right now, so no customer gets scored |
| 2 | `northstar-churn-latency-p95-critical` | Application | `ModelLatency` p95 > **500000 microseconds (500 ms)** for 5 x 1 min | **P2** | The same problem as #4 but much worse and sustained; requests may start timing out. Triggers Runbook B |
| 3 | `northstar-churn-CPU-high` | Infrastructure | `/aws/sagemaker/Endpoints` `CPUUtilization` Average > 80 for 3 x 5 min | **P2** | High CPU usually comes before latency and errors, so it is worth an engineer soon |
| 4 | `northstar-churn-alert-volume-drop` | Business | `NorthStar/ChurnModel` `ChurnAlertVolume` < 195 (1 h) | **P2** | A sudden drop often means something upstream broke silently (bad features, an empty pipeline) |
| 5 | `northstar-drift-notify` (composite over `northstar-churn-drift`) | Model | `NorthStar/ChurnModel` `DriftDetected` >= 1 | **P3** | Worth an engineer, but not at 3 AM: churn is scored weekly, so a few hours' delay costs nothing. Triggers Runbook A |
| 6 | `northstar-glue-job-failed` (EventBridge rule) | Pipeline | Glue Job State Change to FAILED, ERROR or TIMEOUT for either NorthStar Glue job | **P3** | The handout's pipeline rule (any failure, P3); features go stale but the endpoint keeps serving |
| 7 | `northstar-churn-latency-p95-warn` | Application | `ModelLatency` p95 > **200000 microseconds (200 ms)** for 3 x 5 min | **P4** | Slow but working; an early-warning ticket, because #2 is the one that pages |

The Glue alert uses the job's state-change event, not the task metrics, because a Glue run that dies in the driver (for example on an S3 AccessDenied) reports `numFailedTasks = 0`.

### Threshold notes
- **ModelLatency is in microseconds.** 200 ms = 200000 and 500 ms = 500000. Normal steady-state p95 is about 4,100 microseconds.
- **CPU reading of "80%":** `CPUUtilization` is the sum across vCPUs, so on the 2-vCPU ml.t2.medium the range is 0-200. A threshold of 80 fires at **40% of the whole machine**, a conservative early warning. It is evaluated over 3 five-minute periods because the first datapoint after a deploy is not a real measurement.
- **No alarm uses a single evaluation period on latency or CPU,** so the ~24,000 microsecond cold start after a deploy cannot trip them.
- **Alert volume (#4):** the lab uses a static threshold of 195, 70% of the 278 alerts observed at launch. In production the rule is a drop of more than 30% against the 7-day average of daily `ChurnAlertVolume` (for example CloudWatch metric math over a 7-day window, or the publisher computing the 7-day average and publishing the ratio as its own metric).

## Escalation per tier

Each tier has its own SNS topic (`northstar-alerts-p1` ... `northstar-alerts-p4`), and every alarm sends to its tier's topic. In production each topic is subscribed to the matching destination:

| Tier | Escalation action | Topic |
|---|---|---|
| **P1** | Wake the on-call engineer and page the manager | `northstar-alerts-p1` |
| **P2** | Page the on-call engineer | `northstar-alerts-p2` |
| **P3** | Slack message to the ML team channel + ticket | `northstar-alerts-p3` |
| **P4** | Ticket only | `northstar-alerts-p4` |

## Suppression rule

**Condition:** a scheduled retraining run is in progress. The retraining pipeline publishes `NorthStar/ChurnModel` `RetrainingInProgress = 1` while it runs, which puts `northstar-retraining-window` into ALARM.

**Alerts suppressed:** the P3 model drift alert. `northstar-churn-drift` has no actions of its own; it notifies only through the composite alarm `northstar-drift-notify`, whose `actions_suppressor` is `northstar-retraining-window`. While retraining runs, plus 10 minutes after (`extension_period = 600`), drift does not notify anyone.

**Why:** retraining re-runs the Glue jobs and refreshes the features, so drift fires on purpose during that window. Paging for an expected change is an alert storm that trains people to ignore the drift alert.

## Observer role vs execution role

The drift job runs as `northstar-dev-ModelMonitorExecution`, not `northstar-dev-ModelMonitor`. The ModelMonitor role is an **observer**: read-only, with no S3 write and no ECR pull, for people and automation that watch the platform. The execution role is the identity of the job itself: it pulls the container and writes reports, but only under `monitoring/`, so a drift job can never overwrite the raw, feature or model data it is judging. The alerts above are what the observers watch.
