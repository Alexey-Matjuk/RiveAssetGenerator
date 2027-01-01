#!/usr/bin/env bash
# Run source-level checks (no publishing).
set -euo pipefail
case "${1:-}" in
  -h|--help)
    echo "Usage: $0 [--offline]"
    echo "Run runtime-pin, Swift, SwiftPM resource and Gradle unit/plugin checks."
    echo "--offline: use cached Gradle dependencies."
    exit 0 ;;
  ""|--offline) ;;
  *) echo "Usage: $0 [--offline]" >&2; exit 2 ;;
esac
if [[ "$#" -gt 1 ]]; then echo "Usage: $0 [--offline]" >&2; exit 2; fi

cd "$(dirname "$0")/.."
python3 tools/check_rive_runtime.py
swift test --disable-xctest
./Tests/Smoke/swiftpm-resources.sh
"${GRADLE:-gradle}" -p gradle-plugin "$@" test validatePlugins
