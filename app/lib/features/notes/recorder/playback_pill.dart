import 'package:flutter/material.dart';

import '../../../core/i18n/lang.dart';
import '../../../core/services/now_playing.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../widgets/floating_pill.dart';
import 'recording_meta.dart' show clockLabel;

/// Riquadro «In riproduzione» sopra le schermate (come quelli della
/// registrazione e del Focus): una lezione o un file audio/video che
/// continua in una sezione nascosta (desktop). Nome, posizione,
/// play/pausa e X (pausa e riquadro chiuso). Tocco → la pagina del lettore.
class PlaybackPill extends StatelessWidget {
  const PlaybackPill({
    super.key,
    required this.entry,
    required this.onOpen,
    required this.onClose,
    required this.onDrag,
  });

  final PlaybackEntry entry;
  final VoidCallback onOpen;
  final VoidCallback onClose;
  final ValueChanged<Offset> onDrag;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      // si ridisegna una volta al secondo (posizione a secondi interi)
      listenable: Listenable.merge([
        entry.playing,
        entry.position,
        entry.total,
      ]),
      builder: (context, _) {
        final t = context.tokens;
        final playing = entry.playing.value;
        final pos = entry.position.value;
        final total = entry.total.value;
        final name = entry.title();
        final status =
            '${clockLabel(pos)} · '
            '${playing ? tr('In riproduzione', 'Playing') : tr('In pausa', 'Paused')}';
        final progress = total > Duration.zero
            ? (pos.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0)
            : 0.0;
        return FloatingPill(
          semanticsLabel: tr(
            'In riproduzione: $name, $status. Tocca per aprirla',
            'Now playing: $name, $status. Tap to open it',
          ),
          leading: SizedBox.square(
            dimension: 24,
            child: Stack(
              alignment: Alignment.center,
              children: [
                CircularProgressIndicator(
                  value: progress,
                  strokeWidth: 3,
                  color: playing ? t.cyan : t.textMuted,
                  backgroundColor: t.textPrimary.withValues(alpha: 0.12),
                ),
                Icon(
                  Icons.headphones_rounded,
                  size: 12,
                  color: playing ? t.cyan : t.textMuted,
                ),
              ],
            ),
          ),
          title: name,
          status: status,
          onOpen: onOpen,
          onDrag: onDrag,
          actions: [
            PillButton(
              icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              label: playing
                  ? tr('Metti in pausa', 'Pause')
                  : tr('Riprendi', 'Resume'),
              onTap: entry.onToggle,
            ),
            PillButton(
              icon: Icons.close_rounded,
              label: tr('Ferma e chiudi il riquadro', 'Stop and close'),
              onTap: onClose,
            ),
          ],
        );
      },
    );
  }
}
