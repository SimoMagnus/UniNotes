import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/constants/enums.dart';
import '../../core/feedback/app_modals.dart';
import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../models/appello.dart';
import '../../models/exam.dart';
import '../../utils/dates.dart';
import '../../widgets/date_pick.dart';
import '../../widgets/undo_snack_bar.dart';
import 'exam_ui.dart';

/// «lun 12/01/2027 · ore 09:00» (senza ora: solo il giorno), come la riga
/// «Data e ora» di una prova.
String appelloWhenLabel(DateTime day, String? time) =>
    '${formatDate(day)}${time == null ? '' : tr(' · ore $time', ' · at $time')}';

/// La prova [e] è fissata al giorno e all'ora dell'appello [a].
bool examOnAppello(Exam? e, Appello a) =>
    e != null &&
    e.date != null &&
    isSameDay(e.date!, a.day) &&
    e.time == a.time;

/// Giorno e ora scelti con i selettori dell'app (come «Data e ora» del
/// dettaglio della prova): prima il giorno, poi l'ora; chiudendo il
/// selettore dell'ora resta quella di prima ([time], null = tutto il
/// giorno). null = annullato.
Future<({DateTime day, String? time})?> pickAppelloWhen(
  BuildContext context, {
  DateTime? day,
  String? time,
}) async {
  final now = DateTime.now();
  final d = await showSafeDatePicker(
    context: context,
    initialDate: day ?? now,
    firstDate: DateTime(now.year - 1),
    lastDate: DateTime(now.year + 5),
  );
  if (d == null || !context.mounted) return null;
  final parts = time?.split(':');
  final t = await showSafeTimePicker(
    context: context,
    initialTime: TimeOfDay(
      hour: (int.tryParse(parts?.first ?? '') ?? 9).clamp(0, 23),
      minute:
          (int.tryParse(parts != null && parts.length > 1 ? parts[1] : '') ?? 0)
              .clamp(0, 59),
    ),
  );
  if (!context.mounted) return null;
  String two(int v) => v.toString().padLeft(2, '0');
  return (
    day: DateTime(d.year, d.month, d.day),
    time: t == null ? time : '${two(t.hour)}:${two(t.minute)}',
  );
}

/// Dati della sezione «Appelli»: si caricano con quelli della pagina
/// ([loadAppelli]), così la pagina compare intera in una volta sola.
class AppelliData {
  const AppelliData(this.appelli, this.hidden, this.exam);
  final List<Appello> appelli;
  final int hidden;
  final Exam? exam;
}

/// Appelli dell'insegnamento [courseId] da oggi in poi, quanti ne sono stati
/// tolti e l'esame finale a cui «Usa come data dell'esame» dà la data
/// ([examId], o quello principale dell'insegnamento).
Future<AppelliData> loadAppelli(
  AppServices s,
  int courseId, {
  int? examId,
}) async {
  final today = DateTime.now();
  return AppelliData(
    await s.calendar.appelliOf(courseId, from: today),
    await s.calendar.hiddenAppelliCount(courseId, from: today),
    examId == null
        ? await s.exams.finalOf(courseId)
        : await s.exams.byId(examId),
  );
}

/// Appelli di un insegnamento (dal database dei corsi e aggiunti dallo
/// studente), dal giorno di oggi in poi, modificabili sul posto: toccando un
/// appello si sceglie «Cambia data e ora», «Usa come data dell'esame»,
/// «Ripristina data ufficiale» o «Rimuovi appello» (con «Annulla»); sotto,
/// «Aggiungi appello». Le modifiche sono dati dello studente: «Aggiorna
/// database» non le riscrive; se la data ufficiale cambia dopo, una nota la
/// propone («Usa questa» / «Tieni la mia»).
///
/// [data] arriva dal caricamento della pagina ([loadAppelli]), che si
/// ripete a ogni modifica (`revision.bump()`). [header]: il titolo della
/// sezione, come lo vuole la pagina.
class AppelliSection extends StatelessWidget {
  const AppelliSection({
    super.key,
    required this.courseId,
    required this.data,
    this.header,
  });

  final int courseId;
  final AppelliData data;
  final Widget? header;

  @override
  Widget build(BuildContext context) =>
      _AppelliList(courseId: courseId, data: data, header: header);
}

enum _AppelloAction { edit, use, restore, remove }

class _AppelliList extends StatelessWidget {
  const _AppelliList({
    required this.courseId,
    required this.data,
    required this.header,
  });

  final int courseId;
  final AppelliData data;
  final Widget? header;

  Exam? get _exam {
    final e = data.exam;
    // solo un esame finale ancora da sostenere prende la data di un appello
    if (e == null || e.kind != ExamKind.finalExam) return null;
    return e.status.isPending ? e : null;
  }

  void _done(AppServices s) {
    s.revision.bump();
    s.feedback.toggle();
  }

  Future<void> _actions(BuildContext context, Appello a) async {
    final exam = _exam;
    final action = await showAppSheet<_AppelloAction>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        // scorre: con caratteri grandi il foglio non ha altezza per tutto
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(
                  '${a.title} · ${appelloWhenLabel(a.day, a.time)}',
                  style: Theme.of(c).textTheme.titleMedium,
                ),
              ),
              ListTile(
                key: const Key('appello-edit'),
                leading: const Icon(Icons.edit_calendar_outlined),
                title: Text(tr('Cambia data e ora', 'Change date and time')),
                onTap: () => Navigator.pop(c, _AppelloAction.edit),
              ),
              if (exam != null && !examOnAppello(exam, a))
                ListTile(
                  key: const Key('appello-use'),
                  leading: const Icon(Icons.event_available_outlined),
                  title: Text(
                    tr('Usa come data dell\'esame', 'Use as the exam date'),
                  ),
                  subtitle: Text(
                    tr(
                      'Promemoria e calendario la seguono',
                      'Reminders and calendar follow it',
                    ),
                  ),
                  onTap: () => Navigator.pop(c, _AppelloAction.use),
                ),
              if (a.edited)
                ListTile(
                  key: const Key('appello-restore'),
                  leading: const Icon(Icons.restore),
                  title: Text(
                    tr('Ripristina data ufficiale', 'Restore official date'),
                  ),
                  subtitle: Text(
                    appelloWhenLabel(a.officialDay!, a.officialTime),
                  ),
                  onTap: () => Navigator.pop(c, _AppelloAction.restore),
                ),
              ListTile(
                key: const Key('appello-remove'),
                leading: const Icon(Icons.event_busy_outlined),
                title: Text(tr('Rimuovi appello', 'Remove exam date')),
                onTap: () => Navigator.pop(c, _AppelloAction.remove),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (action == null || !context.mounted) return;
    switch (action) {
      case _AppelloAction.edit:
        await _edit(context, a);
      case _AppelloAction.use:
        await _use(context, exam!, a);
      case _AppelloAction.restore:
        await _restore(context, a);
      case _AppelloAction.remove:
        await _remove(context, a);
    }
  }

  /// Nuova data e ora dell'appello; «Annulla» lo rimette dov'era (e con lui
  /// l'esame fissato all'appello).
  Future<void> _edit(BuildContext context, Appello a) async {
    final s = context.read<AppServices>();
    final m = ScaffoldMessenger.maybeOf(context);
    final w = await pickAppelloWhen(context, day: a.day, time: a.time);
    if (w == null) return;
    if (isSameDay(w.day, a.day) && w.time == a.time) return;
    try {
      await s.calendar.moveAppello(a, w.day, w.time);
    } catch (e) {
      m?.showSnackBar(
        SnackBar(
          content: Text(tr('Modifica non salvata: $e', 'Change not saved: $e')),
        ),
      );
      return;
    }
    _done(s);
    final moved = _at(a, w.day, w.time);
    showUndoSnackBarOn(
      m,
      tr(
        'Appello spostato a ${appelloWhenLabel(w.day, w.time)}',
        'Exam date moved to ${appelloWhenLabel(w.day, w.time)}',
      ),
      undoneMessage: tr(
        'Data dell\'appello ripristinata.',
        'Exam date restored.',
      ),
      onUndo: () async {
        await s.calendar.moveAppello(moved, a.day, a.time);
        s.revision.bump();
      },
    );
  }

  /// La prova [exam] prende giorno e ora dell'appello [a].
  Future<void> _use(BuildContext context, Exam exam, Appello a) async {
    final s = context.read<AppServices>();
    final m = ScaffoldMessenger.maybeOf(context);
    try {
      await s.exams.update(
        exam.copyWith(date: a.day, time: a.time, clearTime: a.time == null),
      );
    } catch (e) {
      m?.showSnackBar(
        SnackBar(
          content: Text(tr('Modifica non salvata: $e', 'Change not saved: $e')),
        ),
      );
      return;
    }
    _done(s);
    showUndoSnackBarOn(
      m,
      tr(
        'Data dell\'esame: ${appelloWhenLabel(a.day, a.time)}',
        'Exam date: ${appelloWhenLabel(a.day, a.time)}',
      ),
      undoneMessage: tr(
        'Data dell\'esame ripristinata.',
        'Exam date restored.',
      ),
      onUndo: () => restoreExamWhenExactly(s, exam),
    );
  }

  Future<void> _restore(BuildContext context, Appello a) async {
    final s = context.read<AppServices>();
    final m = ScaffoldMessenger.maybeOf(context);
    final day = a.officialDay;
    if (day == null) return;
    try {
      await s.calendar.restoreOfficialAppello(a);
    } catch (e) {
      m?.showSnackBar(
        SnackBar(
          content: Text(tr('Modifica non salvata: $e', 'Change not saved: $e')),
        ),
      );
      return;
    }
    _done(s);
    showUndoSnackBarOn(
      m,
      tr('Data ufficiale ripristinata', 'Official date restored'),
      undoneMessage: tr(
        'Data dell\'appello ripristinata.',
        'Exam date restored.',
      ),
      onUndo: () async {
        await s.calendar.moveAppello(
          _at(a, day, a.officialTime),
          a.day,
          a.time,
        );
        s.revision.bump();
      },
    );
  }

  Future<void> _remove(BuildContext context, Appello a) async {
    final s = context.read<AppServices>();
    final m = ScaffoldMessenger.maybeOf(context);
    final Future<void> Function() undo;
    try {
      undo = await s.calendar.removeAppello(a);
    } catch (e) {
      m?.showSnackBar(
        SnackBar(
          content: Text(
            tr('Appello non rimosso: $e', 'Exam date not removed: $e'),
          ),
        ),
      );
      return;
    }
    _done(s);
    showUndoSnackBarOn(
      m,
      tr('Appello rimosso', 'Exam date removed'),
      undoneMessage: tr('Appello ripristinato.', 'Exam date restored.'),
      onUndo: () async {
        await undo();
        s.revision.bump();
      },
    );
  }

  Future<void> _add(BuildContext context) async {
    final s = context.read<AppServices>();
    final m = ScaffoldMessenger.maybeOf(context);
    final w = await pickAppelloWhen(context);
    if (w == null) return;
    final int id;
    try {
      id = await s.calendar.addAppello(courseId, w.day, w.time);
    } catch (e) {
      m?.showSnackBar(
        SnackBar(
          content: Text(
            tr('Appello non aggiunto: $e', 'Exam date not added: $e'),
          ),
        ),
      );
      return;
    }
    _done(s);
    final added = Appello(
      id: id,
      courseId: courseId,
      title: 'Appello',
      day: w.day,
      time: w.time,
    );
    showUndoSnackBarOn(
      m,
      tr(
        'Appello aggiunto: ${appelloWhenLabel(w.day, w.time)}',
        'Exam date added: ${appelloWhenLabel(w.day, w.time)}',
      ),
      undoneMessage: tr('Appello tolto.', 'Exam date removed.'),
      onUndo: () async {
        await s.calendar.removeAppello(added);
        s.revision.bump();
      },
    );
  }

  Future<void> _adopt(BuildContext context, Appello a) => _restore(context, a);

  Future<void> _keep(BuildContext context, Appello a) async {
    final s = context.read<AppServices>();
    await s.calendar.keepOwnAppello(a);
    s.revision.bump();
  }

  Future<void> _unhide(BuildContext context) async {
    final s = context.read<AppServices>();
    final m = ScaffoldMessenger.maybeOf(context);
    final n = await s.calendar.unhideAppelli(courseId);
    _done(s);
    m?.showSnackBar(
      SnackBar(
        content: Text(
          n == 1
              ? tr('Un appello ripristinato.', 'One exam date restored.')
              : tr('$n appelli ripristinati.', '$n exam dates restored.'),
        ),
      ),
    );
  }

  /// [a] con la data [day] / [time] (per l'«Annulla» di uno spostamento).
  static Appello _at(Appello a, DateTime day, String? time) => Appello(
    id: a.id,
    courseId: a.courseId,
    title: a.title,
    day: day,
    time: time,
    official: a.official,
    officialDay: a.officialDay,
    officialTime: a.officialTime,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.outline,
    );
    final exam = _exam;
    final hidden = data.hidden;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?header,
        if (data.appelli.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Text(
              tr('Nessun appello in programma.', 'No exam dates scheduled.'),
              style: hint,
            ),
          ),
        for (final a in data.appelli) ...[
          _AppelloTile(
            appello: a,
            forExam: examOnAppello(exam, a),
            onTap: () => _actions(context, a),
          ),
          if (a.officialChanged && a.edited)
            _OfficialNote(
              key: Key('appello-note-${a.id}'),
              text: tr(
                'Data ufficiale aggiornata: '
                    '${appelloWhenLabel(a.officialDay!, a.officialTime)}',
                'Official date updated: '
                    '${appelloWhenLabel(a.officialDay!, a.officialTime)}',
              ),
              onAdopt: () => _adopt(context, a),
              onKeep: () => _keep(context, a),
            ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          child: Wrap(
            spacing: 4,
            runSpacing: 0,
            children: [
              TextButton.icon(
                key: const Key('appelli-add'),
                onPressed: () => _add(context),
                icon: const Icon(Icons.add),
                label: Text(tr('Aggiungi appello', 'Add exam date')),
              ),
              if (hidden > 0)
                TextButton.icon(
                  key: const Key('appelli-unhide'),
                  onPressed: () => _unhide(context),
                  icon: const Icon(Icons.restore),
                  label: Text(
                    hidden == 1
                        ? tr(
                            'Ripristina l\'appello rimosso',
                            'Restore the removed exam date',
                          )
                        : tr(
                            'Ripristina $hidden appelli rimossi',
                            'Restore $hidden removed exam dates',
                          ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Riga di un appello: data e ora, titolo e da dove viene («modificato da
/// te», «aggiunto da te»); il segno di spunta se è la data dell'esame.
class _AppelloTile extends StatelessWidget {
  const _AppelloTile({
    required this.appello,
    required this.forExam,
    required this.onTap,
  });

  final Appello appello;
  final bool forExam;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final a = appello;
    final theme = Theme.of(context);
    final subtitle = [
      a.title,
      if (a.edited)
        tr(
          'modificato da te (ufficiale: '
              '${appelloWhenLabel(a.officialDay!, a.officialTime)})',
          'edited by you (official: '
              '${appelloWhenLabel(a.officialDay!, a.officialTime)})',
        ),
      if (a.added) tr('aggiunto da te', 'added by you'),
      if (forExam) tr('data del tuo esame', 'your exam date'),
    ].join(' · ');
    return ListTile(
      key: Key('appello-${a.id}'),
      leading: Icon(
        a.added
            ? Icons.event_note_outlined
            : (a.edited ? Icons.edit_calendar_outlined : Icons.event_outlined),
        color: theme.colorScheme.outline,
      ),
      title: Text(appelloWhenLabel(a.day, a.time)),
      subtitle: Text(subtitle),
      // niente tre puntini: le azioni si aprono toccando la riga (come per
      // la data del tuo esame), un'icona che sembra un pulsante a parte
      // farebbe la stessa cosa
      trailing: forExam
          ? Icon(
              Icons.check_circle_outline,
              color: theme.colorScheme.primary,
              semanticLabel: tr('Data del tuo esame', 'Your exam date'),
            )
          : null,
      onTap: onTap,
    );
  }
}

/// Nota discreta sotto una data cambiata dallo studente quando quella
/// ufficiale è cambiata dopo: «Usa questa» la adotta, «Tieni la mia» chiude
/// la nota.
class _OfficialNote extends StatelessWidget {
  const _OfficialNote({
    super.key,
    required this.text,
    required this.onAdopt,
    required this.onKeep,
  });

  final String text;
  final VoidCallback onAdopt;
  final VoidCallback onKeep;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        children: [
          Icon(Icons.info_outline, size: 18, color: theme.colorScheme.outline),
          Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          TextButton(
            key: const Key('official-adopt'),
            onPressed: onAdopt,
            child: Text(tr('Usa questa', 'Use this')),
          ),
          TextButton(
            key: const Key('official-keep'),
            onPressed: onKeep,
            child: Text(tr('Tieni la mia', 'Keep mine')),
          ),
        ],
      ),
    );
  }
}

/// Nota «Data ufficiale» sotto la riga «Data e ora» del dettaglio di una
/// prova del database (prova in itinere o esonero) con data e ora diverse
/// da quelle ufficiali: «Ripristina»; se quelle ufficiali sono cambiate dopo
/// la modifica, «Data ufficiale aggiornata: …» con «Usa questa» e «Tieni la
/// mia». Niente se la prova ha la data ufficiale.
class OfficialWhenNote extends StatelessWidget {
  const OfficialWhenNote({
    super.key,
    required this.exam,
    required this.date,
    required this.time,
    required this.changed,
  });

  final Exam exam;
  final DateTime date;
  final String? time;
  final bool changed;

  /// La prova ha già data e ora ufficiali.
  static bool matches(Exam e, DateTime date, String? time) =>
      e.date != null && isSameDay(e.date!, date) && e.time == time;

  Future<void> _use(BuildContext context) async {
    final s = context.read<AppServices>();
    final m = ScaffoldMessenger.maybeOf(context);
    final id = exam.id;
    if (id == null) return;
    try {
      await s.exams.useOfficialWhen(id);
    } catch (e) {
      m?.showSnackBar(
        SnackBar(
          content: Text(tr('Modifica non salvata: $e', 'Change not saved: $e')),
        ),
      );
      return;
    }
    s.revision.bump();
    s.feedback.toggle();
    showUndoSnackBarOn(
      m,
      tr('Data ufficiale ripristinata', 'Official date restored'),
      undoneMessage: tr('Data ripristinata.', 'Date restored.'),
      onUndo: () => restoreExamWhenExactly(s, exam),
    );
  }

  Future<void> _keep(BuildContext context) async {
    final s = context.read<AppServices>();
    final id = exam.id;
    if (id == null) return;
    await s.exams.keepOwnWhen(id);
    s.revision.bump();
  }

  @override
  Widget build(BuildContext context) {
    if (matches(exam, date, time)) return const SizedBox.shrink();
    final label = appelloWhenLabel(date, time);
    if (changed) {
      return _OfficialNote(
        key: const Key('detail-official-note'),
        text: tr(
          'Data ufficiale aggiornata: $label',
          'Official date updated: $label',
        ),
        onAdopt: () => _use(context),
        onKeep: () => _keep(context),
      );
    }
    final theme = Theme.of(context);
    return Padding(
      key: const Key('detail-official'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        children: [
          Icon(Icons.info_outline, size: 18, color: theme.colorScheme.outline),
          Text(
            tr('Data ufficiale: $label', 'Official date: $label'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          TextButton(
            key: const Key('detail-official-restore'),
            onPressed: () => _use(context),
            child: Text(tr('Ripristina', 'Restore')),
          ),
        ],
      ),
    );
  }
}

/// «Annulla» di un cambio di data: la prova com'è ora riprende data e ora
/// di [before] (anche nessuna). Se è stata eliminata non fa nulla.
Future<void> restoreExamWhenExactly(AppServices s, Exam before) async {
  final id = before.id;
  if (id == null) return;
  final now = await s.exams.byId(id);
  if (now == null) return;
  await s.exams.update(
    now.copyWith(
      date: before.date,
      time: before.time,
      clearDate: before.date == null,
      clearTime: before.time == null,
    ),
  );
  s.revision.bump();
}
