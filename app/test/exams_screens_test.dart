import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/features/courses/course_detail_screen.dart';
import 'package:university_notes/features/courses/course_field_edit.dart';
import 'package:university_notes/features/courses/course_form.dart';
import 'package:university_notes/features/courses/course_ui.dart';
import 'package:university_notes/features/courses/courses_screen.dart';
import 'package:university_notes/features/exams/exam_detail.dart';
import 'package:university_notes/features/exams/exam_form.dart';
import 'package:university_notes/features/exams/exam_ui.dart';
import 'package:university_notes/features/exams/exams_screen.dart';
import 'package:university_notes/features/exams/pending_exams_tab.dart';
import 'package:university_notes/features/exams/taken_exams_tab.dart';
import 'package:university_notes/models/book.dart';
import 'package:university_notes/models/course.dart';
import 'package:university_notes/models/exam.dart';
import 'package:university_notes/models/university.dart';
import 'package:university_notes/widgets/glass.dart';

Future<AppServices> _seed({bool empty = false}) async {
  final db = await AppDatabase.openInMemory();
  // Il DB in memoria è un'istanza condivisa finché non viene chiuso.
  await db.db.delete('courses');
  await db.db.delete('universities');
  await db.db.delete('degrees');
  await db.db.delete('books');
  final s = AppServices(db);
  if (empty) return s;
  await db.db.insert(
    'universities',
    const University(
      id: 'polito',
      name: 'Politecnico di Torino',
      shortName: 'PoliTo',
      color: 0xFF1565C0,
    ).toMap(),
  );
  await db.db.insert(
    'degrees',
    const Degree(
      id: 'polito:ing-informatica',
      universityId: 'polito',
      name: 'Ingegneria Informatica',
      referenceAverages: 'Media tipica 25/30',
      minEntryScore: 'TIL ≥ 1',
      maxGraduationScore: '110/110 e lode',
      source: 'https://www.polito.it',
      updatedAt: '2026-10-01',
    ).toMap(),
  );
  final cid = await s.courses.save(
    const Course(
      name: 'Analisi matematica I',
      code: '01RKCPL',
      universityId: 'polito',
      degreeId: 'polito:ing-informatica',
      teacher: 'Prof. Rossi',
      year: 1,
      semester: '1',
      cfu: 10,
      difficulty: 3.5,
      examMode: 'scritto+orale',
      examStructure: 'Scritto di 2 ore e orale facoltativo.',
      materialsFound: false,
      materialsNote: 'slide del prof. Bianchi (2024/25)',
    ),
  );
  await s.exams.save(
    Exam(
      courseId: cid,
      kind: ExamKind.midterm,
      title: 'Prima prova',
      date: DateTime(2026, 11, 12),
      time: '14:00',
      status: ExamStatus.passed,
      grade: 27,
      topics: 'Limiti e derivate',
      studyMaterials: const ['Lezioni 1-8', r'D:\Analisi\L01.pdf'],
    ),
  );
  await s.exams.save(
    Exam(courseId: cid, date: DateTime(2027, 1, 20), status: ExamStatus.booked),
  );
  await s.exams.save(
    Exam(
      courseId: cid,
      date: DateTime(2026, 7, 1),
      status: ExamStatus.passed,
      grade: 30,
      laude: true,
    ),
  );
  await s.books.insert(
    Book(
      courseId: cid,
      title: 'Analisi 1',
      required: true,
      filePath: r'D:\Libri\a.pdf',
      language: 'italiano',
    ),
  );
  await s.books.insertMaterial(
    StudyMaterial(
      courseId: cid,
      title: 'L1.pdf',
      localPath: r'D:\M\L1.pdf',
      kind: MaterialKind.lecture,
      academicYear: '2024/25',
    ),
  );
  return s;
}

Future<void> _pump(
  WidgetTester tester,
  AppServices s,
  Widget child, {
  Size size = const Size(400, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    Provider<AppServices>.value(
      value: s,
      child: MaterialApp(home: child),
    ),
  );
  // Lascia completare le query SQLite (I/O reale).
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
}

void main() {
  testWidgets('Esami: tab, prove in itinere e medie (stretto)', (tester) async {
    final s = (await tester.runAsync(_seed))!;
    await _pump(tester, s, const ExamsScreen(), size: const Size(400, 3000));
    expect(find.text('Da sostenere'), findsWidgets);
    expect(find.text('Prenotato'), findsWidgets);

    await tester.tap(find.text('Sostenuti'));
    await tester.pumpAndSettle();
    expect(find.text('Prima prova'), findsOneWidget);
    expect(find.textContaining('Media prove in itinere'), findsOneWidget);
    // «Esami» / «Itinere/esoneri» senza «Tutti», accanto il filtro a icona
    // degli esiti
    expect(find.text('Itinere/esoneri'), findsOneWidget);
    expect(find.text('Tutti'), findsNothing);
    await tester.tap(find.byKey(const Key('outcome-filter')));
    await tester.pumpAndSettle();
    expect(find.text('Superati'), findsWidgets);
    expect(find.text('Non superati'), findsWidgets);
    expect(find.text('In attesa'), findsWidgets);
    // solo «Non superati»: la prova in itinere superata sparisce
    await tester.tap(find.byKey(const ValueKey('outcome-failed')).first);
    await tester.pumpAndSettle();
    expect(find.text('Prima prova'), findsNothing);
    // tolto di nuovo: si vede tutto
    await tester.tap(find.byKey(const ValueKey('outcome-failed')).first);
    await tester.pumpAndSettle();
    expect(find.text('Prima prova'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Medie'));
    await tester.pumpAndSettle();
    expect(find.text('Media ponderata (CFU)'), findsWidgets);
    // niente più dati di riferimento esterni né formula della base di laurea
    expect(find.textContaining('Fonte: https://www.polito.it'), findsNothing);
    expect(find.textContaining('Base di laurea ='), findsNothing);
    await tester.runAsync(() => s.database.close());
  });

  testWidgets("Esami: stato dall'icona, dettaglio modificabile sul posto", (
    tester,
  ) async {
    final s = (await tester.runAsync(_seed))!;
    await _pump(tester, s, const ExamsScreen(), size: const Size(400, 1600));
    // niente card delle sessioni d'esame
    expect(find.text("Sessioni d'esame"), findsNothing);
    expect(find.text('Calendario delle sessioni'), findsNothing);
    final booked = (await tester.runAsync(s.exams.all))!
        .singleWhere((e) => e.status == ExamStatus.booked);
    await tester.tap(find.byKey(ValueKey('exam-status-${booked.id}')));
    await tester.pumpAndSettle();
    // due sole scelte
    expect(find.byKey(const ValueKey('status-taken')), findsOneWidget);
    expect(find.byKey(const ValueKey('status-planned')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('status-taken')));
    await tester.pumpAndSettle();
    // «Sostenuto» chiede subito l'esito: in attesa, «Non superato» o il voto
    expect(find.text('Esito'), findsOneWidget);
    expect(find.text('In attesa dell\'esito'), findsOneWidget);
    await tester.tap(find.byKey(const Key('grade-save')));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    final after = (await tester.runAsync(() => s.exams.byId(booked.id!)))!;
    expect(after.status, ExamStatus.taken);

    // dettaglio: niente «Modifica», argomenti modificabili toccandoli
    final midterm = (await tester.runAsync(s.exams.all))!
        .singleWhere((e) => e.kind == ExamKind.midterm);
    await _pump(
      tester,
      s,
      Scaffold(body: ExamDetailView(examId: midterm.id!)),
      size: const Size(420, 1600),
    );
    expect(find.text('Modifica'), findsNothing);
    await tester.tap(find.byKey(const Key('detail-topics')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('detail-topics-field')),
      'Integrali',
    );
    await tester.tap(find.byTooltip('Fatto'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    final edited = (await tester.runAsync(() => s.exams.byId(midterm.id!)))!;
    expect(edited.topics, 'Integrali');
    await tester.runAsync(() => s.database.close());
  });

  testWidgets(
    'Esami: nel dettaglio lo stato compare una volta sola (il voto resta) e si '
    'cambia toccandolo',
    (tester) async {
      final s = (await tester.runAsync(_seed))!;
      final booked = (await tester.runAsync(s.exams.all))!
          .singleWhere((e) => e.status == ExamStatus.booked);
      await _pump(
        tester,
        s,
        Scaffold(body: ExamDetailView(examId: booked.id!)),
        size: const Size(420, 1600),
      );
      // senza voto: niente cerchio che ripete l'icona dell'etichetta
      expect(find.text('Prenotato'), findsOneWidget);
      expect(find.byIcon(examStatusIcon(ExamStatus.booked)), findsOneWidget);
      expect(find.byKey(const Key('detail-status')), findsNothing);
      await tester.tap(find.text('Prenotato'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('status-taken')), findsOneWidget);
      expect(find.byKey(const ValueKey('status-planned')), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      // superato con il voto: il cerchio con il voto resta in alto
      final passed = (await tester.runAsync(s.exams.all))!.singleWhere(
        (e) => e.kind == ExamKind.finalExam && e.status == ExamStatus.passed,
      );
      await _pump(
        tester,
        s,
        Scaffold(body: ExamDetailView(examId: passed.id!)),
        size: const Size(420, 1600),
      );
      expect(find.byKey(const Key('detail-status')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('detail-status')),
          matching: find.text('30L'),
        ),
        findsOneWidget,
      );
      await tester.runAsync(() => s.database.close());
    },
  );

  testWidgets('Esami: dopo il voto si torna a «Prenotato» (voto tolto con '
      'conferma)', (tester) async {
    final s = (await tester.runAsync(_seed))!;
    await _pump(tester, s, const ExamsScreen(), size: const Size(400, 3000));
    await tester.tap(find.text('Sostenuti'));
    await tester.pumpAndSettle();
    final final30 = (await tester.runAsync(s.exams.all))!
        .singleWhere((e) => e.laude);
    await tester.tap(find.byKey(ValueKey('exam-status-${final30.id}')));
    await tester.pumpAndSettle();
    // due sole scelte: cambiare esito oppure tornare a «Prenotato»
    expect(find.byKey(const ValueKey('status-taken')), findsOneWidget);
    expect(find.byKey(const ValueKey('status-booked')), findsOneWidget);
    expect(
      find.byType(ListTile).evaluate().where((e) {
        final k = e.widget.key;
        return k is ValueKey<String> && k.value.startsWith('status-');
      }),
      hasLength(2),
    );
    expect(find.text('Cambia esito'), findsOneWidget);

    // «Prenotato» chiede conferma: «Annulla» lascia il voto
    await tester.tap(find.byKey(const ValueKey('status-booked')));
    await tester.pumpAndSettle();
    expect(find.text('Togliere il voto?'), findsOneWidget);
    expect(
      find.textContaining('Il voto 30 e lode verrà tolto'),
      findsOneWidget,
    );
    await tester.tap(find.text('Annulla'));
    await tester.pumpAndSettle();
    Exam? now = await tester.runAsync<Exam?>(() => s.exams.byId(final30.id!));
    expect(now!.status, ExamStatus.passed);
    expect(now.grade, 30);

    // con «Conferma» il voto sparisce e la prova torna prenotata
    await tester.tap(find.byKey(ValueKey('exam-status-${final30.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('status-booked')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Conferma'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    now = await tester.runAsync<Exam?>(() => s.exams.byId(final30.id!));
    expect(now!.status, ExamStatus.booked);
    expect(now.grade, isNull);
    expect(now.laude, isFalse);

    // «Cambia esito» riapre il menù del voto con il voto attuale
    final other = (await tester.runAsync(s.exams.all))!
        .singleWhere((e) => e.kind == ExamKind.midterm);
    await tester.tap(find.byKey(ValueKey('exam-status-${other.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('status-taken')));
    await tester.pumpAndSettle();
    expect(find.text('Esito'), findsOneWidget);
    expect(find.byKey(const Key('grade-points')), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('grade-points')))
          .controller!
          .text,
      '27',
    );
    await tester.runAsync(() => s.database.close());
  });

  testWidgets('Sostenuti: l\'alone della card segue lo stato, non l\'ateneo', (
    tester,
  ) async {
    final s = (await tester.runAsync(_seed))!;
    // un altro insegnamento con una prova non superata
    final other = (await tester.runAsync(
      () => s.courses.save(
        const Course(
          name: 'Fisica I',
          universityId: 'polito',
          degreeId: 'polito:ing-informatica',
          year: 1,
          semester: '1',
          cfu: 6,
        ),
      ),
    ))!;
    await tester.runAsync(
      () => s.exams.save(
        Exam(
          courseId: other,
          date: DateTime(2026, 6, 20),
          status: ExamStatus.failed,
        ),
      ),
    );
    await _pump(tester, s, const ExamsScreen(), size: const Size(400, 3000));
    await tester.tap(find.text('Sostenuti'));
    await tester.pumpAndSettle();
    final borders = {
      for (final g in tester.widgetList<GlassCard>(find.byType(GlassCard)))
        if (g.shape case final RoundedRectangleBorder r) r.side.color,
    };
    // università blu: l'alone non è più del suo colore; verde per il
    // superato e rosso per il non superato
    expect(
      borders,
      containsAll([
        const Color(0xFF2E7D32).withValues(alpha: 0.4),
        const Color(0xFFC62828).withValues(alpha: 0.4),
      ]),
    );
    expect(
      borders,
      isNot(contains(const Color(0xFF1565C0).withValues(alpha: 0.4))),
    );
    await tester.runAsync(() => s.database.close());
  });

  testWidgets('Esami: argomenti e materiali riempiti dal database', (
    tester,
  ) async {
    final s = (await tester.runAsync(_seed))!;
    final courseId = (await tester.runAsync(s.courses.all))!.first.id!;
    // esame finale come lo crea il catalogo (catalogToDataPack)
    final id = (await tester.runAsync(
      () => s.exams.save(
        Exam(
          courseId: courseId,
          externalId: 'polito:exam:01rkcpl',
          topics:
              '• Limiti: Limiti di funzioni, Successioni\n'
              '• Derivate\n'
              '• Integrali: Integrale di Riemann',
          studyMaterials: const [
            'Bramanti, Pagani, Salsa — Analisi Matematica 1 (Zanichelli, 2014)',
            'Esercizi di Analisi',
          ],
        ),
      ),
    ))!;
    await _pump(
      tester,
      s,
      Scaffold(body: ExamDetailView(examId: id)),
      size: const Size(420, 1600),
    );
    expect(find.text('Argomenti'), findsOneWidget);
    expect(find.textContaining('• Limiti: Limiti di funzioni'), findsOneWidget);
    expect(find.textContaining('• Derivate'), findsOneWidget);
    expect(find.text('Tocca per aggiungere gli argomenti.'), findsNothing);
    expect(find.text('Materiali da studiare'), findsOneWidget);
    expect(
      find.text(
        'Bramanti, Pagani, Salsa — Analisi Matematica 1 (Zanichelli, 2014)',
      ),
      findsOneWidget,
    );
    expect(find.text('Esercizi di Analisi'), findsOneWidget);
    expect(find.text('Tocca per aggiungere i materiali.'), findsNothing);
    // gli argomenti importati si modificano come quelli scritti a mano
    await tester.tap(find.byKey(const Key('detail-topics')));
    await tester.pump();
    final field = tester.widget<TextField>(
      find.byKey(const Key('detail-topics-field')),
    );
    expect(field.controller!.text, startsWith('• Limiti'));
    await tester.runAsync(() => s.database.close());
  });

  testWidgets('Esami: layout largo con dettaglio', (tester) async {
    final s = (await tester.runAsync(_seed))!;
    await _pump(tester, s, const ExamsScreen(), size: const Size(1400, 900));
    expect(find.textContaining('Seleziona un esame'), findsOneWidget);
    await tester.tap(find.text('Analisi matematica I').first);
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(find.text('Materiali da studiare'), findsOneWidget);

    await tester.tap(find.text('Nuova prova'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Prova in itinere o Esonero').last);
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(find.text('Nuova prova in itinere o esonero'), findsOneWidget);
    expect(find.text('Corso *'), findsOneWidget);
    await tester.pumpAndSettle();
    // Salvataggio senza corso: errore di validazione (il «Salva» è in fondo).
    await tester.scrollUntilVisible(
      find.text('Salva'),
      400,
      scrollable: find
          .descendant(
            of: find.byType(ExamFormPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Salva').first);
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Scegli il corso'),
      -400,
      scrollable: find
          .descendant(
            of: find.byType(ExamFormPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('Scegli il corso'), findsOneWidget);
    await tester.runAsync(() => s.database.close());
  });

  // Scatto su Windows (05/12/2026): andando su «Medie» il corpo passava da
  // Row(schede, dettaglio) alle sole schede e tutto il TabBarView si
  // ricostruiva da capo, con la larghezza che saltava alla fine
  // dell'animazione. Ora le schede restano le stesse e il pannello scorre via.
  testWidgets('Esami largo: verso «Medie» le schede restano e il dettaglio '
      'scorre via', (tester) async {
    final s = (await tester.runAsync(_seed))!;
    await _pump(tester, s, const ExamsScreen(), size: const Size(1400, 900));
    final view = tester.element(find.byType(TabBarView));
    final pending = tester.state(find.byType(PageView));
    Future<void> goTo(String tab) async {
      await tester.tap(find.widgetWithText(Tab, tab));
      await tester.pumpAndSettle();
    }

    // a metà del salto «Da sostenere» → «Medie» (due schede, una sola
    // pagina di scorrimento) il pannello si è già spostato con la scheda
    final hint = find.textContaining('Seleziona un esame');
    final start = tester.getTopLeft(hint).dx;
    await tester.tap(find.widgetWithText(Tab, 'Medie'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getTopLeft(hint).dx, lessThan(start - 200));
    // il pannello traslato non si disegna fuori dall'area delle schede
    // (06/12/2026: il suo testo finiva sopra la barra delle sezioni)
    final clip = find.ancestor(
      of: hint,
      matching: find.ancestor(
        of: find.byType(TabBarView),
        matching: find.byType(ClipRect),
      ),
    );
    expect(clip, findsWidgets);
    expect(tester.getRect(clip.first), tester.getRect(find.byType(TabBarView)));
    // passaggio interrotto da un altro tocco («Sostenuti», scheda vicina):
    // il pannello resta attaccato alla pagina di «Sostenuti» mentre scorre
    await tester.tap(find.widgetWithText(Tab, 'Sostenuti'));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      final page = find.byType(TakenExamsTab);
      if (page.evaluate().isEmpty) continue;
      final pageLeft = tester.getTopLeft(page).dx;
      expect(
        tester.getTopLeft(hint).dx - start,
        moreOrLessEquals(pageLeft, epsilon: 2),
        reason: 'fotogramma $i',
      );
    }
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(hint).dx, start);
    await tester.tap(find.widgetWithText(Tab, 'Medie'));
    await tester.pumpAndSettle();
    expect(identical(tester.element(find.byType(TabBarView)), view), isTrue);
    expect(identical(tester.state(find.byType(PageView)), pending), isTrue);
    // pannello nascosto (fuori scena) e quindi non toccabile
    expect(find.textContaining('Seleziona un esame'), findsNothing);
    // salto all'indietro «Medie» → «Da sostenere»: il TabBarView mette
    // «Medie» al secondo posto; il pannello resta attaccato alla pagina di
    // «Da sostenere» che entra (06/12/2026: restava fermo, striscia vuota)
    await tester.tap(find.widgetWithText(Tab, 'Da sostenere'));
    await tester.pump();
    var checked = 0;
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 30));
      final page = find.byType(PendingExamsTab);
      if (page.evaluate().isEmpty || hint.evaluate().isEmpty) continue;
      expect(
        tester.getTopLeft(hint).dx - start,
        moreOrLessEquals(tester.getTopLeft(page).dx, epsilon: 2),
        reason: 'all\'indietro, fotogramma $i',
      );
      checked++;
    }
    expect(checked, greaterThan(3));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(hint).dx, start);
    await goTo('Medie');
    await goTo('Sostenuti');
    expect(find.textContaining('Seleziona un esame'), findsOneWidget);
    await goTo('Da sostenere');
    expect(identical(tester.element(find.byType(TabBarView)), view), isTrue);
    expect(find.textContaining('Seleziona un esame'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.runAsync(() => s.database.close());
  });

  // Scimmia del 05/12/2026: in Esami a finestra larga, finestra ridotta a
  // 360×640 → asserzione della semantica (identical(childRenderObject,
  // parentRenderObject)) nel passaggio fra le due disposizioni.
  testWidgets('Esami: da largo a stretto e ritorno, in ogni scheda e a metà '
      'passaggio, con la semantica attiva', (tester) async {
    final semantics = tester.ensureSemantics();
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    final s = (await tester.runAsync(_seed))!;
    await _pump(tester, s, const ExamsScreen(), size: const Size(1400, 900));
    await tester.tap(find.text('Analisi matematica I').first);
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    for (final tab in ['Medie', 'Sostenuti', 'Da sostenere', 'Medie']) {
      await tester.tap(find.widgetWithText(Tab, tab));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      // a metà passaggio: stretto, poi di nuovo largo
      tester.view.physicalSize = const Size(360, 640);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      tester.view.physicalSize = const Size(1400, 900);
      await tester.pump();
      await settle();
      expect(tester.takeException(), isNull, reason: tab);
      // a passaggio finito
      tester.view.physicalSize = const Size(360, 640);
      await settle();
      expect(tester.takeException(), isNull, reason: '$tab stretto');
      tester.view.physicalSize = const Size(1400, 900);
      await settle();
      expect(tester.takeException(), isNull, reason: '$tab largo');
    }
    semantics.dispose();
    await tester.runAsync(() => s.database.close());
  });

  // Revisione del 05/12/2026: su «Medie» il pannello del dettaglio è
  // nascosto ma resta montato; con Tab il fuoco non deve finirci dentro.
  testWidgets('Esami largo: su «Medie» Tab non entra nel dettaglio nascosto', (
    tester,
  ) async {
    final s = (await tester.runAsync(_seed))!;
    await _pump(tester, s, const ExamsScreen(), size: const Size(1400, 900));
    await tester.tap(find.text('Analisi matematica I').first);
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(find.byType(ExamDetailView), findsOneWidget);
    await tester.tap(find.widgetWithText(Tab, 'Medie'));
    await tester.pumpAndSettle();
    final detail = find.byType(ExamDetailView, skipOffstage: false);
    expect(detail, findsOneWidget);
    for (var i = 0; i < 40; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus?.context;
      if (focused == null) continue;
      var inside = false;
      focused.visitAncestorElements((e) {
        if (e.widget is ExamDetailView) inside = true;
        return !inside;
      });
      expect(inside, isFalse, reason: 'Tab n. ${i + 1}');
    }
    expect(tester.takeException(), isNull);
    await tester.runAsync(() => s.database.close());
  });

  testWidgets('Esami e corsi: database vuoto', (tester) async {
    final s = (await tester.runAsync(() => _seed(empty: true)))!;
    await _pump(tester, s, const ExamsScreen());
    expect(find.textContaining('Nessun corso presente'), findsOneWidget);
    await _pump(tester, s, const CoursesScreen());
    expect(
      find.textContaining('Nessun insegnamento in questo anno'),
      findsOneWidget,
    );
    await tester.runAsync(() => s.database.close());
  });

  testWidgets('Corsi: nel dettaglio ogni campo si modifica sul posto (come '
      'negli esami), restano «Modifica» ed «Elimina»', (tester) async {
    final s = (await tester.runAsync(_seed))!;
    final id = (await tester.runAsync(s.courses.all))!.single.id!;
    await _pump(
      tester,
      s,
      CourseDetailScreen(courseId: id),
      size: const Size(420, 2400),
    );
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    Future<Course> saved() async =>
        (await tester.runAsync(() => s.courses.byId(id)))!;

    // azioni di prima ancora lì
    expect(find.byTooltip('Modifica'), findsOneWidget);
    expect(find.byTooltip('Elimina'), findsOneWidget);
    expect(find.byKey(const Key('course-detail-name')), findsOneWidget);

    // docente
    await tester.tap(find.byKey(const Key('course-edit-teacher')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('course-field-text')),
      'Prof. Verdi',
    );
    await tester.tap(find.text('Salva'));
    await settle();
    var c = await saved();
    expect(c.teacher, 'Prof. Verdi');
    // dato del catalogo cambiato: l'aggiornamento del database non lo
    // sovrascrive (come dal modulo)
    expect(c.userEdited, isTrue);
    expect(find.text('Prof. Verdi'), findsOneWidget);

    // CFU fuori misura: errore, niente salvataggio; poi un valore valido
    await tester.tap(find.byKey(const Key('course-edit-cfu')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('course-field-text')), '99');
    await tester.tap(find.text('Salva'));
    await tester.pump();
    expect(find.text('Valore tra 0 e 60'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('course-field-text')), '12');
    await tester.tap(find.text('Salva'));
    await settle();
    expect((await saved()).cfu, 12);

    // anno e periodo
    await tester.tap(find.byKey(const Key('course-edit-yearPeriod')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('course-field-year')), '2');
    await tester.tap(find.byKey(const Key('course-field-semester')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Annuale').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Salva'));
    await settle();
    c = await saved();
    expect(c.year, 2);
    expect(c.semester, 'annuale');

    // modalità d'esame
    await tester.tap(find.byKey(const Key('course-edit-examMode')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Orale'));
    await settle();
    expect((await saved()).examMode, 'orale');

    // difficoltà tolta
    await tester.tap(find.byKey(const Key('course-edit-difficulty')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Non indicata'));
    await tester.pump();
    await tester.tap(find.text('Salva'));
    await settle();
    expect((await saved()).difficulty, isNull);

    // descrizione; «Annulla» non cambia niente
    await tester.tap(find.byKey(const Key('course-edit-description')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('course-field-text')),
      'Limiti, derivate, integrali',
    );
    await tester.tap(find.text('Annulla'));
    await settle();
    expect((await saved()).description, isNull);
    await tester.tap(find.byKey(const Key('course-edit-description')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('course-field-text')),
      'Limiti, derivate, integrali',
    );
    await tester.tap(find.text('Salva'));
    await settle();
    c = await saved();
    expect(c.description, 'Limiti, derivate, integrali');
    // il resto com'era
    expect(c.name, 'Analisi matematica I');
    expect(c.code, '01RKCPL');
    expect(c.examStructure, 'Scritto di 2 ore e orale facoltativo.');

    // codice
    await tester.tap(find.byKey(const Key('course-edit-code')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('course-field-text')),
      '02ABCDE',
    );
    await tester.tap(find.text('Salva'));
    await settle();
    expect((await saved()).code, '02ABCDE');
    expect(find.text('02ABCDE'), findsWidgets);

    // colore: uno della tavolozza, poi di nuovo quello dell'università
    await tester.tap(find.byKey(const Key('course-edit-color')));
    await tester.pumpAndSettle();
    final swatches = find.descendant(
      of: find.byType(ColorPaletteField),
      matching: find.byType(InkWell),
    );
    await tester.tap(swatches.at(1));
    await tester.pump();
    await tester.tap(find.text('Salva'));
    await settle();
    expect((await saved()).color, kCoursePalette.first);
    await tester.tap(find.byKey(const Key('course-edit-color')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Colore dell\'università'));
    await tester.pump();
    await tester.tap(find.text('Salva'));
    await settle();
    expect((await saved()).color, isNull);

    // archivia, poi di nuovo negli elenchi («In corso», come il modulo)
    await tester.tap(find.byKey(const Key('course-edit-archive')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('course-field-archive')));
    await tester.pump();
    await tester.tap(find.text('Salva'));
    await settle();
    expect((await saved()).status, CourseStatus.archived);
    await tester.tap(find.byKey(const Key('course-edit-archive')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('course-field-archive')));
    await tester.pump();
    await tester.tap(find.text('Salva'));
    await settle();
    expect((await saved()).status, CourseStatus.active);

    // senza versione inglese nel catalogo: niente riga della lingua
    expect(find.byKey(const Key('course-edit-language')), findsNothing);
    await tester.runAsync(() => s.database.close());
  });

  testWidgets('Corsi: cambio di lingua come dal modulo (codice e docente '
      'della versione scelta non segnano l\'insegnamento come modificato; '
      'appunti e libri seguono)', (tester) async {
    final s = (await tester.runAsync(_seed))!;
    final old = (await tester.runAsync(s.courses.all))!.single;
    expect(old.userEdited, isFalse);
    var after = 0;
    late BuildContext ctx;
    await _pump(
      tester,
      s,
      Scaffold(
        body: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    final applied = old.copyWith(
      name: 'Mathematical analysis I',
      code: '01RKCOV',
      teacher: 'Prof. Smith',
    );
    final next = Course.fromMap(applied.toMap()..['exam_language'] = 'en');
    final ok = (await tester.runAsync(
      () => saveCourseEdit(
        ctx,
        old,
        next,
        base: applied,
        after: (_) async => after++,
      ),
    ))!;
    expect(ok, isTrue);
    expect(after, 1);
    final c = (await tester.runAsync(() => s.courses.byId(old.id!)))!;
    expect(c.name, 'Mathematical analysis I');
    expect(c.code, '01RKCOV');
    expect(c.examLanguage, 'en');
    expect(c.userEdited, isFalse);
    await tester.runAsync(() => s.database.close());
  });

  testWidgets('Corsi: lista e dettaglio', (tester) async {
    final s = (await tester.runAsync(_seed))!;
    await _pump(tester, s, const CoursesScreen(), size: const Size(1400, 1000));
    // si apre con il solo filtro «In corso»: l'insegnamento superato non c'è
    expect(find.text('Analisi matematica I'), findsNothing);
    // nessun filtro scelto = tutti gli insegnamenti
    await tester.tap(find.widgetWithText(FilterChip, 'In corso'));
    await tester.pumpAndSettle();
    expect(find.text('Politecnico di Torino'), findsOneWidget);
    expect(find.text('Analisi matematica I'), findsOneWidget);

    final id = (await tester.runAsync(s.courses.all))!.single.id!;
    await _pump(
      tester,
      s,
      CourseDetailScreen(courseId: id),
      size: const Size(420, 2400),
    );
    expect(find.text('Informazioni'), findsOneWidget);
    expect(find.textContaining('Materiale alternativo'), findsOneWidget);
    expect(find.text('Obbligatorio'), findsOneWidget);
    // niente sigla dell'ateneo accanto al nome
    expect(find.text('PoliTo'), findsNothing);

    // modulo: università e corso di laurea solo da leggere, niente stima
    // delle ore di studio né «Perché e per chi»
    final course = (await tester.runAsync(s.courses.all))!.single;
    await _pump(
      tester,
      s,
      CourseFormPage(course: course),
      size: const Size(420, 3000),
    );
    // «Esame e carico di studio» è già aperto (modalità d'esame indicata)
    expect(find.byKey(const Key('course-university')), findsOneWidget);
    expect(find.text('Politecnico di Torino'), findsOneWidget);
    expect(find.byKey(const Key('course-degree')), findsOneWidget);
    expect(find.text('Orale/Scritto (facoltativo)'), findsOneWidget);
    expect(find.text('Orale (facoltativo)'), findsNothing);
    expect(find.text('Perché e per chi'), findsNothing);
    expect(find.text('Ore di studio a casa'), findsNothing);
    expect(find.textContaining('27/30'), findsNothing);
    await tester.runAsync(() => s.database.close());
  });
}
