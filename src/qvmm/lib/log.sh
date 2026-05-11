#!/bin/bash
set -e

# Minimal logging helpers (Stage 2).

qvmm_log(){
  printf '%s\n' "$*" >&2
}
