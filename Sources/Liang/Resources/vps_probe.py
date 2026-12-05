#!/usr/bin/env python3
"""VPS traffic this billing cycle, for Liang — the 3x-ui server.

Not deployed: Liang feeds this file to `python3 -` over SSH stdin, so nothing
is installed, kept or opened on the server. One small JSON comes back.

Two measures, kept apart:
  billing  the NIC's bytes in and out (vnstat) — what the provider bills.
  clients  3x-ui's per-client counters (up/down) — who used it, about half
           of billing, since a byte that comes in also goes out.

vnstat cuts days in the server's own zone; its hourly figures (about four
days of them) recut the recent days at local midnight, and older days keep
vnstat's own cut, off by the zone difference.
"""
import argparse
import json
import sqlite3
import subprocess
import sys
from datetime import datetime, timedelta, timezone


def cycle_start(now, reset_day):
    """The current cycle's start: reset_day at midnight, local."""
    start = now.replace(day=reset_day, hour=0, minute=0, second=0, microsecond=0)
    if now.day < reset_day:
        start = (start.replace(day=1) - timedelta(days=1)).replace(day=reset_day)
    return start


def vnstat_days():
    """{date: bytes in + out} for every day vnstat keeps, all interfaces."""
    data = json.loads(subprocess.run(["vnstat", "--json", "d"], capture_output=True, text=True, check=True).stdout)
    days = {}
    for interface in data.get("interfaces", []):
        for day in interface.get("traffic", {}).get("day", []):
            d = day["date"]
            key = "%04d-%02d-%02d" % (d["year"], d["month"], d["day"])
            days[key] = days.get(key, 0) + day.get("rx", 0) + day.get("tx", 0)
    return days


def vnstat_hours():
    """{hour start, aware: bytes in + out} for the hours vnstat keeps (about four days)."""
    data = json.loads(subprocess.run(["vnstat", "--json", "h"], capture_output=True, text=True, check=True).stdout)
    zone = datetime.now().astimezone().tzinfo
    hours = {}
    for interface in data.get("interfaces", []):
        for hour in interface.get("traffic", {}).get("hour", []):
            d, t = hour["date"], hour["time"]
            at = datetime(d["year"], d["month"], d["day"], t["hour"], tzinfo=zone)
            hours[at] = hours.get(at, 0) + hour.get("rx", 0) + hour.get("tx", 0)
    return hours


def local_days(utc_days, hours, start, now):
    """{local date: bytes}, each day cut at local midnight from vnstat's hours;
    a day older than the hours kept falls back to vnstat's own day, cut in
    the server's zone."""
    out = {}
    day = start
    while day.date() <= now.date():
        span = [day + timedelta(hours=i) for i in range(24) if day + timedelta(hours=i) <= now]
        key = day.strftime("%Y-%m-%d")
        if span and all(any(abs((h - at).total_seconds()) < 1 for h in hours) for at in span):
            out[key] = sum(v for h, v in hours.items() if day <= h < day + timedelta(days=1))
        else:
            out[key] = utc_days.get(key, 0)
        day += timedelta(days=1)
    return out


def clients(db):
    try:
        con = sqlite3.connect("file:%s?mode=ro" % db, uri=True)
        rows = con.execute("SELECT email, up, down, total FROM client_traffics").fetchall()
    except sqlite3.Error:
        return []
    return [{"name": e, "up": u or 0, "down": d or 0, "limit": t or 0} for e, u, d, t in rows]


def main():
    ap = argparse.ArgumentParser(description="3x-ui + vnstat traffic for Liang")
    ap.add_argument("--db", default="/etc/x-ui/x-ui.db")
    ap.add_argument("--quota-gb", type=float, default=1000)
    ap.add_argument("--reset-day", type=int, default=25)
    ap.add_argument("--tz-offset", type=float, default=8)
    args = ap.parse_args()

    now = datetime.now(timezone(timedelta(hours=args.tz_offset)))
    start = cycle_start(now, args.reset_day)
    # The cycle's days cut at local midnight, so the bars and the total agree.
    days = local_days(vnstat_days(), vnstat_hours(), start, now)
    billing = sum(days.values())
    days_in = (now - start).days + 1
    per_day = billing / days_in if days_in > 0 else 0
    quota = int(args.quota_gb * 1024 ** 3)
    nxt = (start.replace(day=1) + timedelta(days=32)).replace(day=args.reset_day)

    print(json.dumps({
        "cycle": {"start": start.strftime("%Y-%m-%d"), "reset": nxt.strftime("%Y-%m-%d"), "days_in": days_in},
        "billing": {"bytes": int(billing), "quota_bytes": quota, "pct": round(billing / quota * 100, 1)},
        "forecast": {"per_day_bytes": int(per_day),
                     "days_left": int((quota - billing) / per_day) if per_day > 0 else None},
        "days": days,
        "clients": clients(args.db),
        "collected": now.isoformat(timespec="seconds"),
    }, ensure_ascii=False))


if __name__ == "__main__":
    sys.exit(main())
