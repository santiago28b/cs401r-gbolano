import argparse
import json
from datetime import datetime, timezone

import boto3
import pandas as pd

NAMESPACE = "NorthStar/ChurnModel"
ALERT_THRESHOLD = 0.5               # a churn alert = score >= this

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--endpoint", default="northstar-churn-prod")
    ap.add_argument("--violations", default="monitoring/reports/drift_violations.json")
    ap.add_argument("--scores", default="monitoring/reports/scores.csv")
    args = ap.parse_args()

    # Model layer: 1 if the drift job found drift, else 0
    with open(args.violations) as fh:
        s = json.load(fh)
    drift = 1 if s["drift_detected"] else 0                    

    # Business layer: how many customers crossed the alert threshold
    scores = pd.read_csv(args.scores)["score"]
    alert_volume = int((scores >= ALERT_THRESHOLD).sum())

    dims = [{"Name": "EndpointName", "Value": args.endpoint}]
    now = datetime.now(timezone.utc)

    cw = boto3.client("cloudwatch")
    cw.put_metric_data(
        Namespace=NAMESPACE,
        MetricData=[
            {"MetricName": "DriftDetected", "Dimensions": dims, "Timestamp": now,
             "Value": drift, "Unit": "Count"},
            {"MetricName": "ChurnAlertVolume", "Dimensions": dims, "Timestamp": now,
             "Value": alert_volume, "Unit": "Count"},
        ],
    )
    print(f"published DriftDetected={drift} ChurnAlertVolume={alert_volume} "
          f"({alert_volume}/{len(scores)} = {alert_volume/len(scores):.1%} flagged)")

if __name__ == "__main__":
    main()