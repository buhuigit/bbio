#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
swift -module-cache-path .build/swift-resource-cache Probes/NativeEditorProbe/ResourceProbe.swift \
  "${1:-.build/xcode/Build/Products/Release/Meridian.app}" \
  "${2:-.build/probe-results/s5-empty-resources.json}"
