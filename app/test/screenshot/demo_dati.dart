// Dati dimostrativi per registrare i video di UniNotes sull'app vera (pacchetto
// «popolamento»): si esportano in un backup JSON che si importa con
// Impostazioni → Esporta/importa dati → Importa dati (.json).
//
// Coerenti con i copioni (privato/social/copioni_video):
// - L01, L02 e L07: tre esami superati con 27, 24 e 30 e lode da 6, 12 e 9 CFU
//   (media ponderata 26,67, aritmetica 27, base di laurea 97,8);
// - L02: due prove nella Home, una «Da prenotare» e una «Prenotato», e una
//   prova in itinere superata;
// - L11: almeno due settimane di sessioni, obiettivo di oggi raggiunto e una
//   serie di giorni consecutivi.
// Ateneo vero (Politecnico di Torino, nell'elenco pubblico dell'app) con il
// corso «Ingegneria Informatica» inserito a mano: nessun docente, aule
// generiche, nessun dato attribuito all'ateneo.
import 'dart:math';

import 'package:university_notes/core/catalog/catalog_models.dart';
import 'package:university_notes/core/catalog/path_setup.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/models/book.dart';
import 'package:university_notes/models/course.dart';
import 'package:university_notes/models/exam.dart';
import 'package:university_notes/models/study.dart';

const kAteneoDemo = Ateneo(
  id: 'polito',
  nome: 'Politecnico di Torino',
  sigla: 'PoliTO',
  tipo: TipoAteneo.statale,
  regioni: ['Piemonte'],
  sedi: [SedeAteneo(regione: 'Piemonte', citta: 'Torino')],
);

class _C {
  const _C(this.nome, this.anno, this.sem, this.cfu);
  final String nome;
  final int anno;
  final String sem;
  final double cfu;
}

/// Piano di Ingegneria Informatica (inventato, nomi comuni a molti corsi).
const kPianoDemo = <_C>[
  _C('Analisi matematica I', 1, '1', 12),
  _C('Programmazione', 1, '1', 6),
  _C('Fisica generale', 1, '1', 8),
  _C('Algoritmi e strutture dati', 1, '2', 9),
  _C('Algebra lineare e geometria', 1, '2', 8),
  _C('Lingua inglese', 1, '2', 3),
  _C('Basi di dati', 2, '1', 8),
  _C('Architettura degli elaboratori', 2, '1', 8),
  _C('Calcolo delle probabilità', 2, '1', 6),
  _C('Sistemi operativi', 2, '2', 8),
  _C('Reti di calcolatori', 2, '2', 8),
  _C('Ingegneria del software', 2, '2', 8),
  _C('Intelligenza artificiale', 3, '1', 8),
  _C('Sicurezza informatica', 3, '2', 6),
];

DateTime _giorno(int offset) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day + offset);
}

/// Riempie un profilo vuoto con i dati dimostrativi. [oggi] serve solo per
/// le sessioni di oggi (di mattina presto, così sono già passate quando si
/// registra).
Future<void> riempiDemo(AppServices s) async {
  await PathSetupService(s).apply(
    const PathSelection(
      ateneo: kAteneoDemo,
      tipo: TipoCorso.l,
      manualName: 'Ingegneria Informatica',
      manualClass: 'L-8',
      manualDuration: 3,
      year: 2,
    ),
    now: DateTime.now(),
    remote: false,
  );
  await s.loadProfile();
  final profile = s.profile.value!;
  final ids = <String, int>{};
  for (final c in kPianoDemo) {
    ids[c.nome] = await s.courses.insert(
      Course(
        name: c.nome,
        universityId: kAteneoDemo.id,
        degreeId: profile.degreeId,
        year: c.anno,
        semester: c.sem,
        cfu: c.cfu,
        mandatory: true,
      ),
    );
  }

  // --- tre esami superati (L01, L02, L07)
  for (final e in <(String, int, bool, int)>[
    ('Analisi matematica I', 24, false, -330),
    ('Programmazione', 27, false, -310),
    ('Algoritmi e strutture dati', 30, true, -150),
  ]) {
    await s.exams.save(
      Exam(
        courseId: ids[e.$1]!,
        date: _giorno(e.$4),
        time: '09:00',
        status: ExamStatus.passed,
        grade: e.$2,
        laude: e.$3,
        location: 'Aula 1',
        examType: 'scritto+orale',
      ),
    );
  }

  // --- prossime prove: una prenotata e una da prenotare (L02)
  await s.exams.save(
    Exam(
      courseId: ids['Fisica generale']!,
      date: _giorno(12),
      time: '09:30',
      status: ExamStatus.booked,
      location: 'Aula 3',
      examType: 'scritto',
      topics: 'Cinematica, dinamica del punto, lavoro ed energia, '
          'termodinamica.',
    ),
  );
  await s.exams.save(
    Exam(
      courseId: ids['Algebra lineare e geometria']!,
      date: _giorno(26),
      time: '14:00',
      status: ExamStatus.planned,
      location: 'Aula 5',
      examType: 'scritto+orale',
    ),
  );
  await s.exams.save(
    Exam(
      courseId: ids['Basi di dati']!,
      date: _giorno(48),
      time: '10:00',
      status: ExamStatus.planned,
      location: 'Laboratorio 2',
      examType: 'scritto+orale',
    ),
  );
  await s.exams.save(
    Exam(
      courseId: ids['Architettura degli elaboratori']!,
      date: _giorno(55),
      time: '09:00',
      status: ExamStatus.planned,
      location: 'Aula 2',
      examType: 'scritto',
    ),
  );
  // prove in itinere: una superata, una prenotata
  await s.exams.save(
    Exam(
      courseId: ids['Basi di dati']!,
      kind: ExamKind.midterm,
      title: 'Prova di SQL',
      date: _giorno(-9),
      time: '15:00',
      status: ExamStatus.passed,
      grade: 27,
      location: 'Laboratorio 2',
      examType: 'quiz',
    ),
  );
  await s.exams.save(
    Exam(
      courseId: ids['Calcolo delle probabilità']!,
      kind: ExamKind.midterm,
      title: 'Prova in itinere',
      date: _giorno(16),
      time: '14:00',
      status: ExamStatus.booked,
      location: 'Aula 4',
      examType: 'scritto',
      topics: 'Probabilità condizionata, Bayes, variabili aleatorie discrete.',
    ),
  );

  // L05 e L08: esami del secondo semestre con «Data da aggiungere»
  for (final corso in ['Sistemi operativi', 'Reti di calcolatori']) {
    await s.exams.save(
      Exam(
        courseId: ids[corso]!,
        status: ExamStatus.planned,
        examType: 'scritto+orale',
      ),
    );
  }
  // L05: prova di ieri senza esito → «Com'è andata?» (oggi alle 18, con le
  // notifiche attive)
  await s.exams.save(
    Exam(
      courseId: ids['Lingua inglese']!,
      date: _giorno(-1),
      time: '10:00',
      status: ExamStatus.booked,
      location: 'Aula 6',
      examType: 'scritto',
    ),
  );
  // tema scuro (l'importazione sostituisce le impostazioni)
  await s.settings.set('theme_mode', 'dark');

  await _studio(s, ids);
  await _libri(s, ids);
}

Future<void> _studio(AppServices s, Map<String, int> ids) async {
  final piano = <String, List<(String, List<(String, TopicStatus)>)>>{
    'Basi di dati': [
      (
        'Modello relazionale e SQL',
        [
          ('Algebra relazionale', TopicStatus.completed),
          ('SQL: interrogazioni', TopicStatus.completed),
          ('SQL: join e raggruppamenti', TopicStatus.partial),
          ('Normalizzazione', TopicStatus.inProgress),
        ],
      ),
      (
        'Progettazione',
        [
          ('Modello entità-relazione', TopicStatus.completed),
          ('Progettazione logica', TopicStatus.notStarted),
          ('Transazioni e concorrenza', TopicStatus.notStarted),
        ],
      ),
    ],
    'Architettura degli elaboratori': [
      (
        'Linguaggio macchina',
        [
          ('Istruzioni RISC-V', TopicStatus.completed),
          ('Formati delle istruzioni', TopicStatus.toReview),
          ('Chiamate di procedura', TopicStatus.partial),
        ],
      ),
      (
        'Processore',
        [
          ('Percorso dei dati', TopicStatus.inProgress),
          ('Pipeline e hazard', TopicStatus.notStarted),
          ('Gerarchia di memoria', TopicStatus.notStarted),
        ],
      ),
    ],
    'Calcolo delle probabilità': [
      (
        'Probabilità discreta',
        [
          ('Spazi di probabilità', TopicStatus.completed),
          ('Probabilità condizionata e Bayes', TopicStatus.partial),
          ('Variabili aleatorie discrete', TopicStatus.notStarted),
        ],
      ),
    ],
    // L05: Analisi matematica I divisa in moduli; L06: Algoritmi con argomenti
    'Analisi matematica I': [
      (
        'Limiti e continuità',
        [
          ('Limiti di successioni', TopicStatus.completed),
          ('Limiti di funzioni', TopicStatus.completed),
          ('Funzioni continue', TopicStatus.completed),
        ],
      ),
      (
        'Calcolo differenziale',
        [
          ('Derivate', TopicStatus.completed),
          ('Studio di funzione', TopicStatus.toReview),
        ],
      ),
      (
        'Calcolo integrale',
        [
          ('Integrali indefiniti', TopicStatus.completed),
          ('Integrali definiti', TopicStatus.completed),
        ],
      ),
    ],
    'Algoritmi e strutture dati': [
      (
        'Strutture dati',
        [
          ('Alberi binari di ricerca', TopicStatus.completed),
          ('Alberi AVL', TopicStatus.toReview),
          ('Heap e code di priorità', TopicStatus.completed),
        ],
      ),
      (
        'Grafi',
        [
          ('Visite in ampiezza e in profondità', TopicStatus.completed),
          ('Cammini minimi', TopicStatus.toReview),
        ],
      ),
    ],
    // secondo semestre: contenuti anche dopo marzo
    'Sistemi operativi': [
      (
        'Processi e thread',
        [
          ('Processi', TopicStatus.notStarted),
          ('Scheduling', TopicStatus.notStarted),
          ('Sincronizzazione', TopicStatus.notStarted),
        ],
      ),
      (
        'Memoria',
        [
          ('Paginazione', TopicStatus.notStarted),
          ('Memoria virtuale', TopicStatus.notStarted),
        ],
      ),
    ],
    'Reti di calcolatori': [
      (
        'Livelli e protocolli',
        [
          ('Modello a livelli', TopicStatus.notStarted),
          ('TCP e UDP', TopicStatus.notStarted),
          ('Instradamento IP', TopicStatus.notStarted),
        ],
      ),
    ],
    'Fisica generale': [
      (
        'Meccanica',
        [
          ('Cinematica', TopicStatus.completed),
          ('Dinamica del punto', TopicStatus.toReview),
          ('Lavoro ed energia', TopicStatus.inProgress),
        ],
      ),
      (
        'Termodinamica',
        [
          ('Primo principio', TopicStatus.notStarted),
          ('Secondo principio', TopicStatus.notStarted),
        ],
      ),
    ],
  };
  final topicIds = <String, List<int>>{};
  for (final e in piano.entries) {
    var m = 0;
    for (final mod in e.value) {
      final mid = await s.study.insertModule(
        StudyModule(courseId: ids[e.key]!, name: mod.$1, sort: m++),
      );
      var t = 0;
      for (final top in mod.$2) {
        final done = top.$2 == TopicStatus.completed;
        final id = await s.study.insertTopic(
          Topic(
            moduleId: mid,
            name: top.$1,
            status: top.$2,
            theoryDone: done || top.$2 == TopicStatus.partial,
            exercisesDone: done,
            reviewDone: done && t == 0,
            sort: t++,
          ),
        );
        (topicIds[e.key] ??= []).add(id);
      }
    }
  }

  // sessioni degli ultimi 45 giorni; gli ultimi 9 giorni tutti con almeno
  // una sessione (serie), oggi 70 minuti di mattina presto (anello pieno)
  final r = Random(11);
  // sessioni solo sugli insegnamenti in corso o da preparare
  const corsi = [
    'Basi di dati',
    'Architettura degli elaboratori',
    'Calcolo delle probabilità',
    'Fisica generale',
  ];
  const tipi = [
    ActivityType.theory,
    ActivityType.exercises,
    ActivityType.review,
    ActivityType.reading,
  ];
  Future<void> sessione(String corso, DateTime inizio, int minuti, int k) {
    final t = topicIds[corso]!;
    return s.study.insertSession(
      StudySession(
        courseId: ids[corso],
        topicId: t[r.nextInt(t.length)],
        start: inizio,
        end: inizio.add(Duration(minutes: minuti)),
        durationMinutes: minuti,
        activityType: tipi[k % tipi.length],
        focus: k.isEven,
        plannedMinutes: minuti,
      ),
    );
  }

  // oggi: 40 + 30 minuti tra le 6:30 e le 7:45
  await sessione('Basi di dati', _giorno(0).add(const Duration(hours: 6, minutes: 30)), 40, 0);
  await sessione(
    'Calcolo delle probabilità',
    _giorno(0).add(const Duration(hours: 7, minutes: 15)),
    30,
    1,
  );
  // serie: i 7 giorni prima di oggi raggiungono tutti l'obiettivo di 60 minuti
  for (var d = 1; d <= 7; d++) {
    final giorno = _giorno(-d);
    await sessione(corsi[d % corsi.length], giorno.add(const Duration(hours: 9)), 45, d);
    await sessione(
      corsi[(d + 1) % corsi.length],
      giorno.add(const Duration(hours: 16, minutes: 30)),
      30,
      d + 1,
    );
  }
  for (var d = 8; d < 45; d++) {
    final giorno = _giorno(-d);
    // dopo la serie, un giorno su sei di riposo
    if (d > 9 && d % 6 == 0) continue;
    final n = d <= 14 ? 1 + r.nextInt(2) : (r.nextInt(3) == 0 ? 0 : 1);
    for (var k = 0; k < (d <= 9 ? max(1, n) : n); k++) {
      final corso = corsi[(d + k * 2 + r.nextInt(2)) % corsi.length];
      final minuti = [30, 45, 50, 60, 75, 90, 25][r.nextInt(7)];
      final inizio = giorno.add(
        Duration(hours: 9 + k * 5, minutes: r.nextInt(40)),
      );
      await sessione(corso, inizio, minuti, d + k);
    }
  }
}

Future<void> _libri(AppServices s, Map<String, int> ids) async {
  var n = 0;
  Future<void> libro(
    String corso,
    String titolo,
    String autori,
    String editore,
    int anno,
    BookFormat formato,
    BookOwnership possesso, {
    bool? obbligatorio,
    CatalogChoice? scelta,
    bool dalCatalogo = true,
  }) async {
    await s.books.insert(
      Book(
        externalId: dalCatalogo ? 'demo:${n++}' : null,
        courseId: ids[corso],
        title: titolo,
        author: autori,
        publisher: editore,
        year: anno,
        format: formato,
        ownership: possesso,
        required: obbligatorio,
        catalogChoice: scelta,
        physicalLocation: formato == BookFormat.paper &&
                possesso == BookOwnership.owned
            ? 'Scaffale della camera'
            : null,
      ),
    );
  }

  // Solo riferimenti bibliografici: nessun file allegato.
  await libro('Basi di dati', 'Basi di dati', 'Atzeni, Ceri, Paraboschi, Torlone',
      'McGraw-Hill', 2018, BookFormat.paper, BookOwnership.owned,
      obbligatorio: true, scelta: CatalogChoice.kept);
  await libro('Basi di dati', 'Sistemi di basi di dati: fondamenti',
      'Elmasri, Navathe', 'Pearson', 2011, BookFormat.paper,
      BookOwnership.wanted, obbligatorio: false);
  await libro('Architettura degli elaboratori',
      'Struttura e progetto dei calcolatori', 'Patterson, Hennessy',
      'Zanichelli', 2022, BookFormat.paper, BookOwnership.borrowed,
      obbligatorio: true, scelta: CatalogChoice.kept);
  await libro('Architettura degli elaboratori', 'Architettura dei calcolatori',
      'Tanenbaum, Austin', 'Pearson', 2013, BookFormat.paper,
      BookOwnership.wanted, obbligatorio: null);
  await libro('Calcolo delle probabilità', 'Calcolo delle probabilità',
      'Sheldon M. Ross', 'Apogeo', 2013, BookFormat.paper,
      BookOwnership.wanted, obbligatorio: true);
  await libro('Calcolo delle probabilità', 'Probabilità e statistica per l\'ingegneria e le scienze',
      'Ross', 'Apogeo', 2015, BookFormat.paper, BookOwnership.unavailable,
      obbligatorio: false, scelta: CatalogChoice.removed);
  await libro('Fisica generale', 'Fisica 1: meccanica e termodinamica',
      'Mazzoldi, Nigro, Voci', 'EdiSES', 2020, BookFormat.paper,
      BookOwnership.owned, obbligatorio: true, scelta: CatalogChoice.kept);
  await libro('Sistemi operativi', 'Sistemi operativi',
      'Silberschatz, Galvin, Gagne', 'Pearson', 2019, BookFormat.paper,
      BookOwnership.wanted, obbligatorio: true);
  await libro('Analisi matematica I', 'Analisi matematica 1',
      'Bramanti, Pagani, Salsa', 'Zanichelli', 2014, BookFormat.paper,
      BookOwnership.sold, obbligatorio: true, scelta: CatalogChoice.kept);
  await libro('Programmazione',
      'Il linguaggio C: fondamenti e tecniche di programmazione',
      'Kernighan, Ritchie', 'Pearson', 2004, BookFormat.paper,
      BookOwnership.owned, obbligatorio: false, dalCatalogo: false);
}
