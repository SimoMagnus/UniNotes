import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/i18n/lang.dart';
import '../../../core/feedback/feedback_service.dart';
import '../../../core/services/app_services.dart';
import '../../../repositories/settings_repository.dart';
import '../../../widgets/common.dart';
import '../../../widgets/undo_snack_bar.dart';

/// Prefisso delle impostazioni «Non chiedere più» in tutta l'app (es.
/// `dont_ask_attachment_kind`, `dont_ask_delete_recording`): si azzerano
/// tutte insieme con «Ripristina le domande».
const String kDontAskPrefix = 'dont_ask_';

/// Scelta che «Ripristina le domande» azzera: le «Non chiedere più» e il
/// programma scelto per aprire i file, per tipo e per singolo file (hanno un
/// prefisso loro perché non si sincronizzano).
bool isResettableQuestion(String key) =>
    key.startsWith(kDontAskPrefix) ||
    key.startsWith(SettingKeys.openChoicePrefix);

/// Cancella tutte le scelte «Non chiedere più» ([isResettableQuestion]);
/// restituisce quante erano.
Future<int> resetDontAskQuestions(SettingsRepository settings) async {
  final keys = [
    for (final k in (await settings.allSettings()).keys)
      if (isResettableQuestion(k)) k,
  ];
  await settings.removeKeys(keys);
  return keys.length;
}

/// «Ripristina le domande»: dopo la conferma l'app torna a chiedere tutto
/// ciò che era stato segnato «Non chiedere più».
class ResetQuestionsTile extends StatelessWidget {
  const ResetQuestionsTile({super.key});

  Future<void> _reset(BuildContext context) async {
    AppFeedback.of(context).tap();
    final ok = await confirmDialog(
      context,
      tr('Ripristinare le domande?', 'Reset questions?'),
      tr(
        'L\'app tornerà a chiedere tutto ciò che hai segnato con «Non chiedere '
            'più» (per esempio il tipo dei file allegati o la conferma '
            'dell\'eliminazione di una registrazione) e con quale programma '
            'aprire i file.',
        'The app will ask again about everything you marked as "Don\'t ask '
            'again" (for example the type of attached files or confirming '
            'the deletion of a recording) and which program to open files '
            'with.',
      ),
    );
    if (!ok || !context.mounted) return;
    final settings = context.read<AppServices>().settings;
    // scelte di prima, per «Annulla»
    final before = {
      for (final e in (await settings.allSettings()).entries)
        if (isResettableQuestion(e.key)) e.key: e.value,
    };
    final n = await resetDontAskQuestions(settings);
    if (!context.mounted) return;
    if (n == 0) {
      showSnack(
        context,
        tr('Nessuna domanda da ripristinare.', 'No questions to reset.'),
      );
      return;
    }
    showUndoSnackBar(
      context,
      tr(
        'Domande ripristinate: l\'app chiederà di nuovo.',
        'Questions reset: the app will ask again.',
      ),
      undoneMessage: tr(
        'Scelte «Non chiedere più» rimesse com\'erano.',
        'The "Don\'t ask again" choices are back as they were.',
      ),
      onUndo: () async {
        for (final e in before.entries) {
          await settings.set(e.key, e.value);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) => ListTile(
    key: const Key('reset-questions'),
    contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.restart_alt),
    title: Text(tr('Ripristina le domande', 'Reset questions')),
    subtitle: Text(
      tr(
        'Torna a chiedere ciò che hai segnato «Non chiedere più» e con quale '
            'programma aprire i file',
        'Asks again about what you marked "Don\'t ask again" and which '
            'program to open files with',
      ),
    ),
    onTap: () => _reset(context),
  );
}
