#!/bin/zsh
# Cria o instalador build/MacLimpeza.dmg (janela com o app e a pasta Aplicativos).
# Rode depois do ./compilar.sh.
set -e
cd "$(dirname "$0")"
APP="build/Mac Limpeza.app"
DMG="build/MacLimpeza.dmg"
NOME="Mac Limpeza"
[ -d "$APP" ] || { echo "Compile primeiro: ./compilar.sh --sem-instalar"; exit 1; }

TMP=$(mktemp -d)
mkdir -p "$TMP/conteudo/.background"
cp -R "$APP" "$TMP/conteudo/"
ln -s /Applications "$TMP/conteudo/Aplicativos"
cp instalador/fundo.tiff "$TMP/conteudo/.background/fundo.tiff"

# desmonta sobra de execução anterior
[ -d "/Volumes/$NOME" ] && hdiutil detach "/Volumes/$NOME" -force -quiet || true

hdiutil create -quiet -volname "$NOME" -srcfolder "$TMP/conteudo" -fs HFS+ -format UDRW -ov "$TMP/rw.dmg"
DEV=$(hdiutil attach -readwrite -noverify -noautoopen "$TMP/rw.dmg" | awk '/Apple_HFS/{print $1}')
sleep 2

# Arruma a janela pelo Finder (tamanho, fundo, posição dos ícones)
osascript <<APPLESCRIPT || echo "Aviso: não consegui arrumar a janela (o .dmg funciona do mesmo jeito)."
tell application "Finder"
  tell disk "$NOME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 800, 528}
    set opcoes to the icon view options of container window
    set arrangement of opcoes to not arranged
    set icon size of opcoes to 112
    set text size of opcoes to 13
    set background picture of opcoes to file ".background:fundo.tiff"
    set position of item "$NOME.app" of container window to {150, 200}
    set position of item "Aplicativos" of container window to {450, 200}
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT

# Ícone do próprio volume
cp icone/AppIcon.icns "/Volumes/$NOME/.VolumeIcon.icns"
SetFile -a C "/Volumes/$NOME" 2>/dev/null || true
chmod -Rf go-w "/Volumes/$NOME" || true
sync
hdiutil detach "$DEV" -quiet
rm -f "$DMG"
hdiutil convert "$TMP/rw.dmg" -quiet -format UDZO -imagekey zlib-level=9 -o "$DMG"
rm -rf "$TMP"
echo "Pronto: $DMG ($(du -h "$DMG" | cut -f1))"
