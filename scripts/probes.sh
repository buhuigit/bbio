#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
swift build -c release --product MeridianProbes --package-path Packages/MeridianCore \
  --scratch-path .build/probes --cache-path .build/swift-cache \
  --config-path .build/swift-config --security-path .build/swift-security
.build/probes/release/MeridianProbes --repetitions "${1:-20}" \
  --output "${2:-.build/probe-results/mechanisms.json}"
