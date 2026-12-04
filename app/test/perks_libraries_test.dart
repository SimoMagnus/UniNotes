import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/features/perks/perks.dart';
import 'package:university_notes/features/perks/perks_screen.dart';

final _today = DateTime(2026, 10, 28);

PerksData _perks() => PerksData.parse(
  File('assets/vantaggi/vantaggi.json').readAsStringSync(),
  now: _today,
);

LibrariesData _libs() => LibrariesData.parse(
  File('assets/vantaggi/biblioteche.json').readAsStringSync(),
);

Future<void> _pump(
  WidgetTester tester, {
  String? uid,
  String? name,
  Size size = const Size(412, 915),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.dark(),
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: PerksScreen(
          data: _perks(),
          clock: () => _today,
          libraries: _libs(),
          universityId: uid,
          universityName: name,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Biblioteche digitali'));
  await tester.pumpAndSettle();
}

void main() {
  group('dati delle biblioteche digitali', () {
    final d = _libs();

    test('voci per tutti e per ateneo, solo link https', () {
      expect(d.forAll.length, greaterThanOrEqualTo(10));
      expect(d.byUniversity.length, greaterThan(50));
      expect(d.updated, matches(RegExp(r'^\d\d/\d\d/\d{4}$')));
      for (final p in [...d.forAll, ...d.byUniversity.values.expand((l) => l)]) {
        expect(p.url, startsWith('https://'), reason: p.name);
      }
      expect(d.forUniversity(null), isEmpty);
      expect(d.forUniversity('ateneo-inesistente'), isEmpty);
    });

    test('UniTo: e-book SIAM e prestito digitale MLOL', () {
      final names = d.forUniversity('unito').map((p) => p.name).join(' | ');
      expect(names, contains('SIAM'));
      expect(names, contains('MLOL'));
    });
  });

  group('scheda «Biblioteche digitali»', () {
    testWidgets('mostra le risorse del proprio ateneo e quelle per tutti', (
      tester,
    ) async {
      await _pump(tester, uid: 'unito', name: 'Università di Torino');
      expect(find.text('Dal tuo ateneo · Università di Torino'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.textContaining('SIAM').first,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('SIAM'), findsWidgets);
      await tester.scrollUntilVisible(
        find.text('Ad accesso aperto, per tutti'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Ad accesso aperto, per tutti'), findsOneWidget);
      // il filtro «da confermare» dei vantaggi qui non c'è
      expect(find.byKey(const Key('perks-show-unconfirmed')), findsNothing);
    });

    testWidgets('senza ateneo nel profilo lo chiede', (tester) async {
      await _pump(tester);
      expect(
        find.textContaining('Scegli il tuo ateneo nel profilo'),
        findsOneWidget,
      );
      expect(find.text('DOAB – Directory of Open Access Books'), findsOneWidget);
    });

    testWidgets('ateneo senza pagine pubbliche: invito a chiedere', (
      tester,
    ) async {
      await _pump(tester, uid: 'iasa', name: 'IASA');
      expect(
        find.textContaining('non abbiamo trovato pagine pubbliche'),
        findsOneWidget,
      );
    });

    testWidgets('card aperta: «Come si accede» e pulsante della pagina', (
      tester,
    ) async {
      final siam = _libs()
          .forUniversity('unito')
          .firstWhere((p) => p.name.contains('SIAM'));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: PerkCard(
                perk: siam,
                icon: Icons.account_balance_outlined,
                library: true,
                open: true,
                onToggle: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('COME SI ACCEDE'), findsOneWidget);
      expect(find.text('COSTO'), findsOneWidget);
      expect(find.text('Apri la pagina'), findsOneWidget);
      expect(find.textContaining('Pagina controllata il'), findsOneWidget);
    });

    testWidgets('ricerca anche nelle biblioteche', (tester) async {
      await _pump(tester, uid: 'unito', name: 'Università di Torino');
      await tester.enterText(find.byKey(const Key('perks-search')), 'gutenberg');
      await tester.pumpAndSettle();
      expect(find.text('Project Gutenberg'), findsOneWidget);
      expect(find.textContaining('SIAM'), findsNothing);
    });

    testWidgets('telefono stretto e testo grande: niente overflow', (
      tester,
    ) async {
      await _pump(
        tester,
        uid: 'unito',
        name: 'Università di Torino',
        size: const Size(320, 640),
        textScale: 1.6,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
