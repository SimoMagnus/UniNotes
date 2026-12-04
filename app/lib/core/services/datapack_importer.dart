import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../utils/exclusion_filter.dart';
import '../../utils/parse.dart';
import '../catalog/nome_insegnamento.dart';
import '../constants/enums.dart';
import '../database/app_database.dart';
import '../i18n/lang.dart';
import '../theme/university_colors.dart';

/// Data di un evento come nella tabella `events`: inizio, fine (ISO locali)
/// e giornata intera (0/1).
typedef _When = ({String? start, String? end, int? allDay});

class DataPackException implements Exception {
  DataPackException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ImportReport {
  int courses = 0;
  int events = 0;
  int eventsRemoved = 0;
  int exams = 0;
  int books = 0;
  int materials = 0;
  int places = 0;
  int benefits = 0;
  int modules = 0;
  int excluded = 0;
  final List<String> excludedTitles = [];

  String summary() => tr(
    'Corsi: $courses · Eventi: $events'
        '${eventsRemoved > 0 ? ' (rimossi $eventsRemoved)' : ''} · '
        'Esami/prove: $exams · Libri: $books · Materiali: $materials'
        // luoghi e vantaggi non sono più nell'app: solo se un vecchio data
        // pack ne porta ancora
        '${places > 0 ? ' · Luoghi: $places' : ''}'
        '${benefits > 0 ? ' · Vantaggi: $benefits' : ''}'
        '${modules > 0 ? ' · Moduli di studio: $modules' : ''} · '
        'Esclusi: $excluded',
    'Courses: $courses · Events: $events'
        '${eventsRemoved > 0 ? ' (removed $eventsRemoved)' : ''} · '
        'Exams/tests: $exams · Books: $books · Materials: $materials'
        '${places > 0 ? ' · Places: $places' : ''}'
        '${benefits > 0 ? ' · Perks: $benefits' : ''}'
        '${modules > 0 ? ' · Study modules: $modules' : ''} · '
        'Excluded: $excluded',
  );
}

/// Importa un data pack (vedi docs/datapack_format.md) in un'unica
/// transazione. I campi personali già presenti non vengono sovrascritti.
class DataPackImporter {
  DataPackImporter(this._db);
  final AppDatabase _db;

  static const supportedVersion = 1;

  static const _retiredSourcesKey = 'retired_event_sources';

  Future<ImportReport> importJson(
    String json, {
    required List<String> exclusionPatterns,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException catch (e) {
      throw DataPackException(
        tr(
          'File non valido (JSON): ${e.message}',
          'Invalid file (JSON): ${e.message}',
        ),
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw DataPackException(
        tr(
          'File non valido: atteso un oggetto JSON.',
          'Invalid file: a JSON object was expected.',
        ),
      );
    }
    return importMap(decoded, exclusionPatterns: exclusionPatterns);
  }

  /// Insegnamenti per cui lo studente ha scelto la versione in inglese.
  final Set<String> _englishCourses = {};

  Future<ImportReport> importMap(
    Map<String, Object?> pack, {
    required List<String> exclusionPatterns,
  }) async {
    _englishCourses.clear();
    if (pack['format'] != 'university-manager-datapack') {
      throw DataPackException(
        tr(
          'Il file non è un data pack di UniNotes.',
          'The file is not a UniNotes data pack.',
        ),
      );
    }
    final version = asInt(pack['version']) ?? 0;
    if (version < 1 || version > supportedVersion) {
      throw DataPackException(
        tr(
          'Versione data pack $version non supportata.',
          'Data pack version $version is not supported.',
        ),
      );
    }
    final filter = ExclusionFilter(exclusionPatterns);
    final report = ImportReport();
    final packSource = asString(pack['source']);

    await _db.db.transaction((txn) async {
      await _universities(txn, _list(pack['universities']));
      await _degrees(txn, _list(pack['degrees']));
      final courseIds = await _courses(
        txn,
        _list(pack['courses']),
        filter,
        report,
      );
      await _events(
        txn,
        _list(pack['events']),
        courseIds,
        filter,
        report,
        packSource,
        replace: asBool(pack['replaceEventsOfSameSource']) ?? false,
        removeSources: [
          for (final v in _values(pack['removeEventsOfSources']))
            if (asString(v) != null) asString(v)!,
        ],
      );
      await _exams(txn, _list(pack['exams']), courseIds, filter, report);
      await _books(txn, _list(pack['books']), courseIds, filter, report);
      // Libri non più necessari (es. sostituiti da un'altra edizione): si
      // tolgono solo se l'utente non li ha segnati come posseduti.
      for (final v in _values(pack['removeBooks'])) {
        final ext = asString(v);
        if (ext == null) continue;
        await txn.delete(
          'books',
          where:
              "external_id = ? AND ownership_status = 'wanted' "
              'AND stored_file IS NULL',
          whereArgs: [ext],
        );
      }
      await _materials(txn, _list(pack['materials']), courseIds, report);
      await _studyModules(txn, _list(pack['studyModules']), courseIds, report);
      await _categories(txn, _list(pack['placeCategories']));
      await _places(txn, _list(pack['places']), report);
      await _benefits(txn, _list(pack['benefits']), report);
      final now = isoLocal(DateTime.now());
      await txn.insert('app_settings', {
        'key': 'last_data_update',
        'value': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.insert('app_settings', {
        'key': 'last_data_source',
        'value': packSource,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    return report;
  }

  static List<Map<String, Object?>> _list(Object? v) =>
      v is List ? v.whereType<Map<String, Object?>>().toList() : const [];

  /// Elenco di valori (un campo di altro tipo in un file malformato = vuoto).
  static List<Object?> _values(Object? v) => v is List ? v : const [];

  Future<int?> _idByExternal(
    Transaction txn,
    String table,
    String externalId,
  ) async {
    final rows = await txn.query(
      table,
      columns: ['id'],
      where: 'external_id = ?',
      whereArgs: [externalId],
      limit: 1,
    );
    return rows.isEmpty ? null : asInt(rows.first['id']);
  }

  Future<void> _universities(
    Transaction txn,
    List<Map<String, Object?>> items,
  ) async {
    for (final u in items) {
      final id = asString(u['id']);
      final name = asString(u['name']);
      if (id == null || name == null) continue;
      final data = {
        'name': name,
        'short_name': asString(u['shortName']) ?? name,
        'website': asString(u['website']),
        'source': asString(u['source']),
        'updated_at': asString(u['updatedAt']),
      };
      final exists = (await txn.query(
        'universities',
        where: 'id = ?',
        whereArgs: [id],
      )).isNotEmpty;
      if (exists) {
        // Il colore resta quello scelto dall'utente.
        await txn.update(
          'universities',
          data,
          where: 'id = ?',
          whereArgs: [id],
        );
      } else {
        await txn.insert('universities', {
          'id': id,
          ...data,
          'color':
              parseColor(u['color']) ?? UniversityColors.forId(id).toARGB32(),
        });
      }
    }
  }

  Future<void> _degrees(
    Transaction txn,
    List<Map<String, Object?>> items,
  ) async {
    for (final d in items) {
      final id = asString(d['id']);
      final name = asString(d['name']);
      final uni = asString(d['universityId']);
      if (id == null || name == null || uni == null) continue;
      await txn.insert('degrees', {
        'id': id,
        'university_id': uni,
        'name': name,
        'class_code': asString(d['classCode']),
        'min_entry_score': asString(d['minEntryScore']),
        'max_graduation_score': asString(d['maxGraduationScore']),
        'reference_averages': asString(d['referenceAverages']),
        'notes': asString(d['notes']),
        'source': asString(d['source']),
        'updated_at': asString(d['updatedAt']),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  /// Ritorna externalId -> id locale per i corsi importati o già presenti.
  Future<Map<String, int>> _courses(
    Transaction txn,
    List<Map<String, Object?>> items,
    ExclusionFilter filter,
    ImportReport report,
  ) async {
    final ids = <String, int>{};
    for (final r in await txn.query(
      'courses',
      columns: ['id', 'external_id'],
    )) {
      final ext = asString(r['external_id']);
      if (ext != null) ids[ext] = asInt(r['id'])!;
    }
    for (final c in items) {
      final ext = asString(c['externalId']);
      final name = asString(c['name']);
      if (ext == null || name == null) continue;
      if (filter.isExcluded([name])) {
        report.excluded++;
        report.excludedTitles.add(name);
        ids.remove(ext);
        continue;
      }
      final data = <String, Object?>{
        'university_id': asString(c['universityId']),
        'degree_id': asString(c['degreeId']),
        'name': name,
        'code': asString(c['code']),
        'teacher': asString(c['teacher']),
        'year': asInt(c['year']),
        'semester': asString(c['semester']),
        'cfu': asDouble(c['cfu']),
        'description': asString(c['description']),
        'lecture_hours': asDouble(c['lectureHours']),
        'difficulty': asDouble(c['difficulty']),
        'study_hours_estimate': asDouble(c['studyHoursEstimate']),
        'exam_mode': asString(c['examMode']),
        'exam_structure': asString(c['examStructure']),
        'optional_oral_info': asString(c['optionalOralInfo']),
        'materials_found': c['materialsFound'] == null
            ? null
            : (asBool(c['materialsFound'])! ? 1 : 0),
        'materials_note': asString(c['materialsNote']),
        'source': asString(c['source']),
        'updated_at': asString(c['updatedAt']),
        // Dati del catalogo pubblico (database/corsi/<ateneo>.json).
        'books_status': asString(c['booksStatus']),
        'exams_status': asString(c['examsStatus']),
        'syllabus_url': asString(c['syllabusUrl']),
        'ssd': asString(c['ssd']),
        'mandatory': c['mandatory'] == null
            ? null
            : (asBool(c['mandatory'])! ? 1 : 0),
        'curriculum': asString(c['curriculum']),
      };
      final existing = await _idByExternal(txn, 'courses', ext);
      if (existing != null) {
        // status e color sono personali: non vengono toccati. I campi null nel
        // pack non cancellano valori già presenti (es. dati del seed).
        data.removeWhere((_, v) => v == null);
        final row = (await txn.query(
          'courses',
          columns: ['user_edited', 'exam_language', 'name', 'code'],
          where: 'id = ?',
          whereArgs: [existing],
        )).first;
        final english = asString(row['exam_language']) == 'en';
        if (english) _englishCourses.add(ext);
        if (english || (asInt(row['user_edited']) ?? 0) == 1) {
          // scelte dello studente (modifiche a mano o versione in inglese)
          for (final k in const [
            'name',
            'code',
            'teacher',
            'year',
            'semester',
            'cfu',
            'exam_mode',
            'syllabus_url',
          ]) {
            data.remove(k);
          }
          // nome ufficiale importato prima della pulizia del database, con i
          // CFU o il codice («Business law (8 CFU) (03KYJYC)»): resta il solo
          // nome. Il nome scelto dallo studente è in `custom_name` e non si
          // tocca. Un insegnamento modificato a mano prende il nome del
          // database se è lo stesso a meno di CFU e codice (anche «Inglese
          // (6 CFU)», che il database tiene per distinguere due omonimi).
          final vecchio = asString(row['name']);
          if (vecchio != null && vecchio != name) {
            final codici = [asString(row['code']), asString(c['code'])];
            final pulito = nomeInsegnamentoPulito(vecchio, codici: codici);
            if (!english &&
                pulito == nomeInsegnamentoPulito(name, codici: codici)) {
              data['name'] = name;
            } else if (english && pulito != vecchio) {
              data['name'] = pulito;
            }
          }
        }
        await txn.update(
          'courses',
          data,
          where: 'id = ?',
          whereArgs: [existing],
        );
        ids[ext] = existing;
      } else {
        ids[ext] = await txn.insert('courses', {
          ...data,
          'external_id': ext,
          'status': 'active',
        });
      }
      report.courses++;
    }
    return ids;
  }

  Future<void> _events(
    Transaction txn,
    List<Map<String, Object?>> items,
    Map<String, int> courseIds,
    ExclusionFilter filter,
    ImportReport report,
    String? packSource, {
    required bool replace,
    List<String> removeSources = const [],
  }) async {
    final seen = <String>{};
    // Fonti già sostituite in passato (es. orario da PDF dopo l'orario
    // ufficiale): i loro eventi non vengono più reimportati dal seed.
    final retiredRows = await txn.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: [_retiredSourcesKey],
    );
    final retired = <String>{
      if (retiredRows.isNotEmpty)
        for (final v in _retiredSources(retiredRows.first['value'])) '$v',
    };
    // appelli spostati dallo studente il cui appello ufficiale ha cambiato
    // data (nel catalogo la data fa parte dell'id): id nuovo → riga dello
    // studente da tenere
    final moved = await _movedAppelli(
      txn,
      items,
      courseIds,
      packSource,
      replace: replace,
    );
    for (final e in items) {
      final ext = asString(e['externalId']);
      final title = asString(e['title']);
      final start = asDateTime(e['start']);
      if (ext == null || title == null || start == null) continue;
      final courseExt = asString(e['courseExternalId']);
      final courseId = courseExt == null ? null : courseIds[courseExt];
      if (filter.isExcluded([title]) ||
          (courseExt != null && courseId == null)) {
        report.excluded++;
        report.excludedTitles.add(title);
        continue;
      }
      final eventSource = asString(e['source']) ?? packSource;
      if (retired.contains(eventSource) &&
          !removeSources.contains(eventSource)) {
        continue;
      }
      final end = asDateTime(e['end']);
      final data = <String, Object?>{
        'course_id': courseId,
        'university_id': asString(e['universityId']),
        'type': asString(e['type']) ?? 'event',
        'title': title,
        'start_at': isoLocal(start),
        'end_at': end == null ? null : isoLocal(end),
        'all_day': (asBool(e['allDay']) ?? false) ? 1 : 0,
        'room': asString(e['room']),
        'building': asString(e['building']),
        'site': asString(e['site']),
        'teacher': asString(e['teacher']),
        'source': asString(e['source']) ?? packSource,
      };
      // data ufficiale: sempre aggiornata; quella usata dall'app solo se lo
      // studente non l'ha cambiata (vedi [_officialWhen])
      final official = (
        start: data['start_at'] as String?,
        end: data['end_at'] as String?,
        allDay: data['all_day'] as int?,
      );
      data['official_start_at'] = official.start;
      data['official_end_at'] = official.end;
      data['official_all_day'] = official.allDay;
      final existing = await txn.query(
        'events',
        columns: [
          'id',
          'notes',
          'start_at',
          'end_at',
          'all_day',
          'official_start_at',
          'official_end_at',
          'official_all_day',
        ],
        where: 'external_id = ?',
        whereArgs: [ext],
      );
      final movedId = moved[ext];
      if (existing.isEmpty && movedId != null) {
        // l'appello spostato dallo studente prende l'id nuovo: resta la sua
        // data, con la nota della data ufficiale cambiata
        final row = (await txn.query(
          'events',
          columns: ['start_at', 'end_at', 'all_day'],
          where: 'id = ?',
          whereArgs: [movedId],
        )).first;
        data
          ..remove('start_at')
          ..remove('end_at')
          ..remove('all_day')
          ..['official_changed'] = _sameWhen(row, official) ? 0 : 1;
        await txn.update(
          'events',
          {...data, 'external_id': ext},
          where: 'id = ?',
          whereArgs: [movedId],
        );
      } else if (existing.isNotEmpty) {
        final row = existing.first;
        if (row['notes'] == null) {
          data['notes'] = asString(e['notes']);
        }
        _officialWhen(data, row, official);
        await txn.update(
          'events',
          data,
          where: 'external_id = ?',
          whereArgs: [ext],
        );
      } else {
        await txn.insert('events', {
          ...data,
          'external_id': ext,
          'notes': asString(e['notes']),
        });
      }
      seen.add(ext);
      report.events++;
    }
    // Fonti da "pulire": la propria (se replace) più quelle sostituite da
    // dati migliori (es. orario ricostruito dai PDF, rimpiazzato dall'orario
    // ufficiale).
    final sources = {
      if (replace && packSource != null) packSource,
      ...removeSources,
    };
    if (removeSources.isNotEmpty) {
      await txn.insert('app_settings', {
        'key': _retiredSourcesKey,
        'value': jsonEncode(({...retired, ...removeSources}.toList()..sort())),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    for (final source in sources) {
      final stale = await txn.query(
        'events',
        columns: [
          'external_id',
          'start_at',
          'end_at',
          'all_day',
          'official_start_at',
          'official_end_at',
          'official_all_day',
          'hidden',
        ],
        where: 'source = ? AND external_id IS NOT NULL',
        whereArgs: [source],
      );
      for (final r in stale) {
        final ext = r['external_id'] as String;
        if (seen.contains(ext)) continue;
        if (_edited(r) && (asInt(r['hidden']) ?? 0) == 0) {
          // appello spostato dallo studente che il database non ha più:
          // resta, come un appello aggiunto da lui (la data è sua)
          await txn.update(
            'events',
            {
              'external_id': null,
              'official_start_at': null,
              'official_end_at': null,
              'official_all_day': null,
              'official_changed': 0,
            },
            where: 'external_id = ?',
            whereArgs: [ext],
          );
          continue;
        }
        await txn.delete('events', where: 'external_id = ?', whereArgs: [ext]);
        report.eventsRemoved++;
      }
    }
  }

  /// Data ufficiale della riga [row] (null = mai registrata).
  static _When? _officialOf(Map<String, Object?> row) =>
      row['official_start_at'] == null
      ? null
      : (
          start: asString(row['official_start_at']),
          end: asString(row['official_end_at']),
          allDay: asInt(row['official_all_day']),
        );

  /// La riga [row] ha la data [w].
  static bool _sameWhen(Map<String, Object?> row, _When w) =>
      asString(row['start_at']) == w.start &&
      asString(row['end_at']) == w.end &&
      asInt(row['all_day']) == w.allDay;

  /// Appello con una data diversa da quella ufficiale registrata: l'ha
  /// cambiata lo studente.
  static bool _edited(Map<String, Object?> row) {
    final o = _officialOf(row);
    return o != null && !_sameWhen(row, o);
  }

  /// Evento già presente: [data] (con la data nuova [official]) sposta
  /// l'evento solo se lo studente non ne ha cambiato la data; altrimenti la
  /// sua data resta e, se quella ufficiale è cambiata, `official_changed`
  /// lo segna (nota «Data ufficiale aggiornata» nell'app).
  static void _officialWhen(
    Map<String, Object?> data,
    Map<String, Object?> row,
    _When official,
  ) {
    final before = _officialOf(row);
    if (before == null || _sameWhen(row, before)) {
      data['official_changed'] = 0;
      return;
    }
    data
      ..remove('start_at')
      ..remove('end_at')
      ..remove('all_day');
    if (_sameWhen(row, official)) {
      data['official_changed'] = 0;
    } else if (before != official) {
      data['official_changed'] = 1;
    }
  }

  /// Appelli del database spostati dallo studente il cui appello ufficiale
  /// non c'è più con lo stesso id, perché ha cambiato data (nel catalogo la
  /// data fa parte dell'id). Ognuno si abbina all'appello nuovo dello stesso
  /// insegnamento e con lo stesso titolo più vicino alla sua data ufficiale
  /// (al massimo 60 giorni): l'import aggiorna la riga dello studente invece
  /// di crearne un'altra, così resta la sua data, senza doppioni, con la nota
  /// della data ufficiale cambiata. Solo per i data pack che sostituiscono i
  /// propri eventi (altrimenti l'appello vecchio resta comunque).
  /// Restituisce id esterno nuovo → id della riga dello studente.
  Future<Map<String, int>> _movedAppelli(
    Transaction txn,
    List<Map<String, Object?>> items,
    Map<String, int> courseIds,
    String? packSource, {
    required bool replace,
  }) async {
    if (!replace || packSource == null) return const {};
    final incoming = {for (final e in items) ?asString(e['externalId'])};
    final candidates = [
      for (final r in await txn.query(
        'events',
        where:
            "type = 'exam_window' AND source = ? AND external_id IS NOT NULL "
            'AND hidden = 0 AND official_start_at IS NOT NULL',
        whereArgs: [packSource],
      ))
        if (!incoming.contains(r['external_id']) && _edited(r)) r,
    ];
    if (candidates.isEmpty) return const {};
    final fresh = <({String ext, int course, String title, DateTime start})>[];
    for (final e in items) {
      final ext = asString(e['externalId']);
      final title = asString(e['title']);
      final start = asDateTime(e['start']);
      final courseExt = asString(e['courseExternalId']);
      final course = courseExt == null ? null : courseIds[courseExt];
      if (ext == null || title == null || start == null || course == null) {
        continue;
      }
      if ((asString(e['type']) ?? 'event') != 'exam_window') continue;
      if (await _idByExternal(txn, 'events', ext) != null) continue;
      fresh.add((ext: ext, course: course, title: title, start: start));
    }
    final pairs = <({int row, String ext, int distance})>[];
    for (final r in candidates) {
      final official = asDateTime(r['official_start_at']);
      if (official == null) continue;
      for (final f in fresh) {
        if (f.course != asInt(r['course_id']) || f.title != r['title']) {
          continue;
        }
        final d = f.start.difference(official).inHours.abs();
        if (d <= 60 * 24) {
          pairs.add((row: asInt(r['id'])!, ext: f.ext, distance: d));
        }
      }
    }
    pairs.sort((a, b) => a.distance.compareTo(b.distance));
    final out = <String, int>{};
    final taken = <int>{};
    for (final p in pairs) {
      if (out.containsKey(p.ext) || taken.contains(p.row)) continue;
      out[p.ext] = p.row;
      taken.add(p.row);
    }
    return out;
  }

  /// Fonti sostituite salvate (JSON); un valore illeggibile vale come
  /// nessuna, invece di bloccare l'aggiornamento del database.
  static List<Object?> _retiredSources(Object? raw) {
    if (raw is! String) return const [];
    try {
      return _values(jsonDecode(raw));
    } on FormatException {
      return const [];
    }
  }

  /// Stato di una prova nuova del database dei corsi: «Da prenotare», ma
  /// «Da completare» per gli insegnamenti degli anni prima dell'anno di
  /// partenza del profilo (`profile.start_year`): lo studente è arrivato
  /// nell'app dopo, non sono arretrati finché non lo dice lui.
  Future<String> _newExamStatus(
    Transaction txn,
    int courseId,
    int? start,
  ) async {
    if (start == null || start <= 1) return ExamStatus.planned.key;
    final rows = await txn.query(
      'courses',
      columns: ['year'],
      where: 'id = ?',
      whereArgs: [courseId],
    );
    final year = rows.isEmpty ? null : asInt(rows.first['year']);
    return year != null && year < start
        ? ExamStatus.toComplete.key
        : ExamStatus.planned.key;
  }

  Future<int?> _startYear(Transaction txn) async {
    try {
      final rows = await txn.query(
        'profile',
        columns: ['start_year'],
        where: 'id = 1',
      );
      return rows.isEmpty ? null : asInt(rows.first['start_year']);
    } catch (_) {
      return null;
    }
  }

  Future<void> _exams(
    Transaction txn,
    List<Map<String, Object?>> items,
    Map<String, int> courseIds,
    ExclusionFilter filter,
    ImportReport report,
  ) async {
    final start = await _startYear(txn);
    for (final x in items) {
      final ext = asString(x['externalId']);
      final courseExt = asString(x['courseExternalId']);
      final courseId = courseExt == null ? null : courseIds[courseExt];
      if (ext == null) continue;
      final title = asString(x['title']);
      if (courseId == null || filter.isExcluded([title])) {
        report.excluded++;
        if (title != null) report.excludedTitles.add(title);
        continue;
      }
      final materials = x['studyMaterials'];
      final newTopics = asString(x['topics']);
      final newMaterials = materials is List && materials.isNotEmpty
          ? jsonEncode(materials.map((e) => e.toString()).toList())
          : null;
      final date = asDateTime(x['date']);
      final data = <String, Object?>{
        'course_id': courseId,
        'kind': asString(x['kind']) == 'midterm' ? 'midterm' : 'final',
        'title': title,
        'date': date == null ? null : isoDate(date),
        'time': asString(x['time']),
        'location': asString(x['location']),
        'exam_type': asString(x['examType']),
        'cfu': asDouble(x['cfu']),
        'source': asString(x['source']),
      };
      final existing = await txn.query(
        'exams',
        columns: [
          'id',
          'notes',
          'imported_notes',
          'topics',
          'imported_topics',
          'study_materials',
          'imported_study_materials',
          'date',
          'time',
          'imported_date',
          'imported_time',
        ],
        where: 'external_id = ?',
        whereArgs: [ext],
      );
      // Data e ora ufficiali (solo i pack che le indicano): restano accanto
      // a quelle della prova, che le segue finché lo studente non le cambia.
      if (data['date'] != null) {
        data['imported_date'] = data['date'];
        data['imported_time'] = data['time'];
        if (existing.isEmpty) {
          data['official_changed'] = 0;
        } else {
          _officialExamWhen(data, existing.first);
        }
      }
      final newNotes = asString(x['notes']);
      data['imported_notes'] = newNotes;
      // Argomenti e materiali: il valore importato resta accanto al campo
      // (imported_*), così si riconosce se lo studente l'ha cambiato. Solo i
      // pack che li indicano (anche vuoti) li toccano.
      final hasTopics = x.containsKey('topics');
      final hasMaterials = x.containsKey('studyMaterials');
      if (existing.isEmpty) {
        if (hasTopics) {
          data['topics'] = newTopics;
          data['imported_topics'] = newTopics;
        }
        if (hasMaterials) {
          data['study_materials'] = newMaterials;
          data['imported_study_materials'] = newMaterials;
        }
      }
      if (existing.isNotEmpty) {
        // status, grade, laude restano quelli dell'utente; le note si
        // aggiornano solo se l'utente non le ha modificate. Un campo
        // sconosciuto nel pack (null) non cancella quello già presente (es.
        // data scelta dallo studente, CFU corretti a mano).
        final row = existing.first;
        final cur = row['notes'];
        if (cur == null || cur == row['imported_notes']) {
          data['notes'] = newNotes;
        }
        // Argomenti e materiali si aggiornano solo se il campo è ancora
        // quello messo dall'import (o vuoto e mai riempito): se lo studente
        // li ha scritti, cambiati o svuotati restano i suoi.
        final keep = {'notes', 'imported_notes'};
        if (hasTopics) {
          if (row['topics'] == row['imported_topics']) {
            data['topics'] = newTopics;
            keep.add('topics');
          }
          data['imported_topics'] = newTopics;
          keep.add('imported_topics');
        }
        if (hasMaterials) {
          if (row['study_materials'] == row['imported_study_materials']) {
            data['study_materials'] = newMaterials;
            keep.add('study_materials');
          }
          data['imported_study_materials'] = newMaterials;
          keep.add('imported_study_materials');
        }
        // ora ufficiale tolta: si toglie anche dalla prova che la segue
        if (data.containsKey('imported_date')) {
          keep.add('imported_time');
          if (data.containsKey('time')) keep.add('time');
        }
        data.removeWhere((k, v) => v == null && !keep.contains(k));
        await txn.update(
          'exams',
          data,
          where: 'external_id = ?',
          whereArgs: [ext],
        );
      } else {
        await txn.insert('exams', {
          ...data,
          'external_id': ext,
          'status': await _newExamStatus(txn, courseId, start),
          'notes': asString(x['notes']),
        });
      }
      report.exams++;
    }
  }

  /// Prova già presente con una data ufficiale nel pack ([data]): data e ora
  /// seguono quelle ufficiali se la prova ha ancora quelle di prima (o, mai
  /// registrate, se non ha una data o ha già quella nuova); se lo studente le
  /// ha cambiate o tolte restano le sue e, se quelle ufficiali sono
  /// cambiate, `official_changed` lo segna.
  static void _officialExamWhen(
    Map<String, Object?> data,
    Map<String, Object?> row,
  ) {
    final official = (asString(data['date']), asString(data['time']));
    final cur = (asString(row['date']), asString(row['time']));
    final before = row['imported_date'] == null && row['imported_time'] == null
        ? null
        : (asString(row['imported_date']), asString(row['imported_time']));
    final follows = before == null
        ? cur.$1 == null || cur == official
        : cur == before;
    if (follows) {
      data['official_changed'] = 0;
      return;
    }
    data
      ..remove('date')
      ..remove('time');
    if (cur == official) {
      data['official_changed'] = 0;
    } else if (before != official) {
      data['official_changed'] = 1;
    }
  }

  Future<void> _books(
    Transaction txn,
    List<Map<String, Object?>> items,
    Map<String, int> courseIds,
    ExclusionFilter filter,
    ImportReport report,
  ) async {
    for (final b in items) {
      final ext = asString(b['externalId']);
      final title = asString(b['title']);
      if (ext == null || title == null) continue;
      final courseExt = asString(b['courseExternalId']);
      final courseId = courseExt == null ? null : courseIds[courseExt];
      if (courseExt != null && courseId == null) {
        report.excluded++;
        continue;
      }
      // versione in inglese scelta: i libri della versione italiana no
      if (_englishCourses.contains(courseExt) &&
          await _idByExternal(txn, 'books', ext) == null) {
        continue;
      }
      final filePath = asString(b['filePath']);
      final downloaded = asBool(b['downloaded']) ?? (filePath != null);
      final data = <String, Object?>{
        'course_id': courseId,
        'title': title,
        'author': asString(b['author']),
        'isbn': asString(b['isbn']),
        'edition': asString(b['edition']),
        'publisher': asString(b['publisher']),
        'year': asInt(b['year']),
        'expected_file_name': asString(b['expectedFileName']),
        'language': asString(b['language']),
        'required': b['required'] == null
            ? null
            : (asBool(b['required'])! ? 1 : 0),
      };
      if (filePath != null) data['file_path'] = filePath;
      final existingRows = await txn.query(
        'books',
        columns: ['id', 'user_edited'],
        where: 'external_id = ?',
        whereArgs: [ext],
        limit: 1,
      );
      final existing = existingRows.isEmpty
          ? null
          : asInt(existingRows.first['id']);
      if (existing != null) {
        // catalog_choice (Tieni/Rimuovi) non viene mai toccata: un libro
        // rimosso dallo studente resta nascosto. I dati modificati a mano
        // (user_edited) non vengono sovrascritti.
        if (asInt(existingRows.first['user_edited']) != 1) {
          await txn.update(
            'books',
            data,
            where: 'id = ?',
            whereArgs: [existing],
          );
        }
        // Libro segnato come posseduto dal data pack: «da procurare» diventa
        // «posseduto» (le altre scelte dell'utente non si toccano).
        if (asBool(b['downloaded']) == true) {
          await txn.update(
            'books',
            {'ownership_status': 'owned'},
            where: "id = ? AND ownership_status = 'wanted'",
            whereArgs: [existing],
          );
        }
      } else {
        final fmt = asString(b['format']);
        await txn.insert('books', {
          ...data,
          'external_id': ext,
          'format': fmt == null
              ? (filePath != null ? 'pdf' : 'other')
              : _bookFormat(fmt),
          'ownership_status': downloaded ? 'owned' : 'wanted',
        });
      }
      report.books++;
    }
  }

  static String _bookFormat(String f) => switch (f.toLowerCase()) {
    'cartaceo' || 'paper' => 'paper',
    'ebook' || 'epub' => 'ebook',
    'pdf' => 'pdf',
    _ => 'other',
  };

  Future<void> _materials(
    Transaction txn,
    List<Map<String, Object?>> items,
    Map<String, int> courseIds,
    ImportReport report,
  ) async {
    for (final m in items) {
      final ext = asString(m['externalId']);
      final title = asString(m['title']);
      if (ext == null || title == null) continue;
      final courseExt = asString(m['courseExternalId']);
      final courseId = courseExt == null ? null : courseIds[courseExt];
      if (courseExt != null && courseId == null) continue;
      final data = <String, Object?>{
        'course_id': courseId,
        'title': title,
        'local_path': asString(m['localPath']),
        'kind': asString(m['kind']) ?? 'other',
        'academic_year': asString(m['academicYear']),
        'author': asString(m['author']),
        'source': asString(m['source']),
      };
      // Aggiornamento in place: copia nell'app e pagina letta restano.
      final updated = await txn.update(
        'materials',
        data,
        where: 'external_id = ?',
        whereArgs: [ext],
      );
      if (updated == 0) {
        await txn.insert('materials', {...data, 'external_id': ext});
      }
      report.materials++;
    }
  }

  /// Struttura di Studio già pronta (moduli dai capitoli dei libri e dagli
  /// argomenti delle slide): si importa solo nei corsi che non hanno ancora
  /// moduli, così non tocca mai quella creata o modificata dallo studente.
  Future<void> _studyModules(
    Transaction txn,
    List<Map<String, Object?>> items,
    Map<String, int> courseIds,
    ImportReport report,
  ) async {
    final byCourse = <String, List<Map<String, Object?>>>{};
    for (final m in items) {
      final c = asString(m['courseExternalId']);
      if (c == null || asString(m['name']) == null) continue;
      byCourse.putIfAbsent(c, () => []).add(m);
    }
    for (final e in byCourse.entries) {
      final courseId =
          courseIds[e.key] ?? await _idByExternal(txn, 'courses', e.key);
      if (courseId == null) continue;
      final existing = Sqflite.firstIntValue(
        await txn.rawQuery('SELECT COUNT(*) FROM modules WHERE course_id = ?', [
          courseId,
        ]),
      );
      if ((existing ?? 0) > 0) continue;
      final list = [...e.value]
        ..sort(
          (a, b) => (asInt(a['sort']) ?? 0).compareTo(asInt(b['sort']) ?? 0),
        );
      for (final (i, m) in list.indexed) {
        final moduleId = await txn.insert('modules', {
          'course_id': courseId,
          'name': asString(m['name']),
          'sort': i,
        });
        final topics = m['topics'] is List ? m['topics'] as List : const [];
        for (final (j, t) in topics.indexed) {
          final name = t is Map ? asString(t['name']) : asString(t);
          if (name == null) continue;
          await txn.insert('topics', {
            'module_id': moduleId,
            'name': name,
            'notes': t is Map ? asString(t['notes']) : null,
            'sort': j,
          });
        }
        report.modules++;
      }
    }
  }

  Future<void> _categories(
    Transaction txn,
    List<Map<String, Object?>> items,
  ) async {
    for (final c in items) {
      final id = asString(c['id']);
      final name = asString(c['name']);
      if (id == null || name == null) continue;
      await txn.insert('place_categories', {
        'id': id,
        'name': name,
        'icon': asString(c['icon']),
        'sort': asInt(c['sort']) ?? 50,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<void> _places(
    Transaction txn,
    List<Map<String, Object?>> items,
    ImportReport report,
  ) async {
    for (final p in items) {
      final ext = asString(p['externalId']);
      final name = asString(p['name']);
      final lat = asDouble(p['lat']);
      final lon = asDouble(p['lon']);
      if (ext == null || name == null || lat == null || lon == null) continue;
      final data = {
        'category_id': asString(p['categoryId']) ?? 'other',
        'name': name,
        'lat': lat,
        'lon': lon,
        'address': asString(p['address']),
        'city': asString(p['city']),
        'description': asString(p['description']),
        'phone': asString(p['phone']),
        'website': asString(p['website']),
        'opening_hours': asString(p['openingHours']),
        'source': asString(p['source']),
        'updated_at': asString(p['updatedAt']),
      };
      final updated = await txn.update(
        'places',
        data,
        where: 'external_id = ?',
        whereArgs: [ext],
      );
      if (updated == 0) {
        await txn.insert('places', {...data, 'external_id': ext});
      }
      report.places++;
    }
  }

  Future<void> _benefits(
    Transaction txn,
    List<Map<String, Object?>> items,
    ImportReport report,
  ) async {
    for (final b in items) {
      final ext = asString(b['externalId']);
      final title = asString(b['title']);
      if (ext == null || title == null) continue;
      final data = {
        'university_id': asString(b['universityId']),
        'category': asString(b['category']) ?? 'service',
        'title': title,
        'description': asString(b['description']),
        'url': asString(b['url']),
        'source': asString(b['source']),
        'updated_at': asString(b['updatedAt']),
      };
      final updated = await txn.update(
        'benefits',
        data,
        where: 'external_id = ?',
        whereArgs: [ext],
      );
      if (updated == 0) {
        await txn.insert('benefits', {...data, 'external_id': ext});
      }
      report.benefits++;
    }
  }
}
