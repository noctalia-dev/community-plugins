#!/usr/bin/env python3
"""Adds up Claude Code tokens per day for the last 7 days from its local logs. Prints JSON; sends nothing."""
import datetime as dt, json, os, pathlib, time
root = pathlib.Path(os.environ.get("CLAUDE_CONFIG_DIR") or pathlib.Path.home() / ".claude") / "projects"
today = dt.date.today()
days = {str(today - dt.timedelta(d)): {"in": 0, "out": 0, "cache": 0} for d in range(7)}
models, seen = {}, set()
for f in root.rglob("*.jsonl") if root.exists() else []:
    try:
        if f.stat().st_mtime < time.time() - 8 * 86400: continue
        for line in f.open(encoding="utf-8", errors="replace"):
            if '"usage"' not in line: continue
            try: d = json.loads(line)
            except ValueError: continue
            m = d.get("message")
            u = m.get("usage") if isinstance(m, dict) else None
            if not u or not d.get("timestamp"): continue
            key = (m.get("id"), d.get("requestId"))  # one answer is logged several times
            if key in seen: continue
            seen.add(key)
            day = days.get(str(dt.datetime.fromisoformat(d["timestamp"].replace("Z", "+00:00")).astimezone().date()))
            if day is None: continue
            day["in"] += (u.get("input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0)
            day["out"] += u.get("output_tokens") or 0
            day["cache"] += u.get("cache_read_input_tokens") or 0
            models[m.get("model") or "?"] = models.get(m.get("model") or "?", 0) + (u.get("output_tokens") or 0)
    except OSError: pass
print(json.dumps({"found": root.exists(), "days": [dict(date=k, **days[k]) for k in sorted(days)], "models": sorted(([k, v] for k, v in models.items() if v), key=lambda x: -x[1])[:3]}))
