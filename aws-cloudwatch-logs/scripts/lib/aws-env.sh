#!/usr/bin/env bash
# Shared AWS profile/region resolution for this skill.
# Source from other scripts:  source "$(dirname "$0")/lib/aws-env.sh"
#
# resolve_aws_env [profile_override] [region_override]
#   - empty override => auto-detect
#   - on success: sets RESOLVED_PROFILE, RESOLVED_REGION and prints choice to stderr
#   - on failure: prints setup guidance and returns non-zero

_aws_env_print_setup() {
  cat >&2 <<'EOF'
error: no usable AWS profile configured.

Quick setup (do NOT commit secrets):
  1) Create ~/.aws/credentials
     [my-readonly]
     aws_access_key_id = <YOUR_KEY>
     aws_secret_access_key = <YOUR_SECRET>

  2) Create ~/.aws/config
     [profile my-readonly]
     region = us-east-1
     output = json

  3) Either:
       export AWS_PROFILE=my-readonly
     or pass:
       --profile my-readonly

  4) Verify:
       aws sts get-caller-identity
       # or: aws --profile my-readonly sts get-caller-identity

See SKILL.md 「新机器上手」 for full steps.
EOF
}

_aws_env_list_profiles() {
  if command -v aws >/dev/null 2>&1; then
    aws configure list-profiles 2>/dev/null || true
  fi
  # Fallback: parse credentials file section headers
  local cred="${AWS_SHARED_CREDENTIALS_FILE:-$HOME/.aws/credentials}"
  if [[ -f "$cred" ]]; then
    awk '
      /^[[:space:]]*\[/ {
        name=$0
        gsub(/^[[:space:]]*\[/, "", name)
        gsub(/\][[:space:]]*$/, "", name)
        gsub(/^profile[[:space:]]+/, "", name)
        if (name != "" && name != "default") print name
        if (name == "default") print "default"
      }
    ' "$cred"
  fi
}

_aws_env_unique_profiles() {
  _aws_env_list_profiles | awk 'NF' | sort -u
}

_aws_env_profile_exists() {
  local want="$1"
  _aws_env_unique_profiles | grep -Fxq -- "$want"
}

_aws_env_pick_profile() {
  local override="${1:-}"
  if [[ -n "$override" ]]; then
    if ! _aws_env_profile_exists "$override"; then
      echo "error: AWS profile '$override' not found in ~/.aws/credentials (or aws configure list-profiles)." >&2
      echo "Available profiles:" >&2
      _aws_env_unique_profiles | sed 's/^/  - /' >&2 || true
      _aws_env_print_setup
      return 1
    fi
    printf '%s\n' "$override"
    return 0
  fi

  if [[ -n "${AWS_PROFILE:-}" ]]; then
    if ! _aws_env_profile_exists "$AWS_PROFILE"; then
      echo "error: AWS_PROFILE='$AWS_PROFILE' is set but that profile does not exist." >&2
      echo "Available profiles:" >&2
      _aws_env_unique_profiles | sed 's/^/  - /' >&2 || true
      _aws_env_print_setup
      return 1
    fi
    printf '%s\n' "$AWS_PROFILE"
    return 0
  fi

  if [[ -n "${AWS_DEFAULT_PROFILE:-}" ]]; then
    if ! _aws_env_profile_exists "$AWS_DEFAULT_PROFILE"; then
      echo "error: AWS_DEFAULT_PROFILE='$AWS_DEFAULT_PROFILE' is set but that profile does not exist." >&2
      _aws_env_print_setup
      return 1
    fi
    printf '%s\n' "$AWS_DEFAULT_PROFILE"
    return 0
  fi

  local profiles=()
  local p
  while IFS= read -r p; do
    [[ -n "$p" ]] && profiles+=("$p")
  done < <(_aws_env_unique_profiles)

  if [[ ${#profiles[@]} -eq 0 ]]; then
    _aws_env_print_setup
    return 1
  fi

  if [[ ${#profiles[@]} -eq 1 ]]; then
    printf '%s\n' "${profiles[0]}"
    return 0
  fi

  # Prefer a single *readonly* match
  local readonly_hits=()
  for p in "${profiles[@]}"; do
    [[ "$p" == *readonly* ]] && readonly_hits+=("$p")
  done
  if [[ ${#readonly_hits[@]} -eq 1 ]]; then
    printf '%s\n' "${readonly_hits[0]}"
    return 0
  fi

  # Prefer default if present among many
  for p in "${profiles[@]}"; do
    if [[ "$p" == "default" ]]; then
      printf '%s\n' "default"
      return 0
    fi
  done

  echo "error: multiple AWS profiles found; cannot auto-pick." >&2
  echo "Set one explicitly, e.g.:" >&2
  echo "  export AWS_PROFILE=<name>" >&2
  echo "  # or pass --profile <name>" >&2
  echo "Available profiles:" >&2
  for p in "${profiles[@]}"; do
    echo "  - $p" >&2
  done
  return 1
}

_aws_env_pick_region() {
  local override="${1:-}"
  local profile="$2"

  if [[ -n "$override" ]]; then
    printf '%s\n' "$override"
    return 0
  fi
  if [[ -n "${AWS_REGION:-}" ]]; then
    printf '%s\n' "$AWS_REGION"
    return 0
  fi
  if [[ -n "${AWS_DEFAULT_REGION:-}" ]]; then
    printf '%s\n' "$AWS_DEFAULT_REGION"
    return 0
  fi

  local from_cfg=""
  if [[ -n "$profile" ]] && command -v aws >/dev/null 2>&1; then
    from_cfg="$(aws configure get region --profile "$profile" 2>/dev/null || true)"
  fi
  if [[ -n "$from_cfg" ]]; then
    printf '%s\n' "$from_cfg"
    return 0
  fi

  # Last resort — common default; caller may still override with --region
  printf '%s\n' "us-east-1"
}

# Validate credentials lightly (fail fast with guidance)
_aws_env_verify_identity() {
  local profile="$1"
  local region="$2"
  local out
  if ! out="$(aws sts get-caller-identity --profile "$profile" --region "$region" --output json 2>&1)"; then
    echo "error: AWS credentials for profile '$profile' failed authentication." >&2
    echo "$out" >&2
    echo >&2
    _aws_env_print_setup
    return 1
  fi
  local arn account
  arn="$(echo "$out" | jq -r '.Arn // empty' 2>/dev/null || true)"
  account="$(echo "$out" | jq -r '.Account // empty' 2>/dev/null || true)"
  if [[ -n "$arn" ]]; then
    echo "AWS identity OK: account=$account arn=$arn" >&2
  fi
}

resolve_aws_env() {
  local profile_override="${1:-}"
  local region_override="${2:-}"

  if ! command -v aws >/dev/null 2>&1; then
    echo "error: aws CLI not found. Run ensure-aws-cli.sh first (or: brew install awscli)." >&2
    return 1
  fi
  if ! command -v jq >/dev/null 2>&1; then
    echo "error: jq not found. Install with: brew install jq" >&2
    return 1
  fi

  RESOLVED_PROFILE="$(_aws_env_pick_profile "$profile_override")" || return 1
  RESOLVED_REGION="$(_aws_env_pick_region "$region_override" "$RESOLVED_PROFILE")" || return 1

  echo "Using AWS profile=$RESOLVED_PROFILE region=$RESOLVED_REGION" >&2
  _aws_env_verify_identity "$RESOLVED_PROFILE" "$RESOLVED_REGION" || return 1
}
