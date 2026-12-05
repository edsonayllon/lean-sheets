#!/bin/bash
# Builds "Lean Sheets.app" into build/. Pass --install to also copy it to /Applications.
#
# Pass --app-store to build the copy for the Mac App Store into build/app-store/ instead. That one is sandboxed
# (Resources/AppStore.entitlements), which is what lets the built-in assistant know it's an App Store install,
# and it leaves the MCP server out. It's signed with an Apple Distribution identity if this Mac has one, and
# otherwise with a development one, which is enough to run the sandboxed app here. Uploading it also needs a
# provisioning profile (PROVISIONING_PROFILE=path embeds one) and an installer identity for the .pkg.
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-}"
case "$MODE" in
  "" | --install | --app-store) ;;
  *) echo "usage: $0 [--install | --app-store]" >&2; exit 2 ;;
esac

APP_NAME="Lean Sheets"
BUNDLE_ID="com.leansheets.app"
# The version is the last release's tag (semantic-release makes them), or 0.0.0 before the first release.
VERSION="${VERSION:-$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.0.0}"
APP="build/$APP_NAME.app"
[ "$MODE" = "--app-store" ] && APP="build/app-store/$APP_NAME.app"

# A hung build fails after BUILD_TIMEOUT seconds (600 by default, under the CI step's 12 minutes; 0 turns it
# off) with exit code 124. macOS has no timeout(1), so perl runs the command in its own process group and stops
# the whole group, compilers included, when time runs out. Ctrl-C still reaches it.
capped() {
  local limit="${BUILD_TIMEOUT:-600}"
  if [ "$limit" = 0 ]; then "$@"; return; fi
  perl -e '
    my $limit = shift;
    my $pid = fork() // die "fork: $!";
    if ($pid == 0) { setpgrp(0, 0); exec @ARGV or die "exec: $!"; }
    my $stop = sub { my ($sig, $code) = @_; kill $sig, -$pid; sleep 2; kill "KILL", -$pid; exit $code; };
    $SIG{INT} = sub { $stop->("INT", 130) };
    $SIG{TERM} = sub { $stop->("TERM", 143) };
    $SIG{ALRM} = sub { print STDERR "timed out after ${limit}s: @ARGV\n"; $stop->("TERM", 124) };
    alarm $limit;
    waitpid($pid, 0);
    exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
  ' "$limit" "$@"
}

capped swift build -c release --product LeanSheets
capped swift build -c release --product lean-sheets-mcp
BIN_DIR="$(capped swift build -c release --show-bin-path)"
BIN="$BIN_DIR/LeanSheets"

# The icon is drawn by a script and kept in the repo; redraw it only if it's missing.
if [ ! -f Resources/AppIcon.icns ]; then
  TMP="$(mktemp -d)"
  capped swift scripts/make-icon.swift "$TMP/icon.png"
  mkdir "$TMP/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
  rm -rf "$TMP"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LeanSheets"
strip -x "$APP/Contents/MacOS/LeanSheets"
# The MCP server rides along, so an AI agent can be pointed at it inside the app:
#   claude mcp add lean-sheets -- "/Applications/Lean Sheets.app/Contents/MacOS/lean-sheets-mcp"
# This is for the build people download. A Mac App Store build has to leave it out: everything in that bundle
# is sandboxed, and a sandboxed tool started by another program can't open files by path.
if [ "$MODE" != "--app-store" ]; then
  cp "$BIN_DIR/lean-sheets-mcp" "$APP/Contents/MacOS/lean-sheets-mcp"
  strip -x "$APP/Contents/MacOS/lean-sheets-mcp"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>LeanSheets</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSHumanReadableCopyright</key><string>MIT License. Made to be light.</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Excel Workbook</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Default</string>
      <key>LSItemContentTypes</key><array><string>org.openxmlformats.spreadsheetml.sheet</string></array>
      <key>NSDocumentClass</key><string>SheetDocument</string>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>CSV Document</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Default</string>
      <key>LSItemContentTypes</key><array><string>public.comma-separated-values-text</string></array>
      <key>NSDocumentClass</key><string>SheetDocument</string>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>TSV Document</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Default</string>
      <key>LSItemContentTypes</key><array><string>public.tab-separated-values-text</string></array>
      <key>NSDocumentClass</key><string>SheetDocument</string>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>OpenDocument Spreadsheet</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>org.oasis-open.opendocument.spreadsheet</string></array>
      <key>NSDocumentClass</key><string>SheetDocument</string>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Excel 97-2003 Workbook</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>com.microsoft.excel.xls</string></array>
      <key>NSDocumentClass</key><string>SheetDocument</string>
    </dict>
  </array>
  <key>UTImportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>org.openxmlformats.spreadsheetml.sheet</string>
      <key>UTTypeDescription</key><string>Excel Workbook</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string><string>public.composite-content</string></array>
      <key>UTTypeTagSpecification</key>
      <dict><key>public.filename-extension</key><array><string>xlsx</string></array></dict>
    </dict>
    <dict>
      <key>UTTypeIdentifier</key><string>org.oasis-open.opendocument.spreadsheet</string>
      <key>UTTypeDescription</key><string>OpenDocument Spreadsheet</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string><string>public.composite-content</string></array>
      <key>UTTypeTagSpecification</key>
      <dict><key>public.filename-extension</key><array><string>ods</string></array></dict>
    </dict>
    <dict>
      <key>UTTypeIdentifier</key><string>com.microsoft.excel.xls</string>
      <key>UTTypeDescription</key><string>Excel 97-2003 Workbook</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string><string>public.composite-content</string></array>
      <key>UTTypeTagSpecification</key>
      <dict><key>public.filename-extension</key><array><string>xls</string></array></dict>
    </dict>
  </array>
</dict>
</plist>
PLIST

# A stable signing identity (looked up here, never stored in the repo) keeps macOS from asking for folder access
# again after every rebuild. Without one the app is signed ad hoc, which is fine for running it on this Mac.
if [ "$MODE" = "--app-store" ]; then
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  IDENTITY="$(echo "$IDENTITIES" | awk -F'"' '/Apple Distribution|3rd Party Mac Developer Application/ {print $2; exit}')"
  KIND="for the App Store"
  if [ -z "$IDENTITY" ]; then
    IDENTITY="$(echo "$IDENTITIES" | awk -F'"' '/Apple Development/ {print $2; exit}')"
    KIND="for running here only (no Apple Distribution identity on this Mac)"
  fi
  if [ -n "${PROVISIONING_PROFILE:-}" ]; then cp "$PROVISIONING_PROFILE" "$APP/Contents/embedded.provisionprofile"; fi
  codesign --force --options runtime --entitlements Resources/AppStore.entitlements --sign "${IDENTITY:--}" "$APP"
  codesign --verify --strict "$APP"
  echo "Built $APP ($(du -sh "$APP" | cut -f1), sandboxed, signed $KIND)"
  # The App Store takes an installer package, signed with the installer identity.
  INSTALLER="$(security find-identity -v 2>/dev/null | awk -F'"' '/3rd Party Mac Developer Installer|Mac Installer Distribution/ {print $2; exit}' || true)"
  if [ -n "$INSTALLER" ] && [ "$KIND" = "for the App Store" ]; then
    capped productbuild --component "$APP" /Applications --sign "$INSTALLER" "build/app-store/$APP_NAME.pkg"
    echo "Packaged build/app-store/$APP_NAME.pkg"
  fi
  exit 0
fi
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}' || true)"
codesign --force --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1), signed $([ -n "$IDENTITY" ] && echo "with a development identity" || echo "ad hoc"))"

if [ "$MODE" = "--install" ]; then
  # Quit a running copy first so the new one replaces it cleanly.
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/$APP_NAME.app"
  echo "Installed /Applications/$APP_NAME.app"
fi
