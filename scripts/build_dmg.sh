#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_SRC="${SOTAO57_APP_PATH:-/Applications/SOTAO57 macOS Tools.app}"
DIST_DIR="$ROOT/dist"
DMG_NAME="SOTAO57-macOS-Tools-v1.2.0.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
STAGE="$(mktemp -d /tmp/sotao57_dmg_stage.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

if [ ! -d "$APP_SRC" ]; then
    echo "App não encontrado em $APP_SRC. Corra ./scripts/build.sh primeiro." >&2
    exit 1
fi

mkdir -p "$DIST_DIR"

# 1. Payload oculto do app (instalado pelo Assistente em /Applications)
mkdir -p "$STAGE/.payload"
cp -R "$APP_SRC" "$STAGE/.payload/SOTAO57 macOS Tools.app"

# 2. Compilar o Instalador Guiado estilo Office ("Instalar SOTAO57 macOS Tools.app")
INSTALLER_APP="$STAGE/Instalar SOTAO57 macOS Tools.app"
INSTALLER_CONTENTS="$INSTALLER_APP/Contents"
INSTALLER_MACOS="$INSTALLER_CONTENTS/MacOS"
INSTALLER_RES="$INSTALLER_CONTENTS/Resources"
mkdir -p "$INSTALLER_MACOS" "$INSTALLER_RES"

FRAMEWORKS=(-framework SwiftUI -framework AppKit)
/usr/bin/swiftc \
    -swift-version 5 \
    -O \
    -target arm64-apple-macosx13.0 \
    "${FRAMEWORKS[@]}" \
    -o "$STAGE/installer_arm64" \
    "$ROOT/Installer/InstallerMain.swift"

if /usr/bin/swiftc \
    -swift-version 5 \
    -O \
    -target x86_64-apple-macosx13.0 \
    "${FRAMEWORKS[@]}" \
    -o "$STAGE/installer_x86_64" \
    "$ROOT/Installer/InstallerMain.swift" 2>/dev/null; then
    lipo -create "$STAGE/installer_arm64" "$STAGE/installer_x86_64" -output "$INSTALLER_MACOS/SOTAO57Installer"
    rm -f "$STAGE/installer_arm64" "$STAGE/installer_x86_64"
else
    mv "$STAGE/installer_arm64" "$INSTALLER_MACOS/SOTAO57Installer"
fi
chmod +x "$INSTALLER_MACOS/SOTAO57Installer"
cp "$APP_SRC/Contents/Resources/AppIcon.icns" "$INSTALLER_RES/AppIcon.icns"
cp "$ROOT/LICENSE" "$INSTALLER_RES/LICENSE.txt"

cat > "$INSTALLER_CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>pt</string>
        <string>es</string>
    </array>
    <key>CFBundleDisplayName</key><string>Instalar SOTAO57 macOS Tools</string>
    <key>CFBundleExecutable</key><string>SOTAO57Installer</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>com.sotao57.macostools.installer</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Instalar SOTAO57 macOS Tools</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.2.0</string>
    <key>CFBundleVersion</key><string>5</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSRequiresAquaSystemAppearance</key><true/>
</dict>
</plist>
PLIST

SIGN_ID="-"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "SOTAO57 Local Developer"; then
    SIGN_ID="SOTAO57 Local Developer"
fi
codesign --force --deep --sign "$SIGN_ID" "$INSTALLER_APP"
codesign --verify --deep --strict "$INSTALLER_APP"

cp "$ROOT/LICENSE" "$STAGE/LICENSE.txt"

cat > "$STAGE/LEIA-ME.txt" <<'TXT'
SOTAO57 macOS Tools v1.2.0
Copyright (c) 2026 Fernando Amorim (SOTAO57) — Licenca MIT

COMO INSTALAR:
1. Abra "Instalar SOTAO57 macOS Tools.app" (clique com o botao direito -> "Abrir" na primeira vez se o macOS pedir confirmacao).
2. Siga o tutorial passo a passo:
   - Passo 1: Verificacao automatica do Mac (macOS, arquitetura, espaco em disco)
   - Passo 2: Aceitar a licenca MIT
   - Passo 3: Aprovar a instalacao em /Applications/SOTAO57 macOS Tools.app
   - Passo 4: Verificar e aprovar instalacao dos motores opcionais (qpdf, ffmpeg, etc.)
   - Passo 5: Concluir — o instalador desmonta este DMG e pergunta se deseja mover o .dmg para a Lixeira.

NOVIDADES DA v1.2.0:
- Novo modulo Evidencia Web: pagina(s) -> PDF A4 + TXT + manifesto (um URL, lista ID | URL ou spider por niveis), idioma, login guardado no app, limitador de velocidade e traducao local (macOS 26+)

NOVIDADES DA v1.1.2:
- Desbloquear PDF sem senha (remove restricoes de edicao/impressao/copia sem precisar digitar senha, como no iLovePDF.com; se o PDF tiver senha de abertura, o campo opcional continua disponivel)
- Novo Instalador Guiado passo a passo no DMG (estilo Office), com testes, aprovacoes, desmontagem automatica e envio opcional do DMG para a Lixeira
TXT

rm -f "$DMG_PATH"
hdiutil create \
    -volname "SOTAO57 macOS Tools" \
    -srcfolder "$STAGE" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

hdiutil verify "$DMG_PATH"
echo "DMG_OK: $DMG_PATH"
ls -lh "$DMG_PATH"
