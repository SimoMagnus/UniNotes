import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../i18n/lang.dart';
import 'msix_paths.dart';
import 'windows_tools.dart';

/// Esito di un'apertura esterna, mostrabile all'utente senza crash.
class LaunchResult {
  const LaunchResult.ok()
    : ok = true,
      message = null,
      cancelled = false,
      gone = false;
  const LaunchResult.error(this.message)
    : ok = false,
      cancelled = false,
      gone = false;

  /// L'utente ha chiuso la scelta dell'app del sistema: niente errori, ma non
  /// si è aperto niente.
  const LaunchResult.cancelled()
    : ok = true,
      message = null,
      cancelled = true,
      gone = false;

  /// Il programma indicato non è (più) fra quelli che il sistema dà per quel
  /// tipo di file.
  const LaunchResult.gone()
    : ok = false,
      message = null,
      cancelled = false,
      gone = true;

  final bool ok;
  final String? message;
  final bool cancelled;
  final bool gone;
}

/// Un programma che il sistema indica per un tipo di file. [id] è un
/// identificativo, mai un percorso o un comando: pacchetto e attività su
/// Android, bundle identifier sul Mac, impronta del programma su Windows.
class AppHandler {
  const AppHandler({
    required this.id,
    required this.name,
    this.recommended = true,
  });
  final String id;
  final String name;

  /// Fra quelli proposti dal sistema per questo tipo (gli altri sono dietro
  /// «Mostra altri programmi»).
  final bool recommended;
}

/// Apertura di link web e file locali secondo la piattaforma.
class ExternalLauncher {
  /// Schemi che l'app apre all'esterno: web, posta e telefono (link nei
  /// documenti) e i collegamenti di ritorno dagli store. Le mappe non ci
  /// sono più.
  static const allowedSchemes = {
    'http',
    'https',
    'mailto',
    'tel',
    'market',
    'itms-apps',
    'ms-windows-store',
  };

  static Future<LaunchResult> openUrl(String url) async {
    try {
      final uri = Uri.parse(url);
      if (!allowedSchemes.contains(uri.scheme.toLowerCase())) {
        return LaunchResult.error(
          tr('Link non consentito: $url', 'Link not allowed: $url'),
        );
      }
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return const LaunchResult.ok();
      }
      return LaunchResult.error(
        tr('Impossibile aprire $url', 'Could not open $url'),
      );
    } catch (e) {
      return LaunchResult.error(tr('Link non valido: $e', 'Invalid link: $e'));
    }
  }

  /// «Apri in OneNote» di una pagina letta da Microsoft Graph
  /// (`oneNoteClientUrl`, come `onenote:https://d.docs.live.net/…`): lo
  /// schema `onenote:` non è fra quelli di [openUrl] e si apre solo da qui,
  /// solo seguito da un indirizzo `https:` (mai `onenote:` con un file
  /// locale o di rete). Se l'app OneNote non c'è e [fallbackWebUrl] è
  /// dato, si apre la pagina nel browser.
  static Future<LaunchResult> openOneNote(
    String url, {
    String? fallbackWebUrl,
  }) async {
    if (!isOneNoteClientUrl(url)) {
      return LaunchResult.error(
        tr('Link non consentito: $url', 'Link not allowed: $url'),
      );
    }
    try {
      if (await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      )) {
        return const LaunchResult.ok();
      }
    } catch (_) {}
    if (fallbackWebUrl != null) return openUrl(fallbackWebUrl);
    return LaunchResult.error(
      tr(
        'Impossibile aprire l\'app OneNote: è installata? Prova «Apri nel '
            'browser».',
        'Could not open the OneNote app: is it installed? Try "Open in '
            'browser".',
      ),
    );
  }

  /// Indirizzo `onenote:https://…` senza spazi né caratteri di controllo.
  static bool isOneNoteClientUrl(String url) {
    if (!url.toLowerCase().startsWith('onenote:https://')) return false;
    if (url.codeUnits.any((c) => c <= 0x20 || c == 0x7F)) return false;
    try {
      final inner = Uri.parse(url.substring('onenote:'.length));
      return inner.scheme == 'https' && inner.host.isNotEmpty;
    } on FormatException {
      return false;
    }
  }

  // ------------------------------------------- «Apri in Excel», «Apri in…»

  /// Schemi delle app di Office (Office URI Schemes di Microsoft): come
  /// `onenote:` non sono fra quelli di [openUrl] e si aprono solo da
  /// [openOfficeApp], solo nella forma `ms-excel:ofe|u|https://…`.
  static const officeSchemes = {'ms-word', 'ms-excel', 'ms-powerpoint'};

  /// Domini degli indirizzi dei file che Microsoft Graph restituisce per
  /// OneDrive (`webDavUrl`): personale `d.docs.live.net`, dell'ateneo
  /// `<ateneo>-my.sharepoint.com`. L'app di Office si apre solo su questi.
  static const officeDocumentDomains = ['docs.live.net', 'sharepoint.com'];

  /// Domini delle pagine web di OneDrive e di Office per il web (`webUrl`
  /// di Microsoft Graph).
  static const microsoftWebDomains = [
    'live.com',
    'live.net',
    '1drv.ms',
    'onedrive.com',
    'sharepoint.com',
    'office.com',
    'cloud.microsoft',
  ];

  /// Indirizzi delle pagine di Google Drive e dei suoi editor
  /// (`webViewLink` dell'API di Drive): solo questi due nomi esatti.
  static const googleWebHosts = {'docs.google.com', 'drive.google.com'};

  /// Lunghezza massima dell'indirizzo passato all'app di Office (Office URI
  /// Schemes, «Implementation restrictions»: 256 caratteri, Excel 216).
  static int officeUrlLimit(String scheme) => scheme == 'ms-excel' ? 216 : 256;

  static bool _inDomains(String host, Iterable<String> domains) =>
      domains.any((d) => host == d || host.endsWith('.$d'));

  /// Indirizzo `https://` arrivato da un servizio cloud, controllato prima di
  /// aprirlo: niente spazi, caratteri di controllo o caratteri che chiudono o
  /// spezzano l'indirizzo («|» aggiungerebbe argomenti al comando di Office),
  /// niente nome utente o porta, nome del server semplice e in [hostOk].
  static Uri? _cloudHttps(String url, bool Function(String host) hostOk) {
    if (url.isEmpty || url.length > 4096) return null;
    if (url.codeUnits.any((c) => c <= 0x20 || (c >= 0x7F && c <= 0x9F))) {
      return null;
    }
    if (RegExp(r'[\\|"<>`]').hasMatch(url)) return null;
    if (!url.toLowerCase().startsWith('https://')) return null;
    final Uri u;
    try {
      u = Uri.parse(url);
    } on FormatException {
      return null;
    }
    // il server come è scritto (non come lo legge Uri, che decodifica
    // «%2E» in «.»): solo lettere, cifre, «-» e «.»; niente utente né porta
    final rest = url.substring('https://'.length);
    final end = rest.indexOf(RegExp(r'[/?#]'));
    final authority = (end < 0 ? rest : rest.substring(0, end)).toLowerCase();
    final host = u.host.toLowerCase();
    if (u.scheme != 'https' ||
        u.userInfo.isNotEmpty ||
        u.port != 443 ||
        authority != host ||
        !RegExp(
          r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$',
        ).hasMatch(host) ||
        !hostOk(host)) {
      return null;
    }
    return u;
  }

  /// Pagina web di OneDrive / Office per il web (`webUrl`).
  static bool isMicrosoftWebUrl(String url) =>
      _cloudHttps(url, (h) => _inDomains(h, microsoftWebDomains)) != null;

  /// Pagina di Google Drive o di un suo editor (`webViewLink`).
  static bool isGoogleWebUrl(String url) =>
      _cloudHttps(url, googleWebHosts.contains) != null;

  /// Pagina web di un file su OneDrive o Google Drive.
  static bool isCloudWebUrl(String url) =>
      isMicrosoftWebUrl(url) || isGoogleWebUrl(url);

  /// `ms-word:ofe|u|…`, `ms-excel:ofe|u|…` o `ms-powerpoint:ofe|u|…` (apri
  /// per modificare) con l'indirizzo `https://` di un file su OneDrive
  /// ([officeDocumentDomains]) entro [officeUrlLimit]. Solo caratteri ASCII
  /// stampabili (da «!» a «~»): un carattere come «｜» (U+FF5C) o «＂»
  /// (U+FF02), passando dalla codifica ANSI di Windows, potrebbe diventare
  /// «|» o «"»; e niente «%7C», che Office potrebbe leggere come «|», né
  /// «%25» (`%257C` diventa «%7C» se decodificato una volta di più).
  static bool isOfficeClientUrl(String url) {
    if (url.codeUnits.any((c) => c < 0x21 || c > 0x7E)) return false;
    // «%7C» e anche «%25» («%257C» è «|» codificata due volte)
    final lower = url.toLowerCase();
    if (lower.contains('%7c') || lower.contains('%25')) return false;
    final m = RegExp(r'^(ms-word|ms-excel|ms-powerpoint):ofe\|u\|(.+)$')
        .firstMatch(url);
    if (m == null) return false;
    final scheme = m[1]!;
    final inner = m[2]!;
    if (inner.length > officeUrlLimit(scheme)) return false;
    return _cloudHttps(inner, (h) => _inDomains(h, officeDocumentDomains)) !=
        null;
  }

  /// Indirizzo per aprire [documentUrl] nell'app di Office [scheme]
  /// (`ms-excel:ofe|u|<documentUrl>`); null se non è valido (allora si usa la
  /// pagina web).
  static String? officeClientUrl(String scheme, String documentUrl) {
    if (!officeSchemes.contains(scheme)) return null;
    final url = '$scheme:ofe|u|$documentUrl';
    return isOfficeClientUrl(url) ? url : null;
  }

  /// Apertura di un indirizzo fuori dall'app così com'è (sostituibile nei
  /// test). Gli indirizzi di Office si passano come testo: `Uri` scriverebbe
  /// «|» come «%7C» e Office non riconoscerebbe il comando.
  @visibleForTesting
  static Future<bool> Function(String url) launchExternal = _launchExternal;

  static Future<bool> _launchExternal(String url) =>
      launchUrlString(url, mode: LaunchMode.externalApplication);

  /// C'è un'app per l'indirizzo? (Windows: registro, `HKCR\ms-excel` con
  /// «URL Protocol»). Sostituibile nei test.
  @visibleForTesting
  static Future<bool> Function(String url) canLaunchExternal =
      canLaunchUrlString;

  /// Lo schema [scheme] è registrato da Office sul PC (non da un'app di
  /// passaggio o dello Store): legge `HKCR\<scheme>\shell\open\command` con
  /// `reg query` ([WindowsTools.reg]). Sostituibile nei test.
  @visibleForTesting
  static Future<bool> Function(String scheme) officeHandlerInstalled =
      _officeHandlerInstalled;

  static Future<bool> _officeHandlerInstalled(String scheme) async {
    if (!officeSchemes.contains(scheme)) return false;
    final r = await runCapped(WindowsTools.reg, [
      'query',
      'HKCR\\$scheme\\shell\\open\\command',
      '/ve',
    ]);
    return r != null && r.$1 == 0 && isOfficeProtocolCommand(r.$2);
  }

  /// Esegue [exe] e ne legge al massimo [cap] byte di uscita; se non finisce
  /// entro [timeout] lo chiude e restituisce null (anche se non parte).
  @visibleForTesting
  static Future<(int, String)?> runCapped(
    String exe,
    List<String> args, {
    Duration timeout = const Duration(seconds: 5),
    int cap = 16 * 1024,
  }) async {
    Process? proc;
    try {
      proc = await Process.start(exe, args);
      final out = <int>[];
      final done = Completer<void>();
      void finish([Object? _]) {
        if (!done.isCompleted) done.complete();
      }

      final read = proc.stdout.listen(
        (chunk) {
          final room = cap - out.length;
          if (room > 0) {
            out.addAll(chunk.length <= room ? chunk : chunk.sublist(0, room));
          }
        },
        onDone: finish,
        onError: finish,
        cancelOnError: true,
      );
      proc.stderr.listen((_) {}, onError: (_) {});
      final code = await proc.exitCode.timeout(timeout);
      await done.future.timeout(const Duration(seconds: 1), onTimeout: () {});
      await read.cancel();
      return (code, String.fromCharCodes(out));
    } on TimeoutException {
      // programma che non risponde (es. `reg` bloccato): si chiude, e chi
      // chiama apre la pagina web
      proc?.kill();
      return null;
    } catch (_) {
      proc?.kill();
      return null;
    }
  }

  /// Programmi di Office che ricevono gli Office URI Schemes: il gestore dei
  /// protocolli di Office (`protocolhandler.exe`, Office 2013 e successivi)
  /// o le app stesse.
  static const officeHandlerExes = {
    'protocolhandler.exe',
    'excel.exe',
    'winword.exe',
    'powerpnt.exe',
  };

  /// Cartelle di Office sotto le cartelle dei programmi: «Microsoft Office»
  /// (Microsoft 365, Office 2016 e successivi, MSI) e «Microsoft Office 15»
  /// (Office 2013 a portata di clic).
  static const officeFolders = [
    r'\microsoft office\',
    r'\microsoft office 15\',
  ];

  /// Variabili delle cartelle dei programmi di Windows.
  static const programFilesVars = [
    'ProgramFiles',
    'ProgramW6432',
    'ProgramFiles(x86)',
  ];

  /// L'uscita di `reg query …\shell\open\command /ve` indica un programma di
  /// Office: valore `REG_SZ`/`REG_EXPAND_SZ` (con le variabili `%…%`
  /// espanse da [env], di norma l'ambiente del processo) il cui primo
  /// elemento, il programma stesso, è un `.exe` di [officeHandlerExes] in
  /// una cartella dei programmi ([programFilesVars]) seguita da
  /// [officeFolders] (es. `C:\Program Files\Microsoft Office\Root\Office16\
  /// protocolhandler.exe "%1"`). Il percorso deve iniziare con l'unità
  /// («C:\»): niente percorsi di rete (`\\server`, `\\?\`), «..» o un altro
  /// programma davanti (`rundll32 …\protocolhandler.exe`). Un gestore senza
  /// comando (app dello Store) o un altro programma: no, e si apre la
  /// pagina web.
  static bool isOfficeProtocolCommand(
    String regOutput, {
    Map<String, String>? env,
  }) {
    final m = RegExp(
      r'REG_(EXPAND_)?SZ[ \t]+(.+)$',
      multiLine: true,
    ).firstMatch(regOutput);
    if (m == null) return false;
    final vars = env ?? Platform.environment;
    String? lookup(String name) {
      for (final e in vars.entries) {
        if (e.key.toLowerCase() == name.toLowerCase()) return e.value;
      }
      return null;
    }

    var value = m[2]!.trim();
    if (m[1] != null) {
      // REG_EXPAND_SZ: %ProgramFiles% e simili; una variabile sconosciuta
      // resta com'è (e il percorso non passa il controllo)
      value = value.replaceAllMapped(
        RegExp(r'%([^%]+)%'),
        (v) => lookup(v[1]!) ?? v[0]!,
      );
    }
    final quoted = value.startsWith('"');
    if (quoted) value = value.substring(1);
    value = value.replaceAll('/', r'\');
    final lower = value.toLowerCase();
    if (!RegExp(r'^[a-z]:\\').hasMatch(lower)) return false;
    final cut = lower.indexOf('.exe');
    if (cut < 0) return false;
    final exe = lower.substring(0, cut + 4);
    // il programma finisce lì: dopo vengono le virgolette di chiusura (se
    // aperte), uno spazio con gli argomenti o niente
    final after = lower.substring(cut + 4);
    if (quoted
        ? !after.startsWith('"')
        : !(after.isEmpty || after.startsWith(' '))) {
      return false;
    }
    if (exe.contains(r'\..\') || exe.contains(r'\.\') || exe.contains('"')) {
      return false;
    }
    final name = exe.split(r'\').last;
    if (!officeHandlerExes.contains(name)) return false;
    final roots = <String>{
      for (final v in programFilesVars)
        if (lookup(v) case final r? when r.trim().isNotEmpty)
          r
              .trim()
              .toLowerCase()
              .replaceAll('/', r'\')
              .replaceAll(RegExp(r'\\+$'), ''),
    };
    return roots.any(
      (root) => officeFolders.any((f) => exe.startsWith('$root$f')),
    );
  }

  /// «Apri in Excel» (Word, PowerPoint) di un file su OneDrive: l'app di
  /// Office con l'indirizzo `ofe|u|https://…` ([isOfficeClientUrl]), mai un
  /// file locale o un altro schema. Solo su Windows, dove l'indirizzo arriva a
  /// Office così com'è (ShellExecute); sul Mac e su iPhone/iPad url_launcher
  /// lo passa da `URL(string:)`, che rifiuta o riscrive «|» («%7C»), e si apre
  /// la pagina web. Prima si controlla che lo schema sia di Office
  /// ([officeHandlerInstalled]: senza Office Windows mostrerebbe «Serve una
  /// nuova app», o aprirebbe un'app di passaggio). Se l'app non c'è o non si
  /// apre, con [fallbackWebUrl] si apre Office per il web nel browser.
  static Future<LaunchResult> openOfficeApp(
    String url, {
    String? fallbackWebUrl,
  }) async {
    if (!isOfficeClientUrl(url)) {
      return LaunchResult.error(
        tr('Link non consentito: $url', 'Link not allowed: $url'),
      );
    }
    final scheme = url.substring(0, url.indexOf(':'));
    try {
      if (platform() == TargetPlatform.windows &&
          await canLaunchExternal(url) &&
          await officeHandlerInstalled(scheme)) {
        if (await launchExternal(url)) return const LaunchResult.ok();
      }
    } catch (_) {
      // indirizzo che il sistema non accetta, canale non disponibile: si
      // prova la pagina web
    }
    if (fallbackWebUrl != null) return openCloudWebUrl(fallbackWebUrl);
    final app = switch (scheme) {
      'ms-word' => 'Word',
      'ms-excel' => 'Excel',
      _ => 'PowerPoint',
    };
    return LaunchResult.error(
      tr(
        'Impossibile aprire $app: è installato?',
        'Could not open $app: is it installed?',
      ),
    );
  }

  /// Pagina web di un file su OneDrive o Google Drive (Office per il web,
  /// Documenti, Fogli e Presentazioni Google), solo sui domini del servizio
  /// ([isCloudWebUrl]). Sul telefono gli indirizzi `https://` di Drive e di
  /// OneDrive aprono l'app del servizio, se installata (link delle app).
  static Future<LaunchResult> openCloudWebUrl(String url) async {
    if (!isCloudWebUrl(url)) {
      return LaunchResult.error(
        tr('Link non consentito: $url', 'Link not allowed: $url'),
      );
    }
    try {
      if (await launchExternal(url)) return const LaunchResult.ok();
    } catch (_) {}
    return LaunchResult.error(
      tr('Impossibile aprire $url', 'Could not open $url'),
    );
  }

  /// Estensioni di programmi e script: non si avviano mai dall'app (un
  /// percorso arrivato da un file importato potrebbe puntare a un eseguibile).
  static const blockedExtensions = {
    '.exe',
    '.bat',
    '.cmd',
    '.com',
    '.lnk',
    '.ps1',
    '.psm1',
    '.vbs',
    '.vbe',
    '.js',
    '.jse',
    '.wsf',
    '.wsh',
    '.msi',
    '.msp',
    '.scr',
    '.pif',
    '.hta',
    '.reg',
    '.jar',
    '.cpl',
    '.url',
    '.app',
    '.command',
    '.sh',
    '.apk',
    // altri tipi che Windows o macOS eseguono o installano all'apertura
    '.msc',
    '.msix',
    '.msixbundle',
    '.appx',
    '.appxbundle',
    '.appinstaller',
    '.application',
    '.appref-ms',
    '.gadget',
    '.inf',
    '.jnlp',
    '.library-ms',
    '.ps1xml',
    '.psc1',
    '.scf',
    '.sct',
    '.search-ms',
    '.searchconnector-ms',
    '.settingcontent-ms',
    '.shb',
    '.ws',
    '.wsc',
    '.xbap',
    '.xll',
    '.diagcab',
    '.desktop',
    '.workflow',
    '.terminal',
    '.pkg',
    '.run',
    // Windows Sandbox con comando d'avvio; macOS: script come .command e
    // collegamenti che aprono un file o un'app; Linux: AppImage
    '.wsb',
    '.tool',
    '.fileloc',
    '.inetloc',
    '.appimage',
  };

  /// Script che sul PC e sul Mac si eseguono con un doppio clic se è
  /// installato il loro interprete (Python con il suo «launcher», Perl,
  /// Ruby, Tcl, AutoHotkey, AutoIt) e la Guida HTML compilata (`.chm`, che
  /// può avviare script): con «Apri» non si aprono, con «Apri con…» sì,
  /// perché l'app la sceglie lo studente (un editor). Il lettore di UniNotes
  /// li mostra come testo. Sul telefono nessuno di questi si esegue.
  static const scriptExtensions = {
    '.py',
    '.pyw',
    '.pyz',
    '.pyzw',
    '.pyc',
    '.pyo',
    '.pl',
    '.rb',
    '.rbw',
    '.tcl',
    '.ahk',
    '.au3',
    '.chm',
  };

  /// Estensioni che il sistema può usare per [path]: quella scritta e quella
  /// che resta togliendo ciò che Windows ignora (punti e spazi finali, come
  /// in «setup.exe.», e il flusso NTFS dopo «:», come in «setup.exe::$DATA»).
  static Set<String> _extensionsOf(String path) {
    String ext(String name) {
      final dot = name.lastIndexOf('.');
      return dot < 0 ? '' : name.substring(dot).toLowerCase();
    }

    final name = path.replaceAll(r'\', '/').split('/').last;
    final colon = name.indexOf(':');
    return {
      for (final n in [name, if (colon >= 0) name.substring(0, colon)]) ...{
        ext(n),
        ext(n.replaceAll(RegExp(r'[. ]+$'), '')),
      },
    };
  }

  /// Percorso apribile: locale (non di rete, es. «\\server\cartella») e non
  /// un programma.
  /// Con [explicitChoice] («Apri con…», l'app la sceglie lo studente) gli
  /// [scriptExtensions] sono ammessi.
  static String? unsafePathReason(String path, {bool explicitChoice = false}) {
    final t = path.trim();
    if (t.startsWith(r'\\') || t.startsWith('//')) {
      return tr(
        'I percorsi di rete non si aprono dall\'app:\n$path',
        'Network paths cannot be opened from the app:\n$path',
      );
    }
    // percorso relativo (libro con un percorso scritto a mano, arrivato da
    // un backup o da un'altra versione): si risolverebbe rispetto alla
    // cartella di lavoro del programma e «Apri cartella» aprirebbe quella
    // (con le regole del sistema su cui gira l'app, che è quello che apre il
    // file: «C:\…» arrivato da un PC è relativo su Android, Mac e Linux e lì
    // aprirebbe la cartella di lavoro; «/…» su Windows è sull'unità corrente)
    if (t.isEmpty || pathContext().isRelative(t)) {
      return tr(
        'Percorso incompleto (manca la cartella di partenza): non si '
            'può aprire.\n$path',
        'Incomplete path (the starting folder is missing): it cannot be '
            'opened.\n$path',
      );
    }
    if (_extensionsOf(t).any(blockedExtensions.contains)) {
      return tr(
        'Per sicurezza i programmi non si aprono dall\'app:\n$path',
        'For safety, programs cannot be opened from the app:\n$path',
      );
    }
    if (!explicitChoice &&
        _desktop(platform()) &&
        _extensionsOf(t).any(scriptExtensions.contains)) {
      return tr(
        'Questo script si eseguirebbe aprendolo con il programma '
            'predefinito: usa «Apri con…» e scegli un editor, oppure leggilo '
            'nel lettore di UniNotes.\n$path',
        'This script would run if opened with the default program: '
            'use "Open with…" and choose an editor, or read it in the '
            'UniNotes reader.\n$path',
      );
    }
    return null;
  }

  /// Regole dei percorsi del sistema che apre i file (sostituibili nei test
  /// per provare quelle dell'altro sistema).
  @visibleForTesting
  static p.Context Function() pathContext = () => p.context;

  static bool _desktop(TargetPlatform t) =>
      t == TargetPlatform.windows ||
      t == TargetPlatform.macOS ||
      t == TargetPlatform.linux;

  /// Apre un file locale; se il file non esiste prova ad aprire la cartella
  /// che dovrebbe contenerlo.
  static Future<LaunchResult> openPath(String path) async {
    final unsafe = unsafePathReason(path);
    if (unsafe != null) return LaunchResult.error(unsafe);
    try {
      final file = File(path);
      final dir = Directory(path);
      if (!await file.exists() && !await dir.exists()) {
        final parent = file.parent;
        if (await parent.exists()) {
          await _openWithSystem(parent.path);
          return LaunchResult.error(
            tr(
              'File non trovato: aperta la cartella in cui dovrebbe trovarsi.\n$path',
              'File not found: opened the folder where it should be.\n$path',
            ),
          );
        }
        return LaunchResult.error(
          tr(
            'Percorso non trovato su questo dispositivo:\n$path',
            'Path not found on this device:\n$path',
          ),
        );
      }
      return await _openWithSystem(path);
    } catch (e) {
      return LaunchResult.error(
        tr('Impossibile aprire il file: $e', 'Could not open the file: $e'),
      );
    }
  }

  /// Canale nativo di «Apri con…» (windows/runner/open_with.cpp,
  /// MainActivity/OpenWith.kt, AppDelegate e MainFlutterWindow).
  static const openWithChannel = MethodChannel(
    'io.github.simomagnus.universitynotes/apri_con',
  );

  /// Piattaforma corrente (sostituibile nei test).
  @visibleForTesting
  static TargetPlatform Function() platform = () => defaultTargetPlatform;

  /// Piattaforma per cui si sceglie come aprire (quella di [platform]).
  static TargetPlatform currentPlatform() => platform();

  /// «Apri con…»: la scelta dell'app del sistema, anche se per quel tipo di
  /// file c'è già un'app predefinita (che resta per «Apri»):
  /// - Windows: «Come vuoi aprire questo file?» (SHOpenWithDialog; senza il
  ///   canale `rundll32 shell32.dll,OpenAs_RunDLL`);
  /// - macOS: pannello sulla cartella Applicazioni, poi NSWorkspace;
  /// - Android: Intent.createChooser; iOS: il menu «Apri in…»;
  /// - Linux: `gio open` (l'app predefinita: non c'è una scelta comune a
  ///   tutti i desktop).
  /// Se l'utente chiude la scelta l'esito è ok, senza messaggi.
  static Future<LaunchResult> openWith(String path) async {
    final unsafe = unsafePathReason(path, explicitChoice: true);
    if (unsafe != null) return LaunchResult.error(unsafe);
    final String target;
    try {
      if (!await File(path).exists()) return await openPath(path);
      target = _pathForOtherApps(path);
    } catch (e) {
      // percorso non valido per il sistema (caratteri non ammessi, troppo
      // lungo): esito leggibile invece di un'eccezione
      return LaunchResult.error(
        tr('Impossibile aprire il file: $e', 'Could not open the file: $e'),
      );
    }
    try {
      final r = await openWithChannel.invokeMethod<String>('openWith', {
        'path': target,
        // macOS: testi del pannello nella lingua dell'app (Android usa le
        // sue risorse, Windows e iOS la finestra del sistema)
        if (currentPlatform() == TargetPlatform.macOS) ...{
          'title': tr('Apri con', 'Open with'),
          'message': tr(
            'Scegli l\'app con cui aprire «${p.basename(target)}»',
            'Choose the app to open "${p.basename(target)}"',
          ),
          'prompt': tr('Apri', 'Open'),
        },
      });
      return switch (r) {
        'ok' => const LaunchResult.ok(),
        'annullato' => const LaunchResult.cancelled(),
        'nessuna_app' => LaunchResult.error(noAppMessage),
        _ => LaunchResult.error(
          tr(
            'Impossibile mostrare la scelta dell\'app: il file si apre con '
                'quella predefinita.',
            'Could not show the app chooser: the file opens with the '
                'default app.',
          ),
        ),
      };
    } on MissingPluginException {
      return _openWithFallback(target);
    } on PlatformException catch (e) {
      return LaunchResult.error(
        tr(
          'Impossibile aprire il file: ${e.message}',
          'Could not open the file: ${e.message}',
        ),
      );
    }
  }

  /// Programmi che il sistema indica per il tipo di [path], nell'ordine in cui
  /// li propone: Windows `SHAssocEnumHandlers`, macOS
  /// `urlsForApplications(toOpen:)`, Android `queryIntentActivities`. null dove
  /// non si possono elencare (iOS, Linux, build senza il metodo): allora c'è
  /// solo la scelta del sistema. Solo lettura: non avvia niente.
  static Future<List<AppHandler>?> listHandlers(String path) async {
    if (unsafePathReason(path, explicitChoice: true) != null) return null;
    try {
      final r = await openWithChannel.invokeMethod<Object?>('listHandlers', {
        'path': _pathForOtherApps(path),
      });
      return r is List ? parseHandlers(r) : null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null; // percorso non valido per il sistema
    }
  }

  /// Icone dei programmi di [listHandlers] (id → PNG di circa [size] pixel):
  /// Windows dal programma o dal pacchetto dello Store, macOS da NSWorkspace,
  /// Android da ResolveInfo. Mappa vuota dove non ci sono o a ogni errore: la
  /// scheda usa l'icona generica. Solo lettura.
  static Future<Map<String, Uint8List>> handlerIcons(
    String path, {
    int size = 64,
  }) async {
    if (unsafePathReason(path, explicitChoice: true) != null) return const {};
    try {
      // un programma su un percorso di rete non raggiungibile può fermare
      // la lettura a lungo: dopo 10 s icone generiche (si riprova alla
      // prossima apertura)
      final r = await openWithChannel
          .invokeMethod<Object?>('handlerIcons', {
            'path': _pathForOtherApps(path),
            'size': size,
          })
          .timeout(const Duration(seconds: 10));
      if (r is! Map) return const {};
      return {
        for (final e in r.entries)
          if (e.key is String &&
              e.value is Uint8List &&
              isSafeIconPng(e.value as Uint8List))
            e.key as String: e.value as Uint8List,
      };
    } catch (_) {
      return const {}; // build senza il metodo, percorso non valido…
    }
  }

  /// Un'icona da mostrare: PNG di al massimo 512 KB e 1024×1024 pixel
  /// dichiarati nell'intestazione. Il logo di un'app dello Store arriva così
  /// com'è nel pacchetto: uno con misure enormi esaurirebbe la memoria alla
  /// decodifica (revisione di sicurezza del 05/12/2026).
  @visibleForTesting
  static bool isSafeIconPng(Uint8List b) {
    if (b.length < 24 || b.length > 512 * 1024) return false;
    const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    for (var i = 0; i < sig.length; i++) {
      if (b[i] != sig[i]) return false;
    }
    // primo blocco IHDR: larghezza e altezza (32 bit, big endian)
    final d = ByteData.sublistView(b);
    final w = d.getUint32(16);
    final h = d.getUint32(20);
    return w > 0 && h > 0 && w <= 1024 && h <= 1024;
  }

  /// Risposta del canale: le voci senza identificativo o nome si scartano.
  @visibleForTesting
  static List<AppHandler> parseHandlers(List<Object?> raw) => [
    for (final h in raw)
      if (h is Map &&
          h['id'] is String &&
          (h['id'] as String).isNotEmpty &&
          h['name'] is String &&
          (h['name'] as String).trim().isNotEmpty)
        AppHandler(
          id: h['id'] as String,
          name: (h['name'] as String).trim(),
          recommended: h['recommended'] != false,
        ),
  ];

  /// Fra i programmi elencati ora dal sistema, quello con questo [id]; se non
  /// c'è, l'unico con questo [name] (un aggiornamento può cambiare
  /// l'identificativo, non il nome). Con due omonimi non si indovina: null.
  /// Chi ha modificato le impostazioni può solo indicare uno di [handlers].
  static AppHandler? matchHandler(
    Iterable<AppHandler> handlers, {
    required String id,
    required String name,
  }) {
    for (final h in handlers) {
      if (h.id == id) return h;
    }
    final same = handlers.where((h) => h.name == name).toList();
    return same.length == 1 ? same.single : null;
  }

  /// Apre [path] con il programma [id]/[name], che deve essere ancora fra
  /// quelli che il sistema elenca per quel tipo di file ([listHandlers] +
  /// [matchHandler]; il codice nativo ricontrolla da sé): dalle impostazioni
  /// non arriva mai un percorso o un comando da eseguire.
  /// [LaunchResult.gone] se non c'è più, o dove non si possono elencare.
  static Future<LaunchResult> openWithHandler(
    String path, {
    required String id,
    required String name,
  }) async {
    final unsafe = unsafePathReason(path, explicitChoice: true);
    if (unsafe != null) return LaunchResult.error(unsafe);
    try {
      if (!await File(path).exists()) {
        return LaunchResult.error(
          tr(
            'Il file non c\'è più su questo dispositivo.',
            'The file is no longer on this device.',
          ),
        );
      }
      final handlers = await listHandlers(path);
      final match = handlers == null
          ? null
          : matchHandler(handlers, id: id, name: name);
      if (match == null) return const LaunchResult.gone();
      final r = await openWithChannel.invokeMethod<String>('openWithHandler', {
        'path': _pathForOtherApps(path),
        'id': match.id,
      });
      return switch (r) {
        'ok' => const LaunchResult.ok(),
        'sconosciuto' => const LaunchResult.gone(),
        'nessuna_app' => LaunchResult.error(noAppMessage),
        _ => LaunchResult.error(
          tr(
            'Impossibile aprire il file con «$name».',
            'Could not open the file with "$name".',
          ),
        ),
      };
    } on MissingPluginException {
      return const LaunchResult.gone();
    } on PlatformException {
      return LaunchResult.error(
        tr(
          'Impossibile aprire il file con «$name».',
          'Could not open the file with "$name".',
        ),
      );
    } catch (e) {
      return LaunchResult.error(
        tr('Impossibile aprire il file: $e', 'Could not open the file: $e'),
      );
    }
  }

  /// Percorso per un altro programma: sul PC, quello vero del pacchetto dello
  /// Store ([MsixPaths]).
  static String _pathForOtherApps(String path) =>
      platform() == TargetPlatform.windows
      ? MsixPaths.forOtherApps(path)
      : path;

  /// Senza il canale nativo (es. build vecchia o Linux).
  static Future<LaunchResult> _openWithFallback(String path) async {
    try {
      switch (platform()) {
        case TargetPlatform.windows:
          // OpenAs_RunDLL legge il resto della riga di comando come percorso
          await Process.start(WindowsTools.rundll32, [
            'shell32.dll,OpenAs_RunDLL',
            path,
          ], mode: ProcessStartMode.detached);
          return const LaunchResult.ok();
        case TargetPlatform.linux:
          // `gio open` usa l'app predefinita, non una scelta: per gli script
          // vale il controllo di «Apri»
          final unsafe = unsafePathReason(path);
          if (unsafe != null) return LaunchResult.error(unsafe);
          await Process.start('gio', [
            'open',
            path,
          ], mode: ProcessStartMode.detached);
          return const LaunchResult.ok();
        default:
          return await openPath(path);
      }
    } catch (_) {
      return openPath(path);
    }
  }

  /// Messaggio quando nessuna app del sistema sa aprire il file.
  static String get noAppMessage => tr(
    'Impossibile aprire file: non è stata rilevata nessuna applicazione in '
        'grado di visualizzare il file',
    'Could not open the file: no application able to display it was '
        'found',
  );

  /// Apre con l'app predefinita del sistema (sostituibile nei test: fuori da
  /// Windows `open_filex` avvia un processo vero, `open` o `xdg-open`).
  @visibleForTesting
  static Future<LaunchResult> Function(String path) systemOpener = _systemOpen;

  static Future<LaunchResult> _openWithSystem(String path) =>
      systemOpener(path);

  static Future<LaunchResult> _systemOpen(String path) async {
    if (Platform.isWindows) {
      // Microsoft Store: il programma che apre il file lo cerca nella
      // cartella vera del pacchetto (vedi MsixPaths)
      final ok = await launchUrl(
        Uri.file(MsixPaths.forOtherApps(path), windows: true),
      );
      return ok ? const LaunchResult.ok() : LaunchResult.error(noAppMessage);
    }
    final r = await OpenFilex.open(path);
    return switch (r.type) {
      ResultType.done => const LaunchResult.ok(),
      ResultType.noAppToOpen => LaunchResult.error(noAppMessage),
      _ => LaunchResult.error(
        tr(
          'Impossibile aprire il file: ${r.message}',
          'Could not open the file: ${r.message}',
        ),
      ),
    };
  }
}
