import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/services/book_library.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/core/theme/app_tokens.dart';
import 'package:university_notes/features/notes/course_notes_screen.dart';
import 'package:university_notes/features/notes/note_viewer_screen.dart';
import 'package:university_notes/features/notes/notes_screen.dart';
import 'package:university_notes/features/notes/recently_deleted_screen.dart';
import 'package:university_notes/features/notes/notes_store.dart';
import 'package:university_notes/models/course.dart';
import 'package:university_notes/repositories/settings_repository.dart';

/// Nome sul disco di una lezione delle 8:30 («2026-10-05 08꞉30»).
final String _lesson = NotesStore.lessonBaseName(DateTime(2026, 10, 5, 8, 30));

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 40; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await t.pump();
  }
}

void main() {
  late Directory tmp;
  late AppServices s;
  late Course course;

  Future<void> setUpData(WidgetTester t) async {
    await t.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('um_notes_');
      final db = await AppDatabase.openInMemory();
      s = AppServices(
        db,
        library: BookLibrary(baseDir: () async => tmp),
        materialsLibrary: BookLibrary(
          baseDir: () async => tmp,
          folderName: 'materiali',
        ),
      );
      final store = NotesStore(
        s.settings,
        root: () async => Directory(p.join(tmp.path, 'Appunti')),
      );
      s = AppServices(
        db,
        library: s.library,
        materialsLibrary: s.materialsLibrary,
        notes: store,
      );
      final id = await s.courses.insert(
        const Course(
          externalId: 'polito:course:A',
          universityId: 'polito',
          name: 'Analisi matematica I',
          cfu: 10,
        ),
      );
      course = (await s.courses.all()).firstWhere((c) => c.id == id);
      final rec = await store.newRecordingPath(
        course,
        DateTime(2026, 10, 5, 8, 30),
        '.flac',
      );
      await File(rec).writeAsBytes(List.filled(2048, 0));
      // durata nel .json accanto all'audio: l'elenco la mostra al posto dei KB
      await File(p.setExtension(rec, '.json'))
          .writeAsString('{"versione":1,"durataMs":5520000}');
      await store.writeText(
        course,
        NoteFolder.transcripts,
        _lesson,
        '# Trascrizione\n\nciao',
      );
      await store.writeText(
        course,
        NoteFolder.summaries,
        _lesson,
        '# Riassunto\n\n==chiave==',
      );
    });
  }

  tearDown(() async {
    await s.database.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  testWidgets('elenco corsi con conteggio', (t) async {
    await setUpData(t);
    await t.pumpWidget(
      Provider.value(
        value: s,
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await _settle(t);
    expect(find.text('Analisi matematica I'), findsOneWidget);
    expect(find.text('3 file'), findsOneWidget);
    expect(find.text('Registra lezione'), findsOneWidget);
  });

  testWidgets('pagina del corso: sezioni, stato trascritta/riassunta, AI', (
    t,
  ) async {
    await setUpData(t);
    t.view.physicalSize = const Size(900, 2000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      Provider.value(
        value: s,
        child: MaterialApp(home: CourseNotesScreen(course: course)),
      ),
    );
    await _settle(t);
    expect(find.text('Registrazioni delle lezioni'), findsOneWidget);
    // La card «Trascrizioni» non c'è più: la trascrizione di Whisper si apre
    // da «Vedi trascrizione» sulla card della registrazione.
    expect(find.text('Trascrizioni'), findsNothing);
    expect(find.textContaining('riassunta'), findsOneWidget);
    // la registrazione si vede come «05-10-2026, 08:30» con la durata, il
    // riassunto della stessa lezione con «Riassunto» davanti
    expect(find.text('05-10-2026, 08:30'), findsOneWidget);
    expect(find.textContaining('1 h 32 min'), findsOneWidget);
    expect(find.textContaining('KB'), findsNothing);
    expect(find.text('Riassunto 05-10-2026, 08:30'), findsOneWidget);
    expect(find.text('2026-10-05 08:30'), findsNothing);
    expect(find.textContaining('Lezione'), findsNothing);
    expect(find.text("Domande d'esame"), findsOneWidget);
    expect(find.text('Studia con la tua AI di riferimento'), findsOneWidget);
    // card rinominate
    expect(find.text('Riassunti lezioni e Appunti'), findsOneWidget);
    expect(find.text('Note'), findsOneWidget);
    expect(find.text('Nessuna nota.'), findsOneWidget);
    // Whisper fatta → «Vedi trascrizione»; Gemini ancora da fare.
    expect(find.text('Trascrivi con Whisper'), findsNothing);
    expect(find.text('Vedi trascrizione'), findsOneWidget);
    expect(find.textContaining('con modello'), findsNothing);
    expect(find.text('Trascrivi con Gemini'), findsOneWidget);
    // Niente «Incolla …»; il cestino è un'icona sulla card.
    expect(find.textContaining('Incolla'), findsNothing);
    expect(find.byTooltip('Elimina la registrazione'), findsOneWidget);

    // Ctrl+F: cerca nei nomi e nel testo dei file.
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _settle(t);
    await t.enterText(find.byType(TextField), 'chiave');
    // la ricerca legge i file: su Windows ci vuole un po'
    await _settle(t);
    await _settle(t);
    expect(find.text('Riassunto 05-10-2026, 08:30'), findsOneWidget);
    expect(find.textContaining('==chiave=='), findsOneWidget);
    // la ricerca trova anche il testo delle trascrizioni
    await t.enterText(find.byType(TextField), 'ciao');
    await _settle(t);
    await _settle(t);
    expect(find.text('Trascrizioni'), findsOneWidget);
    expect(find.text('Trascrizione 05-10-2026, 08:30'), findsOneWidget);
    // si trova anche con la data come si vede
    await t.enterText(find.byType(TextField), 'riassunto 05-10');
    await _settle(t);
    await _settle(t);
    expect(find.text('Riassunto 05-10-2026, 08:30'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'introvabile');
    await _settle(t);
    await _settle(t);
    expect(find.text('Nessun file contiene questo testo.'), findsOneWidget);
  });

  testWidgets('riassunto allegato: data del file e il suo nome sotto', (
    t,
  ) async {
    await setUpData(t);
    await t.runAsync(() async {
      final dir = await s.notes.courseDir(course, NoteFolder.summaries);
      File(p.join(dir.path, 'Appunti Rossi.md'))
        ..writeAsStringSync('# Appunti')
        ..setLastModifiedSync(DateTime(2026, 12, 20, 9));
    });
    t.view.physicalSize = const Size(900, 2000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      Provider.value(
        value: s,
        child: MaterialApp(home: CourseNotesScreen(course: course)),
      ),
    );
    await _settle(t);
    expect(find.text('Riassunto 20-12-2026, 09:00'), findsOneWidget);
    expect(find.text('Appunti Rossi'), findsOneWidget);
    // il riassunto della lezione: nessun nome sotto
    expect(find.text('Riassunto 05-10-2026, 08:30'), findsOneWidget);
  });

  testWidgets('Eliminati di recente: data e ora, il nome scelto sotto', (
    t,
  ) async {
    await setUpData(t);
    await t.runAsync(() async {
      await initializeDateFormatting('it_IT');
      final dir = await s.notes.courseDir(course, NoteFolder.summaries);
      final pdf = File(p.join(dir.path, 'Appunti Rossi.md'))
        ..writeAsStringSync('# Appunti')
        ..setLastModifiedSync(DateTime(2026, 12, 20, 9));
      // titolo salvato come prima del 20/12/2026
      await s.trash.trash([pdf], title: 'Appunti Rossi', course: course.name);
    });
    await t.pumpWidget(
      Provider.value(
        value: s,
        child: const MaterialApp(home: RecentlyDeletedScreen()),
      ),
    );
    await _settle(t);
    expect(find.text('Riassunto 20-12-2026, 09:00'), findsOneWidget);
    expect(
      find.textContaining(RegExp('^Appunti Rossi\nAnalisi matematica I')),
      findsOneWidget,
    );
  });

  testWidgets('lettore: titolo «Riassunto 05-10-2026, 08:30»', (t) async {
    await setUpData(t);
    final files = (await t.runAsync(() => s.notes.list(course)))!;
    final summary = files[NoteFolder.summaries]!.single;
    await t.pumpWidget(
      Provider.value(
        value: s,
        child: MaterialApp(
          home: NoteViewerScreen(course: course, note: summary),
        ),
      ),
    );
    await _settle(t);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Riassunto 05-10-2026, 08:30'),
      ),
      findsOneWidget,
    );
  });

  test('«Svuota» leggibile: colori di errore del tema, contrasto AA', () {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      final style = emptyTrashButtonStyle(theme);
      final bg = style.backgroundColor!.resolve({})!;
      final fg = style.foregroundColor!.resolve({})!;
      expect(bg, theme.colorScheme.errorContainer);
      expect(fg, theme.colorScheme.onErrorContainer);
      expect(contrastRatio(fg, bg), greaterThanOrEqualTo(4.5));
    }
  });

  test('rinomina: la lezione insieme a trascrizione e riassunto', () async {
    tmp = await Directory.systemTemp.createTemp('um_notes_');
    final db = await AppDatabase.openInMemory();
    final store = NotesStore(
      SettingsRepository(db),
      root: () async => Directory(p.join(tmp.path, 'Appunti')),
    );
    s = AppServices(db, notes: store);
    final c = const Course(id: 1, universityId: 'polito', name: 'Chimica');
    final rec = File(
      await store.newRecordingPath(c, DateTime(2026, 10, 5, 8, 30), '.m4a'),
    )..writeAsStringSync('a');
    final tr = await store.writeText(c, NoteFolder.transcripts, _lesson, 'x');
    File(p.setExtension(tr.path, '.pdf')).writeAsStringSync('pdf');
    await store.writeText(c, NoteFolder.transcripts, '$_lesson (Gemini)', 'g');
    await store.writeText(c, NoteFolder.notes, _lesson, 'y');
    final files = await store.list(c);
    final moves = await store.rename(
      c,
      files[NoteFolder.recordings]!.single,
      'Stechiometria: esercizi',
    );
    expect(moves, hasLength(4));
    final after = await store.list(c);
    // sul disco i due punti sono «꞉» (ammesso da Windows), all'utente «:»
    const onDisk = 'Stechiometria꞉ esercizi';
    expect(after[NoteFolder.recordings]!.single.name, onDisk);
    expect(
      after[NoteFolder.recordings]!.single.title,
      'Stechiometria: esercizi',
    );
    expect(
      after[NoteFolder.transcripts]!.map((f) => p.basename(f.file.path)),
      containsAll(['$onDisk.md', '$onDisk.pdf', '$onDisk (Gemini).md']),
    );
    // Gli appunti personali non fanno parte della lezione.
    expect(after[NoteFolder.notes]!.single.name, _lesson);
    expect(rec.existsSync(), isFalse);
    // Nome già usato: errore, nessun file toccato.
    await store.writeText(c, NoteFolder.summaries, 'Occupato', 'z');
    await expectLater(
      store.rename(c, after[NoteFolder.recordings]!.single, 'Occupato'),
      throwsA(isA<FileSystemException>()),
    );
    expect((await store.list(c))[NoteFolder.recordings]!.single.name, onDisk);
  });

  group('nome della lezione con l\'orario', () {
    test('nome predefinito: due punti, senza «Lezione»', () {
      final t = DateTime(2026, 10, 5, 14, 4);
      final base = NotesStore.lessonBaseName(t);
      // sul disco «꞉» (U+A789): i due punti veri non sono ammessi da Windows
      expect(
        base,
        '2026-10-05 14꞉'
        '04',
      );
      expect(base, isNot(contains(':')));
      expect(base, isNot(contains('Lezione')));
      expect(NotesStore.displayName(base), '2026-10-05 14:04');
      // mezzanotte e orari con una cifra
      expect(
        NotesStore.displayName(
          NotesStore.lessonBaseName(DateTime(2026, 1, 2, 0, 5)),
        ),
        '2026-01-02 00:05',
      );
    });

    test('registrazioni di prima («14-04 Lezione»): si mostrano con «:»', () {
      expect(
        NotesStore.displayName('2026-10-05 14-04 Lezione'),
        '2026-10-05 14:04 Lezione',
      );
      expect(
        NotesStore.displayName('2026-10-05 14-04 Lezione (Gemini)'),
        '2026-10-05 14:04 Lezione (Gemini)',
      );
      expect(NotesStore.displayName('2026-10-05 14-04'), '2026-10-05 14:04');
      // un nome qualunque non cambia
      expect(
        NotesStore.displayName('Analisi 2-3 esercizi'),
        'Analisi 2-3 esercizi',
      );
      expect(
        NotesStore.displayName('2026-10-05 Lezione'),
        '2026-10-05 Lezione',
      );
      expect(NotesStore.displayName('2026-10-05 14-045'), '2026-10-05 14-045');
    });

    test('il nome sul disco è valido su Windows', () {
      final base = NotesStore.lessonBaseName(DateTime(2026, 10, 5, 14, 4));
      expect(NotesStore.safeName(base, windows: true), base);
      // titolo scritto con «:» → nome del file con «꞉»
      expect(NotesStore.fileStem('2026-10-05 14:04'), base);
      expect(NotesStore.fileStem('Analisi: limiti'), 'Analisi꞉ limiti');
    });

    test('nuova registrazione: file con l\'orario «꞉»', () async {
      tmp = await Directory.systemTemp.createTemp('um_notes_');
      final db = await AppDatabase.openInMemory();
      final store = NotesStore(
        SettingsRepository(db),
        root: () async => Directory(p.join(tmp.path, 'Appunti')),
      );
      s = AppServices(db, notes: store);
      const c = Course(id: 1, universityId: 'polito', name: 'Chimica');
      final a = await store.newRecordingPath(
        c,
        DateTime(2026, 10, 5, 14, 4),
        '.m4a',
      );
      expect(
        p.basename(a),
        '2026-10-05 14꞉'
        '04.m4a',
      );
      File(a).writeAsStringSync('a');
      // stesso minuto: « (2)», niente sovrascrittura
      final b = await store.newRecordingPath(
        c,
        DateTime(2026, 10, 5, 14, 4),
        '.m4a',
      );
      expect(
        p.basename(b),
        '2026-10-05 14꞉'
        '04 (2).m4a',
      );
      final listed = (await store.list(c))[NoteFolder.recordings]!.single;
      expect(listed.title, '2026-10-05 14:04');
    });

    test('rinomina: lo stesso nome scritto con «:» non tocca la registrazione '
        'di prima', () async {
      tmp = await Directory.systemTemp.createTemp('um_notes_');
      final db = await AppDatabase.openInMemory();
      final store = NotesStore(
        SettingsRepository(db),
        root: () async => Directory(p.join(tmp.path, 'Appunti')),
      );
      s = AppServices(db, notes: store);
      const c = Course(id: 1, universityId: 'polito', name: 'Chimica');
      final dir = await store.courseDir(c, NoteFolder.recordings);
      File(p.join(dir.path, '2026-10-05 14-04 Lezione.m4a'))
          .writeAsStringSync('a');
      final old = (await store.list(c))[NoteFolder.recordings]!.single;
      // l'utente la vede come «14:04» e la apre in «Rinomina»
      expect(old.title, '2026-10-05 14:04 Lezione');
      expect(await store.rename(c, old, old.title), isEmpty);
      expect(
        (await store.list(c))[NoteFolder.recordings]!.single.name,
        '2026-10-05 14-04 Lezione',
      );
    });
  });

  testWidgets('Registra: niente card «Blocchi appunti OneNote»', (t) async {
    await setUpData(t);
    // (la card compariva con l'account Microsoft collegato: gli appunti
    // OneNote si allegano dalla registrazione e da Studio)
    await t.pumpWidget(
      Provider.value(
        value: s,
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await _settle(t);
    expect(find.text('Analisi matematica I'), findsOneWidget);
    expect(find.text('Blocchi appunti OneNote'), findsNothing);
    expect(find.textContaining('OneNote'), findsNothing);
  });
}
