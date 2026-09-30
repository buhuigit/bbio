#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
xcodebuild -project Meridian.xcodeproj -scheme Meridian -configuration Release \
  -derivedDataPath .build/xcode -destination 'generic/platform=macOS' \
  ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
mkdir -p .build/artifacts
ditto -c -k --sequesterRsrc --keepParent .build/xcode/Build/Products/Release/Meridian.app \
  .build/artifacts/Meridian-S0-universal.zip
shasum -a 256 .build/artifacts/Meridian-S0-universal.zip > .build/artifacts/SHA256SUMS.txt
