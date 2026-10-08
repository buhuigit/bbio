#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
task_arch="$(uname -m)"
# Explicit opt-in; short samples do not satisfy the eight-hour exit criterion.
TEST_RUNNER_MERIDIAN_SOAK_SECONDS="${1:-28800}" \
TEST_RUNNER_MERIDIAN_SOAK_OUTPUT="$task_root/${2:-.build/probe-results/s5-native-soak.json}" \
xcodebuild -project Meridian.xcodeproj -scheme Meridian -configuration Debug \
  -derivedDataPath .build/xcode-s2 -destination "platform=macOS,arch=$task_arch" \
  -onlyUsePackageVersionsFromResolvedFile \
  -only-testing:MeridianTests/WorkspaceTests/testS5NativeLongSessionRecordsGrowthAndRecovery \
  ARCHS="$task_arch" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO test
