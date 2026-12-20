import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:university_notes/features/notes/lesson_names.dart';
import 'package:university_notes/features/notes/notes_store.dart';
import 'package:university_notes/features/notes/recorder/recording_meta.dart';
import 'package:university_notes/features/notes/recycle_bin.dart';

/// Nomi mostrati in «Eliminati di recente»: come nelle card del corso,
/// anche per gli elementi salvati con i titoli di prima.
void main() {
  late Directory root;
  late RecycleBin bin;
  final stem = NotesStore.lessonBaseName(DateTime(2026, 12, 16, 10, 30));

  setUp(() {
    root = Directory.systemTemp.createTempSync('um_cestino_nomi_');
    bin = RecycleBin(() async => root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  File file(NoteFolder folder, String name) {
    final dir = Directory(p.join(root.path, 'Analisi', folder.dirName))
      ..createSync(recursive: true);
    return File(p.join(dir.path, name))..writeAsStringSync('x');
  }

  Future<LessonTitle> shown(TrashEntry? e) async =>
      trashTitle(e!, Directory(p.join((await bin.dir()).path, e.id)));

  test('titolo salvato prima: riassunto della lezione', () async {
    final e = await bin.trash([
      file(NoteFolder.summaries, '$stem.md'),
    ], title: 'Riassunti – 2026-12-16 10:30');
    expect(await shown(e), const LessonTitle('Riassunto 16-12-2026, 10:30'));
  });

  test('registrazione rinominata: inizio dal .json nel cestino', () async {
    final audio = file(NoteFolder.recordings, 'Integrali.m4a');
    await RecordingMeta(
      duration: const Duration(minutes: 90),
      started: DateTime(2026, 12, 16, 10, 30),
    ).save(audio.path);
    final e = await bin.trash([
      audio,
      RecordingMeta.sidecarOf(audio.path),
    ], title: 'Integrali');
    expect(await shown(e), const LessonTitle('16-12-2026, 10:30', 'Integrali'));
  });

  test('trascrizione rinominata: inizio dal .json rimasto nel corso', () async {
    final audio = file(NoteFolder.recordings, 'Integrali.m4a');
    await RecordingMeta(started: DateTime(2026, 12, 16, 10, 30))
        .save(audio.path);
    final e = await bin.trash([
      file(NoteFolder.transcripts, 'Integrali.md'),
    ], title: 'Integrali');
    expect((await shown(e)).line, 'Trascrizione 16-12-2026, 10:30 · Integrali');
  });

  test('file allegato: la data del file, il nome sotto', () async {
    final pdf = file(NoteFolder.summaries, 'Appunti Rossi.pdf')
      ..setLastModifiedSync(DateTime(2026, 12, 20, 9));
    final e = await bin.trash([pdf], title: 'Appunti Rossi');
    expect(
      await shown(e),
      const LessonTitle('Riassunto 20-12-2026, 09:00', 'Appunti Rossi'),
    );
  });

  test('nota e risposta dell\'AI (anche nella cartella «Claude»)', () async {
    final note = await bin.trash([
      file(NoteFolder.notes, '$stem Nota.md'),
    ], title: '2026-12-16 10:30 Nota');
    expect(await shown(note), const LessonTitle('Nota 16-12-2026, 10:30'));
    final dir = Directory(p.join(root.path, 'Analisi', 'Claude'))
      ..createSync(recursive: true);
    final ai = await bin.trash([
      File(p.join(dir.path, '$stem.md'))..writeAsStringSync('x'),
    ], title: '2026-12-16 10:30');
    expect(await shown(ai), const LessonTitle('Risposta AI 16-12-2026, 10:30'));
  });

  test(
    'originale di un taglio: «(prima del taglio)» dopo data e ora',
    () async {
      final e = await bin.trash([
        file(NoteFolder.recordings, '$stem.m4a'),
      ], title: '2026-12-16 10:30 (prima del taglio)');
      expect(
        await shown(e),
        const LessonTitle('16-12-2026, 10:30 (prima del taglio)'),
      );
    },
  );

  test('file che non è degli appunti: il titolo salvato', () async {
    final dir = Directory(p.join(root.path, 'altro'))..createSync();
    final e = await bin.trash([
      File(p.join(dir.path, 'foto.jpg'))..writeAsStringSync('x'),
    ], title: 'Foto della lavagna');
    expect(await shown(e), const LessonTitle('Foto della lavagna'));
  });
}
