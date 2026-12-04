import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/academic/plan_scope.dart';
import 'package:university_notes/core/catalog/catalog_models.dart';
import 'package:university_notes/core/catalog/curricula.dart';
import 'package:university_notes/core/catalog/path_setup.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/models/exam.dart';
import 'package:university_notes/repositories/settings_repository.dart';

import 'support/catalog_fixtures.dart';

const _id = 'polito-l8-ingegneria-informatica';

Map<String, Object?> _ins(
  String code,
  String nome,
  String curriculum, {
  List<String> alternativi = const [],
}) => {
  'id': '$_id-$code',
  'nome': nome,
  'anno': 1,
  'cfu': 6,
  'obbligatorio': true,
  'curriculum': curriculum,
  'codici_alternativi': ?(alternativi.isEmpty ? null : alternativi),
  'libri': <Object>[],
  'esami': <Object>[],
};

/// Corso con il percorso classico e «Grow Your Talents»: un insegnamento
/// comune, due solo del classico, uno solo di GYT e «Fisica I» in due
/// versioni (una unita da più canali, che vale per tutti, e una propria di
/// GYT).
Map<String, Object?> _file() => {
  'schema': 1,
  'universita_id': 'polito',
  'anno_accademico': '2026/27',
  'aggiornato_il': '2026-10-04',
  'corsi': [
    {
      'id': _id,
      'nome': 'Ingegneria Informatica',
      'tipo': 'L',
      'classe': 'L-8',
      'durata_anni': 3,
      'percorso_classico': {'nome': 'Percorso', 'criterio': 'nome'},
      'insegnamenti': [
        _ins('analisi', 'Analisi matematica I', 'Percorso, Grow Your Talents'),
        _ins('reti', 'Reti', 'Percorso'),
        _ins('basi', 'Basi di dati', 'Percorso'),
        _ins('talento', 'Talento', 'Grow Your Talents'),
        _ins('fis1', 'Fisica I', 'Percorso', alternativi: ['XYZ']),
        _ins('fis2', 'Fisica I', 'Grow Your Talents'),
      ],
    },
  ],
};

Future<AppServices> _services() async {
  final db = await AppDatabase.openInMemory();
  final s = AppServices(
    db,
    catalog: fakeCatalog(
      SettingsRepository(db),
      remote: {'corsi/polito.json': jsonEncode(_file())},
    ),
  );
  await PathSetupService(s).apply(
    PathSelection(
      ateneo: UniversitaCatalog.fromJson(kUniversitaFixture).byId('polito')!,
      tipo: TipoCorso.l,
      corso: IndiceCorsi.fromJson(kIndiceFixture).corsi.first,
      year: 1,
    ),
    now: DateTime(2026, 10, 4),
  );
  await s.loadProfile();
  return s;
}

/// Esami finali visibili (nome dell'insegnamento → esame), con il controllo
/// che nessun nome si ripeta.
Future<Map<String, Exam>> _visible(AppServices s) async {
  final scope = PlanScope(profile: s.profile.value);
  final courses = await s.courses.mapById();
  final out = <String, Exam>{};
  for (final e in await s.exams.all()) {
    final c = courses[e.courseId];
    if (c == null || !scope.inPath(c) || e.kind != ExamKind.finalExam) {
      continue;
    }
    expect(out.containsKey(c.name), isFalse, reason: 'doppione: ${c.name}');
    out[c.name] = e;
  }
  return out;
}

Future<void> _grade(AppServices s, Exam e, int grade) =>
    s.exams.update(e.copyWith(status: ExamStatus.passed, grade: grade));

void main() {
  test(
    'stesso nome nello stesso anno: entra solo la versione del percorso',
    () {
      final corso = CorsoDettaglio.fromJson(
        (_file()['corsi'] as List).first as Map<String, Object?>,
      )!;
      String codici(String? p) => [
        for (final i in soloPercorso(corso, p).insegnamenti)
          i.id.split('-').last,
      ].join(',');
      expect(codici(null), 'analisi,reti,basi,fis1');
      expect(codici('Grow Your Talents'), 'analisi,talento,fis2');
    },
  );

  test('cambio di percorso: gli esami del precedente non restano', () async {
    final s = await _services();
    var v = await _visible(s);
    expect(v.keys.toSet(), {
      'Analisi matematica I',
      'Reti',
      'Basi di dati',
      'Fisica I',
    });
    await _grade(s, v['Reti']!, 27);
    await _grade(s, v['Fisica I']!, 30);

    await PathSetupService(s).changeCurriculum('Grow Your Talents');
    v = await _visible(s);
    expect(v.keys.toSet(), {'Analisi matematica I', 'Talento', 'Fisica I'});
    // l'esito di Fisica I passa alla versione di GYT
    expect(v['Fisica I']!.grade, 30);
    expect(v['Fisica I']!.status, ExamStatus.passed);
    // Reti (con il voto) resta nel database, nascosta; Basi di dati (senza
    // dati) è eliminata
    final names = [for (final c in await s.courses.all()) c.name];
    expect(names, contains('Reti'));
    expect(names, isNot(contains('Basi di dati')));

    await PathSetupService(s).changeCurriculum(null);
    v = await _visible(s);
    expect(v.keys.toSet(), {
      'Analisi matematica I',
      'Reti',
      'Basi di dati',
      'Fisica I',
    });
    expect(v['Reti']!.grade, 27);
    expect(v['Fisica I']!.grade, 30);
  });

  test('archiviati da un cambio di percorso precedente: nascosti', () async {
    final s = await _services();
    final v = await _visible(s);
    // come facevano le versioni precedenti: l'insegnamento del vecchio
    // percorso archiviato (e quindi ancora visibile, perché obbligatorio)
    final reti = (await s.courses.all()).firstWhere((c) => c.name == 'Reti');
    await _grade(s, v['Reti']!, 24);
    await s.database.db.update(
      'courses',
      {'status': 'archived'},
      where: 'id = ?',
      whereArgs: [reti.id],
    );
    await PathSetupService(s).changeCurriculum('Grow Your Talents');
    expect((await _visible(s)).keys, isNot(contains('Reti')));
  });

  test('esito passato una volta sola: tolto dopo, non torna', () async {
    final s = await _services();
    await _grade(s, (await _visible(s))['Fisica I']!, 30);
    await PathSetupService(s).changeCurriculum('Grow Your Talents');
    final fisica = (await _visible(s))['Fisica I']!;
    expect(fisica.grade, 30);
    // lo studente toglie l'esito passato; un nuovo import non lo rimette
    await s.exams.update(
      fisica.copyWith(status: ExamStatus.planned, clearGrade: true),
    );
    await PathSetupService(s).importPlan(s.profile.value!, remote: false);
    final dopo = (await _visible(s))['Fisica I']!;
    expect(dopo.grade, isNull);
    expect(dopo.status, ExamStatus.planned);
  });
}
