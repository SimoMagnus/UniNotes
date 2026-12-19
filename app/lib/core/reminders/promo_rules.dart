import '../../utils/dates.dart' show daysBetween;
import '../i18n/lang.dart';
import 'notification_plan.dart';

/// Stato degli inviti al sostegno e delle vecchie richieste di recensione
/// (versioni fino alla 2026.12.5), dalle impostazioni.
class PromoState {
  const PromoState({
    required this.firstOpen,
    required this.useDays,
    this.reviewClosed = false,
    this.reviewAt,
    this.reviewUntil,
    this.reviewShownAt,
    this.donationOff = false,
    this.donationAt,
    this.donationNext,
    this.donationShownAt,
  });

  /// Primo avvio dell'app (installazione).
  final DateTime firstOpen;

  /// Giorni diversi in cui l'app è stata aperta (uso effettivo).
  final int useDays;

  /// Recensione già chiesta, fatta o «Non chiedere più».
  final bool reviewClosed;

  /// Richiesta di recensione già pianificata (se nel futuro si tiene).
  final DateTime? reviewAt;

  /// «Più tardi»: non prima di questa data.
  final DateTime? reviewUntil;
  final DateTime? reviewShownAt;

  final bool donationOff;
  final DateTime? donationAt;

  /// Non prima di questa data (6 mesi dopo l'ultima, o 30 giorni dopo
  /// «Più tardi»).
  final DateTime? donationNext;
  final DateTime? donationShownAt;
}

/// Orario delle richieste: le 18:00 locali.
const int kPromoHour = 18;

/// Regole dell'invito a sostenere il progetto (solo build con il link alle
/// donazioni): dopo 30 giorni dall'installazione e 5 d'uso, poi al massimo
/// ogni 6 mesi, mai nello stesso mese della richiesta di recensione, mai
/// entro 7 giorni da una prova, mai durante una registrazione.
DateTime? donationSlot({
  required DateTime now,
  required PromoState state,
  required List<DateTime> examDays,
  required bool recording,
  required bool available,
  DateTime? reviewAt,
}) {
  if (!available || state.donationOff || recording) return null;
  if (state.useDays < 5) return null;
  final eligible = _max([
    plusDays(state.firstOpen, 30),
    if (state.donationNext != null) state.donationNext!,
    if (state.donationShownAt != null && state.donationNext == null)
      plusDays(state.donationShownAt!, 182),
  ]);
  final reviewMonths = {
    if (reviewAt != null) _month(reviewAt),
    if (state.reviewShownAt != null) _month(state.reviewShownAt!),
  };
  return _slot(
    now: now,
    from: eligible,
    keep: state.donationAt,
    ok: (d) => !_near(d, examDays, 7) && !reviewMonths.contains(_month(d)),
  );
}

int _month(DateTime d) => d.year * 12 + d.month;

/// [d] spostata di [days] giorni di calendario alla stessa ora (anche a
/// cavallo dell'ora legale).
DateTime plusDays(DateTime d, int days) =>
    DateTime(d.year, d.month, d.day + days, d.hour, d.minute);

DateTime _max(List<DateTime> v) => v.reduce((a, b) => a.isAfter(b) ? a : b);

bool _near(DateTime d, List<DateTime> days, int within) {
  for (final e in days) {
    // giorni di calendario (non blocchi di 24 ore: ora legale)
    if (daysBetween(e, d).abs() <= within) return true;
  }
  return false;
}

/// Primo giorno valido alle 18:00, non prima di [from] e almeno un'ora dopo
/// [now]; una richiesta già pianificata ([keep]) resta dov'è se è ancora
/// valida (altrimenti chi apre l'app ogni giorno la vedrebbe slittare).
DateTime? _slot({
  required DateTime now,
  required DateTime from,
  required DateTime? keep,
  required bool Function(DateTime) ok,
}) {
  final earliest = _max([from, now.add(const Duration(hours: 1))]);
  if (keep != null && keep.isAfter(now) && !keep.isBefore(from) && ok(keep)) {
    return keep;
  }
  var d = DateTime(earliest.year, earliest.month, earliest.day, kPromoHour);
  if (d.isBefore(earliest)) {
    d = DateTime(d.year, d.month, d.day + 1, kPromoHour);
  }
  for (var i = 0; i < 120; i++) {
    if (ok(d)) return d;
    d = DateTime(d.year, d.month, d.day + 1, kPromoHour);
  }
  return null;
}

/// Notifica dell'invito a sostenere il progetto all'istante [at].
PlannedNotification donationNotification(DateTime at) => PlannedNotification(
  id: notificationId(NotificationType.donation, 'sostegno'),
  type: NotificationType.donation,
  at: at,
  title: tr('Sostieni UniNotes, se vuoi', 'Support UniNotes, if you like'),
  body: tr(
    'UniNotes è gratuita e resta completa per tutti. Se ti è utile, una '
        'donazione aiuta a mantenerla. È del tutto facoltativo.',
    'UniNotes is free and stays complete for everyone. If it is useful to '
        'you, a donation helps keep it going. It is entirely optional.',
  ),
  payload: AppRoutes.donate,
  actions: [
    (NotificationActions.donate, tr('Dona', 'Donate')),
    (NotificationActions.later, tr('Più tardi', 'Later')),
    (NotificationActions.never, tr('Non chiedere più', 'Do not ask again')),
  ],
);
