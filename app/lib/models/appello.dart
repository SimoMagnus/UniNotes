import '../utils/parse.dart';

/// Appello d'esame di un insegnamento: un evento «Esame disponibile»
/// (tabella `events`, tipo `exam_window`) arrivato dal database dei corsi o
/// aggiunto dallo studente. [day] e [time] sono la data che usa l'app
/// (calendario, «Prossimo appello»); quella del database resta in
/// [officialDay] / [officialTime] anche dopo una modifica dello studente.
class Appello {
  const Appello({
    required this.id,
    required this.courseId,
    required this.title,
    required this.day,
    this.time,
    this.official = false,
    this.officialDay,
    this.officialTime,
    this.officialChanged = false,
  });

  final int id;
  final int courseId;

  /// Titolo senza il nome dell'insegnamento («Appello invernale»).
  final String title;

  /// Giorno (00:00 locali).
  final DateTime day;

  /// Ora d'inizio "HH:mm"; null = giornata intera.
  final String? time;

  /// true = appello del database dei corsi (ha un id esterno).
  final bool official;
  final DateTime? officialDay;
  final String? officialTime;

  /// La data ufficiale è cambiata dopo la modifica dello studente.
  final bool officialChanged;

  /// Aggiunto dallo studente (non c'è nel database).
  bool get added => !official;

  /// Data cambiata dallo studente: diversa da quella ufficiale.
  bool get edited =>
      official &&
      officialDay != null &&
      (officialDay != day || officialTime != time);

  /// Inizio (giorno e ora, o mezzanotte se è di tutto il giorno).
  DateTime get start => at(day, time);

  /// Il giorno [d] all'ora [t] ("HH:mm"); ora assente o non valida = 00:00.
  static DateTime at(DateTime d, String? t) {
    final parts = (t ?? '').split(':');
    final h = int.tryParse(parts.first) ?? 0;
    final m = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
    if (h < 0 || h > 23 || m < 0 || m > 59) return d;
    return DateTime(d.year, d.month, d.day, h, m);
  }

  /// "HH:mm" di [d], null se è di tutto il giorno.
  static String? timeOf(DateTime d, bool allDay) => allDay
      ? null
      : '${d.hour.toString().padLeft(2, '0')}:'
            '${d.minute.toString().padLeft(2, '0')}';

  /// Colonne `start_at`, `end_at`, `all_day` del giorno [d] all'ora [t]
  /// (null = tutto il giorno, fino alla mezzanotte del giorno dopo), come
  /// le scrive l'import del catalogo.
  static Map<String, Object?> columns(DateTime d, String? t) {
    final day = DateTime(d.year, d.month, d.day);
    return {
      'start_at': isoLocal(at(day, t)),
      'end_at': t == null
          ? isoLocal(DateTime(day.year, day.month, day.day + 1))
          : null,
      'all_day': t == null ? 1 : 0,
    };
  }

  /// Titolo dell'evento senza « · nome dell'insegnamento».
  static String shortTitle(String title) {
    final i = title.indexOf(' · ');
    final t = (i < 0 ? title : title.substring(0, i)).trim();
    return t.isEmpty ? 'Appello' : t;
  }

  /// Appello della riga [m] della tabella `events`; null se la data non si
  /// legge.
  static Appello? fromMap(Map<String, Object?> m) {
    final id = asInt(m['id']);
    final course = asInt(m['course_id']);
    final start = asDateTime(m['start_at']);
    if (id == null || course == null || start == null) return null;
    final allDay = asBool(m['all_day']) ?? false;
    final off = asDateTime(m['official_start_at']);
    final offAllDay = asBool(m['official_all_day']) ?? allDay;
    return Appello(
      id: id,
      courseId: course,
      title: shortTitle(asString(m['title']) ?? ''),
      day: DateTime(start.year, start.month, start.day),
      time: timeOf(start, allDay),
      official: asString(m['external_id']) != null,
      officialDay: off == null ? null : DateTime(off.year, off.month, off.day),
      officialTime: off == null ? null : timeOf(off, offAllDay),
      officialChanged: (asInt(m['official_changed']) ?? 0) == 1,
    );
  }
}
