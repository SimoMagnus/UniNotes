import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/widgets/date_pick.dart';

import 'support/flutter_a11y_kit.dart';

/// Selettore della data con il testo grande (trovato il 17/12/2026 con la
/// prova di accessibilità: al 200% su 360×640 il calendario mostrava i
/// giorni 10-31 tagliati, «1» per 10-19).
void main() {
  // i caratteri veri dell'app: senza, ogni lettera è un quadrato largo
  setUpAll(
    () => loadRealFonts({
      AppTheme.fontFamily: [
        for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold'])
          'assets/fonts/IBMPlexSans-$w.ttf',
      ],
    }),
  );

  Widget app(ThemeMode mode) => MaterialApp(
    theme: AppTheme.light(),
    darkTheme: AppTheme.dark(),
    themeMode: mode,
    locale: const Locale('it', 'IT'),
    supportedLocales: const [Locale('it', 'IT'), Locale('en')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () => showSafeDatePicker(
              context: context,
              initialDate: DateTime(2027, 1, 20),
              firstDate: DateTime(2026),
              lastDate: DateTime(2028),
            ),
            child: const Text('Data'),
          ),
        ),
      ),
    ),
  );

  Future<void> open(WidgetTester tester) => tester.tap(find.text('Data'));

  testWidgets('niente testo tagliato a 100, 130 e 200%, chiaro e scuro', (
    tester,
  ) async {
    await checkScreen(
      tester,
      app: app,
      open: open,
      // il contrasto e le misure dei pulsanti sono quelli di Flutter, non
      // cambiati qui: si controllano i tagli
      contrast: false,
      targets: false,
    );
  });

  testWidgets('schermo piccolo (320×568) a 145 e 200%: campo e pulsanti '
      'interi', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    for (final scale in [1.45, 2.0]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app(ThemeMode.dark));
      await open(tester);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // limite noto di Flutter: la data in alto («mer 20 gen») può finire
      // con «…» sugli schermi stretti; tutto il resto è intero
      final cut = cutTexts(tester).where((t) => !t.contains('mer 20 gen'));
      expect(cut, isEmpty, reason: '${(scale * 100).round()}%');
      expect(find.text('20/01/2027'), findsOneWidget);
    }
  });

  testWidgets('sopra il 140% si scrive la data, fino al 140% il calendario', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    for (final (scale, typed) in [
      (1.0, false),
      (1.4, false),
      (1.45, true),
      (2.0, true),
    ]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app(ThemeMode.dark));
      await open(tester);
      await tester.pumpAndSettle();
      expect(
        find.byType(TextField).evaluate().isNotEmpty,
        typed,
        reason: '${(scale * 100).round()}%',
      );
      // la data scelta si scrive e si conferma
      if (typed) {
        await tester.enterText(find.byType(TextField), '03/02/2027');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNothing);
      }
    }
  });
}
