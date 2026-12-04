import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/i18n/lang.dart';
import '../../../core/feedback/feedback_service.dart';
import '../../../core/i18n/language_selector.dart';
import '../../../core/services/app_services.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/display_prefs.dart';
import '../../../repositories/settings_repository.dart';
import '../../../widgets/fit_segmented.dart';
import '../../notes/spell_check.dart' show SpellCheckLanguagesNote;
import '../widgets/settings_card.dart';
import 'questions_reset.dart';

/// "Aspetto": tema scuro (predefinito), chiaro o come il sistema;
/// contrasto, grandezza dei caratteri (con anteprima), «Riduci
/// animazioni» e «Ripristina le domande» («Non chiedere più»).
class AppearanceSection extends StatelessWidget {
  const AppearanceSection({super.key});

  /// Applica e salva il tema (anche dal primo passo dell'onboarding, con
  /// [ThemeModeSelector]).
  static Future<void> saveThemeMode(AppServices s, ThemeMode m) async {
    s.themeMode.value = m;
    await s.settings.set(SettingKeys.themeMode, switch (m) {
      ThemeMode.dark => 'dark',
      ThemeMode.light => 'light',
      ThemeMode.system => 'system',
    });
  }

  /// Applica e salva contrasto, caratteri e animazioni (anche dal primo
  /// passo dell'onboarding).
  static Future<void> saveDisplay(AppServices s, DisplayPrefs p) async {
    s.display.value = p;
    await s.settings.set(DisplayKeys.contrast, p.contrast.key);
    await s.settings.set(DisplayKeys.textSize, '${p.textStep}');
    await s.settings.set(DisplayKeys.reduceMotion, p.reduceMotion ? '1' : '0');
  }

  Future<void> _setDisplay(AppServices s, DisplayPrefs p) => saveDisplay(s, p);

  @override
  Widget build(BuildContext context) {
    final s = context.read<AppServices>();
    final theme = Theme.of(context);
    return SettingsCard(
      title: tr('Aspetto', 'Appearance'),
      icon: Icons.contrast,
      children: [
        Text(tr('Lingua', 'Language'), style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        const LanguageSelector(key: Key('settings-language')),
        const SizedBox(height: 16),
        const ThemeModeSelector(),
        ValueListenableBuilder<DisplayPrefs>(
          valueListenable: s.display,
          builder: (context, p, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 16),
              Text(
                tr('Contrasto', 'Contrast'),
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 8),
              FitSegmentedButton<ContrastMode>(
                segments: [
                  const FitSegment(
                    value: ContrastMode.standard,
                    label: 'Standard',
                  ),
                  FitSegment(
                    value: ContrastMode.high,
                    label: tr('Alto contrasto', 'High contrast'),
                    icon: Icons.contrast,
                  ),
                ],
                selected: {p.contrast},
                onSelectionChanged: (v) {
                  AppFeedback.of(context).toggle();
                  _setDisplay(s, p.copyWith(contrast: v.first));
                },
              ),
              const SizedBox(height: 4),
              Text(
                tr(
                  'Alto contrasto: testi più chiari, bordi più marcati e card '
                      'meno trasparenti.',
                  'High contrast: lighter text, bolder borders and less '
                      'transparent cards.',
                ),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              Text(
                tr('Grandezza dei caratteri', 'Text size'),
                style: theme.textTheme.titleSmall,
              ),
              Slider(
                value: p.textStep.toDouble(),
                min: 0,
                max: (kTextSizeSteps.length - 1).toDouble(),
                divisions: kTextSizeSteps.length - 1,
                label: kTextSizeLabels[p.textStep],
                semanticFormatterCallback: (v) => tr(
                  'Caratteri: ${kTextSizeLabels[v.round()]}',
                  'Text: ${kTextSizeLabels[v.round()]}',
                ),
                onChanged: (v) {
                  if (v.round() == p.textStep) return;
                  AppFeedback.of(context).toggle();
                  _setDisplay(s, p.copyWith(textStep: v.round()));
                },
              ),
              TextSizePreview(label: kTextSizeLabels[p.textStep]),
              const SizedBox(height: 4),
              Text(
                tr(
                  'Si somma alla grandezza scelta nelle impostazioni del '
                      'sistema.',
                  'Added to the size chosen in the system settings.',
                ),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Riduci animazioni', 'Reduce motion')),
                subtitle: Text(
                  MediaQuery.of(context).disableAnimations && !p.reduceMotion
                      ? tr(
                          'Già attivo nelle impostazioni del sistema',
                          'Already on in the system settings',
                        )
                      : tr(
                          'Pagine e conferme compaiono senza movimento',
                          'Pages and confirmations appear without motion',
                        ),
                ),
                value: p.reduceMotion,
                onChanged: (v) {
                  AppFeedback.of(context).toggle();
                  _setDisplay(s, p.copyWith(reduceMotion: v));
                },
              ),
            ],
          ),
        ),
        // scelte «Non chiedere più» di tutta l'app
        const ResetQuestionsTile(),
        // lingua del controllo ortografico mancante nel sistema (PC e Mac)
        const SpellCheckLanguagesNote(),
      ],
    );
  }
}

/// Tema scuro, chiaro o come il sistema: segue [AppServices.themeMode] e
/// salva in [SettingKeys.themeMode] (Impostazioni → Aspetto e primo passo
/// dell'onboarding).
class ThemeModeSelector extends StatelessWidget {
  const ThemeModeSelector({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.read<AppServices>();
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: s.themeMode,
      builder: (context, mode, _) => FitSegmentedButton<ThemeMode>(
        segments: [
          FitSegment(
            value: ThemeMode.dark,
            label: tr('Scuro', 'Dark'),
            icon: Icons.dark_mode_outlined,
          ),
          FitSegment(
            value: ThemeMode.light,
            label: tr('Chiaro', 'Light'),
            icon: Icons.light_mode_outlined,
          ),
          FitSegment(
            value: ThemeMode.system,
            label: tr('Sistema', 'System'),
            icon: Icons.settings_suggest_outlined,
          ),
        ],
        selected: {mode},
        onSelectionChanged: (v) async {
          AppFeedback.of(context).toggle();
          await AppearanceSection.saveThemeMode(s, v.first);
        },
      ),
    );
  }
}

/// Anteprima dei caratteri con la grandezza scelta.
class TextSizePreview extends StatelessWidget {
  const TextSizePreview({super.key, required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = context.tokens;
    return Semantics(
      label: tr('Anteprima dei caratteri: $label', 'Text size preview: $label'),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: t.innerCard,
          border: Border.all(color: t.innerBorder),
          borderRadius: BorderRadius.circular(AppScale.radiusInner),
        ),
        child: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('Analisi matematica I', 'Calculus I'),
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 2),
              Text(
                tr(
                  'Limiti notevoli · 45 min di studio oggi',
                  'Notable limits · 45 min of study today',
                ),
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
