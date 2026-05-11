#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

command -v bats >/dev/null 2>&1 || {
  echo "error: bats is required (https://github.com/bats-core/bats-core)" >&2
  exit 127
}

exec bats "${ROOT_DIR}/tests/integration"
