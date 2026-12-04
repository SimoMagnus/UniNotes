import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/services/external_launcher.dart';
import 'package:university_notes/core/services/loopback_oauth.dart';
import 'package:university_notes/core/services/windows_tools.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/features/cloud/cloud_open.dart';
import 'package:university_notes/features/cloud/folder_sync.dart';
import 'package:university_notes/features/cloud/google_drive_service.dart';
import 'package:university_notes/features/cloud/graph_client.dart';
import 'package:university_notes/features/cloud/onedrive_service.dart';
import 'package:university_notes/features/notes/notes_store.dart';
import 'package:university_notes/features/reader/reader_formats.dart';
import 'package:university_notes/features/reader/reader_screen.dart';
import 'package:university_notes/features/reader/views/file_info_view.dart';
import 'package:university_notes/features/reader/reader_store.dart';
import 'package:university_notes/repositories/settings_repository.dart';

import 'reader_fixtures.dart';
import 'support/fake_google_drive.dart';

/// «Apri in Excel», «Apri in Fogli Google»… (lib/features/cloud/cloud_open.dart):
/// etichette, indirizzi, ripiego sul web e i casi che non vanno.

/// Accesso finto: il rinnovo riesce, oppure fallisce con [reject].
class _FakeOAuth extends LoopbackOAuth {
  _FakeOAuth({this.reject})
    : super(
        providerName: 'Microsoft',
        authEndpoint: Uri.parse('https://login.example/authorize'),
        tokenEndpoint: Uri.parse('https://login.example/token'),
        clientId: 'x',
        scope: 's',
        openBrowser: (_) async => true,
      );

  final String? reject;

  @override
  Future<OAuthTokens> signIn({
    String? loginHint,
    Duration timeout = const Duration(minutes: 5),
  }) async => OAuthTokens(
    accessToken: 'a',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
    refreshToken: 'r',
  );

  @override
  Future<OAuthTokens> refresh(String refreshToken) async {
    if (reject != null) throw OAuthException(reject!);
    return signIn();
  }
}

/// Carattere dal codice (caratteri invisibili o che cambiano il verso del
/// testo non si scrivono nel sorgente).
String _c(int code) => String.fromCharCode(code);

GraphResponse _json(int status, Object body) =>
    GraphResponse(status, Uint8List.fromList(utf8.encode(jsonEncode(body))));

const _itemId = 'D4648F06C91D9D3D!101';
const _webUrl =
    'https://onedrive.live.com/edit?id=D4648F06C91D9D3D%21101&cid=d4648f06';
const _davUrl =
    'https://d.docs.live.net/d4648f06c91d9d3d/UniNotes/Materiali/Esercitazione%201.docx';

void main() {
  late Directory tmp;
  late Directory materials;
  late Directory notes;
  late Directory state;
  late AppDatabase db;
  late SettingsRepository settings;
  late MemoryCloudSecrets secrets;
  late List<String> launched;
  late List<String> asked;
  late List<String> requests;
  var appInstalled = true;
  // lo schema c'è (anche senza Office: app di passaggio) e se è di Office
  var schemeRegistered = true;
  final launchOriginal = ExternalLauncher.launchExternal;
  final canLaunchOriginal = ExternalLauncher.canLaunchExternal;
  final handlerOriginal = ExternalLauncher.officeHandlerInstalled;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('um_cloud_open_');
    materials = Directory(p.join(tmp.path, 'materiali'))..createSync();
    state = Directory(p.join(tmp.path, 'stato'))..createSync();
    notes = Directory(p.join(tmp.path, 'appunti'))..createSync();
    secrets = MemoryCloudSecrets();
    launched = [];
    asked = [];
    requests = [];
    appInstalled = true;
    schemeRegistered = true;
    ExternalLauncher.launchExternal = (u) async {
      launched.add(u);
      // l'app di Office si apre solo se «installata»; il browser sempre
      return u.startsWith('https://') || appInstalled;
    };
    ExternalLauncher.canLaunchExternal = (u) async {
      asked.add(u);
      return appInstalled || schemeRegistered;
    };
    ExternalLauncher.officeHandlerInstalled = (_) async => appInstalled;
    ExternalLauncher.platform = () => TargetPlatform.windows;
  });

  tearDown(() {
    ExternalLauncher.launchExternal = launchOriginal;
    ExternalLauncher.canLaunchExternal = canLaunchOriginal;
    ExternalLauncher.officeHandlerInstalled = handlerOriginal;
    ExternalLauncher.platform = () => defaultTargetPlatform;
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> openDb() async {
    db = await AppDatabase.openInMemory();
    settings = SettingsRepository(db);
  }

  /// Graph finto: l'elemento [_itemId] con `webUrl` e (se [dav]) `webDavUrl`.
  GraphTransport graph({
    bool dav = true,
    int status = 200,
    bool offline = false,
    String davUrl = _davUrl,
  }) => (method, url, {headers = const {}, body}) async {
    requests.add('$method ${Uri.decodeComponent(url.path)}');
    if (offline) throw const SocketException('Rete non raggiungibile');
    if (url.path.endsWith('/me/drive/items/$_itemId')) {
      if (status != 200) {
        return _json(status, {
          'error': {'code': 'itemNotFound'},
        });
      }
      return _json(200, {
        'id': _itemId,
        'name': 'Esercitazione 1.docx',
        'file': {'mimeType': 'application/vnd.openxmlformats'},
        'webUrl': _webUrl,
        if (dav) 'webDavUrl': davUrl,
      });
    }
    return _json(400, {
      'error': {'message': 'non gestito: $method ${url.path}'},
    });
  };

  OneDriveService onedrive({GraphTransport? transport, String? reject}) =>
      OneDriveService(
        settings,
        NotesStore(settings, root: () async => notes),
        secrets: secrets,
        transport: transport ?? graph(),
        oauthFactory: (_, _) => _FakeOAuth(reject: reject),
        stateDir: () async => state,
        sources: SyncSources(
          materials: () async => materials,
          books: () async =>
              Directory(p.join(tmp.path, 'libri'))..createSync(recursive: true),
        ),
        builtInClientId: '1a2b3c4d-1111-2222-3333-444455556666',
        deviceName: 'PC',
      );

  /// File nei materiali dell'app e, se [synced], il suo stato dopo una
  /// sincronizzazione con OneDrive riuscita.
  Future<String> material(String name, {bool synced = true}) async {
    final f = File(p.join(materials.path, name));
    await f.writeAsBytes(buildDocx());
    if (synced) {
      final st = await f.stat();
      await File(p.join(state.path, 'onedrive_sync_materiali.json'))
          .writeAsString(
            jsonEncode({
              'remoteFolder': 'UniNotes/Materiali',
              'files': {
                name: SyncedFile(
                  size: st.size,
                  mtime: st.modified.millisecondsSinceEpoch,
                  ctag: 'c1',
                  remoteId: _itemId,
                ).toJson(),
              },
            }),
          );
    }
    return f.path;
  }

  group('etichette per tipo e servizio', () {
    test('Office: Word, Excel, PowerPoint; Google: Documenti, Fogli, '
        'Presentazioni', () {
      String? label(String file, CloudSuite s) {
        final app = suiteAppFor(file, s);
        return app == null ? null : 'Apri in ${suiteAppName(app, s)}';
      }

      expect(label('a.xlsx', CloudSuite.microsoft), 'Apri in Excel');
      expect(label('A.DOCX', CloudSuite.microsoft), 'Apri in Word');
      expect(label('a.pptx', CloudSuite.microsoft), 'Apri in PowerPoint');
      expect(label('a.xls', CloudSuite.microsoft), 'Apri in Excel');
      expect(label('a.xlsx', CloudSuite.google), 'Apri in Fogli Google');
      expect(label('a.docx', CloudSuite.google), 'Apri in Documenti Google');
      expect(label('a.ppt', CloudSuite.google), 'Apri in Presentazioni Google');
      // tipi senza editor nella suite: nessuna voce
      for (final f in ['a.pdf', 'a.png', 'a.md', 'a.epub', 'a.one', 'a']) {
        expect(label(f, CloudSuite.microsoft), isNull, reason: f);
        expect(label(f, CloudSuite.google), isNull, reason: f);
      }
      // .xlsb: Excel sì, Fogli Google no (non è fra i tipi della modalità
      // Office di Google)
      expect(label('a.xlsb', CloudSuite.microsoft), 'Apri in Excel');
      expect(label('a.xlsb', CloudSuite.google), isNull);
      expect(officeScheme(SuiteApp.spreadsheets), 'ms-excel');
      expect(officeScheme(SuiteApp.documents), 'ms-word');
      expect(officeScheme(SuiteApp.presentations), 'ms-powerpoint');
    });
  });

  group('indirizzi', () {
    test('ms-excel:ofe|u| solo con un file https di OneDrive', () {
      expect(
        ExternalLauncher.officeClientUrl('ms-word', _davUrl),
        'ms-word:ofe|u|$_davUrl',
      );
      expect(
        ExternalLauncher.officeClientUrl(
          'ms-excel',
          'https://unimi-my.sharepoint.com/personal/m_rossi/Documents/a.xlsx',
        ),
        isNotNull,
      );
      for (final bad in [
        'file:///C:/Windows/System32/calc.exe',
        r'\\server\share\a.docx',
        'C:/Users/studente/a.docx',
        'http://d.docs.live.net/x/a.docx',
        'https://evil.example/a.docx',
        'https://d.docs.live.net.evil.example/a.docx',
        'https://evil%2Esharepoint.com/a.docx',
        'https://user@d.docs.live.net/x/a.docx',
        'https://d.docs.live.net:8443/x/a.docx',
        'https://d.docs.live.net/x/a b.docx',
        'https://d.docs.live.net/x/a.docx\n',
        'https://d.docs.live.net/x/a\u0085.docx',
        'https://d.docs.live.net/x/a.docx|s|https://evil.example/',
        'https://d.docs.live.net/x/"a.docx',
        'https://',
        '',
        // solo ASCII stampabile: forme larghe di «|» e «"» (la codifica ANSI
        // di Windows le può trasformare nei caratteri veri), inversione
        // del testo, lettere accentate non codificate
        'https://d.docs.live.net/x/a.docx${_c(0xFF5C)}s${_c(0xFF5C)}'
            'https://evil.example/',
        'https://d.docs.live.net/x/${_c(0xFF02)}a.docx',
        'https://d.docs.live.net/x/${_c(0x202E)}xcod.a',
        'https://d.docs.live.net/x/Universit${_c(0xE0)}.docx',
        // «|» codificata, in maiuscolo e in minuscolo
        'https://d.docs.live.net/x/a.docx%7Cs%7Chttps://evil.example/',
        'https://d.docs.live.net/x/a.docx%7cs%7chttps://evil.example/',
        // codificata due volte, e qualsiasi «%25»
        'https://d.docs.live.net/x/a.docx%257Cs%257Chttps://evil.example/',
        'https://d.docs.live.net/x/a%25b.docx',
        // server: punto finale, nome internazionale non codificato
        'https://d.docs.live.net./x/a.docx',
        'https://d.d${_c(0xF3)}cs.live.net/x/a.docx',
      ]) {
        expect(
          ExternalLauncher.officeClientUrl('ms-word', bad),
          isNull,
          reason: bad,
        );
      }
      // server in maiuscolo: lo stesso server (i nomi non distinguono le
      // maiuscole), si accetta
      expect(
        ExternalLauncher.officeClientUrl(
          'ms-word',
          'https://D.DOCS.LIVE.NET/x/a.docx',
        ),
        isNotNull,
      );
      // nome internazionale in forma ASCII (punycode) sotto un dominio
      // ammesso: si accetta; fuori dai domini no
      expect(
        ExternalLauncher.officeClientUrl(
          'ms-word',
          'https://xn--dcs-tma.docs.live.net/x/a.docx',
        ),
        isNotNull,
      );
      expect(
        ExternalLauncher.officeClientUrl(
          'ms-word',
          'https://xn--sharepint-o5a.com/x/a.docx',
        ),
        isNull,
      );
      // altri schemi di Office: no (solo Word, Excel, PowerPoint)
      expect(ExternalLauncher.officeClientUrl('ms-access', _davUrl), isNull);
      expect(ExternalLauncher.officeClientUrl('onenote', _davUrl), isNull);
      // limiti di lunghezza di Office: Excel 216, gli altri 256
      final long = 'https://d.docs.live.net/x/${'a' * 190}.xlsx';
      expect(long.length, greaterThan(216));
      expect(long.length, lessThan(256));
      expect(ExternalLauncher.officeClientUrl('ms-excel', long), isNull);
      expect(ExternalLauncher.officeClientUrl('ms-word', long), isNotNull);
    });

    test('isOfficeClientUrl: comando, schema e indirizzo controllati', () {
      expect(
        ExternalLauncher.isOfficeClientUrl('ms-word:ofe|u|$_davUrl'),
        isTrue,
      );
      for (final bad in [
        'ms-word:ofv|u|$_davUrl',
        'ms-word:nft|u|$_davUrl',
        'ms-word:$_davUrl',
        'MS-WORD:ofe|u|$_davUrl',
        'ms-word:ofe|u|file:///C:/a.docx',
        'ms-word:ofe|u|$_davUrl|s|https://d.docs.live.net/y',
        ' ms-word:ofe|u|$_davUrl',
        'https://d.docs.live.net/x/a.docx',
      ]) {
        expect(ExternalLauncher.isOfficeClientUrl(bad), isFalse, reason: bad);
      }
    });

    test('pagine web: solo i domini di OneDrive/Office e di Google', () {
      for (final ok in [
        _webUrl,
        'https://1drv.ms/w/c/d4648f06/EabC',
        'https://unimi-my.sharepoint.com/personal/m/_layouts/15/Doc.aspx?sourcedoc=%7B1A%7D&file=a.docx&action=default&mobileredirect=true',
      ]) {
        expect(ExternalLauncher.isMicrosoftWebUrl(ok), isTrue, reason: ok);
        expect(ExternalLauncher.isCloudWebUrl(ok), isTrue, reason: ok);
      }
      const sheet =
          'https://docs.google.com/spreadsheets/d/1AbC/edit?usp=drivesdk&rtpof=true&sd=true';
      expect(ExternalLauncher.isGoogleWebUrl(sheet), isTrue);
      expect(
        ExternalLauncher.isGoogleWebUrl(
          'https://drive.google.com/file/d/1/view',
        ),
        isTrue,
      );
      for (final bad in [
        'http://docs.google.com/spreadsheets/d/1/edit',
        'https://docs.google.com.evil.example/x',
        'https://sites.google.com/x',
        'https://evil.example/onedrive.live.com',
        'https://onedrive.live.com.evil.example/x',
        'javascript:alert(1)',
        'file:///etc/passwd',
        'https://docs.google.com/x y',
        'https://docs.google.com./x',
        'https://d${_c(0xF3)}cs.google.com/x',
        'https://evil%2Egoogle.com/x',
      ]) {
        expect(ExternalLauncher.isCloudWebUrl(bad), isFalse, reason: bad);
      }
      // server in maiuscolo: accettato
      expect(
        ExternalLauncher.isGoogleWebUrl('https://DOCS.GOOGLE.COM/document/d/1'),
        isTrue,
      );
      // pagine personali di OneDrive dal 2024 (onedrive.live.com/personal/…)
      // e Office per il web
      for (final ok in [
        'https://onedrive.live.com/personal/946c98d07c563ce7/_layouts/15/doc.aspx?resid=7c563ce7-98d0-206c-8094-7d0100000000&cid=946c98d07c563ce7',
        'https://excel.officeapps.live.com/x/_layouts/xlviewerinternal.aspx',
        'https://www.office.com/launch/excel',
      ]) {
        expect(ExternalLauncher.isMicrosoftWebUrl(ok), isTrue, reason: ok);
      }
      expect(ExternalLauncher.isMicrosoftWebUrl(sheet), isFalse);
      expect(ExternalLauncher.isGoogleWebUrl(_webUrl), isFalse);
    });
  });

  group('apertura dell\'app di Office', () {
    const url = 'ms-excel:ofe|u|$_davUrl';

    test('Windows con Excel: si apre l\'app, senza il browser', () async {
      final r = await ExternalLauncher.openOfficeApp(
        url,
        fallbackWebUrl: _webUrl,
      );
      expect(r.ok, isTrue);
      expect(asked, [url]);
      // il testo così com'è: con Uri i «|» diventerebbero «%7C»
      expect(launched, [url]);
    });

    test('Windows senza Office: Office per il web nel browser', () async {
      appInstalled = false;
      schemeRegistered = false;
      final r = await ExternalLauncher.openOfficeApp(
        url,
        fallbackWebUrl: _webUrl,
      );
      expect(r.ok, isTrue);
      // lo schema non si lancia (Windows mostrerebbe «Serve una nuova app»)
      expect(launched, [_webUrl]);
    });

    test('apertura che fallisce o lancia un errore: ripiego sul web', () async {
      ExternalLauncher.launchExternal = (u) async {
        launched.add(u);
        if (!u.startsWith('https://')) throw Exception('canale');
        return true;
      };
      final r = await ExternalLauncher.openOfficeApp(
        url,
        fallbackWebUrl: _webUrl,
      );
      expect(r.ok, isTrue);
      expect(launched, [url, _webUrl]);
    });

    test('senza pagina web: messaggio, nessun crash', () async {
      appInstalled = false;
      final r = await ExternalLauncher.openOfficeApp(url);
      expect(r.ok, isFalse);
      expect(r.message, 'Impossibile aprire Excel: è installato?');
      expect(launched, isEmpty);
    });

    test('pagina web di ripiego fuori dai domini: non si apre', () async {
      appInstalled = false;
      final r = await ExternalLauncher.openOfficeApp(
        url,
        fallbackWebUrl: 'https://evil.example/x',
      );
      expect(r.ok, isFalse);
      expect(launched, isEmpty);
    });

    test('Windows con lo schema registrato da un\'app di passaggio (non da '
        'Office): la pagina web', () async {
      appInstalled = false;
      schemeRegistered = true;
      final r = await ExternalLauncher.openOfficeApp(
        url,
        fallbackWebUrl: _webUrl,
      );
      expect(r.ok, isTrue);
      expect(launched, [_webUrl]);
    });

    test('Mac, iPhone, Android, Linux: mai lo schema (URL(string:) rifiuta o '
        'riscrive «|»), subito la pagina web', () async {
      for (final t in [
        TargetPlatform.macOS,
        TargetPlatform.iOS,
        TargetPlatform.android,
        TargetPlatform.linux,
      ]) {
        ExternalLauncher.platform = () => t;
        launched.clear();
        final r = await ExternalLauncher.openOfficeApp(
          url,
          fallbackWebUrl: _webUrl,
        );
        expect(r.ok, isTrue, reason: '$t');
        expect(launched, [_webUrl], reason: '$t');
      }
      expect(asked, isEmpty);
    });

    test('gestore dello schema nel registro: solo un programma di Office', () {
      // uscita vera di `reg query HKCR\ms-excel\shell\open\command /ve` su un
      // PC con Microsoft 365 (7/11/2026)
      const real =
          '\r\nHKEY_CLASSES_ROOT\\ms-excel\\shell\\open\\command\r\n'
          '    (Default)    REG_SZ    C:\\Program Files\\Microsoft Office\\Root'
          '\\Office16\\protocolhandler.exe "%1"\r\n\r\n';
      // cartelle dei programmi di un PC a 64 bit (le variabili del processo)
      const env = {
        'ProgramFiles': r'C:\Program Files',
        'ProgramW6432': r'C:\Program Files',
        'ProgramFiles(x86)': r'C:\Program Files (x86)',
      };
      bool office(String v) =>
          ExternalLauncher.isOfficeProtocolCommand(v, env: env);
      expect(office(real), isTrue);
      for (final ok in [
        '    (Predefinito)    REG_SZ    "C:\\Program Files (x86)\\Microsoft '
            'Office\\Office14\\EXCEL.EXE" /dde',
        '    (Default)    REG_EXPAND_SZ    %ProgramFiles%\\Microsoft Office'
            '\\root\\Office16\\protocolhandler.exe "%1"',
        // Office 2013 a portata di clic
        '    (Default)    REG_SZ    "C:\\Program Files\\Microsoft Office 15'
            '\\root\\office15\\protocolhandler.exe" "%1"',
        // barre normali e maiuscole diverse
        '    (Default)    REG_SZ    c:/PROGRAM FILES/microsoft office/Root/'
            'Office16/ProtocolHandler.EXE "%1"',
      ]) {
        expect(office(ok), isTrue, reason: ok);
      }
      for (final no in [
        // app dello Store / di passaggio, altri programmi, nessun comando
        '    (Default)    REG_SZ    "C:\\Program Files\\WindowsApps\\Microsoft'
            '.MicrosoftOfficeHub_18.2\\OfficeHub.exe" "%1"',
        '    (Default)    REG_SZ    C:\\Strumenti\\protocolhandler.exe "%1"',
        '    (Default)    REG_SZ    C:\\Program Files\\Microsoft Office\\Root'
            '\\Office16\\altro.exe "%1"',
        '    (Default)    REG_SZ    ',
        'ERRORE: impossibile trovare la chiave o il valore del Registro di '
            'sistema specificati.',
        '',
        // cartella «Microsoft Office» fuori dalle cartelle dei programmi
        '    (Default)    REG_SZ    C:\\Users\\studente\\Microsoft Office'
            '\\excel.exe "%1"',
        // «..» che esce dalla cartella di Office
        '    (Default)    REG_SZ    C:\\Program Files\\Microsoft Office\\..\\..'
            '\\Strumenti\\excel.exe "%1"',
        // percorsi di rete e \\?\
        '    (Default)    REG_SZ    \\\\server\\Program Files\\Microsoft '
            'Office\\excel.exe "%1"',
        '    (Default)    REG_SZ    "\\\\?\\C:\\Program Files\\Microsoft '
            'Office\\root\\Office16\\protocolhandler.exe" "%1"',
        // un altro programma davanti
        '    (Default)    REG_SZ    rundll32 C:\\Program Files\\Microsoft '
            'Office\\root\\Office16\\protocolhandler.exe "%1"',
        '    (Default)    REG_SZ    C:\\Windows\\System32\\rundll32.exe C:\\'
            'Program Files\\Microsoft Office\\root\\Office16\\protocolhandler'
            '.exe "%1"',
        // programma che non finisce con .exe (excel.exe.bat), virgolette
        // aperte e non chiuse
        '    (Default)    REG_SZ    C:\\Program Files\\Microsoft Office\\root'
            '\\Office16\\excel.exe.bat "%1"',
        '    (Default)    REG_SZ    "C:\\Program Files\\Microsoft Office\\root'
            '\\Office16\\excel.exe',
        // variabile sconosciuta, o non espansa in un REG_SZ
        '    (Default)    REG_EXPAND_SZ    %Altro%\\Microsoft Office\\root'
            '\\Office16\\protocolhandler.exe "%1"',
        '    (Default)    REG_SZ    %ProgramFiles%\\Microsoft Office\\root'
            '\\Office16\\protocolhandler.exe "%1"',
      ]) {
        expect(office(no), isFalse, reason: no);
      }
      // senza le variabili delle cartelle dei programmi: niente di Office
      expect(
        ExternalLauncher.isOfficeProtocolCommand(real, env: const {}),
        isFalse,
      );
    });

    test('lettura del registro: programma bloccato chiuso allo scadere, uscita '
        'limitata', () async {
      final sw = Stopwatch()..start();
      final slow = await ExternalLauncher.runCapped(WindowsTools.powershell, [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        'Start-Sleep -Seconds 30',
      ], timeout: const Duration(milliseconds: 800));
      expect(slow, isNull);
      expect(sw.elapsed, lessThan(const Duration(seconds: 20)));
      final big = await ExternalLauncher.runCapped(
        WindowsTools.powershell,
        ['-NoProfile', '-NonInteractive', '-Command', "'x' * 200000"],
        timeout: const Duration(seconds: 60),
        cap: 1000,
      );
      expect(big, isNotNull);
      expect(big!.$1, 0);
      expect(big.$2.length, lessThanOrEqualTo(1000));
      expect(big.$2, startsWith('xxx'));
      // programma che non c'è: null, nessuna eccezione
      expect(
        await ExternalLauncher.runCapped(r'C:\non\esiste\reg.exe', const []),
        isNull,
      );
    }, skip: Platform.isWindows ? false : 'solo su Windows');

    test('indirizzo non valido: rifiutato prima di lanciare', () async {
      final r = await ExternalLauncher.openOfficeApp(
        'ms-excel:ofe|u|file:///C:/Windows/System32/calc.exe',
        fallbackWebUrl: _webUrl,
      );
      expect(r.ok, isFalse);
      expect(launched, isEmpty);
    });
  });

  group('voci e apertura dal servizio', () {
    setUp(openDb);
    tearDown(() => db.close());

    test('nessun servizio collegato: nessuna voce', () async {
      final path = await material('Esercitazione 1.docx');
      expect(await cloudOpenOptions([onedrive()], path), isEmpty);
    });

    test(
      'OneDrive collegato: «Apri in Word» per un .docx dei materiali, '
      'niente per un PDF o un file fuori dalle cartelle sincronizzate',
      () async {
        await secrets.write('onedrive.refreshToken', 'r');
        final od = onedrive();
        final docx = await material('Esercitazione 1.docx');
        final options = await cloudOpenOptions([od], docx);
        expect(options.map((o) => o.label), ['Apri in Word']);
        final pdf = File(p.join(materials.path, 'Dispensa.pdf'))
          ..writeAsBytesSync([1, 2, 3]);
        expect(await cloudOpenOptions([od], pdf.path), isEmpty);
        final outside = File(p.join(tmp.path, 'Altro.docx'))
          ..writeAsBytesSync(buildDocx());
        expect(await cloudOpenOptions([od], outside.path), isEmpty);
        // casella «Libri e materiale» spenta: la cartella non si sincronizza
        await od.setScopes({SyncScope.notes});
        expect(await cloudOpenOptions([od], docx), isEmpty);
        // nessuna richiesta di rete per decidere le voci
        expect(requests, isEmpty);
      },
    );

    test('PC: Word con l\'indirizzo del file (webDavUrl)', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive();
      final path = await material('Esercitazione 1.docx');
      final o = (await cloudOpenOptions([od], path)).single;
      final r = await openInCloudEditor(o, path);
      expect(r.ok, isTrue, reason: r.message);
      expect(launched, ['ms-word:ofe|u|$_davUrl']);
      expect(requests.single, 'GET /v1.0/me/drive/items/$_itemId');
    });

    test('PC senza Word: Office per il web', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      appInstalled = false;
      final od = onedrive();
      final path = await material('Esercitazione 1.docx');
      final o = (await cloudOpenOptions([od], path)).single;
      expect((await openInCloudEditor(o, path)).ok, isTrue);
      expect(launched, [_webUrl]);
    });

    test(
      'senza webDavUrl o con un indirizzo troppo lungo: subito il web',
      () async {
        await secrets.write('onedrive.refreshToken', 'r');
        final path = await material('Esercitazione 1.docx');
        var od = onedrive(transport: graph(dav: false));
        var o = (await cloudOpenOptions([od], path)).single;
        expect((await openInCloudEditor(o, path)).ok, isTrue);
        expect(launched, [_webUrl]);
        launched.clear();
        od = onedrive(
          transport: graph(
            davUrl: 'https://d.docs.live.net/x/${'a' * 300}.docx',
          ),
        );
        o = (await cloudOpenOptions([od], path)).single;
        expect((await openInCloudEditor(o, path)).ok, isTrue);
        expect(launched, [_webUrl]);
        expect(asked, isEmpty);
      },
    );

    test('Mac, iPhone, Android e Linux: la pagina web (sul telefono apre '
        'l\'app di OneDrive/Office se c\'è)', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final path = await material('Esercitazione 1.docx');
      for (final t in [
        TargetPlatform.macOS,
        TargetPlatform.iOS,
        TargetPlatform.android,
        TargetPlatform.linux,
      ]) {
        ExternalLauncher.platform = () => t;
        launched.clear();
        final od = onedrive();
        final o = (await cloudOpenOptions([od], path)).single;
        expect((await openInCloudEditor(o, path)).ok, isTrue, reason: '$t');
        expect(launched, [_webUrl], reason: '$t');
      }
    });

    test('file non ancora sincronizzato: messaggio', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive();
      final path = await material('Nuovo.docx', synced: false);
      final o = (await cloudOpenOptions([od], path)).single;
      final r = await openInCloudEditor(o, path);
      expect(r.ok, isFalse);
      expect(r.message, contains('non è ancora su OneDrive'));
      expect(r.message, contains('Sincronizza ora'));
      expect(launched, isEmpty);
      expect(requests, isEmpty);
    });

    test('modifiche locali non ancora caricate: messaggio', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive();
      final path = await material('Esercitazione 1.docx');
      await File(path).writeAsBytes([...buildDocx(), 0, 0], flush: true);
      final o = (await cloudOpenOptions([od], path)).single;
      final r = await openInCloudEditor(o, path);
      expect(r.ok, isFalse);
      expect(r.message, contains('Le ultime modifiche'));
      expect(launched, isEmpty);
    });

    test('senza connessione: messaggio, nessun crash', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive(transport: graph(offline: true));
      final path = await material('Esercitazione 1.docx');
      final o = (await cloudOpenOptions([od], path)).single;
      final r = await openInCloudEditor(o, path);
      expect(r.ok, isFalse);
      expect(r.message, contains('Serve una connessione a internet'));
      expect(launched, isEmpty);
    });

    test(
      'rinnovo dell\'accesso senza rete: messaggio di connessione',
      () async {
        await secrets.write('onedrive.refreshToken', 'r');
        final od = onedrive(reject: 'Microsoft non raggiungibile (rete).');
        final path = await material('Esercitazione 1.docx');
        final o = (await cloudOpenOptions([od], path)).single;
        final r = await openInCloudEditor(o, path);
        expect(r.message, contains('Serve una connessione a internet'));
      },
    );

    test(
      'account scollegato dopo l\'apertura del lettore: messaggio',
      () async {
        await secrets.write('onedrive.refreshToken', 'r');
        final od = onedrive();
        final path = await material('Esercitazione 1.docx');
        final o = (await cloudOpenOptions([od], path)).single;
        await od.signOut();
        final r = await openInCloudEditor(o, path);
        expect(r.ok, isFalse);
        expect(r.message, contains('OneDrive non è collegato'));
        expect(r.message, contains('Collegamenti → OneDrive'));
        expect(launched, isEmpty);
      },
    );

    test('accesso scaduto o revocato: invito a ricollegarsi', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive(reject: 'AADSTS700082: invalid_grant, expired');
      final path = await material('Esercitazione 1.docx');
      final o = (await cloudOpenOptions([od], path)).single;
      final r = await openInCloudEditor(o, path);
      expect(r.ok, isFalse);
      expect(r.message, contains('è scaduto'));
      expect(od.authExpired, isTrue);
    });

    test('altro rifiuto dell\'accesso: messaggio fisso, senza il testo del '
        'servizio', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive(
        reject:
            'Microsoft ha rifiutato l\'accesso: invalid_client: <html><body>'
            'AADSTS7000215: Invalid client secret. Trace ID: 1a2b3c '
            'Correlation ID: 4d5e6f</body></html>',
      );
      final path = await material('Esercitazione 1.docx');
      final o = (await cloudOpenOptions([od], path)).single;
      final r = await openInCloudEditor(o, path);
      expect(r.ok, isFalse);
      expect(
        r.message,
        'Accesso a OneDrive non riuscito: riprova o ricollegati in '
        'Collegamenti → OneDrive.',
      );
      for (final leak in ['<', 'html', 'AADSTS', 'Trace', 'Correlation']) {
        expect(r.message, isNot(contains(leak)), reason: leak);
      }
      expect(launched, isEmpty);
    });

    test('file tolto da OneDrive: messaggio', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive(transport: graph(status: 404));
      final path = await material('Esercitazione 1.docx');
      final o = (await cloudOpenOptions([od], path)).single;
      final r = await openInCloudEditor(o, path);
      expect(r.ok, isFalse);
      expect(r.message, contains('non c\'è più su OneDrive'));
      expect(launched, isEmpty);
    });

    test('id rovinato nello stato: non finisce in un indirizzo', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive();
      final path = await material('Esercitazione 1.docx');
      final st = await File(path).stat();
      for (final bad in [
        '../../me/drive/root:/x',
        '.',
        '..',
        '...',
        '.abc',
        'abc/def',
        'a b',
        '',
      ]) {
        await File(p.join(state.path, 'onedrive_sync_materiali.json'))
            .writeAsString(
              jsonEncode({
                'remoteFolder': 'UniNotes/Materiali',
                'files': {
                  'Esercitazione 1.docx': SyncedFile(
                    size: st.size,
                    mtime: st.modified.millisecondsSinceEpoch,
                    ctag: 'c1',
                    remoteId: bad,
                  ).toJson(),
                },
              }),
            );
        final o = (await cloudOpenOptions([od], path)).single;
        final r = await openInCloudEditor(o, path);
        expect(r.ok, isFalse, reason: bad);
        expect(requests, isEmpty, reason: bad);
      }
    });

    test('id dei servizi: OneDrive personale e dell\'ateneo, Google Drive', () {
      for (final ok in [
        'D4648F06C91D9D3D!101',
        'D4648F06C91D9D3D!sabc123def',
        '01BYE5RZ6QN3ZWBTUFOFD3GSPGOHDJD36K',
        '1AbC-dEf_0123456789',
      ]) {
        expect(validRemoteId(ok), isTrue, reason: ok);
      }
      // Google non documenta il formato: anche «-» e «_» all'inizio
      for (final ok in ['-1AbC', '_xYz-0', '-', '_']) {
        expect(validRemoteId(ok), isTrue, reason: ok);
      }
      for (final no in ['.', '..', '...', '.a', 'a.b', 'a/b', '!a', '']) {
        expect(validRemoteId(no), isFalse, reason: no);
      }
    });

    test('solo la data cambiata (copia locale più nuova): messaggio', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive();
      final path = await material('Esercitazione 1.docx');
      final f = File(path);
      await f.setLastModified(
        (await f.lastModified()).add(const Duration(minutes: 5)),
      );
      final o = (await cloudOpenOptions([od], path)).single;
      final r = await openInCloudEditor(o, path);
      expect(r.ok, isFalse);
      expect(r.message, contains('Le ultime modifiche'));
      expect(requests, isEmpty);
    });

    test('libro tenuto solo su questo dispositivo: nessuna voce', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive();
      final books = Directory(p.join(tmp.path, 'libri'))
        ..createSync(recursive: true);
      final book = File(p.join(books.path, 'Manuale.docx'))
        ..writeAsBytesSync(buildDocx());
      expect(
        (await cloudOpenOptions([od], book.path)).single.label,
        'Apri in Word',
      );
      await od.setBookInCloud('Manuale.docx', false);
      expect(await cloudOpenOptions([od], book.path), isEmpty);
    });

    test('voci cercate mentre finisce una sincronizzazione: l\'avviso '
        'sugli appunti saltati resta', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final od = onedrive();
      final path = await material('Esercitazione 1.docx');
      const avviso = 'Appunti e registrazioni non sincronizzati: prova';
      od.notesSkipped = avviso;
      expect(await od.syncLocation(path), isNotNull);
      expect(await cloudOpenOptions([od], path), hasLength(1));
      final o = (await cloudOpenOptions([od], path)).single;
      await openInCloudEditor(o, path);
      expect(od.notesSkipped, avviso);
      // la sincronizzazione invece lo ricalcola
      await od.targets();
      expect(od.notesSkipped, isNull);
    });

    test('accesso rifiutato dal servizio (401 dopo il nuovo token, 403): '
        'invito a ricollegarsi', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final path = await material('Esercitazione 1.docx');
      for (final status in [401, 403]) {
        requests.clear();
        final od = onedrive(transport: graph(status: status));
        final o = (await cloudOpenOptions([od], path)).single;
        final r = await openInCloudEditor(o, path);
        expect(r.ok, isFalse, reason: '$status');
        expect(r.message, contains('è scaduto'), reason: '$status');
        expect(r.message, contains('ricollegati'), reason: '$status');
        expect(r.message, isNot(contains('Graph')), reason: '$status');
        expect(launched, isEmpty);
        // 401: un secondo tentativo con un token nuovo prima di arrendersi
        expect(requests, hasLength(status == 401 ? 2 : 1), reason: '$status');
      }
    });

    test('altri errori del servizio (500, 429): messaggio in italiano, '
        'senza testo tecnico', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      final path = await material('Esercitazione 1.docx');
      var od = onedrive(transport: graph(status: 500));
      var o = (await cloudOpenOptions([od], path)).single;
      var r = await openInCloudEditor(o, path);
      expect(r.ok, isFalse);
      expect(
        r.message,
        'Impossibile aprire il file in Word: OneDrive non ha risposto come '
        'previsto. Riprova più tardi.',
      );
      od = onedrive(transport: graph(status: 429));
      o = (await cloudOpenOptions([od], path)).single;
      r = await openInCloudEditor(o, path);
      expect(r.message, contains('occupato'));
      expect(r.message, isNot(contains('Graph')));
      expect(launched, isEmpty);
    });

    test('Google Drive: il file caricato si apre in Fogli Google '
        '(webViewLink)', () async {
      final drive = FakeGoogleDrive();
      await secrets.write('gdrive.refreshToken', 'r');
      final gd = GoogleDriveService(
        settings,
        NotesStore(settings, root: () async => notes),
        secrets: secrets,
        transport: drive.call,
        oauthFactory: (_, _) => _FakeOAuth(),
        stateDir: () async => state,
        sources: SyncSources(materials: () async => materials),
        builtInClientId: 'cid.apps.googleusercontent.com',
        builtInClientSecret: 's',
        deviceName: 'PC',
      );
      final f = File(p.join(materials.path, 'Bilancio.xlsx'))
        ..writeAsBytesSync([1, 2, 3, 4]);
      final pdf = File(p.join(materials.path, 'Dispensa.pdf'))
        ..writeAsBytesSync([1, 2, 3]);
      // prima della sincronizzazione: voce presente, file non ancora su Drive
      var o = (await cloudOpenOptions([gd], f.path)).single;
      expect(o.label, 'Apri in Fogli Google');
      var r = await openInCloudEditor(o, f.path);
      expect(r.message, contains('non è ancora su Google Drive'));
      final report = await gd.sync();
      expect(report?.uploaded, 2);
      o = (await cloudOpenOptions([gd], f.path)).single;
      r = await openInCloudEditor(o, f.path);
      expect(r.ok, isTrue, reason: r.message);
      final link = launched.single;
      expect(link, startsWith('https://docs.google.com/spreadsheets/d/'));
      expect(link, contains('/edit'));
      // PDF: nessun editor di Google, nessuna voce
      expect(await cloudOpenOptions([gd], pdf.path), isEmpty);
      // file cestinato dal sito di Drive
      for (final it in drive.items.values) {
        if (it.name == 'Bilancio.xlsx') it.trashed = true;
      }
      launched.clear();
      r = await openInCloudEditor(o, f.path);
      expect(r.message, contains('non c\'è più su Google Drive'));
      expect(launched, isEmpty);
    });

    test('OneDrive e Google Drive collegati: due voci', () async {
      await secrets.write('onedrive.refreshToken', 'r');
      await secrets.write('gdrive.refreshToken', 'r');
      final gd = GoogleDriveService(
        settings,
        NotesStore(settings, root: () async => notes),
        secrets: secrets,
        transport: FakeGoogleDrive().call,
        oauthFactory: (_, _) => _FakeOAuth(),
        stateDir: () async => state,
        sources: SyncSources(materials: () async => materials),
        builtInClientId: 'cid.apps.googleusercontent.com',
        builtInClientSecret: 's',
      );
      final path = await material('Esercitazione 1.docx');
      expect(
        (await cloudOpenOptions([onedrive(), gd], path)).map((o) => o.label),
        ['Apri in Word', 'Apri in Documenti Google'],
      );
    });
  });

  group('lettore', () {
    Future<void> settle(WidgetTester t, [int n = 12]) async {
      for (var i = 0; i < n; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    /// Attese vere finché [done] non è vero (al massimo ~30 s): con tutta la
    /// suite in parallelo aprire il file e leggere lo stato può richiedere
    /// molto più delle poche attese fisse. Se non arriva, decide l'`expect`
    /// che segue.
    Future<void> settleUntil(WidgetTester t, bool Function() done) async {
      for (var i = 0; i < 600 && !done(); i++) {
        await settle(t, 1);
      }
    }

    /// Apre il menu ⋮ quando contiene già [label]: `_loadCloud` non blocca il
    /// lettore e il menu aperto prima non si aggiorna, quindi si richiude e
    /// si riapre finché la voce c'è (al massimo ~30 s).
    Future<void> openMenuWith(WidgetTester t, String label) async {
      for (var i = 0; i < 100; i++) {
        await t.tap(find.byTooltip('Altro'));
        await settle(t, 10);
        if (find.text(label).evaluate().isNotEmpty) return;
        await t.tapAt(const Offset(5, 5));
        await settle(t, 10);
      }
    }

    Future<AppServices> pumpReader(WidgetTester t, String path) async {
      final s = AppServices(
        db,
        onedrive: onedrive(),
        googleDrive: GoogleDriveService(
          settings,
          NotesStore(settings, root: () async => tmp),
          secrets: MemoryCloudSecrets(),
          stateDir: () async => state,
          sources: SyncSources(materials: () async => materials),
        ),
      );
      t.view.physicalSize = const Size(1000, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        Provider<AppServices>.value(
          value: s,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: ReaderScreen(
              path: path,
              store: ReaderStore(settings),
              askPartial: false,
            ),
          ),
        ),
      );
      await settle(t);
      await settleUntil(t, () => find.byTooltip('Altro').evaluate().isNotEmpty);
      return s;
    }

    testWidgets('OneDrive collegato: «Apri in Word» nel menu, accanto ad '
        '«Apri con…», apre Word', (t) async {
      await t.runAsync(openDb);
      await t.runAsync(() => secrets.write('onedrive.refreshToken', 'r'));
      final path = (await t.runAsync(() => material('Esercitazione 1.docx')))!;
      await pumpReader(t, path);
      await openMenuWith(t, 'Apri in Word');
      expect(find.text('Apri con…'), findsOneWidget);
      expect(find.text('Apri in Word'), findsOneWidget);
      expect(find.textContaining('Google'), findsNothing);
      await t.tap(find.text('Apri in Word'));
      // accesso, stato e risposta di Graph: qualche giro di attese vere
      await settleUntil(t, () => launched.isNotEmpty);
      expect(launched, ['ms-word:ofe|u|$_davUrl']);
      expect(t.takeException(), isNull);
      await t.runAsync(db.close);
    });

    testWidgets('file non ancora sincronizzato: avviso nel lettore', (t) async {
      await t.runAsync(openDb);
      await t.runAsync(() => secrets.write('onedrive.refreshToken', 'r'));
      final path = (await t.runAsync(
        () => material('Nuovo.docx', synced: false),
      ))!;
      await pumpReader(t, path);
      await openMenuWith(t, 'Apri in Word');
      await t.tap(find.text('Apri in Word'));
      final notice = find.textContaining('non è ancora su OneDrive');
      await settleUntil(t, () => notice.evaluate().isNotEmpty);
      expect(notice, findsOneWidget);
      expect(launched, isEmpty);
      await t.runAsync(db.close);
    });

    testWidgets('nessun servizio collegato: la voce non c\'è', (t) async {
      await t.runAsync(openDb);
      final path = (await t.runAsync(() => material('Esercitazione 1.docx')))!;
      await pumpReader(t, path);
      await t.tap(find.byTooltip('Altro'));
      await settle(t, 10);
      expect(find.text('Apri con…'), findsOneWidget);
      expect(find.textContaining('Apri in '), findsNothing);
      await t.runAsync(db.close);
    });

    testWidgets('pagina delle informazioni (come quella dei file che il '
        'lettore non mostra): pulsante «Apri in Word» accanto ad «Apri con '
        'l\'app predefinita»', (t) async {
      await t.runAsync(openDb);
      await t.runAsync(() => secrets.write('onedrive.refreshToken', 'r'));
      final path = (await t.runAsync(() => material('Esercitazione 1.docx')))!;
      await pumpReader(t, path);
      await openMenuWith(t, 'Apri in Word');
      await t.tap(find.text('Informazioni file'));
      await settleUntil(
        t,
        () => find.byType(FileInfoView).evaluate().isNotEmpty,
      );
      await settle(t, 3);
      final info = t.widget<FileInfoView>(find.byType(FileInfoView));
      expect(info.extraActions.map((a) => a.label), ['Apri in Word']);
      expect(
        find.widgetWithText(FilledButton, 'Apri con l\'app predefinita'),
        findsOneWidget,
      );
      final button = find.widgetWithText(OutlinedButton, 'Apri in Word');
      expect(button, findsOneWidget);
      await t.tap(button);
      await settleUntil(t, () => launched.isNotEmpty);
      expect(launched, ['ms-word:ofe|u|$_davUrl']);
      await t.runAsync(db.close);
    });

    testWidgets('FileInfoView senza voci cloud: nessun pulsante in più', (
      t,
    ) async {
      final f = File(p.join(materials.path, 'x.bin'))..writeAsBytesSync([1]);
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: FileInfoView(
              path: f.path,
              format: detectFormat(f.path),
              onOpenExternal: () {},
              onShare: () {},
            ),
          ),
        ),
      );
      expect(find.byType(OutlinedButton), findsOneWidget); // solo «Condividi»
      expect(find.textContaining('Apri in '), findsNothing);
    });
  });
}
