import 'package:flutter/material.dart';

import '../../core/academic/student_profile.dart';
import '../../core/constants/enums.dart';
import '../../core/i18n/lang.dart';
import '../../core/theme/app_theme.dart';
import '../../models/exam.dart';
import '../../widgets/common.dart';
import '../../widgets/glass.dart';
import '../courses/course_ui.dart';
import 'exam_stats.dart';
import 'exam_ui.dart';

/// Tab "Medie": media ponderata (CFU) e aritmetica, CFU acquisiti, complessiva
/// (con la base di laurea su 110) e per anno.
class AveragesTab extends StatelessWidget {
  const AveragesTab({super.key, required this.data, required this.onSelect});

  final ExamsData data;
  final ValueChanged<Exam> onSelect;

  @override
  Widget build(BuildContext context) {
    final profile = data.profile;
    final overall = AverageSummary(
      tr('Complessiva', 'Overall'),
      profile == null ? data.exams : data.pathExams,
      data.courses,
    );
    final wide = context.isWide;

    // Università presenti tra i corsi (o tra le università note).
    final uniIds = <String?>{
      ...data.courses.values.map((c) => c.universityId),
    }.toList()..sort((a, b) => (a ?? 'zzz').compareTo(b ?? 'zzz'));

    final left = <Widget>[
      SectionHeader(tr('Media complessiva', 'Overall average')),
      _SummaryCard(
        summary: overall,
        color: Theme.of(context).colorScheme.primary,
        showBase: true,
      ),
      if (profile != null)
        ..._yearSections(context, profile)
      else
        for (final uid in uniIds) ..._universitySection(context, uid),
    ];
    final right = <Widget>[
      SectionHeader(tr('Dettaglio per corso', 'Breakdown by course')),
      _CourseBreakdown(data: data, onSelect: onSelect),
    ];

    if (data.exams.isEmpty && data.degrees.isEmpty) {
      return EmptyState(
        icon: Icons.calculate_outlined,
        message: tr(
          'Nessun esame registrato.\nLe medie compaiono quando segni un esame come "Superato" con il voto.',
          'No exams recorded.\nAverages appear when you mark an exam as "Passed" with a grade.',
        ),
      );
    }

    if (wide) {
      return SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 96),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: left,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: right,
              ),
            ),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 96),
      children: [...left, ...right],
    );
  }

  /// Media ponderata di ogni anno del piano (esami dei corsi di quell'anno).
  List<Widget> _yearSections(BuildContext context, StudentProfile p) {
    final color = Theme.of(context).colorScheme.primary;
    final exams = data.pathExams;
    return [
      for (final y in planYearsOf(p)) ...[
        SectionHeader(p.yearChipLabel(y)),
        _SummaryCard(
          summary: AverageSummary(
            p.yearChipLabel(y),
            exams.where((e) => data.courses[e.courseId]?.year == y),
            data.courses,
          ),
          color: color,
        ),
      ],
    ];
  }

  List<Widget> _universitySection(BuildContext context, String? uid) {
    final courseIds = {
      for (final c in data.courses.values)
        if (c.universityId == uid) c.id,
    };
    final exams = data.exams
        .where((e) => courseIds.contains(e.courseId))
        .toList();
    final color = universityColor(uid, data.universities);
    final name = uid == null
        ? tr('Altri corsi', 'Other courses')
        : (data.universities[uid]?.name ?? uid);

    // Corsi di laurea con almeno un corso associato.
    final degreeIds = <String>{
      for (final c in data.courses.values)
        if (c.universityId == uid && c.degreeId != null) c.degreeId!,
    };
    final degreeNames = {for (final d in data.degrees) d.id: d.name};

    return [
      SectionHeader(name),
      _SummaryCard(
        summary: AverageSummary(name, exams, data.courses),
        color: color,
      ),
      if (degreeIds.length > 1)
        for (final did in degreeIds)
          _SummaryCard(
            summary: AverageSummary(
              degreeNames[did] ?? did,
              exams.where((e) => data.courses[e.courseId]?.degreeId == did),
              data.courses,
            ),
            color: color,
            showTitle: true,
          ),
    ];
  }
}

/// Separatore decimale secondo la lingua (virgola in italiano).
String _dec(String s) => AppLang.isEnglish ? s : s.replaceAll('.', ',');

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.summary,
    required this.color,
    this.showTitle = false,
    this.showBase = false,
  });
  final AverageSummary summary;
  final Color color;
  final bool showTitle;

  /// Voto di laurea di partenza (media ponderata su 110): solo nella media
  /// complessiva, l'unica che conta per la laurea.
  final bool showBase;

  @override
  Widget build(BuildContext context) {
    final r = summary.result;
    final base = r.graduationBase;
    return GlassCard(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showTitle) ...[
              Text(
                summary.label,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 8),
            ],
            // Riquadri della stessa larghezza: quanti ne stanno per riga
            // (almeno 150 px l'uno), allargati a riempirla.
            LayoutBuilder(
              builder: (context, c) {
                const gap = 8.0;
                final stats = [
                  _Stat(
                    label: tr(
                      'Media ponderata (CFU)',
                      'Weighted average (credits)',
                    ),
                    value: r.weightedAverage == null
                        ? '—'
                        : _dec(r.weightedAverage!.toStringAsFixed(2)),
                    color: color,
                    big: true,
                  ),
                  _Stat(
                    label: tr('Media aritmetica', 'Arithmetic average'),
                    value: r.arithmeticAverage == null
                        ? '—'
                        : _dec(r.arithmeticAverage!.toStringAsFixed(2)),
                    color: color,
                  ),
                  _Stat(
                    label: tr('CFU acquisiti', 'Credits earned'),
                    value: formatNumber(summary.cfu),
                    color: color,
                  ),
                  _Stat(
                    label: tr('Esami superati', 'Exams passed'),
                    value: '${summary.passed}',
                    color: color,
                  ),
                  if (showBase)
                    _Stat(
                      label: tr('Base di laurea', 'Graduation base score'),
                      value: base == null
                          ? '—'
                          : '${_dec(base.toStringAsFixed(1))}/110',
                      color: color,
                    ),
                ];
                final cols = ((c.maxWidth + gap) / (150 + gap)).floor().clamp(
                  1,
                  stats.length,
                );
                final w = (c.maxWidth - gap * (cols - 1)) / cols;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final s in stats) SizedBox(width: w, child: s),
                  ],
                );
              },
            ),
            if (r.count > 0 && r.totalCfu == 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  tr(
                    'Media ponderata non calcolabile: CFU mancanti negli esami e nei corsi.',
                    'Weighted average cannot be calculated: credits are missing in the exams and courses.',
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({
    required this.label,
    required this.value,
    required this.color,
    this.big = false,
  });
  final String label;
  final String value;
  final Color color;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: big ? 0.14 : 0.06),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style:
                (big
                        ? theme.textTheme.headlineMedium
                        : theme.textTheme.titleLarge)
                    ?.copyWith(color: color, fontWeight: FontWeight.bold),
          ),
          Text(label, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _CourseBreakdown extends StatelessWidget {
  const _CourseBreakdown({required this.data, required this.onSelect});
  final ExamsData data;
  final ValueChanged<Exam> onSelect;

  @override
  Widget build(BuildContext context) {
    final passed =
        (data.profile == null ? data.exams : data.pathExams)
            .where(
              (e) =>
                  e.kind == ExamKind.finalExam && e.status == ExamStatus.passed,
            )
            .toList()
          ..sort(
            (a, b) => (data.courses[a.courseId]?.name ?? '').compareTo(
              data.courses[b.courseId]?.name ?? '',
            ),
          );
    if (passed.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          tr('Nessun esame finale superato.', 'No final exams passed.'),
        ),
      );
    }
    final totalCfu = passed.fold<double>(
      0,
      (s, e) =>
          s +
          ((e.grade != null || e.laude)
              ? (e.cfu ?? data.courses[e.courseId]?.cfu ?? 0)
              : 0),
    );
    return GlassCard(
      child: Column(
        children: [for (final e in passed) _breakdownRow(context, e, totalCfu)],
      ),
    );
  }

  Widget _breakdownRow(BuildContext context, Exam e, double totalCfu) {
    final course = data.courses[e.courseId];
    final cfu = e.cfu ?? course?.cfu;
    final graded = e.grade != null || e.laude;
    final weight = graded && cfu != null && totalCfu > 0
        ? cfu / totalCfu * 100
        : null;
    // solo il nome dell'insegnamento: niente pallino né sigla dell'ateneo
    return ListTile(
      dense: true,
      onTap: () => onSelect(e),
      title: Text(course?.name ?? tr('Corso sconosciuto', 'Unknown course')),
      subtitle: Text(
        [
          formatCfu(cfu),
          if (e.date != null) formatDate(e.date!, weekday: false),
          if (weight != null)
            tr(
              'peso ${weight.toStringAsFixed(1).replaceAll('.', ',')}%',
              'weight ${weight.toStringAsFixed(1)}%',
            ),
          if (!graded)
            tr(
              'senza voto (non entra in media)',
              'no grade (not in the average)',
            ),
        ].join(' · '),
      ),
      // voto largo al massimo 96 px (rimpicciolito se serve): in una colonna
      // stretta con i caratteri grandi «30 e lode» occupava tutta la riga e
      // ListTile non aveva più spazio per il nome («Trailing widget consumes
      // the entire tile width»)
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 96),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerEnd,
          child: Text(
            gradeLabel(e) ?? tr('Idoneo', 'Pass'),
            maxLines: 1,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      ),
    );
  }
}
