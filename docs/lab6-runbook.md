# Lab 6 Runbook: NorthStar Churn Model Monitoring & Reliability

## 1. Drift Detection Plan (Task 2)

### 1.1 Drift types most likely for NorthStar

During Black Friday and the December holidays, NorthStar's promotions change how customers buy. A customer who normally makes about 2 purchases a month might make 6, so `purchase_frequency_30d` and `total_spend_90d` move away from the training baseline. This is **data drift**: the inputs no longer look like the data the model was trained on. Because the model learned that high recent purchase frequency means a loyal customer, it will score most customers as loyal that month and underestimate churn.

In January the promotions end and the opposite happens. Customers who bought heavily in December buy much less, so `purchase_frequency_30d` drops below their normal level and `days_since_last_purchase` rises. The model does not change, but its inputs do: it learned that low recent frequency means churn, so it flags many loyal customers as likely to churn. This is seasonal data drift in the other direction, and it causes false alarms instead of missed churners.

An economic downturn is the hardest case, because it causes **concept drift**. Customers keep buying at NorthStar about as often as before, so the input features look like the baseline and PSI and KS do not flag anything. But more of them are quietly shopping elsewhere and churn later. What changed is the relationship between the features and churn, not the features themselves. The real churn label only arrives after the 90-day window, so this drift is invisible to the input tests and needs a separate proxy signal (Section 1.3).

For NorthStar, **data drift** is the most likely, because holidays and promotions come every year on a calendar, which also makes it predictable. **Concept drift** is the most dangerous: it is more subtle, customers change gradually rather than all at once, and it stays hidden until the labels arrive. **Model degradation** is usually the result of both: when either kind of drift goes unhandled, recall and precision fall.

### 1.2 Statistical tests per feature

| Feature | Test | Baseline window | Threshold | Drift when |
|---|---|---|---|---|
| purchase_frequency_180d | PSI | Lab 2 feature set: 9,999 customers, feature cutoff 2026-04-01 | 0.2 | value > 0.2 |
| days_since_last_purchase | PSI | same | 0.2 | value > 0.2 |
| purchase_frequency_30d | PSI | same | 0.2 | value > 0.2 |
| avg_order_value | KS | same | 0.05 | p-value < 0.05 |
| total_spend_90d | KS | same | 0.05 | p-value < 0.05 |

The comparison window is the endpoint's captured inference data, at least 500 distinct records per run. This table matches `DRIFT_PLAN` in `monitoring/evidently_drift.py`.

PSI is used on `purchase_frequency_180d`, `days_since_last_purchase` and `purchase_frequency_30d` because they are the model's top three features by gain in Lab 3, so drift there moves predictions the most. KS is used on `avg_order_value` and `total_spend_90d` as a second, more sensitive check, because promotions move spend features first and they give an early warning. `category_diversity_score` was not monitored because it was one of the model's weakest features. The drift job reads the **champion** variant's capture: it gets 90% of the traffic (722 distinct records after dropping the split-check duplicates), while canary had about 80, below the 500-record minimum.

**First run** (`nsc-evidently-1795824631`, 722 records): PSI 0.010-0.015 on the three PSI features, KS p-values 0.17 (`avg_order_value`) and 0.86 (`total_spend_90d`), 0 violations total. That is expected, because the traffic was the training customers themselves.

### 1.3 Concept drift detection (before the 90-day label exists)

NorthStar uses two proxy signals. **(A) Score distribution shift:** the weekly share of customers scored at or above 0.5 (`ChurnAlertVolume`) and the mean score, compared with the previous weeks. Lag: about 1 week, since churn is scored weekly. It is fast and catches shifts in the combination of features that per-feature PSI can miss. But a fixed model gives the same score to the same inputs, so it cannot see pure concept drift on its own. **(B) Early partial label:** of the customers the model scored as low risk, the share who make no purchase in the 30 days after scoring. Lag: 30 days, a third of the full 90-day label. This is the signal that actually catches concept drift, because it compares predictions with real behavior. If it rises while PSI stays below 0.2, the inputs look normal but their meaning has changed. C (retention-offer response) was not chosen because it depends on which offers were sent, so it measures the campaign as much as the model.

## 2. SLO Design (Task 4)

| SLO | Target | SLI (Good Events / Total Events) | Error Budget | Deployment Freeze Trigger |
|---|---|---|---|---|
| Availability | 99.5% | Successful predictions / total requests | 0.5% = **216 min/month** (about 3.6 h), or about **45,500 failed predictions/month** out of about 9.1M (2.1M customers x about 4.3 weekly scorings) | More than **50% of the monthly budget (108 min)** used in the month, or any single outage longer than **30 min** |
| Latency (p95) | < 20 ms (ModelLatency <= 20000) | Requests completing < 20 ms / total requests | 5% of requests may exceed 20 ms = about **455,000 requests/month** | More than **5%** of requests over 20 ms in the trailing **7 days**, or **2 deploys in a row** each keeping p95 above 20 ms for more than 15 min |
| Prediction Quality | Recall@10% >= 0.25 on weekly sample | Weekly sample passing threshold / total weekly samples | **1 failing weekly sample per quarter** (1 of about 13 weeks, about 92%) | **1 failing weekly sample** in the quarter (budget spent): only rollback or retraining deploys allowed |
| Fairness | Recall gap across loyalty tiers <= 10pp | Weeks within fairness threshold / total weeks | **1 week above 10 pp per quarter** (1 of about 13 weeks) | **Any week** with the gap above 10 pp (budget spent): only fairness fixes allowed. **Active now** (see below) |

Prediction quality and fairness use a strict budget of one bad week per quarter, so a problem is caught as early as possible. The 50% availability trigger stops deploys before the budget reaches zero, so there is room left for a real incident. The latency SLO (20 ms) is different from the latency alert (200 ms): measured steady-state p95 is about 4.1 ms (`docs/lab6-monitoring-output.txt`, section 8), and the first calls after a deploy are about 6x slower, so deploys themselves spend latency budget.

**Fairness at launch.** The current model (v13) breaches the fairness SLO at launch: the CI build measured a 28.1 pp recall@10% gap between Bronze (43.5%) and Gold (15.4%). With a budget of one bad week per quarter, the budget is spent at launch, so the fairness freeze is active: no new feature or model deploys except a fairness fix, such as a separate alert threshold per loyalty tier or more weight on Gold customers in training.

## 3. Runbooks (Task 5)

## Runbook: Data Drift on days_since_last_purchase (PSI > 0.2)

### Detection
- **Alert:** `northstar-churn-drift` (CloudWatch alarm on `NorthStar/ChurnModel` `DriftDetected` >= 1, Maximum over 5 min), which notifies through the composite `northstar-drift-notify` as **P3** (Slack + ticket). The composite suppresses it while `northstar-retraining-window` is in ALARM. `DriftDetected` is set to 1 by `monitoring/publish_metrics.py` when the Evidently job reports PSI > 0.2 on `days_since_last_purchase` (or on any feature in `DRIFT_PLAN`).
- **Secondary signals:** the PSI value and `drifted: true` for `days_since_last_purchase` in `drift_violations.json`; the other top features (`purchase_frequency_30d`, `purchase_frequency_180d`) drifting in the same run; `ChurnAlertVolume` moving away from its normal level on the NorthStar-AI-Platform dashboard.

### Triage (< 5 minutes)
- **Step 1:** Open `drift_violations.json` for the run (`s3://<bucket>/monitoring/reports/<job>/`). Confirm `captured_records` >= 500 and `underpowered_window` is false; a small window can show drift that is not there.
- **Step 2:** Check which features drifted and by how much, and compare the date with the calendar (holiday promotions, a catalog refresh).
- **Step 3:** Check the pipeline layer on the dashboard and `aws glue get-job-runs` for both Glue jobs. A failed or stale feature job can look like drift, because the inputs stop matching the baseline.

### Containment Options
- **Option A: Fall back to the recency rule (graceful degradation).** Stop using model scores for retention targeting, and send offers to the customers with the longest time since their last purchase (the Lab 3 recency baseline, AUC 0.72). The system keeps working, just less precisely. Choose it when PSI is well above 0.2, or more than one monitored feature has drifted, and the cause is not known yet, so the model's scores cannot be trusted.
- **Option B: Keep the model and watch closely.** Keep serving model scores, run the drift job daily instead of weekly, and compare the drift with the calendar (holiday promotions, a catalog refresh). Choose it when the drift is small or matches a known seasonal event; if it does not settle within one week, retrain on recent data and promote through the CI gates and a canary.

### Escalation
- **Trigger for escalating beyond on-call:** any one of: drift on 2 or 3 of the top-3 features in the same run; drift still present after 2 runs in a row; or `ChurnAlertVolume` moving more than 30% from normal at the same time.
- **Who is paged:** ML engineering team lead (model owner).
- **SLA for response:** 4 business hours.

### Resolution Verification
- The next drift job reports PSI below 0.2 on `days_since_last_purchase` (and no other violations), with `captured_records` >= 500.
- `DriftDetected` is published as 0, and `northstar-churn-drift` and `northstar-drift-notify` return to **OK** in CloudWatch.
- `ChurnAlertVolume` is back above the `northstar-churn-alert-volume-drop` threshold (195), with that alarm in OK.

### Post-Incident Actions
- **Within 24 hours:** log the incident (which features drifted, PSI values, the likely cause, the containment chosen, and the fix) in the team's drift log, so the next on-call engineer can see what happened and reuse the fix.
- **Postmortem required:** yes, when the incident was escalated to the team lead, or the recency fallback ran for more than 3 days. A known seasonal drift that settles under Option B needs only the log entry.

## Runbook: Inference Latency Spike (p95 > 500 ms for > 5 minutes)

### Detection
- **Alert:** `northstar-churn-latency-p95-critical`: `AWS/SageMaker` `ModelLatency` p95 on the champion variant above **500000 microseconds (500 ms)** for 5 one-minute periods. **P2** (on-call engineer paged). Normal steady-state p95 is about 4,100 microseconds (`docs/lab6-monitoring-output.txt`, section 8).
- **Secondary signals:** `northstar-churn-latency-p95-warn` (p95 above 200000 for 15 min, P4) also in ALARM; `northstar-churn-CPU-high` in ALARM (load problem); `northstar-churn-endpoint-5xx-errors` firing (requests now failing, not just slow); the Application widget on the NorthStar-AI-Platform dashboard showing p50/p95/p99 rising together.

### Triage (< 5 minutes)
- **Step 1:** On the dashboard, compare `ModelLatency` for the champion and canary variants. If only the canary is slow, a bad deploy is the likely cause.
- **Step 2:** Check whether a deploy happened just before the spike (`aws sagemaker describe-endpoint --endpoint-name northstar-churn-prod`: config name and LastModifiedTime). The ~24,000 microsecond cold start after a deploy lasts about a minute and cannot hold for 5 periods, so a sustained spike is a real problem.
- **Step 3:** Check CPU and memory (Infrastructure widget) and the invocation count. High CPU on both variants points to load; normal CPU with high latency points to the model or the container.

### Containment Options
- **Option A: Roll back to the champion.** Set the canary variant's weight to 0 so all traffic goes to the champion (the Lab 5 rollback, about 90 s). Choose it first when the spike started after a deploy or only the canary variant is slow.
- **Option B: Serve last week's scores (graceful degradation).** If both variants are slow, or the rollback does not bring p95 back down, the retention system stops calling the endpoint live and uses the last saved weekly scores. Churn is scored weekly, so week-old scores are still usable while the endpoint is fixed.

### Escalation
- **Trigger for escalating beyond on-call:** either one: `northstar-churn-endpoint-5xx-errors` fires (P1, requests are failing), or p95 is still above 500 ms 30 minutes after the rollback.
- **Who is paged:** ML platform lead or senior SRE.
- **SLA for response:** 30 minutes.

### Resolution Verification
- `ModelLatency` p95 on the champion is back below 200000 microseconds (200 ms), and close to the normal ~4,100, for at least 15 minutes.
- `northstar-churn-latency-p95-critical` and `northstar-churn-latency-p95-warn` are both back in **OK**, and `northstar-churn-endpoint-5xx-errors` stays in OK.
- If Option B was used, live calls are switched back on and p95 stays normal under live traffic.

### Post-Incident Actions
- **Within 24 hours:** log the incident (start and end time, peak p95, which variant was slow, the cause, and whether the rollback or the saved-scores fallback was used), and if a deploy caused it, block that model package from being promoted again until the cause is fixed.
- **Postmortem required:** yes, when the incident was escalated (5XX errors fired, or p95 stayed above 500 ms 30 minutes after the rollback), or the saved-scores fallback was used. A spike fixed by the rollback alone needs only the log entry.
