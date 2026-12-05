#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
base=${1:-$(git merge-base HEAD origin/main 2>/dev/null || git rev-list --max-parents=0 HEAD | tail -1)}
venv=build/comment-lint
if [[ ! -x "$venv/bin/python" ]]; then
  python3 -m venv "$venv"
  "$venv/bin/python" -m pip install --quiet -r scripts/comment-lint-requirements.txt
fi
status=0
"$venv/bin/python" -B scripts/comment-lint.py --base "$base" || status=1
"$venv/bin/python" -B scripts/style-lint.py --base "$base" || status=1
python3 -B scripts/docs-lint.py || status=1
exit "$status"
