#!/bin/sh
# Static code duplication scan across Swift sources (Sources/ and Widget/).
# Excludes Examples/ and Tests/ via .jscpd.json. Pass extra jscpd flags as
# needed, e.g. `scripts/check-duplication.sh --threshold 2`.
set -eu
cd "$(dirname "$0")/.."

if command -v jscpd >/dev/null 2>&1; then
    exec jscpd --config .jscpd.json "$@" Sources Widget
elif command -v npx >/dev/null 2>&1; then
    exec npx --yes jscpd --config .jscpd.json "$@" Sources Widget
else
    echo "error: jscpd or npx (Node.js) is required to run duplication analysis" >&2
    exit 1
fi
