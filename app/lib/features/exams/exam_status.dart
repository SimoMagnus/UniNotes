import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/constants/enums.dart';
import '../../core/i18n/lang.dart';
import '../../core/feedback/app_modals.dart';
import '../../core/services/app_services.dart';
import '../../core/theme/app_tokens.dart';
import '../../models/exam.dart';
import '../../widgets/common.dart' show confirmDialog;
import 'exam_ui.dart';

/// Scelta proposta toccando l'icona di una prova: lo stato e come si
/// presenta.
typedef StatusStep = ({ExamStatus status, String label, String hint});

/// I due passi più probabili dallo stato attuale (nei riquadri al massimo due
/// scelte): avanti lungo la vita della prova oppure un passo indietro.
/// «Sostenuto» chiede subito l'esito (voto, «Non superato» o in attesa), così
/// «Non superato» si raggiunge da «Da prenotare» e da «Prenotato»; una prova
/// non superata si riprenota. Anche dopo l'esito (in attesa o con il voto) si
/// può tornare a «Prenotato» (e da lì a «Da prenotare»): il voto si toglie,
/// con conferma. Tutti gli stati restano raggiungibili in entrambe le
/// direzioni: da prenotare ⇄ prenotato ⇄ sostenuto ⇄ superato / non
/// superato → riprenotato o annullato.
List<StatusStep> nextExamStatuses(ExamStatus s) => switch (s) {
  ExamStatus.planned => [
    (
      status: ExamStatus.booked,
      label: tr('Prenotato', 'Booked'),
      hint: tr(
        'Ti sei iscritto all\'appello',
        'You signed up for the exam date',
      ),
    ),
    (
      status: ExamStatus.taken,
      label: tr('Sostenuto', 'Taken'),
      hint: tr(
        'Poi l\'esito: voto, non superato o in attesa',
        'Then the result: grade, failed or pending',
      ),
    ),
  ],
  ExamStatus.booked => [
    (
      status: ExamStatus.taken,
      label: tr('Sostenuto', 'Taken'),
      hint: tr(
        'Poi l\'esito: voto, non superato o in attesa',
        'Then the result: grade, failed or pending',
      ),
    ),
    (
      status: ExamStatus.planned,
      label: tr('Da prenotare', 'To book'),
      hint: tr('Annulla la prenotazione', 'Cancel the booking'),
    ),
  ],
  // «Esito» apre il menù del voto, dove c'è anche «Non superato»
  ExamStatus.taken => [
    (
      status: ExamStatus.passed,
      label: tr('Esito', 'Result'),
      hint: tr('Voto, idoneità o non superato', 'Grade, pass or failed'),
    ),
    (
      status: ExamStatus.booked,
      label: tr('Prenotato', 'Booked'),
      hint: tr('Torna alla prenotazione', 'Back to booked'),
    ),
  ],
  // «Cambia esito» riapre il menù del voto (voto diverso, in attesa o non
  // superato); «Prenotato» toglie il voto, dopo conferma
  ExamStatus.passed => [
    (
      status: ExamStatus.taken,
      label: tr('Cambia esito', 'Change result'),
      hint: tr(
        'Voto diverso, in attesa o non superato',
        'Different grade, pending or failed',
      ),
    ),
    (
      status: ExamStatus.booked,
      label: tr('Prenotato', 'Booked'),
      hint: tr(
        'Togli il voto e torna alla prenotazione',
        'Remove the grade and go back to booked',
      ),
    ),
  ],
  ExamStatus.failed => [
    (
      status: ExamStatus.booked,
      label: tr('Riprenota', 'Rebook'),
      hint: tr(
        'Ti sei iscritto a un nuovo appello',
        'You signed up for a new exam date',
      ),
    ),
    (
      status: ExamStatus.cancelled,
      label: tr('Annullato', 'Cancelled'),
      hint: tr('Ritirato o prova annullata', 'Withdrawn or test cancelled'),
    ),
  ],
  ExamStatus.cancelled => [
    (
      status: ExamStatus.planned,
      label: tr('Da prenotare', 'To book'),
      hint: tr('Torna tra le prove da sostenere', 'Back to tests to take'),
    ),
    (
      status: ExamStatus.taken,
      label: tr('Sostenuto', 'Taken'),
      hint: tr(
        'Poi l\'esito: voto, non superato o in attesa',
        'Then the result: grade, failed or pending',
      ),
    ),
  ],
  // esame di un anno prima dell'anno di partenza, mai compilato
  ExamStatus.toComplete => [
    (
      status: ExamStatus.passed,
      label: tr('Sostenuto', 'Taken'),
      hint: tr('Poi il voto, facoltativo', 'Then the grade, optional'),
    ),
    (
      status: ExamStatus.planned,
      label: tr('Da sostenere', 'To take'),
      hint: tr(
        'Diventa un esame arretrato da sostenere',
        'Becomes an overdue exam to take',
      ),
    ),
  ],
};

/// Prova con lo stato [to] scelto dall'icona: senza voto; una prova non
/// superata che si riprenota perde la data dell'appello già passato.
Exam withStatus(Exam exam, ExamStatus to, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final oldDate = exam.date;
  final retake =
      exam.status == ExamStatus.failed &&
      to.isPending &&
      oldDate != null &&
      oldDate.isBefore(today);
  return exam.copyWith(
    status: to,
    clearGrade: true,
    laude: false,
    clearDate: retake,
  );
}

/// Prova con l'esito [o] (stato, voto e lode).
Exam withOutcome(Exam exam, ExamOutcome o) => exam.copyWith(
  status: o.status,
  grade: o.grade,
  clearGrade: o.grade == null,
  laude: o.laude,
);

/// «Il voto 28/30», «Il punteggio 5», «L'idoneità» di una prova superata.
String _resultText(Exam e) {
  if (e.kind == ExamKind.midterm) {
    return e.grade == null
        ? tr('L\'esito', 'The result')
        : tr('Il punteggio ${e.grade}', 'The score ${e.grade}');
  }
  if (e.laude) return tr('Il voto 30 e lode', 'The grade 30 cum laude');
  if (e.grade == null) return tr('L\'idoneità', 'The pass');
  return tr('Il voto ${e.grade}/30', 'The grade ${e.grade}/30');
}

/// Cambia lo stato di una prova dall'icona laterale: due scelte; con
/// «Sostenuto» o «Superato» si sceglie poi l'esito nel menù del voto.
/// Restituisce true se la prova è stata aggiornata. Lo stato è uno solo,
/// salvato sulla prova: «Da sostenere», «Sostenuti», dettaglio e Home lo
/// rileggono dal database.
Future<bool> changeExamStatus(BuildContext context, Exam exam) async {
  final steps = nextExamStatuses(exam.status);
  final chosen = await showAppSheet<ExamStatus>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      // scorre: con caratteri grandi il foglio non ha altezza per tutte le
      // voci
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                tr(
                  'Stato: ${exam.status.label}',
                  'Status: ${exam.status.label}',
                ),
                style: Theme.of(c).textTheme.titleMedium,
              ),
            ),
            for (final s in steps)
              ListTile(
                key: ValueKey('status-${s.status.key}'),
                leading: Icon(
                  examStatusIcon(s.status),
                  color: readableOn(
                    examStatusColor(c, s.status),
                    Theme.of(c).brightness,
                  ),
                ),
                title: Text(s.label),
                subtitle: Text(s.hint),
                onTap: () => Navigator.pop(c, s.status),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
  );
  if (chosen == null || !context.mounted) return false;
  var next = withStatus(exam, chosen);
  // dallo stato superato a una prova da sostenere: il voto si toglie, e prima
  // si chiede conferma
  if (exam.status == ExamStatus.passed && chosen.isPending) {
    final ok = await confirmDialog(
      context,
      exam.kind == ExamKind.midterm
          ? tr('Togliere il punteggio?', 'Remove the score?')
          : tr('Togliere il voto?', 'Remove the grade?'),
      tr(
        '${_resultText(exam)} verrà tolto e la prova tornerà «${chosen.label}».',
        '${_resultText(exam)} will be removed and the test will go back to "${chosen.label}".',
      ),
    );
    if (!ok || !context.mounted) return false;
  }
  if (chosen == ExamStatus.passed || chosen == ExamStatus.taken) {
    // l'esito: voto, idoneità, «Non superato» o in attesa
    // un esame degli anni precedenti segnato «Sostenuto» è già superato:
    // il menù parte da «Idoneità (senza voto)» e il voto è facoltativo
    final previous = exam.status.isToComplete;
    // «Cambia esito» di una prova superata: il menù parte dal voto attuale
    final change = exam.status == ExamStatus.passed;
    final r = await showAppDialog<ExamOutcome>(
      context: context,
      builder: (_) => GradeDialog(
        midterm: exam.kind == ExamKind.midterm,
        status: change || previous ? ExamStatus.passed : ExamStatus.taken,
        grade: change || chosen == ExamStatus.passed ? exam.grade : null,
        laude: (change || chosen == ExamStatus.passed) && exam.laude,
        title: chosen == ExamStatus.taken || exam.status == ExamStatus.taken
            ? tr('Esito', 'Result')
            : null,
      ),
    );
    if (r == null || !context.mounted) return false;
    next = withOutcome(next, r);
  }
  final s = context.read<AppServices>();
  await s.exams.update(next);
  if (exam.status.isToComplete &&
      next.kind == ExamKind.finalExam &&
      next.status.isPending) {
    // arretrato da sostenere: tornano anche le sue prove in itinere
    await s.exams.moveMidterms(
      next.courseId,
      ExamStatus.toComplete,
      ExamStatus.planned,
    );
  }
  s.revision.bump();
  // voto registrato ora: traguardo, con suono e vibrazione
  next.status == ExamStatus.passed
      ? s.feedback.complete()
      : s.feedback.toggle();
  // voto prima della data della prova: lo si dice
  if (context.mounted) warnGradeBeforeExam(context, next, before: exam);
  // esame superato ora: finestra ufficiale di recensione dello store
  unawaited(s.storeReview.afterExamSaved(exam, next));
  return true;
}

/// Esito e voto. Esame finale: un menù con «In attesa dell'esito» (o
/// «Nessun voto» per una prova ancora da sostenere), «Non superato»,
/// «Idoneità (senza voto)» e i voti 18-30 (lode con 30). Prova in itinere o
/// esonero: punteggio libero e la casella «Non superata». Solo «Annulla» e
/// «Salva»; restituisce l'esito scelto.
class GradeDialog extends StatefulWidget {
  const GradeDialog({
    super.key,
    required this.midterm,
    required this.status,
    this.grade,
    this.laude = false,
    this.title,
  });
  final bool midterm;

  /// Stato attuale della prova (decide che cosa vuol dire «nessun voto»).
  final ExamStatus status;
  final int? grade;
  final bool laude;

  /// Titolo del dialogo (predefinito «Voto» o «Punteggio»).
  final String? title;

  @override
  State<GradeDialog> createState() => _GradeDialogState();
}

class _GradeDialogState extends State<GradeDialog> {
  late int _code = outcomeCode(
    widget.status,
    widget.grade,
    laude: widget.laude,
  );
  late bool _laude = widget.laude;
  late bool _failed = widget.status == ExamStatus.failed;
  late final _points = TextEditingController(
    text: widget.status == ExamStatus.passed
        ? (widget.grade?.toString() ?? '')
        : '',
  );

  @override
  void dispose() {
    _points.dispose();
    super.dispose();
  }

  int? get _pointsValue => int.tryParse(_points.text.trim());

  bool get _valid {
    if (!widget.midterm || _failed) return true;
    final t = _points.text.trim();
    if (t.isEmpty) return true;
    final v = _pointsValue;
    return v != null &&
        validateExamGrade(ExamStatus.passed, v, false, midterm: true) == null;
  }

  ExamOutcome _result() {
    if (!widget.midterm) {
      return outcomeOf(_code, current: widget.status, laude: _laude);
    }
    if (_failed) return outcomeOf(kOutcomeFailed, current: widget.status);
    final v = _pointsValue;
    if (v == null) return outcomeOf(kOutcomeNone, current: widget.status);
    return (status: ExamStatus.passed, grade: v, laude: false);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      // scorre se lo spazio è poco (finestra bassa, caratteri grandi)
      scrollable: true,
      title: Text(
        widget.title ??
            (widget.midterm ? tr('Punteggio', 'Score') : tr('Voto', 'Grade')),
      ),
      content: widget.midterm ? _midtermFields() : _finalFields(),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
        FilledButton(
          key: const Key('grade-save'),
          onPressed: _valid ? () => Navigator.pop(context, _result()) : null,
          child: Text(tr('Salva', 'Save')),
        ),
      ],
    );
  }

  Widget _midtermFields() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      TextField(
        key: const Key('grade-points'),
        controller: _points,
        autofocus: !_failed,
        enabled: !_failed,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: tr('Punti', 'Points'),
          helperText: tr('Vuoto = nessun punteggio', 'Empty = no score'),
        ),
        onChanged: (_) => setState(() {}),
      ),
      CheckboxListTile(
        key: const Key('grade-failed'),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: _failed,
        onChanged: (v) => setState(() => _failed = v ?? false),
        title: Text(tr('Non superata', 'Failed')),
      ),
    ],
  );

  /// Voto (menu) e lode. Con poco spazio (telefono stretto, caratteri
  /// grandi, inglese) «Lode» e l'interruttore vanno sotto: nella stessa riga
  /// il menu restava più stretto della sua freccia e usciva dal riquadro
  /// (scimmia del 05/12/2026: 360 px, caratteri ×1,3).
  Widget _finalFields() => Builder(
    builder: (context) {
      final grade = ButtonTheme.fromButtonThemeData(
        // Pulsante senza InputDecoration: niente rientro del tema
        // (alignedDropdown).
        data: ButtonTheme.of(context).copyWith(alignedDropdown: false),
        child: DropdownButton<int>(
          key: const Key('grade-dropdown'),
          style: Theme.of(context).textTheme.bodyLarge,
          value: _code,
          isExpanded: true,
          items: [
            for (final code in kOutcomeCodes)
              DropdownMenuItem<int>(
                key: ValueKey('grade-$code'),
                value: code,
                child: Text(
                  outcomeLabel(code, widget.status),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (v) => setState(() {
            _code = v ?? kOutcomeNone;
            if (_code != 30) _laude = false;
          }),
        ),
      );
      final laude = [
        Flexible(
          child: Text(tr('Lode', 'Cum laude'), overflow: TextOverflow.ellipsis),
        ),
        Switch(
          value: _laude,
          onChanged: _code == 30 ? (v) => setState(() => _laude = v) : null,
        ),
      ];
      // larghezza del riquadro stimata dallo schermo (margini della
      // finestra e del contenuto): il contenuto di un AlertDialog si misura
      // con IntrinsicWidth, dove un LayoutBuilder non è ammesso
      final available = MediaQuery.sizeOf(context).width - 128;
      final textScale = MediaQuery.textScalerOf(context).scale(1);
      if (available < 300 * textScale.clamp(1.0, 2.0)) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            grade,
            Row(mainAxisAlignment: MainAxisAlignment.end, children: laude),
          ],
        );
      }
      return Row(
        children: [
          Expanded(child: grade),
          const SizedBox(width: 12),
          ...laude,
        ],
      );
    },
  );
}
