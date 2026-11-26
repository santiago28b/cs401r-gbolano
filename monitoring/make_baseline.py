"""Build the Lab 6 drift baseline: the 11 endpoint features of the Lab 2 customers."""
import argparse
import pandas as pd
import sys
from pathlib import Path


sys.path.insert(0, str(Path(__file__).resolve().parent.parent))  
from models.churn.churn_model import FEATURE_COLUMNS

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--features-dir", default="/tmp/features")
    ap.add_argument("--out", default="monitoring/baseline/baseline.csv")
    args = ap.parse_args()

    df = pd.read_parquet(args.features_dir)               
    base = df[FEATURE_COLUMNS].dropna()
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    base.to_csv(args.out, index=False)       

    print(f"baseline rows={len(base)} cols={len(base.columns)}")
    assert list(base.columns) == FEATURE_COLUMNS
    assert "churn_label" not in base.columns

if __name__ == "__main__":
    main()