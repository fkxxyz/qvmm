#!/bin/bash
set -e

# Legacy monolithic implementation copied from Stage 1 bin/qvmm.
# Stage 2 will progressively extract modules and reduce this file.

# NOTE:
# - Repo root resolution and root execution guardrails are handled by src/qvmm/main.sh.
# - vm_status is declared globally by src/qvmm/main.sh.

source "$SHELLDIR/src/qvmm/legacy/monolith_body.sh"
