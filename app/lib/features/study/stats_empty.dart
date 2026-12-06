import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../core/theme/app_tokens.dart';
import '../../widgets/glass.dart';
import 'course_catalog.dart';
import 'session_dialog.dart';

/// Statistiche senza nessuna sessione: una sola card che spiega cosa comparirà
/// (con un'anteprima finta, non leggibile come dato), da dove arrivano i dati
/// e i due modi per cominciare: «Inizia una sessione» (scheda Sessioni Studio)
/// e «Aggiungi a mano». Prima c'erano due messaggi vuoti uno sotto l'altro
/// (quello delle statistiche e quello dello storico).
class StatsEmptyState extends StatelessWidget {
  const StatsEmptyState({super.key, required this.catalog});

  final CourseCatalog catalog;

  Future<void> _addByHand(BuildContext context) async {
    final r = await showSessionDialog(context, catalog: catalog);
    if (r == null || !context.mounted) return;
    final s = context.read<AppServices>();
    await s.study.insertSession(r);
    s.revision.bump();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = context.tokens;
    final scheme = theme.colorScheme;
    final tabs = DefaultTabController.maybeOf(context);
    return SingleChildScrollView(
      key: const Key('stats-empty'),
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 32),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: GlassCard(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      ExcludeSemantics(
                        child: Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: scheme.primary.withValues(alpha: 0.14),
                          ),
                          child: Icon(
                            Icons.insights_outlined,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          tr(
                            'Le statistiche partono dalla prima sessione',
                            'Your stats start with your first session',
                          ),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: t.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    tr(
                      'Studia con il Focus, il cronometro o il timer, oppure '
                          'aggiungi una sessione a mano: qui vedrai quanto '
                          'studi e su cosa.',
                      'Study with Focus, the stopwatch or the timer, or add '
                          'a session by hand: here you will see how much you '
                          'study and on what.',
                    ),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: t.textSecondary,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 18),
                  _PreviewChart(color: scheme.primary, muted: t.textMuted),
                  const SizedBox(height: 18),
                  _Feature(
                    icon: Icons.bar_chart_rounded,
                    text: tr(
                      'Tempo per giorno, settimana e mese',
                      'Time per day, week and month',
                    ),
                  ),
                  _Feature(
                    icon: Icons.donut_large_outlined,
                    text: tr(
                      'Ripartizione per materia e per attività',
                      'Breakdown by subject and by activity',
                    ),
                  ),
                  _Feature(
                    icon: Icons.account_tree_outlined,
                    text: tr(
                      'Gli argomenti su cui hai passato più tempo',
                      'The topics you spent the most time on',
                    ),
                  ),
                  const SizedBox(height: 20),
                  LayoutBuilder(
                    builder: (context, box) {
                      final add = OutlinedButton.icon(
                        key: const Key('stats-empty-add'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(44, 48),
                        ),
                        onPressed: () => _addByHand(context),
                        icon: const Icon(Icons.add),
                        label: Text(tr('Aggiungi a mano', 'Add by hand')),
                      );
                      final start = tabs == null
                          ? null
                          : FilledButton.icon(
                              key: const Key('stats-empty-start'),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(44, 48),
                              ),
                              // la scheda «Sessioni Studio» (Focus,
                              // cronometro e timer)
                              onPressed: () => tabs.animateTo(1),
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: Text(
                                tr('Inizia una sessione', 'Start a session'),
                              ),
                            );
                      // stretto (telefono): uno sotto l'altro a tutta
                      // larghezza, il principale sopra; largo: in riga a
                      // destra, il principale per ultimo
                      if (box.maxWidth < 420) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ?start,
                            if (start != null) const SizedBox(height: 10),
                            add,
                          ],
                        );
                      }
                      return Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        alignment: WrapAlignment.end,
                        children: [add, ?start],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Riga «cosa vedrai»: icona e testo.
class _Feature extends StatelessWidget {
  const _Feature({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Icon(icon, size: 20, color: t.cyanSoft),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: t.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}

/// Anteprima del grafico giornaliero: sette colonne tenui di altezze fisse,
/// con la scritta «Anteprima». Solo decorazione: niente numeri, nascosta
/// alla lettura dello schermo.
class _PreviewChart extends StatelessWidget {
  const _PreviewChart({required this.color, required this.muted});

  final Color color;
  final Color muted;

  static const _heights = [0.35, 0.6, 0.45, 0.85, 0.5, 1.0, 0.3];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExcludeSemantics(
      child: Container(
        height: 112,
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: muted.withValues(alpha: 0.25)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('Anteprima', 'Preview'),
              style: theme.textTheme.labelSmall?.copyWith(color: muted),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final (i, h) in _heights.indexed) ...[
                    if (i > 0) const SizedBox(width: 10),
                    Expanded(
                      child: FractionallySizedBox(
                        heightFactor: h,
                        alignment: Alignment.bottomCenter,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.10 + h * 0.18),
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(6),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
