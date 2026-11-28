#!/bin/bash
# Builds "Little Tools.app" into ./build using only Swift Package Manager
# (needs Xcode 16+ or the Command Line Tools with Swift 6).
#   scripts/build.sh            build
#   scripts/build.sh --install  build and copy to /Applications
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)"

APP="build/Little Tools.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/LittleTools" "$APP/Contents/MacOS/LittleTools"
cp "$BIN/LittleToolsHelper" "$APP/Contents/MacOS/LittleToolsHelper"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/helper.sh "$APP/Contents/Resources/helper.sh"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

# Signing. An ad-hoc signature changes with every build, so macOS forgets the
# Accessibility and Automation permissions after each rebuild. Instead, sign
# with a self-signed certificate ("Little Tools Local") kept in the login
# keychain; it is created the first time. macOS asks once to let codesign use
# it (enter your login password and click Always Allow).
#   LT_ADHOC=1             use an ad-hoc signature instead
#   LT_SIGN_KEYCHAIN=path  keychain to use (CI uses a temporary one)
IDENTITY_NAME="Little Tools Local"
KEYCHAIN="${LT_SIGN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

find_identity() {
  security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null \
    | awk -v n="\"$IDENTITY_NAME\"" 'index($0, n) { print $2; exit }'
}

create_identity() {
  local tmp; tmp="$(mktemp -d)"
  cat > "$tmp/cert.cfg" <<'CFG'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Little Tools Local
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CFG
  # /usr/bin/openssl is LibreSSL; its .p12 format is one `security import` accepts.
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cfg" \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
    -name "$IDENTITY_NAME" -out "$tmp/id.p12" -passout pass:littletools
  security import "$tmp/id.p12" -k "$KEYCHAIN" -P littletools -T /usr/bin/codesign >/dev/null
  if [ -n "${LT_SIGN_KEYCHAIN_PASSWORD:-}" ]; then
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
      -k "$LT_SIGN_KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
  fi
  rm -rf "$tmp"
  echo "Created the signing certificate \"$IDENTITY_NAME\" in $KEYCHAIN"
}

SIGN="-"
if [ "${LT_ADHOC:-}" != "1" ]; then
  HASH="$(find_identity)"
  if [ -z "$HASH" ]; then create_identity || true; HASH="$(find_identity)"; fi
  if [ -n "$HASH" ]; then SIGN="$HASH"; else
    echo "warning: couldn't set up \"$IDENTITY_NAME\"; using an ad-hoc signature (permissions reset after each rebuild)" >&2
  fi
fi
KC_ARGS=()
[ "$SIGN" != "-" ] && KC_ARGS=(--keychain "$KEYCHAIN")
codesign --force --sign "$SIGN" ${KC_ARGS[@]+"${KC_ARGS[@]}"} "$APP/Contents/MacOS/LittleToolsHelper"
codesign --force --sign "$SIGN" ${KC_ARGS[@]+"${KC_ARGS[@]}"} "$APP"
if [ "$SIGN" = "-" ]; then echo "Signed: ad-hoc"; else echo "Signed: $IDENTITY_NAME"; fi
echo "Built: $APP"

if [ "${1:-}" = "--install" ]; then
  rm -rf "/Applications/Little Tools.app"
  cp -R "$APP" /Applications/
  echo "Installed: /Applications/Little Tools.app"
fi
