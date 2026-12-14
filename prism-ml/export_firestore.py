"""Export Realtime Database readings and Firestore sprinkler logs to local parquet.

    python export_firestore.py --start 2026-10-01                 # first export
    python export_firestore.py                                    # resume from the last exported reading
    python export_firestore.py --start 2026-10-01 --end 2026-10-08 --yes

Cost control:
  * the requested time range bounds the number of 10-second slots; if the export
    would read more than `export.warn_above_docs` documents it stops unless --yes is given
  * documents are read once, in timestamp order, page by page; each page is saved
    immediately to data/real/readings_parts/, so an interrupted export resumes where it stopped
"""
from __future__ import annotations

import argparse
import sys
from datetime import datetime, timezone

import pandas as pd

from common import AMB, HUM, PIG, REAL_PARTS_DIR, SPRINKLER_LOGS_PATH, get_firestore_client, get_sensor_readings, load_config


def _local_date(s: str, tz: str) -> datetime:
    return pd.Timestamp(s, tz=tz).tz_convert("UTC").to_pydatetime()


def last_exported_timestamp():
    parts = sorted(REAL_PARTS_DIR.glob("*.parquet")) if REAL_PARTS_DIR.exists() else []
    if not parts:
        return None
    return max(pd.read_parquet(p, columns=["timestamp"])["timestamp"].max() for p in parts).to_pydatetime()


def export_readings(cfg, start, end, page_size, assume_yes) -> int:
    end = end or datetime.now(timezone.utc)
    max_slots = max(0, int((end - start).total_seconds() // 10) + 1)
    if max_slots > cfg["export"]["warn_above_docs"] and not assume_yes:
        sys.exit(f"This range can contain up to {max_slots:,} 10-second slots. Narrow the range or pass --yes.")

    REAL_PARTS_DIR.mkdir(parents=True, exist_ok=True)
    after, total = start, 0
    while after < end:
        rows = get_sensor_readings(after, page_size, end=end)
        rows = [{key: row.get(key) for key in ("timestamp", PIG, AMB, HUM, "doc_id")} for row in rows]
        if not rows:
            break
        df = pd.DataFrame(rows)
        df["timestamp"] = pd.to_datetime(df["timestamp"], utc=True)
        for c in (PIG, AMB, HUM):
            df[c] = pd.to_numeric(df[c], errors="coerce")
        first, last = df["timestamp"].min(), df["timestamp"].max()
        df.to_parquet(REAL_PARTS_DIR / f"readings_{int(first.timestamp())}_{int(last.timestamp())}.parquet",
                      index=False)
        total += len(df)
        print(f"  saved {total:,} (up to {last.isoformat()})")
        after = last.to_pydatetime()
        if len(rows) < page_size:
            break
    return total


def export_sprinkler_logs(db, cfg) -> int:
    from google.cloud.firestore_v1.base_query import FieldFilter
    fs = cfg["firestore"]
    ts = fs["timestamp_field"]
    old = pd.read_parquet(SPRINKLER_LOGS_PATH) if SPRINKLER_LOGS_PATH.exists() else None
    q = db.collection(fs["sprinkler_logs_collection"])
    if old is not None and len(old):
        q = q.where(filter=FieldFilter(ts, ">", old["timestamp"].max().to_pydatetime()))
    rows = [{"timestamp": r.get(ts), "durationSec": r.get("durationSec"), "type": r.get("type")}
            for r in (d.to_dict() for d in q.order_by(ts).stream())]
    if not rows:
        return 0
    new = pd.DataFrame(rows)
    new["timestamp"] = pd.to_datetime(new["timestamp"], utc=True)
    new["durationSec"] = pd.to_numeric(new["durationSec"], errors="coerce").fillna(0)
    out = pd.concat([old, new]) if old is not None else new
    SPRINKLER_LOGS_PATH.parent.mkdir(parents=True, exist_ok=True)
    out.drop_duplicates("timestamp").sort_values("timestamp").to_parquet(SPRINKLER_LOGS_PATH, index=False)
    return len(new)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--start", help="local date YYYY-MM-DD (default: resume after the last exported reading)")
    ap.add_argument("--end", help="local date YYYY-MM-DD, exclusive (default: now)")
    ap.add_argument("--yes", action="store_true", help="proceed even above the read-count warning")
    ap.add_argument("--no-resume", action="store_true", help="ignore already exported data")
    a = ap.parse_args()
    cfg = load_config()
    tz = cfg["project"]["timezone"]

    start = None if a.no_resume else last_exported_timestamp()
    if start is not None:
        print(f"Resuming after {start.isoformat()}")
    elif a.start:
        start = _local_date(a.start, tz)
    else:
        sys.exit("First export: pass --start YYYY-MM-DD")
    end = _local_date(a.end, tz) if a.end else None

    db = get_firestore_client()
    n = export_readings(cfg, start, end, cfg["export"]["page_size"], a.yes)
    m = export_sprinkler_logs(db, cfg)
    print(f"Done: {n:,} readings, {m:,} new sprinkler log entries ({datetime.now(timezone.utc).isoformat()})")


if __name__ == "__main__":
    main()
