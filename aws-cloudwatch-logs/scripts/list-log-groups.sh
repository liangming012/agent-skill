#!/usr/bin/env bash
# List CloudWatch log groups accessible with the configured profile.
# NOTE: do not use a variable named GROUPS — it is a special bash array.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/aws-env.sh
source "$SCRIPT_DIR/lib/aws-env.sh"

PROFILE=""
REGION=""
PREFIX=""
JSON=0
OUTPUT=""

usage() {
  cat <<'EOF'
Usage: list-log-groups.sh [options]

Options:
  --profile NAME     AWS profile (default: auto — AWS_PROFILE / sole profile / *readonly*)
  --region REGION    AWS region (default: auto — env / profile config / us-east-1)
  --prefix PREFIX    Only log groups whose name starts with PREFIX
  --json             Output raw JSON (includes storedBytes, retentionInDays, etc.)
  -o, --output PATH  Write result to file instead of stdout
  -h, --help         Show help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="$2"; shift 2 ;;
    --region) REGION="$2"; shift 2 ;;
    --prefix) PREFIX="$2"; shift 2 ;;
    --json) JSON=1; shift ;;
    -o|--output) OUTPUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
done

resolve_aws_env "$PROFILE" "$REGION"
PROFILE="$RESOLVED_PROFILE"
REGION="$RESOLVED_REGION"

TMPDIR_LIST="$(mktemp -d "${TMPDIR:-/tmp}/cw-log-groups.XXXXXX")"
trap 'rm -rf "$TMPDIR_LIST"' EXIT
PAGE_FILE="$TMPDIR_LIST/page.json"
ACC_FILE="$TMPDIR_LIST/all.json"
echo '[]' >"$ACC_FILE"

AWS_BASE=(--profile "$PROFILE" --region "$REGION" --output json)
NEXT_TOKEN=""
while true; do
  PAGE_ARGS=(logs describe-log-groups "${AWS_BASE[@]}")
  if [[ -n "$PREFIX" ]]; then
    PAGE_ARGS+=(--log-group-name-prefix "$PREFIX")
  fi
  if [[ -n "$NEXT_TOKEN" ]]; then
    PAGE_ARGS+=(--next-token "$NEXT_TOKEN")
  fi
  aws "${PAGE_ARGS[@]}" >"$PAGE_FILE"
  # -n: do not read stdin (empty stdin would yield no output)
  jq -nc --slurpfile acc "$ACC_FILE" --slurpfile page "$PAGE_FILE" \
    '$acc[0] + ($page[0].logGroups // [])' >"$TMPDIR_LIST/merged.json"
  mv "$TMPDIR_LIST/merged.json" "$ACC_FILE"
  NEXT_TOKEN="$(jq -r '.nextToken // empty' "$PAGE_FILE")"
  [[ -z "$NEXT_TOKEN" ]] && break
done

if [[ "$JSON" -eq 1 ]]; then
  RESULT="$(jq -c '{logGroups: ., count: length}' "$ACC_FILE")"
else
  COUNT="$(jq 'length' "$ACC_FILE")"
  NAMES="$(jq -r '.[].logGroupName' "$ACC_FILE" | sort)"
  PREFIX_NOTE=""
  if [[ -n "$PREFIX" ]]; then
    PREFIX_NOTE="  prefix=${PREFIX}"
  fi
  RESULT="$(printf '# %s log group(s)  profile=%s  region=%s%s\n%s\n' \
    "$COUNT" "$PROFILE" "$REGION" "$PREFIX_NOTE" "$NAMES")"
fi

if [[ -n "$OUTPUT" ]]; then
  printf '%s\n' "$RESULT" >"$OUTPUT"
  echo "Wrote $OUTPUT" >&2
else
  printf '%s\n' "$RESULT"
fi
