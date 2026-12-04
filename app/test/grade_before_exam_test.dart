import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/features/exams/exam_tile.dart';
import 'package:university_notes/features/exams/exam_ui.dart';
import 'package:university_notes/models/exam.dart';

Exam _exam({DateTime? date, String? time, int? grade}) => Exam(
  id: 1,
  courseId: 1,
  date: date,
  time: time,
  status: grade == null ? ExamStatus.planned : ExamStatus.passed,
  grade: grade,
);

void main() {
  final now = DateTime(2026, 11, 22, 10, 30);

  test('voto prima della data e dell\'ora della prova', () {
    // giorno dopo: sì
    expect(
      gradeBeforeExam(_exam(date: DateTime(2026, 11, 23), grade: 28), now: now),
      isTrue,
    );
    // oggi senza orario (dalla mezzanotte): no
    expect(
      gradeBeforeExam(_exam(date: DateTime(2026, 11, 22), grade: 28), now: now),
      isFalse,
    );
    // oggi alle 15: sì; alle 9: no
    expect(
      gradeBeforeExam(
        _exam(date: DateTime(2026, 11, 22), time: '15:00', grade: 28),
        now: now,
      ),
      isTrue,
    );
    expect(
      gradeBeforeExam(
        _exam(date: DateTime(2026, 11, 22), time: '09:00', grade: 28),
        now: now,
      ),
      isFalse,
    );
    // senza voto o senza data: no
    expect(gradeBeforeExam(_exam(date: DateTime(2027)), now: now), isFalse);
    expect(gradeBeforeExam(_exam(grade: 30), now: now), isFalse);
  });

  testWidgets('riga della prova e avviso dopo il salvataggio', (tester) async {
    final future = _exam(date: DateTime.now().add(const Duration(days: 3)));
    final graded = future.copyWith(status: ExamStatus.passed, grade: 27);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              ctx = c;
              return ListView(
                children: [
                  ExamTile(exam: graded),
                  ExamTile(exam: future),
                ],
              );
            },
          ),
        ),
      ),
    );
    // solo la prova con il voto ha l'etichetta
    expect(find.byKey(const Key('grade-before-exam')), findsOneWidget);
    expect(find.text('Voto inserito prima dell\'esame'), findsOneWidget);

    // voto appena inserito: l'avviso in basso
    expect(warnGradeBeforeExam(ctx, graded, before: future), isTrue);
    await tester.pump();
    expect(
      find.textContaining('Il voto è stato inserito prima della data'),
      findsOneWidget,
    );
    // salvataggio che non cambia voto, data od ora (es. le note): niente
    expect(warnGradeBeforeExam(ctx, graded, before: graded), isFalse);
    // senza voto: niente
    expect(warnGradeBeforeExam(ctx, future), isFalse);
  });
}
