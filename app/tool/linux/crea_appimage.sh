#!/usr/bin/env bash
# Crea l'AppImage di UniNotes per Linux x86_64.
#
# Da eseguire su Linux (Ubuntu 22.04 o più recente, anche dentro WSL o in un
# servizio di compilazione come Codemagic o GitLab CI), dalla cartella app/:
#
#   tool/linux/crea_appimage.sh 2026.11.21 [defines.json]
#
# - 2026.11.21: versione mostrata nell'app;
# - defines.json (facoltativo): valori per --dart-define-from-file, come per le
#   altre build (MS_CLIENT_ID, PROJECT_URL, GOOGLE_…). Senza, le funzioni che
#   ne dipendono restano spente.
#
# Serve: Flutter, i pacchetti di compilazione per Linux e linuxdeploy (lo
# scarica da solo se manca). Uscita: build/linux/UniNotes-<versione>-x86_64.AppImage
set -euo pipefail

VERSION="${1:?Uso: tool/linux/crea_appimage.sh <versione> [defines.json]}"
DEFINES="${2:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$(cd "$HERE/../.." && pwd)"
cd "$APP"

# 1. Pacchetti di sistema per compilare e per le librerie usate dall'app:
#    GTK (finestra), libsecret (accessi a OneDrive/Google Drive), libmpv
#    (audio e video), PulseAudio/PipeWire (microfono), ffmpeg (compressione
#    delle registrazioni).
if command -v apt-get >/dev/null 2>&1 && [ "${SKIP_APT:-0}" != "1" ]; then
  sudo apt-get update
  sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev \
    liblzma-dev libstdc++-12-dev libsecret-1-dev libjsoncpp-dev \
    libmpv-dev mpv libpulse-dev pulseaudio-utils ffmpeg file wget \
    libnotify-dev libayatana-appindicator3-dev libwebkit2gtk-4.1-dev
fi

# 2. Compilazione release
ARGS=(build linux --release "--build-name=$VERSION")
if [ -n "$DEFINES" ]; then
  # versione e store nel file dei valori, come nelle altre build
  TMP_DEFINES="$(mktemp --suffix=.json)"
  python3 - "$DEFINES" "$VERSION" "$TMP_DEFINES" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
d.update({"APP_VERSION": sys.argv[2], "STORE": "linux"})
json.dump(d, open(sys.argv[3], "w", encoding="utf-8"))
PY
  ARGS+=("--dart-define-from-file=$TMP_DEFINES")
else
  ARGS+=("--dart-define=APP_VERSION=$VERSION")
fi
flutter pub get --enforce-lockfile
flutter "${ARGS[@]}"
BUNDLE="$APP/build/linux/x64/release/bundle"

# 3. AppDir: programma, librerie, icona e voce del menu
APPDIR="$APP/build/linux/AppDir"
rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/share/applications" \
  "$APPDIR/usr/share/icons/hicolor/256x256/apps"
cp -r "$BUNDLE"/. "$APPDIR/usr/bin/"
cp "$HERE/uninotes.desktop" "$APPDIR/usr/share/applications/"
cp "$HERE/uninotes.png" "$APPDIR/usr/share/icons/hicolor/256x256/apps/"
# ffmpeg del sistema dentro l'AppImage: registrazioni compresse anche dove
# ffmpeg non è installato
if command -v ffmpeg >/dev/null 2>&1; then
  cp "$(command -v ffmpeg)" "$APPDIR/usr/bin/"
fi

# 4. linuxdeploy: copia le librerie necessarie (anche libmpv) e crea l'AppImage
TOOLS="$APP/build/linux/tools"
mkdir -p "$TOOLS"
LD="$TOOLS/linuxdeploy-x86_64.AppImage"
if [ ! -x "$LD" ]; then
  wget -q -O "$LD" \
    https://github.com/linuxdeploy/linuxdeploy/releases/download/continuous/linuxdeploy-x86_64.AppImage
  chmod +x "$LD"
fi
export OUTPUT="$APP/build/linux/UniNotes-$VERSION-x86_64.AppImage"
export LDAI_UPDATE_INFORMATION=""
LIBS=()
for lib in libmpv.so.2 libmpv.so.1; do
  path="$(ldconfig -p | awk -v l="$lib" '$1==l {print $NF; exit}')"
  if [ -n "$path" ]; then LIBS+=(--library "$path"); break; fi
done
APPIMAGE_EXTRACT_AND_RUN=1 "$LD" --appdir "$APPDIR" \
  --executable "$APPDIR/usr/bin/uninotes" \
  --desktop-file "$APPDIR/usr/share/applications/uninotes.desktop" \
  --icon-file "$APPDIR/usr/share/icons/hicolor/256x256/apps/uninotes.png" \
  "${LIBS[@]}" \
  --output appimage

echo "AppImage pronta: $OUTPUT"
