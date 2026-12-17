#!/usr/bin/env bash
# Ensure AWS CLI is available; install via Homebrew on macOS if missing.
set -euo pipefail

if command -v aws >/dev/null 2>&1; then
  echo "AWS CLI OK: $(command -v aws) ($(aws --version 2>&1 | head -1))"
  exit 0
fi

echo "AWS CLI not found. Attempting install..." >&2

case "$(uname -s)" in
  Darwin)
    if ! command -v brew >/dev/null 2>&1; then
      echo "error: Homebrew not found. Install Homebrew first: https://brew.sh" >&2
      echo "Then run: brew install awscli" >&2
      exit 1
    fi
    brew install awscli
    ;;
  Linux)
    if command -v brew >/dev/null 2>&1; then
      brew install awscli
    elif command -v apt-get >/dev/null 2>&1; then
      sudo apt-get update && sudo apt-get install -y awscli
    elif command -v yum >/dev/null 2>&1; then
      sudo yum install -y awscli
    else
      echo "error: no supported package manager found. Install AWS CLI manually:" >&2
      echo "  https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html" >&2
      exit 1
    fi
    ;;
  *)
    echo "error: unsupported OS $(uname -s). Install AWS CLI manually:" >&2
    echo "  https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html" >&2
    exit 1
    ;;
esac

# Homebrew may install to /opt/homebrew/bin — refresh PATH for current shell consumers
if [[ -x /opt/homebrew/bin/aws ]]; then
  export PATH="/opt/homebrew/bin:$PATH"
elif [[ -x /usr/local/bin/aws ]]; then
  export PATH="/usr/local/bin:$PATH"
fi

if ! command -v aws >/dev/null 2>&1; then
  echo "error: awscli install finished but 'aws' still not on PATH. Open a new terminal or add Homebrew to PATH." >&2
  exit 1
fi

echo "AWS CLI installed: $(command -v aws) ($(aws --version 2>&1 | head -1))"
