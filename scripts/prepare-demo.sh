#!/bin/bash
# Prepare and build the legacy voice demo.
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"
mode="${1:-}"
if [ "$#" -gt 1 ] || { [ -n "$mode" ] && [ "$mode" != --prepare-only ]; }; then
    exec bash scripts/prepare-app.sh "$@"
fi
bash scripts/prepare-app.sh --prepare-only
for model_name in tiny base large-v3-turbo-q5_0; do
    bash scripts/prepare-whisper.sh "$model_name"
done
if [ "$#" -eq 0 ]; then
    exec python3 scripts/make-demo.py
fi
