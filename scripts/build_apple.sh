#!/bin/bash
# Build the Apple artifacts for Soty on a Mac.
#
#   ./scripts/build_apple.sh              # unsigned macOS/iOS + simulator
#   TEAM_ID=ABCDE12345 ./scripts/build_apple.sh
#
# Everything lands in build-artifacts/ next to the Android release files:
#   Soty.app, soty-macos.zip, Soty-simulator.app,
#   Soty-ios-unsigned.app, soty-ios-unsigned.ipa, build.log
#
# A release build needs Xcode (not just the command line tools) and enough
# free disk space; the script stops early instead of failing halfway.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OUT="${SOTY_ARTIFACTS:-$ROOT/build-artifacts}"
mkdir -p "$OUT"
LOG="$OUT/build.log"
exec > >(tee -a "$LOG") 2>&1

fail() {
	echo "ERROR: $*" >&2
	exit 1
}

[ "$(uname -s)" = "Darwin" ] ||
	fail "Apple targets build only on macOS; this is $(uname -s)"
command -v flutter >/dev/null 2>&1 ||
	fail "Flutter is not on PATH (export PATH=\"\$HOME/development/flutter/bin:\$PATH\")"
command -v xcodebuild >/dev/null 2>&1 ||
	fail "Xcode is not installed"
xcodebuild -version | head -1
flutter --version | head -1

free_gb="$(df -g "$ROOT" | awk 'NR==2 {print $4}')"
if [ -n "$free_gb" ] && [ "$free_gb" -lt 5 ]; then
	fail "need at least 5 GB free, $free_gb GB available"
fi

echo "== pub get =="
flutter pub get

echo "== analyze and tests =="
flutter analyze --no-pub
flutter test --no-pub

echo "== macOS =="
flutter build macos --release
MAC_APP="$ROOT/build/macos/Build/Products/Release/Soty.app"
[ -d "$MAC_APP" ] || fail "macOS app not found at $MAC_APP"
rm -rf "$OUT/Soty.app"
cp -R "$MAC_APP" "$OUT/Soty.app"
rm -f "$OUT/soty-macos.zip"
( cd "$OUT" && ditto -c -k --sequesterRsrc --keepParent "Soty.app" soty-macos.zip )

echo "== iOS simulator =="
flutter build ios --simulator --debug
SIM_APP="$ROOT/build/ios/iphonesimulator/Runner.app"
[ -d "$SIM_APP" ] || fail "simulator app not found at $SIM_APP"
rm -rf "$OUT/Soty-simulator.app"
cp -R "$SIM_APP" "$OUT/Soty-simulator.app"

echo "== iOS device (unsigned) =="
flutter build ios --release --no-codesign
DEV_APP="$ROOT/build/ios/iphoneos/Runner.app"
[ -d "$DEV_APP" ] || fail "device app not found at $DEV_APP"
rm -rf "$OUT/Soty-ios-unsigned.app"
cp -R "$DEV_APP" "$OUT/Soty-ios-unsigned.app"

ipa_stage="$(mktemp -d)"
trap 'rm -rf "$ipa_stage"' EXIT
mkdir -p "$ipa_stage/Payload"
cp -R "$DEV_APP" "$ipa_stage/Payload/Runner.app"
rm -f "$OUT/soty-ios-unsigned.ipa"
( cd "$ipa_stage" && zip -qry "$OUT/soty-ios-unsigned.ipa" Payload )

if [ -n "${TEAM_ID:-}" ]; then
	echo "== iOS signed (team $TEAM_ID) =="
	flutter build ipa --release --export-method development
	for ipa in "$ROOT"/build/ios/ipa/*.ipa; do
		[ -f "$ipa" ] || continue
		cp "$ipa" "$OUT/$(basename "$ipa")"
	done
fi

echo
echo "artifacts in $OUT"
ls -lh "$OUT" | sed -n '2,12p'
