// Riquadro «In riproduzione» (decisione C-4, D9): su desktop una pagina con
// un lettore resta viva nella pila della sua sezione e l'audio continua
// quando si passa a un'altra sezione; il riquadro, sopra tutte le
// schermate come quelli della registrazione e del Focus, la mostra con
// play/pausa e X. Sul telefono non c'è (le pagine coprono la barra).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/router/app_shell.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/services/now_playing.dart';
import 'package:university_notes/features/notes/lecture_recorder.dart';
import 'package:university_notes/features/notes/notes_screen.dart';
import 'package:university_notes/features/notes/notes_store.dart';
import 'package:university_notes/features/notes/recorder/background_controls.dart';
import 'package:university_notes/features/notes/recorder/playback_pill.dart';
import 'package:university_notes/features/notes/recorder/recording_overlay.dart';
import 'package:university_notes/features/study/study_screen.dart';
import 'package:university_notes/repositories/settings_repository.dart';
import 'package:university_notes/widgets/playback_presence.dart';

/// Pagina con un lettore finto (nelle prove media_kit non c'è): stessa
/// collaborazione con [NowPlaying] di RecordingPlayerScreen e MediaView.
class _FakePlayerPage extends StatefulWidget {
  const _FakePlayerPage();

  @override
  State<_FakePlayerPage> createState() => _FakePlayerPageState();
}

class _FakePlayerPageState extends State<_FakePlayerPage> {
  late final PlaybackEntry entry = PlaybackEntry(
    title: () => 'Lezione AVL',
    onToggle: () => entry.playing.value = !entry.playing.value,
    onPause: () => entry.playing.value = false,
  );

  @override
  void dispose() {
    entry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlaybackPresence(
    entry: entry,
    child: Scaffold(
      appBar: AppBar(title: const Text('lettore')),
      body: Center(
        child: TextButton(onPressed: entry.onToggle, child: const Text('play')),
      ),
    ),
  );
}

Future<AppServices> _start(WidgetTester t, {required Size size}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  late Directory tmp;
  late AppServices s;
  await t.runAsync(() async {
    tmp = await Directory.systemTemp.createTemp('un_playback_');
    final db = await AppDatabase.openInMemory();
    s = AppServices(
      db,
      notes: NotesStore(
        SettingsRepository(db),
        root: () async => Directory(p.join(tmp.path, 'Appunti')),
      ),
      recorder: LectureRecorder(
        workDir: () async => Directory(p.join(tmp.path, 'lavoro')),
        controls: () => const NoBackgroundControls(),
      ),
    );
  });
  addTearDown(() async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 2));
    await t.runAsync(() async {
      await s.database.close();
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
  });
  await t.pumpWidget(
    Provider<AppServices>.value(
      value: s,
      child: MaterialApp(
        navigatorKey: appNavigatorKey,
        locale: const Locale('it', 'IT'),
        supportedLocales: const [Locale('it', 'IT')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: (context, child) => RecordingOverlayHost(child: child!),
        home: const AppShell(),
      ),
    ),
  );
  await _settle(t);
  return s;
}

Future<void> _settle(WidgetTester t, [int n = 5]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await t.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _tapRail(WidgetTester t, String label) async {
  await t.tap(
    find.descendant(
      of: find.byType(NavigationRail),
      matching: find.text(label),
    ),
  );
  await _settle(t);
}

/// Apre il lettore finto in Registra (come dalla pagina di un corso) e lo
/// fa partire.
Future<_FakePlayerPageState> _openPlaying(WidgetTester t) async {
  await _tapRail(t, 'Registra');
  Navigator.of(t.element(find.byType(NotesScreen)))
      .push(MaterialPageRoute<void>(builder: (_) => const _FakePlayerPage()));
  await _settle(t);
  await t.tap(find.text('play'));
  await _settle(t);
  return t.state<_FakePlayerPageState>(find.byType(_FakePlayerPage));
}

void main() {
  setUpAll(() async {
    Intl.defaultLocale = 'it_IT';
    await initializeDateFormatting('it_IT');
  });

  group('NowPlaying', () {
    PlaybackEntry entry({List<String>? log}) {
      late final PlaybackEntry e;
      e = PlaybackEntry(
        title: () => 'x',
        onToggle: () => e.playing.value = !e.playing.value,
        onPause: () {
          log?.add('pausa');
          e.playing.value = false;
        },
      );
      return e;
    }

    test('nascosta mentre suona: riquadro; di nuovo in vista: niente', () {
      final n = NowPlaying();
      final e = entry()..playing.value = true;
      n.add(e);
      expect(n.shown, isEmpty);
      n.setVisible(e, false);
      expect(n.shown, [e]);
      n.setVisible(e, true);
      expect(n.shown, isEmpty);
    });

    test(
      'pausa dal riquadro: il riquadro resta (si deve poter riprendere)',
      () {
        final n = NowPlaying();
        final e = entry()..playing.value = true;
        n
          ..add(e)
          ..setVisible(e, false);
        e.onToggle();
        expect(e.playing.value, isFalse);
        expect(n.shown, [e]);
      },
    );

    test('nascosta in pausa: nessun riquadro; parte mentre è nascosta: '
        'riquadro', () {
      final n = NowPlaying();
      final e = entry();
      n
        ..add(e)
        ..setVisible(e, false);
      expect(n.shown, isEmpty);
      e.playing.value = true;
      expect(n.shown, [e]);
    });

    test('X: pausa e riquadro chiuso; pagina chiusa: riquadro via', () {
      final log = <String>[];
      final n = NowPlaying();
      final a = entry(log: log)..playing.value = true;
      final b = entry()..playing.value = true;
      n
        ..add(a)
        ..add(b)
        ..setVisible(a, false)
        ..setVisible(b, false);
      expect(n.shown, [a, b]);
      n.dismiss(a);
      expect(log, ['pausa']);
      expect(n.shown, [b]);
      n.remove(b);
      expect(n.shown, isEmpty);
    });
  });

  group('desktop', () {
    setUp(() {
      AppShell.prefetchSections = false;
      AppShell.sectionNavigatorsOverride = true;
    });
    tearDown(() {
      AppShell.prefetchSections = true;
      AppShell.sectionNavigatorsOverride = null;
      StudyScreen.tabRequest.value = null;
    });

    testWidgets('cambio di sezione con la lezione che suona: riquadro con '
        'pausa che lo lascia, tocco che riporta alla lezione', (t) async {
      await _start(t, size: const Size(1280, 800));
      final page = await _openPlaying(t);
      expect(find.byType(PlaybackPill), findsNothing);

      await _tapRail(t, 'Studio');
      expect(find.byType(PlaybackPill), findsOneWidget);
      // parte sotto le schede di Studio: «Sessioni Studio» resta scoperta
      final tabs = t.getRect(find.byType(TabBar));
      final pill = t.getRect(find.byType(PlaybackPill));
      expect(pill.top, greaterThanOrEqualTo(tabs.bottom));
      expect(find.text('Lezione AVL'), findsOneWidget);
      expect(find.textContaining('In riproduzione'), findsOneWidget);
      expect(page.entry.playing.value, isTrue);

      // pausa dal riquadro: resta, con «In pausa» e il pulsante per riprendere
      await t.tap(find.bySemanticsLabel('Metti in pausa'));
      await _settle(t);
      expect(page.entry.playing.value, isFalse);
      expect(find.textContaining('In pausa'), findsOneWidget);
      await t.tap(find.bySemanticsLabel('Riprendi'));
      await _settle(t);
      expect(page.entry.playing.value, isTrue);

      // tocco sul riquadro: Registra con la lezione in cima, riquadro via
      await t.tap(find.text('Lezione AVL'));
      await _settle(t);
      expect(find.byType(StudyScreen), findsNothing);
      expect(find.text('lettore'), findsOneWidget);
      expect(find.byType(PlaybackPill), findsNothing);
      expect(page.entry.playing.value, isTrue);
    });

    testWidgets('X: pausa e riquadro chiuso, la lezione resta nella sua '
        'sezione', (t) async {
      await _start(t, size: const Size(1280, 800));
      final page = await _openPlaying(t);
      await _tapRail(t, 'Esami');
      expect(find.byType(PlaybackPill), findsOneWidget);
      await t.tap(find.bySemanticsLabel('Ferma e chiudi il riquadro'));
      await _settle(t);
      expect(find.byType(PlaybackPill), findsNothing);
      expect(page.entry.playing.value, isFalse);
      await _tapRail(t, 'Registra');
      expect(find.text('lettore'), findsOneWidget);
    });

    testWidgets('lasciata in pausa: nessun riquadro', (t) async {
      await _start(t, size: const Size(1280, 800));
      await _openPlaying(t);
      await t.tap(find.text('play'));
      await _settle(t);
      await _tapRail(t, 'Studio');
      expect(find.byType(PlaybackPill), findsNothing);
    });

    testWidgets('con poca memoria la sezione nascosta si butta: la lezione '
        'si chiude e il riquadro sparisce', (t) async {
      await _start(t, size: const Size(1280, 800));
      await _openPlaying(t);
      await _tapRail(t, 'Studio');
      expect(find.byType(PlaybackPill), findsOneWidget);
      t.binding.handleMemoryPressure();
      await _settle(t);
      expect(find.byType(PlaybackPill), findsNothing);
      expect(find.byType(_FakePlayerPage, skipOffstage: false), findsNothing);
    });
  });

  testWidgets('telefono: il lettore copre l\'app, nessun riquadro nemmeno '
      'con una pagina aperta sopra', (t) async {
    AppShell.prefetchSections = false;
    addTearDown(() => AppShell.prefetchSections = true);
    final s = await _start(t, size: const Size(360, 800));
    appNavigatorKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const _FakePlayerPage()),
    );
    await _settle(t);
    await t.tap(find.text('play'));
    await _settle(t);
    appNavigatorKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('sopra')),
      ),
    );
    await _settle(t);
    expect(find.text('sopra'), findsOneWidget);
    expect(find.byType(PlaybackPill), findsNothing);
    expect(s.nowPlaying.shown, isEmpty);
  });
}
