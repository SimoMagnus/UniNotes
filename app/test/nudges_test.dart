import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/services/nudges.dart';
import 'package:university_notes/models/course.dart';
import 'package:university_notes/models/exam.dart';

void main() {
  late AppServices s;
  late Nudges n;
  final t0 = DateTime(2026, 10, 1);

  setUp(() async {
    s = AppServices(await AppDatabase.openInMemory());
    n = Nudges(s);
  });
  tearDown(() => s.database.close());

  Future<void> opens(int k, DateTime at) async {
    for (var i = 0; i < k; i++) {
      await n.registerOpen(now: at);
    }
  }

  // dalla 2026.12.6 la recensione passa solo dalla finestra ufficiale dello
  // store (store_review_test.dart): nella Home nessun invito a recensire,
  // nemmeno dopo un esame superato e 40 giorni d'uso
  test('nella Home nessun invito alla recensione', () async {
    await opens(20, t0);
    final day40 = t0.add(const Duration(days: 40));
    final c = await s.courses.insert(const Course(name: 'Analisi'));
    await s.exams.insert(
      Exam(courseId: c, status: ExamStatus.passed, grade: 28, date: day40),
    );
    expect(await n.current(now: day40), isNull);
    expect(NudgeKind.values, [NudgeKind.donation]);
  });

  test('niente inviti con un esame nei prossimi 7 giorni', () async {
    await opens(20, t0);
    final day40 = t0.add(const Duration(days: 40));
    final c = await s.courses.insert(const Course(name: 'Fisica'));
    await s.exams.insert(
      Exam(courseId: c, date: day40.add(const Duration(days: 3))),
    );
    expect(await n.current(now: day40), isNull);
  });
}
