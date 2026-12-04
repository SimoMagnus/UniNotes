import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/constants/enums.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_tokens.dart';
import '../../models/study.dart';
import '../../widgets/common.dart';
import '../../widgets/glass.dart';
import 'course_catalog.dart';
import 'minutes_bar_chart.dart';
import 'sessions_tab.dart';
import 'study_stats.dart';
import 'study_widgets.dart';
import '../../utils/dates.dart';
import '../../core/i18n/lang.dart';

enum _Range {
  week('7 giorni', '7 days', 7),
  month('30 giorni', '30 days', 30),
  all('Sempre', 'All time', null);

  const _Range(this._it, this._en, this.days);
  final String _it;
  final String _en;
  String get label => tr(_it, _en);
  final int? days;
}

class _StatsData {
  const _StatsData(this.sessions, this.topicNames);
  final List<StudySession> sessions;
  final Map<int, String> topicNames;
}

/// Scheda "Statistiche": totali, ripartizioni e grafici temporali.
class StatsTab extends StatefulWidget {
  const StatsTab({super.key, required this.catalog});
  final CourseCatalog catalog;

  @override
  State<StatsTab> createState() => _StatsTabState();
}

class _StatsTabState extends State<StatsTab> {
  _Range _range = _Range.month;

  /// Materia della card «Per argomento» (null = «Tutte le materie»).
  int? _topicCourse;

  @override
  Widget build(BuildContext context) {
    return RevisionBuilder<_StatsData>(
      load: (s) async {
        final sessions = await s.study.sessions();
        final topics = await s.study.allTopics();
        return _StatsData(sessions, {for (final t in topics) t.id!: t.name});
      },
      builder: (context, all) {
        final data = _StatsData([
          for (final x in all.sessions)
            if (widget.catalog.shows(x.courseId)) x,
        ], all.topicNames);
        if (data.sessions.isEmpty) {
          // lo storico resta, con «Aggiungi» per una sessione a mano
          return ListView(
            padding: const EdgeInsets.only(top: 8, bottom: 24),
            children: [
              EmptyState(
                icon: Icons.insights_outlined,
                message: tr(
                  'Ancora nessuna sessione di studio: le statistiche '
                      'compariranno qui.',
                  'No study sessions yet: your statistics will show up here.',
                ),
              ),
              SessionHistory(catalog: widget.catalog),
            ],
          );
        }
        return _content(context, data);
      },
    );
  }

  Widget _content(BuildContext context, _StatsData data) {
    final now = DateTime.now();
    final days = _range.days;
    final from = days == null
        ? null
        : DateTime(now.year, now.month, now.day - days + 1);
    final inRange = from == null
        ? data.sessions
        : data.sessions.where((s) => !s.start.isBefore(from)).toList();
    final color = Theme.of(context).colorScheme.primary;
    final total = totalMinutes(inRange);

    // grafici sempre sugli stessi periodi (non dipendono dalla scelta in
    // alto): 7 giorni (oggi compreso), 4 settimane da lunedì a domenica
    // (questa compresa), 6 mesi (questo compreso)
    final charts = [
      _ChartCard(
        title: tr('Giornaliero (ultimi 7 giorni)', 'Daily (last 7 days)'),
        child: MinutesBarChart(
          totals: dailyTotals(data.sessions, today: now, days: 7),
          labelOf: DateFormat('E d', AppLang.intlLocale).format,
          tooltipOf: formatShortWeekdayDmy,
          color: color,
        ),
      ),
      _ChartCard(
        title: tr('Mensile (ultime 4 settimane)', 'Monthly (last 4 weeks)'),
        child: MinutesBarChart(
          totals: weeklyTotals(data.sessions, today: now, weeks: 4),
          labelOf: DateFormat('dd/MM').format,
          tooltipOf: (d) => tr(
            'Settimana dal ${DateFormat('dd/MM').format(d)} al '
                '${DateFormat('dd/MM').format(DateTime(d.year, d.month, d.day + 6))}',
            'Week from ${DateFormat('dd/MM').format(d)} to '
                '${DateFormat('dd/MM').format(DateTime(d.year, d.month, d.day + 6))}',
          ),
          color: color,
        ),
      ),
      _ChartCard(
        title: tr('Semestrale (ultimi 6 mesi)', 'Half-yearly (last 6 months)'),
        child: MinutesBarChart(
          totals: monthlyTotals(data.sessions, today: now, months: 6),
          labelOf: DateFormat('MMM', AppLang.intlLocale).format,
          tooltipOf: DateFormat('MMMM y', AppLang.intlLocale).format,
          color: color,
        ),
      ),
    ];

    // card «Per argomento»: tutte le materie o una sola (solo quelle con
    // almeno una sessione, nell'ordine scelto in Studio)
    final studied = {for (final x in data.sessions) x.courseId};
    final topicCourses = [
      for (final c in widget.catalog.courses)
        if (studied.contains(c.id)) c,
    ];
    final topicCourse = topicCourses.any((c) => c.id == _topicCourse)
        ? _topicCourse
        : null;
    final topicSessions = topicCourse == null
        ? inRange
        : [
            for (final x in inRange)
              if (x.courseId == topicCourse) x,
          ];

    final breakdowns = [
      _BreakdownCard(
        key: const Key('stats-by-course'),
        total: total,
        title: tr('Per materia', 'By course'),
        showPercent: false,
        rows: [
          for (final e in sortedByMinutes(minutesByCourse(inRange)))
            _Row(
              widget.catalog.nameOf(e.key),
              e.value,
              widget.catalog.colorOf(e.key),
            ),
        ],
      ),
      _BreakdownCard(
        key: const Key('stats-by-topic'),
        total: totalMinutes(topicSessions),
        title: tr('Per argomento', 'By topic'),
        showPercent: false,
        filter: topicCourses.isEmpty
            ? null
            : ChoiceBox<int?>(
                key: const Key('stats-topic-course'),
                tooltip: tr('Materia degli argomenti', 'Course of the topics'),
                value: topicCourse,
                items: [
                  (null, tr('Tutte le materie', 'All courses')),
                  // solo il nome dell'insegnamento
                  for (final c in topicCourses) (c.id, c.name),
                ],
                onChanged: (v) => setState(() => _topicCourse = v),
              ),
        rows: [
          for (final e in sortedByMinutes(
            minutesByTopic(topicSessions),
          ).take(15))
            _Row(
              e.key == null
                  ? tr('Senza argomento', 'No topic')
                  : data.topicNames[e.key] ??
                        tr('Argomento eliminato', 'Deleted topic'),
              e.value,
              color,
            ),
        ],
      ),
      _BreakdownCard(
        key: const Key('stats-by-activity'),
        total: total,
        title: tr('Per attività', 'By activity'),
        rows: [
          for (final e in sortedByMinutes(minutesByActivity(inRange)))
            _Row(
              e.key.label,
              e.value,
              // colori Material leggibili anche sul bianco del tema chiaro
              readableOn(
                _activityColor(e.key),
                Theme.of(context).brightness,
                minRatio: 3,
              ),
            ),
        ],
      ),
    ];

    final wide = context.isWide;
    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: SegmentedButton<_Range>(
            segments: [
              for (final r in _Range.values)
                ButtonSegment(value: r, label: Text(r.label)),
            ],
            selected: {_range},
            onSelectionChanged: (s) => setState(() => _range = s.first),
          ),
        ),
        _Summary(sessions: inRange, days: days),
        if (wide) ...[
          _grid(breakdowns),
          _grid(charts),
        ] else ...[
          ...breakdowns,
          ...charts,
        ],
        // storico delle sessioni (prima in Sessioni Studio)
        SessionHistory(catalog: widget.catalog),
      ],
    );
  }

  /// Più colonne su schermi larghi.
  Widget _grid(List<Widget> children) => LayoutBuilder(
    builder: (context, c) {
      final cols = c.maxWidth >= 1200 ? 3 : 2;
      final w = (c.maxWidth / cols).floorToDouble();
      return Wrap(
        children: [for (final x in children) SizedBox(width: w, child: x)],
      );
    },
  );

  static Color _activityColor(ActivityType a) => switch (a) {
    ActivityType.theory => Colors.indigo,
    ActivityType.exercises => Colors.teal,
    ActivityType.review => Colors.purple,
    ActivityType.reading => Colors.brown,
    ActivityType.simulation => Colors.deepOrange,
    ActivityType.other => Colors.blueGrey,
  };
}

class _Summary extends StatelessWidget {
  const _Summary({required this.sessions, required this.days});
  final List<StudySession> sessions;
  final int? days;

  @override
  Widget build(BuildContext context) {
    final total = totalMinutes(sessions);
    final activeDays = sessions.map((s) => dayStart(s.start)).toSet().length;
    final d = days;
    final perDay = d != null
        ? total ~/ d
        : (activeDays == 0 ? 0 : total ~/ activeDays);
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _Tile(
            tr('Tempo totale', 'Total time'),
            formatMinutes(total),
            Icons.timer,
          ),
          _Tile(
            tr('Di cui in Focus', 'Of which in Focus'),
            formatMinutes(totalMinutes(sessions.where((s) => s.focus))),
            Icons.center_focus_strong_outlined,
          ),
          _Tile(
            tr('Sessioni', 'Sessions'),
            '${sessions.length}',
            Icons.event_note,
          ),
          _Tile(
            tr('Giorni di studio', 'Study days'),
            '$activeDays',
            Icons.calendar_today,
          ),
          _Tile(
            days != null
                ? tr('Media al giorno', 'Daily average')
                : tr('Media per giorno attivo', 'Average per active day'),
            formatMinutes(perDay),
            Icons.trending_up,
          ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile(this.label, this.value, this.icon);
  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: 170,
      child: GlassCard(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: theme.colorScheme.primary),
              const SizedBox(height: 4),
              Text(value, style: theme.textTheme.titleLarge),
              Text(label, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChartCard extends StatelessWidget {
  const _ChartCard({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => GlassCard(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 20),
          child,
        ],
      ),
    ),
  );
}

class _Row {
  const _Row(this.label, this.minutes, this.color);
  final String label;
  final int minutes;
  final Color color;
}

class _BreakdownCard extends StatelessWidget {
  const _BreakdownCard({
    super.key,
    required this.title,
    required this.rows,
    required this.total,
    this.showPercent = true,
    this.filter,
  });
  final String title;
  final List<_Row> rows;

  /// Totale del periodo: le barre mostrano la quota sul totale.
  final int total;

  /// false: la barra senza la percentuale sul totale («Per materia», «Per
  /// argomento»).
  final bool showPercent;

  /// Casella di scelta sotto il titolo (la materia in «Per argomento»).
  final Widget? filter;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            if (filter != null)
              Padding(padding: const EdgeInsets.only(top: 4), child: filter),
            const SizedBox(height: 8),
            if (rows.isEmpty)
              Text(tr('Nessun dato nel periodo.', 'No data in this period.')),
            for (final r in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // solo il nome (niente pallino): il colore resta
                    // nella barra
                    Row(
                      children: [
                        Expanded(
                          child: Text(r.label, overflow: TextOverflow.ellipsis),
                        ),
                        Text(formatMinutes(r.minutes)),
                      ],
                    ),
                    const SizedBox(height: 4),
                    ProgressRow(
                      value: total == 0 ? 0 : r.minutes / total,
                      color: r.color,
                      showPercent: showPercent,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
