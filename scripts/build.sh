#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
xcodebuild -project Meridian.xcodeproj -scheme Meridian -configuration Release \
  -derivedDataPath .build/xcode -destination 'generic/platform=macOS' \
  -onlyUsePackageVersionsFromResolvedFile \
  ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
lipo .build/xcode/Build/Products/Release/Meridian.app/Contents/MacOS/Meridian -verify_arch arm64 x86_64
mkdir -p .build/artifacts
{
  git rev-parse HEAD
  xcodebuild -version
  swift --version
  lipo -archs .build/xcode/Build/Products/Release/Meridian.app/Contents/MacOS/Meridian
} > .build/artifacts/BUILD_INFO.txt
ditto -c -k --sequesterRsrc --keepParent .build/xcode/Build/Products/Release/Meridian.app \
  .build/artifacts/Meridian-development-universal.zip
shasum -a 256 .build/artifacts/Meridian-development-universal.zip > .build/artifacts/SHA256SUMS.txt
