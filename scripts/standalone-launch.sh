#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
mkdir -p .build/probe-results
swift Probes/NativeEditorProbe/StandaloneLaunchProbe.swift "$@" > .build/probe-results/standalone-launch.json
cat .build/probe-results/standalone-launch.json
