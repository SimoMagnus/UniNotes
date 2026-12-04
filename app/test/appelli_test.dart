import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/database/schema.dart';
import 'package:university_notes/core/reminders/agenda.dart';
import 'package:university_notes/core/reminders/notification_plan.dart';
import 'package:university_notes/core/reminders/notification_prefs.dart';
import 'package:university_notes/core/reminders/reminders_service.dart';
import 'package:university_notes/core/reminders/system_calendar.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/services/datapack_importer.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/features/courses/course_detail_screen.dart';
import 'package:university_notes/features/exams/exam_detail.dart';
import 'package:university_notes/models/appello.dart';
import 'package:university_notes/models/calendar_entry.dart';
import 'package:university_notes/models/exam.dart';

import 'support/fake_reminders.dart';

/// Date degli appelli modificabili (06/11/2026): cambiare data e ora di un
/// appello, aggiungerne, toglierne con «Annulla», ripristinare la data
/// ufficiale; le modifiche restano dopo «Aggiorna database», la data
/// ufficiale cambiata dopo si propone con una nota; promemoria, calendario e
/// countdown usano la data modificata; migrazione allo schema v14.

const _source = 'catalogo:polito';
const _course = 'polito:course:A';

typedef _Appello = ({String day, String? time, String title});

String _ext(_Appello a) =>
    'polito:appello:A:${a.day}${a.time == null ? '' : '-${a.time!.replaceAll(':', '')}'}';

/// Data pack come quello del catalogo: un insegnamento con esame finale,
/// una prova in itinere e gli appelli [appelli] (la data fa parte dell'id).
Map<String, Object?> _pack({
  List<_Appello> appelli = const [
    (day: '2099-01-15', time: '09:00', title: 'Appello invernale'),
    (day: '2099-02-10', time: null, title: 'Appello di febbraio'),
  ],
  String midtermDate = '2099-01-08',
  String? midtermTime = '10:00',
}) => {
  'format': 'university-manager-datapack',
  'version': 1,
  'generatedAt': '2026-11-06T10:00:00',
  'source': _source,
  'replaceEventsOfSameSource': true,
  'universities': [
    {'id': 'polito', 'name': 'Politecnico di Torino', 'shortName': 'PoliTo'},
  ],
  'courses': [
    {
      'externalId': _course,
      'universityId': 'polito',
      'name': 'Analisi I',
      'cfu': 10,
    },
  ],
  'exams': [
    {
      'externalId': 'polito:final:A',
      'courseExternalId': _course,
      'kind': 'final',
      'source': _source,
    },
    {
      'externalId': 'polito:midterm:A:1',
      'courseExternalId': _course,
      'kind': 'midterm',
      'title': 'Prima prova',
      'date': midtermDate,
      'time': midtermTime,
      'source': _source,
    },
  ],
  'events': [
    for (final a in appelli)
      {
        'externalId': _ext(a),
        'type': 'exam_window',
        'courseExternalId': _course,
        'universityId': 'polito',
        'title': '${a.title} · Analisi I',
        'start': '${a.day}T${a.time ?? '00:00'}:00',
        'end': a.time == null
            ? '${DateTime.parse(a.day).add(const Duration(days: 1)).toIso8601String().substring(0, 10)}T00:00:00'
            : null,
        'allDay': a.time == null,
        'source': _source,
      },
  ],
};

Future<AppServices> _services({
  RemindersService Function(AppServices)? r,
}) async {
  final db = await AppDatabase.openInMemory();
  for (final t in ['courses', 'exams', 'modules', 'topics', 'events']) {
    await db.db.delete(t);
  }
  return AppServices(db, reminders: r);
}

Future<void> _import(AppServices s, Map<String, Object?> pack) =>
    DataPackImporter(s.database).importMap(pack, exclusionPatterns: const []);

Future<int> _courseId(AppServices s) async =>
    (await s.database.db.query(
          'courses',
          where: 'external_id = ?',
          whereArgs: [_course],
        )).first['id']
        as int;

Future<Exam> _exam(AppServices s, String ext) async => Exam.fromMap(
  (await s.database.db.query(
    'exams',
    where: 'external_id = ?',
    whereArgs: [ext],
  )).first,
);

void main() {
  setUpAll(() async {
    Intl.defaultLocale = 'it_IT';
    await initializeDateFormatting('it_IT');
  });

  group('modifiche e aggiornamento del database', () {
    late AppServices s;
    late int course;
    setUp(() async {
      s = await _services();
      await _import(s, _pack());
      course = await _courseId(s);
    });
    tearDown(() => s.database.close());

    Future<List<Appello>> appelli() => s.calendar.appelliOf(course);

    test('gli appelli del catalogo sono ufficiali e non modificati', () async {
      final list = await appelli();
      expect(list, hasLength(2));
      expect(list.first.title, 'Appello invernale');
      expect(list.first.day, DateTime(2099, 1, 15));
      expect(list.first.time, '09:00');
      expect(list.first.official, isTrue);
      expect(list.first.edited, isFalse);
      expect(list.last.time, isNull, reason: 'tutto il giorno');
    });

    test(
      'cambia data e ora: data ufficiale accanto, l\'esame fissato '
      'all\'appello la segue, il calendario dell\'app mostra la nuova',
      () async {
        final fin = await _exam(s, 'polito:final:A');
        await s.exams.update(
          fin.copyWith(date: DateTime(2099, 1, 15), time: '09:00'),
        );
        final a = (await appelli()).first;
        await s.calendar.moveAppello(a, DateTime(2099, 1, 16), '10:30');

        final moved = (await appelli()).first;
        expect(moved.day, DateTime(2099, 1, 16));
        expect(moved.time, '10:30');
        expect(moved.edited, isTrue);
        expect(moved.officialDay, DateTime(2099, 1, 15));
        expect(moved.officialTime, '09:00');

        final e = await _exam(s, 'polito:final:A');
        expect(e.date, DateTime(2099, 1, 16));
        expect(e.time, '10:30');
        expect(e.id, fin.id, reason: 'stessa prova: niente doppioni');

        final windows = [
          for (final x in await s.calendar.entriesBetween(
            DateTime(2099, 1, 1),
            DateTime(2099, 3, 1),
          ))
            if (x.kind == CalendarEntryKind.examWindow) x.start,
        ];
        expect(windows, contains(DateTime(2099, 1, 16, 10, 30)));
        expect(windows, isNot(contains(DateTime(2099, 1, 15, 9))));
        // «Prossimo appello» e statistiche leggono gli stessi eventi
        final next = (await s.calendar.eventsOfType(EventType.examWindow))
            .first;
        expect(next.start, DateTime(2099, 1, 16, 10, 30));
      },
    );

    test('«Aggiorna database» con lo stesso pack non riscrive la data dello '
        'studente e non crea doppioni', () async {
      await s.calendar.moveAppello(
        (await appelli()).first,
        DateTime(2099, 1, 16),
        '10:30',
      );
      await _import(s, _pack());
      final list = await appelli();
      expect(list, hasLength(2));
      expect(list.first.day, DateTime(2099, 1, 16));
      expect(list.first.time, '10:30');
      expect(list.first.officialChanged, isFalse);
    });

    test(
      'data ufficiale cambiata dopo la modifica: resta quella dello '
      'studente, con la nota; «Usa questa» la adotta e l\'esame la segue',
      () async {
        final fin = await _exam(s, 'polito:final:A');
        await s.calendar.moveAppello(
          (await appelli()).first,
          DateTime(2099, 1, 16),
          '10:30',
        );
        await s.exams.update(
          fin.copyWith(date: DateTime(2099, 1, 16), time: '10:30'),
        );
        // l'ateneo sposta l'appello al 17 (nel catalogo cambia anche l'id)
        await _import(
          s,
          _pack(
            appelli: const [
              (day: '2099-01-17', time: '09:00', title: 'Appello invernale'),
              (day: '2099-02-10', time: null, title: 'Appello di febbraio'),
            ],
          ),
        );
        var list = await appelli();
        expect(list, hasLength(2), reason: 'niente doppione dell\'appello');
        final a = list.first;
        expect(a.day, DateTime(2099, 1, 16));
        expect(a.time, '10:30');
        expect(a.officialDay, DateTime(2099, 1, 17));
        expect(a.officialTime, '09:00');
        expect(a.officialChanged, isTrue);

        await s.calendar.restoreOfficialAppello(a);
        list = await appelli();
        expect(list.first.day, DateTime(2099, 1, 17));
        expect(list.first.time, '09:00');
        expect(list.first.edited, isFalse);
        expect(list.first.officialChanged, isFalse);
        final e = await _exam(s, 'polito:final:A');
        expect(e.date, DateTime(2099, 1, 17));
        expect(e.time, '09:00');
      },
    );

    test('«Tieni la mia» chiude la nota, la data resta', () async {
      await s.calendar.moveAppello(
        (await appelli()).first,
        DateTime(2099, 1, 16),
        '10:30',
      );
      await _import(
        s,
        _pack(
          appelli: const [
            (day: '2099-01-17', time: '09:00', title: 'Appello invernale'),
          ],
        ),
      );
      final a = (await appelli()).single;
      expect(a.officialChanged, isTrue);
      await s.calendar.keepOwnAppello(a);
      final b = (await appelli()).single;
      expect(b.officialChanged, isFalse);
      expect(b.day, DateTime(2099, 1, 16));
      expect(b.edited, isTrue);
    });

    test('appello non modificato: segue il database (vecchio tolto, nuovo '
        'aggiunto)', () async {
      await _import(
        s,
        _pack(
          appelli: const [
            (day: '2099-01-17', time: '09:00', title: 'Appello invernale'),
          ],
        ),
      );
      final a = (await appelli()).single;
      expect(a.day, DateTime(2099, 1, 17));
      expect(a.edited, isFalse);
      expect(a.officialChanged, isFalse);
    });

    test('appello spostato che il database non ha più: resta come appello '
        'dello studente', () async {
      await s.calendar.moveAppello(
        (await appelli()).first,
        DateTime(2099, 1, 16),
        '10:30',
      );
      await _import(s, _pack(appelli: const []));
      final a = (await appelli()).single;
      expect(a.day, DateTime(2099, 1, 16));
      expect(a.added, isTrue);
      // e un altro aggiornamento non lo tocca
      await _import(s, _pack(appelli: const []));
      expect(await appelli(), hasLength(1));
    });

    test('rimuovi un appello del database: nascosto anche dopo '
        '«Aggiorna database»; «Annulla» e «Ripristina» lo rimettono', () async {
      final a = (await appelli()).first;
      final undo = await s.calendar.removeAppello(a);
      expect(await appelli(), hasLength(1));
      expect(await s.calendar.hiddenAppelliCount(course), 1);
      final windows = await s.calendar.eventsOfType(EventType.examWindow);
      expect(windows.map((w) => w.id), isNot(contains(a.id)));

      await _import(s, _pack());
      expect(await appelli(), hasLength(1), reason: 'non ricompare');

      await undo();
      expect(await appelli(), hasLength(2));

      await s.calendar.removeAppello((await appelli()).first);
      expect(await s.calendar.unhideAppelli(course), 1);
      expect(await appelli(), hasLength(2));
    });

    test('aggiungi un appello: resta dopo «Aggiorna database»; rimosso e '
        '«Annulla»', () async {
      final id = await s.calendar.addAppello(
        course,
        DateTime(2099, 3, 3),
        '14:00',
      );
      await _import(s, _pack());
      var list = await appelli();
      expect(list, hasLength(3));
      final added = list.firstWhere((a) => a.id == id);
      expect(added.added, isTrue);
      expect(added.title, 'Appello');
      expect(added.start, DateTime(2099, 3, 3, 14));

      final undo = await s.calendar.removeAppello(added);
      expect(await appelli(), hasLength(2));
      await undo();
      list = await appelli();
      expect(list, hasLength(3));
      expect(list.last.start, DateTime(2099, 3, 3, 14));
      expect(list.last.added, isTrue);
    });

    test('prova in itinere: data cambiata dallo studente resta dopo '
        'l\'aggiornamento; la data ufficiale cambiata si segnala; «Ripristina» '
        'la rimette', () async {
      var m = await _exam(s, 'polito:midterm:A:1');
      expect(await s.exams.officialWhen(m.id!), (
        date: DateTime(2099, 1, 8),
        time: '10:00',
        changed: false,
      ));
      await s.exams.update(m.copyWith(date: DateTime(2099, 1, 9)));
      await _import(s, _pack());
      m = await _exam(s, 'polito:midterm:A:1');
      expect(
        m.date,
        DateTime(2099, 1, 9),
        reason: 'resta quella dello studente',
      );

      await _import(s, _pack(midtermDate: '2099-01-12', midtermTime: '11:00'));
      m = await _exam(s, 'polito:midterm:A:1');
      expect(m.date, DateTime(2099, 1, 9));
      expect(m.time, '10:00');
      final o = (await s.exams.officialWhen(m.id!))!;
      expect(o.date, DateTime(2099, 1, 12));
      expect(o.time, '11:00');
      expect(o.changed, isTrue);

      await s.exams.useOfficialWhen(m.id!);
      m = await _exam(s, 'polito:midterm:A:1');
      expect(m.date, DateTime(2099, 1, 12));
      expect(m.time, '11:00');
      expect((await s.exams.officialWhen(m.id!))!.changed, isFalse);

      // di nuovo uguale a quella ufficiale: segue il database
      await _import(s, _pack(midtermDate: '2099-01-13', midtermTime: null));
      m = await _exam(s, 'polito:midterm:A:1');
      expect(m.date, DateTime(2099, 1, 13));
      expect(m.time, isNull, reason: 'ora ufficiale tolta');
    });

    test('prova in itinere con la data tolta dallo studente: l\'aggiornamento '
        'non la rimette', () async {
      final m = await _exam(s, 'polito:midterm:A:1');
      await s.exams.update(m.withoutDate());
      await _import(s, _pack());
      expect((await _exam(s, 'polito:midterm:A:1')).date, isNull);
    });
  });

  group('promemoria, calendario e countdown con la data modificata', () {
    late AppServices s;
    late FakeCalendarBackend backend;
    late FakeNotificationPlatform notifications;
    final now = DateTime(2099, 1, 1, 10);

    setUp(() async {
      backend = FakeCalendarBackend();
      notifications = FakeNotificationPlatform();
      s = await _services(
        r: (s) => RemindersService(
          s,
          platform: notifications,
          calendarBackend: backend,
          widgets: FakeHomeWidgets(),
          platformName: 'android',
          isRecording: () => false,
          isForeground: () => false,
        ),
      );
      await s.settings.set(NotificationKeys.consent, '1');
      await _import(s, _pack());
      final fin = await _exam(s, 'polito:final:A');
      await s.exams.update(
        fin.copyWith(
          date: DateTime(2099, 1, 15),
          time: '09:00',
          status: ExamStatus.booked,
        ),
      );
    });
    tearDown(() => s.database.close());

    Future<Appello> first() async =>
        (await s.calendar.appelliOf(await _courseId(s))).first;

    test('calendario del telefono: lo stesso evento si sposta, nessun '
        'doppione', () async {
      await s.settings.set(CalendarKeys.enabled, '1');
      await s.reminders.refresh(now: now);
      final fin = await _exam(s, 'polito:final:A');
      final key = examAgendaKey(fin.id!);
      final mine = backend.events.values.where((e) => e.key == key);
      expect(mine, hasLength(1));
      final id = backend.events.entries
          .firstWhere((e) => e.value.key == key)
          .key;

      await s.calendar.moveAppello(
        await first(),
        DateTime(2099, 1, 16),
        '10:30',
      );
      await s.reminders.refresh(now: now);
      final after = backend.events.entries.where((e) => e.value.key == key);
      expect(after, hasLength(1), reason: 'aggiornato, non ricreato');
      expect(after.single.key, id);
      expect(after.single.value.item.date, DateTime(2099, 1, 16));
      expect(after.single.value.item.time, '10:30');
    });

    test(
      'notifiche dell\'app e countdown della Home alla data nuova',
      () async {
        await s.calendar.moveAppello(
          await first(),
          DateTime(2099, 1, 16),
          '10:30',
        );
        await s.reminders.refresh(now: now);
        final fin = await _exam(s, 'polito:final:A');
        // (quelle della prova in itinere dell'8 gennaio a parte)
        final at = [
          for (final n in ofType(
            notifications.scheduled.values,
            NotificationType.exam,
          ))
            if (n.at.isAfter(DateTime(2099, 1, 10))) n.at,
        ]..sort();
        expect(at, [
          DateTime(2099, 1, 15, 10, 30),
          DateTime(2099, 1, 16, 9, 30),
        ]);
        final upcoming = await s.exams.upcoming();
        expect(
          upcoming.firstWhere((e) => e.id == fin.id).dateTime,
          DateTime(2099, 1, 16, 10, 30),
        );
        final agenda = (await s.reminders.loadAgenda(now)).agenda;
        final item = agenda.firstWhere((i) => i.key == examAgendaKey(fin.id!));
        expect(item.start, DateTime(2099, 1, 16, 10, 30));
      },
    );
  });

  group('migrazione allo schema v14', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('appelli_v14_'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('database v13: colonne nuove, data ufficiale delle prove in '
        'itinere del database, appelli visibili e modificabili', () async {
      const steps = [
        kSchemaV1,
        kMigrationV2,
        kMigrationV3,
        kMigrationV4,
        kMigrationV5,
        kMigrationV6,
        kMigrationV7,
        kMigrationV8,
        kMigrationV9,
        kMigrationV10,
        kMigrationV11,
        kMigrationV12,
        kMigrationV13,
      ];
      sqfliteFfiInit();
      final path = p.join(tmp.path, 'v13.db');
      final old = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 13,
          onCreate: (db, _) async {
            for (final step in steps) {
              for (final stmt in step) {
                await db.execute(stmt);
              }
            }
          },
        ),
      );
      final c = await old.insert('courses', {
        'external_id': _course,
        'name': 'Analisi I',
      });
      await old.insert('exams', {
        'external_id': 'polito:midterm:A:1',
        'course_id': c,
        'kind': 'midterm',
        'date': '2099-01-08',
        'time': '10:00',
      });
      await old.insert('exams', {
        'external_id': 'polito:final:A',
        'course_id': c,
        'kind': 'final',
        'date': '2099-01-15',
      });
      await old.insert('events', {
        'external_id': 'polito:appello:A:2099-01-15-0900',
        'course_id': c,
        'type': 'exam_window',
        'title': 'Appello · Analisi I',
        'start_at': '2099-01-15T09:00:00',
        'source': _source,
      });
      await old.close();

      final db = await AppDatabase.open(path: path);
      addTearDown(db.close);
      expect(await db.db.getVersion(), 14);
      final mid = (await db.db.query(
        'exams',
        where: "kind = 'midterm'",
      )).single;
      expect(mid['imported_date'], '2099-01-08');
      expect(mid['imported_time'], '10:00');
      expect(mid['official_changed'], 0);
      // l'esame finale non ha date del database: la data è dello studente
      final fin = (await db.db.query('exams', where: "kind = 'final'")).single;
      expect(fin['imported_date'], isNull);
      final ev = (await db.db.query('events')).single;
      expect(ev['hidden'], 0);
      expect(ev['official_start_at'], isNull);

      final s = AppServices(db);
      final a = (await s.calendar.appelliOf(c)).single;
      expect(a.official, isTrue);
      expect(a.edited, isFalse);
      await s.calendar.moveAppello(a, DateTime(2099, 1, 16), null);
      final b = (await s.calendar.appelliOf(c)).single;
      expect(b.edited, isTrue);
      expect(b.officialDay, DateTime(2099, 1, 15));
      expect(b.officialTime, '09:00');
      expect(b.time, isNull);
    });
  });

  group('interfaccia', () {
    Future<void> settle(WidgetTester tester, [int n = 6]) async {
      for (var i = 0; i < n; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump();
      }
    }

    Future<void> pump(
      WidgetTester tester,
      AppServices s,
      Widget home, {
      double scale = 1,
    }) async {
      await tester.pumpWidget(
        Provider<AppServices>.value(
          value: s,
          child: MaterialApp(
            theme: AppTheme.dark(),
            locale: const Locale('it', 'IT'),
            supportedLocales: const [Locale('it', 'IT')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: home,
          ),
        ),
      );
      await settle(tester);
    }

    void size(WidgetTester tester, double w, double h) {
      tester.view.physicalSize = Size(w, h);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    Future<(AppServices, int, int)> setup(WidgetTester tester) async {
      final s = (await tester.runAsync(_services))!;
      addTearDown(() => tester.runAsync(s.database.close));
      await tester.runAsync(() => _import(s, _pack()));
      final fin = (await tester.runAsync(() => _exam(s, 'polito:final:A')))!;
      final course = (await tester.runAsync(() => _courseId(s)))!;
      return (s, fin.id!, course);
    }

    Future<List<Appello>> appelli(
      WidgetTester tester,
      AppServices s,
      int c,
    ) async => (await tester.runAsync(() => s.calendar.appelliOf(c)))!;

    testWidgets('dettaglio dell\'esame: «Appelli», rimuovi con «Annulla»', (
      tester,
    ) async {
      size(tester, 900, 2000);
      final (s, id, c) = await setup(tester);
      await pump(tester, s, ExamDetailScreen(examId: id));
      expect(find.text('Appelli'), findsOneWidget);
      final first = (await appelli(tester, s, c)).first;
      expect(find.byKey(Key('appello-${first.id}')), findsOneWidget);
      expect(find.text('gio 15/01/2099 · ore 09:00'), findsOneWidget);

      await tester.tap(find.byKey(Key('appello-${first.id}')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('appello-edit')), findsOneWidget);
      expect(find.byKey(const Key('appello-use')), findsOneWidget);
      expect(find.byKey(const Key('appello-restore')), findsNothing);
      await tester.tap(find.byKey(const Key('appello-remove')));
      await settle(tester);
      expect(find.byKey(Key('appello-${first.id}')), findsNothing);
      expect(find.text('Appello rimosso'), findsOneWidget);
      expect(find.byKey(const Key('appelli-unhide')), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.text('Annulla'));
      await settle(tester);
      expect(find.byKey(Key('appello-${first.id}')), findsOneWidget);
      expect(await appelli(tester, s, c), hasLength(2));
    });

    testWidgets('scheda dell\'insegnamento: gli stessi appelli sotto «Esame '
        'finale»', (tester) async {
      size(tester, 900, 2400);
      final (s, _, c) = await setup(tester);
      await pump(tester, s, CourseDetailScreen(courseId: c));
      final first = (await appelli(tester, s, c)).first;
      expect(find.byKey(const Key('course-appelli')), findsOneWidget);
      expect(find.byKey(Key('appello-${first.id}')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('«Usa come data dell\'esame»: la prova prende data e ora '
        'dell\'appello', (tester) async {
      size(tester, 900, 2000);
      final (s, id, c) = await setup(tester);
      await pump(tester, s, ExamDetailScreen(examId: id));
      final first = (await appelli(tester, s, c)).first;
      await tester.tap(find.byKey(Key('appello-${first.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('appello-use')));
      await settle(tester);
      final e = (await tester.runAsync(() => s.exams.byId(id)))!;
      expect(e.date, DateTime(2099, 1, 15));
      expect(e.time, '09:00');
      expect(find.textContaining('data del tuo esame'), findsOneWidget);
    });

    testWidgets('appello modificato: «Ripristina data ufficiale»; nota della '
        'data ufficiale aggiornata con «Usa questa»', (tester) async {
      size(tester, 900, 2000);
      final (s, id, c) = await setup(tester);
      var a = (await appelli(tester, s, c)).first;
      await tester.runAsync(
        () => s.calendar.moveAppello(a, DateTime(2099, 1, 16), '10:30'),
      );
      await pump(tester, s, ExamDetailScreen(examId: id));
      expect(find.textContaining('modificato da te'), findsOneWidget);
      await tester.tap(find.byKey(Key('appello-${a.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('appello-restore')));
      await settle(tester);
      a = (await appelli(tester, s, c)).first;
      expect(a.start, DateTime(2099, 1, 15, 9));
      expect(a.edited, isFalse);
      expect(find.text('Data ufficiale ripristinata'), findsOneWidget);

      // spostato di nuovo, poi l'ateneo cambia la data
      await tester.runAsync(
        () => s.calendar.moveAppello(a, DateTime(2099, 1, 16), '10:30'),
      );
      await tester.runAsync(
        () => _import(
          s,
          _pack(
            appelli: const [
              (day: '2099-01-19', time: '09:00', title: 'Appello invernale'),
            ],
          ),
        ),
      );
      s.revision.bump();
      await settle(tester);
      a = (await appelli(tester, s, c)).single;
      expect(find.byKey(Key('appello-note-${a.id}')), findsOneWidget);
      expect(
        find.text('Data ufficiale aggiornata: lun 19/01/2099 · ore 09:00'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('official-adopt')));
      await settle(tester);
      a = (await appelli(tester, s, c)).single;
      expect(a.start, DateTime(2099, 1, 19, 9));
      expect(find.byKey(Key('appello-note-${a.id}')), findsNothing);
    });

    testWidgets('«Aggiungi appello» con i selettori di data e ora', (
      tester,
    ) async {
      size(tester, 900, 2000);
      final (s, id, c) = await setup(tester);
      await pump(tester, s, ExamDetailScreen(examId: id));
      await tester.ensureVisible(find.byKey(const Key('appelli-add')));
      await tester.tap(find.byKey(const Key('appelli-add')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await settle(tester);
      final list = await appelli(tester, s, c);
      expect(list, hasLength(3));
      final added = list.firstWhere((a) => a.added);
      final today = DateTime.now();
      expect(added.day, DateTime(today.year, today.month, today.day));
      expect(added.time, '09:00');
      expect(find.textContaining('aggiunto da te'), findsOneWidget);
    });

    testWidgets('prova in itinere del database con un\'altra data: «Data '
        'ufficiale» e «Ripristina»', (tester) async {
      size(tester, 900, 2000);
      final (s, _, _) = await setup(tester);
      final m = (await tester.runAsync(() => _exam(s, 'polito:midterm:A:1')))!;
      await tester.runAsync(
        () => s.exams.update(m.copyWith(date: DateTime(2099, 1, 9))),
      );
      await pump(tester, s, ExamDetailScreen(examId: m.id!));
      expect(find.text('Appelli'), findsNothing, reason: 'solo per l\'esame');
      expect(find.byKey(const Key('detail-official')), findsOneWidget);
      expect(
        find.text('Data ufficiale: gio 08/01/2099 · ore 10:00'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('detail-official-restore')));
      await settle(tester);
      final e = (await tester.runAsync(() => s.exams.byId(m.id!)))!;
      expect(e.date, DateTime(2099, 1, 8));
      expect(find.byKey(const Key('detail-official')), findsNothing);
    });

    testWidgets('320 px e caratteri al doppio: niente errori di layout, '
        'righe e pulsanti alti almeno 44 px', (tester) async {
      size(tester, 320, 2400);
      final (s, id, c) = await setup(tester);
      final a = (await appelli(tester, s, c)).first;
      await tester.runAsync(
        () => s.calendar.moveAppello(a, DateTime(2099, 1, 16), '10:30'),
      );
      await tester.runAsync(
        () => _import(
          s,
          _pack(
            appelli: const [
              (day: '2099-01-19', time: '09:00', title: 'Appello invernale'),
            ],
          ),
        ),
      );
      await pump(tester, s, ExamDetailScreen(examId: id), scale: 2);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byKey(Key('appello-${a.id}')));
      expect(
        tester.getSize(find.byKey(Key('appello-${a.id}'))).height,
        greaterThanOrEqualTo(44),
      );
      for (final k in ['official-adopt', 'official-keep', 'appelli-add']) {
        await tester.ensureVisible(find.byKey(Key(k)));
        expect(
          tester.getSize(find.byKey(Key(k))).height,
          greaterThanOrEqualTo(44),
          reason: k,
        );
      }
      await tester.tap(find.byKey(Key('appello-${a.id}')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('appello-remove')), findsOneWidget);
    });
  });
}
