# UniNotes per Linux (AppImage)

Stato al 21/11/2026: **codice pronto, mai compilato**. Su questo PC non c'è un Linux (né WSL né Docker) e
la compilazione per Linux si fa solo su Linux.

## Cosa c'è
- `app/linux/`: progetto Linux di Flutter (GTK). Eseguibile `uninotes`, identificativo
  `io.github.simomagnus.universitynotes` (come Android), titolo della finestra «UniNotes».
- `tool/linux/crea_appimage.sh`: installa i pacchetti, compila in release e crea
  `build/linux/UniNotes-<versione>-x86_64.AppImage` con linuxdeploy (librerie incluse, anche libmpv e
  ffmpeg se presenti sul sistema di compilazione).
- `tool/linux/uninotes.desktop` e `uninotes.png` (logo attuale, 256×256): voce del menu delle applicazioni.
- Codice dell'app: su Linux le registrazioni si comprimono in `.m4a` con `ffmpeg` (del sistema o incluso
  nell'AppImage); senza ffmpeg restano in WAV.

## Come compilare
Su Ubuntu 22.04 o più recente (anche WSL: `wsl --install` da PowerShell come amministratore, poi Ubuntu),
con Flutter installato, dalla cartella `app/`:

```bash
tool/linux/crea_appimage.sh 2026.11.21 ../privato/dart_defines.json
```

In un servizio di compilazione (Codemagic, GitLab CI) lo stesso comando con un'immagine Ubuntu.

## Da verificare alla prima compilazione (non provato)
1. **PDF**: `pdfrx` prende pdfium con gli «hook» di build; su Linux dovrebbe scaricarlo da solo. Aprire un
   PDF nel lettore.
2. **Registrazione**: `record_linux` usa PulseAudio/PipeWire (`parecord`). Provare una registrazione.
3. **Audio e video** (lettore delle registrazioni): servono libmpv nell'AppImage o sul sistema.
4. **Accessi a OneDrive e Google Drive**: `flutter_secure_storage_linux` usa libsecret (portachiavi di
   GNOME/KDE); senza portachiavi l'accesso non resta salvato.
5. **Trascrizione**: su Linux non c'è il riconoscimento vocale del sistema: il testo dal vivo e la
   trascrizione completa usano Whisper (whisper_ggml) e, se scaricato, Nemotron (sherpa-onnx).
6. **Notifiche, calendario, widget**: su Linux l'app non mostra notifiche né scrive nel calendario (come
   previsto dal codice: `notificationsSupported` vale solo per Android, iOS, macOS e Windows).
7. **linuxdeploy**: controllare che l'AppImage si avvii su un'altra distribuzione (Fedora, Mint) e che
   trovi `lib/libapp.so` accanto all'eseguibile.
