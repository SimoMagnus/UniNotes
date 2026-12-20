import 'dart:convert';
import 'dart:io';

import 'package:intl/intl.dart' show DateFormat;
import 'package:path/path.dart' as p;

import '../../core/i18n/lang.dart';
import 'lesson_transcripts.dart' show readHead;
import 'notes_store.dart';
import 'recycle_bin.dart' show TrashEntry;
import 'recorder/recording_meta.dart';

/// Nome di una registrazione nell'elenco del corso. Il nome sul disco non
/// cambia (lega audio, `.json`, trascrizione e riassunto, e lo usano copie,
/// condivisione e sincronizzazione): qui si mostra solo in un altro modo.
/// «2026-12-16 10꞉30» → «16-12-2026, 10:30» (in inglese «12-16-2026,
/// 10:30 AM», con AM/PM come si usa con il mese prima del giorno); un
/// « (2)» finale resta. Un nome scelto dall'utente resta com'è. [prefix] va
/// davanti solo alla data («Riassunto »).
String recordingListTitle(String name, {String prefix = ''}) {
  final shown = NotesStore.displayName(name);
  final m = _lessonStamp.firstMatch(shown);
  if (m == null) return shown;
  final (y, mo, d, h, mi) = (
    int.parse(m[1]!),
    int.parse(m[2]!),
    int.parse(m[3]!),
    int.parse(m[4]!),
    int.parse(m[5]!),
  );
  final t = DateTime(y, mo, d, h, mi);
  // «2026-13-40 25:99» non è una data: resta il nome
  if (t.month != mo || t.day != d || t.hour != h || t.minute != mi) {
    return shown;
  }
  return '$prefix${_stamp(t)}${m[6] ?? ''}';
}

/// «16-12-2026, 10:30», in inglese «12-16-2026, 10:30 AM».
String _stamp(DateTime t) => AppLang.isEnglish
    ? DateFormat('MM-dd-yyyy, h:mm a', 'en_US').format(t)
    : DateFormat('dd-MM-yyyy, HH:mm', 'en_US').format(t);

/// Nome mostrato di un file degli appunti (registrazione, trascrizione,
/// riassunto anche allegato, nota, risposta dell'AI): [title] è sempre tipo,
/// data e ora («Riassunto 16-12-2026, 10:30», «Nota 05-10-2026, 08:30»; le
/// registrazioni senza parola davanti), [own] il nome scelto dall'utente da
/// mostrare sotto (null per i nomi dati dall'app).
class LessonTitle {
  const LessonTitle(this.title, [this.own]);
  final String title;
  final String? own;

  /// Su una riga sola (avvisi, conferme, oggetto della condivisione).
  String get line => own == null ? title : '$title · $own';

  @override
  bool operator ==(Object other) =>
      other is LessonTitle && other.title == title && other.own == own;

  @override
  int get hashCode => Object.hash(title, own);

  @override
  String toString() => line;
}

/// Cartelle i cui file prendono il nome «tipo, data e ora».
bool isLessonFolder(NoteFolder f) =>
    f == NoteFolder.recordings ||
    f == NoteFolder.transcripts ||
    f == NoteFolder.summaries;

String _prefixOf(NoteFolder f) => switch (f) {
  NoteFolder.recordings => '',
  NoteFolder.transcripts => tr('Trascrizione ', 'Transcript '),
  NoteFolder.summaries => tr('Riassunto ', 'Summary '),
  NoteFolder.notes => tr('Nota ', 'Note '),
  NoteFolder.ai => tr('Risposta AI ', 'AI answer '),
};

/// Data e ora all'inizio del nome, poi il resto («2026-10-05 08:30 Nota»).
final _leadingStamp = RegExp(r'^(\d{4}-\d{2}-\d{2} \d{2}:\d{2})(?:$|( .*)$)');

/// Il resto del nome che l'app aggiunge da sola: « (2)» dei doppioni e la
/// parola delle note nuove («2026-10-05 08:30 Nota», «… Note» in inglese).
final _appSuffix = RegExp(r'^ ?(?:Nota|Note)?(?: \(\d+\))?$');

/// [LessonTitle] del file [name] in [folder]. Data e ora vengono dal nome
/// quando inizia con quelle date dall'app («2026-10-05 08:30 Integrali»:
/// sotto «Integrali»); con un nome scelto dall'utente da [when] (inizio
/// della registrazione della lezione, o data del file).
LessonTitle lessonTitleFor(String name, NoteFolder folder, DateTime when) {
  final shown = NotesStore.displayName(name);
  final prefix = _prefixOf(folder);
  final m = _leadingStamp.firstMatch(shown);
  final at = m == null ? null : _stampTime(m[1]!);
  if (at == null) return LessonTitle('$prefix${_stamp(when)}', shown);
  final rest = m![2] ?? '';
  if (_appSuffix.hasMatch(rest)) {
    final copy = RegExp(r' \(\d+\)$').firstMatch(rest)?[0] ?? '';
    return LessonTitle('$prefix${_stamp(at)}$copy');
  }
  return LessonTitle('$prefix${_stamp(at)}', rest.trim());
}

/// [LessonTitle] di [f]; per un nome scelto dall'utente data e ora sono
/// [started] (vedi [lessonStarted]) o, se manca, la data del file.
LessonTitle lessonTitle(NoteFile f, {DateTime? started}) =>
    lessonTitleFor(f.name, f.folder, started ?? f.modified);

/// Serve leggere l'inizio della registrazione per il nome di [f]? Solo per
/// i file della lezione con un nome senza data e ora; note e risposte
/// dell'AI usano la data del file.
bool needsLessonStart(NoteFile f) {
  if (!isLessonFolder(f.folder)) return false;
  final m = _leadingStamp.firstMatch(NotesStore.displayName(f.name));
  return m == null || _stampTime(m[1]!) == null;
}

/// `<corso>/Registrazioni/<nome>.json` della lezione di [f] (il file di una
/// registrazione e quelli della sua trascrizione e del suo riassunto hanno
/// lo stesso nome).
File _lessonSidecar(NoteFile f) => File(
  p.join(
    p.dirname(p.dirname(f.file.path)),
    NoteFolder.recordings.dirName,
    '${f.name}.json',
  ),
);

final _startedKey = RegExp(r'"inizio"\s*:\s*"([^"]+)"');

/// Inizio della registrazione della lezione di [f], dai primi byte del suo
/// `.json` («inizio» è fra le prime chiavi); null per l'audio importato
/// senza `.json` e per i file allegati, che non hanno una registrazione.
Future<DateTime?> lessonStarted(NoteFile f) async {
  if (!needsLessonStart(f)) return null;
  final m = _startedKey.firstMatch(await readHead(_lessonSidecar(f), 300));
  return m == null ? null : DateTime.tryParse(m[1]!)?.toLocal();
}

/// Come [lessonStarted], letto subito: per le azioni (avvisi, lavori in
/// corso), mai durante il disegno degli elenchi.
DateTime? lessonStartedSync(NoteFile f) {
  if (!needsLessonStart(f)) return null;
  try {
    final raf = _lessonSidecar(f).openSync();
    try {
      final head = utf8.decode(raf.readSync(300), allowMalformed: true);
      final m = _startedKey.firstMatch(head);
      return m == null ? null : DateTime.tryParse(m[1]!)?.toLocal();
    } finally {
      raf.closeSync();
    }
  } on FileSystemException {
    return null;
  }
}

/// Data e ora della lezione di [f], subito: dal nome dato dall'app,
/// altrimenti l'inizio della registrazione ([lessonStartedSync]) o la data
/// del file. Per le azioni, come [lessonTitleNow].
DateTime lessonWhenNow(NoteFile f) {
  final m = _leadingStamp.firstMatch(NotesStore.displayName(f.name));
  return (m == null ? null : _stampTime(m[1]!)) ??
      lessonStartedSync(f) ??
      f.modified;
}

/// «2026-10-05 08:30» → la data; null se non è una data vera.
DateTime? _stampTime(String stamp) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$')
      .firstMatch(stamp);
  if (m == null) return null;
  final v = [for (var i = 1; i <= 5; i++) int.parse(m[i]!)];
  final t = DateTime(v[0], v[1], v[2], v[3], v[4]);
  return t.month == v[1] && t.day == v[2] && t.hour == v[3] && t.minute == v[4]
      ? t
      : null;
}

/// [LessonTitle] di [f] con l'inizio della registrazione già letto.
Future<LessonTitle> lessonTitleOf(NoteFile f) async =>
    lessonTitle(f, started: await lessonStarted(f));

/// Come [lessonTitleOf], subito (vedi [lessonStartedSync]).
LessonTitle lessonTitleNow(NoteFile f) =>
    lessonTitle(f, started: lessonStartedSync(f));

/// Titolo da elenco su una riga: vedi [LessonTitle.title].
String noteListTitle(NoteFile f) => lessonTitle(f).title;

/// Data e ora del nome dato dall'app, con l'eventuale « (2)» dei doppioni.
final _lessonStamp = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})( \(\d+\))?$',
);

/// Titolo di una trascrizione della lezione [name] (intestazione «# …» del
/// file e voce del cestino): come nell'elenco, «Trascrizione 16-12-2026,
/// 10:30» o «Transcript 12-16-2026, 10:30 AM», nella lingua dell'app quando
/// si scrive. Le trascrizioni già salvate non si riscrivono; quelle con gli
/// orari delle frasi, le sole che [isAppTranscript] deve riconoscere,
/// iniziano tutte con «# Trascrizione». Con un nome scelto dall'utente
/// data e ora sono [when], l'inizio della registrazione
/// ([recordingStart]); senza, resta il nome: «Trascrizione Integrali».
String transcriptHeading(String name, {DateTime? when}) {
  final prefix = tr('Trascrizione ', 'Transcript ');
  final t = recordingListTitle(name, prefix: prefix);
  if (t != NotesStore.displayName(name)) return t;
  return when == null ? '$prefix$t' : '$prefix${_stamp(when)}';
}

/// Inizio della registrazione [audioPath]: quello scritto nel suo `.json`
/// o, per l'audio importato senza, la data del file.
Future<DateTime> recordingStart(String audioPath) async {
  final started = (await RecordingMeta.load(audioPath)).started;
  if (started != null) return started.toLocal();
  try {
    return await File(audioPath).lastModified();
  } on FileSystemException {
    return DateTime.now();
  }
}

/// Fine del titolo salvato per l'originale di una registrazione tagliata.
const _trimmedEnds = [' (prima del taglio)', ' (before trimming)'];

/// Cartella degli appunti di nome [dir] («Claude» è il nome di prima di
/// «AI»); null per le altre.
NoteFolder? _noteFolderNamed(String dir) {
  if (dir == 'Claude') return NoteFolder.ai;
  for (final f in NoteFolder.values) {
    if (f.dirName == dir) return f;
  }
  return null;
}

Future<DateTime?> _startedIn(File json) async {
  final m = _startedKey.firstMatch(await readHead(json, 300));
  return m == null ? null : DateTime.tryParse(m[1]!)?.toLocal();
}

/// Nome mostrato di un elemento di «Eliminati di recente» [e] (la sua
/// cartella è [folder]), come nelle card del corso: lo si ricava dal file
/// eliminato, così anche gli elementi salvati con i titoli di prima si
/// vedono «Riassunto 16-12-2026, 10:30» con il nome scelto sotto. Data e
/// ora per un nome scelto dall'utente: l'inizio della registrazione (dal
/// suo `.json`, nel cestino o ancora nella cartella del corso), altrimenti
/// la data del file. Gli elementi che non sono file degli appunti restano
/// con il titolo salvato.
Future<LessonTitle> trashTitle(TrashEntry e, Directory folder) async {
  (String, String)? main;
  String? json;
  for (final (name, origin) in e.files) {
    if (p.extension(origin).toLowerCase() == '.json') {
      json ??= name;
    } else {
      main ??= (name, origin);
    }
  }
  final stored = e.title;
  if (main == null) return LessonTitle(stored);
  final (trashName, origin) = main;
  final nf = _noteFolderNamed(p.basename(p.dirname(origin)));
  if (nf == null) return LessonTitle(stored);
  final name = p.basenameWithoutExtension(origin);
  DateTime? when;
  final shown = NotesStore.displayName(name);
  final m = _leadingStamp.firstMatch(shown);
  final stamped = m != null && _stampTime(m[1]!) != null;
  if (!stamped && isLessonFolder(nf)) {
    when = json != null
        ? await _startedIn(File(p.join(folder.path, json)))
        : null;
    when ??= await _startedIn(
      File(
        p.join(
          p.dirname(p.dirname(origin)),
          NoteFolder.recordings.dirName,
          '$name.json',
        ),
      ),
    );
  }
  if (!stamped && when == null) {
    try {
      when = await File(p.join(folder.path, trashName)).lastModified();
    } on FileSystemException {
      when = null;
    }
  }
  final t = lessonTitleFor(name, nf, when ?? e.deletedAt);
  if (!_trimmedEnds.any(stored.endsWith)) return t;
  return LessonTitle(
    '${t.title}${tr(' (prima del taglio)', ' (before trimming)')}',
    t.own,
  );
}
