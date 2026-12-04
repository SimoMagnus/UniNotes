import 'dart:ui' show Color;

import '../core/i18n/lang.dart';
import 'calendar_event.dart';
import 'exam.dart';

enum CalendarEntryKind {
  lecture('Lezione', 'Lecture'),
  exam('Esame', 'Exam'),
  midterm('Prova in itinere', 'Midterm'),
  examWindow('Esame disponibile', 'Exam available'),
  event('Evento', 'Event'),
  studyPlan('Studio pianificato', 'Planned study'),
  deadline('Scadenza', 'Deadline');

  const CalendarEntryKind(this._it, this._en);
  final String _it;
  final String _en;
  String get label => tr(_it, _en);
}

/// Vista unificata per il calendario (eventi + esami/prove in itinere).
class CalendarEntry {
  const CalendarEntry({
    required this.kind,
    required this.title,
    required this.start,
    required this.end,
    required this.color,
    this.allDay = false,
    this.universityId,
    this.courseId,
    this.courseName,
    this.location,
    this.teacher,
    this.event,
    this.exam,
  });

  final CalendarEntryKind kind;
  final String title;
  final DateTime start;
  final DateTime end;
  final Color color;
  final bool allDay;
  final String? universityId;
  final int? courseId;
  final String? courseName;
  final String? location;
  final String? teacher;

  /// Origine: uno dei due è valorizzato.
  final CalendarEvent? event;
  final Exam? exam;
}
