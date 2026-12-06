// Scelta del programma prima di aprire un file: la scheda, che cosa si ricorda
// (per file e per tipo), l'ordine di precedenza, i programmi che non ci sono
// più, «Cambia programma» e le icone dei tipi in AttachmentTile. Il canale
// nativo è sempre finto: nessun test avvia un programma vero.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/database/sync_schema.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/services/backup_service.dart';
import 'package:university_notes/core/services/book_library.dart';
import 'package:university_notes/core/services/external_launcher.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/features/cloud/cloud_drive_service.dart';
import 'package:university_notes/features/cloud/cloud_open.dart';
import 'package:university_notes/features/notes/notes_store.dart';
import 'package:university_notes/features/reader/open_choice.dart';
import 'package:university_notes/features/reader/open_choice_card.dart';
import 'package:university_notes/features/reader/reader_fidelity.dart';
import 'package:university_notes/features/reader/reader_screen.dart';
import 'package:university_notes/features/reader/reader_store.dart';
import 'package:university_notes/features/settings/sections/questions_reset.dart';
import 'package:university_notes/features/study/attachments.dart';
import 'package:university_notes/models/attachment.dart';
import 'package:university_notes/models/course.dart';
import 'package:university_notes/models/study.dart';
import 'package:university_notes/repositories/settings_repository.dart';

const _word = {'id': 'w1:word', 'name': 'Word', 'recommended': true};
const _acrobat = {'id': 'w1:acrobat', 'name': 'Acrobat', 'recommended': true};
const _vlc = {'id': 'w1:vlc', 'name': 'VLC', 'recommended': false};

const _launcher = MethodChannel('plugins.flutter.io/url_launcher');

/// Servizio cloud finto: non collegato, così «Apri in …» finisce in un avviso.
class _FakeCloud implements CloudDriveService {
  @override
  String get prefix => 'onedrive';
  @override
  String get serviceName => 'OneDrive';
  @override
  Future<bool> connected() async => false;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('scelta salvata', () {
    late AppDatabase db;
    late SettingsRepository settings;
    late OpenChoiceStore store;
    const path = '/corso/Slide 1.pdf';

    setUp(() async {
      db = await AppDatabase.openInMemory();
      settings = SettingsRepository(db);
      store = OpenChoiceStore(settings);
    });
    tearDown(() => db.close());

    test('codifica: solo identificativo e nome; un valore rovinato è nessuna '
        'scelta', () {
      final raw = const OpenChoice.app('w1:word', 'Word').encode();
      expect(jsonDecode(raw), {'k': 'app', 'id': 'w1:word', 'name': 'Word'});
      final back = OpenChoice.decode(raw)!;
      expect(back.kind, OpenChoiceKind.app);
      expect(back.id, 'w1:word');
      expect(back.name, 'Word');
      expect(
        OpenChoice.decode(OpenChoice.viewer.encode())!.kind,
        OpenChoiceKind.viewer,
      );
      for (final bad in [
        null,
        '',
        'x',
        '[]',
        '{"k":"boh"}',
        '{"k":"app"}',
        '{"k":"app","id":"","name":"x"}',
        '{"k":"app","id":1,"name":"x"}',
        '{"k":"app","id":"x","name":""}',
        '{"k":"app","id":"${'x' * 600}","name":"x"}',
      ]) {
        expect(OpenChoice.decode(bad), isNull, reason: bad);
      }
    });

    test(
      'precedenza: file, poi tipo, poi vecchia scelta, poi niente',
      () async {
        expect(await store.resolve(path), isNull);
        await settings.set('${kReaderPartialPrefix}pdf', 'external');
        expect((await store.resolve(path))!.kind, OpenChoiceKind.systemDefault);
        await settings.set('${kReaderPartialPrefix}pdf', 'preview');
        expect((await store.resolve(path))!.kind, OpenChoiceKind.viewer);
        await settings.set(
          OpenChoiceStore.typeKey(path),
          const OpenChoice.app('t', 'Tipo').encode(),
        );
        expect((await store.resolve(path))!.id, 't');
        await settings.set(
          OpenChoiceStore.fileKey(path),
          const OpenChoice.app('f', 'File').encode(),
        );
        expect((await store.resolve(path))!.id, 'f');
        // un altro file dello stesso tipo non prende la scelta del primo
        expect((await store.resolve('/corso/Altro.pdf'))!.id, 't');
        // un altro tipo no
        expect(await store.resolve('/corso/Altro.docx'), isNull);
      },
    );

    test('ciò che si sceglie: programma per il file, per il tipo solo con la '
        'casella; il visualizzatore solo con la casella', () async {
      const word = OpenChoice.app('w', 'Word');
      await store.remember(path, word, forType: false);
      expect((await store.ofFile(path))!.id, 'w');
      expect(await store.ofType(path), isNull);

      await store.remember(path, word, forType: true);
      expect((await store.ofType(path))!.id, 'w');

      // visualizzatore senza casella: nessuna scelta, si richiede
      await store.remember(path, OpenChoice.viewer, forType: false);
      expect(await store.resolve(path), isNull);

      await store.remember(path, OpenChoice.viewer, forType: true);
      expect(await store.ofFile(path), isNull);
      expect((await store.ofType(path))!.kind, OpenChoiceKind.viewer);
    });

    test('la vecchia chiave si toglie alla prima scelta nuova', () async {
      await settings.set('${kReaderPartialPrefix}pdf', 'external');
      await store.remember(path, OpenChoice.viewer, forType: false);
      expect(await settings.get('${kReaderPartialPrefix}pdf'), isNull);
      expect(await store.resolve(path), isNull);
    });

    test('le chiavi non contengono il percorso e non si sincronizzano', () {
      const secret = 'C:/Users/studente/Documenti/riservato.pdf';
      final key = OpenChoiceStore.fileKey(secret);
      expect(key, startsWith(kOpenChoiceFilePrefix));
      expect(key, isNot(contains('riservato')));
      expect(key, isNot(contains('studente')));
      expect(OpenChoiceStore.typeKey(secret), '${kOpenChoiceTypePrefix}pdf');
      expect(SyncSchema.isSyncedSetting(key), isFalse);
      expect(
        SyncSchema.isSyncedSetting(OpenChoiceStore.typeKey(secret)),
        isFalse,
      );
      // nessuna riga di «impostazioni sincronizzate» le prende
      expect(
        SyncSchema.syncedSettingSql('key'),
        isNot(contains('open_choice')),
      );
    });

    test('backup: non si esportano e il ripristino non le tocca', () async {
      final key = OpenChoiceStore.fileKey(path);
      await settings.set(key, const OpenChoice.app('w', 'Word').encode());
      await settings.set('tema_di_prova', 'x');
      final backup = BackupService(db);
      final json = await backup.exportJson();
      expect(json, isNot(contains('open_choice')));
      expect(json, contains('tema_di_prova'));

      // un backup modificato a mano non può portarne una; la scelta del
      // dispositivo resta
      final map = jsonDecode(json) as Map<String, dynamic>;
      ((map['tables'] as Map)['app_settings'] as List).add({
        'key': OpenChoiceStore.typeKey(path),
        'value': const OpenChoice.app('malevolo', 'Malevolo').encode(),
      });
      await backup.importJson(jsonEncode(map));
      expect(await store.ofType(path), isNull);
      expect((await store.ofFile(path))!.id, 'w');
    });

    test('«Ripristina le domande» le cancella, per tipo e per file', () async {
      await store.remember(
        path,
        const OpenChoice.app('w', 'Word'),
        forType: true,
      );
      await settings.set('altra_impostazione', '1');
      expect(await resetDontAskQuestions(settings), 2);
      expect(await store.resolve(path), isNull);
      expect(await settings.get('altra_impostazione'), '1');
    });

    test(
      'un file tolto dall\'archivio perde la scelta; rinominato la tiene',
      () async {
        final tmp = Directory.systemTemp.createTempSync('um_choice_lib_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final s = AppServices(
          db,
          attachmentsLibrary: BookLibrary(
            baseDir: () async => tmp,
            folderName: BookLibrary.attachmentsFolder,
          ),
        );
        final dir = await s.attachmentsLibrary.directory();
        final f = File(p.join(dir.path, 'a.pdf'))..writeAsStringSync('x');
        await store.remember(
          f.path,
          const OpenChoice.app('w', 'Word'),
          forType: true,
        );
        await s.attachmentsLibrary.remove('a.pdf');
        expect(await store.ofFile(f.path), isNull);
        // quella del tipo resta
        expect((await store.ofType(f.path))!.id, 'w');

        await store.remember(
          '/n/a.pdf',
          const OpenChoice.app('w', 'Word'),
          forType: false,
        );
        await store.moveFile('/n/a.pdf', '/n/b.pdf');
        expect((await store.ofFile('/n/b.pdf'))!.id, 'w');
        expect(await store.ofFile('/n/a.pdf'), isNull);
      },
    );
  });

  group('programma salvato: si controlla con il sistema', () {
    test('matchHandler: identificativo, poi l\'unico con quel nome', () {
      const list = [
        AppHandler(id: 'a', name: 'Word'),
        AppHandler(id: 'b', name: 'Lettore'),
        AppHandler(id: 'c', name: 'Lettore'),
      ];
      expect(
        ExternalLauncher.matchHandler(list, id: 'b', name: 'Word')!.id,
        'b',
      );
      expect(
        ExternalLauncher.matchHandler(list, id: 'vecchio', name: 'Word')!.id,
        'a',
      );
      // due omonimi: non si indovina
      expect(
        ExternalLauncher.matchHandler(list, id: 'x', name: 'Lettore'),
        isNull,
      );
      expect(
        ExternalLauncher.matchHandler(list, id: 'x', name: 'Nessuno'),
        isNull,
      );
      expect(
        ExternalLauncher.matchHandler(const [], id: 'a', name: 'a'),
        isNull,
      );
    });

    test('parseHandlers scarta le voci incomplete', () {
      final list = ExternalLauncher.parseHandlers([
        _word,
        _vlc,
        'x',
        {'id': '', 'name': 'x'},
        {'id': 'x', 'name': '  '},
        {'name': 'x'},
      ]);
      expect(list.map((h) => h.id), ['w1:word', 'w1:vlc']);
      expect(list.last.recommended, isFalse);
    });

    group('canale', () {
      late Directory tmp;
      late File file;
      final calls = <MethodCall>[];
      Object? handlers;

      setUp(() {
        tmp = Directory.systemTemp.createTempSync('um_choice_ch_');
        file = File(p.join(tmp.path, 'a.pdf'))..writeAsStringSync('x');
        calls.clear();
        handlers = [_word];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ExternalLauncher.openWithChannel, (
              c,
            ) async {
              calls.add(c);
              if (c.method == 'listHandlers') return handlers;
              return 'ok';
            });
      });
      tearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ExternalLauncher.openWithChannel, null);
        tmp.deleteSync(recursive: true);
      });

      List<String> launched() => [
        for (final c in calls)
          if (c.method == 'openWithHandler')
            (c.arguments as Map)['id'] as String,
      ];

      test('si avvia solo un programma che il sistema elenca ora', () async {
        var r = await ExternalLauncher.openWithHandler(
          file.path,
          id: 'w1:word',
          name: 'Word',
        );
        expect(r.ok, isTrue);
        expect(launched(), ['w1:word']);
        calls.clear();

        // impostazione modificata: qualunque valore fuori elenco non parte
        for (final id in [
          r'C:\Windows\System32\calc.exe',
          'cmd.exe /c calc',
          'w1:altro',
        ]) {
          r = await ExternalLauncher.openWithHandler(
            file.path,
            id: id,
            name: id,
          );
          expect(r.gone, isTrue, reason: id);
        }
        expect(launched(), isEmpty);
      });

      test('si passa l\'identificativo elencato, non quello salvato', () async {
        final r = await ExternalLauncher.openWithHandler(
          file.path,
          id: 'identificativo-vecchio',
          name: 'Word',
        );
        expect(r.ok, isTrue);
        expect(launched(), ['w1:word']);
      });

      test('dove non si elencano i programmi: nessun avvio', () async {
        handlers = 'risposta non valida';
        final r = await ExternalLauncher.openWithHandler(
          file.path,
          id: 'w1:word',
          name: 'Word',
        );
        expect(r.gone, isTrue);
        expect(launched(), isEmpty);
      });

      test('programmi e percorsi di rete: mai, nemmeno da elencare', () async {
        final exe = File(p.join(tmp.path, 'setup.exe'))..writeAsStringSync('x');
        var r = await ExternalLauncher.openWithHandler(
          exe.path,
          id: 'w1:word',
          name: 'Word',
        );
        expect(r.ok, isFalse);
        expect(r.gone, isFalse);
        r = await ExternalLauncher.openWithHandler(
          r'\\server\c\a.pdf',
          id: 'w1:word',
          name: 'Word',
        );
        expect(r.ok, isFalse);
        expect(await ExternalLauncher.listHandlers(exe.path), isNull);
        expect(calls, isEmpty);
      });

      test('«annullato» non è un\'apertura', () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              ExternalLauncher.openWithChannel,
              (c) async => 'annullato',
            );
        final r = await ExternalLauncher.openWith(file.path);
        expect(r.ok, isTrue);
        expect(r.cancelled, isTrue);
      });
    });
  });

  group('scheda', () {
    late Directory tmp;
    late AppDatabase db;
    late AppServices s;
    late File pdf;
    final calls = <MethodCall>[];
    final urls = <MethodCall>[];
    List<Map<String, Object>>? handlers;
    String launchReply = 'ok';
    String chooserReply = 'ok';
    Map<String, Object>? iconsReply;
    int viewers = 0;

    Future<void> settle(WidgetTester t, [int n = 8]) async {
      for (var i = 0; i < n; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await t.pump(const Duration(milliseconds: 60));
      }
    }

    setUp(() {
      calls.clear();
      urls.clear();
      viewers = 0;
      handlers = [_word, _acrobat, _vlc];
      launchReply = 'ok';
      chooserReply = 'ok';
      iconsReply = null;
      resetOpenChoiceIcons();
      tmp = Directory.systemTemp.createTempSync('um_choice_ui_');
      pdf = File(p.join(tmp.path, 'Dispensa.pdf'))..writeAsStringSync('x');
      final m =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      m.setMockMethodCallHandler(ExternalLauncher.openWithChannel, (c) async {
        calls.add(c);
        switch (c.method) {
          case 'listHandlers':
            final h = handlers;
            if (h == null) {
              // iOS e Linux: nessun elenco
              throw MissingPluginException();
            }
            return h;
          case 'openWithHandler':
            return launchReply;
          case 'openWith':
            return chooserReply;
          case 'handlerIcons':
            return iconsReply;
        }
        return null;
      });
      // per l'app predefinita: niente si apre davvero
      m.setMockMethodCallHandler(_launcher, (c) async {
        urls.add(c);
        return true;
      });
      m.setMockMethodCallHandler(
        const MethodChannel(
          'dev.flutter.pigeon.url_launcher_windows.UrlLauncherApi.launchUrl',
        ),
        (c) async => null,
      );
    });
    tearDown(() {
      final m =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      m.setMockMethodCallHandler(ExternalLauncher.openWithChannel, null);
      m.setMockMethodCallHandler(_launcher, null);
      tmp.deleteSync(recursive: true);
    });

    /// [BuildContext] sotto la pagina, per chiamare le funzioni di apertura.
    late BuildContext page;

    Future<void> pump(
      WidgetTester t, {
      Size size = const Size(1000, 900),
    }) async {
      db = (await t.runAsync(AppDatabase.openInMemory))!;
      s = AppServices(db);
      addTearDown(() => t.runAsync(db.close));
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        Provider<AppServices>.value(
          value: s,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Builder(
              builder: (c) {
                page = c;
                return const Scaffold(body: SizedBox.expand());
              },
            ),
          ),
        ),
      );
    }

    /// Tocco su un file: apre senza aspettare (la scheda resta aperta).
    Future<void> tap(
      WidgetTester t,
      File f, {
      bool change = false,
      List<CloudOpenOption>? cloud,
    }) async {
      openFileChoosing(
        page,
        f.path,
        change: change,
        cloud: cloud,
        openViewer: () async => viewers++,
      ).ignore();
      await settle(t);
    }

    Finder card() => find.byKey(const Key('open-choice-card'));
    Finder app(Map<String, Object> h) =>
        find.byKey(ValueKey('open-app-${h['id']}'));
    Finder viewer() => find.byKey(const Key('open-viewer'));
    Finder system() => find.byKey(const Key('open-system'));
    Finder tick() => find.byKey(const Key('open-dont-ask'));
    Finder notice() => find.byKey(const Key('open-notice'));

    Future<void> choose(WidgetTester t, Finder f) async {
      await t.tap(f);
      await settle(t);
    }

    List<String> launched() => [
      for (final c in calls)
        if (c.method == 'openWithHandler') (c.arguments as Map)['id'] as String,
    ];

    int chooser() => calls.where((c) => c.method == 'openWith').length;

    OpenChoiceStore store() => OpenChoiceStore(s.settings);

    testWidgets('prima di aprire: programmi, visualizzatore, «Altra app…», '
        'cloud, «Non chiedermelo più», in quest\'ordine', (t) async {
      await pump(t);
      await tap(
        t,
        pdf,
        cloud: [
          CloudOpenOption(
            _FakeCloud(),
            CloudSuite.microsoft,
            SuiteApp.documents,
          ),
        ],
      );
      expect(card(), findsOneWidget);
      expect(viewers, 0);
      expect(launched(), isEmpty);
      double top(Finder f) => t.getTopLeft(f).dy;
      expect(top(app(_word)), lessThan(top(app(_acrobat))));
      expect(top(app(_acrobat)), lessThan(top(viewer())));
      expect(top(viewer()), lessThan(top(system())));
      expect(top(system()), lessThan(top(find.text('Apri in Word'))));
      expect(top(find.text('Apri in Word')), lessThan(top(tick())));
      expect(find.text('Non chiedermelo più'), findsOneWidget);
      expect(find.text('Visualizzatore di UniNotes'), findsOneWidget);
      expect(find.text('Altra app…'), findsOneWidget);
      // i programmi non consigliati si aprono a richiesta
      expect(app(_vlc), findsNothing);
      await t.tap(find.byKey(const Key('open-more-apps')));
      await t.pump();
      expect(app(_vlc), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('icone vere dei programmi dopo l\'apertura, chieste una volta '
        'per tipo; generiche dove mancano', (t) async {
      iconsReply = {'w1:word': _png1x1};
      await pump(t);
      await tap(t, pdf);
      // le icone si chiedono a scheda aperta (fine dell'animazione)
      await settle(t);
      expect(card(), findsOneWidget);
      expect(
        find.descendant(of: app(_word), matching: find.byType(Image)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: app(_acrobat),
          matching: find.byIcon(Icons.apps_rounded),
        ),
        findsOneWidget,
      );
      expect(calls.where((c) => c.method == 'handlerIcons').length, 1);
      // seconda apertura: icone dalla cache, nessuna nuova richiesta
      await t.tap(find.text('Annulla'));
      await settle(t);
      await tap(t, pdf);
      await settle(t);
      expect(
        find.descendant(of: app(_word), matching: find.byType(Image)),
        findsOneWidget,
      );
      expect(calls.where((c) => c.method == 'handlerIcons').length, 1);
      expect(t.takeException(), isNull);
    });

    testWidgets('programma scelto: solo lì, ricordato per il file e non per il '
        'tipo; la volta dopo niente scheda', (t) async {
      await pump(t);
      await tap(t, pdf);
      await choose(t, app(_word));
      expect(card(), findsNothing);
      expect(launched(), ['w1:word']);
      expect(viewers, 0);
      final saved = (await t.runAsync(() => store().ofFile(pdf.path)))!;
      expect(saved.id, 'w1:word');
      expect(await t.runAsync(() => store().ofType(pdf.path)), isNull);

      calls.clear();
      await tap(t, pdf);
      expect(card(), findsNothing);
      expect(launched(), ['w1:word']);
      expect(viewers, 0);

      // un altro file dello stesso tipo chiede ancora
      final other = File(p.join(tmp.path, 'Altra.pdf'))..writeAsStringSync('x');
      await tap(t, other);
      expect(card(), findsOneWidget);
    });

    testWidgets('«Non chiedermelo più» con un programma: vale anche per il '
        'tipo', (t) async {
      await pump(t);
      await tap(t, pdf);
      await t.tap(tick());
      await t.pump();
      await choose(t, app(_acrobat));
      expect(
        (await t.runAsync(() => store().ofType(pdf.path)))!.id,
        'w1:acrobat',
      );

      calls.clear();
      final other = File(p.join(tmp.path, 'Altra.pdf'))..writeAsStringSync('x');
      await tap(t, other);
      expect(card(), findsNothing);
      expect(launched(), ['w1:acrobat']);
    });

    testWidgets('visualizzatore senza casella: si apre e la scheda torna', (
      t,
    ) async {
      await pump(t);
      await tap(t, pdf);
      await choose(t, viewer());
      expect(viewers, 1);
      expect(launched(), isEmpty);
      expect(await t.runAsync(() => store().resolve(pdf.path)), isNull);
      await tap(t, pdf);
      expect(card(), findsOneWidget);
    });

    testWidgets(
      'visualizzatore con la casella: per il tipo, senza più scheda',
      (t) async {
        await pump(t);
        await tap(t, pdf);
        await t.tap(tick());
        await t.pump();
        await choose(t, viewer());
        expect(viewers, 1);
        await tap(t, pdf);
        expect(card(), findsNothing);
        expect(viewers, 2);
      },
    );

    testWidgets('precedenza: il programma del file vince su quello del tipo', (
      t,
    ) async {
      await pump(t);
      await t.runAsync(() async {
        await s.settings.set(
          OpenChoiceStore.typeKey(pdf.path),
          const OpenChoice.app('w1:acrobat', 'Acrobat').encode(),
        );
        await s.settings.set(
          OpenChoiceStore.fileKey(pdf.path),
          const OpenChoice.app('w1:word', 'Word').encode(),
        );
      });
      await tap(t, pdf);
      expect(card(), findsNothing);
      expect(launched(), ['w1:word']);
    });

    testWidgets('programma che non c\'è più: scheda con il messaggio, mai il '
        'visualizzatore da solo', (t) async {
      await pump(t);
      await t.runAsync(
        () => s.settings.set(
          OpenChoiceStore.fileKey(pdf.path),
          const OpenChoice.app('w1:sparito', 'Sparito').encode(),
        ),
      );
      await tap(t, pdf);
      expect(card(), findsOneWidget);
      expect(notice(), findsOneWidget);
      expect(find.textContaining('Sparito'), findsOneWidget);
      expect(viewers, 0);
      expect(launched(), isEmpty);
      // scegliendone un altro la scelta si aggiorna
      await choose(t, app(_word));
      expect((await t.runAsync(() => store().ofFile(pdf.path)))!.id, 'w1:word');
    });

    testWidgets('impostazione modificata con un comando: non si avvia niente', (
      t,
    ) async {
      await pump(t);
      await t.runAsync(
        () => s.settings.set(
          OpenChoiceStore.fileKey(pdf.path),
          jsonEncode({
            'k': 'app',
            'id': r'C:\Windows\System32\calc.exe',
            'name': 'calc',
          }),
        ),
      );
      await tap(t, pdf);
      expect(card(), findsOneWidget);
      expect(launched(), isEmpty);
      expect(urls, isEmpty);
      expect(chooser(), 0);
    });

    testWidgets('apertura non riuscita: scheda con il messaggio, scelta non '
        'salvata', (t) async {
      await pump(t);
      launchReply = 'errore';
      await tap(t, pdf);
      await choose(t, app(_word));
      expect(card(), findsOneWidget);
      expect(notice(), findsOneWidget);
      expect(find.textContaining('Word» non si è aperto'), findsOneWidget);
      expect(viewers, 0);
      expect(await t.runAsync(() => store().ofFile(pdf.path)), isNull);

      // anche con la scelta già salvata
      await t.tap(find.text('Annulla'));
      await settle(t);
      await t.runAsync(
        () => s.settings.set(
          OpenChoiceStore.fileKey(pdf.path),
          const OpenChoice.app('w1:word', 'Word').encode(),
        ),
      );
      await tap(t, pdf);
      expect(card(), findsOneWidget);
      expect(notice(), findsOneWidget);
      expect(viewers, 0);
    });

    testWidgets('«Cambia programma»: la scheda anche con una scelta salvata', (
      t,
    ) async {
      await pump(t);
      await t.runAsync(
        () => store().remember(
          pdf.path,
          const OpenChoice.app('w1:word', 'Word'),
          forType: false,
        ),
      );
      await tap(t, pdf, change: true);
      expect(card(), findsOneWidget);
      expect(launched(), isEmpty);
      await choose(t, app(_acrobat));
      expect(launched(), ['w1:acrobat']);
      expect(
        (await t.runAsync(() => store().ofFile(pdf.path)))!.id,
        'w1:acrobat',
      );

      // tornare al visualizzatore toglie il programma del file
      await tap(t, pdf, change: true);
      await choose(t, viewer());
      expect(viewers, 1);
      expect(await t.runAsync(() => store().ofFile(pdf.path)), isNull);
    });

    testWidgets('«Cambia programma» con una scelta per il tipo: casella già '
        'spuntata; togliendola il tipo torna a chiedere', (t) async {
      await pump(t);
      await t.runAsync(
        () => store().remember(
          pdf.path,
          const OpenChoice.app('w1:word', 'Word'),
          forType: true,
        ),
      );
      await tap(t, pdf, change: true);
      expect(t.widget<CheckboxListTile>(tick()).value, isTrue);
      await t.tap(tick());
      await t.pump();
      await choose(t, viewer());
      expect(viewers, 1);
      expect(await t.runAsync(() => store().resolve(pdf.path)), isNull);
    });

    testWidgets('senza elenco (iOS, Linux): visualizzatore e «Scegli un\'app», '
        'che si ripropone', (t) async {
      handlers = null;
      await pump(t);
      await tap(t, pdf);
      expect(find.text('Scegli un\'app'), findsOneWidget);
      expect(find.text('Altra app…'), findsNothing);
      expect(viewer(), findsOneWidget);
      await choose(t, system());
      expect(chooser(), 1);
      expect(viewers, 0);
      expect(
        (await t.runAsync(() => store().ofFile(pdf.path)))!.kind,
        OpenChoiceKind.system,
      );
      await tap(t, pdf);
      expect(card(), findsNothing);
      expect(chooser(), 2);
    });

    testWidgets('scelta del sistema chiusa: niente salvato, si torna alla '
        'scheda', (t) async {
      await pump(t);
      chooserReply = 'annullato';
      await tap(t, pdf);
      await choose(t, system());
      expect(chooser(), 1);
      expect(card(), findsOneWidget);
      expect(await t.runAsync(() => store().ofFile(pdf.path)), isNull);
    });

    testWidgets('cloud: una volta sola, non si ricorda', (t) async {
      await pump(t);
      await tap(
        t,
        pdf,
        cloud: [
          CloudOpenOption(
            _FakeCloud(),
            CloudSuite.microsoft,
            SuiteApp.documents,
          ),
        ],
      );
      await t.tap(tick());
      await t.pump();
      await t.tap(find.text('Apri in Word'));
      await settle(t);
      expect(card(), findsNothing);
      expect(find.textContaining('OneDrive non è collegato'), findsOneWidget);
      expect(viewers, 0);
      expect(await t.runAsync(() => store().resolve(pdf.path)), isNull);
    });

    testWidgets('vecchia scelta «preview»: visualizzatore senza scheda', (
      t,
    ) async {
      await pump(t);
      await t.runAsync(
        () => s.settings.set('${kReaderPartialPrefix}pdf', 'preview'),
      );
      await tap(t, pdf);
      expect(card(), findsNothing);
      expect(viewers, 1);
    });

    testWidgets('vecchia scelta «external»: app predefinita senza scheda', (
      t,
    ) async {
      // l'apertura vera cambia da sistema a sistema (su Linux e Mac un
      // processo, su Windows url_launcher): qui conta solo che ci si arrivi
      final opened = <String>[];
      final original = ExternalLauncher.systemOpener;
      ExternalLauncher.systemOpener = (path) async {
        opened.add(path);
        return const LaunchResult.ok();
      };
      addTearDown(() => ExternalLauncher.systemOpener = original);
      await pump(t);
      await t.runAsync(
        () => s.settings.set('${kReaderPartialPrefix}pdf', 'external'),
      );
      await tap(t, pdf);
      expect(card(), findsNothing);
      expect(viewers, 0);
      expect(launched(), isEmpty);
      expect(chooser(), 0);
      expect(opened, [pdf.path]);
    });

    testWidgets('audio e programmi: niente scheda, niente elenco', (t) async {
      await pump(t);
      final audio = File(p.join(tmp.path, 'lezione.m4a'))
        ..writeAsStringSync('x');
      final exe = File(p.join(tmp.path, 'setup.exe'))..writeAsStringSync('x');
      expect(NotesStore.audioExtensions, contains('.m4a'));
      await tap(t, audio);
      expect(card(), findsNothing);
      expect(viewers, 1);
      await tap(t, exe);
      expect(card(), findsNothing);
      expect(viewers, 2);
      // nemmeno con una scelta salvata (impostazione modificata)
      await t.runAsync(
        () => s.settings.set(
          OpenChoiceStore.typeKey(exe.path),
          const OpenChoice.app('w1:word', 'Word').encode(),
        ),
      );
      await tap(t, exe);
      expect(viewers, 3);
      expect(calls, isEmpty);
    });

    testWidgets('dal visualizzatore niente «Anteprima semplificata» dopo', (
      t,
    ) async {
      await pump(t);
      final doc = File(p.join(tmp.path, 'vecchio.doc'))
        ..writeAsBytesSync(utf8.encode('Testo qualunque'));
      openChoosingInReader(page, doc.path, title: 'Vecchio').ignore();
      await settle(t);
      expect(find.byType(ReaderScreen), findsNothing);
      // quel che diceva la finestra è già nella scheda
      expect(find.textContaining('Anteprima semplificata:'), findsOneWidget);
      await choose(t, viewer());
      await settle(t, 16);
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(find.text('Anteprima semplificata'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('«Apri con…» nel lettore: stessa scheda, con un programma il '
        'lettore si chiude e la scelta resta', (t) async {
      await pump(t);
      final txt = File(p.join(tmp.path, 'testo.txt'))
        ..writeAsStringSync('ciao');
      Navigator.of(page).push(
        MaterialPageRoute<void>(
          builder: (_) => ReaderScreen(
            path: txt.path,
            store: ReaderStore(s.settings),
            askPartial: false,
          ),
        ),
      );
      await settle(t, 16);
      await t.tap(find.byTooltip('Altro'));
      await settle(t);
      await t.tap(find.text('Apri con…'));
      await settle(t);
      expect(card(), findsOneWidget);
      expect(find.text('Resti qui'), findsOneWidget);

      // visualizzatore: si resta nel lettore
      await choose(t, viewer());
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(launched(), isEmpty);

      await t.tap(find.byTooltip('Altro'));
      await settle(t);
      await t.tap(find.text('Apri con…'));
      await settle(t);
      await choose(t, app(_word));
      await settle(t);
      expect(launched(), ['w1:word']);
      expect(find.byType(ReaderScreen), findsNothing);
      expect((await t.runAsync(() => store().ofFile(txt.path)))!.id, 'w1:word');
    });

    group('AttachmentTile', () {
      late int opened;
      late int attachmentId;

      /// Allegato vero nel database, così «toggleAttachmentKind» scrive.
      Future<Attachment> pumpTile(
        WidgetTester t, {
        Set<AttachmentKind> kinds = const {},
        bool editable = true,
        String stored = 'Dispensa.pdf',
        String? linked,
        Size size = const Size(1000, 800),
      }) async {
        opened = 0;
        db = (await t.runAsync(AppDatabase.openInMemory))!;
        s = AppServices(
          db,
          attachmentsLibrary: BookLibrary(
            baseDir: () async => tmp,
            folderName: BookLibrary.attachmentsFolder,
          ),
        );
        addTearDown(() => t.runAsync(db.close));
        late Attachment a;
        late Course course;
        await t.runAsync(() async {
          final courseId = await s.courses.insert(
            const Course(name: 'Analisi'),
          );
          course = Course(id: courseId, name: 'Analisi');
          final moduleId = await s.study.insertModule(
            StudyModule(courseId: courseId, name: 'Limiti'),
          );
          final dir = await s.attachmentsLibrary.directory();
          File(p.join(dir.path, stored)).writeAsStringSync('x');
          attachmentId = await s.study.insertAttachment(
            Attachment(
              moduleId: moduleId,
              title: 'Dispensa',
              storedFile: linked == null ? stored : null,
              path: linked,
              createdAt: DateTime(2026),
              kinds: kinds,
            ),
          );
          a = (await s.study.allAttachments()).single;
        });
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await t.pumpWidget(
          Provider<AppServices>.value(
            value: s,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: AttachmentTile(
                    course: course,
                    attachment: a,
                    editable: editable,
                    onOpen: (_) => opened++,
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pump();
        return a;
      }

      Finder kindButton(AttachmentKind k) =>
          find.byKey(ValueKey('kind-button-${k.key}'));

      testWidgets('toccare un\'icona apre il menu dei tipi e non il file', (
        t,
      ) async {
        await pumpTile(t, kinds: {AttachmentKind.theory});
        await t.tap(kindButton(AttachmentKind.theory));
        await t.pumpAndSettle();
        expect(opened, 0);
        final items = t
            .widgetList<CheckedPopupMenuItem<Object>>(
              find.byType(CheckedPopupMenuItem<Object>),
            )
            .toList();
        expect(items.map((i) => i.value), AttachmentKind.values);
        expect(items.map((i) => i.checked), [true, false, false]);

        await t.tap(
          find.widgetWithText(CheckedPopupMenuItem<Object>, 'Ripasso'),
        );
        await t.pumpAndSettle();
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        final saved = (await t.runAsync(() => s.study.allAttachments()))!
            .single;
        expect(saved.id, attachmentId);
        expect(saved.kinds, {AttachmentKind.theory, AttachmentKind.review});
        expect(opened, 0);
        expect(t.takeException(), isNull);
      });

      testWidgets('un file può avere più tipi: un\'icona per tipo', (t) async {
        await pumpTile(
          t,
          kinds: {AttachmentKind.theory, AttachmentKind.exercises},
        );
        expect(kindButton(AttachmentKind.theory), findsOneWidget);
        expect(kindButton(AttachmentKind.exercises), findsOneWidget);
        expect(kindButton(AttachmentKind.review), findsNothing);
        expect(find.byTooltip('Teoria'), findsOneWidget);
        final s0 = t.ensureSemantics();
        expect(
          find.bySemanticsLabel(RegExp('Tipo del file: Esercizi')),
          findsWidgets,
        );
        s0.dispose();
      });

      testWidgets('il tocco sul resto della casella apre il file', (t) async {
        await pumpTile(t, kinds: {AttachmentKind.theory});
        await t.tap(find.text('Dispensa'));
        await t.pump();
        expect(opened, 1);
      });

      testWidgets('menu ⋮: i tipi se e solo se il file non ne ha', (t) async {
        await pumpTile(t);
        await t.tap(find.byIcon(Icons.more_vert));
        await t.pumpAndSettle();
        for (final label in ['Teoria', 'Esercizi', 'Ripasso']) {
          expect(find.text(label), findsOneWidget, reason: label);
        }
        expect(find.text('Cambia programma'), findsOneWidget);
        expect(find.text('Rimuovi file'), findsOneWidget);
      });

      testWidgets('menu ⋮ con un tipo: solo «Cambia programma» e «Rimuovi '
          'file»', (t) async {
        await pumpTile(t, kinds: {AttachmentKind.review});
        await t.tap(find.byIcon(Icons.more_vert));
        await t.pumpAndSettle();
        for (final label in ['Teoria', 'Esercizi', 'Ripasso']) {
          expect(find.text(label), findsNothing, reason: label);
        }
        expect(find.byType(CheckedPopupMenuItem<Object>), findsNothing);
        expect(find.text('Cambia programma'), findsOneWidget);
        expect(find.text('Rimuovi file'), findsOneWidget);
      });

      testWidgets('«Cambia programma» riapre la scheda anche con una scelta '
          'salvata', (t) async {
        final a = await pumpTile(t, kinds: {AttachmentKind.theory});
        final file = (await t.runAsync(
          () => s.attachmentsLibrary.fileNamed(a.storedFile),
        ))!;
        await t.runAsync(
          () => store().remember(
            file.path,
            const OpenChoice.app('w1:word', 'Word'),
            forType: false,
          ),
        );
        await t.tap(find.byIcon(Icons.more_vert));
        await t.pumpAndSettle();
        await t.tap(find.text('Cambia programma'));
        await settle(t);
        expect(card(), findsOneWidget);
        expect(launched(), isEmpty);
        expect(opened, 0);
      });

      testWidgets('non modificabile: icone senza reazione, nessun menu', (
        t,
      ) async {
        await pumpTile(t, kinds: {AttachmentKind.theory}, editable: false);
        expect(find.byType(PopupMenuButton<Object>), findsNothing);
        expect(find.byIcon(Icons.more_vert), findsNothing);
        expect(find.byTooltip('Teoria'), findsOneWidget);
        // il tocco sull'icona è il tocco sulla casella: niente menu
        await t.tap(find.byIcon(AttachmentKind.theory.icon));
        await t.pumpAndSettle();
        expect(opened, 1);
        expect(find.byType(CheckedPopupMenuItem<Object>), findsNothing);
      });

      testWidgets('sul telefono le icone sono grandi 44 punti', (t) async {
        await pumpTile(
          t,
          kinds: {AttachmentKind.theory},
          size: const Size(390, 800),
        );
        final size = t.getSize(kindButton(AttachmentKind.theory));
        expect(size.width, greaterThanOrEqualTo(44));
        expect(size.height, greaterThanOrEqualTo(44));
      });

      testWidgets('appunti collegati e audio: niente «Cambia programma»', (
        t,
      ) async {
        await pumpTile(t, linked: p.join(tmp.path, 'Appunti', 'nota.md'));
        await t.tap(find.byIcon(Icons.more_vert));
        await t.pumpAndSettle();
        expect(find.text('Cambia programma'), findsNothing);
        expect(find.text('Rimuovi file'), findsOneWidget);
      });

      testWidgets('audio: niente «Cambia programma»', (t) async {
        await pumpTile(t, stored: 'lezione.m4a');
        await t.tap(find.byIcon(Icons.more_vert));
        await t.pumpAndSettle();
        expect(find.text('Cambia programma'), findsNothing);
      });

      test('allegati che passano dalla scheda', () {
        Attachment att({String? stored, String? path}) => Attachment(
          moduleId: 1,
          title: 't',
          storedFile: stored,
          path: path,
          createdAt: DateTime(2026),
        );
        expect(attachmentChoosesProgram(att(stored: 'a.pdf')), isTrue);
        // un .md copiato nell'app non è un appunto collegato
        expect(attachmentChoosesProgram(att(stored: 'a.md')), isTrue);
        expect(attachmentChoosesProgram(att(path: '/n/a.md')), isFalse);
        expect(attachmentChoosesProgram(att(path: '/n/a.txt')), isFalse);
        expect(attachmentChoosesProgram(att(path: '/n/a.pdf')), isTrue);
        expect(attachmentChoosesProgram(att(stored: 'a.m4a')), isFalse);
        expect(attachmentChoosesProgram(att(stored: 'a.exe')), isFalse);
      });
    });

    group('Focus', () {
      testWidgets('il riquadro della sessione aspetta il lettore: non compare '
          'sulla scheda né per un programma esterno', (t) async {
        db = (await t.runAsync(AppDatabase.openInMemory))!;
        s = AppServices(
          db,
          attachmentsLibrary: BookLibrary(
            baseDir: () async => tmp,
            folderName: BookLibrary.attachmentsFolder,
          ),
        );
        addTearDown(() => t.runAsync(db.close));
        late Attachment a;
        await t.runAsync(() async {
          final dir = await s.attachmentsLibrary.directory();
          File(p.join(dir.path, 'a.pdf')).writeAsStringSync('x');
          a = Attachment(
            moduleId: 1,
            title: 'a',
            storedFile: 'a.pdf',
            createdAt: DateTime(2026),
          );
        });
        t.view.physicalSize = const Size(1000, 900);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        late BuildContext ctx;
        await t.pumpWidget(
          Provider<AppServices>.value(
            value: s,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Builder(
                builder: (c) {
                  ctx = c;
                  return const Scaffold(body: SizedBox.expand());
                },
              ),
            ),
          ),
        );
        var before = 0;
        openAttachment(
          ctx,
          const Course(name: 'x'),
          a,
          beforeViewer: () => before++,
        ).ignore();
        await settle(t);
        expect(card(), findsOneWidget);
        expect(before, 0);
        await choose(t, app(_word));
        expect(before, 0);
        expect(launched(), ['w1:word']);

        // con il visualizzatore sì
        openAttachment(
          ctx,
          const Course(name: 'x'),
          a,
          change: true,
          beforeViewer: () => before++,
        ).ignore();
        await settle(t);
        await choose(t, viewer());
        await settle(t, 16);
        expect(before, 1);
        expect(find.byType(ReaderScreen), findsOneWidget);
      });
    });
  });

  group('tutti gli ingressi passano dalla scheda', () {
    String read(String path) => File(path).readAsStringSync();

    test('openInReader e PdfReaderScreen solo dove si è già scelto', () {
      // file → motivo per cui può chiamare direttamente il lettore
      const allowed = {
        // la definizione, le voci di un archivio, i collegamenti di un
        // documento, e il visualizzatore di openChoosingInReader
        'lib/features/reader/reader_screen.dart',
        // file trascinato nella sezione File
        'lib/features/reader/files_screen.dart',
        // dentro openViewer di openFileChoosing
        'lib/features/study/attachments.dart',
        'lib/features/courses/material_opener.dart',
        'lib/features/books/book_opener.dart',
      };
      final direct = <String>{};
      for (final f in Directory('lib').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final src = f.readAsStringSync();
        if (src.contains('openInReader(') || src.contains('PdfReaderScreen(')) {
          direct.add(f.path.replaceAll(r'\', '/'));
        }
      }
      direct.remove('lib/features/books/pdf_reader_screen.dart');
      expect(direct.difference(allowed), isEmpty);
      for (final path in [
        'lib/features/study/attachments.dart',
        'lib/features/courses/material_opener.dart',
        'lib/features/books/book_opener.dart',
      ]) {
        final src = read(path);
        expect(src, contains('openFileChoosing('), reason: path);
        expect(src, contains('askPartial: false'), reason: path);
      }
    });

    test('files_screen: una sola apertura diretta (il file trascinato)', () {
      final src = read('lib/features/reader/files_screen.dart');
      expect('openInReader('.allMatches(src), hasLength(1));
      expect(src, contains('d.files.first.path'));
      expect(src, contains('openChoosingInReader('));
    });

    test('gli altri elenchi usano la scheda', () {
      for (final path in [
        'lib/features/notes/course_notes_screen.dart',
        'lib/features/exams/study_materials_editor.dart',
        'lib/features/courses/course_ui.dart',
      ]) {
        expect(read(path), contains('openChoosingInReader('), reason: path);
      }
      // PDF di libri e materiali
      expect(
        read('lib/features/books/pdf_reader_screen.dart'),
        contains('askPartial: false'),
      );
    });

    test(
      '«Cambia programma» nei menu di allegati, libri, materiali, appunti',
      () {
        expect(
          read('lib/features/study/attachments.dart'),
          contains('_FileAction.changeProgram'),
        );
        expect(
          read('lib/features/books/book_tile.dart'),
          contains('BookAction.changeProgram'),
        );
        expect(
          read('lib/features/books/books_screen.dart'),
          contains('change: true'),
        );
        expect(
          read('lib/features/courses/course_resources_sections.dart'),
          contains('ChangeProgramMenu('),
        );
        expect(
          read('lib/features/notes/course_notes_screen.dart'),
          contains('_Act.changeProgram'),
        );
      },
    );
  });
}

/// PNG di 1×1 pixel trasparente (icona finta di un programma).
final _png1x1 = Uint8List.fromList(const [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);
