import '../academic/student_profile.dart' show previousYearsLabel;
import '../constants/build_flags.dart';
import '../i18n/lang.dart';
import 'agenda.dart';
import 'notification_prefs.dart';

/// Tipi di notifica: ognuno ha il suo canale Android (nome in italiano,
/// visibile nelle impostazioni di sistema) e un interruttore nell'app.
enum NotificationType {
  exam(
    'prove',
    'Prove in arrivo',
    'Upcoming exams and tests',
    'Esami, prove in itinere ed esoneri',
    'Exams, midterms and partial exams',
  ),
  session(
    'sessioni',
    'Inizio sessione d\'esame',
    'Exam session start',
    'Il giorno prima dell\'inizio di ogni sessione',
    'The day before each session starts',
  ),
  outcome(
    'esiti',
    'Esito delle prove',
    'Test results',
    'Il giorno dopo una prova, per registrare voto o esito',
    'The day after a test, to record the grade or result',
  ),
  link(
    'collegamenti',
    'Collegamenti interrotti',
    'Broken connections',
    'OneDrive, Google Drive o calendario da ricollegare',
    'OneDrive, Google Drive or calendar to reconnect',
  ),
  recording(
    'registratore',
    'Registratore delle lezioni',
    'Lecture recorder',
    'Avvisi sulla registrazione in corso (es. app ridotta nell\'area di '
        'notifica)',
    'Alerts about the recording in progress (e.g. app minimized to the '
        'notification area)',
  ),
  focus(
    'focus',
    'Sessione Focus in corso',
    'Focus session in progress',
    'Tempo restante della sessione di concentrazione',
    'Time left in the focus session',
  ),
  focusAlert(
    'focus_avvisi',
    'Pause e fine della sessione Focus',
    'Breaks and end of the Focus session',
    'Avviso con suono quando inizia o finisce una pausa e a fine sessione',
    'Alert with sound when a break starts or ends and at the end of the session',
  ),
  review(
    'recensione',
    'Richiesta di recensione',
    'Review request',
    'Al massimo una richiesta, solo se l\'app ti è utile',
    'At most one request, only if the app is useful to you',
  ),
  donation(
    'sostegno',
    'Sostieni il progetto',
    'Support the project',
    'Invito facoltativo a sostenere UniNotes',
    'Optional invitation to support UniNotes',
  ),
  previousYears(
    'anni_precedenti',
    'Esami degli anni precedenti',
    'Exams from previous years',
    'Promemoria per indicare gli esami sostenuti prima di usare l\'app (al '
        'massimo due)',
    'Reminder to mark the exams you took before using the app (at most '
        'two)',
  );

  const NotificationType(
    this.channelId,
    this._nameIt,
    this._nameEn,
    this._descIt,
    this._descEn,
  );
  final String channelId;
  final String _nameIt;
  final String _nameEn;
  final String _descIt;
  final String _descEn;

  /// Nome del canale mostrato all'utente.
  String get channelName => tr(_nameIt, _nameEn);

  /// Descrizione del canale mostrata all'utente.
  String get description => tr(_descIt, _descEn);

  /// Recensione e sostegno: notifiche promozionali (consenso, disattivabili).
  bool get promotional => this == review || this == donation;

  /// Tipi che esistono in questa build: il sostegno (canale, pulsante
  /// «Dona», grafiche) solo dove le donazioni sono consentite
  /// (`--dart-define=DONATIONS=link`, vedi build_flags.dart). La richiesta
  /// di recensione non è più una notifica dalla versione 2026.12.6 (finestra
  /// ufficiale dello store, core/services/store_review.dart): il tipo resta
  /// solo per riconoscere e cancellare quelle pianificate dalle versioni
  /// precedenti.
  static List<NotificationType> available({
    bool donationsAllowed = kShowDonationLink,
  }) => [
    for (final t in values)
      if (t != review && (t != donation || donationsAllowed)) t,
  ];

  /// Sezione dell'app a cui appartiene la notifica: raggruppa le notifiche
  /// (gruppi di canali su Android, pile su iOS e macOS, intestazione nel
  /// Centro notifiche di Windows) e compare accanto al nome dell'app
  /// (Android) o come sottotitolo (iOS, macOS). Null per le promozionali.
  String? get section => switch (this) {
    exam || session || outcome || previousYears => 'Esami',
    focus || focusAlert => 'Studio',
    recording => 'Registra',
    link => 'Collegamenti',
    review || donation => null,
  };

  /// [section] come lo vede l'utente (l'id del gruppo resta italiano).
  String? get sectionDisplay => switch (section) {
    'Esami' => tr('Esami', 'Exams'),
    'Studio' => tr('Studio', 'Study'),
    'Registra' => tr('Registra', 'Record'),
    'Collegamenti' => tr('Collegamenti', 'Connections'),
    final other => other,
  };

  /// Gruppo dei canali Android (Impostazioni del sistema → Notifiche).
  String get groupId => section?.toLowerCase() ?? 'uninotes';

  /// Grafica del tipo (quadrato blu con il simbolo: logo dei toast di
  /// Windows, `assets/notifiche/<canale>.png`; per recensione e sostegno
  /// anche icona grande di Android, `res/drawable-nodpi/ic_notif_<canale>.png`,
  /// e miniatura allegata su iOS e macOS; vedi
  /// tool/genera_grafiche_notifiche.py).
  String get artwork => channelId;

  /// Icona grande a destra su Android (risorsa in `res/drawable-nodpi`):
  /// il logo dell'app (`ic_notif_uninotes`, come su iPhone e iPad) per tutti
  /// i tipi, tranne recensione e sostegno, che hanno la propria (stella e
  /// cuore). La registrazione in corso ha un layout proprio
  /// (RecordingNotification.kt).
  String get androidLargeIcon =>
      promotional ? 'ic_notif_$artwork' : 'ic_notif_uninotes';

  /// Immagine larga (`assets/notifiche/hero_<canale>.png`) per le notifiche
  /// rare: inizio della sessione d'esame, recensione, sostegno (in cima al
  /// toast di Windows).
  bool get hasHero => this == session || this == review || this == donation;

  /// File in `assets/notifiche` allegato alle notifiche di iOS e macOS
  /// (miniatura a destra): per l'inizio sessione l'immagine larga; per
  /// recensione e sostegno la sola stella o il solo cuore, quadrati, senza
  /// il logo dell'app (già a sinistra). Null per gli altri tipi.
  String? get darwinAttachment => switch (this) {
    session => 'hero_$artwork.png',
    review || donation => '$artwork.png',
    _ => null,
  };

  /// Avvisi che arrivano anche durante una sessione Focus: prove, sessioni
  /// d'esame, registratore e la sessione stessa. Gli altri («Com'è
  /// andata?», collegamenti, recensione, sostegno) aspettano la fine.
  bool get urgent =>
      this == exam ||
      this == session ||
      this == recording ||
      this == focus ||
      this == focusAlert;
}

/// Azioni delle notifiche (pulsanti).
class NotificationActions {
  static const review = 'recensisci';
  static const donate = 'dona';
  static const later = 'piu_tardi';
  static const never = 'mai_piu';
  static const recordOutcome = 'registra_esito';
  static const skipExam = 'non_per_questa_prova';

  /// Notifica del cronometro di Sessioni Studio (StopwatchNotification):
  /// con il cronometro che va «Pausa» e «Giro», in pausa «Riprendi» e
  /// «Azzera». Agiscono sul cronometro dell'app senza aprirla (vedi
  /// LiveNotificationActions in notification_platform.dart).
  static const stopwatchPause = 'cronometro_pausa';
  static const stopwatchLap = 'cronometro_giro';
  static const stopwatchResume = 'cronometro_riprendi';
  static const stopwatchReset = 'cronometro_azzera';
  static const Set<String> stopwatch = {
    stopwatchPause,
    stopwatchLap,
    stopwatchResume,
    stopwatchReset,
  };
}

/// Id della notifica del cronometro di Sessioni Studio (uno solo).
final int kStopwatchNotificationId = notificationId(
  NotificationType.focus,
  'cronometro',
);

/// Gruppi dei canali Android (Impostazioni del sistema → Notifiche →
/// UniNotes): id ([NotificationType.groupId]) → (nome, descrizione).
Map<String, (String, String)> get kNotificationGroups => {
  'esami': (
    tr('Esami', 'Exams'),
    tr(
      'Prove in arrivo, sessioni d\'esame, esiti e anni precedenti',
      'Upcoming tests, exam sessions, results and previous years',
    ),
  ),
  'studio': (
    tr('Studio', 'Study'),
    tr('Sessione Focus e pause', 'Focus session and breaks'),
  ),
  'registra': (
    tr('Registra', 'Record'),
    tr('Registrazione delle lezioni', 'Lecture recording'),
  ),
  'collegamenti': (
    tr('Collegamenti', 'Connections'),
    tr(
      'OneDrive, Google Drive e calendario',
      'OneDrive, Google Drive and calendar',
    ),
  ),
  'uninotes': (
    'UniNotes',
    tr('Sostegno al progetto, facoltativo', 'Project support, optional'),
  ),
};

/// Una notifica da pianificare.
class PlannedNotification {
  const PlannedNotification({
    required this.id,
    required this.type,
    required this.at,
    required this.title,
    required this.body,
    required this.payload,
    this.actions = const [],
    this.ongoing = false,
    this.countdownTo,
    this.countUpFrom,
    this.silent = false,
  });

  /// Notifica fissa (non si toglie con uno scorrimento): la sessione Focus
  /// in corso.
  final bool ongoing;

  /// Conto alla rovescia del sistema fino a questo istante (Android: il
  /// tempo restante si aggiorna da solo, anche ad app chiusa).
  final DateTime? countdownTo;

  /// Cronometro del sistema che conta da questo istante (Android: il tempo
  /// passato si aggiorna da solo, anche ad app chiusa): il cronometro di
  /// Sessioni Studio.
  final DateTime? countUpFrom;

  /// Senza suono né vibrazione (aggiornamenti dello stato).
  final bool silent;

  /// Stessa notifica spostata a [when].
  PlannedNotification movedTo(DateTime when) => PlannedNotification(
    id: id,
    type: type,
    at: when,
    title: title,
    body: body,
    payload: payload,
    actions: actions,
    ongoing: ongoing,
    countdownTo: countdownTo,
    countUpFrom: countUpFrom,
    silent: silent,
  );

  /// Stessa notifica con il payload [p] (codice delle notifiche aggiunto,
  /// vedi RemindersService.signedPayload).
  PlannedNotification withPayload(String p) => PlannedNotification(
    id: id,
    type: type,
    at: at,
    title: title,
    body: body,
    payload: p,
    actions: actions,
    ongoing: ongoing,
    countdownTo: countdownTo,
    countUpFrom: countUpFrom,
    silent: silent,
  );

  /// ID numerico stabile (vedi [notificationId]).
  final int id;
  final NotificationType type;

  /// Istante locale.
  final DateTime at;
  final String title;
  final String body;

  /// Dove porta il tocco (vedi AppRoutes).
  final String payload;

  /// (id azione, testo del pulsante).
  final List<(String, String)> actions;

  @override
  String toString() => 'Notifica($id ${type.name} $at «$title»)';
}

/// ID stabile a 31 bit da tipo e chiave (FNV-1a): la stessa prova con lo
/// stesso anticipo ha sempre lo stesso numero, così ripianificando si
/// sostituisce invece di duplicare. Lontano dagli ID piccoli usati da altri
/// componenti (es. la notifica della registrazione in corso).
int notificationId(NotificationType type, String key) {
  var h = 0x811c9dc5;
  for (final c in '${type.name}:$key'.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xFFFFFFFF;
  }
  final id = h & 0x7FFFFFFF;
  return id < 100000 ? id + 100000 : id;
}

/// Prova ancora senza esito (stato «pianificato» o «prenotato») con una
/// data: il giorno dopo si chiede com'è andata. La notifica si pianifica in
/// anticipo; registrando l'esito prima, la ripianificazione la toglie.
class OutcomeCandidate {
  const OutcomeCandidate({
    required this.examId,
    required this.subject,
    required this.midterm,
    required this.date,
  });
  final int examId;
  final String subject;
  final bool midterm;
  final DateTime date;
}

/// Quando chiedere «Com'è andata?»: il giorno dopo la prova alle 18:00.
DateTime outcomeTime(DateTime examDate) =>
    DateTime(examDate.year, examDate.month, examDate.day + 1, 18);

/// iOS tiene al massimo 64 notifiche in attesa per app: si pianificano le
/// più vicine.
const int kMaxScheduled = 60;

/// Calcola le notifiche da pianificare. Funzione pura (test in
/// test/reminders_test.dart).
///
/// Regola calendario ↔ notifiche: se il collegamento al calendario di
/// sistema funziona ([calendarWorking]) e una prova o una sessione è stata
/// scritta nel calendario ([calendarWritten]), gli avvisi arrivano dal
/// calendario e l'app non pianifica i suoi; altrimenti li pianifica lei.
List<PlannedNotification> planNotifications({
  required DateTime now,
  required NotificationPrefs prefs,
  required List<AgendaItem> agenda,
  bool calendarWorking = false,
  Set<String> calendarWritten = const {},
  List<OutcomeCandidate> outcomes = const [],
  Set<int> outcomeDone = const {},
  PlannedNotification? donation,
  List<PlannedNotification> previousYears = const [],
  DateTime? quietUntil,
  bool donationsAllowed = kShowDonationLink,
}) {
  if (!prefs.consent) return const [];
  final out = <PlannedNotification>[];
  final ids = <int>{};
  void add(PlannedNotification n) {
    if (!n.at.isAfter(now) || !ids.add(n.id)) return;
    out.add(nightQuiet(quietAware(n, quietUntil)));
  }

  for (final item in agenda) {
    if (calendarWorking && calendarWritten.contains(item.key)) continue;
    if (item.kind == AgendaKind.session) {
      if (!prefs.sessions) continue;
      for (final r in reminderTimes(item, const [1])) {
        add(
          PlannedNotification(
            id: notificationId(NotificationType.session, item.key),
            type: NotificationType.session,
            at: r.at,
            title: tr(
              'Domani inizia la sessione d\'esame',
              'The exam session starts tomorrow',
            ),
            body: [
              item.subject,
              if (item.sessionEnd != null)
                tr(
                  'fino al ${italianDate(item.sessionEnd!)}',
                  'until ${italianDate(item.sessionEnd!)}',
                ),
            ].join(', '),
            payload: AppRoutes.exams,
          ),
        );
      }
      continue;
    }
    if (!prefs.exams) continue;
    for (final r in reminderTimes(item, prefs.examOffsets, prefs.examHours)) {
      final what = item.kind == AgendaKind.midterm
          ? tr('Prova in itinere', 'Midterm')
          : tr('Esame', 'Exam');
      final place = item.location?.trim() ?? '';
      if (r.hours > 0) {
        // «Tra 1 ora: Analisi I» · «Esame alle 9:00 · Aula 5»
        add(
          PlannedNotification(
            id: notificationId(
              NotificationType.exam,
              '${item.key}:h${r.hours}',
            ),
            type: NotificationType.exam,
            at: r.at,
            title: r.hours == 1
                ? tr('Tra 1 ora: ${item.subject}', 'In 1 hour: ${item.subject}')
                : tr(
                    'Tra ${r.hours} ore: ${item.subject}',
                    'In ${r.hours} hours: ${item.subject}',
                  ),
            body: [
              tr('$what alle ${item.time}', '$what at ${item.time}'),
              if (place.isNotEmpty) place,
            ].join(' · '),
            payload: AppRoutes.exam(item.examId!),
          ),
        );
        continue;
      }
      final when = r.days == 1
          ? tr('domani', 'tomorrow')
          : tr('tra ${r.days} giorni', 'in ${r.days} days');
      add(
        PlannedNotification(
          id: notificationId(NotificationType.exam, '${item.key}:${r.days}'),
          type: NotificationType.exam,
          at: r.at,
          title: '$what $when: ${item.subject}',
          body: [
            italianDate(item.date, weekday: true) +
                (item.time != null
                    ? tr(' alle ${item.time}', ' at ${item.time}')
                    : ''),
            if (place.isNotEmpty) place,
          ].join(' · '),
          payload: AppRoutes.exam(item.examId!),
        ),
      );
    }
  }

  if (prefs.outcome) {
    for (final e in outcomes) {
      if (outcomeDone.contains(e.examId)) continue;
      final what = e.midterm
          ? tr('la prova di', 'the test in')
          : tr('l\'esame di', 'the exam in');
      add(
        PlannedNotification(
          id: notificationId(NotificationType.outcome, examAgendaKey(e.examId)),
          type: NotificationType.outcome,
          at: outcomeTime(e.date),
          title: tr('Com\'è andata?', 'How did it go?'),
          body: tr(
            'Ieri avevi $what ${e.subject}. Registra l\'esito quando lo '
                'sai.',
            'Yesterday you had $what ${e.subject}. Record the result when '
                'you know it.',
          ),
          payload: AppRoutes.exam(e.examId),
          actions: [
            (
              NotificationActions.recordOutcome,
              tr('Registra l\'esito', 'Record the result'),
            ),
            (
              NotificationActions.skipExam,
              tr(
                'Non ricordarmelo per questa prova',
                'Do not remind me about this test',
              ),
            ),
          ],
        ),
      );
    }
  }

  if (prefs.previousYears) previousYears.forEach(add);

  // l'invito a donare esiste solo nelle build che lo consentono
  // (`--dart-define=DONATIONS=link`), qualunque cosa dicano le preferenze
  if (donation != null && prefs.donation && donationsAllowed) add(donation);

  out.sort((a, b) => a.at.compareTo(b.at));
  return out.length > kMaxScheduled ? out.sublist(0, kMaxScheduled) : out;
}

/// Promemoria «Completa gli esami degli anni precedenti»: [count] esami
/// obbligatori degli anni prima dell'anno di partenza [startYear] sono
/// ancora «Da completare». Due sole notifiche, alle 18:00 di [days] giorni
/// dopo [since] (onboarding o cambio di corso): una dopo 3 giorni e l'unica
/// ripetizione dopo 14. Nessuna se non resta nulla da completare; quelle già
/// passate non si ripianificano.
List<PlannedNotification> previousYearsReminders({
  required DateTime since,
  required int count,
  required int startYear,
  List<int> days = const [3, 14],
}) {
  if (count <= 0 || startYear <= 1) return const [];
  final years = previousYearsLabel(startYear);
  return [
    for (final d in days)
      PlannedNotification(
        id: notificationId(NotificationType.previousYears, 'giorno-$d'),
        type: NotificationType.previousYears,
        at: DateTime(since.year, since.month, since.day + d, 18),
        title: tr(
          'Completa gli esami degli anni precedenti',
          'Complete your exams from previous years',
        ),
        body: count == 1
            ? tr(
                'Un esame $years è ancora da completare: indica se l\'hai '
                    'già sostenuto.',
                'One exam $years is still to be completed: say whether you '
                    'already took it.',
              )
            : tr(
                '$count esami $years sono ancora da completare: indica quali '
                    'hai già sostenuto.',
                '$count exams $years are still to be completed: say which '
                    'ones you already took.',
              ),
        payload: AppRoutes.previousYears,
      ),
  ];
}

/// «Non disturbare» della sessione Focus: fino a [quietUntil] (fine della
/// sessione) gli avvisi non urgenti si spostano a un minuto dopo la fine;
/// quelli urgenti ([NotificationType.urgent]) restano dove sono.
PlannedNotification quietAware(PlannedNotification n, DateTime? quietUntil) {
  if (quietUntil == null || n.type.urgent || !n.at.isBefore(quietUntil)) {
    return n;
  }
  return n.movedTo(quietUntil.add(const Duration(minutes: 1)));
}

/// Di notte (22:00–7:00) le notifiche pianificate arrivano senza suono né
/// vibrazione: restano nella tendina per il mattino.
PlannedNotification nightQuiet(PlannedNotification n) {
  final h = n.at.hour;
  if (n.silent || (h >= 7 && h < 22)) return n;
  return PlannedNotification(
    id: n.id,
    type: n.type,
    at: n.at,
    title: n.title,
    body: n.body,
    payload: n.payload,
    actions: n.actions,
    ongoing: n.ongoing,
    countdownTo: n.countdownTo,
    countUpFrom: n.countUpFrom,
    silent: true,
  );
}

/// Payload delle notifiche e dei widget: dove aprire l'app.
class AppRoutes {
  static String exam(int id) => 'prova:$id';
  static const exams = 'sezione:Esami';
  static const links = 'sezione:Collegamenti';
  static const settings = 'sezione:Impostazioni';
  static const record = 'registra';

  /// Widget «Registra lezione» (Android): apre il registratore e avvia
  /// subito la registrazione, poi torna alla schermata Home. Il lato nativo
  /// la accetta solo dai widget dell'app (WidgetSupport.routeOf).
  static const recordStart = 'registra:avvia';
  static const focus = 'focus';

  /// Notifica del cronometro: Studio → Sessioni Studio, sul cronometro.
  static const stopwatch = 'cronometro';
  static const review = 'recensione';
  static const donate = 'sostegno';

  /// Esami → Anni precedenti.
  static const previousYears = 'anni_precedenti';

  /// Id della prova di un payload `prova:<id>` (null se non lo è).
  static int? examId(String route) => route.startsWith('prova:')
      ? int.tryParse(route.substring('prova:'.length))
      : null;

  /// Sezione dell'app di un payload `sezione:<nome>`.
  static String? section(String route) =>
      route.startsWith('sezione:') ? route.substring('sezione:'.length) : null;
}

const _months = [
  'gennaio',
  'febbraio',
  'marzo',
  'aprile',
  'maggio',
  'giugno',
  'luglio',
  'agosto',
  'settembre',
  'ottobre',
  'novembre',
  'dicembre',
];
const _weekdays = [
  'lunedì',
  'martedì',
  'mercoledì',
  'giovedì',
  'venerdì',
  'sabato',
  'domenica',
];

const _monthsEn = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];
const _weekdaysEn = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

/// «20 gennaio» o «martedì 20 gennaio» (senza dipendere da intl); in inglese
/// «January 20» o «Tuesday, January 20».
String italianDate(DateTime d, {bool weekday = false}) => AppLang.isEnglish
    ? '${weekday ? '${_weekdaysEn[d.weekday - 1]}, ' : ''}'
          '${_monthsEn[d.month - 1]} ${d.day}'
    : '${weekday ? '${_weekdays[d.weekday - 1]} ' : ''}${d.day} '
          '${_months[d.month - 1]}';
