// Backup dimostrativo per registrare i video di UniNotes (pacchetto
// «popolamento», vedi privato/social/popolamento_demo).
//
// Non fa parte della suite normale: salta se manca UNINOTES_DEMO=1.
//   $env:UNINOTES_DEMO='1'
//   $env:UNINOTES_DEMO_DIR='D:\percorso\uscita'   # facoltativo
//   & D:\tools\flutter\bin\flutter.bat test --no-pub test/screenshot/demo_backup_test.dart
//
// 1. «genera»: profilo vuoto → dati di demo_dati.dart → backup JSON
//    (uninotes_demo.json), lo stesso formato di Impostazioni → Esporta dati.
// 2. «ripristino»: un'app nuova configurata su un ALTRO corso (come chi ha
//    appena fatto il primo avvio) importa il file con BackupService.importJson
//    (lo stesso di Importa dati) e si controllano Home, Medie, Studio e Libri,
//    con gli screenshot in formato telefono e PC per guardarli.
// Con UNINOTES_DEMO_FILE si controlla un file già esistente (per esempio
// dopo sposta_date.py) invece di generarlo.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:university_notes/core/catalog/catalog_models.dart';
import 'package:university_notes/core/catalog/path_setup.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/services/backup_service.dart';
import 'package:university_notes/features/notes/recorder/recording_overlay.dart'
    show appNavigatorKey;
import 'package:university_notes/main.dart';
import 'package:university_notes/models/exam.dart';

import '../support/monkey_harness.dart';
import 'demo_dati.dart';

final _attivo = Platform.environment['UNINOTES_DEMO'] == '1';
final _fileDato = Platform.environment['UNINOTES_DEMO_FILE'] ?? '';
Directory get _uscita => Directory(
  Platform.environment['UNINOTES_DEMO_DIR'] ??
      p.join(Directory.current.path, 'build', 'demo'),
);
File get _backup => _fileDato.isNotEmpty
    ? File(_fileDato)
    : File(p.join(_uscita.path, 'uninotes_demo.json'));

Future<void> _caricaFont() async {
  final flutterRoot =
      Platform.environment['FLUTTER_ROOT'] ?? r'D:\tools\flutter';
  Future<void> famiglia(String nome, List<String> file) async {
    final l = FontLoader(nome);
    for (final f in file) {
      l.addFont(Future.value(ByteData.sublistView(File(f).readAsBytesSync())));
    }
    await l.load();
  }

  String f(String n) => p.join('assets', 'fonts', n);
  await famiglia('IBMPlexSans', [
    for (final n in ['Light', 'Regular', 'Italic', 'Medium', 'SemiBold', 'Bold'])
      f('IBMPlexSans-$n.ttf'),
  ]);
  await famiglia('IBMPlexMono', [
    f('IBMPlexMono-Regular.ttf'),
    f('IBMPlexMono-SemiBold.ttf'),
  ]);
  final mf = p.join(flutterRoot, 'bin', 'cache', 'artifacts', 'material_fonts');
  await famiglia('MaterialIcons', [p.join(mf, 'materialicons-regular.otf')]);
  await famiglia('Roboto', [
    p.join(mf, 'roboto-regular.ttf'),
    p.join(mf, 'roboto-bold.ttf'),
  ]);
}

Future<void> _attendi(WidgetTester t, {int giri = 14}) async {
  for (var i = 0; i < giri; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await t.pump(const Duration(milliseconds: 80));
  }
  for (var i = 0; i < 150; i++) {
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await t.pump(const Duration(milliseconds: 80));
  }
  await t.pump(const Duration(milliseconds: 200));
}

Future<void> _scatta(WidgetTester t, GlobalKey key, String nome, double dpr) async {
  await _attendi(t, giri: 4);
  await t.runAsync(() async {
    final b = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await b.toImage(pixelRatio: dpr);
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(p.join(_uscita.path, 'verifica'))
      ..createSync(recursive: true);
    File(p.join(dir.path, '$nome.png'))
        .writeAsBytesSync(bytes!.buffer.asUint8List());
    img.dispose();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    if (!_attivo) return;
    await _caricaFont();
    Intl.defaultLocale = 'it_IT';
    await initializeDateFormatting('it_IT');
  });

  testWidgets(
    'genera il backup dimostrativo',
    (t) async {
      if (_fileDato.isNotEmpty) return;
      final tmp = (await t.runAsync(() => Directory.systemTemp.createTemp('demo_')))!;
      final db = (await t.runAsync(AppDatabase.openInMemory))!;
      final s = (await t.runAsync(() => monkeyServices(db, tmp)))!;
      await t.runAsync(() => riempiDemo(s));
      final mappa = (await t.runAsync(() => BackupService(db).exportMap()))!;
      _uscita.createSync(recursive: true);
      _backup.writeAsStringSync(jsonEncode(mappa));
      // ignore: avoid_print
      print('backup: ${_backup.path} (${_backup.lengthSync()} byte)');
      expect(BackupService.looksLikeBackup(_backup.readAsStringSync()), isTrue);
      await t.runAsync(db.close);
    },
    skip: !_attivo,
  );

  for (final (nome, logico, dpr, piattaforma) in const [
    ('telefono', Size(390, 844), 3.0, 'android'),
    ('pc', Size(1280, 800), 1.5, 'windows'),
  ]) {
    testWidgets(
      'ripristino del backup ($nome)',
      (t) async {
        t.view.physicalSize = Size(logico.width * dpr, logico.height * dpr);
        t.view.devicePixelRatio = dpr;
        addTearDown(t.view.reset);
        final tmp = (await t.runAsync(() => Directory.systemTemp.createTemp('demo_r_')))!;
        final db = (await t.runAsync(AppDatabase.openInMemory))!;
        final s = (await t.runAsync(
          () => monkeyServices(
            db,
            tmp,
            options: MonkeyOptions(platform: piattaforma, liveSpeech: true),
          ),
        ))!;
        // come chi ha appena finito il primo avvio su un altro corso
        await t.runAsync(
          () => PathSetupService(s).apply(
            const PathSelection(
              ateneo: kAteneoDemo,
              tipo: TipoCorso.lm,
              manualName: 'Corso scelto al primo avvio',
              manualClass: 'LM-32',
              manualDuration: 2,
              year: 1,
            ),
            now: DateTime.now(),
            remote: false,
          ),
        );
        final json = _backup.readAsStringSync();
        final righe = (await t.runAsync(() => BackupService(db).importJson(json)))!;
        // ignore: avoid_print
        print('ripristinate: $righe');
        await t.runAsync(s.loadProfile);
        expect(s.profile.value!.degreeName, 'Ingegneria Informatica');
        final corsi = (await t.runAsync(s.courses.all))!;
        expect(corsi.map((c) => c.name), contains('Algoritmi e strutture dati'));
        expect(corsi.any((c) => c.name == 'Corso scelto al primo avvio'), isFalse);
        final esami = (await t.runAsync(s.exams.all))!;
        final superati = esami
            .where((e) => e.status == ExamStatus.passed && e.kind == ExamKind.finalExam)
            .toList();
        expect(superati.map((e) => e.grade).toSet(), {24, 27, 30});
        expect(await t.runAsync(() => s.settings.get('theme_mode')), 'dark',
            reason: 'il tema scuro arriva con il backup');
        expect(esami.where((e) => e.date == null).length, 2,
            reason: 'due esami con «Data da aggiungere» (L05, L08)');

        final channels = MonkeyChannels(tmp)..speech = true;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.allMessagesHandler = channels.handle;
        addTearDown(() => messenger.allMessagesHandler = null);
        s.themeMode.value = ThemeMode.dark;
        final key = GlobalKey();
        await t.pumpWidget(
          RepaintBoundary(key: key, child: UniversityNotesApp(services: s)),
        );
        await _attendi(t, giri: 20);
        Future<void> vai(String sezione) async {
          appNavigatorKey.currentState?.popUntil((r) => r.isFirst);
          await _attendi(t, giri: 6);
          s.openRoute.call('sezione:$sezione');
          await _attendi(t);
        }

        Future<void> tocca(String testo) async {
          final f = find.text(testo);
          expect(f, findsWidgets, reason: '«$testo» non trovato');
          await t.tap(f.first, warnIfMissed: false);
          await _attendi(t);
        }

        await vai('Home');
        expect(find.text('Ingegneria Informatica'), findsWidgets);
        await _scatta(t, key, '01_home_$nome', dpr);
        await vai('Esami');
        await _scatta(t, key, '02_da_sostenere_$nome', dpr);
        await tocca('Medie');
        expect(find.textContaining('26,67'), findsWidgets,
            reason: 'media ponderata dei tre esami (L07)');
        await _scatta(t, key, '03_medie_$nome', dpr);
        await vai('Studio');
        await _scatta(t, key, '04_studio_$nome', dpr);
        await tocca('Statistiche');
        await _scatta(t, key, '05_statistiche_$nome', dpr);
        await vai('Libri');
        await _scatta(t, key, '06_libri_$nome', dpr);

        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 1));
        await t.runAsync(s.database.close);
      },
      skip: !_attivo,
      timeout: const Timeout(Duration(minutes: 10)),
    );
  }
}
