#!/bin/sh
# Installs or removes the Little Tools root helper (fan speed + charge limit).
# Run by the app with your admin password:  helper.sh install <path-to-LittleToolsHelper>
#                                           helper.sh uninstall
set -e
LABEL=local.littletools.helper
BIN=/Library/PrivilegedHelperTools/$LABEL
PLIST=/Library/LaunchDaemons/$LABEL.plist

case "$1" in
install)
  SRC="$2"
  [ -f "$SRC" ] || { echo "Helper not found: $SRC" >&2; exit 1; }
  launchctl bootout system/$LABEL 2>/dev/null || true
  sleep 1
  mkdir -p /Library/PrivilegedHelperTools
  cp "$SRC" "$BIN"
  xattr -c "$BIN" 2>/dev/null || true
  chown root:wheel "$BIN"
  chmod 755 "$BIN"
  cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$LABEL</string>
	<key>ProgramArguments</key><array><string>$BIN</string></array>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><true/>
	<key>StandardOutPath</key><string>/var/log/littletools-helper.log</string>
	<key>StandardErrorPath</key><string>/var/log/littletools-helper.log</string>
</dict>
</plist>
PLISTEOF
  chown root:wheel "$PLIST"
  chmod 644 "$PLIST"
  launchctl bootstrap system "$PLIST"
  echo "Installed"
  ;;
uninstall)
  # Stopping the helper puts charging and fans back to normal before it exits.
  launchctl bootout system/$LABEL 2>/dev/null || true
  sleep 1
  rm -f "$BIN" "$PLIST" /var/run/$LABEL.sock
  rm -f "/Library/Application Support/Little Tools/helper-config.json"
  echo "Removed"
  ;;
*)
  echo "usage: helper.sh install <helper-binary> | uninstall" >&2
  exit 2
  ;;
esac
