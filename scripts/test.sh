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
      -resultBundlePath ".build/native-$(date +%Y%m%d-%H%M%S).xcresult" \
      -only-testing:MeridianTests CODE_SIGNING_ALLOWED=NO test
    ;;
  ui)
    xcodebuild -project Meridian.xcodeproj -scheme Meridian -configuration Debug \
      -derivedDataPath .build/xcode-tests -destination 'platform=macOS' \
      -only-testing:MeridianUITests CODE_SIGNING_ALLOWED=NO test
    ;;
  *) echo 'Usage: scripts/test.sh [core|native|ui]' >&2; exit 2 ;;
esac
