import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/catalog/teaching_language.dart';
import '../../core/constants/enums.dart';
import '../../core/constants/text_limits.dart';
import '../../core/feedback/app_modals.dart';
import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../models/course.dart';
import '../../models/university.dart';
import '../../widgets/common.dart';
import '../notes/notes_store.dart';
import 'course_ui.dart';

/// Campi dell'insegnamento modificabili sul posto dal suo dettaglio (come i
/// campi del dettaglio di una prova: matita accanto alla riga).
enum CourseField {
  language,
  code,
  teacher,
  archive,
  color,
  yearPeriod,
  cfu,
  lectureHours,
  difficulty,
  examMode,
  examStructure,
  optionalOral,
  description,
}

/// Tooltip della matita di [f].
String courseFieldTooltip(CourseField f) => switch (f) {
  CourseField.language => tr(
    'Cambia la lingua dell\'esame',
    'Change the exam language',
  ),
  CourseField.code => tr('Cambia il codice', 'Change the code'),
  CourseField.archive => tr('Archivia o ripristina', 'Archive or restore'),
  CourseField.color => tr('Cambia il colore', 'Change the color'),
  CourseField.teacher => tr('Cambia il docente', 'Change the instructor'),
  CourseField.yearPeriod => tr(
    'Cambia anno e periodo',
    'Change year and period',
  ),
  CourseField.cfu => tr('Cambia i CFU', 'Change the credits'),
  CourseField.lectureHours => tr(
    'Cambia le ore di lezione',
    'Change the lecture hours',
  ),
  CourseField.difficulty => tr('Cambia la difficoltà', 'Change the difficulty'),
  CourseField.examMode => tr(
    'Cambia la modalità d\'esame',
    'Change the exam format',
  ),
  CourseField.examStructure => tr(
    'Cambia la struttura dell\'esame',
    'Change the exam structure',
  ),
  CourseField.optionalOral => tr(
    'Cambia Orale/Scritto (facoltativo)',
    'Change Oral/Written (optional)',
  ),
  CourseField.description => tr(
    'Cambia descrizione e argomenti',
    'Change description and topics',
  ),
};

/// Semestri proposti (come nel modulo dell'insegnamento).
Map<String, String> _semesters() => {
  '1': tr('1° semestre', '1st semester'),
  '2': tr('2° semestre', '2nd semester'),
  'annuale': tr('Annuale', 'Full year'),
};

/// Numero scritto (virgola o punto) tra [min] e [max]; vuoto = null.
/// Restituisce (valore, errore).
(double?, String?) _number(
  String text, {
  double min = 0,
  required double max,
  bool integer = false,
}) {
  final t = text.trim();
  if (t.isEmpty) return (null, null);
  final n = integer
      ? int.tryParse(t)?.toDouble()
      : double.tryParse(t.replaceAll(',', '.'));
  if (n == null || !n.isFinite) {
    return (null, tr('Numero non valido', 'Invalid number'));
  }
  if (n < min || n > max) {
    return (
      null,
      tr(
        'Valore tra ${formatNumber(min)} e ${formatNumber(max)}',
        'Value between ${formatNumber(min)} and ${formatNumber(max)}',
      ),
    );
  }
  return (n, null);
}

String _plain(double? v) =>
    v == null ? '' : formatNumber(v).replaceAll(',', '.');

/// Modifica il campo [f] di [course] e lo salva subito, con le stesse regole
/// del modulo dell'insegnamento. [universities] serve al colore predefinito
/// (quello dell'ateneo), [language] alla lingua dell'esame (solo per gli
/// insegnamenti offerti anche in inglese). Restituisce true se ha salvato.
Future<bool> editCourseField(
  BuildContext context,
  Course course,
  CourseField f, {
  Map<String, University> universities = const {},
  TeachingLanguage? language,
}) async {
  final m = course.toMap();
  switch (f) {
    case CourseField.language:
      final lang = language;
      if (lang == null || !lang.hasEnglish) return false;
      final english = await showAppDialog<bool>(
        context: context,
        builder: (_) => _LanguageDialog(english: lang.isEnglish(course)),
      );
      if (english == null ||
          english == lang.isEnglish(course) ||
          !context.mounted) {
        return false;
      }
      // come nel modulo: nome, codice, docenti e pagina della versione
      // scelta (il nome scelto dallo studente resta), poi i suoi libri
      final applied = lang.apply(course, english: english);
      final next = Course.fromMap(
        applied.toMap()..['exam_language'] = english ? 'en' : null,
      );
      return saveCourseEdit(
        context,
        course,
        next,
        base: applied,
        after: (s) => lang.replaceBooks(s, next, english: english),
      );
    case CourseField.code:
      final v = await _askText(
        context,
        title: tr('Codice', 'Code'),
        initial: course.code,
        maxLength: TextLimits.courseCode,
        keyboard: TextInputType.text,
      );
      if (v == null) return false;
      m['code'] = v.isEmpty ? null : v;
    case CourseField.archive:
      final archived = await showAppDialog<bool>(
        context: context,
        builder: (_) => _ArchiveDialog(status: course.status),
      );
      if (archived == null) return false;
      // come l'interruttore del modulo: archiviato, oppure di nuovo «In
      // corso»; senza cambiare scelta lo stato resta quello di prima
      final was = course.status == CourseStatus.archived;
      m['status'] = archived == was
          ? course.status.key
          : (archived ? CourseStatus.archived : CourseStatus.active).key;
    case CourseField.color:
      final v = await showAppDialog<({int? value})>(
        context: context,
        builder: (_) => _ColorDialog(
          initial: course.color,
          defaultColor: universityColor(course.universityId, universities),
        ),
      );
      if (v == null) return false;
      m['color'] = v.value;
    case CourseField.teacher:
      final v = await _askText(
        context,
        title: tr('Docente', 'Instructor'),
        initial: course.teacher,
        maxLength: TextLimits.teacher,
      );
      if (v == null) return false;
      m['teacher'] = v.isEmpty ? null : v;
    case CourseField.yearPeriod:
      final v = await showAppDialog<(int?, String?)>(
        context: context,
        builder: (_) => _YearPeriodDialog(course: course),
      );
      if (v == null) return false;
      m['year'] = v.$1;
      m['semester'] = v.$2;
    case CourseField.cfu:
      final v = await _askText(
        context,
        title: tr('CFU', 'Credits'),
        initial: _plain(course.cfu),
        maxLength: 6,
        keyboard: const TextInputType.numberWithOptions(decimal: true),
        validate: (t) => _number(t, max: 60).$2,
      );
      if (v == null) return false;
      m['cfu'] = _number(v, max: 60).$1;
    case CourseField.lectureHours:
      final v = await _askText(
        context,
        title: tr('Ore di lezione totali', 'Total lecture hours'),
        initial: _plain(course.lectureHours),
        maxLength: 7,
        keyboard: const TextInputType.numberWithOptions(decimal: true),
        validate: (t) =>
            lectureHoursAmbiguity(t) ?? _number(t, max: 2000).$2,
      );
      if (v == null) return false;
      m['lecture_hours'] = _number(v, max: 2000).$1;
    case CourseField.difficulty:
      final v = await showAppDialog<({double? value})>(
        context: context,
        builder: (_) => _DifficultyDialog(initial: course.difficulty),
      );
      if (v == null) return false;
      m['difficulty'] = v.value;
    case CourseField.examMode:
      final v = await showAppDialog<({String? value})>(
        context: context,
        builder: (c) => SimpleDialog(
          title: Text(tr('Modalità d\'esame', 'Exam format')),
          children: [
            for (final (key, label) in [
              (null, tr('Non indicata', 'Not specified')),
              for (final e in kExamModes.entries) (e.key, e.value),
            ])
              ListTile(
                leading: Icon(
                  key == course.examMode
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(label),
                onTap: () => Navigator.pop(c, (value: key)),
              ),
          ],
        ),
      );
      if (v == null) return false;
      m['exam_mode'] = v.value;
    case CourseField.examStructure:
      final v = await _askText(
        context,
        title: tr('Struttura dell\'esame', 'Exam structure'),
        initial: course.examStructure,
        maxLength: TextLimits.notes,
        multiline: true,
      );
      if (v == null) return false;
      m['exam_structure'] = v.isEmpty ? null : v;
    case CourseField.optionalOral:
      final v = await _askText(
        context,
        title: tr('Orale/Scritto (facoltativo)', 'Oral/Written (optional)'),
        initial: course.optionalOralInfo,
        maxLength: TextLimits.notes,
        multiline: true,
      );
      if (v == null) return false;
      m['optional_oral_info'] = v.isEmpty ? null : v;
    case CourseField.description:
      final v = await _askText(
        context,
        title: tr('Descrizione / argomenti', 'Description / topics'),
        initial: course.description,
        maxLength: TextLimits.longText,
        multiline: true,
      );
      if (v == null) return false;
      m['description'] = v.isEmpty ? null : v;
  }
  if (!context.mounted) return false;
  return saveCourseEdit(context, course, Course.fromMap(m));
}

/// Salva [next] al posto di [old] come fa il modulo: se cambiano i dati del
/// catalogo (codice, docente, anno, semestre, CFU, modalità d'esame) o
/// l'insegnamento era già stato modificato, resta «modificato dallo
/// studente» (l'aggiornamento del database non lo sovrascrive). [base]: i
/// dati del catalogo di partenza per codice e docente (la versione nella
/// lingua scelta, come nel modulo). Con un nome nuovo si rinomina anche la
/// cartella degli appunti; [after] si esegue dopo il salvataggio (es. i
/// libri della versione scelta).
Future<bool> saveCourseEdit(
  BuildContext context,
  Course old,
  Course next, {
  Course? base,
  Future<void> Function(AppServices s)? after,
}) async {
  if (next.id == null) return false;
  if (mapEquals(old.toMap(), next.toMap())) return false;
  final b = base ?? old;
  final changed =
      b.code != next.code ||
      (b.teacher ?? '') != (next.teacher ?? '') ||
      old.year != next.year ||
      old.semester != next.semester ||
      old.cfu != next.cfu ||
      old.examMode != next.examMode;
  final toSave = (old.userEdited || changed) ? next.withUserEdited() : next;
  final s = context.read<AppServices>();
  try {
    await s.courses.save(toSave);
    if (old.name != toSave.name &&
        !await s.notes.renameCourse(old, toSave) &&
        context.mounted) {
      // cartella degli appunti in uso: resta col nome di prima e si
      // rinomina appena si libera
      showSnack(context, NotesStore.renamePendingNote);
    }
    if (after != null) await after(s);
    s.revision.bump();
    return true;
  } catch (e) {
    if (context.mounted) {
      showSnack(
        context,
        tr('Errore nel salvataggio: $e', 'Error while saving: $e'),
      );
    }
    return false;
  }
}

/// Testo libero: "" = tolto, null = annullato.
Future<String?> _askText(
  BuildContext context, {
  required String title,
  required String? initial,
  required int maxLength,
  bool multiline = false,
  TextInputType? keyboard,
  String? Function(String)? validate,
}) => showAppDialog<String>(
  context: context,
  builder: (_) => _CourseTextDialog(
    title: title,
    initial: initial ?? '',
    maxLength: maxLength,
    multiline: multiline,
    keyboard: keyboard,
    validate: validate,
  ),
);

class _CourseTextDialog extends StatefulWidget {
  const _CourseTextDialog({
    required this.title,
    required this.initial,
    required this.maxLength,
    required this.multiline,
    this.keyboard,
    this.validate,
  });
  final String title;
  final String initial;
  final int maxLength;
  final bool multiline;
  final TextInputType? keyboard;
  final String? Function(String)? validate;

  @override
  State<_CourseTextDialog> createState() => _CourseTextDialogState();
}

class _CourseTextDialogState extends State<_CourseTextDialog> {
  late final _ctrl = TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _ok() {
    final text = _ctrl.text.trim();
    final error = widget.validate?.call(text);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(context, text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: TextField(
        key: const Key('course-field-text'),
        controller: _ctrl,
        autofocus: true,
        minLines: 1,
        maxLines: widget.multiline ? 8 : 1,
        keyboardType: widget.keyboard,
        maxLength: widget.multiline ? widget.maxLength : null,
        inputFormatters: widget.multiline
            ? null
            : TextLimits.max(widget.maxLength),
        textCapitalization: widget.keyboard == null
            ? TextCapitalization.sentences
            : TextCapitalization.none,
        decoration: InputDecoration(labelText: widget.title, errorText: _error),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: widget.multiline ? null : (_) => _ok(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
        FilledButton(onPressed: _ok, child: Text(tr('Salva', 'Save'))),
      ],
    );
  }
}

/// Anno (1-6) e semestre, come nel modulo.
class _YearPeriodDialog extends StatefulWidget {
  const _YearPeriodDialog({required this.course});
  final Course course;

  @override
  State<_YearPeriodDialog> createState() => _YearPeriodDialogState();
}

class _YearPeriodDialogState extends State<_YearPeriodDialog> {
  late final _year = TextEditingController(
    text: widget.course.year?.toString() ?? '',
  );
  late String? _semester = widget.course.semester;
  String? _error;

  @override
  void dispose() {
    _year.dispose();
    super.dispose();
  }

  void _ok() {
    final (n, error) = _number(_year.text, min: 1, max: 6, integer: true);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(context, (n?.toInt(), _semester));
  }

  @override
  Widget build(BuildContext context) {
    final semesters = _semesters();
    final known = semesters.containsKey(_semester);
    return AlertDialog(
      scrollable: true,
      title: Text(tr('Anno e periodo', 'Year and period')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('course-field-year'),
            controller: _year,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: TextLimits.max(1),
            decoration: InputDecoration(
              labelText: tr('Anno', 'Year'),
              errorText: _error,
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: const Key('course-field-semester'),
            initialValue: _semester,
            isExpanded: true,
            decoration: InputDecoration(labelText: tr('Semestre', 'Semester')),
            items: [
              const DropdownMenuItem<String>(value: null, child: Text('—')),
              for (final e in semesters.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value)),
              // periodo del catalogo fuori dalle tre scelte: resta scelto
              if (_semester != null && !known)
                DropdownMenuItem(value: _semester, child: Text(_semester!)),
            ],
            onChanged: (v) => setState(() => _semester = v),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
        FilledButton(onPressed: _ok, child: Text(tr('Salva', 'Save'))),
      ],
    );
  }
}

/// Difficoltà da 0 a 5 (mezzi punti) o «Non indicata».
class _DifficultyDialog extends StatefulWidget {
  const _DifficultyDialog({required this.initial});
  final double? initial;

  @override
  State<_DifficultyDialog> createState() => _DifficultyDialogState();
}

class _DifficultyDialogState extends State<_DifficultyDialog> {
  // difficoltà importata fuori da 0–5 (o NaN): lo Slider fallirebbe
  late double? _value = switch (widget.initial) {
    final d? when d.isFinite => d.clamp(0, 5).toDouble(),
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(tr('Difficoltà', 'Difficulty')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // valore e, come nel modulo, la crocetta per «Non indicata»
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  _value == null
                      ? tr('Non indicata', 'Not specified')
                      : '${formatNumber(_value)}/5',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              IconButton(
                tooltip: tr('Non indicata', 'Not specified'),
                onPressed: _value == null
                    ? null
                    : () => setState(() => _value = null),
                icon: const Icon(Icons.clear),
              ),
            ],
          ),
          Slider(
            value: _value ?? 0,
            min: 0,
            max: 5,
            divisions: 10,
            label: _value == null
                ? tr('Non indicata', 'Not specified')
                : formatNumber(_value),
            onChanged: (v) => setState(() => _value = v),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, (value: _value)),
          child: Text(tr('Salva', 'Save')),
        ),
      ],
    );
  }
}

/// Lingua dell'esame (insegnamenti offerti anche in inglese), come nel
/// modulo: due scelte e la spiegazione di cosa cambia.
class _LanguageDialog extends StatefulWidget {
  const _LanguageDialog({required this.english});
  final bool english;

  @override
  State<_LanguageDialog> createState() => _LanguageDialogState();
}

class _LanguageDialogState extends State<_LanguageDialog> {
  late bool _english = widget.english;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(tr('Lingua dell\'esame', 'Exam language')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<bool>(
            key: const Key('course-field-language'),
            segments: [
              ButtonSegment(
                value: false,
                label: Text(tr('Italiano', 'Italian')),
              ),
              ButtonSegment(value: true, label: Text(tr('Inglese', 'English'))),
            ],
            selected: {_english},
            onSelectionChanged: (v) => setState(() => _english = v.first),
          ),
          const SizedBox(height: 8),
          Text(
            tr(
              'Cambia nome, codice, docenti e libri dell\'insegnamento con '
                  'quelli della versione scelta.',
              'Changes the course name, code, instructors and books to '
                  'those of the chosen version.',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _english),
          child: Text(tr('Salva', 'Save')),
        ),
      ],
    );
  }
}

/// «Archivia», come l'interruttore del modulo: restituisce la scelta.
class _ArchiveDialog extends StatefulWidget {
  const _ArchiveDialog({required this.status});
  final CourseStatus status;

  @override
  State<_ArchiveDialog> createState() => _ArchiveDialogState();
}

class _ArchiveDialogState extends State<_ArchiveDialog> {
  late bool _archived = widget.status == CourseStatus.archived;

  @override
  Widget build(BuildContext context) {
    // stato mostrato come nel modulo: quello di prima finché non si sceglie
    final was = widget.status == CourseStatus.archived;
    final status = _archived == was
        ? widget.status
        : (_archived ? CourseStatus.archived : CourseStatus.active);
    return AlertDialog(
      scrollable: true,
      title: Text(tr('Archivia', 'Archive')),
      content: SwitchListTile(
        key: const Key('course-field-archive'),
        contentPadding: EdgeInsets.zero,
        title: Text(tr('Archivia', 'Archive')),
        subtitle: Text(
          status == CourseStatus.archived
              ? CourseStatus.archived.description
              : tr(
                  'Stato: ${status.label} (${status.description.toLowerCase()})',
                  'Status: ${status.label} (${status.description.toLowerCase()})',
                ),
        ),
        value: _archived,
        onChanged: (v) => setState(() => _archived = v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _archived),
          child: Text(tr('Salva', 'Save')),
        ),
      ],
    );
  }
}

/// Colore identificativo, con la tavolozza del modulo (null = quello
/// dell'università).
class _ColorDialog extends StatefulWidget {
  const _ColorDialog({required this.initial, required this.defaultColor});
  final int? initial;
  final Color defaultColor;

  @override
  State<_ColorDialog> createState() => _ColorDialogState();
}

class _ColorDialogState extends State<_ColorDialog> {
  late int? _color = widget.initial;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(tr('Colore identificativo', 'Identifying color')),
      content: ColorPaletteField(
        value: _color,
        defaultColor: widget.defaultColor,
        onChanged: (c) => setState(() => _color = c),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, (value: _color)),
          child: Text(tr('Salva', 'Save')),
        ),
      ],
    );
  }
}
