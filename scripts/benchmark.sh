#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
swift build -c release --product MeridianBenchmarks --package-path Packages/MeridianCore \
  --scratch-path .build/core --cache-path .build/swift-cache \
  --config-path .build/swift-config --security-path .build/swift-security
.build/core/release/MeridianBenchmarks --output "${1:-.build/probe-results/s5-core-performance.json}"
