#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
case "${1:-core}" in
  core)
    swift test --package-path Packages/MeridianCore --scratch-path .build/core \
      --cache-path .build/swift-cache --config-path .build/swift-config --security-path .build/swift-security
    ;;
  native)
    xcodebuild -project Meridian.xcodeproj -scheme Meridian -configuration Debug \
      -derivedDataPath .build/xcode-tests -destination 'platform=macOS' \
      -onlyUsePackageVersionsFromResolvedFile \
      -resultBundlePath ".build/native-$(date +%Y%m%d-%H%M%S).xcresult" \
      -only-testing:MeridianTests/CapturingTextStorageTests CODE_SIGNING_ALLOWED=NO test
    ;;
  native-s2|native-s3|native-s4)
    xcodebuild -project Meridian.xcodeproj -scheme Meridian -configuration Debug \
      -derivedDataPath .build/xcode-tests -destination 'platform=macOS' \
      -onlyUsePackageVersionsFromResolvedFile \
      -resultBundlePath ".build/workspace-native-$(date +%Y%m%d-%H%M%S).xcresult" \
      -only-testing:MeridianTests \
      -skip-testing:MeridianTests/NativeProbeTests/testVisibleLayoutAndEditingWorkloadsRecordTwentyReleaseSamples \
      CODE_SIGNING_ALLOWED=NO test
    ;;
  native-s0|native-s0-check)
    task_extra=()
    if [[ "${1}" == native-s0-check ]]; then
      task_extra=("-skip-testing:MeridianTests/NativeProbeTests/testVisibleLayoutAndEditingWorkloadsRecordTwentyReleaseSamples")
    fi
    task_arch="$(uname -m)"
    xcodebuild -project Meridian.xcodeproj -scheme Meridian -configuration Release \
      -derivedDataPath .build/xcode-s0-fresh \
      -onlyUsePackageVersionsFromResolvedFile \
      -destination "platform=macOS,arch=$task_arch" \
      -resultBundlePath ".build/s0-native-$(date +%Y%m%d-%H%M%S).xcresult" \
      -only-testing:MeridianTests "${task_extra[@]}" ARCHS="$task_arch" ONLY_ACTIVE_ARCH=YES \
      ENABLE_TESTABILITY=YES CODE_SIGNING_ALLOWED=NO test
    ;;
  ui)
    xcodebuild -project Meridian.xcodeproj -scheme Meridian -configuration Debug \
      -derivedDataPath .build/xcode-tests -destination 'platform=macOS' \
      -onlyUsePackageVersionsFromResolvedFile \
      -only-testing:MeridianUITests CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- test
    ;;
  *) echo 'Usage: scripts/test.sh [core|native|native-s2|native-s3|native-s4|native-s0|native-s0-check|ui]' >&2; exit 2 ;;
esac
