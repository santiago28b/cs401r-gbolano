"""Send >=500 distinct customers to the endpoint, ONE row per request (for data capture)."""
import argparse
import boto3
import pandas as pd

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--endpoint", default="northstar-churn-prod")
    ap.add_argument("--csv", default="monitoring/baseline/baseline.csv")
    ap.add_argument("--n", type=int, default=800)
    args = ap.parse_args()

    rt = boto3.client('sagemaker-runtime')                    # the runtime client, not "sagemaker"
    rows = pd.read_csv(args.csv).drop_duplicates().sample(n=args.n, random_state=42)

    for i, row in enumerate(rows.itertuples(index=False), 1):
        body = ",".join(str(v) for v in row)   # one CSV row, no header
        resp = rt.invoke_endpoint(EndpointName=args.endpoint,
                                  ContentType='text/csv',      # what format is body?
                                  Body=body)
        score = resp["Body"].read().decode()
        if i % 100 == 0:
            print(f"{i} sent, last score {score.strip()}")

if __name__ == "__main__":
    main()