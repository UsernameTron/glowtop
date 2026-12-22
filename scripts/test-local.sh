#!/bin/bash
# SPEC.md §4.11 / §13.5: run the complete suite using Apple's installed Swift Testing.
set -euo pipefail

cd "$(dirname "$0")/.."

args=(test --disable-xctest)
if [[ -n "${GLOWTOP_SDK:-}" ]]; then
    args+=(--sdk "$GLOWTOP_SDK")
fi

# Command Line Tools 27 ships this plugin but does not discover its subdirectory.
# Full Xcode may discover it itself; loading the same installed library is safe there.
compiler_dir=$(dirname "$(xcrun --find swiftc)")
plugin="$(dirname "$compiler_dir")/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [[ -f "$plugin" ]]; then
    args+=(-Xswiftc -load-plugin-library -Xswiftc "$plugin")
fi

exec swift "${args[@]}" "$@"
