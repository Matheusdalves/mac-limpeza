#!/bin/zsh
# Compila o Mac Limpeza.
#   ./compilar.sh              compila e instala em /Applications
#   ./compilar.sh --sem-instalar   só compila (build/Mac Limpeza.app + build/MacLimpeza.zip)
set -e
cd "$(dirname "$0")"
VERSAO="1.1"
APP="/Applications/Mac Limpeza.app"
BUILD="$(pwd)/build/Mac Limpeza.app"

rm -rf build && mkdir -p "$BUILD/Contents/MacOS" "$BUILD/Contents/Resources"
echo "Compilando (pode levar 1-2 minutos)..."
# Universal: roda em Macs Intel e Apple Silicon (M1, M2, M3...)
TMPBIN=$(mktemp -d)
for ARQ in x86_64 arm64; do
  echo "  - $ARQ"
  swiftc -O -parse-as-library -swift-version 5 \
    -target "$ARQ-apple-macos13.0" \
    -o "$TMPBIN/MacLimpeza-$ARQ" MacLimpeza.swift
done
lipo -create "$TMPBIN/MacLimpeza-x86_64" "$TMPBIN/MacLimpeza-arm64" -output "$BUILD/Contents/MacOS/MacLimpeza"
rm -rf "$TMPBIN"

cat > "$BUILD/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Mac Limpeza</string>
  <key>CFBundleDisplayName</key><string>Mac Limpeza</string>
  <key>CFBundleIdentifier</key><string>com.maclimpeza.app</string>
  <key>CFBundleExecutable</key><string>MacLimpeza</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSAO</string>
  <key>CFBundleVersion</key><string>$VERSAO</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Para esvaziar o Lixo pelo Finder quando você pedir.</string>
</dict></plist>
PLIST

# Motor de análise do disco vai dentro do app
cp ../limpeza.py "$BUILD/Contents/Resources/limpeza.py"

# Ícone próprio (gerado por icone/gerar-icone.swift)
cp icone/AppIcon.icns "$BUILD/Contents/Resources/AppIcon.icns"

codesign --force --deep -s - "$BUILD"
ditto -c -k --keepParent "$BUILD" "build/MacLimpeza.zip"
echo "Pronto: build/Mac Limpeza.app e build/MacLimpeza.zip"

if [ "$1" != "--sem-instalar" ]; then
  pkill -x MacLimpeza 2>/dev/null || true
  rm -rf "$APP"
  cp -R "$BUILD" "$APP"
  echo "Instalado em $APP"
fi
