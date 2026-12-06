import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/features/exams/exams_screen.dart';
import 'package:university_notes/features/study/study_screen.dart';

/// Schede in alto di Studio su un iPhone stretto (06/12/2026, iPhone 6s a
/// 375 pt): con le scritte che non stanno a larghezza uguale la barra
/// diventa scorrevole e stava tutta a sinistra. Se ci stanno, restano
/// centrate; se non ci stanno (caratteri grandi) partono da sinistra e
/// scorrono, senza tagli.

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();
  }
}

/// Caratteri veri dell'app (IBM Plex): con quelli di prova le scritte sono
/// molto più larghe e a 375 px non starebbero comunque.
Future<void> _caricaFont() async {
  final l = FontLoader('IBMPlexSans');
  for (final n in [
    'IBMPlexSans-Regular.ttf',
    'IBMPlexSans-Medium.ttf',
    'IBMPlexSans-SemiBold.ttf',
    'IBMPlexSans-Bold.ttf',
  ]) {
    final bytes = File(p.join('assets', 'fonts', n)).readAsBytesSync();
    l.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await l.load();
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('it_IT');
    await _caricaFont();
  });

  Future<AppServices> pumpStudy(
    WidgetTester tester,
    double width, {
    Widget screen = const StudyScreen(),
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = (await tester.runAsync(
      () async => AppServices(await AppDatabase.openInMemory()),
    ))!;
    await tester.pumpWidget(
      Provider<AppServices>.value(
        value: s,
        child: MaterialApp(theme: AppTheme.dark(), home: screen),
      ),
    );
    await _settle(tester);
    return s;
  }

  testWidgets('Studio a 375 px: schede centrate', (tester) async {
    final s = await pumpStudy(tester, 375);
    final bar = tester.widget<TabBar>(find.byType(TabBar));
    expect(bar.isScrollable, isTrue, reason: 'a 375 px la barra scorre');
    final first = tester.getRect(find.widgetWithText(Tab, 'Argomenti'));
    final last = tester.getRect(find.widgetWithText(Tab, 'Statistiche'));
    final left = first.left;
    final right = 375 - last.right;
    expect(left, greaterThan(4), reason: 'non attaccate a sinistra');
    expect((left - right).abs(), lessThan(2), reason: 'centrate');
    expect(tester.takeException(), isNull);
    await tester.runAsync(s.database.close);
  });

  testWidgets('Studio a 300 px con caratteri grandi: partono da sinistra e '
      'scorrono', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final s = await pumpStudy(tester, 300);
    final first = tester.getRect(find.widgetWithText(Tab, 'Argomenti'));
    expect(first.left, lessThan(60), reason: 'la prima scheda si vede');
    expect(first.left, greaterThanOrEqualTo(0));
    expect(tester.takeException(), isNull);
    await tester.runAsync(s.database.close);
  });

  // telefoni Android stretti (360 e 320 dp) e iPhone piccoli (375 pt):
  // se le schede ci stanno sono centrate, altrimenti partono da sinistra
  for (final width in [320.0, 360.0, 375.0]) {
    for (final (name, screen, firstLabel, lastLabel) in [
      ('Studio', const StudyScreen() as Widget, 'Argomenti', 'Statistiche'),
      ('Esami', const ExamsScreen() as Widget, 'Da sostenere', 'Medie'),
    ]) {
      testWidgets('$name a ${width.toInt()} px: schede centrate se ci stanno', (
        tester,
      ) async {
        final s = await pumpStudy(tester, width, screen: screen);
        final first = tester.getRect(find.widgetWithText(Tab, firstLabel));
        final last = tester.getRect(find.widgetWithText(Tab, lastLabel));
        final left = first.left;
        final right = width - last.right;
        final bar = tester.widget<TabBar>(find.byType(TabBar));
        if (!bar.isScrollable) {
          // tre parti uguali su tutta la larghezza: niente da centrare
          expect(left, greaterThanOrEqualTo(0));
          expect(right, greaterThanOrEqualTo(0));
        } else if (left >= 0 && right >= 0) {
          expect((left - right).abs(), lessThan(2), reason: 'centrate');
        } else {
          expect(left, inInclusiveRange(0, 60), reason: 'da sinistra');
        }
        expect(tester.takeException(), isNull);
        await tester.runAsync(s.database.close);
      });
    }
  }
}
