#!/bin/bash
# Assembles GelScribe.app around the SwiftPM binary (DocumentGroup needs a real bundle with document types).
# Projects (.gelscribe) are the documents. TIFF, PNG and JPEG, and zip (a LI-COR scan's export), are listed as viewable
# at the lowest rank, so Open With and the Dock icon take them without GelScribe becoming their default app. A file sent
# that way starts a new untitled project (AppDelegate.application(_:open:)); it is never the document, so macOS can't
# save over an original.
set -e
CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/.build/$CONFIG"
APP="${GELSCRIBE_APP:-$ROOT/GelScribe.app}"
VERSION="1.0.1"   # the one place the version is set; the app and `gelscribe --version` read it from Info.plist
# The build number is what Sparkle compares, so it has to grow with every release: 1.0.0 is 10000, 1.2.3 is 10203
IFS=. read -r MAJOR MINOR PATCH <<< "$VERSION"
BUILD_NUMBER=$((MAJOR * 10000 + MINOR * 100 + PATCH))
# Updates (UpdateCheck.swift): where the list of releases is, and the public half of the key they are signed with. Without the
# key's file (Tools/make-update-key.sh makes it) the app works, but can't install updates.
FEED="${GELSCRIBE_FEED:-https://github.com/pratiman-de/GelScribe/releases/latest/download/appcast.xml}"
KEY_FILE="${GELSCRIBE_KEY_FILE:-$ROOT/Resources/update-key.txt}"
UPDATE_KEYS=""
if [ -s "$KEY_FILE" ]; then
  UPDATE_KEYS="<key>SUFeedURL</key><string>$FEED</string>
  <key>SUPublicEDKey</key><string>$(tr -d '[:space:]' < "$KEY_FILE")</string>
  <key>SUEnableAutomaticChecks</key><true/>"
  case "$FEED" in http://localhost*)   # a trial on this Mac: macOS allows only https otherwise
    UPDATE_KEYS="$UPDATE_KEYS
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>";; esac
else
  echo "note: no $KEY_FILE, so this copy can't install updates" >&2
fi

swift build -c "$CONFIG" --product GelScribeApp
swift build -c "$CONFIG" --product gelscribe

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BUILD/GelScribeApp" "$APP/Contents/MacOS/GelScribe"
# The CLI (and MCP server) ships in Helpers/: APFS is case-insensitive, so "gelscribe" next to "GelScribe" in
# MacOS/ would overwrite the app binary.
cp "$BUILD/gelscribe" "$APP/Contents/Helpers/gelscribe"
# Sparkle, without its XPC services: only sandboxed apps use those. Its license goes along.
cp -R "$BUILD/Sparkle.framework" "$APP/Contents/Frameworks/"
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
cp "$ROOT/.build/artifacts/sparkle/Sparkle/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
for bundle in "$BUILD"/*.bundle; do
  [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done
[ -f "$ROOT/Resources/AppIcon.icns" ] && cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"
# File › Open Example opens a copy of it (Tools/make-example-project.sh makes it)
cp -R "$ROOT/Resources/Example.gelscribe" "$APP/Contents/Resources/"
# the About window shows Credits.rtf under the copyright (the GitHub link)
[ -f "$ROOT/Resources/Credits.rtf" ] && cp "$ROOT/Resources/Credits.rtf" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>GelScribe</string>
  <key>CFBundleDisplayName</key><string>GelScribe</string>
  <key>CFBundleIdentifier</key><string>local.gelscribe</string>
  <key>CFBundleExecutable</key><string>GelScribe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  $UPDATE_KEYS
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Pratiman De</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <!-- big pictures that are let go go back to the system at once, not into a store for later ones -->
  <key>LSEnvironment</key><dict><key>MallocLargeCache</key><string>0</string></dict>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>GelScribe Project</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Owner</string>
      <key>LSTypeIsPackage</key><true/>
      <key>LSItemContentTypes</key><array><string>local.gelscribe.project</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Gel Image</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.tiff</string><string>public.png</string><string>public.jpeg</string></array>
    </dict>
    <dict>
      <!-- a LI-COR Image Studio export: Alternate, so GelScribe never becomes the app for zips -->
      <key>CFBundleTypeName</key><string>LI-COR Scan Zip</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.zip-archive</string></array>
    </dict>
  </array>
  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>local.gelscribe.project</string>
      <key>UTTypeDescription</key><string>GelScribe Project</string>
      <key>UTTypeConformsTo</key><array><string>com.apple.package</string><string>public.composite-content</string></array>
      <key>UTTypeTagSpecification</key>
      <dict><key>public.filename-extension</key><array><string>gelscribe</string></array></dict>
    </dict>
    <dict>
      <!-- a gel's place in the stack, dragged inside the Gels list only -->
      <key>UTTypeIdentifier</key><string>local.gelscribe.gel-place</string>
      <key>UTTypeDescription</key><string>GelScribe Gel Position</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict>
    <dict>
      <!-- a lane label's place, dragged inside the Lane labels list only -->
      <key>UTTypeIdentifier</key><string>local.gelscribe.lane-place</string>
      <key>UTTypeDescription</key><string>GelScribe Lane Label Position</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict>
    <dict>
      <!-- a figure's place in the project, dragged inside the column of figures only -->
      <key>UTTypeIdentifier</key><string>local.gelscribe.figure-place</string>
      <key>UTTypeDescription</key><string>GelScribe Figure Position</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict>
    <dict>
      <!-- a whole figure with its images on the clipboard, pasted into a project (FigureClip) -->
      <key>UTTypeIdentifier</key><string>local.gelscribe.figure</string>
      <key>UTTypeDescription</key><string>GelScribe Figure</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Ad-hoc signing: macOS won't run (or keep Keychain access for) an unsigned bundle reliably, so a failure stops the build.
# From the inside out, as Sparkle asks.
sign() {
  local part
  for part in "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app" "$APP/Contents/Frameworks/Sparkle.framework" "$APP/Contents/Helpers/gelscribe" "$APP"; do
    codesign --force --sign - "$part" || return 1
  done
}
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
if ! out=$(sign 2>&1); then
  echo "codesign failed, so $APP is not signed:" >&2
  echo "$out" >&2
  exit 1
fi
if ! out=$(codesign --verify --deep --strict "$APP" 2>&1); then
  echo "the signature of $APP does not verify:" >&2
  echo "$out" >&2
  exit 1
fi
echo "built $APP"
