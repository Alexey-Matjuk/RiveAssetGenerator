#!/usr/bin/env bash
# SwiftPM native test discovery on Linux requires Swift index data, even
# when every test currently uses Swift Testing. C/C++ index output remains off.
set -euo pipefail
native=false
scratch=""
previous=""
for arg in "$@"; do
    case "$previous" in
        --build-system) [[ "$arg" != native ]] || native=true ;;
        --scratch-path) scratch="$arg" ;;
    esac
    previous="$arg"
done
# The Swift source graph is ours; the pinned Apple SDK is a binary target.
if [[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 ]]; then
    set -- -Xswiftc -warnings-as-errors -Xswiftc -Xfrontend -Xswiftc -warn-long-function-bodies=150 -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=150 "$@"
fi
if [[ "$(uname -s)" == Linux && "$native" == true ]]; then
    test -n "$scratch"
    bin_path="$(swift build --build-system native --scratch-path "$scratch" --show-bin-path)"
    # Pass the index-store flag only to Swift, not Clang/ccache.
    exec swift test --disable-xctest "$@" -Xswiftc -index-store-path -Xswiftc "$bin_path/index/store"
fi
exec swift test --disable-xctest "$@"
