import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/i18n/lang.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/services/book_library.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/features/cloud/incoming_files.dart';
import 'package:university_notes/features/cloud/incoming_files_host.dart';
import 'package:university_notes/features/reader/files_screen.dart';
import 'package:university_notes/models/course.dart';

Future<void> _settle(WidgetTester tester, [int rounds = 40]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
}

void main() {
  testWidgets('file condivisi: si sceglie l\'insegnamento (due pulsanti) e '
      'finiscono in Materiali', (tester) async {
    late AppServices s;
    late Directory tmp;
    late File shared;
    await tester.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('incoming_host_');
      final db = await AppDatabase.openInMemory();
      s = AppServices(
        db,
        materialsLibrary: BookLibrary(
          baseDir: () async => tmp,
          folderName: BookLibrary.materialsFolder,
        ),
      );
      await s.courses.insert(
        const Course(name: 'Fisica I', universityId: 'polito'),
      );
      shared = File(p.join(tmp.path, 'cache_slide.pdf'))
        ..writeAsStringSync('pdf');
    });
    bool? saved;
    await tester.pumpWidget(
      Provider<AppServices>.value(
        value: s,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  saved = await saveIncomingFiles(context, [
                    IncomingFile(shared.path, 'slide.pdf', temporary: true),
                  ]);
                },
                child: const Text('ricevi'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ricevi'));
    await _settle(tester);
    expect(find.text('Dove salvare il file?'), findsOneWidget);
    // al massimo due pulsanti nel dialogo
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.byType(TextButton)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.byType(FilledButton)),
      findsOneWidget,
    );
    // niente «Da ordinare» (in nessuna lingua) e nessun insegnamento già
    // scelto: «Salva» si attiva dopo la scelta
    expect(find.text('Da ordinare'), findsNothing);
    expect(find.text('To sort'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(
            find.descendant(of: dialog, matching: find.byType(FilledButton)),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('Scegli l\'insegnamento'));
    await _settle(tester, 10);
    // solo il nome dell'insegnamento, senza sigla dell'ateneo
    expect(find.text('Fisica I').last, findsOneWidget);
    expect(find.textContaining('PoliTo'), findsNothing);
    await tester.tap(find.text('Fisica I').last);
    await _settle(tester, 10);
    await tester.tap(find.text('Salva'));
    await _settle(tester);
    // copia dei file asincrona: con tutta la suite in corso può tardare
    for (var i = 0; i < 40 && saved == null; i++) {
      await _settle(tester, 10);
    }
    expect(saved, isTrue);
    final out = File(p.join(tmp.path, 'materiali', 'Fisica I', 'slide.pdf'));
    await tester.runAsync(() async {
      expect(await out.readAsString(), 'pdf');
      expect(await shared.exists(), isFalse);
    });
    // nessun servizio collegato: lo dice il messaggio
    expect(
      find.textContaining('Collega Google Drive o OneDrive'),
      findsOneWidget,
    );
    // nessuna cartella «Da ordinare» creata
    expect(
      Directory(
        p.join(tmp.path, 'materiali', IncomingDestination.legacyUnsortedName),
      ).existsSync(),
      isFalse,
    );
    await tester.runAsync(() async {
      await s.database.close();
      await tmp.delete(recursive: true);
    });
  });

  testWidgets('Materiali: «Da ordinare» delle versioni precedenti vuota non si '
      'mostra, con dei file resta raggiungibile', (tester) async {
    late Directory materials;
    late Directory legacy;
    await tester.runAsync(() async {
      materials = await Directory.systemTemp.createTemp('materiali_');
      legacy = Directory(
        p.join(materials.path, IncomingDestination.legacyUnsortedName),
      )..createSync();
      Directory(p.join(materials.path, 'Fisica I')).createSync();
    });
    addTearDown(() => materials.deleteSync(recursive: true));
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: FolderBrowserScreen(
            dir: materials,
            title: 'Materiali',
            hideIfEmpty: const {IncomingDestination.legacyUnsortedName},
          ),
        ),
      );
      await _settle(tester, 10);
    }

    await open();
    expect(find.text('Fisica I'), findsOneWidget);
    expect(find.text('Da ordinare'), findsNothing);

    // con un file dentro: cartella normale, si apre e il file c'è
    await tester.runAsync(
      () => File(p.join(legacy.path, 'dispense.pdf')).writeAsString('pdf'),
    );
    await open();
    expect(find.text('Da ordinare'), findsOneWidget);
    await tester.tap(find.text('Da ordinare'));
    await _settle(tester, 10);
    expect(find.text('dispense.pdf'), findsOneWidget);

    // in inglese: «To sort» (solo il nome mostrato, sul disco resta)
    AppLang.current.value = AppLanguage.en;
    addTearDown(() => AppLang.current.value = AppLanguage.it);
    await open();
    expect(find.text('To sort'), findsOneWidget);
    expect(find.text('Da ordinare'), findsNothing);
    await tester.tap(find.text('To sort'));
    await _settle(tester, 10);
    expect(find.text('dispense.pdf'), findsOneWidget);
    expect(find.text('Da ordinare'), findsNothing);
    await tester.runAsync(() async {
      expect(await File(p.join(legacy.path, 'dispense.pdf')).exists(), isTrue);
    });
  });

  testWidgets('file condivisi senza insegnamenti: lo si dice, «Salva» resta '
      'spento e Annulla non salva niente', (tester) async {
    late AppServices s;
    late Directory tmp;
    late File shared;
    await tester.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('incoming_host_');
      final db = await AppDatabase.openInMemory();
      await db.db.delete('courses');
      s = AppServices(
        db,
        materialsLibrary: BookLibrary(
          baseDir: () async => tmp,
          folderName: BookLibrary.materialsFolder,
        ),
      );
      shared = File(p.join(tmp.path, 'cache_slide.pdf'))
        ..writeAsStringSync('pdf');
    });
    bool? saved;
    await tester.pumpWidget(
      Provider<AppServices>.value(
        value: s,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  saved = await saveIncomingFiles(context, [
                    IncomingFile(shared.path, 'slide.pdf', temporary: true),
                  ]);
                },
                child: const Text('ricevi'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ricevi'));
    await _settle(tester);
    expect(find.byKey(const Key('incoming-no-courses')), findsOneWidget);
    expect(find.text('Da ordinare'), findsNothing);
    final dialog = find.byType(AlertDialog);
    expect(
      tester
          .widget<FilledButton>(
            find.descendant(of: dialog, matching: find.byType(FilledButton)),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('Annulla'));
    await _settle(tester);
    expect(saved, isFalse);
    await tester.runAsync(() async {
      expect(
        Directory(p.join(tmp.path, 'materiali')).existsSync() &&
            Directory(p.join(tmp.path, 'materiali')).listSync().isNotEmpty,
        isFalse,
      );
      await s.database.close();
      await tmp.delete(recursive: true);
    });
  });
}
