import 'lang.dart';

/// Messaggi scritti in italiano dal codice nativo (Android, iOS, macOS,
/// Windows) che l'app mostra allo studente: errori del calendario e del
/// riconoscimento vocale del sistema. In inglese si traducono qui; in
/// italiano (e per messaggi sconosciuti, es. quelli già tradotti dal
/// sistema) restano come sono.
String nativeText(String message) {
  if (!AppLang.isEnglish) return message;
  final exact = _exact[message.trim()];
  if (exact != null) return exact;
  for (final (re, en) in _patterns) {
    final m = re.firstMatch(message.trim());
    if (m != null) {
      return en.replaceAllMapped(
        RegExp(r'\$(\d)'),
        (x) => m.group(int.parse(x.group(1)!)) ?? '',
      );
    }
  }
  return message;
}

const _exact = {
  // calendario (UniNotesCalendar.kt, AppDelegate.swift, MainFlutterWindow.swift)
  'Calendario non trovato.': 'Calendar not found.',
  'Il calendario è di sola lettura.': 'The calendar is read-only.',
  'Evento non trovato.': 'Event not found.',
  'Evento non scritto.': 'Event not written.',
  'Nessun calendario modificabile sul dispositivo.':
      'No editable calendar on the device.',
  'Permesso del calendario negato.': 'Calendar permission denied.',
  'Calendario non valido.': 'Invalid calendar.',
  // riconoscimento vocale (LiveSpeech.kt, live_speech.cpp)
  'Permesso del microfono mancante per il riconoscimento vocale.':
      'Microphone permission missing for speech recognition.',
  'Il riconoscimento vocale di Windows si è fermato.':
      'Windows speech recognition stopped.',
  'Il riconoscimento vocale di Windows non è ripartito.':
      'Windows speech recognition did not restart.',
  // microfono (raw_mic.cpp)
  'Il microfono si è fermato': 'The microphone stopped',
  'Il microfono non è ripartito': 'The microphone did not restart',
};

final _patterns = [
  (
    RegExp(r'^Il riconoscimento vocale non supporta la lingua (.+)\.$'),
    r'Speech recognition does not support the language $1.',
  ),
  (
    RegExp(r'^Il riconoscimento vocale si è fermato \(errore (.+)\)\.$'),
    r'Speech recognition stopped (error $1).',
  ),
  (
    RegExp(r'^Pipe audio non disponibile: (.*)$'),
    r'Audio pipe not available: $1',
  ),
  (
    RegExp(r"^Media Foundation non ha convertito l'audio \((.+)\)$"),
    r'Media Foundation did not convert the audio ($1)',
  ),
];
