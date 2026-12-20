#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/cache
targets=(Unit)
if [[ "${1:-}" == --network ]]; then targets+=(Network); fi
if [[ "${1:-}" == --loopback ]]; then targets+=(Network Output Integration); fi
for test in "${targets[@]}"; do
    xcrun swiftc -module-name "MicTest$test" -swift-version 5 -module-cache-path .build/cache -target "$(uname -m)-apple-macos13.0" \
        Sources/{Transport,Audio,Session}.swift "Tests/$test.swift" -o ".build/$test"
    ".build/$test"
done
