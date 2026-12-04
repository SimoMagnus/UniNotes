/// Segnalazioni dei dati mancanti senza backend: l'app apre una mail
/// precompilata all'indirizzo di assistenza (prima: una issue su GitHub,
/// non più raggiungibile dal 14/11/2026).
library;

import '../../models/course.dart';
import '../academic/student_profile.dart';

/// Indirizzo di assistenza che riceve le segnalazioni.
const String kSupportEmail = 'uninotes-supporto@googlegroups.com';

enum ContributionKind {
  books(
    'Libri mancanti',
    'Libri (titolo, autori, editore, anno, ISBN, '
        'obbligatorio o consigliato)',
  ),
  examDates(
    'Date d\'esame',
    'Date d\'esame (appello o prova in itinere: data, '
        'ora, aula, modalità)',
  );

  const ContributionKind(this.title, this.template);
  final String title;
  final String template;
}

/// Mail `mailto:<assistenza>?subject=…&body=…` con ateneo, corso,
/// insegnamento e anno già compilati.
Uri contributionMailUrl({
  required ContributionKind kind,
  StudentProfile? profile,
  Course? course,
  int? year,
}) {
  final who = course?.name ?? profile?.degreeName ?? 'corso';
  final uni = profile?.universityLabel;
  final title = '${kind.title}: $who${uni == null ? '' : ' ($uni)'}';
  final aa = (profile != null && year != null)
      ? profile.academicYearOf(year).label
      : null;
  final lines = <String>[
    if (profile != null)
      '- Ateneo: ${profile.universityName} (${profile.universityId})',
    if (profile != null)
      '- Corso: ${profile.degreeName} (${profile.degreeId}'
          '${profile.classCode == null ? '' : ', classe ${profile.classCode}'})',
    if (course != null)
      '- Insegnamento: ${course.name}'
          '${course.code == null ? '' : ' (codice ${course.code})'}'
          '${course.externalId == null ? '' : ' ${course.externalId}'}',
    if (year != null) '- Anno: $year° anno${aa == null ? '' : ' · $aa'}',
    '',
    '${kind.template}:',
    '',
    '- ',
    '',
    'Fonte: link alla pagina ufficiale (programma, syllabus, calendario esami):',
    '',
  ];
  // %20 e non «+» per gli spazi: i programmi di posta non decodificano «+»
  final query =
      'subject=${Uri.encodeComponent(title)}'
      '&body=${Uri.encodeComponent(lines.join('\n'))}';
  return Uri.parse('mailto:$kSupportEmail?$query');
}
