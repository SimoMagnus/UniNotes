import 'dart:async';
import 'dart:io';

import '../../core/i18n/lang.dart';
import '../../core/services/loopback_oauth.dart' show isExpiredGrant;
import '../cloud/folder_sync.dart' show isNetworkError;
import '../cloud/microsoft_admin_consent.dart';
import 'ai_assistants.dart';

/// Stati di un collegamento in Collegamenti (tabella completa con i
/// messaggi in `docs/collegamenti_stati.md`).
enum LinkPhase {
  /// La build non include l'ID del servizio: accesso impossibile.
  unavailable,

  /// Mai collegato o scollegato.
  notConnected,

  /// Accesso in corso nel browser.
  connecting,

  /// Collegato, nessuna sincronizzazione ancora fatta.
  connected,

  /// Sincronizzazione in corso.
  syncing,

  /// Ultima sincronizzazione riuscita.
  synced,

  /// Senza connessione: si riprova da soli quando torna la rete.
  offline,

  /// Accesso scaduto o revocato: va rifatto.
  expired,

  /// Account universitario bloccato dall'ateneo (consenso
  /// dell'amministratore Microsoft).
  adminConsent,

  /// Errore (accesso o sincronizzazione).
  error,
}

/// Stato mostrato nella card: cosa è successo e cosa fare.
class LinkStatus {
  const LinkStatus(this.phase, this.text, {this.action});
  final LinkPhase phase;

  /// Cosa è successo.
  final String text;

  /// Cosa fare (null = niente da fare).
  final String? action;

  bool get ok => phase == LinkPhase.synced || phase == LinkPhase.connected;

  bool get isError => switch (phase) {
    LinkPhase.error || LinkPhase.expired || LinkPhase.adminConsent => true,
    _ => false,
  };

  /// Testo completo (stato e azione).
  String get message => action == null ? text : '$text $action';
}

/// Stato della card di un servizio cloud (OneDrive, Google Drive).
LinkStatus cloudStatus({
  required String service,
  required bool available,
  required bool connected,
  bool connecting = false,
  bool syncing = false,
  String? progress,
  bool expired = false,
  bool adminConsent = false,
  String? account,
  String? lastLabel,
  String? lastError,
  String? offlineMessage,
}) {
  if (!available) {
    return LinkStatus(
      LinkPhase.unavailable,
      tr(
        '$service non è disponibile in questa versione dell\'app.',
        '$service is not available in this version of the app.',
      ),
      action: tr(
        'Aggiorna UniNotes dal sito o dallo store.',
        'Update UniNotes from the website or the store.',
      ),
    );
  }
  if (connecting) {
    return LinkStatus(
      LinkPhase.connecting,
      tr(
        'Accesso a $service in corso nel browser…',
        'Signing in to $service in the browser…',
      ),
      action: tr(
        'Completa l\'accesso: poi l\'app torna in primo piano da sola.',
        'Complete the sign-in: the app then comes back to the foreground '
            'by itself.',
      ),
    );
  }
  if (!connected) {
    if (adminConsent) {
      return LinkStatus(
        LinkPhase.adminConsent,
        tr(
          'Il tuo ateneo non permette di collegare l\'account universitario.',
          'Your university does not allow connecting the university account.',
        ),
        action: tr(
          'Usa un account Microsoft personale o chiedi all\'ateneo di '
              'approvare UniNotes (link qui sotto).',
          'Use a personal Microsoft account or ask your university to '
              'approve UniNotes (link below).',
        ),
      );
    }
    return LinkStatus(
      LinkPhase.notConnected,
      tr('Non collegato.', 'Not connected.'),
      action: tr(
        'Accedi per avere file e dati dell\'app su tutti i tuoi dispositivi.',
        'Sign in to have your files and app data on all your devices.',
      ),
    );
  }
  final who = account == null || account.isEmpty || account == 'collegato'
      ? ''
      : ' ($account)';
  if (expired) {
    return LinkStatus(
      LinkPhase.expired,
      tr(
        'Collegamento interrotto: l\'accesso a $service$who è scaduto o è stato '
            'revocato.',
        'Connection interrupted: access to $service$who has expired or has '
            'been revoked.',
      ),
      action: tr(
        'Premi «Accedi di nuovo»: file e dati restano sul dispositivo e '
            'riprendono a sincronizzarsi.',
        'Press "Sign in again": files and data stay on the device and '
            'resume syncing.',
      ),
    );
  }
  if (syncing) {
    return LinkStatus(
      LinkPhase.syncing,
      progress ??
          tr(
            'Sincronizzazione con $service in corso…',
            'Syncing with $service…',
          ),
    );
  }
  if (lastError != null && lastError == offlineMessage) {
    return LinkStatus(
      LinkPhase.offline,
      tr(
        'Senza connessione: $service non è raggiungibile.',
        'No connection: $service cannot be reached.',
      ),
      action: lastLabel == null || lastLabel.startsWith('Errore')
          ? tr(
              'La sincronizzazione riparte da sola quando torna internet.',
              'Sync restarts by itself when the internet is back.',
            )
          : tr(
              'Ultima riuscita: $lastLabel. Riparte da sola quando torna '
                  'internet.',
              'Last successful: $lastLabel. It restarts by itself when the '
                  'internet is back.',
            ),
    );
  }
  final failed = lastLabel != null && lastLabel.startsWith('Errore');
  if (lastError != null || failed) {
    final why =
        lastError ?? lastLabel!.replaceFirst(RegExp(r'^Errore:\s*'), '');
    return LinkStatus(
      LinkPhase.error,
      tr('Sincronizzazione non riuscita: $why', 'Sync failed: $why'),
      action: tr(
        'Riprova con «Sincronizza ora».',
        'Try again with "Sync now".',
      ),
    );
  }
  if (lastLabel == null) {
    return LinkStatus(
      LinkPhase.connected,
      tr(
        'Collegato$who. Prima sincronizzazione in arrivo.',
        'Connected$who. First sync coming up.',
      ),
    );
  }
  return LinkStatus(
    LinkPhase.synced,
    tr(
      'Collegato$who · ultima: $lastLabel',
      'Connected$who · last: $lastLabel',
    ),
  );
}

/// Esito non riuscito di un accesso, già tradotto per lo studente.
class LinkFailure {
  const LinkFailure(this.phase, this.message, {this.retry = true});
  final LinkPhase phase;

  /// Causa e cosa fare.
  final String message;

  /// Ha senso proporre «Riprova».
  final bool retry;
}

/// Causa dell'errore di accesso a [service] e azione da proporre.
LinkFailure describeSignInError(Object e, String service) {
  final raw = '$e';
  final low = raw.toLowerCase();
  if (_offline(e, low)) {
    return LinkFailure(
      LinkPhase.offline,
      tr(
        'Nessuna connessione a internet: $service non è raggiungibile. '
            'Collegati alla rete e riprova.',
        'No internet connection: $service cannot be reached. Connect to a '
            'network and try again.',
      ),
    );
  }
  if (MicrosoftAdminConsent.isAdminConsentError(e)) {
    return LinkFailure(
      LinkPhase.adminConsent,
      tr(
        'Il tuo ateneo non permette agli studenti di collegare app esterne '
            'all\'account universitario. Usa un account Microsoft personale o '
            'chiedi all\'ateneo di approvare UniNotes.',
        'Your university does not allow students to connect external apps '
            'to the university account. Use a personal Microsoft account or '
            'ask your university to approve UniNotes.',
      ),
    );
  }
  if (low.contains('annullat') ||
      low.contains('canceled') ||
      low.contains('access_denied')) {
    return LinkFailure(
      LinkPhase.notConnected,
      tr(
        'Accesso annullato: $service non è stato collegato. Riprova quando vuoi '
            'e accetta i permessi richiesti (solo i file di UniNotes).',
        'Sign-in canceled: $service was not connected. Try again whenever you '
            'like and accept the requested permissions (only the UniNotes '
            'files).',
      ),
    );
  }
  if (low.contains('non completato') || e is TimeoutException) {
    return LinkFailure(
      LinkPhase.notConnected,
      tr(
        'L\'accesso non è stato completato entro 5 minuti. Riprova e completa '
            'l\'accesso nella pagina che si apre nel browser.',
        'Sign-in was not completed within 5 minutes. Try again and complete '
            'the sign-in on the page that opens in the browser.',
      ),
    );
  }
  if (low.contains('impossibile aprire il browser')) {
    return LinkFailure(
      LinkPhase.error,
      tr(
        'Non riesco ad aprire il browser per l\'accesso. Controlla di avere un '
            'browser predefinito e riprova.',
        'I cannot open the browser for sign-in. Check that you have a default '
            'browser and try again.',
      ),
    );
  }
  if (low.contains('non include') || low.contains('does not include')) {
    return LinkFailure(LinkPhase.unavailable, raw, retry: false);
  }
  if (isExpiredGrant(low)) {
    return LinkFailure(
      LinkPhase.expired,
      tr(
        'L\'accesso a $service è scaduto o è stato revocato: accedi di nuovo.',
        'Access to $service has expired or been revoked: sign in again.',
      ),
    );
  }
  return LinkFailure(
    LinkPhase.error,
    tr(
      'Collegamento a $service non riuscito: $raw\nRiprova; se l\'errore '
          'continua, scollega e ricollega l\'account.',
      'Connection to $service failed: $raw\nTry again; if the error '
          'continues, disconnect and reconnect the account.',
    ),
  );
}

bool _offline(Object e, String low) =>
    e is SocketException ||
    isNetworkError(e) ||
    low.contains('non raggiungibile') ||
    low.contains('cannot be reached') ||
    low.contains('non risponde') ||
    low.contains('failed host lookup');

/// Accesso riuscito.
String signInSuccessMessage(String service, String? account) {
  final who = account == null || account.isEmpty || account == 'collegato'
      ? ''
      : tr(' come $account', ' as $account');
  return tr(
    '$service collegato$who: i tuoi dati si sincronizzano su questo '
        'dispositivo e su tutti quelli collegati allo stesso account.',
    '$service connected$who: your data syncs on this device and on all the '
        'ones connected to the same account.',
  );
}

/// «Sincronizza ora» non riuscito.
String syncFailureMessage(
  String service,
  String? error, {
  bool offline = false,
}) => offline
    ? tr(
        'Senza connessione: $service non è raggiungibile. La sincronizzazione '
            'riparte da sola quando torna internet.',
        'No connection: $service cannot be reached. Sync restarts by itself '
            'when the internet is back.',
      )
    : tr(
        'Sincronizzazione con $service non riuscita'
            '${error == null ? '' : ': $error'}. Riprova tra poco.',
        'Sync with $service failed'
            '${error == null ? '' : ': $error'}. Try again shortly.',
      );

/// AI di riferimento scelta.
String aiChosenMessage(ReferenceAi a) => tr(
  'AI di riferimento: ${a.label}. In Studio e Registra l\'app aprirà '
      '${a.label} con il prompt pronto.',
  'Preferred AI: ${a.label}. In Study and Record the app will open '
      '${a.label} with the prompt ready.',
);

/// Download di un modello Whisper finito.
String whisperDownloadDone(String model) => tr(
  'Modello $model scaricato: le prossime trascrizioni possono usarlo.',
  'Model $model downloaded: upcoming transcripts can use it.',
);

/// Download di un modello Whisper non riuscito: causa e cosa fare.
String whisperDownloadFailed(String model, String? error) {
  final e = (error ?? '').trim();
  final low = e.toLowerCase();
  // messaggi in italiano o in inglese (lingua dell'app)
  if (e == 'Annullato.' || low.contains('annullat') || low.contains('cancel')) {
    return tr(
      'Download di $model annullato. Quando vuoi premi «Riprendi»: '
          'riparte da dove si era fermato.',
      'Download of $model canceled. Whenever you like, press "Resume": it '
          'restarts from where it stopped.',
    );
  }
  if (low.contains('spazio') || low.contains('space')) {
    return tr(
      'Download di $model non riuscito: $e',
      'Download of $model failed: $e',
    );
  }
  if (low.contains('interrotto') ||
      low.contains('connessione') ||
      low.contains('raggiungibile') ||
      low.contains('interrupted') ||
      low.contains('connection') ||
      low.contains('cannot be reached') ||
      low.contains('socket')) {
    return tr(
      'Download di $model interrotto: controlla la connessione e premi '
          '«Riprendi» (riparte da dove si era fermato).',
      'Download of $model interrupted: check your connection and press '
          '"Resume" (it restarts from where it stopped).',
    );
  }
  return tr(
    'Download di $model non riuscito${e.isEmpty ? '' : ': $e'}. Riprova.',
    'Download of $model failed${e.isEmpty ? '' : ': $e'}. Try again.',
  );
}
