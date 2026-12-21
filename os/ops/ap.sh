#!/usr/bin/env bash
# ap.sh: print ONE numbered digest of pending action-table approvals + the exact terminal command for each. Read-only.
# See ap.py. Usage: ap.sh [--all] [--max N]
exec python3 -I "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ap.py" "$@"
