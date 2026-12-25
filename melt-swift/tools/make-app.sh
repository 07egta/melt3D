#!/bin/sh
# Builds "build/Melt 3D Swift.app" from the package.
set -eu
cd "$(dirname "$0")/.."
MELT_ENGINE_STAMP=$(tools/engine.sh)
export MELT_ENGINE_STAMP
swift build -c release -j 3
APP="build/Melt 3D Swift.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Melt3D" "$APP/Contents/MacOS/Melt3D"
if [ -d ../apps/meltcad/library ]; then
    mkdir -p "$APP/Contents/Resources/library"
    cp ../apps/meltcad/library/*.json "$APP/Contents/Resources/library/"
fi
ICONS=$(mktemp -d)/Melt.iconset
mkdir "$ICONS"
"$APP/Contents/MacOS/Melt3D" --icon "$ICONS"
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/Melt.icns"
rm -r "$(dirname "$ICONS")"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.melt3d.swift</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleName</key><string>Melt 3D Swift</string>
    <key>CFBundleDisplayName</key><string>Melt 3D Swift</string>
    <key>CFBundleExecutable</key><string>Melt3D</string>
    <key>CFBundleIconFile</key><string>Melt</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>ja</string><string>zh-Hans</string><string>ko</string><string>de</string><string>fr</string><string>es</string></array>
    <key>UTExportedTypeDeclarations</key>
    <array><dict>
        <key>UTTypeIdentifier</key><string>com.melt3d.swift.meltcad</string>
        <key>UTTypeDescription</key><string>Melt 3D model</string>
        <key>UTTypeConformsTo</key><array><string>public.json</string></array>
        <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>meltcad</string></array></dict>
    </dict></array>
    <key>CFBundleDocumentTypes</key>
    <array><dict>
        <key>CFBundleTypeName</key><string>Melt 3D model</string>
        <key>CFBundleTypeRole</key><string>Editor</string>
        <key>LSHandlerRank</key><string>Alternate</string>
        <key>LSItemContentTypes</key><array><string>com.melt3d.swift.meltcad</string></array>
        <key>CFBundleTypeExtensions</key><array><string>meltcad</string></array>
    </dict></array>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP"
echo "Built $APP"
