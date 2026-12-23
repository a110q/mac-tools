#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
tools="$(xcode-select -p)"
plugins="$tools/usr/lib/swift/host/plugins/testing"
if [[ -f "$plugins/libTestingMacros.dylib" && -x "$tools/usr/bin/swift-plugin-server" ]]; then
    exec swift test --disable-xctest -Xswiftc -external-plugin-path \
        -Xswiftc "$plugins#$tools/usr/bin/swift-plugin-server" "$@"
fi
exec swift test --disable-xctest "$@"
