// Una pila di pagine per ogni sezione su desktop (decisione C-4,
// core/router/section_stack.dart e app_shell.dart): un dettaglio aperto in
// Esami resta lì mentre si passa a un'altra sezione e la colonna di
// navigazione resta visibile sopra le pagine. Sul telefono le pagine si
// aprono sopra tutta l'app, come prima.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/feedback/app_modals.dart';
import 'package:university_notes/core/reminders/notification_plan.dart';
import 'package:university_notes/core/router/app_shell.dart';
import 'package:university_notes/core/router/section_stack.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/features/books/books_screen.dart';
import 'package:university_notes/features/exams/exam_detail.dart';
import 'package:university_notes/features/exams/exams_screen.dart';
import 'package:university_notes/features/exams/previous_years_screen.dart';
import 'package:university_notes/features/reader/reader_screen.dart';
import 'package:university_notes/features/reader/reader_store.dart';
import 'package:university_notes/features/study/study_screen.dart';

const _desktop = Size(1280, 800);
const _phone = Size(360, 800);

final _root = GlobalKey<NavigatorState>();

Future<AppServices> _start(
  WidgetTester t, {
  Size size = _desktop,
  AppServices? services,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final s =
      services ?? AppServices((await t.runAsync(AppDatabase.openInMemory))!);
  await t.pumpWidget(
    Provider<AppServices>.value(
      value: s,
      child: MaterialApp(
        navigatorKey: _root,
        locale: const Locale('it', 'IT'),
        supportedLocales: const [Locale('it', 'IT')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const AppShell(),
      ),
    ),
  );
  await _settle(t);
  return s;
}

/// Caricamenti dal database (veri), passaggi e transizioni finiti.
Future<void> _settle(WidgetTester t, [int n = 5]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await t.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _finish(WidgetTester t, AppServices s) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 2));
  await t.runAsync(() => s.database.close());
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

/// Pagina di prova con un campo di testo (lo stato deve restare).
class _Probe extends StatelessWidget {
  const _Probe(this.name);
  final String name;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(name)),
    body: Column(
      children: [
        TextField(key: ValueKey('campo $name')),
        TextButton(
          onPressed: () => showAppSheet<void>(
            context: context,
            builder: (_) => const SizedBox(height: 120, child: Text('foglio')),
          ),
          child: const Text('apri foglio'),
        ),
      ],
    ),
  );
}

/// Apre la pagina di prova [name] dalla prima schermata di [screen], come
/// fanno le schermate dell'app (`Navigator.of(context).push`).
Future<void> _openProbe(WidgetTester t, Finder screen, String name) async {
  unawaited(
    Navigator.of(t.element(screen))
        .push(MaterialPageRoute<void>(builder: (_) => _Probe(name))),
  );
  await _settle(t);
}

/// Apre nel lettore un file di testo dalla sezione File (pagina della sua
/// pila su desktop, sopra tutta l'app sul telefono).
Future<Directory> _openReader(WidgetTester t, AppServices s) async {
  final dir = (await t.runAsync(
    () => Directory.systemTemp.createTemp('un_schermo_intero_'),
  ))!;
  final path = '${dir.path}/appunti.txt';
  await t.runAsync(() => File(path).writeAsString('Testo degli appunti.'));
  final route = MaterialPageRoute<void>(
    builder: (_) => ReaderScreen(path: path, store: ReaderStore(s.settings)),
  );
  // come dagli avvisi: nella pila di File su desktop, sopra tutto altrimenti
  if (!AppShell.openInSection('File', route)) {
    unawaited(_root.currentState!.push(route));
  }
  // il lettore legge il file fuori dal fotogramma: si aspetta la barra
  for (
    var i = 0;
    i < 60 && find.text('Testo degli appunti.').evaluate().isEmpty;
    i++
  ) {
    await _settle(t, 1);
  }
  await _settle(t, 2);
  addTearDown(() async {
    await t.runAsync(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
  });
  return dir;
}

final _fullOn = find.byTooltip('Schermo intero (F11)');
final _fullOff = find.byTooltip('Esci da schermo intero (F11)');

/// Il Navigator a cui appartiene il widget trovato da [f].
NavigatorState _navOf(WidgetTester t, Finder f) =>
    Navigator.of(t.element(f.first));

void main() {
  setUpAll(() async {
    Intl.defaultLocale = 'it_IT';
    await initializeDateFormatting('it_IT');
  });

  setUp(() {
    AppShell.prefetchSections = false;
    AppShell.sectionNavigatorsOverride = true;
  });
  tearDown(() {
    AppShell.prefetchSections = true;
    AppShell.sectionNavigatorsOverride = null;
    StudyScreen.tabRequest.value = null;
  });

  testWidgets('desktop: il dettaglio aperto in Esami c\'è ancora dopo il '
      'passaggio a Studio, con lo stesso stato', (t) async {
    final s = await _start(t);
    await _tapRail(t, 'Esami');
    await _openProbe(t, find.byType(ExamsScreen), 'dettaglio esame');

    // la pagina sta nella pila di Esami, non sopra tutta l'app: la colonna
    // resta visibile e toccabile
    expect(find.text('dettaglio esame'), findsOneWidget);
    expect(_navOf(t, find.text('dettaglio esame')), isNot(_root.currentState));
    expect(find.byType(NavigationRail).hitTestable(), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('campo dettaglio esame')), 'x');

    await _tapRail(t, 'Studio');
    expect(find.byType(StudyScreen), findsOneWidget);
    // nascosta con la sua sezione, ma viva
    expect(find.text('dettaglio esame'), findsNothing);
    expect(find.text('dettaglio esame', skipOffstage: false), findsOneWidget);

    await _tapRail(t, 'Esami');
    expect(find.text('dettaglio esame'), findsOneWidget);
    expect(find.text('x'), findsOneWidget);
    await _finish(t, s);
  });

  testWidgets('desktop: due sezioni con le loro pagine restano separate', (
    t,
  ) async {
    final s = await _start(t);
    await _tapRail(t, 'Libri');
    await _openProbe(t, find.byType(BooksScreen), 'pagina libro');
    await _tapRail(t, 'Studio');
    await _openProbe(t, find.byType(StudyScreen), 'pagina studio');
    expect(find.text('pagina studio'), findsOneWidget);
    expect(find.text('pagina libro'), findsNothing);

    await _tapRail(t, 'Libri');
    expect(find.text('pagina libro'), findsOneWidget);
    expect(find.text('pagina studio'), findsNothing);
    // chiudendo la pagina di Libri si torna alla prima schermata di Libri
    await t.tap(find.byType(BackButton));
    await _settle(t);
    expect(find.byType(BooksScreen), findsOneWidget);
    expect(find.text('pagina libro', skipOffstage: false), findsNothing);

    await _tapRail(t, 'Studio');
    expect(find.text('pagina studio'), findsOneWidget);
    await _finish(t, s);
  });

  testWidgets('desktop: tocco sulla voce già attiva, prima torna alla prima '
      'schermata della sezione', (t) async {
    final s = await _start(t);
    await _tapRail(t, 'Esami');
    await _openProbe(t, find.byType(ExamsScreen), 'uno');
    await _openProbe(t, find.text('uno'), 'due');
    expect(find.text('due'), findsOneWidget);

    await _tapRail(t, 'Esami');
    expect(find.text('due', skipOffstage: false), findsNothing);
    expect(find.text('uno', skipOffstage: false), findsNothing);
    expect(find.byType(ExamsScreen), findsOneWidget);
    // secondo tocco: nessuna pagina da chiudere, la sezione resta
    await _tapRail(t, 'Esami');
    expect(find.byType(ExamsScreen), findsOneWidget);
    await _finish(t, s);
  });

  testWidgets('desktop: «Indietro» di sistema chiude la pagina della sezione '
      'invece di tornare alla Home', (t) async {
    final s = await _start(t);
    await _tapRail(t, 'Esami');
    await _openProbe(t, find.byType(ExamsScreen), 'dettaglio');

    await t.binding.handlePopRoute();
    await _settle(t);
    expect(find.text('dettaglio', skipOffstage: false), findsNothing);
    expect(find.byType(ExamsScreen), findsOneWidget);

    // senza pagine: la regola di prima (da una sezione alla Home)
    await t.binding.handlePopRoute();
    await _settle(t);
    expect(find.byType(ExamsScreen), findsNothing);
    await _finish(t, s);
  });

  testWidgets('desktop: notifica di un esame ad app chiusa, Esami con il '
      'dettaglio nella sua pila; due tocchi aprono una pagina sola', (t) async {
    final s = AppServices((await t.runAsync(AppDatabase.openInMemory))!);
    s.openRoute.call(AppRoutes.exam(999));
    await _start(t, services: s);
    expect(find.byType(ExamDetailScreen), findsOneWidget);
    expect(_navOf(t, find.byType(ExamDetailScreen)), isNot(_root.currentState));
    final rail = t.widget<NavigationRail>(find.byType(NavigationRail));
    expect(
      rail.selectedIndex,
      kDestinations.indexWhere((d) => d.label == 'Esami'),
    );

    s.openRoute.call(AppRoutes.exam(999));
    await _settle(t);
    expect(find.byType(ExamDetailScreen, skipOffstage: false), findsOneWidget);

    // anni precedenti: anche loro nella pila di Esami
    s.openRoute.call(AppRoutes.previousYears);
    await _settle(t);
    expect(find.byType(PreviousYearsScreen), findsOneWidget);
    expect(
      _navOf(t, find.byType(PreviousYearsScreen)),
      isNot(_root.currentState),
    );
    await _finish(t, s);
  });

  testWidgets('desktop: un foglio dal basso aperto da una pagina di sezione '
      'copre anche la colonna', (t) async {
    final s = await _start(t);
    await _tapRail(t, 'Esami');
    await _openProbe(t, find.byType(ExamsScreen), 'pagina');
    await t.tap(find.text('apri foglio'));
    await _settle(t);
    expect(find.text('foglio'), findsOneWidget);
    expect(_navOf(t, find.text('foglio')), _root.currentState);
    // la colonna è sotto la barriera del foglio
    expect(find.byType(NavigationRail).hitTestable(), findsNothing);
    await _finish(t, s);
  });

  testWidgets('desktop: con poca memoria si buttano le sezioni nascoste con '
      'le loro pagine', (t) async {
    final s = await _start(t);
    await _tapRail(t, 'Esami');
    await _openProbe(t, find.byType(ExamsScreen), 'dettaglio');
    await _tapRail(t, 'Studio');
    expect(find.text('dettaglio', skipOffstage: false), findsOneWidget);

    t.binding.handleMemoryPressure();
    await _settle(t);
    expect(find.text('dettaglio', skipOffstage: false), findsNothing);
    final stack = t.state<SectionStackState>(find.byType(SectionStack));
    expect(stack.builtSections, {
      kDestinations.indexWhere((d) => d.label == 'Studio'),
    });

    // tornando in Esami: la sezione riparte dalla sua prima schermata
    await _tapRail(t, 'Esami');
    expect(find.byType(ExamsScreen), findsOneWidget);
    expect(find.text('dettaglio', skipOffstage: false), findsNothing);
    await _finish(t, s);
  });

  testWidgets('desktop, finestra stretta (barra in basso): le pagine restano '
      'nella loro sezione e l\'albero non cambia', (t) async {
    final s = await _start(t);
    await _tapRail(t, 'Esami');
    await _openProbe(t, find.byType(ExamsScreen), 'dettaglio');
    final nav = _navOf(t, find.text('dettaglio'));

    t.view.physicalSize = const Size(600, 800);
    await _settle(t);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.text('dettaglio'), findsOneWidget);
    // stesso Navigator: niente ricostruzione attraversando gli 840 px
    expect(_navOf(t, find.text('dettaglio')), same(nav));
    await _finish(t, s);
  });

  testWidgets('desktop: schermo intero del lettore (F11) nasconde la '
      'colonna; si spegne con F11, cambiando sezione o chiudendo', (t) async {
    final s = await _start(t);
    await _openReader(t, s);
    expect(find.byType(NavigationRail), findsOneWidget);

    await t.tap(_fullOn);
    await _settle(t);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.text('Testo degli appunti.'), findsOneWidget);
    // il lettore occupa tutta la larghezza
    expect(t.getRect(find.byType(ReaderScreen)).left, 0);

    // tasto per uscire (o F11): colonna di nuovo
    await t.tap(_fullOff);
    await _settle(t);
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(t.getRect(find.byType(ReaderScreen)).left, greaterThan(0));

    // cambio di sezione (avviso, riquadro): si spegne, e il lettore lo sa
    await t.tap(_fullOn);
    await _settle(t);
    AppShell.goTo(t.element(find.byType(ReaderScreen)), 'Studio');
    await _settle(t);
    expect(find.byType(NavigationRail), findsOneWidget);
    await _tapRail(t, 'File');
    expect(_fullOn, findsOneWidget);
    expect(_fullOff, findsNothing);

    // chiuso il lettore a schermo intero: colonna di nuovo
    await t.tap(_fullOn);
    await _settle(t);
    Navigator.of(t.element(find.byType(ReaderScreen))).pop();
    await _settle(t);
    expect(find.byType(ReaderScreen), findsNothing);
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(AppShell.fullscreenOwner.value, isNull);
    await _finish(t, s);
  });

  testWidgets('desktop, finestra stretta: lo schermo intero del lettore '
      'nasconde la barra in basso', (t) async {
    final s = await _start(t, size: const Size(700, 800));
    await _openReader(t, s);
    expect(find.byType(GlassNavBar), findsOneWidget);
    // con la finestra stretta il tasto è nel menu: F11
    await t.sendKeyEvent(LogicalKeyboardKey.f11);
    await _settle(t);
    expect(_fullOff, findsOneWidget);
    expect(find.byType(GlassNavBar), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.f11);
    await _settle(t);
    expect(find.byType(GlassNavBar), findsOneWidget);
    await _finish(t, s);
  });

  testWidgets('telefono (360 px): il dettaglio da Esami si apre sopra tutta '
      'l\'app e copre la barra in basso, come prima', (t) async {
    AppShell.sectionNavigatorsOverride = null; // nelle prove: Android
    final s = await _start(t, size: _phone);
    await t.tap(
      find.descendant(
        of: find.byType(GlassNavBar),
        matching: find.text('Esami'),
      ),
    );
    await _settle(t);
    await _openProbe(t, find.byType(ExamsScreen), 'dettaglio');
    expect(_navOf(t, find.text('dettaglio')), _root.currentState);
    expect(find.byType(GlassNavBar), findsNothing);
    _root.currentState!.pop();
    await _settle(t);

    // lettore sopra tutta l'app: lo schermo intero resta suo
    await _openReader(t, s);
    expect(_navOf(t, find.byType(ReaderScreen)), _root.currentState);
    await t.sendKeyEvent(LogicalKeyboardKey.f11);
    await _settle(t);
    expect(_fullOff, findsOneWidget);
    expect(AppShell.fullscreenOwner.value, isNull);
    await _finish(t, s);
  });
}
