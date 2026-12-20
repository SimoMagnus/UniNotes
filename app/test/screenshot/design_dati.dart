// Dati per i giri di design e usabilità (sessione «Design e UX»): la quantità
// vera di uno studente di triennale al secondo anno (18 corsi, 12 esami
// superati, 120 fra appunti e registrazioni — o molte di più — e 30 libri),
// con i valori difficili di azienda-app (real-use.md §2): nomi di una lettera
// e di 60 caratteri, accenti, apostrofi, emoji, due cose con lo stesso nome,
// conteggi 0, 1, 2, 21. Tutto inventato, nessun dato personale; serve solo
// ai test (UNINOTES_SCREENSHOT_DATI=reale|pesante|vuoto).
import 'package:university_notes/core/catalog/path_setup.dart';
import 'package:university_notes/core/catalog/catalog_models.dart';
import 'package:university_notes/core/constants/enums.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/features/notes/notes_store.dart';
import 'package:university_notes/models/book.dart';
import 'package:university_notes/models/course.dart';
import 'package:university_notes/models/exam.dart';

import 'portfolio_dati.dart';

/// Solo il percorso, nessun corso, esame, appunto o libro: l'app al primo
/// giorno dopo l'onboarding.
Future<void> riempiVuoto(AppServices s) async {
  await PathSetupService(s).apply(
    const PathSelection(
      ateneo: kAteneoFinto,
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
}

DateTime _giorno(int offset) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day).add(Duration(days: offset));
}

DateTime _alle(int giorniFa, int h, int m) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day - giorniFa, h, m);
}

/// I dati del portfolio portati alla quantità vera: [voci] fra appunti e
/// registrazioni in tutto (120 di solito, 600 per la prova pesante).
Future<void> riempiReale(AppServices s, {int voci = 120}) async {
  await riempiPortfolio(s);
  final profile = s.profile.value!;
  final uni = kAteneoFinto.id;

  // --- 3 corsi in più (15 → 18), uno dal nome lunghissimo
  const nuovi = <(String, int, String, double, String)>[
    ('Elettrotecnica', 1, '2', 6, 'Prof. Moretti'),
    ('Economia e organizzazione aziendale', 1, '2', 6, "Prof.ssa D'Angelo"),
    (
      'Fondamenti di automatica e controllo dei sistemi dinamici',
      1,
      '1',
      9,
      'Prof. Àlvarez Núñez',
    ),
  ];
  for (final c in nuovi) {
    await s.courses.insert(
      Course(
        name: c.$1,
        universityId: uni,
        degreeId: profile.degreeId,
        year: c.$2,
        semester: c.$3,
        cfu: c.$4,
        teacher: c.$5,
        mandatory: true,
      ),
    );
  }
  final corsi = await s.courses.all();
  Course corso(String n) => corsi.firstWhere((c) => c.name == n);

  // --- 6 esami superati in più (6 → 12): i 3 nuovi del primo anno e 3 del
  // secondo dati in anticipo (corsi senza prove già in calendario)
  const superati = <(String, int, bool, int)>[
    ('Elettrotecnica', 28, false, -110),
    ('Economia e organizzazione aziendale', 30, true, -100),
    ('Fondamenti di automatica e controllo dei sistemi dinamici', 18, false, -90),
    ('Sistemi operativi', 23, false, -40),
    ('Reti di calcolatori', 21, false, -30),
    ('Ingegneria del software', 30, false, -21),
  ];
  for (final e in superati) {
    await s.exams.save(
      Exam(
        courseId: corso(e.$1).id!,
        date: _giorno(e.$4),
        time: '09:00',
        status: ExamStatus.passed,
        grade: e.$2,
        laude: e.$3,
        location: 'Aula Magna',
        examType: 'scritto',
      ),
    );
  }

  // --- appunti e registrazioni fino a [voci] (il portfolio ne ha 6)
  const titoliDifficili = <String>[
    'X',
    'Esercitazione del lunedì sulle trasformate di Laplace e Fourier',
    "L'equazione di Schrödinger spiegata male (ripasso)",
    'Ripasso 📚 prima dell’esame',
    'Supercalifragilistichespiralidosotitolosenzaspazi_versione_definitiva',
    'Appunti',
    'Appunti',
  ];
  final elenco = [for (final c in corsi) c]
    ..sort((a, b) => a.name.compareTo(b.name));
  var fatte = 6;
  var i = 0;
  while (fatte < voci) {
    final c = elenco[i % elenco.length];
    if (i % 4 == 3) {
      await scriviLezione(
        s,
        c,
        Lezione(
          c.name,
          _alle(1 + (i % 90), 9 + (i % 8), (i * 7) % 60),
          Duration(minutes: 45 + (i % 4) * 15),
          const [
            (0, 'Riprendiamo da dove eravamo rimasti la volta scorsa.'),
            (12, 'Vediamo un esempio completo alla lavagna.'),
          ],
          'Lezione di ripasso con esempi.',
        ),
        conRiassunto: i % 8 == 3,
      );
    } else {
      final t = i < titoliDifficili.length
          ? titoliDifficili[i]
          : 'Lezione ${i ~/ elenco.length + 1} · ${c.name}';
      await s.notes.writeText(
        c,
        NoteFolder.notes,
        t,
        '# $t\n\nDefinizioni, esempi ed esercizi da rifare.\n',
      );
    }
    fatte++;
    i++;
  }

  // --- libri fino a 30 (il portfolio ne ha 10)
  final formati = [BookFormat.paper, BookFormat.pdf, BookFormat.ebook];
  final possessi = [
    BookOwnership.owned,
    BookOwnership.wanted,
    BookOwnership.borrowed,
  ];
  for (var k = 0; k < 20; k++) {
    final c = elenco[(k * 5) % elenco.length];
    await s.books.insert(
      Book(
        courseId: c.id,
        title: k == 0
            ? 'Manuale completo di esercizi svolti e commentati per il corso'
            : 'Eserciziario di ${c.name}',
        author: k == 1 ? 'A' : 'Rossi, Bianchi, Verdi',
        publisher: 'Editore di Esempio',
        year: 2010 + k % 15,
        format: formati[k % 3],
        // digitali «da prendere»: un digitale posseduto vorrebbe il suo file
        ownership: formati[k % 3] == BookFormat.paper
            ? possessi[k % 3]
            : BookOwnership.wanted,
        required: k.isEven,
      ),
    );
  }
}
