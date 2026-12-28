#!/bin/zsh
# Runs the unit tests (a plain executable; see Sources/nesta-selftest/Harness.swift).
#   Scripts/test.sh [name-filter]
set -euo pipefail
ROOT="${0:A:h:h}"
[[ -z "${SDKROOT:-}" && -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]] && export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
swift build --package-path "$ROOT" --product nesta-selftest
"$(swift build --package-path "$ROOT" --show-bin-path)/nesta-selftest" "$@"
