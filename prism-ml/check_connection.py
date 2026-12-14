"""Check Realtime Database access and print field names and types.

Reads the latest archived sample and the latest live report.

    python check_connection.py
"""
from __future__ import annotations

from common import get_live_sensor, sensor_ref


def describe(title: str, data: dict | None):
    print(f"\n{title}")
    if not data:
        print("  (no document found)")
        return
    for k in sorted(data):
        v = data[k]
        kind = type(v).__name__
        if isinstance(v, list):
            kind += f"[{len(v)}]"
        print(f"  {k:24s} {kind}")


def main():
    page = sensor_ref("/sensor_readings_seconds").order_by_child("timestamp").limit_to_last(1).get()
    describe("Realtime Database latest archived sample", next(iter((page or {}).values()), None))
    describe("Realtime Database /live_sensor/latest", get_live_sensor())


if __name__ == "__main__":
    main()
