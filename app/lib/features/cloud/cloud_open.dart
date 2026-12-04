import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/i18n/lang.dart';
import '../../core/services/external_launcher.dart';
import '../../core/services/loopback_oauth.dart';
import 'cloud_drive_service.dart';
import 'folder_sync.dart';
import 'google_drive_client.dart' show DriveException;
import 'graph_client.dart' show GraphException;

// «Apri in Excel», «Apri in Fogli Google»…: la copia sul cloud di un file
// sincronizzato (materiale, allegato, libro) si apre nel programma della
// suite del servizio, accanto ad «Apri» e «Apri con…» che aprono la copia
// sul dispositivo.
//
// - OneDrive: sul PC (Windows) l'app di Office con lo schema
//   `ms-excel:ofe|u|<webDavUrl>` (Office URI Schemes), se lo schema è
//   registrato da Office; se l'app non c'è o non si apre, Office per il web
//   (`webUrl`) nel browser. Sul Mac, su iPhone/iPad, su Android e su Linux
//   subito `webUrl` (sul Mac e su iOS url_launcher passa l'indirizzo da
//   `URL(string:)`, che rifiuta o riscrive «|»; su Android gli schemi non
//   sono documentati); sul telefono il link apre l'app di OneDrive/Office se
//   installata.
// - Google Drive: `webViewLink`, che Google apre nell'editor adatto
//   (Documenti, Fogli, Presentazioni Google in modalità Office); sul
//   telefono il link apre l'app di Google, se installata.
//
// Solo i tipi che la suite modifica ([suiteAppFor]); per PDF, immagini e
// gli altri la voce non c'è (si aprono già bene con «Apri»). Fonti in
// docs/onedrive_setup.md e docs/google_drive_setup.md.

/// Suite del servizio cloud.
enum CloudSuite {
  microsoft,
  google;

  static CloudSuite of(CloudDriveService s) =>
      s.prefix == 'gdrive' ? google : microsoft;
}

/// Programma della suite: testi, fogli di calcolo, presentazioni.
enum SuiteApp { documents, spreadsheets, presentations }

/// Tipi che Word, Excel e PowerPoint aprono e modificano (app e Office per
/// il web, che converte i formati vecchi).
const _microsoftTypes = {
  SuiteApp.documents: {'.doc', '.docx', '.docm', '.dot', '.dotx', '.dotm'},
  SuiteApp.spreadsheets: {
    '.xls',
    '.xlsx',
    '.xlsm',
    '.xlsb',
    '.xlt',
    '.xltx',
    '.xltm',
  },
  SuiteApp.presentations: {
    '.ppt',
    '.pptx',
    '.pptm',
    '.pps',
    '.ppsx',
    '.ppsm',
    '.pot',
    '.potx',
    '.potm',
  },
};

/// Tipi della modalità Office di Documenti, Fogli e Presentazioni Google
/// (Guida di Google Drive, «Work with Office files using Office editing»).
const _googleTypes = {
  SuiteApp.documents: {'.doc', '.docx', '.dot'},
  SuiteApp.spreadsheets: {'.xls', '.xlsx', '.xlsm', '.xlt'},
  SuiteApp.presentations: {'.ppt', '.pptx', '.pps', '.pot'},
};

/// Programma della suite per il file [path]; null se la suite non ha un
/// editor per quel tipo (PDF, immagini, audio…).
SuiteApp? suiteAppFor(String path, CloudSuite suite) {
  final ext = p.extension(path).toLowerCase();
  final types = suite == CloudSuite.microsoft ? _microsoftTypes : _googleTypes;
  for (final e in types.entries) {
    if (e.value.contains(ext)) return e.key;
  }
  return null;
}

/// Nome del programma: «Excel», «Fogli Google»…
String suiteAppName(SuiteApp app, CloudSuite suite) => switch ((suite, app)) {
  (CloudSuite.microsoft, SuiteApp.documents) => 'Word',
  (CloudSuite.microsoft, SuiteApp.spreadsheets) => 'Excel',
  (CloudSuite.microsoft, SuiteApp.presentations) => 'PowerPoint',
  (CloudSuite.google, SuiteApp.documents) => tr(
    'Documenti Google',
    'Google Docs',
  ),
  (CloudSuite.google, SuiteApp.spreadsheets) => tr(
    'Fogli Google',
    'Google Sheets',
  ),
  (CloudSuite.google, SuiteApp.presentations) => tr(
    'Presentazioni Google',
    'Google Slides',
  ),
};

/// Schema dell'app di Office ([ExternalLauncher.officeSchemes]).
String officeScheme(SuiteApp app) => switch (app) {
  SuiteApp.documents => 'ms-word',
  SuiteApp.spreadsheets => 'ms-excel',
  SuiteApp.presentations => 'ms-powerpoint',
};

/// Sistemi dove si prova l'app di Office con il suo schema: solo Windows,
/// dove l'indirizzo arriva a Office così com'è. Microsoft documenta gli
/// schemi anche per Mac, iPhone e iPad, ma lì url_launcher costruisce
/// l'indirizzo con `URL(string:)`: le versioni vecchie rifiutano «|», le
/// nuove (macOS 14, iOS 17) lo riscrivono «%7C» e Office potrebbe aprirsi
/// senza il file, senza ripiego. Lì si apre la pagina web.
bool officeAppPlatform(TargetPlatform t) => t == TargetPlatform.windows;

/// Id di un file sul servizio come lo scrivono OneDrive (`D4648F06…!101`,
/// `01BYE5RZ…`) e Google Drive (lettere, cifre, «-», «_», anche all'inizio:
/// Google non documenta il formato): niente punti («.» e «..» porterebbero
/// l'indirizzo su un'altra risorsa), barre, «!» iniziale o altro. Un valore
/// diverso (stato rovinato) non finisce in un indirizzo.
bool validRemoteId(String id) =>
    RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9!_-]{0,199}$').hasMatch(id);

/// Una voce «Apri in …» per un servizio collegato.
class CloudOpenOption {
  const CloudOpenOption(this.service, this.suite, this.app);
  final CloudDriveService service;
  final CloudSuite suite;
  final SuiteApp app;

  String get appName => suiteAppName(app, suite);
  String get label => tr('Apri in $appName', 'Open in $appName');
}

/// Voci «Apri in …» per [path]: una per ogni servizio collegato che
/// sincronizza la cartella del file, se la sua suite ha un editor per quel
/// tipo. Vuoto senza servizi collegati. Nessuna richiesta di rete.
Future<List<CloudOpenOption>> cloudOpenOptions(
  Iterable<CloudDriveService> services,
  String path,
) async {
  final out = <CloudOpenOption>[];
  for (final s in services) {
    final suite = CloudSuite.of(s);
    final app = suiteAppFor(path, suite);
    if (app == null) continue;
    try {
      if (!await s.connected()) continue;
      if (await s.syncLocation(path) == null) continue;
    } catch (_) {
      continue; // impostazioni o portachiavi non leggibili: niente voce
    }
    out.add(CloudOpenOption(s, suite, app));
  }
  return out;
}

/// Apre la copia sul cloud di [path] come dice [o]. Ogni caso che non va
/// (account scollegato o scaduto, file non ancora caricato o con modifiche
/// da caricare, nessuna connessione, file tolto dal servizio, app che non
/// si apre) torna come messaggio leggibile, mai come eccezione.
Future<LaunchResult> openInCloudEditor(CloudOpenOption o, String path) async {
  final s = o.service;
  final name = s.serviceName;
  final where = tr('Collegamenti → $name', 'Connections → $name');
  try {
    if (!await s.connected()) {
      return LaunchResult.error(
        tr(
          '$name non è collegato: collegalo in $where e riprova.',
          '$name is not connected: connect it in $where and try again.',
        ),
      );
    }
    final loc = await s.syncLocation(path);
    if (loc == null) {
      return LaunchResult.error(
        tr(
          'Questo file non è nelle cartelle che UniNotes sincronizza con $name.',
          'This file is not in the folders that UniNotes syncs with $name.',
        ),
      );
    }
    final synced = await s.syncedFile(loc.target, loc.rel);
    final id = synced?.remoteId;
    if (synced == null || id == null || !validRemoteId(id)) {
      return LaunchResult.error(
        tr(
          'Il file non è ancora su $name: aspetta la prossima '
              'sincronizzazione (o «Sincronizza ora» in $where) e riprova.',
          'The file is not on $name yet: wait for the next sync (or '
              '"Sync now" in $where) and try again.',
        ),
      );
    }
    final st = await File(path).stat();
    if (st.type == FileSystemEntityType.notFound) {
      return LaunchResult.error(
        tr(
          'Il file non c\'è più su questo dispositivo.',
          'The file is no longer on this device.',
        ),
      );
    }
    if (st.size != synced.size ||
        st.modified.millisecondsSinceEpoch != synced.mtime) {
      return LaunchResult.error(
        tr(
          'Le ultime modifiche a questo file non sono ancora su $name: '
              'sincronizza («Sincronizza ora» in $where) e riprova, così '
              '${o.appName} apre la versione giusta.',
          'The latest changes to this file are not on $name yet: sync '
              '("Sync now" in $where) and try again, so ${o.appName} opens '
              'the right version.',
        ),
      );
    }
    final links = await s.itemLinks(id);
    if (links == null) {
      return LaunchResult.error(
        tr(
          'Il file non c\'è più su $name (spostato o eliminato dal sito?): la '
              'prossima sincronizzazione lo ricarica.',
          'The file is no longer on $name (moved or deleted from the '
              'website?): the next sync uploads it again.',
        ),
      );
    }
    return await _launch(o, links);
  } catch (e) {
    if (_offline(e)) {
      return LaunchResult.error(
        tr(
          'Serve una connessione a internet per aprire il file in '
              '${o.appName}.',
          'An internet connection is needed to open the file in '
              '${o.appName}.',
        ),
      );
    }
    if (e is OAuthException) {
      final m = e.message.toLowerCase();
      if (s.authExpired ||
          isExpiredGrant(m) ||
          m.contains('non collegato') ||
          m.contains('not connected')) {
        return LaunchResult.error(
          tr(
            'Il collegamento con $name è scaduto: ricollegati in $where e '
                'riprova.',
            'The connection with $name has expired: reconnect in $where and '
                'try again.',
          ),
        );
      }
      // il testo del servizio (codici AADSTS, identificativi, pagine HTML di
      // un proxy) non si mostra
      return LaunchResult.error(
        tr(
          'Accesso a $name non riuscito: riprova o ricollegati in $where.',
          'Sign-in to $name failed: try again or reconnect in $where.',
        ),
      );
    }
    final status = switch (e) {
      GraphException(:final status) => status,
      DriveException(:final status) => status,
      _ => null,
    };
    if (isThrottled(e)) {
      return LaunchResult.error(
        tr(
          '$name è occupato in questo momento: riprova fra qualche minuto.',
          '$name is busy right now: try again in a few minutes.',
        ),
      );
    }
    if (status == 401 || status == 403) {
      // accesso rifiutato anche dopo un token nuovo (revocato, permessi
      // tolti dall'ateneo)
      return LaunchResult.error(
        tr(
          'Il collegamento con $name è scaduto: ricollegati in $where e '
              'riprova.',
          'The connection with $name has expired: reconnect in $where and '
              'try again.',
        ),
      );
    }
    return LaunchResult.error(
      tr(
        'Impossibile aprire il file in ${o.appName}: $name non ha risposto come '
            'previsto. Riprova più tardi.',
        'Cannot open the file in ${o.appName}: $name did not respond as '
            'expected. Try again later.',
      ),
    );
  }
}

/// Errore di rete, anche durante il rinnovo dell'accesso (che lo riporta
/// come [OAuthException] «non raggiungibile» / «non risponde»).
bool _offline(Object e) {
  if (isNetworkError(e)) return true;
  if (e is OAuthException) {
    final m = e.message.toLowerCase();
    return m.contains('non raggiungibile') ||
        m.contains('cannot be reached') ||
        m.contains('non risponde');
  }
  return false;
}

Future<LaunchResult> _launch(CloudOpenOption o, CloudItemLinks l) {
  final w = l.webUrl;
  final web = w != null && ExternalLauncher.isCloudWebUrl(w) ? w : null;
  if (o.suite == CloudSuite.microsoft &&
      officeAppPlatform(ExternalLauncher.currentPlatform())) {
    final doc = l.documentUrl;
    final url = doc == null
        ? null
        : ExternalLauncher.officeClientUrl(officeScheme(o.app), doc);
    if (url != null) {
      return ExternalLauncher.openOfficeApp(url, fallbackWebUrl: web);
    }
  }
  if (web == null) {
    return Future.value(
      LaunchResult.error(
        tr(
          '${o.service.serviceName} non ha dato un indirizzo valido per aprire '
              'il file.',
          '${o.service.serviceName} did not give a valid address to open the '
              'file.',
        ),
      ),
    );
  }
  return ExternalLauncher.openCloudWebUrl(web);
}
