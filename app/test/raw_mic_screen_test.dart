import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show sqfliteFfiInit;
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/reminders/reminders_service.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/services/desktop_window.dart';
import 'package:university_notes/features/notes/lecture_recorder.dart';
import 'package:university_notes/features/notes/notes_store.dart';
import 'package:university_notes/features/notes/recorder/background_controls.dart';
import 'package:university_notes/features/notes/recorder/raw_mic.dart';
import 'package:university_notes/features/notes/recorder_screen.dart';
import 'package:university_notes/repositories/settings_repository.dart';

import 'support/fake_reminders.dart';

/// Cosa vede lo studente quando il microfono grezzo si ferma: avviso con la
/// finestra nascosta, «Riprendi» in corso, tentativo non riuscito.

Uint8List _tone(double seconds) {
  final s = Int16List((seconds * 16000).round());
  for (var i = 0; i < s.length; i++) {
    s[i] = (8000 * math.sin(2 * math.pi * 440 * i / 16000)).round();
  }
  return s.buffer.asUint8List();
}

class _Record implements AudioRecorder {
  bool fail = false;

  @override
  Future<bool> hasPermission({bool request = true}) async => true;
  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    if (fail) throw Exception('microfono negato');
    return const Stream.empty();
  }

  @override
  Stream<RecordState> onStateChanged() => const Stream.empty();
  @override
  Future<String?> stop() async => null;
  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Raw implements RawMicCapture {
  bool fail = false;
  Completer<void>? gate;
  StreamController<Uint8List>? ctrl;

  @override
  String status = 'grezzo finto';
  @override
  Future<Stream<Uint8List>?> start() async {
    await gate?.future;
    if (fail) return null;
    return (ctrl = StreamController<Uint8List>()).stream;
  }

  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> stop() async {
    if (ctrl != null && !ctrl!.isClosed) await ctrl!.close();
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(sqfliteFfiInit);

  group('avviso con la finestra non in vista', () {
    const tray = MethodChannel('tray_manager');
    const window = MethodChannel('window_manager');
    const runner = MethodChannel(DesktopWindow.finestraChannel);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Directory tmp;
    var minimized = false;

    setUp(() async {
      minimized = false;
      tmp = await Directory.systemTemp.createTemp('un_raw_avviso_');
      messenger.setMockMethodCallHandler(tray, (call) async => null);
      messenger.setMockMethodCallHandler(
        window,
        (call) async => call.method == 'isMinimized' ? minimized : null,
      );
      messenger.setMockMethodCallHandler(runner, (call) async => null);
    });

    tearDown(() async {
      messenger.setMockMethodCallHandler(tray, null);
      messenger.setMockMethodCallHandler(window, null);
      messenger.setMockMethodCallHandler(runner, null);
      for (var i = 0; i < 10 && await tmp.exists(); i++) {
        try {
          await tmp.delete(recursive: true);
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    });

    Future<
      ({
        AppServices s,
        DesktopWindow dw,
        _Raw raw,
        _Record record,
        FakeNotificationPlatform notices,
      })
    >
    setup() async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);
      final raw = _Raw();
      final record = _Record();
      final notices = FakeNotificationPlatform();
      final s = AppServices(
        db,
        recorder: LectureRecorder(
          recorder: () => record,
          workDir: () async => Directory(p.join(tmp.path, 'lavoro')),
          controls: () => const NoBackgroundControls(),
          rawMic: () => raw,
        ),
        reminders: (s) => RemindersService(
          s,
          platform: notices,
          calendarBackend: FakeCalendarBackend(),
          widgets: FakeHomeWidgets(),
          platformName: 'windows',
          isRecording: () => true,
        ),
      );
      final dw = DesktopWindow(s, windows: true);
      await dw.init();
      await s.recorder.start(
        p.join(tmp.path, 'Appunti', 'Corso', 'Reg', 'L.m4a'),
        course: 'Analisi',
      );
      raw.ctrl!.add(_tone(1));
      await Future<void>.delayed(Duration.zero);
      return (s: s, dw: dw, raw: raw, record: record, notices: notices);
    }

    Future<void> finish(LectureRecorder rec) async {
      final take = await rec.stop();
      await take?.live?.close();
      await take?.session.delete();
    }

    test('nell\'area di notifica: microfono perso, avviso; «Riprendi» dal menu '
        'non riuscito, un altro avviso', () async {
      final x = await setup();
      expect(await x.dw.onExitRequested(), AppExitResponse.cancel);
      x.notices.shown.clear();

      await x.raw.ctrl!.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(x.s.recorder.micLost, isTrue);
      expect(x.notices.shown.map((n) => n.title), [
        'Registrazione in pausa: il microfono si è fermato',
      ]);
      expect(x.notices.shown.single.body, contains('Analisi'));

      // altri aggiornamenti della registrazione non lo ripetono
      x.notices.shown.clear();
      x.s.recorder.addBookmark();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(x.notices.shown, isEmpty);

      // tentativo dal menu dell'icona: si sa anche che non è andato
      x.raw.fail = true;
      x.record.fail = true;
      await x.s.recorder.resume();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(x.notices.shown, hasLength(1));

      await finish(x.s.recorder);
    });

    test('finestra ridotta a icona: stesso avviso', () async {
      final x = await setup();
      minimized = true;
      await x.raw.ctrl!.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(x.notices.shown, hasLength(1));
      await finish(x.s.recorder);
    });

    test(
      'finestra in vista: nessun avviso (si legge sotto il tempo)',
      () async {
        final x = await setup();
        await x.raw.ctrl!.close();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(x.s.recorder.micLost, isTrue);
        expect(x.notices.shown, isEmpty);
        await finish(x.s.recorder);
      },
    );

    test('nessun avviso per una pausa normale', () async {
      final x = await setup();
      expect(await x.dw.onExitRequested(), AppExitResponse.cancel);
      x.notices.shown.clear();
      await x.s.recorder.pause();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(x.notices.shown, isEmpty);
      await finish(x.s.recorder);
    });
  });

  group('schermata del registratore', () {
    setUpAll(() async {
      Intl.defaultLocale = 'it_IT';
      await initializeDateFormatting('it_IT');
    });

    Future<void> settle(WidgetTester t, [int n = 6]) async {
      for (var i = 0; i < n; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets(
      'sul PC la pagina occupa tutta la finestra, senza barra laterale',
      (t) async {
        t.view.physicalSize = const Size(1600, 900);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        late AppServices s;
        await t.runAsync(() async {
          final tmp = await Directory.systemTemp.createTemp('un_rec_largo_');
          final db = await AppDatabase.openInMemory();
          s = AppServices(
            db,
            notes: NotesStore(
              SettingsRepository(db),
              root: () async => Directory(p.join(tmp.path, 'Appunti')),
            ),
            recorder: LectureRecorder(
              recorder: () => _Record(),
              workDir: () async => Directory(p.join(tmp.path, 'lavoro')),
              controls: () => const NoBackgroundControls(),
              rawMic: () => _Raw(),
            ),
          );
        });
        await t.pumpWidget(
          Provider<AppServices>.value(
            value: s,
            child: const MaterialApp(
              locale: Locale('it', 'IT'),
              supportedLocales: [Locale('it', 'IT')],
              localizationsDelegates: [
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: RecorderScreen(),
            ),
          ),
        );
        await settle(t);
        final list = find.byType(ListView).first;
        expect(list, findsOneWidget);
        final atteso =
            Platform.isWindows || Platform.isMacOS || Platform.isLinux
            ? 1600.0
            : 560.0;
        expect(t.getSize(list).width, atteso);
        expect(find.byType(Scrollbar), findsNothing);
        expect(find.byType(RawScrollbar), findsNothing);
      },
    );

    testWidgets(
      '«Riprendi» in corso si vede, un tentativo non riuscito pure, e '
      'quello buono toglie il messaggio',
      (t) async {
        t.view.physicalSize = const Size(500, 1000);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final raw = _Raw();
        final record = _Record();
        late AppServices s;
        late Directory tmp;
        await t.runAsync(() async {
          tmp = await Directory.systemTemp.createTemp('un_raw_schermata_');
          final db = await AppDatabase.openInMemory();
          s = AppServices(
            db,
            notes: NotesStore(
              SettingsRepository(db),
              root: () async => Directory(p.join(tmp.path, 'Appunti')),
            ),
            recorder: LectureRecorder(
              recorder: () => record,
              workDir: () async => Directory(p.join(tmp.path, 'lavoro')),
              controls: () => const NoBackgroundControls(),
              rawMic: () => raw,
            ),
          );
        });
        await t.pumpWidget(
          Provider<AppServices>.value(
            value: s,
            child: const MaterialApp(
              locale: Locale('it', 'IT'),
              supportedLocales: [Locale('it', 'IT')],
              localizationsDelegates: [
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: RecorderScreen(),
            ),
          ),
        );
        await settle(t);
        final rec = s.recorder;
        await t.runAsync(() async {
          await rec.start(
            p.join(tmp.path, 'Appunti', 'Corso', 'Reg', 'L.m4a'),
            course: 'Corso',
          );
          raw.ctrl!.add(_tone(1));
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await raw.ctrl!.close();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await settle(t, 2);
        expect(rec.micLost, isTrue);
        expect(
          find.textContaining('Il microfono si è fermato'),
          findsOneWidget,
        );
        expect(find.textContaining('premi «Riprendi»'), findsOneWidget);
        expect(find.byKey(const Key('recorder-reopening')), findsNothing);

        // «Riprendi»: sta lavorando, pulsante occupato, niente secondo tocco
        raw.fail = true;
        record.fail = true;
        final gate = raw.gate = Completer<void>();
        await t.tap(find.byIcon(Icons.play_arrow_rounded));
        await t.pump();
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump();
        expect(rec.reopening, isTrue);
        expect(find.byKey(const Key('recorder-reopening')), findsOneWidget);
        expect(find.text('Riprendo il microfono…'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsWidgets);
        expect(find.textContaining('Il microfono si è fermato'), findsNothing);

        // non riuscito: motivo con il tentativo e un messaggio che si nota
        gate.complete();
        await settle(t, 3);
        expect(rec.reopening, isFalse);
        expect(find.byKey(const Key('recorder-reopening')), findsNothing);
        expect(find.textContaining('tentativo 1'), findsOneWidget);
        expect(
          find.textContaining('Il microfono non è ancora disponibile'),
          findsOneWidget,
        );

        // riuscito: via il messaggio, si registra
        raw.fail = false;
        raw.gate = null;
        await t.pump(const Duration(seconds: 5));
        await t.tap(find.byIcon(Icons.play_arrow_rounded));
        await settle(t, 3);
        expect(rec.paused, isFalse);
        expect(find.textContaining('tentativo'), findsNothing);
        expect(find.textContaining('premi «Riprendi»'), findsNothing);

        unawaited(rec.stop());
        for (var i = 0; i < 50 && rec.active; i++) {
          await settle(t, 1);
        }
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 5));
        await t.runAsync(() async {
          await s.database.close();
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });
      },
    );

    test('il riquadro mostra la ripresa e non accetta un secondo tocco', () {
      final src = File('lib/features/notes/recorder/recording_overlay.dart')
          .readAsStringSync();
      expect(src, contains("'Riprendo il microfono…'"));
      expect(src, contains('saving || rec.reopening ? null : onToggle'));
    });
  });
}
