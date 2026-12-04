# Lab 7: Metrics, Economics & Business Value

NorthStar AI platform, Labs 1-6. Second system: **Track B, offer generation (RAG)**, built and run in Lab 3 (Claude Haiku 4.5 + Titan V2 embeddings + FAISS, `rag/`). Not deployed behind an endpoint; it ran from my laptop against Bedrock.

Model numbers come from my own Lab 4 champion (registry v7, `docs/lab4-model-package-v7-champion.json`): AUC 0.7854, recency baseline 0.7208, Precision@10% 0.7167, Recall@10% 0.3258. RAG numbers come from my Lab 3 RAGAS run (`docs/lab3-evaluation-report.md`): faithfulness 0.562, answer relevancy 0.374, context recall 0.571.

## 1. Metric Pyramid

Owners are named roles from the NorthStar stakeholder table. Each decision is a threshold and the action taken when it is crossed.

### 1a. Churn prediction

| Layer | Metric | Calculation | Owner | Frequency | Decision it informs |
|---|---|---|---|---|---|
| Model / System | Recall@10% | churners in the top 10% of scores / all churners, on the 90-day label of the latest scored cohort (v7: 0.3258) | James Wu (VP of Technology) | weekly, every scoring run | If it drops under 0.25 (the Lab 4 promotion gate), block the new model and keep the current one. |
| Model / System | p95 inference latency | CloudWatch `ModelLatency` p95, microseconds (measured ~4,100 us) | James Wu (VP of Technology) | daily | If p95 goes over 20 ms (20,000 us, the Lab 6 SLO), roll back to the previous model (Lab 6 runbook, option A). |
| Model Output | Weekly alert volume | count of customers above the top-10% score cutoff per scoring run (~210,000 at 2.1M customers) | David Park (VP of Marketing) | weekly | If it changes more than 20% up or down in one week, hold that week's offers and check what is going on with the ML engineer: a broken model or data, or a real seasonal change like the holidays. |
| Model Output | Score distribution shift | PSI of this run's score distribution vs the training baseline (Lab 6 drift job) | James Wu (VP of Technology) | weekly | If PSI goes over 0.2, check whether it is data drift or concept drift, then retrain and keep monitoring. |
| User Experience | Offer acceptance rate | redeemed retention offers / offers sent to flagged customers, per campaign | David Park (VP of Marketing) | weekly, per campaign | If it falls below 6% (today's generic-discount rate), marketing changes the offer. The model is not retrained for this: it still finds the right customers, the offer is what is not working. |
| User Experience | Campaign reach rate | flagged customers actually contacted (email/app delivered) / flagged customers | David Park (VP of Marketing) | weekly | If fewer than 90% of flagged customers get the offer, find out why. Bounced or wrong contact info: try another channel (app, SMS). Opted out: do not contact them on any channel (privacy rule). |
| Business Outcome | 90-day retention rate of contacted customers | contacted customers still active 90 days after contact / contacted customers | Maya Chen (Chief Data Officer) | monthly, once each cohort reaches 90 days | If contacted customers do not stay at a higher rate than the holdout group, rethink the offers with the marketing team. |
| Business Outcome | Prevented churn revenue | (holdout churn rate - treated churn rate) x treated customers x $340 LTV | Robert Hess (CFO) | quarterly | If prevented churn revenue is less than what the platform costs, the CFO scales back or pauses the retention program because it is not paying for itself. |

**Causal links (churn)**

| Link | Label | Why / validating experiment |
|---|---|---|
| Recall@10% -> weekly alert volume | Assumed | Recall was measured on 3,000 past test customers whose 90-day outcome is known; the weekly flags come from live customers whose outcome we don't know yet. Different customers, different window. **Experiment:** score the live customer base each week, wait 90 days, and check how many of the customers who actually left were in the flagged top 10%. |
| Weekly alert volume -> offer acceptance | Assumed | No offer has been sent yet and no pipeline records who redeems. **Experiment:** send the offers to the flagged customers and log every redemption against the customer ID and the week they were flagged. |
| Offer acceptance -> 90-day retention | Assumed | We never compared customers who got the offer with customers who didn't; someone who uses a discount may have stayed anyway. **Experiment:** the randomized holdout from Section 3: flagged customers are randomly split into offer vs no new offer, and after 90 days we compare how many stayed in each group. |

Rule used: a link is Validated only if both metrics are measured on the same customers, over the same window, by a pipeline that already exists. Nothing has been sent to real customers yet, so every link is still Assumed.

### 1b. Offer generation (Track B)

| Layer | Metric | Calculation | Owner | Frequency | Decision it informs |
|---|---|---|---|---|---|
| Model / System | Faithfulness (RAGAS) | share of offer claims supported by the retrieved policy chunks, Bedrock judge (Lab 3: 0.562) | James Wu (VP of Technology) | weekly, on a fixed test set | If a new prompt or version scores under 0.8, don't release it and keep the old one. If the live version falls under 0.8, fall back to the generic offer until it is fixed. |
| Model / System | End-to-end latency p95 | time from request to generated offer, vs the case's 2 s real-time limit | James Wu (VP of Technology) | daily | If p95 goes over 2 s, check whether something is wrong (like a traffic spike) and add more servers. We don't switch to the generic offer just because it is slow. |
| Model Output | Policy-error rate | share of a weekly sample of offers with a wrong tier benefit or price threshold (human review) | David Park (VP of Marketing) | weekly, sample of 200 offers | If more than 1% of sampled offers have a wrong benefit or price, stop sending AI offers until it is fixed, because it may be an AI error and not just the policy docs. |
| Model Output | Cost per offer | Bedrock tokens x rate per offer (model in Section 2: ~$0.0039) | Robert Hess (CFO) | monthly | If cost per offer goes over $0.01, switch to a cheaper model. |
| User Experience | Offer redemption rate | redeemed / sent (case baseline 6%, target 12%) | David Park (VP of Marketing) | weekly | If redemption is under 6% (no better than the generic offer), go back to the generic offer and redesign. |
| User Experience | Offer open/click-through rate | opened or clicked / delivered | David Park (VP of Marketing) | weekly | If it is lower than the generic offer's open rate, marketing tests new subject lines. |
| Business Outcome | Incremental revenue per offer sent | (revenue of treated - revenue of generic-offer control) / offers sent, over 90 days | Robert Hess (CFO) | monthly, once each cohort reaches 90 days | If it is $0 or less, stop AI offers and review the budget with the CFO, because it is not earning its cost. |
| Business Outcome | Discount margin given away | discount $ on redeemed offers / revenue of redeemed orders (case goal: no deep discounts for high-LTV customers) | Robert Hess (CFO) | monthly | If it goes above 20% (deeper than the old generic discount), cap discounts, especially for high-value customers. |

**Causal links (offer generation)**

| Link | Label | Why / validating experiment |
|---|---|---|
| Faithfulness -> policy-error rate | Assumed | The judge score and the policy errors were never measured on the same offers by a pipeline. In Lab 3 the judge gave 0.88 to an offer that tied a 60-day window to the wrong categories, so a high score does not prove the offer is correct. **Experiment:** score the same weekly sample of 200 offers with the AI judge and with a human reviewer, and check how well the two agree. |
| Policy-error rate -> redemption rate | Assumed | No AI offer has been sent to a real customer. **Experiment:** A/B test: randomly send flagged customers either the AI offer or the generic offer and compare redemption. |
| Redemption rate -> incremental revenue per offer | Assumed | Redeeming an offer does not prove extra revenue; some customers would have bought anyway. **Experiment:** the same A/B test, comparing revenue per customer between the two groups after 90 days. |

## 2. Unit Economics

**Usage source:** my own AWS Cost Explorer (`UsageQuantity`, Sep-Nov 2026, saved in `docs/lab7-cost-explorer-usage.json`) plus my Lab 6 Glue run times (`docs/lab6-monitoring-output.txt`, section 7). Cost Explorer shows $0.00 billed for the whole build (free tier and credits), so every dollar below is **usage x published rate**, never the invoice. All rows are in `docs/lab7-cost-model.csv`.

### 2a. Rate card

Pulled **2026-12-03 17:41 MT** with `scripts/lab7_rate_card.py` (full output in `docs/lab7-rate-card.txt`). Every call uses `--region us-east-1` (the pricing endpoint) and a `regionCode=us-east-1` filter (what is being priced).

| Resource | Command (filters) | usagetype | Description field (verbatim) | Rate |
|---|---|---|---|---|
| SageMaker Hosting ml.m5.large | `aws pricing get-products --service-code AmazonSageMaker --region us-east-1 --filters ...regionCode=us-east-1 ...instanceName=ml.m5.large` | USE1-Host:ml.m5.large | $0.115 per Hosting ml.m5.large hour in US East (N. Virginia) | $0.115/hr |
| SageMaker Hosting ml.t2.medium | same, `instanceName=ml.t2.medium` | USE1-Host:ml.t2.medium | $0.056 per Hosting ml.t2.medium hour in US East (N. Virginia) | $0.056/hr |
| SageMaker Processing ml.t3.medium | same, `instanceName=ml.t3.medium` | USE1-Processing:ml.t3.medium | $0.05 per Processing ml.t3.medium hour in US East (N. Virginia) | $0.05/hr |
| SageMaker Training ml.g5.4xlarge | same, `instanceName=ml.g5.4xlarge` | USE1-Train:ml.g5.4xlarge | $2.030 per Training ml.g5.4xlarge hour in US East (N. Virginia) | $2.03/hr |
| Glue ETL | `aws pricing get-products --service-code AWSGlue --region us-east-1 --filters ...regionCode=us-east-1` | USE1-ETL-DPU-Hour | $0.44 per Data Processing Unit-Hour for AWS Glue ETL job | $0.44/DPU-hr |
| Glue crawler | same | USE1-Crawler-DPU-Hour | $0.44 per Data Processing Unit-Hour for AWS Glue crawler | $0.44/DPU-hr |
| CloudWatch custom metric | `aws pricing get-products --service-code AmazonCloudWatch --region us-east-1 --filters ...regionCode=us-east-1` | CW:MetricMonitorUsage | $0.30 per metric-month for the first 10,000 metrics - US East (Northern Virginia) | $0.30/metric-month |
| CloudWatch alarm | same | CW:AlarmMonitorUsage | $0.10 per alarm metric month (standard resolution) - US East (Northern Virginia) | $0.10/alarm-month |
| S3 Standard storage | `aws pricing get-products --service-code AmazonS3 --region us-east-1 --filters ...regionCode=us-east-1` | TimedStorage-ByteHrs | $0.023 per GB - first 50 TB / month of storage used | $0.023/GB-month |

The tier trap: the API returns four `CW:MetricMonitorUsage` tiers. The $0.02 one says "for over 1,000,000 metrics". NorthStar publishes about 30, so the rate is the **$0.30** first-10,000 tier.

Not from the Price List API (stated as assumptions, read 2026-12-03):
- **Bedrock** (pricing page): Claude Haiku 4.5 through the `us.` geo profile **$1.10 / 1M input, $5.50 / 1M output** (global $1/$5 + 10% geo premium); Titan Text Embeddings V2 **$0.02 / 1M tokens**. The Price List API has no output-token prices for Claude, and an input-only model would understate the LLM cost by about half.
- **CodeBuild** general1.medium $0.01/build-minute (pricing page; the API query returned no rows).
- **NAT gateway** $0.045/hr (VPC pricing page).
- **Feature Store** writes $1.25 / 1M, reads $0.25 / 1M, online storage $0.45/GB-month (handout rate card, verified 2026-08-01).

### 2b. Cost per 1,000 predictions (churn)

Scale: 2.1M customers scored daily = 2,100,000 x 30.42 days = **63,875,000 predictions/month**.

| Component | Arithmetic | $/month | $ per 1,000 |
|---|---|---|---|
| Inference compute (Lab 5-6 architecture: real-time endpoint, champion + canary) | 2 x ml.m5.large x 730 hr x $0.115 | $167.90 | $0.00263 |
| Amortized training | 2 runs/month x ~1 hr spot ml.g5.4xlarge (priced at the $2.03 on-demand rate) + 8 CodeBuild min x $0.01 | $4.14 | $0.00006 |
| Feature Store online reads | 63.875M reads x $0.25 / 1M | $15.97 | $0.00025 |
| Data pipeline allocated to churn | 50% of (Glue ETL $431.88 + crawler $0.34) | $216.11 | $0.00338 |
| **Total** | $404.12 / 63,875 thousand | **$404.12** | **$0.006 per 1,000** ($0.00633) |

**Pipeline scale factor.** NorthStar sells ~$3.2B/year. 72% in stores at $87 average order value = 26.5M orders, 28% online at $112 = 8.0M orders, so **34.5M transactions/year**. My lab pipeline processed 163,255 raw rows, so the scale factor is 34.5M / 163,255 = **211x** (each daily run reprocesses a trailing 12-month window). Measured pass: transform 106-109 s + feature engineer 166 s on 2 DPU = **544-550 DPU-seconds**. At 211x that is 32.3 DPU-hr per run, x 30.42 runs = 981.5 DPU-hr x $0.44 = $431.88/month. Scaling linearly is conservative: Glue has fixed startup overhead that does not grow with rows.

**Glue noise.** The reference measured 380-502 DPU-s for the same pass; mine was 544-550. At 380 DPU-s the pipeline share drops to $149.36 and the total to **$0.0053 per 1,000**. The answer moves 16% across the range, but it stays around half a cent per 1,000 either way, so the conclusion does not depend on the noisy input.

**Allocation.** The feature pipeline feeds two models: churn and offer generation (offers read the same customer profile). The service agent does not use it. So churn carries 50%.

**Near-zero component: training.** Training runs about once a month as a ~1 hour spot job inside the Lab 4 pipeline, which is about $4 a month, so per prediction it is almost zero. The cost did not disappear, it moved: the expensive part is the person who reviews and approves each new model, and that sits in the human labor row, not on the AWS bill.

Note: the case overview says churn is scored **weekly** (Monday 6 AM ET). This section uses daily as Task 2b asks. Weekly scoring would cut reads and pipeline runs by 7x.

### 2c. Total platform cost (all three systems)

| Category | Monthly Cost ($) | Stated Assumption |
|---|---|---|
| Compute (training) | 4.14 | churn retrain 2 runs/month (1 retrain + 1 failed/rerun, since failed jobs bill) x ~1 hr on ml.g5.4xlarge; RAG re-index of 29 policy chunks (12,905 tokens) ~ $0.0003; agent has no training |
| Compute (inference) | 251.96 | churn endpoint 2 x ml.m5.large 24x7 ($167.90); offer retrieval/orchestration host 1 x ml.m5.large 24x7 ($83.95); weekly Evidently drift job 30 min on ml.t3.medium ($0.11) |
| Data pipeline, storage and transfer | 562.11 | **Glue lives here, once**: daily ETL scaled 211x ($431.88) + weekly crawler ($0.34); Feature Store 2.1M writes/day ($79.84), reads ($15.97), storage ($0.95); S3 12 GB ($0.28); NAT gateway 24x7 ($32.85) |
| Third-party APIs and services (Bedrock) | 8,734.67 | offers: 210,000/week x (2,000 in + 300 out tokens) + query embeddings = $3,507.14; agent: 8,680 routine contacts/day x 4 calls x (3,000 in + 300 out) = $5,227.53 |
| Human labor (estimate at $80/hr) | 8,480.00 | 106 hr/month: ML maintenance 40, on-call 20, model approval + fairness review 6, offer quality review 20, agent escalation review 20 |
| Platform and tooling | 12.70 | 21 CloudWatch alarms ($2.10), 30 custom metrics at the $0.30 tier ($9.00), CI builds 160 min ($1.60), MLflow App $0 |
| **Total** | **18,045.58** | 27 rows in `docs/lab7-cost-model.csv`, which sum to this total |

**Against the $85,000/month budget:** $18,046 is **21%** of the budget. Bedrock tokens (48%) and people (47%) are 96% of the total; all AWS infrastructure together is $831 (5%).

**What this means:** the platform is well under budget, and the servers are not where the money goes. All AWS infrastructure together is only $831 a month (5%), so shrinking servers can't save much. If a manager wants to save money, the decisions that matter are people's time (47%) and AI tokens per offer and per contact (48%). Architecture choices also matter more than trimming usage: picking the free MLflow App instead of the Tracking Server (730 hr x $0.60 = $438/month, about $5,300 a year per environment) saved more than all the Glue crawler, S3 and CloudWatch costs together, with zero extra effort.

### 2d. One cost optimization

Facts for you (the tradeoff text is yours):
- **Change:** replace the 24x7 real-time endpoint (2 x ml.m5.large) with a **SageMaker Batch Transform** job once a day.
- **Before:** 2 x 730 hr x $0.115 = **$167.90/month**.
- **After:** 2.1M rows x ~4 ms each = ~2.3 hr of compute; round to 3 hr/run with startup. 3 hr x 30.42 runs x $0.115 = **$10.49/month** (if scoring follows the case's weekly cadence: 3 x 4.33 x $0.115 = $1.49).
- **Saving:** $157.41/month, **93.8%** (weekly: $166.41, 99.1%). Per 1,000 predictions the total drops from $0.00633 to $0.00386.
- **Lab 6 SLOs to check** (`docs/lab6-runbook.md`): availability 99.5% of requests, latency p95 < 20 ms, prediction quality, fairness.

**Tradeoff, checked against my 4 Lab 6 SLOs:**

| Lab 6 SLO | After the change |
|---|---|
| Availability 99.5% of requests | No longer applies (no live requests). Replaced with: the daily batch job succeeds and scores are ready by 6 AM. |
| Latency p95 < 20 ms | No longer applies (nobody waits on a response). Replaced with: the batch job finishes in under 3 hours. |
| Prediction quality (Recall@10% >= 0.25) | Survives as is: same model, same scores. |
| Fairness across loyalty tiers | Survives as is: same model, same scores. |

What I give up: the canary rollout and the 90-second rollback go away (a bad model is caught by checking the batch output before marketing uses it). The Lab 6 drift check read the endpoint's data capture, so it has to read the batch input files instead. A customer who turns risky right after a run waits until the next day's scores. For a weekly retention campaign that is fine, so the trade is worth it: we pay $10 instead of $168 a month for the same scores.

## 3. Executive Value Scorecard

## NorthStar AI Platform — Q4 2026 Value Scorecard

### Platform Summary
NorthStar loses 18% of its customers every year, about $128.5M in customer value. The platform scores every customer to find the ones most likely to leave, then writes them a personalized retention offer instead of the same 20% discount for everyone. Both systems were built and tested on a 10,000-customer sample; neither has been sent to real customers yet.

### Systems in Production
| System | Business Metric | Current Performance | vs. Target | Status |
|--------|----------------|---------------------|------------|--------|
| Churn Prediction | Yearly churn rate | 18% (not live yet); realistic result ~17.3% | Target 14%: will miss by ~3 points | Watch |
| Offer Generation | Offer redemption rate | 6% today (generic discount); AI offers not sent yet | Target 12%: not measured | Action Required |

### Can We Hit the Stated Target?

Target: cut yearly churn from 18% to 14% within a year, contacting only the riskiest 10% of customers.

| Step | Arithmetic | Result |
|---|---|---|
| Customers who must be kept per year | 2.1M x 4 points | **84,000** |
| Customers who leave in a year today | 2.1M x 18% | 378,000 |
| Leavers the model puts in the contacted 10% | 378,000 x 32.6% (the share of leavers the model catches in its top 10%) | **123,152** |
| Share of contacted leavers the offer must keep | 84,000 / 123,152 | **68%** |
| Today's offer redemption (case) | generic 20% discount | 6% |
| Offer generation target (case) | personalized offers | 12% |
| Outside benchmark | Chargebee e-commerce retention benchmark, average save rate | ~17% |
| What 12% actually delivers | 123,152 x 12% = 14,778 kept | churn 18% -> **17.3%**, ~$5.0M LTV kept |
| Best case, model at its ceiling | 378,000 x 45% = 170,100 reachable | still needs a 49% save rate |
| Reach needed at a 12% save rate | 84,000 / 12% | 700,000 leavers = more than every leaver NorthStar has |

Bridge (stated once): the 32.6% catch rate was measured on my ~10,000-customer sample over a 90-day window (22% leave rate). Applying it to the 2.1M-customer, 18%-per-year base assumes the model ranks the full base about as well as the sample.

**Can we hit 14%? Not with the current plan.** Going from 18% to 14% means keeping 84,000 more customers a year out of the 378,000 who leave today. We only contact the riskiest 10% of customers, and the model catches about 1 in 3 of the people who will leave inside that group (about 123,000 people). To keep 84,000 of them, the offer would have to work on 68% of the people it reaches. Today our offer works on 6%, the goal for the new personalized offers is 12%, and good e-commerce companies get about 17%. A better model alone does not fix this: even a perfect one catches at most about 45% of leavers inside the top 10%, and the offer would still need to work 49% of the time.

**What is realistic:** if the new offers reach the 12% goal, we keep about 14,800 customers a year and churn drops from 18% to about **17.3%**, worth about **$5M** a year in customer value. To get closer to 14% we would need both: contact more than the riskiest 10% of customers, and a much stronger offer than anything we have measured so far.

Benchmark source: Chargebee, "Retention for eCommerce Subscriptions: The Ultimate Cheat Sheet" (average e-commerce save rate 17.4%; measured on customers who already reached a cancel page, so it is a friendly upper bound for us). Case baseline and target (6%, 12%): `northstar-scenario-overview.md`, System 2.

### Attribution
**Method: randomized holdout.** Each week, among the customers the model flags as the riskiest 10%, we randomly pick 10% as a holdout group. That proves whether the AI model plus the offer works on the risky customers we are targeting.

**Counterfactual:** the holdout group gets what NorthStar does today: the same generic 20% discount sent to customers picked by a simple rule (no purchase in the last 60 days). The rest get the AI-picked, personalized offer. After 90 days (the time it takes to know if a customer left) we compare how many left in each group. The difference is what the AI added over today's process.

**Confidence: Low.** We have not run this test yet. The platform only ran on our internal 10,000-customer sample, not in production. The model's accuracy was measured, but how often the offer actually keeps a customer has never been measured, and the whole target depends on that number.

### Investment Recommendation
| System | Recommendation | Rationale |
|--------|----------------|-----------|
| Churn Prediction | Hold | Cheap (~$400/month) and worth about $5M a year if offers hit 12%, even though it won't reach 14%. Keep it running and start the holdout test before adding money. |
| Offer Generation | Redesign | Only about 56% of what the offers say is backed by our policy documents, and we found wrong tier benefits. Improve how it finds and uses the policy before sending to customers. Worth it: ~$42K/year in AI cost vs about $2.5M/year if redemption goes from 6% to 12%. |

### Open Questions
1. How often does a personalized offer actually keep a customer? Never measured; the randomized holdout answers it after 90 days.
2. Do AI offers beat the 6% redemption of the generic discount? Same holdout, comparing redemption.
3. How many offers contain a wrong benefit or price? Needs a weekly human review of a sample of offers.

## 4. Value Methodology Note

## Value Methodology Note: Churn Prediction

| Field | Value |
|-------|-------|
| 1. System name | Churn Prediction (XGBoost, registry `northstar-churn-models`) |
| 2. Business objective | Lower yearly churn by finding at-risk customers before they leave, so the retention team can reach them in time. |
| 3. Value dimension (efficiency / revenue / risk / experience) | Revenue: the customer lifetime value we keep ($340 per customer kept). |
| 4. Primary metric | 90-day retention rate of contacted customers minus the 90-day retention rate of the holdout group. |
| 5. Guardrail metrics (>=2) | (1) Discount given away stays under 20% of revenue on redeemed orders (no deeper than the old generic discount). (2) Unsubscribe / opt-out rate of contacted customers does not go up compared with the holdout. |
| 6. Attribution method | Randomized holdout: each week, 10% of the customers the model flags are randomly held out. |
| 7. Counterfactual | What the holdout group gets is what NorthStar does today: the same generic 20% discount, sent to customers picked by a simple rule (no purchase in the last 60 days). A "days since last purchase" rule alone scores 0.72 vs the model's 0.79 at ranking who will leave (AUC, Lab 4 v7), so the rule already finds many of the same people; the test measures what the model and the personalized offer add on top of that. |
| 8. Measurement window | Each weekly group is followed for 90 days after it is contacted. Results are read monthly as groups pass day 90, and the full verdict on the 18% -> 14% target comes after 12 months. |
| 9. Time to observe outcome | 90 days (the churn label window). Before day 90 we only report early signals (reach rate, redemption rate), clearly labeled as not results yet. No churn or revenue result is reported for a group until its 90 days are over, so the measurement window is never shorter than the outcome. |
| 10. Confidence level (Low / Medium / High) | Low. Nothing has been tested on real customers yet; the model was only measured on a 10,000-customer sample, and how often the offer keeps a customer has never been measured. |
| 11. Known confounders | Holidays and seasons (people buy less or more at certain times of the year) and the economy (customers spend less in a bad economy). The holdout cancels most of this because both groups live through the same season and economy at the same time. |
| 12. Financial conversion logic | (holdout churn rate - offer group churn rate) x customers contacted x $340 LTV - discounts given - platform cost. |
| 13. Metric owner and review cadence | Maya Chen (Chief Data Officer), reviewed monthly; quarterly review with Robert Hess (CFO). |

## 5. Measurement Reflection

**Weakest link 1 (churn): offer acceptance -> 90-day retention.** People who use a discount might have stayed anyway, and the whole 18% -> 14% plan depends on this link. **Experiment:** the randomized holdout. *Measure:* 90-day retention rate. *Population:* customers the model flags in one weekly run; 10% are randomly held out and get today's generic discount, the rest get the AI offer. *Duration:* 90 days. *Success:* the offer group stays at a higher rate than the holdout, with a 95% confidence interval above zero. *n:* flagged customers leave about 72% of the time, so to detect the offer keeping 12% of them we need about 470 customers per group (about 1,800 if it only keeps 6%; 95% confidence, 80% power). One weekly run flags about 210,000 customers with a 21,000 holdout, so one week is enough.

**Weakest link 2 (churn): share of leavers caught -> weekly flagged customers.** The 32.6% was measured on 3,000 past test customers, not on live ones. **Experiment:** *Measure:* the share of real leavers who were in the flagged top 10%. *Population:* all 2.1M customers scored in one weekly run. *Duration:* 90 days after scoring. *Success:* at least 25% (our promotion gate), and within about 3 points of 32.6%. *n:* to know that share within +/-3 points we need about 950 real leavers. One weekly run has hundreds of thousands, so one run is enough.

**Least observed layer: user experience.** Nothing records who got an offer or who redeemed it, so we can't measure acceptance or reach today. *Missing data:* a record of each offer sent and each redemption, tied to the customer ID and the week they were flagged. *Engineering:* write a log row every time an offer is sent, and pull redemptions from the loyalty platform, which syncs every 4 hours. *Time:* about 2-3 weeks of work.
