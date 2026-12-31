#!/usr/bin/env bash
set -euo pipefail

# Acceptance checks for AIQuotaBar that do not require installing the app.
# Read-only with respect to OpenCode telemetry. Writes only to dist/ and $TMPDIR.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/aiquotabar-verify.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail=0
note() { printf '\n==> %s\n' "$*"; }
ok()   { printf '  PASS  %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fail=1; }

TELEMETRY_FILES=(
  "$HOME/.local/share/opencode/availability/state.json"
  "$HOME/.local/share/opencode/availability/budget.json"
  "$HOME/.local/share/opencode/antigravity/state.json"
  "$HOME/.config/opencode/availability/policy.json"
)

snapshot_hashes() {
  for f in "${TELEMETRY_FILES[@]}"; do
    if [[ -f "$f" ]]; then
      shasum -a 256 "$f"
    fi
  done
}

note "fixture checks (no XCTest in CLT)"
if swift run QuotaCoreChecks; then ok "fixture checks"; else bad "fixture checks"; fi

note "release build + app bundle"
if Scripts/make_app_bundle.sh >"$TMP/build.log" 2>&1; then
  ok "bundle built at dist/AIQuotaBar.app"
else
  bad "bundle build (see $TMP/build.log)"
  tail -30 "$TMP/build.log" || true
  echo "stopped: without a new bundle the other checks would test an old one"
  exit 1
fi

APP="$ROOT/dist/AIQuotaBar.app"
BIN="$APP/Contents/MacOS/AIQuotaBar"
if [[ -x "$BIN" ]]; then ok "bundle executable present"; else bad "bundle executable missing"; fi

note "Info.plist"
if plutil -lint "$APP/Contents/Info.plist" >/dev/null && \
   [[ "$(plutil -extract LSUIElement raw "$APP/Contents/Info.plist")" == "true" ]] && \
   [[ "$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")" == "io.github.muzzybear54.aiquotabar" ]] && \
   [[ "$(plutil -extract LSMultipleInstancesProhibited raw "$APP/Contents/Info.plist")" == "true" ]]; then
  ok "LSUIElement=true, single-instance, bundle id correct"
else
  bad "Info.plist keys"
fi

note "code signature"
if codesign --verify --deep --strict "$APP" 2>/dev/null; then ok "ad-hoc signature verifies"; else bad "signature"; fi

note "privacy: status-line cache is sanitized"
STATUS_DIR="$HOME/Library/Application Support/AIQuotaBar/statusline"
if [[ -d "$STATUS_DIR" ]]; then
  leak=0
  for f in "$STATUS_DIR"/*.json; do
    [[ -e "$f" ]] || continue
    if grep -Eq 'session_id|transcript|cwd|email|accountUuid|organizationUuid|oauth|Bearer' "$f"; then
      bad "sensitive key in $(basename "$f")"
      leak=1
    fi
  done
  [[ $leak -eq 0 ]] && ok "status-line snapshots carry only quota/model/version fields"
else
  ok "no status-line cache yet (optional source)"
fi

note "privacy: no Codex session-body reads"
if grep -rn "\.codex/sessions\|rollout-" Sources/QuotaCore --include="*.swift" | grep -v "no longer read" >/dev/null; then
  bad "source references Codex session rollouts"
else
  ok "no Codex session/rollout reads in QuotaCore"
fi

note "probe (zero-mutation + JSON contract)"
if [[ -x "$BIN" ]]; then
  snapshot_hashes > "$TMP/before.hashes"
  before_codex="$(pgrep -f 'codex app-server' | sort | tr '\n' ' ' || true)"
  before_claude="$(pgrep -f 'claude -p /usage' | sort | tr '\n' ' ' || true)"
  before_probe_dirs="$(find "$HOME/.claude/projects" -maxdepth 1 -type d -name '*AIQuotaBarClaudeProbe-*' 2>/dev/null | wc -l | tr -d ' ')"
  if "$BIN" --probe > "$TMP/probe.json" 2>"$TMP/probe.err"; then
    ok "probe exited 0"
  else
    bad "probe exit status (stderr: $(head -c 300 "$TMP/probe.err"))"
  fi
  after_codex="$(pgrep -f 'codex app-server' | sort | tr '\n' ' ' || true)"
  after_claude="$(pgrep -f 'claude -p /usage' | sort | tr '\n' ' ' || true)"
  after_probe_dirs="$(find "$HOME/.claude/projects" -maxdepth 1 -type d -name '*AIQuotaBarClaudeProbe-*' 2>/dev/null | wc -l | tr -d ' ')"
  snapshot_hashes > "$TMP/after.hashes"

  if diff -q "$TMP/before.hashes" "$TMP/after.hashes" >/dev/null; then
    ok "OpenCode telemetry unchanged by probe"
  else
    bad "telemetry changed during probe"
    diff "$TMP/before.hashes" "$TMP/after.hashes" || true
  fi

  if pgrep -f "$ROOT.*AIQuotaBar.*--probe" >/dev/null 2>&1; then
    bad "orphan probe process"
  else
    ok "no orphan probe process"
  fi
  if [[ "$before_codex" != "$after_codex" ]]; then
    bad "codex app-server process set changed (before: [$before_codex] after: [$after_codex])"
  else
    ok "no orphan codex app-server child"
  fi
  if [[ "$before_claude" != "$after_claude" ]]; then
    bad "claude /usage process set changed (before: [$before_claude] after: [$after_claude])"
  else
    ok "no orphan claude /usage child"
  fi
  if [[ "$after_probe_dirs" -le "$before_probe_dirs" ]]; then
    ok "no new Claude project directory (before=$before_probe_dirs after=$after_probe_dirs)"
  else
    bad "probe created a new Claude project directory (before=$before_probe_dirs after=$after_probe_dirs)"
  fi

  PROBE_WS="$HOME/Library/Application Support/AIQuotaBar/claude-probe"
  if [[ -d "$PROBE_WS" ]]; then
    if [[ "$(stat -f '%OLp' "$PROBE_WS")" == "700" ]]; then
      ok "stable Claude probe workspace exists with mode 0700"
    else
      bad "stable Claude probe workspace has mode $(stat -f '%OLp' "$PROBE_WS") (expected 700)"
    fi
  else
    bad "stable Claude probe workspace missing at $PROBE_WS"
  fi

  if python3 - "$TMP/probe.json" <<'PY'
import json, re, sys
p = sys.argv[1]
raw = open(p, encoding="utf-8").read()
d = json.loads(raw)
ids = [s["id"] for s in d["snapshots"]]
want = ["openai","claude-pro","claude-pro-secondary","claude-work","antigravity-gemini","antigravity-claude","gemini-api","deepseek"]
assert ids == want, ids
by = {s["id"]: s for s in d["snapshots"]}
assert by["deepseek"]["health"] == "unavailable", by["deepseek"]
for k in ("claude-pro","antigravity-gemini","antigravity-claude"):
    assert by[k].get("windows"), k
assert by["claude-pro-secondary"]["id"] == "claude-pro-secondary", by["claude-pro-secondary"]
assert by["claude-work"]["id"] == "claude-work", by["claude-work"]
# The Work card must never draw on the OpenCode controller (primary only).
assert "controller" not in (by["claude-work"].get("sourceSummary") or "").lower(), by["claude-work"]
assert by["gemini-api"].get("money") is not None
assert not re.search(r"sk-[A-Za-z0-9]|Bearer\s+[A-Za-z0-9._-]|eyJ[A-Za-z0-9_-]{10,}", raw), "credential-like string in probe output"
measured = sum(1 for s in d["snapshots"] if s.get("windows") or s.get("money"))
print(f"  providers={len(ids)} measured={measured} order=ok deepseek=unavailable")
for sid in ("claude-pro","claude-pro-secondary","claude-work"):
    print(f"  {sid}: health={by[sid]['health']} source={by[sid].get('sourceSummary')}")
PY
  then ok "probe JSON contract"; else bad "probe JSON contract"; fi
else
  bad "probe skipped"
fi

note "summary"
if [[ $fail -eq 0 ]]; then
  echo "ALL CHECKS PASSED"
else
  echo "ONE OR MORE CHECKS FAILED"
fi
exit $fail
