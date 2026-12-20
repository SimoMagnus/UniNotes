import 'package:flutter/material.dart';

import '../../core/feedback/feedback_service.dart';
import '../../core/feedback/motion.dart';
import '../../core/i18n/lang.dart';
import '../../widgets/docked_controls.dart';
import '../../core/theme/app_tokens.dart';
import 'study_timer.dart';

/// Barra del cronometro in corso in fondo a Sessioni Studio, quando la
/// card del cronometro è fuori schermo: tempo e comandi (Pausa, Riprendi,
/// Salva) sempre a portata, senza scorrere. Il timer (Focus) ha già il suo
/// riquadro flottante sopra tutte le schermate ([FocusPill]).
///
/// Resta nell'albero: compare e sparisce scorrendo e sfumando ([visible]),
/// senza cambiare la misura dell'elenco.
class SessionBar extends StatelessWidget {
  const SessionBar({super.key, required this.visible, required this.onSave});

  final bool visible;

  /// «Salva» del cronometro (stessa azione della card).
  final Future<void> Function(BuildContext context) onSave;

  /// Spazio da lasciare in fondo all'elenco mentre la barra può comparire.
  static const double reserve = 96;

  @override
  Widget build(BuildContext context) {
    final duration = motion(context, const Duration(milliseconds: 200));
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedSlide(
        offset: visible ? Offset.zero : const Offset(0, 1.2),
        duration: duration,
        curve: Curves.easeOutCubic,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: duration,
          child: ExcludeSemantics(
            excluding: !visible,
            child: _FitHeight(
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: DockedControls.maxControlsScale,
                // fondo pieno con la tinta del riquadro del timer: l'elenco
                // che scorre sotto non si legge attraverso la barra
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppScale.radiusCard),
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: _background(context),
                      ),
                      border: Border.all(color: context.tokens.navBorder),
                      boxShadow: Theme.of(context).brightness == Brightness.dark
                          ? const [
                              BoxShadow(
                                color: Color(0x99000000),
                                offset: Offset(0, 10),
                                blurRadius: 24,
                                spreadRadius: -6,
                              ),
                            ]
                          : context.tokens.floatShadows,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                      child: _BarBody(onSave: onSave),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Se l'elenco lascia meno spazio della barra (telefono basso girato,
/// caratteri grandi), la barra si rimpicciolisce tutta: tempo e comandi
/// restano interi, mai tagliati.
class _FitHeight extends StatelessWidget {
  const _FitHeight({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        if (!c.hasBoundedHeight || !c.hasBoundedWidth) return child;
        return FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.bottomCenter,
          child: SizedBox(width: c.maxWidth, child: child),
        );
      },
    );
  }
}

/// La tinta del riquadro del timer ([FloatingPill]) su una base del tutto
/// opaca: sotto passa l'elenco che scorre e non deve leggersi.
List<Color> _background(BuildContext context) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final base = dark ? const Color(0xFF0A1424) : const Color(0xFFFFFFFF);
  return [
    for (final c in context.tokens.navGradient) Color.alphaBlend(c, base),
  ];
}

class _BarBody extends StatelessWidget {
  const _BarBody({required this.onSave});
  final Future<void> Function(BuildContext context) onSave;

  @override
  Widget build(BuildContext context) {
    final sw = StudyTimer.instance;
    return ListenableBuilder(
      listenable: sw,
      builder: (context, _) {
        final theme = Theme.of(context);
        final timeStyle = theme.textTheme.titleLarge?.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        final time = formatElapsed(sw.elapsed);
        final status = sw.isRunning
            ? tr('Cronometro in corso', 'Stopwatch running')
            : tr('In pausa', 'Paused');
        final actions = [
          sw.isRunning
              ? IconButton.outlined(
                  key: const Key('session-bar-pause'),
                  tooltip: tr('Pausa', 'Pause'),
                  onPressed: () {
                    AppFeedback.of(context).tap();
                    sw.pause();
                  },
                  icon: const Icon(Icons.pause_rounded),
                )
              : IconButton.filled(
                  key: const Key('session-bar-resume'),
                  tooltip: tr('Riprendi', 'Resume'),
                  onPressed: sw.isActive
                      ? () {
                          AppFeedback.of(context).tap();
                          sw.start();
                        }
                      : null,
                  icon: const Icon(Icons.play_arrow_rounded),
                ),
          IconButton.filledTonal(
            key: const Key('session-bar-save'),
            tooltip: tr('Salva', 'Save'),
            onPressed: sw.isActive ? () => onSave(context) : null,
            icon: const Icon(Icons.save_outlined),
          ),
        ];
        return Row(
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      time,
                      key: const Key('session-bar-time'),
                      maxLines: 1,
                      style: timeStyle,
                    ),
                  ),
                  Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium,
                  ),
                ],
              ),
            ),
            for (final a in actions)
              Padding(padding: const EdgeInsets.only(left: 4), child: a),
          ],
        );
      },
    );
  }
}
