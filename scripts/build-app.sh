#!/usr/bin/env bash
# Builds dist/BoltClip.app as a universal (arm64 + x86_64) macOS app bundle.
#   --install  replaces /Applications/BoltClip.app and launches it.
#   --package  creates dist/BoltClip-<version>.dmg, signed, Apple-notarized, and stapled.
#              Requires NOTARY_KEY_PATH, NOTARY_KEY_ID, and NOTARY_ISSUER_ID.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="BoltClip"
BUNDLE_ID="com.boltclip.app"
SIGN_IDENTITY="${BOLTCLIP_SIGN_IDENTITY:-Developer ID Application: yanhong wang (4WY64C2NPA)}"
ARCHS=(arm64 x86_64)
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/$APP_NAME.app"
INSTALLED="/Applications/$APP_NAME.app"

MODE="${1:-}"
case "$MODE" in
  "" | --install | --package) ;;
  *) echo "Usage: $0 [--install | --package]" >&2; exit 2 ;;
esac

VERSION="${VERSION:-$(git -C "$ROOT_DIR" describe --tags --match 'v[0-9]*' --abbrev=0 2>/dev/null || true)}"
VERSION="${VERSION#v}"
VERSION="${VERSION:-1.0.0}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Version '$VERSION' must be MAJOR.MINOR.PATCH" >&2
  exit 1
fi

if [[ "$MODE" == "--package" ]]; then
  : "${NOTARY_KEY_PATH:?--package requires NOTARY_KEY_PATH (.p8)}"
  : "${NOTARY_KEY_ID:?--package requires NOTARY_KEY_ID}"
  : "${NOTARY_ISSUER_ID:?--package requires NOTARY_ISSUER_ID}"
fi

identity_sha1() {
  security find-identity -v -p codesigning | awk -F'"' -v name="$1" \
    '$2 == name && $3 !~ /EXPIRED|REVOKED/ { split($1, f, " "); print f[2]; exit }'
}

IDENTITY="$(identity_sha1 "$SIGN_IDENTITY")"
SIGNED_WITH="$SIGN_IDENTITY"
if [[ -z "$IDENTITY" ]]; then
  if [[ "$MODE" == "--package" || -n "${CI:-}" ]]; then
    echo "FATAL: \"$SIGN_IDENTITY\" not found in keychain; release builds require Developer ID signing." >&2
    exit 1
  fi
  IDENTITY="-"
  SIGNED_WITH="ad-hoc"
fi

cd "$ROOT_DIR"

if [[ ! -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  swift "$ROOT_DIR/scripts/generate-icon.swift" "$ROOT_DIR/Resources/AppIcon.icns"
fi

EXTRA_BUILD_FLAGS=()
if swift build --help 2>&1 | grep -q -- '--build-system'; then
  EXTRA_BUILD_FLAGS+=(--build-system native)
fi

SLICES=()
for ARCH in "${ARCHS[@]}"; do
  SWIFT_CMD=(swift build -c release --product "$APP_NAME" --arch "$ARCH" "${EXTRA_BUILD_FLAGS[@]}")
  SLICE="$("${SWIFT_CMD[@]}" --show-bin-path)/$APP_NAME"
  rm -f "$SLICE"
  "${SWIFT_CMD[@]}"
  SLICES+=("$SLICE")
done

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
lipo -create "${SLICES[@]}" -output "$APP_DIR/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License. Copyright © 2026 DouwanTech.</string>
</dict>
</plist>
EOF

if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --options runtime --sign - "$APP_DIR"
else
  codesign --force --timestamp --options runtime --sign "$IDENTITY" "$APP_DIR"
fi
codesign --verify --deep --strict "$APP_DIR"
echo "Built $APP_DIR ($VERSION), signed with $SIGNED_WITH"

case "$MODE" in
  --install)
    pkill -x "$APP_NAME" 2>/dev/null || true
    rm -rf "$INSTALLED"
    ditto "$APP_DIR" "$INSTALLED"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALLED"
    open -g "$INSTALLED"
    echo "Installed and launched $INSTALLED"
    ;;
  --package)
    DMG="$DIST_DIR/$APP_NAME-$VERSION.dmg"
    STAGE="$(mktemp -d /tmp/boltclip-dmg.XXXXXX)"
    trap 'rm -rf "$STAGE"' EXIT

    mkdir -p "$STAGE/dmg"
    ditto "$APP_DIR" "$STAGE/dmg/$APP_NAME.app"
    ln -s /Applications "$STAGE/dmg/Applications"
    rm -f "$DMG"
    hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGE/dmg" -ov -format UDZO "$DMG" >/dev/null
    codesign --force --timestamp --sign "$IDENTITY" "$DMG"

    NOTARY=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
    xcrun notarytool submit "$DMG" "${NOTARY[@]}" --wait --output-format json > "$STAGE/notary.json"
    cat "$STAGE/notary.json"; echo
    if [[ "$(plutil -extract status raw -o - "$STAGE/notary.json")" != "Accepted" ]]; then
      xcrun notarytool log "$(plutil -extract id raw -o - "$STAGE/notary.json")" "${NOTARY[@]}" >&2 || true
      exit 1
    fi
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl --assess --type open --context context:primary-signature -vv "$DMG"
    spctl --assess --type execute -vv "$APP_DIR"
    shasum -a 256 "$DMG"
    echo "Packaged and notarized $DMG"
    ;;
esac
