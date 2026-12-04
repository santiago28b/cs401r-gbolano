"""Lab 7 Task 2a: pull the published rate card from the AWS Price List API.

Read-only and free. Prints each command it runs and, for every matching price
dimension: usagetype, description, unit, tier range and USD rate.

Usage (repo root):
    python3 scripts/lab7_rate_card.py 2>&1 | tee docs/lab7-rate-card.txt
"""
import datetime
import json
import subprocess

QUERIES = [
    # (label, service code, extra TERM_MATCH filters, substring the usagetype must contain)
    ("SageMaker Hosting ml.t2.medium", "AmazonSageMaker", {"instanceName": "ml.t2.medium"}, "Host:"),
    ("SageMaker Hosting ml.m5.large", "AmazonSageMaker", {"instanceName": "ml.m5.large"}, "Host:"),
    ("SageMaker Processing ml.t3.medium", "AmazonSageMaker", {"instanceName": "ml.t3.medium"}, "Processing"),
    ("SageMaker Training ml.g5.4xlarge (Lab 4 pipeline)", "AmazonSageMaker", {"instanceName": "ml.g5.4xlarge"}, "Train:"),
    ("CodeBuild Linux general1.medium (Lab 4 CI)", "AWSCodeBuild", {}, "Linux:g1.medium"),
    ("Glue ETL / Crawler DPU-hour", "AWSGlue", {}, ""),
    ("CloudWatch custom metrics + alarms", "AmazonCloudWatch", {}, "MonitorUsage"),
    ("S3 Standard storage", "AmazonS3", {}, "TimedStorage-ByteHrs"),
]


def run(label, service, filters, must_contain):
    cmd = ["aws", "pricing", "get-products", "--service-code", service,
           "--region", "us-east-1", "--output", "json", "--filters",
           "Type=TERM_MATCH,Field=regionCode,Value=us-east-1"]
    cmd += [f"Type=TERM_MATCH,Field={k},Value={v}" for k, v in filters.items()]
    print(f"\n=== {label} ===")
    print("$ " + " ".join(cmd))
    out = subprocess.run(cmd, capture_output=True, text=True)
    if out.returncode != 0:
        print("ERROR:", out.stderr.strip())
        return
    rows = []
    for item in json.loads(out.stdout).get("PriceList", []):
        p = json.loads(item)
        usagetype = p["product"]["attributes"].get("usagetype", "")
        if must_contain and must_contain not in usagetype:
            continue
        for term in p.get("terms", {}).get("OnDemand", {}).values():
            for dim in term["priceDimensions"].values():
                usd = dim["pricePerUnit"].get("USD", "")
                if usd == "" or float(usd) == 0.0:
                    continue
                rows.append((usagetype, dim.get("description", ""), dim.get("unit", ""),
                             f'{dim.get("beginRange", "")}-{dim.get("endRange", "")}', usd))
    if not rows:
        print("(no matching price dimensions)")
    for r in sorted(set(rows)):
        print(f"usagetype={r[0]} | unit={r[2]} | tier={r[3]} | USD={r[4]}\n    description: {r[1]}")


if __name__ == "__main__":
    print(f"Rate card pulled {datetime.datetime.now().isoformat(timespec='seconds')} (AWS Price List API, us-east-1)")
    for q in QUERIES:
        run(*q)
