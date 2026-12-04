import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../widgets/fit_segmented.dart';
import '../feedback/feedback_service.dart';
import '../services/app_services.dart';
import 'lang.dart';

/// Scelta della lingua dell'app (Italiano / English): prima schermata della
/// configurazione iniziale e Impostazioni → Aspetto. Preimpostata sulla
/// lingua del sistema; si applica subito e si salva.
class LanguageSelector extends StatelessWidget {
  const LanguageSelector({super.key});

  static Future<void> save(AppServices s, AppLanguage l) async {
    await AppLang.apply(l);
    await s.settings.set(AppLang.settingKey, l.key);
    await AppLang.setNative(l);
    // notifiche già pianificate e widget della Home nella nuova lingua
    if (s.remindersStarted) {
      try {
        await s.reminders.refresh();
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.read<AppServices>();
    return ValueListenableBuilder<AppLanguage>(
      valueListenable: AppLang.current,
      builder: (context, lang, _) => FitSegmentedButton<AppLanguage>(
        segments: [
          for (final l in AppLanguage.values)
            FitSegment(value: l, label: l.label, icon: Icons.translate),
        ],
        selected: {lang},
        onSelectionChanged: (v) {
          AppFeedback.of(context).toggle();
          save(s, v.first);
        },
      ),
    );
  }
}
