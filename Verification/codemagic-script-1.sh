set -euo pipefail
mkdir -p output/diagnostics
xcodebuild -version | tee output/diagnostics/xcode-version.txt
xcrun --sdk iphoneos --show-sdk-version | tee output/diagnostics/iphoneos-sdk.txt
git rev-parse HEAD | tee output/diagnostics/source-commit.txt
test -f Juji.xcodeproj/project.pbxproj
test -f Juji.xcodeproj/xcshareddata/xcschemes/Juji.xcscheme
grep -q "PRODUCT_BUNDLE_IDENTIFIER = $EXPECTED_BUNDLE_ID;" Juji.xcodeproj/project.pbxproj
# Probes.swift 已移出工程引用，不得进正式包
! grep -q "Probes.swift" Juji.xcodeproj/project.pbxproj
