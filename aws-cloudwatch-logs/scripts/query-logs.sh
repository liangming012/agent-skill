#!/usr/bin/env bash
# Query CloudWatch Logs Insights for one or more log groups.
# NOTE: do not use a variable named GROUPS — it is a special bash array.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/aws-env.sh
source "$SCRIPT_DIR/lib/aws-env.sh"

PROFILE=""
REGION=""
SINCE="1h"
START_ISO=""
END_ISO=""
LIMIT="1000"
FILTER=""
QUERY=""
JSON=0
OUTPUT=""
LOG_GROUPS=()

usage() {
  cat <<'EOF'
Usage: query-logs.sh --group NAME [options]

Options:
  --group NAME         Log group name (repeatable; also accepts comma-separated)
  --profile NAME       AWS profile (default: auto — AWS_PROFILE / sole profile / *readonly*)
  --region REGION      AWS region (default: auto — env / profile config / us-east-1)
  --since DURATION     Relative window ending now (default: 1h). Examples: 30m, 1h, 24h, 7d
  --start ISO          Absolute start time (overrides --since start). e.g. 2026-03-17T01:00:00Z
  --end ISO            Absolute end time (default: now). e.g. 2026-03-17T02:00:00Z
  --filter TEXT        Keyword; wraps into: filter @message like /TEXT/
  --query STRING       Full Insights query (overrides default + --filter)
  --limit N            Result limit (default: 1000)
  --json               Output raw Insights JSON
  -o, --output PATH    Write result to file instead of stdout
  -h, --help           Show help

Default query:
  fields @timestamp, @message, @logStream
  | sort @timestamp desc
  | limit <N>
EOF
}

die() { echo "error: $*" >&2; exit 1; }

parse_duration_seconds() {
  local raw="$1"
  [[ "$raw" =~ ^([0-9]+)([smhd])$ ]] || die "invalid --since '$raw' (use e.g. 30m, 1h, 24h, 7d)"
  local n="${BASH_REMATCH[1]}"
  local u="${BASH_REMATCH[2]}"
  case "$u" in
    s) echo "$n" ;;
    m) echo $((n * 60)) ;;
    h) echo $((n * 3600)) ;;
    d) echo $((n * 86400)) ;;
  esac
}

iso_to_epoch() {
  local iso="$1"
  python3 - "$iso" <<'PY'
import sys
from datetime import datetime, timezone
s = sys.argv[1].strip()
if s.endswith("Z"):
    s = s[:-1] + "+00:00"
dt = datetime.fromisoformat(s)
if dt.tzinfo is None:
    dt = dt.replace(tzinfo=timezone.utc)
print(int(dt.timestamp()))
PY
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --group)
      IFS=',' read -r -a parts <<<"$2"
      for g in "${parts[@]}"; do
        g="${g#"${g%%[![:space:]]*}"}"
        g="${g%"${g##*[![:space:]]}"}"
        [[ -n "$g" ]] && LOG_GROUPS+=("$g")
      done
      shift 2
      ;;
    --profile) PROFILE="$2"; shift 2 ;;
    --region) REGION="$2"; shift 2 ;;
    --since) SINCE="$2"; shift 2 ;;
    --start) START_ISO="$2"; shift 2 ;;
    --end) END_ISO="$2"; shift 2 ;;
    --filter) FILTER="$2"; shift 2 ;;
    --query) QUERY="$2"; shift 2 ;;
    --limit) LIMIT="$2"; shift 2 ;;
    --json) JSON=1; shift ;;
    -o|--output) OUTPUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

[[ ${#LOG_GROUPS[@]} -gt 0 ]] || { usage >&2; die "at least one --group is required"; }
[[ "$LIMIT" =~ ^[0-9]+$ ]] || die "--limit must be a positive integer"
if ! command -v python3 >/dev/null 2>&1; then
  die "python3 not found"
fi

resolve_aws_env "$PROFILE" "$REGION"
PROFILE="$RESOLVED_PROFILE"
REGION="$RESOLVED_REGION"

NOW_EPOCH="$(date -u +%s)"
if [[ -n "$END_ISO" ]]; then
  END_EPOCH="$(iso_to_epoch "$END_ISO")"
else
  END_EPOCH="$NOW_EPOCH"
fi

if [[ -n "$START_ISO" ]]; then
  START_EPOCH="$(iso_to_epoch "$START_ISO")"
else
  SECONDS_AGO="$(parse_duration_seconds "$SINCE")"
  START_EPOCH=$((END_EPOCH - SECONDS_AGO))
fi

[[ "$START_EPOCH" -lt "$END_EPOCH" ]] || die "start time must be before end time"

if [[ -z "$QUERY" ]]; then
  if [[ -n "$FILTER" ]]; then
    ESCAPED_FILTER="$(python3 -c 'import re,sys; print(re.escape(sys.argv[1]).replace("/", r"\/"))' "$FILTER")"
    QUERY=$(cat <<EOF
fields @timestamp, @message, @logStream
| filter @message like /${ESCAPED_FILTER}/
| sort @timestamp desc
| limit ${LIMIT}
EOF
)
  else
    QUERY=$(cat <<EOF
fields @timestamp, @message, @logStream
| sort @timestamp desc
| limit ${LIMIT}
EOF
)
  fi
fi

AWS_BASE=(--profile "$PROFILE" --region "$REGION" --output json)

echo "Starting Insights query..." >&2
echo "  profile=$PROFILE region=$REGION" >&2
echo "  groups=${LOG_GROUPS[*]}" >&2
echo "  start=$START_EPOCH end=$END_EPOCH limit=$LIMIT" >&2

QUERY_ID="$(aws logs start-query \
  "${AWS_BASE[@]}" \
  --log-group-names "${LOG_GROUPS[@]}" \
  --start-time "$START_EPOCH" \
  --end-time "$END_EPOCH" \
  --query-string "$QUERY" \
  --query 'queryId' \
  --output text)"

STATUS="Running"
RAW=""
for _ in $(seq 1 60); do
  RAW="$(aws logs get-query-results "${AWS_BASE[@]}" --query-id "$QUERY_ID")"
  STATUS="$(echo "$RAW" | jq -r '.status')"
  case "$STATUS" in
    Complete|Failed|Cancelled|Timeout) break ;;
  esac
  sleep 1
done

[[ "$STATUS" == "Complete" ]] || die "query finished with status=$STATUS (queryId=$QUERY_ID)"

if [[ "$JSON" -eq 1 ]]; then
  RESULT="$(echo "$RAW" | jq -c --arg qid "$QUERY_ID" --argjson start "$START_EPOCH" --argjson end "$END_EPOCH" \
    '{queryId: $qid, startTime: $start, endTime: $end, status: .status, statistics: .statistics, results: .results}')"
else
  RESULT="$(python3 - "$RAW" "$PROFILE" "$REGION" "$START_EPOCH" "$END_EPOCH" <<'PY'
import json, sys
from datetime import datetime, timezone

raw = json.loads(sys.argv[1])
profile, region = sys.argv[2], sys.argv[3]
start_e, end_e = int(sys.argv[4]), int(sys.argv[5])
rows = raw.get("results") or []
stats = raw.get("statistics") or {}

def fmt_ts(epoch):
    return datetime.fromtimestamp(epoch, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

print(f"# CloudWatch Logs Insights")
print(f"# profile={profile} region={region}")
print(f"# window={fmt_ts(start_e)} .. {fmt_ts(end_e)}")
print(f"# matched={stats.get('recordsMatched')} scanned={stats.get('recordsScanned')} bytes={stats.get('bytesScanned')}")
print(f"# rows={len(rows)}")
print()
if not rows:
    print("(no results)")
    sys.exit(0)

for row in rows:
    fields = {item.get("field"): item.get("value", "") for item in row if "field" in item}
    ts = fields.get("@timestamp", "")
    stream = fields.get("@logStream", "")
    msg = fields.get("@message", "")
    if not msg:
        others = {k: v for k, v in fields.items() if k not in ("@timestamp", "@logStream", "@ptr")}
        msg = json.dumps(others, ensure_ascii=False)
    prefix = ts
    if stream:
        prefix = f"{ts}  [{stream}]"
    print(f"{prefix}  {msg}")
PY
)"
fi

if [[ -n "$OUTPUT" ]]; then
  printf '%s\n' "$RESULT" >"$OUTPUT"
  echo "Wrote $OUTPUT" >&2
else
  printf '%s\n' "$RESULT"
fi
