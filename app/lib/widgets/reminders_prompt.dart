import 'package:flutter/material.dart';

import '../core/i18n/lang.dart';
import '../core/constants/build_flags.dart';
import '../core/feedback/app_modals.dart';
import '../core/reminders/notification_prefs.dart';
import '../core/services/app_services.dart';
import 'common.dart';

/// Richiesta contestuale delle notifiche per chi non ha risposto nel passo
/// «Vuoi gli avvisi?» dell'onboarding (es. onboarding fatto con una versione
/// precedente): la prima volta che si salva una prova con una data (mai
/// all'avvio). Una sola volta: poi si decide da Impostazioni → Notifiche.
Future<void> offerExamReminders(BuildContext context, AppServices s) async {
  final r = s.reminders;
  if (!r.started || !r.notificationsSupported) return;
  if (await s.settings.get(NotificationKeys.consent) != null ||
      await s.settings.get(NotificationKeys.asked) != null) {
    return;
  }
  if (!context.mounted) return;
  final yes = await showAppDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      scrollable: true,
      title: Text(
        tr(
          'Vuoi un avviso prima delle prove?',
          'Want a reminder before your tests?',
        ),
      ),
      content: Text(
        tr(
          'UniNotes può ricordarti esami, prove in itinere ed esoneri 7 giorni '
              'prima e il giorno prima, e l\'inizio delle sessioni d\'esame. Una '
              'sola volta potrà anche chiederti una recensione'
              '${kShowDonationLink ? ' e, al massimo ogni sei mesi, invitarti a '
                        'sostenere il progetto (è facoltativo)' : ''}. '
              'Puoi cambiare tutto in Impostazioni, Notifiche.',
          'UniNotes can remind you of exams, midterms and partial exams 7 days '
              'before and the day before, and when exam sessions start. Just '
              'once it may also ask you for a review'
              '${kShowDonationLink ? ' and, at most every six months, invite you to '
                        'support the project (it is optional)' : ''}. '
              'You can change everything in Settings, Notifications.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: Text(tr('Non ora', 'Not now')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(c, true),
          child: Text(tr('Attiva gli avvisi', 'Turn on reminders')),
        ),
      ],
    ),
  );
  await s.settings.set(NotificationKeys.asked, '1');
  if (yes != true) return;
  final ok = await r.enableNotifications();
  if (!ok && context.mounted) {
    showSnack(
      context,
      tr(
        'Permesso non concesso: puoi attivare le notifiche dalle impostazioni '
            'del sistema.',
        'Permission not granted: you can turn on notifications in the system '
            'settings.',
      ),
    );
  }
}
