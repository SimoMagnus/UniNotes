// Finestra del voto stretta (scimmia del 05/12/2026: 360×640, caratteri
// ×1,3, inglese): il menu del voto usciva di 6,5 px dal riquadro perché
// «Cum laude» e l'interruttore gli lasciavano meno della sua freccia.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/core/i18n/lang.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/features/exams/exam_status.dart';

void main() {
  for (final (width, scale, lang) in [
    (360.0, 1.3, AppLanguage.en),
    (320.0, 1.5, AppLanguage.en),
    (360.0, 2.0, AppLanguage.it),
    (1000.0, 1.0, AppLanguage.it),
  ]) {
    testWidgets('voto: ${width.round()} px, caratteri ×$scale, ${lang.key}', (
      t,
    ) async {
      await AppLang.apply(lang);
      addTearDown(() => AppLang.apply(AppLanguage.it));
      t.view.physicalSize = Size(width, 640);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 640),
              textScaler: TextScaler.linear(scale),
            ),
            child: const Scaffold(
              body: GradeDialog(midterm: false, status: ExamStatus.passed),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byKey(const Key('grade-dropdown')), findsOneWidget);
      // il menu è largo almeno quanto la sua freccia
      expect(
        t.getSize(find.byKey(const Key('grade-dropdown'))).width,
        greaterThan(48),
      );
    });
  }
}
