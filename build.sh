#!/bin/sh
# build.sh: Sound Player (Mantra).app, swiftc straight, no Xcode. Run by the GitHub workflow only (SIGN=- NO_INSTALL=1);
# the Mac downloads the release and signs it "Mantra Apps" (MANTRA_MANIFEST compile-on-github.md, workflows/README.md).
set -e
cd "$(dirname "$0")"
V=$(sed -n 's/^let VERSION = \([0-9]*\)/\1/p' app/App.swift)
NAME="Sound Player (Mantra)"
APP="build/$NAME.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 -o "$APP/Contents/MacOS/MantraSoundPlayer" app/*.swift
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>community.auroville.mantrasoundplayer</string>
<key>CFBundleExecutable</key><string>MantraSoundPlayer</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$V</string>
<key>CFBundleVersion</key><string>$V</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.music</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array>
 <dict>
  <key>CFBundleTypeName</key><string>Sound</string>
  <key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Alternate</string>
  <key>LSItemContentTypes</key><array>
   <string>public.audio</string><string>com.microsoft.waveform-audio</string><string>public.aiff-audio</string>
   <string>public.aifc-audio</string><string>public.mp3</string><string>public.mpeg-4-audio</string><string>public.aac-audio</string>
   <string>org.xiph.flac</string><string>com.apple.coreaudio-format</string>
  </array>
 </dict>
 <dict>
  <key>CFBundleTypeName</key><string>Sound inside another container</string>
  <key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Alternate</string>
  <key>CFBundleTypeExtensions</key><array>
   <string>mkv</string><string>mka</string><string>webm</string><string>ogg</string><string>oga</string><string>opus</string><string>mp4</string>
  </array>
 </dict>
</array>
</dict></plist>
PL
I=build/AppIcon.iconset; rm -rf $I; mkdir -p $I
for s in 16 32 128 256 512; do
  sips -z $s $s icon/six_1024.png --out $I/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) icon/six_1024.png --out $I/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $I -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force -s "${SIGN:-Mantra Apps}" "$APP"
[ -n "$NO_INSTALL" ] && { echo "built $APP (v$V), not installed (NO_INSTALL)"; exit 0; }
rm -rf "/Applications/$NAME.app"; cp -R "$APP" /Applications/
echo "built $APP (v$V) and installed it in /Applications"
