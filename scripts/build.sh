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
task_package=.build/distribution/Meridian-development
rm -rf "$task_package"
mkdir -p "$task_package/licenses"
ditto .build/xcode/Build/Products/Release/Meridian.app "$task_package/Meridian.app"
cp LICENSE docs/USER_GUIDE.md docs/DATA_AND_PRIVACY.md docs/DEVELOPMENT_RELEASE.md .build/artifacts/BUILD_INFO.txt "$task_package/"
cp docs/licenses/* "$task_package/licenses/"
ditto -c -k --sequesterRsrc --keepParent "$task_package" \
  .build/artifacts/Meridian-development-universal.zip
task_zip_bytes="$(stat -f%z .build/artifacts/Meridian-development-universal.zip)"
echo "compressed_bytes=$task_zip_bytes" > .build/artifacts/PACKAGE_SIZE.txt
if (( task_zip_bytes > 40 * 1024 * 1024 )); then
  echo 'Development package exceeds the 40 MiB compressed size budget.' >&2
  exit 1
fi
(cd .build/artifacts && shasum -a 256 Meridian-development-universal.zip > SHA256SUMS.txt)
