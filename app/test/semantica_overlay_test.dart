// Albero semantico mandato al motore: ogni nodo deve avere un genitore che
// lo elenca (ordine di lettura), altrimenti il ponte di accessibilità del
// motore per PC (Windows, macOS, Linux) rifiuta l'aggiornamento e resta
// rotto fino alla chiusura dell'app («Failed to update ui::AXTree, error: X
// will not be in the tree and is not the new root», poi «Nodes left pending
// by the update: X» a ogni aggiornamento). Il controllo rifà i passaggi del
// ponte (test/support/controllo_semantica.dart).
//
// Causa trovata il 06/12/2026 (Flutter 3.47.5): i figli degli OverlayPortal
// stanno nell'Overlay e Flutter li «innesta» nell'ordine di lettura sotto il
// nodo dell'OverlayPortal. Se quel nodo non c'è (ExcludeSemantics, Offstage:
// una sezione nascosta) il figlio si manda lo stesso, senza genitore. Lo
// Slider di Material tiene l'OverlayPortal sempre aperto (indicatore del
// valore): quello di Impostazioni › Aspetto, con la sezione nascosta, rompeva
// l'accessibilità su Windows dalla prima uscita da Impostazioni.
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/feedback/motion.dart';
import 'package:university_notes/core/router/app_shell.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/features/settings/settings_screen.dart';

import 'support/controllo_semantica.dart';

final _righe = <String>[];
final _controllo = ControlloAlberoSemantico(_righe.add);

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() =>
      SpiaSemantica(super.createSemanticsUpdateBuilder(), _controllo);
}

/// Nessun errore del controllo (se no, i resoconti: dicono dove).
const Matcher _nessunErrore = _NessunErrore();

class _NessunErrore extends Matcher {
  const _NessunErrore();

  @override
  bool matches(Object? item, Map<dynamic, dynamic> matchState) =>
      item is ControlloAlberoSemantico && item.errori == 0;

  @override
  Description describe(Description d) =>
      d.add('nessun aggiornamento rifiutato dal ponte');

  @override
  Description describeMismatch(
    Object? item,
    Description d,
    Map<dynamic, dynamic> matchState,
    bool verbose,
  ) => d.add(_righe.join('\n'));
}

void _azzera() {
  _controllo.azzera();
  _righe.clear();
}

Future<void> _settle(WidgetTester t, [int n = 4]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await t.pump(const Duration(milliseconds: 100));
  }
}

Widget _slider() => Slider(value: 0.5, onChanged: (_) {});

void main() {
  _Binding();
  setUpAll(() async {
    Intl.defaultLocale = 'it_IT';
    await initializeDateFormatting('it_IT');
  });
  setUp(_azzera);

  group('Flutter (riproduzione minima, senza codice dell\'app)', () {
    // Se questa prova fallisce, Flutter non manda più il figlio
    // dell'OverlayPortal senza genitore: il ripiego di SectionStack
    // (un'Overlay per sezione) non serve più per questo motivo.
    testWidgets('Slider dentro ExcludeSemantics: nodo senza genitore', (
      t,
    ) async {
      final h = t.ensureSemantics();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ExcludeSemantics(child: _slider())),
        ),
      );
      await t.pump();
      expect(_controllo.errori, greaterThan(0));
      expect(
        _controllo.riassunti.first,
        contains('will not be in the tree and is not the new root'),
      );
      h.dispose();
    });

    testWidgets('Slider dentro Offstage: nodo senza genitore', (t) async {
      final h = t.ensureSemantics();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: Offstage(child: _slider())),
        ),
      );
      await t.pump();
      expect(_controllo.errori, greaterThan(0));
      h.dispose();
    });

    // Il Navigator costruisce ogni pagina nuova «offstage» per un fotogramma
    // (misure degli Hero): basta aprire una pagina con uno Slider.
    testWidgets('pagina con uno Slider aperta: nodo senza genitore', (t) async {
      final h = t.ensureSemantics();
      final nav = GlobalKey<NavigatorState>();
      await t.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          home: const Scaffold(body: Text('a')),
        ),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => Scaffold(body: _slider())),
      );
      await t.pumpAndSettle();
      expect(_controllo.errori, greaterThan(0));
      h.dispose();
    });

    testWidgets('con un\'Overlay sotto ExcludeSemantics: nessun errore, '
        'anche tornando visibile', (t) async {
      final h = t.ensureSemantics();
      final nascosto = ValueNotifier(true);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: nascosto,
              builder: (_, n, child) => ExcludeSemantics(
                excluding: n,
                child: Offstage(offstage: n, child: child),
              ),
              child: Overlay.wrap(child: Center(child: _slider())),
            ),
          ),
        ),
      );
      await t.pump();
      for (final n in [false, true, false]) {
        nascosto.value = n;
        await t.pump();
      }
      expect(_controllo, _nessunErrore);
      h.dispose();
    });
  });

  // Suggerimenti (Tooltip): il loro OverlayPortal si apre al passaggio del
  // mouse. Due difetti di Flutter, con e senza il rimedio dell'app (un nodo
  // semantico proprio per il Tooltip: Semantics(container: true)).
  for (final proprio in [false, true]) {
    final come = proprio
        ? 'con un nodo proprio: nessun errore'
        : 'Flutter: errore (se non c\'è più, il rimedio non serve)';

    // Più Tooltip senza un nodo loro dentro lo stesso nodo (le barre della
    // settimana nella scheda della Home): il nodo tiene un solo «genitore di
    // lettura», i figli degli altri Tooltip restano senza genitore.
    testWidgets('Tooltip fratelli nello stesso nodo, $come', (t) async {
      final h = t.ensureSemantics();
      Widget barra(int i) {
        final tip = Tooltip(
          message: 'barra $i',
          child: const SizedBox.expand(),
        );
        return Expanded(
          child: proprio ? Semantics(container: true, child: tip) : tip,
        );
      }

      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Semantics(
                container: true,
                button: true,
                child: InkWell(
                  onTap: () {},
                  child: SizedBox(
                    width: 300,
                    height: 100,
                    child: Row(
                      children: [for (var i = 0; i < 3; i++) barra(i)],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final g = await t.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: Offset.zero);
      for (var i = 0; i < 3; i++) {
        await g.moveTo(t.getCenter(find.byType(Tooltip).at(i)));
        await t.pump(const Duration(milliseconds: 200));
        await t.pump(const Duration(seconds: 1));
      }
      await g.moveTo(Offset.zero);
      await t.pumpAndSettle();
      if (proprio) {
        expect(_controllo, _nessunErrore);
      } else {
        expect(_controllo.errori, greaterThan(0));
      }
      await g.removePointer();
      h.dispose();
    });

    // Tooltip aperto mentre il nodo che lo contiene cambia (il nome di una
    // registrazione: il suo InkWell perde e riprende onTap durante un
    // riassunto e si unisce al nodo della riga): il figlio dell'overlay
    // sparisce dal ponte con il nodo vecchio e Flutter non lo rimanda.
    testWidgets('Tooltip aperto mentre il suo nodo cambia, $come', (t) async {
      final h = t.ensureSemantics();
      final attivo = ValueNotifier(true);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: InkWell(
                onTap: () {},
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ValueListenableBuilder<bool>(
                        valueListenable: attivo,
                        builder: (_, a, _) {
                          final tip = Tooltip(
                            message: 'Rinomina',
                            child: InkWell(
                              onTap: a ? () {} : null,
                              child: const Text('nome'),
                            ),
                          );
                          return proprio
                              ? Semantics(container: true, child: tip)
                              : tip;
                        },
                      ),
                      const Text('62 KB'),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final g = await t.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: Offset.zero);
      await g.moveTo(t.getCenter(find.text('nome')));
      await t.pump(const Duration(milliseconds: 200));
      attivo.value = false;
      await t.pump(const Duration(milliseconds: 200));
      attivo.value = true;
      await t.pump(const Duration(milliseconds: 200));
      await g.moveTo(Offset.zero);
      await t.pumpAndSettle();
      if (proprio) {
        expect(_controllo, _nessunErrore);
      } else {
        expect(_controllo.errori, greaterThan(0));
      }
      await g.removePointer();
      h.dispose();
    });
  }

  testWidgets('pagine con le transizioni dell\'app (un\'Overlay per pagina): '
      'Slider aperto, coperto e chiuso senza errori', (t) async {
    final h = t.ensureSemantics();
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: ThemeData(pageTransitionsTheme: kIosPageTransitions),
        home: const Scaffold(body: Text('a')),
      ),
    );
    Route<void> pagina() => MaterialPageRoute<void>(
      builder: (_) => Scaffold(body: Center(child: _slider())),
    );
    nav.currentState!.push(pagina());
    await t.pumpAndSettle();
    // un'altra sopra (la prima resta sotto, coperta) e poi indietro
    nav.currentState!.push(pagina());
    await t.pumpAndSettle();
    nav.currentState!.pop();
    await t.pumpAndSettle();
    nav.currentState!.pop();
    await t.pumpAndSettle();
    expect(_controllo, _nessunErrore);
    h.dispose();
  });

  // pile: una pila di pagine per sezione (desktop, decisione C-4), con una
  // pagina con lo Slider aperta in Impostazioni e poi nascosta con lei
  for (final pile in [false, true]) {
    testWidgets('shell${pile ? ' con le pile delle sezioni' : ''}: '
        'Impostazioni (Slider) aperta, nascosta e riaperta, poi '
        'una pagina sopra: nessun aggiornamento rifiutato', (t) async {
      AppShell.prefetchSections = true;
      if (pile) {
        AppShell.sectionNavigatorsOverride = true;
        addTearDown(() => AppShell.sectionNavigatorsOverride = null);
      }
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final h = t.ensureSemantics();
      final s = AppServices((await t.runAsync(AppDatabase.openInMemory))!);
      final nav = GlobalKey<NavigatorState>();
      await t.pumpWidget(
        Provider<AppServices>.value(
          value: s,
          child: MaterialApp(
            navigatorKey: nav,
            theme: ThemeData(pageTransitionsTheme: kIosPageTransitions),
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
      await _settle(t, 12);
      for (final sezione in [
        'Impostazioni',
        'Home',
        'Impostazioni',
        'Esami',
        'Impostazioni',
        'Home',
      ]) {
        s.openRoute.call('sezione:$sezione');
        await _settle(t);
        if (sezione == 'Impostazioni') {
          // lo Slider di Aspetto c'è davvero (altrimenti la prova non prova)
          expect(
            find.descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Slider),
            ),
            findsWidgets,
          );
        }
      }
      if (pile) {
        // una pagina con lo Slider nella pila di Impostazioni, poi nascosta
        s.openRoute.call('sezione:Impostazioni');
        await _settle(t);
        Navigator.of(t.element(find.byType(SettingsScreen))).push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(body: Center(child: _slider())),
          ),
        );
        await _settle(t);
        expect(nav.currentState!.canPop(), isFalse);
        for (final sezione in ['Home', 'Impostazioni', 'Esami']) {
          s.openRoute.call('sezione:$sezione');
          await _settle(t);
        }
      }
      // una pagina sopra la shell e ritorno
      nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(body: Center(child: _slider())),
        ),
      );
      await _settle(t);
      nav.currentState!.pop();
      await _settle(t);
      s.openRoute.call('sezione:Impostazioni');
      await _settle(t);
      expect(_controllo.lotti, greaterThan(5));
      expect(_controllo, _nessunErrore);
      expect(t.takeException(), isNull);
      h.dispose();
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 2));
      await t.runAsync(() => s.database.close());
    });
  }
}
