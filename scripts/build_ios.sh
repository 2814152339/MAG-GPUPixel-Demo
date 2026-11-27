#!/bin/bash
# Build a real iPhone arm64 app without Apple credentials. No signing/export step.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/.build"
ARTIFACTS="$BUILD/artifacts"
mkdir -p "$ARTIFACTS"
# A failed retry must never upload a successful IPA from an earlier invocation.
rm -f "$ARTIFACTS/GPUPixelDemo-iPhone-unsigned.ipa" \
  "$ARTIFACTS/metadata.json" "$ARTIFACTS/SHA256SUMS.txt"
exec > >(tee "$ARTIFACTS/build.log") 2>&1
trap 'code=$?; if [ "$code" -ne 0 ]; then echo "BUILD FAILED (exit $code); no successful build is claimed."; fi' EXIT

if [ "$(uname -s)" != Darwin ]; then
  echo "Requires macOS and Xcode with the iPhoneOS SDK. Windows cannot compile this target."
  exit 1
fi

VERSION=1.3.1
ZIP_SHA256=98a648e4ac6f1b41caf20b5f45426aade7bf7f5a4384918a6ac0e8a4fe51a7e9
URL="https://github.com/pixpark/gpupixel/releases/download/v$VERSION/gpupixel_ios_arm64.zip"
DEPS="$BUILD/deps/gpupixel-$VERSION-ios-arm64"
ZIP="$BUILD/deps/gpupixel_ios_arm64-v$VERSION.zip"
STAGING="$BUILD/package"
APP="$STAGING/Payload/GPUPixelDemo.app"
IPA="$ARTIFACTS/GPUPixelDemo-iPhone-unsigned.ipa"
export ROOT ARTIFACTS APP IPA VERSION ZIP_SHA256 URL

for source in ios/main.mm ios/PixelEngine.mm ios/Info.plist; do
  test -f "$ROOT/$source" || { echo "Missing source: $source"; exit 1; }
done
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
CLANG="$(xcrun --sdk iphoneos --find clang++)"
{
  date -u '+Build UTC: %Y-%m-%dT%H:%M:%SZ'
  sw_vers
  uname -a
  xcode-select -p
  xcodebuild -version
  "$CLANG" --version
  echo "iPhoneOS SDK: $SDK"
  echo "Runner image: ${ImageOS:-unknown} ${ImageVersion:-unknown}"
} | tee "$ARTIFACTS/environment.txt"

mkdir -p "$BUILD/deps" "$DEPS"
python3 - "$APP" "$STAGING" <<'PY'
import pathlib, shutil, sys
app, staging = map(lambda value: pathlib.Path(value).resolve(), sys.argv[1:])
assert app == staging / 'Payload' / 'GPUPixelDemo.app', 'Unexpected staging target'
if app.exists():
    shutil.rmtree(app)
(app / 'Frameworks').mkdir(parents=True)
PY
if [ ! -f "$ZIP" ]; then
  curl --fail --location --retry 3 --connect-timeout 30 --max-time 180 "$URL" -o "$ZIP"
fi
echo "$ZIP_SHA256  $ZIP" | shasum -a 256 -c -
unzip -tq "$ZIP"
# Python preserves the ZIP hierarchy and rejects traversal entries.
python3 - "$ZIP" "$DEPS" <<'PY'
import pathlib, sys, zipfile
target = pathlib.Path(sys.argv[2]).resolve()
with zipfile.ZipFile(sys.argv[1]) as archive:
    for entry in archive.infolist():
        if not (target / entry.filename).resolve().is_relative_to(target):
            raise SystemExit('Unsafe dependency ZIP path')
    archive.extractall(target)
PY

FRAMEWORK="$DEPS/lib/gpupixel.framework"
test -f "$FRAMEWORK/gpupixel"
test -f "$DEPS/include/gpupixel/gpupixel.h"
ditto "$FRAMEWORK" "$APP/Frameworks/gpupixel.framework"
# The upstream framework may have an ad-hoc signature. Remove it only from our
# packaged copy: the IPA is intentionally unsigned and must be re-signed later.
if codesign -d "$APP/Frameworks/gpupixel.framework" >/dev/null 2>&1; then
  codesign --remove-signature "$APP/Frameworks/gpupixel.framework"
fi
# Remove only the copied dependency's obsolete resource seal, never upstream.
python3 - "$APP" <<'PY'
import pathlib, shutil, sys
app = pathlib.Path(sys.argv[1]).resolve()
seal = app / 'Frameworks/gpupixel.framework/_CodeSignature'
assert seal.resolve().is_relative_to(app), 'Unexpected signature resource path'
if seal.exists():
    shutil.rmtree(seal)
PY
cp "$ROOT/ios/Info.plist" "$APP/Info.plist"
plutil -lint "$APP/Info.plist"
printf 'APPL????' > "$APP/PkgInfo"
# Keep original PNG bytes: Xcode PNG optimization can invert lookup colors.
for resources in res models; do
  if [ -d "$DEPS/$resources" ]; then
    ditto "$DEPS/$resources" "$APP/$resources"
  fi
done
if [ -d "$ROOT/ios/Resources" ]; then
  ditto "$ROOT/ios/Resources" "$APP/Resources"
fi
if [ -d "$ROOT/vendor" ]; then
  ditto "$ROOT/vendor" "$APP/ThirdPartyNotices"
fi
mkdir -p "$APP/ThirdPartyNotices"
for notice in LICENSE-GPUPIXEL.txt THIRD_PARTY_NOTICES.txt; do
  test -f "$ROOT/$notice" || { echo "Missing third-party notice: $notice"; exit 1; }
  cp "$ROOT/$notice" "$APP/ThirdPartyNotices/$notice"
done
if [ -f "$ROOT/LICENSE" ]; then
  cp "$ROOT/LICENSE" "$APP/LICENSE.txt"
fi

echo 'Compiling iPhoneOS arm64 executable (no signing)...'
"$CLANG" -std=c++17 -fobjc-arc -O2 -DNDEBUG \
  -target arm64-apple-ios15.0 -isysroot "$SDK" \
  -miphoneos-version-min=15.0 -I "$DEPS/include" -I "$ROOT/ios" \
  -F "$DEPS/lib" "$ROOT/ios/main.mm" "$ROOT/ios/PixelEngine.mm" \
  -framework gpupixel -framework UIKit -framework Foundation \
  -framework PhotosUI -framework Photos -framework UniformTypeIdentifiers \
  -framework AVFoundation -framework CoreMedia -framework CoreVideo \
  -framework CoreGraphics -framework ImageIO -framework QuartzCore \
  -framework OpenGLES -framework Metal -framework CoreML \
  -Wl,-rpath,@executable_path/Frameworks -Wl,-no_adhoc_codesign \
  -o "$APP/GPUPixelDemo"
chmod 755 "$APP/GPUPixelDemo" "$APP/Frameworks/gpupixel.framework/gpupixel"

file "$APP/GPUPixelDemo" "$APP/Frameworks/gpupixel.framework/gpupixel" \
  | tee "$ARTIFACTS/file-types.txt"
{
  otool -L "$APP/GPUPixelDemo"
  otool -L "$APP/Frameworks/gpupixel.framework/gpupixel"
} | tee "$ARTIFACTS/dependencies.txt"
{
  otool -l "$APP/GPUPixelDemo"
  otool -l "$APP/Frameworks/gpupixel.framework/gpupixel"
} > "$ARTIFACTS/load-commands.txt"

python3 <<'PY'
import datetime, hashlib, json, os, pathlib, plistlib, struct, subprocess, zipfile

app = pathlib.Path(os.environ['APP'])
artifacts = pathlib.Path(os.environ['ARTIFACTS'])

def inspect_macho(path, expected_type):
    data = path.read_bytes()
    magic, cpu, subtype, kind, count, cmdsize, flags, reserved = struct.unpack_from('<8I', data)
    assert magic == 0xfeedfacf, f'Not a thin 64-bit Mach-O: {path}'
    assert cpu == 0x100000c, f'Not arm64: {path}'
    assert kind == expected_type, f'Unexpected Mach-O file type: {path}: {kind}'
    offset, version, rpaths, signed = 32, None, [], False
    for _ in range(count):
        command, size = struct.unpack_from('<2I', data, offset)
        assert size >= 8 and offset + size <= len(data), 'Invalid Mach-O load command'
        if command == 0x32:  # LC_BUILD_VERSION
            platform, minimum, sdk, tools = struct.unpack_from('<4I', data, offset + 8)
            version = {'platform': platform, 'minos': minimum, 'sdk': sdk,
                       'version_command': 'LC_BUILD_VERSION'}
        if command == 0x25:  # LC_VERSION_MIN_IPHONEOS: legitimate legacy device library
            minimum, sdk = struct.unpack_from('<2I', data, offset + 8)
            version = {'platform': 2, 'minos': minimum, 'sdk': sdk,
                       'version_command': 'LC_VERSION_MIN_IPHONEOS'}
        if command == 0x8000001c:  # LC_RPATH
            start = struct.unpack_from('<I', data, offset + 8)[0]
            rpaths.append(data[offset + start:offset + size].split(b'\0', 1)[0].decode())
        if command == 0x1d:  # LC_CODE_SIGNATURE
            signed = True
        offset += size
    assert version and version['platform'] == 2, f'Not iOS device platform 2: {path}'
    assert not signed, f'Unexpected code signature in unsigned package: {path}'
    return {'arch': 'arm64', 'file_type': kind, 'rpaths': rpaths, **version}

main = inspect_macho(app / 'GPUPixelDemo', 2)
framework = inspect_macho(app / 'Frameworks/gpupixel.framework/gpupixel', 6)
assert main['version_command'] == 'LC_BUILD_VERSION', 'App must use modern iOS device build metadata'
assert main['minos'] == (15 << 16), f'Expected iOS 15.0 minimum: {main}'
assert framework['minos'] <= main['minos'], 'Dependency requires newer iOS than app'
assert '@executable_path/Frameworks' in main['rpaths'], 'Missing runtime framework search path'
with (app / 'Info.plist').open('rb') as stream:
    info = plistlib.load(stream)
assert info['CFBundleExecutable'] == 'GPUPixelDemo'
assert info['CFBundlePackageType'] == 'APPL'
assert info['MinimumOSVersion'] == '15.0'
assert not (app / 'embedded.mobileprovision').exists(), 'Unexpected provisioning profile'

dependencies = (artifacts / 'dependencies.txt').read_text()
assert '@rpath/gpupixel.framework/gpupixel' in dependencies, 'Missing GPUPixel dynamic dependency'
for line in dependencies.splitlines():
    if not line.startswith('\t'):
        continue
    name = line.strip().split(' (', 1)[0]
    assert name.startswith(('/System/Library/', '/usr/lib/', '@rpath/gpupixel.framework/')), \
        f'Unpackaged dependency: {name}'

ipa = pathlib.Path(os.environ['IPA'])
# Overwrite a previous build rather than appending stale ZIP members.
with zipfile.ZipFile(ipa, 'w', zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
    for path in sorted(app.rglob('*')):
        if path.is_file():
            archive.write(path, path.relative_to(app.parent.parent))
with zipfile.ZipFile(ipa) as archive:
    assert archive.testzip() is None, 'IPA CRC validation failed'
    assert 'Payload/GPUPixelDemo.app/GPUPixelDemo' in archive.namelist()
    assert 'Payload/GPUPixelDemo.app/Frameworks/gpupixel.framework/gpupixel' in archive.namelist()

metadata = {
    'built_at_utc': datetime.datetime.now(datetime.timezone.utc).isoformat(),
    'git_commit': os.environ.get('GITHUB_SHA', 'local-build'),
    'upstream_version': os.environ['VERSION'],
    'upstream_url': os.environ['URL'],
    'upstream_sha256': os.environ['ZIP_SHA256'],
    'app': main, 'framework': framework,
    'signature': 'unsigned; requires local re-signing before installation',
    'validation': 'Mach-O/device/arm64/minimum OS/dependencies/ZIP CRC; not a device runtime test',
    'runtime_tested': False,
    'xcode': subprocess.check_output(['xcodebuild', '-version'], text=True).strip(),
    'ipa_bytes': ipa.stat().st_size,
    'ipa_sha256': hashlib.sha256(ipa.read_bytes()).hexdigest(),
}
(artifacts / 'metadata.json').write_text(json.dumps(metadata, indent=2) + '\n')
(artifacts / 'SHA256SUMS.txt').write_text(f"{metadata['ipa_sha256']}  {ipa.name}\n")
print(json.dumps(metadata, indent=2))
PY
unzip -tq "$IPA"
echo "Built unsigned iPhone IPA: $IPA"
echo 'Compilation/package checks passed. Installation, rendering, and camera require a signed device test.'
