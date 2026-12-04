import 'dart:ui' show Color;

import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../core/constants/enums.dart';
import '../core/database/app_database.dart';
import '../core/i18n/lang.dart';
import '../core/theme/university_colors.dart';
import '../models/appello.dart';
import '../models/calendar_entry.dart';
import '../models/calendar_event.dart';
import '../models/course.dart';
import '../models/exam.dart';
import '../utils/parse.dart';
import '../utils/place_text.dart';
import '../utils/dates.dart';

/// Fonte degli appelli aggiunti dallo studente (eventi senza id esterno).
const kStudentAppelloSource = 'studente';

class CalendarRepository {
  CalendarRepository(this._db);
  final AppDatabase _db;

  /// Eventi nel periodo, senza gli appelli tolti dallo studente (`hidden`).
  Future<List<CalendarEvent>> eventsBetween(DateTime from, DateTime to) async {
    final rows = await _db.db.query(
      'events',
      where: 'hidden = 0 AND start_at < ? AND COALESCE(end_at, start_at) >= ?',
      whereArgs: [isoLocal(to), isoLocal(from)],
      orderBy: 'start_at',
    );
    return _events(rows);
  }

  /// Eventi del tipo [type], senza gli appelli tolti dallo studente.
  Future<List<CalendarEvent>> eventsOfType(EventType type) async {
    final rows = await _db.db.query(
      'events',
      where: 'hidden = 0 AND type = ?',
      whereArgs: [type.key],
      orderBy: 'start_at',
    );
    return _events(rows);
  }

  // ------------------------------------------------------------ appelli

  /// Appelli dell'insegnamento [courseId] (dal database e aggiunti dallo
  /// studente, senza quelli tolti), dal giorno di [from] in poi (tutti se
  /// null), in ordine di data.
  Future<List<Appello>> appelliOf(int courseId, {DateTime? from}) async {
    final rows = await _db.db.query(
      'events',
      where:
          "course_id = ? AND type = 'exam_window' AND hidden = 0"
          '${from == null ? '' : ' AND start_at >= ?'}',
      whereArgs: [
        courseId,
        if (from != null) isoLocal(DateTime(from.year, from.month, from.day)),
      ],
      orderBy: 'start_at, id',
    );
    return [for (final r in rows) ?Appello.fromMap(r)];
  }

  /// Appelli del database tolti dallo studente (dal giorno di [from] in
  /// poi), per «Ripristina appelli rimossi».
  Future<int> hiddenAppelliCount(int courseId, {DateTime? from}) async {
    final rows = await _db.db.query(
      'events',
      columns: ['id'],
      where:
          "course_id = ? AND type = 'exam_window' AND hidden = 1"
          '${from == null ? '' : ' AND start_at >= ?'}',
      whereArgs: [
        courseId,
        if (from != null) isoLocal(DateTime(from.year, from.month, from.day)),
      ],
    );
    return rows.length;
  }

  /// Sposta l'appello [a] al giorno [day] all'ora [time] (null = tutto il
  /// giorno). La data ufficiale resta accanto (si registra ora se mancava):
  /// «Aggiorna database» non la riscrive più. L'esame finale da sostenere
  /// fissato alla data di prima dell'appello la segue (stessa prova: il
  /// calendario e i promemoria aggiornano lo stesso evento).
  Future<void> moveAppello(
    Appello a,
    DateTime day,
    String? time,
  ) => _db.db.transaction((txn) async {
    final rows = await txn.query('events', where: 'id = ?', whereArgs: [a.id]);
    if (rows.isEmpty) return;
    final r = rows.first;
    final next = Appello.columns(day, time);
    final values = <String, Object?>{...next};
    // appello del database mai spostato prima: la sua data è quella
    // ufficiale
    final record = r['external_id'] != null && r['official_start_at'] == null;
    final prefix = record ? '' : 'official_';
    final official = (
      start: r['${prefix}start_at'],
      end: r['${prefix}end_at'],
      allDay: asInt(r['${prefix}all_day']),
    );
    if (record) {
      values['official_start_at'] = official.start;
      values['official_end_at'] = official.end;
      values['official_all_day'] = official.allDay;
    }
    // tornato alla data ufficiale: la nota non serve più
    if (official ==
        (
          start: next['start_at'],
          end: next['end_at'],
          allDay: next['all_day'] as int?,
        )) {
      values['official_changed'] = 0;
    }
    await txn.update('events', values, where: 'id = ?', whereArgs: [a.id]);
    await _followExams(txn, a, day, time);
  });

  /// Esami finali da sostenere di [a.courseId] fissati alla data di [a]:
  /// passano al giorno [day] all'ora [time].
  static Future<void> _followExams(
    DatabaseExecutor ex,
    Appello a,
    DateTime day,
    String? time,
  ) => ex.update(
    'exams',
    {'date': isoDate(day), 'time': time},
    where:
        "course_id = ? AND kind = 'final' AND status IN ('planned','booked') "
        'AND date = ? AND time IS ?',
    whereArgs: [a.courseId, isoDate(a.day), a.time],
  );

  /// «Ripristina data ufficiale» / «Usa questa»: l'appello [a] torna alla
  /// data del database.
  Future<void> restoreOfficialAppello(Appello a) async {
    final d = a.officialDay;
    if (d == null) return;
    await moveAppello(a, d, a.officialTime);
    await _db.db.update(
      'events',
      {'official_changed': 0},
      where: 'id = ?',
      whereArgs: [a.id],
    );
  }

  /// «Tieni la mia»: la nota della data ufficiale cambiata si chiude, la
  /// data dello studente resta.
  Future<void> keepOwnAppello(Appello a) => _db.db.update(
    'events',
    {'official_changed': 0},
    where: 'id = ?',
    whereArgs: [a.id],
  );

  /// Nuovo appello dello studente per l'insegnamento [courseId] (non è nel
  /// database: «Aggiorna database» non lo tocca). Restituisce l'id.
  Future<int> addAppello(
    int courseId,
    DateTime day,
    String? time, {
    String title = 'Appello',
  }) async {
    final c = await _db.db.query(
      'courses',
      columns: ['name', 'custom_name', 'university_id'],
      where: 'id = ?',
      whereArgs: [courseId],
    );
    final name = c.isEmpty
        ? null
        : asString(c.first['custom_name']) ?? asString(c.first['name']);
    return _db.db.insert('events', {
      'course_id': courseId,
      'university_id': c.isEmpty ? null : c.first['university_id'],
      'type': EventType.examWindow.key,
      'title': name == null ? title : '$title · $name',
      ...Appello.columns(day, time),
      'source': kStudentAppelloSource,
    });
  }

  /// Toglie l'appello [a]: quello del database si nasconde (l'aggiornamento
  /// non lo fa ricomparire), quello aggiunto dallo studente si elimina.
  /// Restituisce l'«Annulla», che lo rimette com'era.
  Future<Future<void> Function()> removeAppello(Appello a) async {
    final rows = await _db.db.query(
      'events',
      where: 'id = ?',
      whereArgs: [a.id],
    );
    if (rows.isEmpty) return () async {};
    final row = rows.first;
    if (row['external_id'] != null) {
      await _db.db.update(
        'events',
        {'hidden': 1},
        where: 'id = ?',
        whereArgs: [a.id],
      );
      return () async {
        await _db.db.update(
          'events',
          {'hidden': 0},
          where: 'id = ?',
          whereArgs: [a.id],
        );
      };
    }
    await _db.db.delete('events', where: 'id = ?', whereArgs: [a.id]);
    return () async {
      // riga nuova (nuovo identificativo della sincronizzazione)
      await _db.db.insert('events', {
        for (final e in row.entries)
          if (!const {'id', 'sync_id', 'sync_mtime'}.contains(e.key))
            e.key: e.value,
      });
    };
  }

  /// «Ripristina appelli rimossi»: tornano gli appelli del database tolti
  /// dallo studente per l'insegnamento [courseId]. Restituisce quanti.
  Future<int> unhideAppelli(int courseId) => _db.db.update(
    'events',
    {'hidden': 0},
    where: "course_id = ? AND type = 'exam_window' AND hidden = 1",
    whereArgs: [courseId],
  );

  /// Eventi delle righe [rows]; una riga con l'inizio non leggibile (es.
  /// arrivata da un'altra versione dell'app o da un file modificato a mano)
  /// si salta invece di rompere tutto il calendario.
  static List<CalendarEvent> _events(List<Map<String, Object?>> rows) => [
    for (final r in rows)
      if (asDateTime(r['start_at']) != null) CalendarEvent.fromMap(r),
  ];

  Future<int> insertEvent(CalendarEvent e) =>
      _db.db.insert('events', e.toMap()..remove('id'));

  Future<void> updateEvent(CalendarEvent e) =>
      _db.db.update('events', e.toMap(), where: 'id = ?', whereArgs: [e.id]);

  Future<void> deleteEvent(int id) =>
      _db.db.delete('events', where: 'id = ?', whereArgs: [id]);

  /// Lezioni, finestre d'esame, eventi, esami e prove in itinere nel periodo,
  /// con colore risolto (corso > università > default).
  Future<List<CalendarEntry>> entriesBetween(DateTime from, DateTime to) async {
    final uniColors = <String, Color>{
      for (final r in await _db.db.query('universities'))
        r['id'] as String: Color(
          asInt(r['color']) ?? UniversityColors.fallback.toARGB32(),
        ),
    };
    final courses = {
      for (final r in await _db.db.query('courses'))
        ?asInt(r['id']): Course.fromMap(r),
    };

    Color colorFor(String? uniId, int? courseId) {
      final c = courseId == null ? null : courses[courseId];
      if (c?.color != null) return Color(c!.color!);
      final u = uniId ?? c?.universityId;
      return uniColors[u] ?? UniversityColors.forId(u);
    }

    final out = <CalendarEntry>[];
    for (final e in await eventsBetween(from, to)) {
      final course = e.courseId == null ? null : courses[e.courseId];
      final entry = CalendarEntry(
        kind: switch (e.type) {
          EventType.lecture => CalendarEntryKind.lecture,
          EventType.examWindow => CalendarEntryKind.examWindow,
          EventType.event => CalendarEntryKind.event,
          EventType.studyPlan => CalendarEntryKind.studyPlan,
          EventType.deadline => CalendarEntryKind.deadline,
        },
        // le lezioni del database hanno nel titolo il nome ufficiale: se lo
        // studente ha rinominato l'insegnamento si vede il suo nome
        title: course != null && course.hasCustomName
            ? e.title.replaceAll(course.officialName, course.name)
            : e.title,
        start: e.start,
        end: e.effectiveEnd,
        allDay: e.allDay,
        color: e.type == EventType.examWindow
            ? AssessmentColors.forUniversity(
                e.universityId ?? course?.universityId,
                midterm: false,
              )
            : colorFor(e.universityId, e.courseId),
        universityId: e.universityId ?? course?.universityId,
        courseId: e.courseId,
        courseName: course?.name,
        location: calendarLocation(e.room, e.building),
        teacher: e.teacher ?? course?.teacher,
        event: e,
      );
      out.addAll(
        periodMarkers(entry)
            .where((m) => m.start.isBefore(to) && !m.end.isBefore(from)),
      );
    }

    final examRows = await _db.db.query(
      'exams',
      where: 'date IS NOT NULL AND date >= ? AND date < ?',
      whereArgs: [isoDate(from), isoDate(addDays(to, 1))],
    );
    for (final r in examRows) {
      final x = Exam.fromMap(r);
      // data non leggibile: la prova resta in Esami, non nel calendario
      final dt = x.dateTime;
      if (dt == null) continue;
      if (dt.isBefore(from) && x.time != null) continue;
      if (!dt.isBefore(to)) continue;
      final course = courses[x.courseId];
      final hasTime = x.time != null;
      out.add(
        CalendarEntry(
          kind: x.kind == ExamKind.midterm
              ? CalendarEntryKind.midterm
              : CalendarEntryKind.exam,
          title: '${x.kind.label}: ${x.title ?? course?.name ?? ''}',
          start: dt,
          end: hasTime
              ? dt.add(const Duration(hours: 2))
              // giorno di calendario, non 24 ore (ora legale)
              : addDays(dt, 1),
          allDay: !hasTime,
          color: AssessmentColors.forUniversity(
            course?.universityId,
            midterm: x.kind == ExamKind.midterm,
          ),
          universityId: course?.universityId,
          courseId: x.courseId,
          courseName: course?.name,
          location: withoutStreet(x.location),
          teacher: course?.teacher,
          exam: x,
        ),
      );
    }
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }
}

/// Periodo lungo: evento di tutto il giorno che dura più di una settimana.
bool isLongPeriod(CalendarEntry e) =>
    e.allDay && e.end.difference(e.start) > const Duration(days: 7);

/// Un periodo lungo (es. "Lezioni 1° semestre", "Esame … disponibile" per
/// tutta la sessione) non si ripete su ogni giorno: diventa un segnaposto il
/// primo giorno ("fino al 19/12") e uno l'ultimo ("Fine: …").
List<CalendarEntry> periodMarkers(CalendarEntry e) {
  if (!isLongPeriod(e)) return [e];
  final first = DateTime(e.start.year, e.start.month, e.start.day);
  // end è esclusivo (mezzanotte del giorno dopo) o un orario dell'ultimo giorno.
  final endInclusive = e.end.subtract(const Duration(minutes: 1));
  final last = DateTime(
    endInclusive.year,
    endInclusive.month,
    endInclusive.day,
  );
  CalendarEntry at(DateTime day, String title) => CalendarEntry(
    kind: e.kind,
    title: title,
    start: day,
    end: addDays(day, 1),
    color: e.color,
    allDay: true,
    universityId: e.universityId,
    courseId: e.courseId,
    courseName: e.courseName,
    location: e.location,
    teacher: e.teacher,
    event: e.event,
    exam: e.exam,
  );
  return [
    at(
      first,
      tr(
        '${e.title} (fino al ${formatDmy(last)})',
        '${e.title} (until ${formatDmy(last)})',
      ),
    ),
    at(last, tr('Fine: ${e.title}', 'End: ${e.title}')),
  ];
}
