#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
task_arch="$(uname -m)"
mkdir -p .build/probe-results
rm -f .build/probe-results/s5-native-performance.json
TEST_RUNNER_MERIDIAN_NATIVE_METRICS_OUTPUT="$task_root/.build/probe-results/s5-native-performance.json" \
xcodebuild -project Meridian.xcodeproj -scheme Meridian -configuration Release \
  -derivedDataPath .build/xcode-metrics -destination "platform=macOS,arch=$task_arch" \
  -onlyUsePackageVersionsFromResolvedFile \
  -resultBundlePath ".build/native-metrics-$(date +%Y%m%d-%H%M%S).xcresult" \
  -only-testing:MeridianTests/WorkspaceTests/testS5ReleaseNativeMeasurements \
  -only-testing:MeridianTests/WorkspaceTests/testHundredTabsSidebarFitsAllRowsAndScrollsToLast \
  -only-testing:MeridianTests/WorkspaceTests/testThreeTabsRemainPackedInOrderAcrossSelectionAndResize \
  -only-testing:MeridianTests/WorkspaceTests/testTabAndSearchNavigationKeepSelectionAndActiveIndicatorInSync \
  ARCHS="$task_arch" ONLY_ACTIVE_ARCH=YES ENABLE_TESTABILITY=YES CODE_SIGNING_ALLOWED=NO test
test -s .build/probe-results/s5-native-performance.json
