import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/features/study/focus/focus_cards.dart';
import 'package:university_notes/features/study/focus/focus_screen.dart';
import 'package:university_notes/features/study/study_screen.dart';
import 'package:university_notes/models/course.dart';
import 'package:university_notes/models/study.dart';

/// «Obiettivo di oggi»: cambiando l'obiettivo la card (anello, percentuale,
/// testo) si aggiorna subito, senza uscire e rientrare.

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();
  }
}

void main() {
  setUpAll(() => initializeDateFormatting('it_IT'));

  testWidgets('cambiando l\'obiettivo la card si aggiorna subito', (
    tester,
  ) async {
    late AppServices s;
    await tester.runAsync(() async {
      s = AppServices(await AppDatabase.openInMemory());
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day, 0, 1);
      await s.study.insertSession(
        StudySession(
          start: start,
          end: start.add(const Duration(minutes: 30)),
          durationMinutes: 30,
          activityType: ActivityType.theory,
        ),
      );
    });
    await tester.pumpWidget(
      Provider<AppServices>.value(
        value: s,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (context) => ListView(
                children: [
                  DailyGoalCard(onEditGoal: () => editDailyGoal(context)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    // 30 minuti su 60 (obiettivo predefinito)
    expect(find.text('50%'), findsOneWidget);

    // dal dialogo: cursore tutto a destra (4 ore), Salva
    await tester.tap(find.byKey(const Key('goal-ring-edit')));
    await _settle(tester);
    final slider = find.byType(Slider);
    await tester.drag(slider, const Offset(2000, 0));
    await tester.pump();
    await tester.tap(find.text('Salva'));
    await _settle(tester);
    expect(s.focus.dailyGoal, 240);
    // 30 minuti su 4 ore: 13%, e il testo con i minuti che mancano
    expect(find.text('13%'), findsOneWidget);
    expect(find.text('50%'), findsNothing);

    await tester.runAsync(() => s.database.close());
  });

  testWidgets('FocusStatsBuilder segue l\'obiettivo da solo (es. il riquadro '
      'della Home, costante dentro chi ascolta il Focus)', (tester) async {
    late AppServices s;
    await tester.runAsync(() async {
      s = AppServices(await AppDatabase.openInMemory());
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day, 0, 1);
      await s.study.insertSession(
        StudySession(
          start: start,
          end: start.add(const Duration(minutes: 30)),
          durationMinutes: 30,
          activityType: ActivityType.theory,
        ),
      );
    });
    var builds = 0;
    await tester.pumpWidget(
      Provider<AppServices>.value(
        value: s,
        child: MaterialApp(
          home: Scaffold(
            body: FocusStatsBuilder(
              builder: (context, stats) {
                builds++;
                return Text('${(stats.progress * 100).round()}%');
              },
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('50%'), findsOneWidget);

    // solo la notifica del Focus (nessun «revision.bump»): si aggiorna
    await tester.runAsync(() => s.focus.setDailyGoal(120));
    await _settle(tester);
    expect(find.text('25%'), findsOneWidget);

    // altre notifiche del Focus senza cambio dell'obiettivo (il timer che
    // scorre): niente ricostruzioni
    final before = builds;
    s.focus.screenVisible = true;
    s.focus.screenVisible = false;
    await tester.pump();
    expect(builds, before);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => s.database.close());
  });

  testWidgets('Studio → Sessioni Studio: la card si aggiorna subito', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late AppServices s;
    await tester.runAsync(() async {
      s = AppServices(await AppDatabase.openInMemory());
      await s.courses.insert(const Course(name: 'Analisi I'));
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day, 0, 1);
      await s.study.insertSession(
        StudySession(
          start: start,
          end: start.add(const Duration(minutes: 30)),
          durationMinutes: 30,
          activityType: ActivityType.theory,
        ),
      );
    });
    StudyScreen.tabRequest.value = StudyScreen.focusTab;
    await tester.pumpWidget(
      Provider<AppServices>.value(
        value: s,
        child: MaterialApp(theme: AppTheme.dark(), home: const StudyScreen()),
      ),
    );
    await _settle(tester);
    expect(find.text('50%'), findsOneWidget);
    await tester.tap(find.byKey(const Key('goal-ring-edit')));
    await _settle(tester);
    await tester.drag(find.byType(Slider), const Offset(2000, 0));
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Salva'),
      ),
    );
    await _settle(tester);
    expect(s.focus.dailyGoal, 240);
    expect(find.text('13%'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => s.database.close());
  });
}
