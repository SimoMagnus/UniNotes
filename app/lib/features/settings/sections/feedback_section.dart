import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/i18n/lang.dart';
import '../../../core/feedback/feedback_service.dart';
import '../../../core/services/app_services.dart';
import '../widgets/settings_card.dart';

/// "Suoni e vibrazioni": suoni brevi e discreti (salvataggi, Focus,
/// registrazione) e vibrazioni sul telefono.
class FeedbackSection extends StatelessWidget {
  const FeedbackSection({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.read<AppServices>();
    final fb = s.feedback;
    return SettingsCard(
      title: tr('Suoni e vibrazioni', 'Sounds and vibration'),
      icon: Icons.graphic_eq,
      children: [
        ValueListenableBuilder<FeedbackPrefs>(
          valueListenable: fb.prefs,
          builder: (context, p, _) => Column(
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.volume_up_outlined),
                title: Text(tr('Suoni', 'Sounds')),
                subtitle: Text(
                  tr(
                    'Brevi e discreti: salvataggi, argomenti completati, '
                        'sessioni Focus e registrazione.',
                    'Short and discreet: saves, completed topics, Focus '
                        'sessions and recording.',
                  ),
                ),
                value: p.sounds,
                onChanged: (v) => fb.setSounds(s.settings, v),
              ),
              if (fb.phone)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.vibration),
                  title: Text(tr('Vibrazioni', 'Vibration')),
                  subtitle: Text(
                    tr(
                      'Un tocco leggero su pulsanti, interruttori e '
                          'conferme.',
                      'A light tap on buttons, switches and confirmations.',
                    ),
                  ),
                  value: p.haptics,
                  onChanged: (v) => fb.setHaptics(s.settings, v),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
