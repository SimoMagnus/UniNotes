/// Enumerazioni di dominio. Il valore `key` è quello salvato in SQLite,
/// `label` quello mostrato in UI.
library;

import '../i18n/lang.dart';

mixin KeyedEnum {
  String get key;
  String get label;
}

T enumFromKey<T extends KeyedEnum>(List<T> values, String? key, T fallback) {
  if (key == null) return fallback;
  for (final v in values) {
    if (v.key == key) return v;
  }
  return fallback;
}

/// Stato di un insegnamento. Tutti tranne «Archiviato» li calcola l'app
/// (core/academic/course_status_sync.dart) da anno e semestre del piano,
/// anno che frequenti e data di oggi, ed esami superati.
enum CourseStatus with KeyedEnum {
  active(
    'active',
    'In corso',
    'Active',
    'Lezioni in questo semestre dell\'anno che frequenti',
    'Lectures this semester of the year you attend',
  ),
  toTake(
    'to_take',
    'Da sostenere',
    'To take',
    'Lezioni finite, esame non ancora superato',
    'Lectures finished, exam not passed yet',
  ),
  toComplete(
    'to_complete',
    'Da completare',
    'To complete',
    'Anno prima che usassi l\'app: indica in Esami → Anni precedenti se '
        'l\'hai già sostenuto',
    'Year before you started using the app: say in Exams → Previous years '
        'whether you already took it',
  ),
  upcoming(
    'upcoming',
    'Non ancora iniziato',
    'Not started yet',
    'Lezioni in un semestre o anno successivo',
    'Lectures in a later semester or year',
  ),
  completed(
    'completed',
    'Superato',
    'Passed',
    'Esame finale superato',
    'Final exam passed',
  ),
  archived(
    'archived',
    'Archiviato',
    'Archived',
    'Nascosto da elenchi e medie (scelto da te)',
    'Hidden from lists and averages (your choice)',
  );

  const CourseStatus(
    this.key,
    this._labelIt,
    this._labelEn,
    this._descriptionIt,
    this._descriptionEn,
  );
  @override
  final String key;
  final String _labelIt;
  final String _labelEn;
  final String _descriptionIt;
  final String _descriptionEn;

  @override
  String get label => tr(_labelIt, _labelEn);

  /// Perché l'insegnamento ha questo stato.
  String get description => tr(_descriptionIt, _descriptionEn);

  static CourseStatus fromKey(String? k) =>
      enumFromKey(values, k, CourseStatus.active);
}

enum EventType with KeyedEnum {
  lecture('lecture', 'Lezione', 'Lecture'),
  examWindow('exam_window', 'Esame disponibile', 'Exam available'),
  event('event', 'Evento universitario', 'University event'),
  studyPlan('study_plan', 'Studio pianificato', 'Planned study'),
  deadline('deadline', 'Scadenza', 'Deadline');

  const EventType(this.key, this._labelIt, this._labelEn);
  @override
  final String key;
  final String _labelIt;
  final String _labelEn;

  @override
  String get label => tr(_labelIt, _labelEn);

  static EventType fromKey(String? k) =>
      enumFromKey(values, k, EventType.event);
}

enum ExamKind with KeyedEnum {
  finalExam('final', 'Esame finale', 'Final exam'),
  midterm('midterm', 'Prova in itinere o esonero', 'Midterm or partial exam');

  const ExamKind(this.key, this._labelIt, this._labelEn);
  @override
  final String key;
  final String _labelIt;
  final String _labelEn;

  @override
  String get label => tr(_labelIt, _labelEn);

  static ExamKind fromKey(String? k) =>
      enumFromKey(values, k, ExamKind.finalExam);
}

enum ExamStatus with KeyedEnum {
  /// Segnata nell'app ma non ancora prenotata. Lo stato «Pianificato» non
  /// esiste più (un esame segnato è già pianificato): la chiave storica
  /// 'planned' resta nel database, l'etichetta è «Da prenotare».
  planned('planned', 'Da prenotare', 'To book'),
  booked('booked', 'Prenotato', 'Booked'),
  taken('taken', 'Sostenuto', 'Taken'),
  passed('passed', 'Superato', 'Passed'),
  failed('failed', 'Non superato', 'Not passed'),
  cancelled('cancelled', 'Annullato', 'Canceled'),

  /// Esame di un anno prima dell'anno di partenza (l'anno di corso indicato
  /// quando lo studente ha iniziato a usare l'app) mai compilato: non è un
  /// arretrato, non è tra le prove da sostenere, non conta in medie, CFU e
  /// statistiche finché lo studente non dice se l'ha sostenuto (Esami →
  /// Anni precedenti).
  toComplete('to_complete', 'Da completare', 'To complete');

  const ExamStatus(this.key, this._labelIt, this._labelEn);
  @override
  final String key;
  final String _labelIt;
  final String _labelEn;

  @override
  String get label => tr(_labelIt, _labelEn);

  static ExamStatus fromKey(String? k) =>
      enumFromKey(values, k, ExamStatus.planned);

  bool get isPending => this == planned || this == booked;

  /// Esame degli anni precedenti ancora da compilare (vedi [toComplete]).
  bool get isToComplete => this == toComplete;
}

enum TopicStatus with KeyedEnum {
  notStarted('not_started', 'Non iniziato', 'Not started', 0),
  inProgress('in_progress', 'In corso', 'In progress', 0.4),
  partial('partial', 'Parzialmente completato', 'Partly completed', 0.7),
  completed('completed', 'Completato', 'Completed', 1),
  toReview('to_review', 'Da ripassare', 'To review', 0.85);

  const TopicStatus(
    this.key,
    this._labelIt,
    this._labelEn,
    this.progressWeight,
  );
  @override
  final String key;
  final String _labelIt;
  final String _labelEn;

  @override
  String get label => tr(_labelIt, _labelEn);

  /// Contributo dell'argomento al progresso percentuale del corso.
  final double progressWeight;

  static TopicStatus fromKey(String? k) =>
      enumFromKey(values, k, TopicStatus.notStarted);
}

enum ActivityType with KeyedEnum {
  theory('theory', 'Teoria', 'Theory'),
  exercises('exercises', 'Esercizi', 'Exercises'),
  review('review', 'Ripasso', 'Review'),
  reading('reading', 'Lettura', 'Reading'),
  simulation('simulation', 'Simulazione', 'Simulation'),
  other('other', 'Altro', 'Other');

  const ActivityType(this.key, this._labelIt, this._labelEn);
  @override
  final String key;
  final String _labelIt;
  final String _labelEn;

  @override
  String get label => tr(_labelIt, _labelEn);

  static ActivityType fromKey(String? k) =>
      enumFromKey(values, k, ActivityType.other);
}

enum BookFormat with KeyedEnum {
  paper('paper', 'Cartaceo', 'Paper'),
  ebook('ebook', 'Ebook', 'Ebook'),
  pdf('pdf', 'PDF', 'PDF'),
  other('other', 'Altro', 'Other');

  const BookFormat(this.key, this._labelIt, this._labelEn);
  @override
  final String key;
  final String _labelIt;
  final String _labelEn;

  @override
  String get label => tr(_labelIt, _labelEn);

  static BookFormat fromKey(String? k) {
    switch (k) {
      case 'cartaceo':
        return paper;
    }
    return enumFromKey(values, k, BookFormat.other);
  }
}

enum BookOwnership with KeyedEnum {
  owned('owned', 'Posseduto', 'Owned'),
  borrowed('borrowed', 'Preso in prestito', 'Borrowed'),
  wanted('wanted', 'Da procurare', 'To get'),
  sold('sold', 'Venduto', 'Sold'),
  unavailable('unavailable', 'Non disponibile', 'Unavailable');

  const BookOwnership(this.key, this._labelIt, this._labelEn);
  @override
  final String key;
  final String _labelIt;
  final String _labelEn;

  @override
  String get label => tr(_labelIt, _labelEn);

  static BookOwnership fromKey(String? k) =>
      enumFromKey(values, k, BookOwnership.wanted);
}

enum MaterialKind with KeyedEnum {
  lecture('lecture', 'Lezioni', 'Lectures'),
  examText('exam_text', 'Testi d\'esame', 'Exam papers'),
  exercise('exercise', 'Esercitazioni', 'Exercise sessions'),
  notice('notice', 'Avvisi', 'Notices'),
  other('other', 'Altro', 'Other');

  const MaterialKind(this.key, this._labelIt, this._labelEn);
  @override
  final String key;
  final String _labelIt;
  final String _labelEn;

  @override
  String get label => tr(_labelIt, _labelEn);

  static MaterialKind fromKey(String? k) =>
      enumFromKey(values, k, MaterialKind.other);
}
