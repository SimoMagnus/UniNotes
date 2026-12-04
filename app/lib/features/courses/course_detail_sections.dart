import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/catalog/teaching_language.dart';
import '../../core/constants/enums.dart';
import '../../core/services/app_services.dart';
import '../../core/i18n/lang.dart';
import '../../core/theme/app_tokens.dart';
import '../../models/course.dart';
import '../../models/exam.dart';
import '../../models/study.dart';
import '../../models/university.dart';
import '../../utils/grade_math.dart';
import '../../widgets/glass.dart';
import '../../widgets/math_text.dart';
import '../exams/appelli_section.dart';
import '../exams/exam_form.dart';
import '../exams/exam_tile.dart';
import '../exams/exam_ui.dart';
import 'course_field_edit.dart';
import 'course_ui.dart';

/// Contenitore a scheda per le sezioni del dettaglio corso.
class DetailSection extends StatelessWidget {
  const DetailSection({
    super.key,
    required this.title,
    required this.icon,
    required this.children,
    this.trailing,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CardHeader(title: title, icon: icon, trailing: trailing),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// Testo lungo con "Mostra tutto" se supera poche righe.
class ExpandableText extends StatefulWidget {
  const ExpandableText(this.text, {super.key, this.maxLines = 4});
  final String text;
  final int maxLines;

  @override
  State<ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<ExpandableText> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final long =
        widget.text.length > 280 ||
        '\n'.allMatches(widget.text).length >= widget.maxLines;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // programmi e descrizioni: le formule $…$ si vedono disegnate
        MathText(
          widget.text,
          maxLines: _expanded ? null : widget.maxLines,
          overflow: _expanded ? null : TextOverflow.fade,
        ),
        if (long)
          TextButton(
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(
              _expanded
                  ? tr('Mostra meno', 'Show less')
                  : tr('Mostra tutto', 'Show all'),
            ),
          ),
      ],
    );
  }
}

/// Info: docente, periodo, CFU, ore, difficoltà, studio stimato, modalità ed esame.
class CourseInfoSection extends StatelessWidget {
  const CourseInfoSection({
    super.key,
    required this.course,
    this.degreeName,
    this.universities = const {},
  });
  final Course course;
  final String? degreeName;

  /// Atenei (colore predefinito dell'insegnamento).
  final Map<String, University> universities;

  @override
  Widget build(BuildContext context) {
    final c = course;
    final outline = Theme.of(context).colorScheme.outline;
    // campo modificabile sul posto con la matita, come nel dettaglio della
    // prova (il corso di laurea resta solo da leggere, come nel modulo)
    Widget editable(Widget row, CourseField f, {TeachingLanguage? language}) =>
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: row),
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: IconButton(
                key: Key('course-edit-${f.name}'),
                tooltip: courseFieldTooltip(f),
                onPressed: c.id == null
                    ? null
                    : () => editCourseField(
                        context,
                        c,
                        f,
                        universities: universities,
                        language: language,
                      ),
                iconSize: 18,
                color: outline,
                icon: const Icon(Icons.edit_outlined),
              ),
            ),
          ],
        );
    return DetailSection(
      title: tr('Informazioni', 'Information'),
      icon: Icons.info_outline,
      children: [
        // lingua dell'esame: solo per gli insegnamenti offerti anche in
        // inglese (come nel modulo)
        _LanguageRow(
          course: c,
          builder: (lang) => editable(
            InfoRow.text(
              icon: Icons.translate_outlined,
              label: tr('Lingua dell\'esame', 'Exam language'),
              value: lang.isEnglish(c)
                  ? tr('Inglese', 'English')
                  : tr('Italiano', 'Italian'),
            ),
            CourseField.language,
            language: lang,
          ),
        ),
        editable(
          InfoRow.text(
            icon: Icons.tag,
            label: tr('Codice', 'Code'),
            value: c.code,
          ),
          CourseField.code,
        ),
        editable(
          InfoRow.text(
            icon: Icons.person_outline,
            label: tr('Docente', 'Instructor'),
            value: c.teacher,
          ),
          CourseField.teacher,
        ),
        if (degreeName != null)
          InfoRow.text(
            icon: Icons.account_balance_outlined,
            label: tr('Corso di laurea', 'Degree program'),
            value: degreeName,
          ),
        editable(
          InfoRow.text(
            icon: Icons.date_range_outlined,
            label: tr('Anno e periodo', 'Year and period'),
            value: '${yearLabel(c.year)} · ${semesterLabel(c.semester)}',
          ),
          CourseField.yearPeriod,
        ),
        editable(
          InfoRow.text(
            icon: Icons.school_outlined,
            label: tr('CFU', 'Credits'),
            value: c.cfu == null ? null : formatNumber(c.cfu),
          ),
          CourseField.cfu,
        ),
        editable(
          InfoRow.text(
            icon: Icons.archive_outlined,
            label: tr('Archivia', 'Archive'),
            value: c.status == CourseStatus.archived
                ? tr('Archiviato', 'Archived')
                : tr('No', 'No'),
          ),
          CourseField.archive,
        ),
        editable(
          InfoRow(
            icon: Icons.palette_outlined,
            label: tr('Colore identificativo', 'Identifying color'),
            child: Row(
              children: [
                Container(
                  key: const Key('course-color-swatch'),
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: courseColor(c, universities),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    c.color == null
                        ? tr('Colore dell\'università', 'University color')
                        : tr('Personalizzato', 'Custom'),
                  ),
                ),
              ],
            ),
          ),
          CourseField.color,
        ),
        editable(
          InfoRow.text(
            icon: Icons.co_present_outlined,
            label: tr('Ore di lezione totali', 'Total lecture hours'),
            value: c.lectureHours == null
                ? null
                : tr(
                    '${formatNumber(c.lectureHours)} ore',
                    '${formatNumber(c.lectureHours)} hours',
                  ),
          ),
          CourseField.lectureHours,
        ),
        editable(
          InfoRow(
            icon: Icons.whatshot_outlined,
            label: tr('Difficoltà', 'Difficulty'),
            child: c.difficulty == null
                ? const Text('—')
                : DifficultyStars(c.difficulty!),
          ),
          CourseField.difficulty,
        ),
        editable(
          InfoRow.text(
            icon: Icons.rule_outlined,
            label: tr('Modalità d\'esame', 'Exam format'),
            value: examModeLabel(c.examMode),
          ),
          CourseField.examMode,
        ),
        editable(
          InfoRow(
            icon: Icons.account_tree_outlined,
            label: tr('Struttura dell\'esame', 'Exam structure'),
            child: c.examStructure == null
                ? const Text('—')
                : ExpandableText(c.examStructure!),
          ),
          CourseField.examStructure,
        ),
        editable(
          InfoRow(
            icon: Icons.record_voice_over_outlined,
            label: tr('Orale/Scritto (facoltativo)', 'Oral/Written (optional)'),
            child: c.optionalOralInfo == null
                ? const Text('—')
                : ExpandableText(c.optionalOralInfo!),
          ),
          CourseField.optionalOral,
        ),
        editable(
          InfoRow(
            icon: Icons.topic_outlined,
            label: tr('Descrizione e argomenti', 'Description and topics'),
            child: c.description == null
                ? const Text('—')
                : ExpandableText(c.description!, maxLines: 6),
          ),
          CourseField.description,
        ),
      ],
    );
  }
}

/// Riga della lingua dell'esame: c'è solo se l'insegnamento del catalogo ha
/// anche la versione inglese. Il catalogo si legge una volta (non a ogni
/// ricaricamento del dettaglio).
class _LanguageRow extends StatefulWidget {
  const _LanguageRow({required this.course, required this.builder});
  final Course course;
  final Widget Function(TeachingLanguage lang) builder;

  @override
  State<_LanguageRow> createState() => _LanguageRowState();
}

class _LanguageRowState extends State<_LanguageRow> {
  TeachingLanguage? _lang;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _LanguageRow old) {
    super.didUpdateWidget(old);
    if (old.course.externalId != widget.course.externalId ||
        old.course.degreeId != widget.course.degreeId) {
      _lang = null;
      _load();
    }
  }

  Future<void> _load() async {
    final c = widget.course;
    if (c.externalId == null || c.degreeId == null) return;
    TeachingLanguage? lang;
    try {
      lang = await TeachingLanguage.of(context.read<AppServices>(), c);
    } catch (_) {}
    if (!mounted ||
        widget.course.externalId != c.externalId ||
        widget.course.degreeId != c.degreeId) {
      return;
    }
    if (lang != null && lang.hasEnglish) setState(() => _lang = lang);
  }

  @override
  Widget build(BuildContext context) {
    final lang = _lang;
    return lang == null ? const SizedBox.shrink() : widget.builder(lang);
  }
}

/// Prove in itinere ed esame finale del corso.
class CourseExamsSection extends StatelessWidget {
  const CourseExamsSection({
    super.key,
    required this.course,
    required this.exams,
    required this.onOpenExam,
    this.appelli,
  });
  final Course course;
  final List<Exam> exams;

  /// Appelli dell'insegnamento ([loadAppelli]); null = sezione senza.
  final AppelliData? appelli;
  final ValueChanged<Exam> onOpenExam;

  @override
  Widget build(BuildContext context) {
    final midterms = exams.where((e) => e.kind == ExamKind.midterm).toList();
    final finals = exams.where((e) => e.kind == ExamKind.finalExam).toList();
    final avg = midtermAverage(exams);
    final theme = Theme.of(context);

    Widget group(String title, List<Exam> list, String empty) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            title,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
        ),
        if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Text(empty),
          )
        else
          for (final e in list)
            _ExamWithDetails(
              exam: e,
              course: course,
              onTap: () => onOpenExam(e),
            ),
      ],
    );

    return DetailSection(
      title: tr('Prove ed esame', 'Tests and exam'),
      icon: Icons.assignment_outlined,
      trailing: PopupMenuButton<ExamKind>(
        tooltip: tr('Aggiungi', 'Add'),
        icon: const Icon(Icons.add),
        onSelected: (k) => openExamForm(context, courseId: course.id, kind: k),
        itemBuilder: (_) => [
          PopupMenuItem(
            value: ExamKind.midterm,
            child: Text(
              tr(
                'Nuova prova in itinere o esonero',
                'New midterm or partial exam',
              ),
            ),
          ),
          PopupMenuItem(
            value: ExamKind.finalExam,
            child: Text(tr('Nuovo esame finale', 'New final exam')),
          ),
        ],
      ),
      children: [
        group(
          avg == null
              ? tr('Prove in itinere e esoneri', 'Midterms and partial exams')
              : tr(
                  'Prove in itinere e esoneri · media ${formatNumber(avg, decimals: 2)}',
                  'Midterms and partial exams · average ${formatNumber(avg, decimals: 2)}',
                ),
          midterms,
          tr('Nessuna prova in itinere.', 'No midterms.'),
        ),
        group(
          tr('Esame finale', 'Final exam'),
          finals,
          tr('Nessun appello registrato.', 'No exam dates recorded.'),
        ),
        // appelli dell'insegnamento (dal database e aggiunti), modificabili
        if ((course.id, appelli) case (final id?, final data?))
          AppelliSection(
            key: const Key('course-appelli'),
            courseId: id,
            data: data,
            header: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                tr('Appelli', 'Exam dates'),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ExamWithDetails extends StatelessWidget {
  const _ExamWithDetails({
    required this.exam,
    required this.course,
    required this.onTap,
  });
  final Exam exam;
  final Course course;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hasExtra = exam.topics != null || exam.studyMaterials.isNotEmpty;
    final tile = ExamTile(
      exam: exam,
      course: course,
      showCourse: false,
      onTap: onTap,
    );
    if (!hasExtra) return tile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tile,
        Padding(
          padding: const EdgeInsets.only(left: 56),
          child: ExpansionTile(
            dense: true,
            title: Text(
              tr(
                'Argomenti e materiali da studiare',
                'Topics and study materials',
              ),
            ),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (exam.topics != null) ...[
                Text(
                  tr('Argomenti', 'Topics'),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 4),
                SelectableText(exam.topics!),
                const SizedBox(height: 8),
              ],
              if (exam.studyMaterials.isNotEmpty) ...[
                Text(
                  tr('Materiali da studiare', 'Study materials'),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                _MaterialsInline(exam.studyMaterials),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _MaterialsInline extends StatelessWidget {
  const _MaterialsInline(this.items);
  final List<String> items;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final m in items)
          openablePathTile(
            context,
            m,
            title: looksLikePath(m) ? pathBaseName(m) : m,
          ),
      ],
    );
  }
}

/// ListTile che apre il percorso locale se la voce è un percorso.
Widget openablePathTile(
  BuildContext context,
  String value, {
  required String title,
  String? subtitle,
  Widget? leading,
  bool? forcePath,
}) {
  final isPath = forcePath ?? looksLikePath(value);
  return ListTile(
    dense: true,
    contentPadding: EdgeInsets.zero,
    leading:
        leading ??
        Icon(isPath ? Icons.insert_drive_file_outlined : Icons.notes, size: 20),
    title: Text(title),
    subtitle: subtitle != null
        ? Text(subtitle)
        : (isPath
              ? Text(value, maxLines: 1, overflow: TextOverflow.ellipsis)
              : null),
    trailing: isPath ? const Icon(Icons.open_in_new, size: 18) : null,
    onTap: isPath ? () => openLocalPath(context, value) : null,
  );
}

/// Avanzamento dello studio sugli argomenti del corso.
class CourseProgressSection extends StatelessWidget {
  const CourseProgressSection({super.key, required this.topics});
  final List<Topic> topics;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = courseProgress(topics.map((t) => t.status));
    final counts = <TopicStatus, int>{};
    for (final t in topics) {
      counts[t.status] = (counts[t.status] ?? 0) + 1;
    }
    return DetailSection(
      title: tr('Avanzamento dello studio', 'Study progress'),
      icon: Icons.trending_up,
      children: [
        if (topics.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(
              tr(
                'Nessun argomento: aggiungi moduli e argomenti nella sezione Studio.',
                'No topics: add modules and topics in the Study section.',
              ),
            ),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  '${(progress * 100).round()}%',
                  style: theme.textTheme.titleMedium,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final s in TopicStatus.values)
                  if ((counts[s] ?? 0) > 0)
                    SmallBadge(
                      label: '${s.label}: ${counts[s]}',
                      color: _topicColor(context, s),
                    ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // icone di stato: almeno 3:1 sulle card in entrambi i temi
  Color _topicColor(BuildContext context, TopicStatus s) => readableOn(
    switch (s) {
      TopicStatus.notStarted => Theme.of(context).colorScheme.outline,
      TopicStatus.inProgress => Colors.blue.shade700,
      TopicStatus.partial => const Color(0xFF818CF8),
      TopicStatus.completed => Colors.green.shade700,
      TopicStatus.toReview => Colors.purple.shade400,
    },
    Theme.of(context).brightness,
    minRatio: 3,
  );
}
