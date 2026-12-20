import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:university_notes/core/i18n/lang.dart';
import 'package:university_notes/features/notes/course_notes_screen.dart';
import 'package:university_notes/features/notes/lesson_names.dart';
import 'package:university_notes/features/notes/lesson_transcripts.dart';
import 'package:university_notes/features/notes/notes_store.dart';
import 'package:university_notes/features/notes/recorder/recording_meta.dart';

void main() {
  tearDown(() => AppLang.current.value = AppLanguage.it);

  group('nome della registrazione nell\'elenco', () {
    final stem = NotesStore.lessonBaseName(DateTime(2026, 12, 16, 10, 30));

    test('in italiano: giorno-mese-anno e ora a 24 ore', () {
      expect(recordingListTitle(stem), '16-12-2026, 10:30');
      expect(
        recordingListTitle(
          NotesStore.lessonBaseName(DateTime(2026, 1, 5, 14, 5)),
        ),
        '05-01-2026, 14:05',
      );
      // doppione dello stesso minuto
      expect(recordingListTitle('$stem (2)'), '16-12-2026, 10:30 (2)');
      // nome delle registrazioni più vecchie, «08-30» al posto di «08:30»
      expect(recordingListTitle('2026-10-05 08-30'), '05-10-2026, 08:30');
    });

    test('in inglese: mese-giorno-anno e AM/PM', () {
      AppLang.current.value = AppLanguage.en;
      expect(recordingListTitle(stem), '12-16-2026, 10:30 AM');
      expect(
        recordingListTitle(
          NotesStore.lessonBaseName(DateTime(2026, 12, 16, 14, 5)),
        ),
        '12-16-2026, 2:05 PM',
      );
      expect(
        recordingListTitle(
          NotesStore.lessonBaseName(DateTime(2026, 12, 16, 0, 15)),
        ),
        '12-16-2026, 12:15 AM',
      );
      expect(recordingListTitle('$stem (3)'), '12-16-2026, 10:30 AM (3)');
    });

    test('un nome scelto dall\'utente resta com\'è', () {
      expect(recordingListTitle('Integrali doppi'), 'Integrali doppi');
      expect(
        recordingListTitle('$stem integrali'),
        '2026-12-16 10:30 integrali',
      );
      expect(recordingListTitle('2026-13-40 25:99'), '2026-13-40 25:99');
      expect(recordingListTitle(''), '');
    });
  });

  test('trascrizioni e riassunti: «Trascrizione»/«Riassunto» davanti', () {
    final stem = NotesStore.lessonBaseName(DateTime(2026, 12, 16, 10, 30));
    NoteFile f(NoteFolder folder, String name) =>
        NoteFile(File('$name.md'), folder, DateTime(2026), 0);
    expect(
      noteListTitle(f(NoteFolder.transcripts, stem)),
      'Trascrizione 16-12-2026, 10:30',
    );
    expect(
      noteListTitle(f(NoteFolder.summaries, '$stem (2)')),
      'Riassunto 16-12-2026, 10:30 (2)',
    );
    expect(noteListTitle(f(NoteFolder.recordings, stem)), '16-12-2026, 10:30');
    // file allegato ai riassunti: data del file, il suo nome sotto
    expect(
      lessonTitle(f(NoteFolder.summaries, 'Appunti Rossi')),
      const LessonTitle('Riassunto 01-01-2026, 00:00', 'Appunti Rossi'),
    );
    // note e risposte dell'AI: la parola, data e ora del nome
    expect(noteListTitle(f(NoteFolder.notes, stem)), 'Nota 16-12-2026, 10:30');
    expect(
      lessonTitle(f(NoteFolder.notes, '$stem Nota')),
      const LessonTitle('Nota 16-12-2026, 10:30'),
    );
    expect(
      lessonTitle(f(NoteFolder.notes, '$stem Nota (2)')),
      const LessonTitle('Nota 16-12-2026, 10:30 (2)'),
    );
    // nota rinominata partendo dal nome dato dall'app: il resto sotto
    expect(
      lessonTitle(f(NoteFolder.notes, '$stem Formule')),
      const LessonTitle('Nota 16-12-2026, 10:30', 'Formule'),
    );
    // nome senza data: la data del file
    expect(
      lessonTitle(f(NoteFolder.ai, 'Domande esame')),
      const LessonTitle('Risposta AI 01-01-2026, 00:00', 'Domande esame'),
    );
    AppLang.current.value = AppLanguage.en;
    expect(
      noteListTitle(f(NoteFolder.transcripts, stem)),
      'Transcript 12-16-2026, 10:30 AM',
    );
    expect(
      noteListTitle(f(NoteFolder.summaries, stem)),
      'Summary 12-16-2026, 10:30 AM',
    );
    expect(
      lessonTitle(f(NoteFolder.notes, '$stem Note')),
      const LessonTitle('Note 12-16-2026, 10:30 AM'),
    );
    expect(
      noteListTitle(f(NoteFolder.ai, stem)),
      'AI answer 12-16-2026, 10:30 AM',
    );
  });

  test('intestazione della trascrizione: «Trascrizione 16-12-2026, 10:30»', () {
    final stem = NotesStore.lessonBaseName(DateTime(2026, 12, 16, 10, 30));
    expect(transcriptHeading(stem), 'Trascrizione 16-12-2026, 10:30');
    expect(
      transcriptHeading('$stem (2)'),
      'Trascrizione 16-12-2026, 10:30 (2)',
    );
    // nome scelto dall'utente: data e ora dell'inizio della registrazione
    expect(
      transcriptHeading('Integrali doppi', when: DateTime(2026, 12, 16, 14, 5)),
      'Trascrizione 16-12-2026, 14:05',
    );
    // senza l'inizio (non succede salvando): resta il nome
    expect(
      transcriptHeading('Integrali doppi'),
      'Trascrizione Integrali doppi',
    );
    // è ancora una trascrizione dell'app
    expect(isAppTranscript('# ${transcriptHeading(stem)}\n\ntesto'), isTrue);
    AppLang.current.value = AppLanguage.en;
    expect(transcriptHeading(stem), 'Transcript 12-16-2026, 10:30 AM');
    expect(
      transcriptHeading('Integrali doppi', when: DateTime(2026, 12, 16, 14, 5)),
      'Transcript 12-16-2026, 2:05 PM',
    );
  });

  group('nomi scelti dall\'utente: data e ora, il nome sotto', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('um_nomi_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    NoteFile file(NoteFolder folder, String name, String ext) {
      final dir = Directory(p.join(tmp.path, 'Analisi', folder.dirName))
        ..createSync(recursive: true);
      final f = File(p.join(dir.path, '$name$ext'))..writeAsStringSync('x');
      return NoteFile(f, folder, DateTime(2026, 12, 20, 9), 1);
    }

    test('lezione rinominata: inizio della registrazione dal .json', () async {
      final rec = file(NoteFolder.recordings, 'Integrali doppi', '.m4a');
      await RecordingMeta(
        duration: const Duration(minutes: 90),
        started: DateTime(2026, 12, 16, 10, 30),
      ).save(rec.file.path);
      final tr = file(NoteFolder.transcripts, 'Integrali doppi', '.md');
      final sm = file(NoteFolder.summaries, 'Integrali doppi', '.md');
      expect(
        await lessonTitleOf(rec),
        const LessonTitle('16-12-2026, 10:30', 'Integrali doppi'),
      );
      expect(
        await lessonTitleOf(tr),
        const LessonTitle('Trascrizione 16-12-2026, 10:30', 'Integrali doppi'),
      );
      expect(
        lessonTitleNow(sm).line,
        'Riassunto 16-12-2026, 10:30 · Integrali doppi',
      );
      expect(lessonWhenNow(sm), DateTime(2026, 12, 16, 10, 30));
    });

    test('senza registrazione (file allegato): la data del file', () async {
      final pdf = file(NoteFolder.summaries, 'Appunti Rossi', '.pdf');
      expect(
        await lessonTitleOf(pdf),
        const LessonTitle('Riassunto 20-12-2026, 09:00', 'Appunti Rossi'),
      );
    });

    test('nome dato dall\'app: niente da leggere, niente sotto', () async {
      final stem = NotesStore.lessonBaseName(DateTime(2026, 12, 16, 10, 30));
      final sm = file(NoteFolder.summaries, stem, '.md');
      expect(needsLessonStart(sm), isFalse);
      expect(
        await lessonTitleOf(sm),
        const LessonTitle('Riassunto 16-12-2026, 10:30'),
      );
      expect(lessonWhenNow(sm), DateTime(2026, 12, 16, 10, 30));
    });
  });

  test('durata: ore e minuti, minuti, secondi', () {
    expect(
      recordingDurationLabel(
        const Duration(hours: 1, minutes: 32, seconds: 50),
      ),
      '1 h 32 min',
    );
    expect(recordingDurationLabel(const Duration(hours: 2)), '2 h');
    expect(
      recordingDurationLabel(const Duration(minutes: 45, seconds: 10)),
      '45 min',
    );
    expect(recordingDurationLabel(const Duration(seconds: 40)), '40 s');
    expect(recordingDurationLabel(const Duration(seconds: -3)), '0 s');
  });

  test(
    'la durata si legge dai primi byte del .json salvato dall\'app',
    () async {
      final tmp = await Directory.systemTemp.createTemp('um_dur_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final audio = p.join(tmp.path, 'lezione.m4a');
      // file vero dell'app con forma d'onda lunga dopo la durata
      await RecordingMeta(
        duration: const Duration(minutes: 92),
        started: DateTime(2026, 12, 16, 10, 30),
        course: 'Analisi matematica I',
        bookmarks: [Bookmark(const Duration(minutes: 3), 'teorema')],
      ).save(audio);
      expect(await readRecordingDuration(audio), const Duration(minutes: 92));
      // senza .json (audio importato) o senza durata: non nota
      expect(
        await readRecordingDuration(p.join(tmp.path, 'altro.m4a')),
        isNull,
      );
      await RecordingMeta(course: 'x').save(p.join(tmp.path, 'vuota.m4a'));
      expect(
        await readRecordingDuration(p.join(tmp.path, 'vuota.m4a')),
        isNull,
      );
    },
  );
}
