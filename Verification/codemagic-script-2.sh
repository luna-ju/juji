set -euo pipefail
xcodebuild build \
  -project Juji.xcodeproj \
  -scheme Juji \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$CM_BUILD_DIR/build" \
  TARGETED_DEVICE_FAMILY=1 \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  'CODE_SIGN_IDENTITY=' \
  'DEVELOPMENT_TEAM=' \
  2>&1 | tee output/diagnostics/xcodebuild.log
APP_PATH=$(find "$CM_BUILD_DIR/build/Build/Products/Release-iphoneos" -maxdepth 1 -name "*.app" | head -1)
echo "App: $APP_PATH"
test -n "$APP_PATH"
# 测试代码不得进正式包
if find "$APP_PATH" \( -iname "*XCTest*" -o -iname "*TestRunner*" -o -iname "*Probes*" \) | grep -q .; then
  echo "Test artifacts leaked into app bundle" >&2
  find "$APP_PATH" \( -iname "*XCTest*" -o -iname "*TestRunner*" -o -iname "*Probes*" \) >&2
  exit 1
fi
mkdir -p "$CM_BUILD_DIR/stage/Payload"
/usr/bin/ditto "$APP_PATH" "$CM_BUILD_DIR/stage/Payload/$(basename "$APP_PATH")"
(cd "$CM_BUILD_DIR/stage" && /usr/bin/zip -qry "$CM_BUILD_DIR/output/Juji-unsigned.ipa" Payload)
/usr/bin/unzip -tq "$CM_BUILD_DIR/output/Juji-unsigned.ipa"
ls -l "$CM_BUILD_DIR/output/Juji-unsigned.ipa" | tee output/diagnostics/ipa-size.txt
export STAGED_APP="$CM_BUILD_DIR/stage/Payload/$(basename "$APP_PATH")"
python3 - <<'PY'
import json, os, pathlib, plistlib
app = pathlib.Path(os.environ['STAGED_APP'])
info = plistlib.loads((app / 'Info.plist').read_bytes())
def require(cond, msg):
    if not cond:
        raise SystemExit(msg)
require(info.get('CFBundleIdentifier') == os.environ['EXPECTED_BUNDLE_ID'], 'Bundle ID mismatch')
require(info.get('MinimumOSVersion') == '26.0', f"MinimumOSVersion={info.get('MinimumOSVersion')}")
require(info.get('UIDeviceFamily') == [1], 'UIDeviceFamily must be [1]')
require(not (app / 'embedded.mobileprovision').exists(), 'Unexpected provisioning profile')
report = {k: info.get(k) for k in ('CFBundleIdentifier', 'CFBundleShortVersionString',
          'CFBundleVersion', 'MinimumOSVersion', 'UIDeviceFamily')}
pathlib.Path('output/diagnostics/validation.json').write_text(json.dumps(report, indent=2) + '\n')
print(json.dumps(report, indent=2))
PY
(cd output && /usr/bin/shasum -a 256 Juji-unsigned.ipa > Juji-unsigned.ipa.sha256)
