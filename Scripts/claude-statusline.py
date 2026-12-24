#!/usr/bin/env python3
"""Claude Code status line for AI Quota Bar.

Run by Claude Code as:  claude-statusline.py <profile>
It receives the official status-line JSON on stdin (see
https://code.claude.com/docs/en/statusline), prints a short, profile-labelled
status line, and writes a *sanitized* quota snapshot for AIQuotaBar to read.

What is stored (nothing else):
  schema, profile, written_at, model id/name, Claude Code version,
  context used percentage, cost, and the rate_limits five_hour/seven_day
  used percentage + reset epoch seconds.

Never stored: prompts, transcript path, session id, working directory,
account identifiers, e-mail addresses, tokens or credentials.
"""

import datetime
import json
import os
import sys
import tempfile

PROFILES = {
    "primary": ("Claude 1", "C1", "\033[38;5;39m"),    # blue
    "secondary": ("Claude 2", "C2", "\033[38;5;208m"),  # orange
    "work": ("Claude Work", "WORK", "\033[38;5;135m"),  # purple; institutional seat
}
RESET = "\033[0m"


def number(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    return float(value)


def text(value):
    return value if isinstance(value, str) and value else None


def window(value):
    if not isinstance(value, dict):
        return None
    used = number(value.get("used_percentage"))
    resets = number(value.get("resets_at"))
    if used is None and resets is None:
        return None
    result = {}
    if used is not None:
        result["used_percentage"] = max(0.0, used)
    if resets is not None:
        result["resets_at"] = resets
    return result


def main():
    profile = sys.argv[1] if len(sys.argv) > 1 else "unknown"
    label, badge, color = PROFILES.get(profile, ("Claude", "C?", ""))
    raw = sys.stdin.read()
    try:
        data = json.loads(raw) if raw.strip() else {}
    except ValueError:
        data = {}
    if not isinstance(data, dict):
        data = {}

    model = data.get("model") if isinstance(data.get("model"), dict) else {}
    context = data.get("context_window") if isinstance(data.get("context_window"), dict) else {}
    cost = data.get("cost") if isinstance(data.get("cost"), dict) else {}
    limits = data.get("rate_limits") if isinstance(data.get("rate_limits"), dict) else {}

    five_hour = window(limits.get("five_hour"))
    seven_day = window(limits.get("seven_day"))

    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
    snapshot = {
        "schema": 1,
        "profile": profile,
        "written_at": now.isoformat().replace("+00:00", "Z"),
        "model_id": text(model.get("id")),
        "model_name": text(model.get("display_name")),
        "claude_version": text(data.get("version")),
        "context_used_percentage": number(context.get("used_percentage")),
        "cost_usd": number(cost.get("total_cost_usd")),
        "five_hour": five_hour,
        "seven_day": seven_day,
    }

    # App-owned cache directory: 0700, one file per profile. A distinct path is
    # what keeps two simultaneous sessions correctly attributed.
    home = os.path.expanduser("~")
    out_dir = os.path.join(home, "Library", "Application Support", "AIQuotaBar", "statusline")
    try:
        os.makedirs(out_dir, mode=0o700, exist_ok=True)
        name = profile if profile in PROFILES else "unknown"
        target = os.path.join(out_dir, name + ".json")
        handle, temp_path = tempfile.mkstemp(prefix=".statusline-", dir=out_dir)
        with os.fdopen(handle, "w", encoding="utf-8") as stream:
            json.dump(snapshot, stream, separators=(",", ":"), sort_keys=True)
        os.chmod(temp_path, 0o600)
        os.replace(temp_path, target)
    except OSError:
        # A read-only or missing cache directory must never break the status
        # line; the app simply falls back to its /usage probe.
        pass

    # Visible profile label: the C1/C2/WORK badge is text, so the profiles
    # stay distinguishable without relying on colour.
    parts = ["%s%s%s %s" % (color, badge, RESET, label)]
    name = text(model.get("display_name"))
    if name:
        parts.append(name)
    used = number(context.get("used_percentage"))
    if used is not None:
        parts.append("ctx %d%%" % round(used))

    for caption, entry in (("5h", five_hour), ("7d", seven_day)):
        if entry and "used_percentage" in entry:
            left = max(0, min(100, round(100 - entry["used_percentage"])))
            parts.append("%s %d%% left" % (caption, left))
        else:
            parts.append("%s —" % caption)

    spend = number(cost.get("total_cost_usd"))
    if spend:
        parts.append("$%.2f" % spend)

    sys.stdout.write(" · ".join(parts))
    return 0


if __name__ == "__main__":
    sys.exit(main())
