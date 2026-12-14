#!/bin/bash
# Compila Wavez y genera build/Wavez.app
set -euo pipefail
cd "$(dirname "$0")"
# Binario universal (Apple Silicon + Intel): una compilación por arquitectura y lipo.
for ARCH in arm64 x86_64; do
    swift build -c release --triple "$ARCH-apple-macosx13.0"
done
APP=build/Wavez.app
rm -rf "$APP" build/AppIcon.iconset
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create .build/arm64-apple-macosx/release/Wavez .build/x86_64-apple-macosx/release/Wavez -output "$APP/Contents/MacOS/Wavez"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/Wavez-logo.svg "$APP/Contents/Resources/"
cp -R Resources/en.lproj Resources/es.lproj "$APP/Contents/Resources/"
swift make_icon.swift Resources/icono-wavez.svg build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf build/AppIcon.iconset
codesign --force --deep --sign - "$APP"
echo "✔ $APP"
