#!/bin/zsh
set -euo pipefail

ROOT=${0:A:h}
PRODUCT=Updater
BUNDLE="$ROOT/bin/$PRODUCT.bundle"
EXECUTABLE="$BUNDLE/Contents/MacOS/$PRODUCT"
PACKAGE="$ROOT/dist/Updater"

swift build --build-system native --package-path "$ROOT" --configuration release --arch arm64 --product "$PRODUCT"
BIN_PATH=$(swift build --build-system native --package-path "$ROOT" --configuration release --arch arm64 --show-bin-path)

rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS"
cp "$BIN_PATH/lib$PRODUCT.dylib" "$EXECUTABLE"
chmod 755 "$EXECUTABLE"
# The Notch SDK is a static library inside the binary, so there is no framework reference to rewrite.

cat > "$BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Updater</string>
    <key>CFBundleIdentifier</key>
    <string>com.michaelwiseman.vehla.updater.bundle</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Updater</string>
    <key>CFBundlePackageType</key>
    <string>BNDL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.5.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>NSPrincipalClass</key>
    <string>UpdaterPlugin</string>
</dict>
</plist>
PLIST

# Signed with your Developer ID (hardened runtime and a secure timestamp, as notarization needs) when this Mac has
# one; set VEHLA_SIGN_IDENTITY to choose another, or "-" to sign ad hoc. Without a Developer ID it signs ad hoc.
IDENTITY=${VEHLA_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/"Developer ID Application: / { print $2; exit }')}
if [[ -n "$IDENTITY" && "$IDENTITY" != "-" ]]; then
    codesign --force --sign "$IDENTITY" --options runtime --timestamp "$BUNDLE"
else
    codesign --force --sign - --timestamp=none "$BUNDLE"
fi
codesign --verify --strict "$BUNDLE"

# Notarized by Apple when VEHLA_NOTARY_PROFILE names a notarytool keychain profile, then the ticket is stapled so
# macOS needn't look it up online. Off unless asked for; a rejected or failed submission stops the build.
if [[ -n "${VEHLA_NOTARY_PROFILE:-}" ]]; then
    if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]]; then
        echo "Notarizing needs a Developer ID signature, and this build was signed ad hoc." >&2
        exit 1
    fi
    SUBMISSION=$(mktemp -d)/$PRODUCT.zip
    /usr/bin/ditto -c -k --keepParent "$BUNDLE" "$SUBMISSION"
    echo "Sending $PRODUCT to Apple for notarization…"
    RESULT=$(xcrun notarytool submit "$SUBMISSION" --keychain-profile "$VEHLA_NOTARY_PROFILE" --wait --timeout 30m \
        --output-format json) || { echo "$RESULT" >&2; rm -rf "${SUBMISSION:h}"; exit 1; }
    rm -rf "${SUBMISSION:h}"
    STATUS=$(print -r -- "$RESULT" | /usr/bin/plutil -extract status raw -o - - 2>/dev/null || echo unknown)
    if [[ "$STATUS" != "Accepted" ]]; then
        SUBMISSION_ID=$(print -r -- "$RESULT" | /usr/bin/plutil -extract id raw -o - - 2>/dev/null || true)
        echo "Apple didn't accept $PRODUCT ($STATUS)." >&2
        [[ -n "$SUBMISSION_ID" ]] && xcrun notarytool log "$SUBMISSION_ID" --keychain-profile "$VEHLA_NOTARY_PROFILE" >&2
        exit 1
    fi
    if xcrun stapler staple -q "$BUNDLE"; then
        echo "Notarized and stapled."
    else
        echo "Notarized. The ticket couldn't be stapled to this kind of bundle, so macOS checks it online instead."
    fi
fi

rm -rf "$PACKAGE"
mkdir -p "$PACKAGE/bin"
/usr/bin/install -m 644 "$ROOT/extension.json" "$PACKAGE/extension.json"
/usr/bin/ditto "$BUNDLE" "$PACKAGE/bin/$PRODUCT.bundle"

echo "Built and signed $BUNDLE"
echo "Install this folder in Vehla: $PACKAGE"
