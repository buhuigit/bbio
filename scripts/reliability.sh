#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
swift build --product MeridianReliability --package-path Packages/MeridianCore \
  --scratch-path .build/core --cache-path .build/swift-cache \
  --config-path .build/swift-config --security-path .build/swift-security
.build/core/debug/MeridianReliability --rounds "${1:-100}" --seed "${2:-20260930}" \
  --output "${3:-.build/probe-results/s1-reliability.json}"
