#!/bin/bash
# Independent real-GPU QA; it is not a prerequisite for producing the device IPA.
# Exit 77 means GPU unavailable, never a passing/covered test.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/.build/mac-gpu"
ARTIFACTS="$BUILD/artifacts"
mkdir -p "$ARTIFACTS"
rm -f "$ARTIFACTS/metrics.json" "$ARTIFACTS/before.png" "$ARTIFACTS/after.png"
exec > >(tee "$ARTIFACTS/test.log") 2>&1
trap 'code=$?; if [ "$code" -ne 0 ]; then echo "GPU QA DID NOT PASS (exit $code). See test.log/metrics.json; no simulated success."; fi' EXIT

if [ "$(uname -s)" != Darwin ]; then
  echo 'Unavailable: requires macOS, Xcode, and a real accelerated OpenGL context.'
  printf '%s\n' '{"status":"unavailable","reason":"Requires macOS/Xcode/OpenGL; no Windows GPU substitute was run."}' > "$ARTIFACTS/metrics.json"
  exit 77
fi

VERSION=1.3.1
ZIP_SHA256=a2ab89a7cb75ce42d2b0003467de9ce67c90a5b875bcce1aac2de36d43f92086
URL="https://github.com/pixpark/gpupixel/releases/download/v$VERSION/gpupixel_mac_Universal.zip"
DEPS="$BUILD/deps/gpupixel-$VERSION-mac"
ZIP="$BUILD/deps/gpupixel_mac_Universal-v$VERSION.zip"
mkdir -p "$DEPS"
if [ ! -f "$ZIP" ]; then
  curl --fail --location --retry 2 --connect-timeout 20 --max-time 180 "$URL" -o "$ZIP"
fi
test "$(stat -f%z "$ZIP")" = 16387557
echo "$ZIP_SHA256  $ZIP" | shasum -a 256 -c -
unzip -tq "$ZIP"
unzip -oq "$ZIP" -d "$DEPS"
test -f "$DEPS/include/gpupixel/gpupixel.h"
test -f "$DEPS/lib/gpupixel.framework/gpupixel"
for resource in lookup_gray lookup_origin lookup_skin lookup_light; do
  test -f "$DEPS/res/$resource.png"
done
SDK="$(xcrun --sdk macosx --show-sdk-path)"
CLANG="$(xcrun --sdk macosx --find clang++)"
{
  date -u '+Test UTC: %Y-%m-%dT%H:%M:%SZ'
  sw_vers
  uname -a
  xcodebuild -version
  "$CLANG" --version
  echo "Runner image: ${ImageOS:-unknown} ${ImageVersion:-unknown}"
  echo "Official Mac dependency SHA256: $ZIP_SHA256"
} > "$ARTIFACTS/environment.txt"

"$CLANG" -std=c++17 -fobjc-arc -O2 -DNDEBUG -isysroot "$SDK" \
  -mmacosx-version-min=13.0 -I "$DEPS/include" -I "$ROOT/ios" \
  -F "$DEPS/lib" "$ROOT/tests/mac_filter_smoke.mm" \
  -framework gpupixel -framework AppKit -framework Foundation -framework OpenGL \
  -framework AVFoundation -framework CoreMedia -framework CoreVideo \
  -framework CoreGraphics -framework QuartzCore \
  -Wl,-rpath,"$DEPS/lib" -o "$BUILD/mac_filter_smoke"
file "$BUILD/mac_filter_smoke" "$DEPS/lib/gpupixel.framework/gpupixel" > "$ARTIFACTS/binaries.txt"
otool -L "$BUILD/mac_filter_smoke" >> "$ARTIFACTS/binaries.txt"
printf '%s\n' '{"status":"in_progress","reason":"Compiled; actual GPU checks have not completed."}' > "$ARTIFACTS/metrics.json"
# Python only supervises a bounded execution. All pixels and verdicts come from
# the shared C++ pipeline in the real executable, not from this supervisor.
python3 - "$BUILD/mac_filter_smoke" "$DEPS" "$ARTIFACTS" <<'PY'
import json, pathlib, subprocess, sys
executable, resources, artifacts = sys.argv[1:]
metrics = pathlib.Path(artifacts) / 'metrics.json'
try:
    code = subprocess.run([executable, resources, artifacts], timeout=120).returncode
except subprocess.TimeoutExpired:
    code = 124
    metrics.write_text(json.dumps({'status': 'failed', 'reason': 'Actual GPU process timed out after 120 seconds.'}, indent=2))
else:
    current = json.loads(metrics.read_text())
    if code != 0 and current.get('status') == 'in_progress':
        current.update(status='failed', reason=f'Actual GPU process exited {code} before returning a verdict.')
        metrics.write_text(json.dumps(current, indent=2))
    if code == 0 and current.get('status') != 'passed':
        raise SystemExit('Executable exited zero without a passing real-GPU verdict.')
print(metrics.read_text())
raise SystemExit(code if code >= 0 else 1)
PY
