// Screenshot dell'app per il sito portfolio dello sviluppatore.
//
// Non fa parte della suite normale: salta se manca UNINOTES_SCREENSHOT=1.
// Costruisce le schermate vere dell'app (stessi widget, tema e servizi con i
// finti della prova a caso) con i dati fittizi di portfolio_dati.dart, carica
// i font veri (IBM Plex, MaterialIcons) e salva i PNG con
// RenderRepaintBoundary.toImage.
//
// Rigenerare (da D:\University_Notes\app, PowerShell):
//   $env:UNINOTES_SCREENSHOT='1'
//   & D:\tools\flutter\bin\flutter.bat test --no-pub test/screenshot/portfolio_screenshot_test.dart
// Cartella di uscita: UNINOTES_SCREENSHOT_DIR, altrimenti
// ..\grafica_play\screenshot_portfolio. Con UNINOTES_SCREENSHOT_SOLO=testo si
// rifanno solo le immagini il cui nome contiene quel testo (per esempio
// «libri_telefono»); con UNINOTES_SCREENSHOT_FORMATO=telefono|tablet|desktop
// solo quel formato (esplora = una pagina intera in un'immagine alta, solo
// per guardare cosa c'è sotto la piega). Le date dei dati sono relative a
// oggi e pensate per un giorno fra settembre e gennaio (primo semestre).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/router/app_shell.dart' show AppShell;
import 'package:university_notes/widgets/playback_presence.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/features/notes/recorder/recording_overlay.dart'
    show appNavigatorKey;
import 'package:university_notes/features/exams/exam_detail.dart';
import 'package:university_notes/features/exams/exam_status.dart'
    show changeExamStatus;
import 'package:university_notes/features/study/study_sessions_tab.dart'
    show StudyClock, StudySessionsTab;
import 'package:university_notes/features/notes/recorder_screen.dart';
import 'package:university_notes/features/notes/course_notes_screen.dart';
import 'package:university_notes/features/notes/note_viewer_screen.dart';
import 'package:university_notes/features/notes/notes_store.dart';
import 'package:university_notes/features/notes/recording_player_screen.dart';
import 'package:university_notes/models/course.dart';
import 'package:university_notes/models/study.dart' show StudySession;
import 'package:university_notes/core/constants/enums.dart' show ActivityType;
import 'package:university_notes/features/study/focus/focus_plan.dart'
    show FocusSettings;
import 'package:university_notes/features/study/focus/focus_screen.dart'
    show openFocusScreen;
import 'package:university_notes/features/study/focus/focus_service.dart'
    show FocusLink;
import 'package:university_notes/features/study/study_screen.dart';
import 'package:university_notes/features/study/study_timer.dart';
import 'package:university_notes/core/i18n/lang.dart';
import 'package:university_notes/main.dart';
import 'package:university_notes/repositories/settings_repository.dart';

import '../support/catalog_fixtures.dart' show fakeCatalog;
import '../support/flutter_a11y_kit.dart'
    show cutTexts, isVisibleNow, tappableNames;
import '../support/monkey_harness.dart';
import 'design_dati.dart';
import 'portfolio_dati.dart';

final _attivo = Platform.environment['UNINOTES_SCREENSHOT'] == '1';
final _solo = Platform.environment['UNINOTES_SCREENSHOT_SOLO'] ?? '';
final _formato = Platform.environment['UNINOTES_SCREENSHOT_FORMATO'] ?? '';

// Giri di design e usabilità (sessione «Design e UX»), tutto facoltativo:
// - UNINOTES_SCREENSHOT_DATI=reale|pesante|vuoto: quantità vera
//   (design_dati.dart: 120 voci, 600 voci, nessun dato) al posto del portfolio;
// - UNINOTES_SCREENSHOT_SCALA=1,1.3,2: dimensione del testo di sistema, un
//   giro per valore (nome del file con _x100, _x130, _x200);
// - UNINOTES_SCREENSHOT_MARGINI=1: tacca in alto (24) e barra dei tasti in
//   basso (48) come su un telefono vero;
// - UNINOTES_SCREENSHOT_SENZA_ANIMAZIONI=1: preferenza «riduci animazioni».
// Con una di queste una scena che non riesce non ferma le altre: si scatta
// ciò che c'è e si scrive l'errore (anche quello è un risultato).
final _dati = Platform.environment['UNINOTES_SCREENSHOT_DATI'] ?? '';
final _scale = [
  for (final v
      in (Platform.environment['UNINOTES_SCREENSHOT_SCALA'] ?? '').split(','))
    if (double.tryParse(v.trim()) != null) double.parse(v.trim()),
];
final _margini = Platform.environment['UNINOTES_SCREENSHOT_MARGINI'] == '1';
final _senzaAnimazioni =
    Platform.environment['UNINOTES_SCREENSHOT_SENZA_ANIMAZIONI'] == '1';
bool get _giroDesign =>
    _dati.isNotEmpty || _scale.isNotEmpty || _margini || _senzaAnimazioni;

Directory get _uscita => Directory(
  Platform.environment['UNINOTES_SCREENSHOT_DIR'] ??
      p.normalize(
        p.join(
          Directory.current.path,
          '..',
          'grafica_play',
          'screenshot_portfolio',
        ),
      ),
);

// ------------------------------------------------------------------ font

Future<void> _caricaFont() async {
  final flutterRoot =
      Platform.environment['FLUTTER_ROOT'] ?? r'D:\tools\flutter';
  Future<void> famiglia(String nome, List<String> file) async {
    final l = FontLoader(nome);
    for (final f in file) {
      final bytes = File(f).readAsBytesSync();
      l.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await l.load();
  }

  String f(String n) => p.join('assets', 'fonts', n);
  await famiglia('IBMPlexSans', [
    f('IBMPlexSans-Light.ttf'),
    f('IBMPlexSans-Regular.ttf'),
    f('IBMPlexSans-Italic.ttf'),
    f('IBMPlexSans-Medium.ttf'),
    f('IBMPlexSans-SemiBold.ttf'),
    f('IBMPlexSans-Bold.ttf'),
  ]);
  await famiglia('IBMPlexMono', [
    f('IBMPlexMono-Regular.ttf'),
    f('IBMPlexMono-SemiBold.ttf'),
  ]);
  await famiglia('MaterialIcons', [
    p.join(
      flutterRoot,
      'bin',
      'cache',
      'artifacts',
      'material_fonts',
      'materialicons-regular.otf',
    ),
  ]);
  // formule LaTeX (flutter_math_fork): i caratteri KaTeX del pacchetto
  final config = File(p.join('.dart_tool', 'package_config.json'));
  final pacchetti = jsonDecode(config.readAsStringSync()) as Map;
  final math = (pacchetti['packages'] as List).firstWhere(
    (x) => (x as Map)['name'] == 'flutter_math_fork',
  ) as Map;
  final cartella = Directory(
    p.join(
      Uri.parse(math['rootUri'] as String).toFilePath(),
      'lib',
      'katex_fonts',
      'fonts',
    ),
  );
  final perFamiglia = <String, List<String>>{};
  for (final e in cartella.listSync().whereType<File>()) {
    final nome = p.basename(e.path);
    if (!nome.endsWith('.ttf')) continue;
    (perFamiglia[nome.split('-').first] ??= []).add(e.path);
  }
  for (final e in perFamiglia.entries) {
    await famiglia('packages/flutter_math_fork/${e.key}', e.value);
  }
  await famiglia('Roboto', [
    p.join(
      flutterRoot,
      'bin',
      'cache',
      'artifacts',
      'material_fonts',
      'roboto-regular.ttf',
    ),
    p.join(
      flutterRoot,
      'bin',
      'cache',
      'artifacts',
      'material_fonts',
      'roboto-bold.ttf',
    ),
  ]);
}

// --------------------------------------------------------------- formati

class Formato {
  const Formato(this.nome, this.logico, this.dpr, this.piattaforma);
  final String nome;
  final Size logico;
  final double dpr;
  final String piattaforma;
}

const _telefono = Formato('telefono', Size(360, 800), 3, 'android');
const _tablet = Formato('tablet', Size(1024, 1366), 2, 'ios');
const _desktop = Formato('desktop', Size(1920, 1080), 1, 'windows');

/// Solo per esplorare: una pagina intera in un'immagine alta.
const _esplora = Formato('esplora', Size(360, 3600), 1.2, 'android');

/// Samsung Galaxy A55 (1080×2340 a 450 dpi → 384×832 dp): solo a richiesta.
const _a55 = Formato('a55', Size(384, 832), 2.8125, 'android');

/// Giri di design: il telefono più stretto e basso (azienda-app, 360×640) e lo
/// stesso girato. Solo a richiesta.
const _piccolo = Formato('piccolo', Size(360, 640), 2, 'android');
const _orizzontale = Formato('orizzontale', Size(640, 360), 2, 'android');

/// Giri di design: telefono stretto (320×568, come con «dimensioni
/// schermo» al massimo su Android) e lo stesso girato. Solo a richiesta.
const _stretto = Formato('stretto', Size(320, 568), 2, 'android');
const _basso = Formato('basso', Size(568, 320), 2, 'android');

// Formati richiesti dagli store (16/11/2026, risoluzioni alzate il 07/12/2026):
// - Google Play: lato lungo al massimo il doppio del corto → 1440×2880 (2K);
// - App Store, iPhone 6,9": 1320×2868 (l'iPad 13" è già «tablet», 2048×2732);
// - Mac App Store: 2880×1800 (il Microsoft Store usa «desktop», 1920×1080).
const _play = Formato('play_telefono', Size(360, 720), 4, 'android');
const _iphone = Formato('iphone', Size(440, 956), 3, 'ios');
const _mac = Formato('mac', Size(1440, 900), 2, 'macos');
// Google Play, tablet da 7" e 10": solo 16:9 o 9:16, lati tra 1080 e 3840 → 2560×1440
const _playTablet = Formato('play_tablet', Size(1280, 720), 2, 'android');
// Google Play, Chromebook: stessa interfaccia di «desktop» a 2560×1440 (2K)
const _playChromebook = Formato(
  'play_chromebook',
  Size(1920, 1080),
  4 / 3,
  'windows',
);
const _formatiStore = [_play, _iphone, _mac, _playTablet, _playChromebook];

// ------------------------------------------------------------- contesto

class Ctx {
  Ctx(
    this.t,
    this.s,
    this.key,
    this.formato,
    this.dir,
    this.channels,
    this.fakes,
  );
  final MonkeyFakes fakes;
  final WidgetTester t;
  final AppServices s;
  final GlobalKey key;
  final Formato formato;
  final Directory dir;
  final MonkeyChannels channels;
  String tema = 'chiaro';

  /// Aggiunto al nome del file (giri di design: «_x200»).
  String extra = '';

  /// La scena ha già salvato da sé le sue immagini.
  bool giaScattato = false;
  int numero = 0;

  /// Lascia correre sia il tempo vero (immagini, file) sia quello dei
  /// fotogrammi.
  Future<void> attendi({int giri = 14, int ms = 80}) async {
    for (var i = 0; i < giri; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await t.pump(Duration(milliseconds: ms));
    }
    // finché qualcosa sta ancora caricando (rotella), si aspetta
    for (var i = 0; i < 150; i++) {
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await t.pump(Duration(milliseconds: ms));
    }
    await t.pump(const Duration(milliseconds: 200));
  }

  Future<void> tocca(Finder f, {int giri = 14}) async {
    expect(f, findsWidgets, reason: 'elemento da toccare non trovato');
    // giri di design: un tocco su qualcosa fuori schermo (scheda «Medie» al
    // 200%) non deve scattare la schermata sbagliata in silenzio. Si annota
    // (è un risultato: non si vede senza scorrere) e si porta in vista.
    if (_giroDesign && !isVisibleNow(t, f.first)) {
      // ignore: avoid_print
      print('NON VISIBILE SENZA SCORRERE: $f');
      try {
        await t.ensureVisible(f.first);
        await attendi(giri: 4);
      } catch (_) {}
    }
    await t.tap(f.first, warnIfMissed: false);
    await attendi(giri: giri);
  }

  /// Porta la pagina a [dy] pixel logici dall'inizio (la lista verticale più
  /// lunga fra quelle visibili).
  Future<void> scorri(double dy) async {
    // la lunghezza di una lista pigra si conosce man mano che si scorre: si
    // riprova finché si arriva a [dy] (o in fondo)
    for (var giro = 0; giro < 12; giro++) {
      ScrollPosition? migliore;
      var massimo = 0.0;
      for (final e in find.byType(Scrollable).evaluate()) {
        final pos = ((e as StatefulElement).state as ScrollableState).position;
        if (pos.axis != Axis.vertical || !pos.hasContentDimensions) continue;
        if (pos.maxScrollExtent > massimo) {
          massimo = pos.maxScrollExtent;
          migliore = pos;
        }
      }
      if (migliore == null) break;
      migliore.jumpTo(dy.clamp(0, massimo));
      // le schede in fondo (Whisper, AI) si riempiono man mano che compaiono
      await attendi(giri: 8);
      if (migliore.pixels >= dy - 1) break;
    }
    await attendi(giri: 6);
  }

  /// Porta a termine [op] facendo avanzare sia il tempo finto sia quello vero.
  Future<void> pilota(Future<void> Function() op) async {
    var finito = false;
    unawaited(op().whenComplete(() => finito = true));
    for (var i = 0; i < 1500 && !finito; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  void sezione(String nome) {
    s.openRoute.call('sezione:$nome');
  }

  Future<void> riparti() async {
    appNavigatorKey.currentState?.popUntil((r) => r.isFirst);
    // desktop: anche le pile delle sezioni (decisione C-4)
    for (final n in AppShell.debugSectionNavigators) {
      n.popUntil((r) => r.isFirst);
    }
    await attendi(giri: 6);
  }

  Future<void> vai(String nome) async {
    await riparti();
    sezione(nome);
    await attendi();
  }

  /// Apre [schermata]. Con [sezione], su desktop, nella pila di quella
  /// sezione (colonna di navigazione visibile, come nell'app); altrimenti
  /// sopra tutta l'app.
  Future<void> apri(Widget schermata, {String? sezione}) async {
    await riparti();
    final route = MaterialPageRoute<void>(builder: (_) => schermata);
    if (sezione == null || !AppShell.openInSection(sezione, route)) {
      // ignore: unawaited_futures
      appNavigatorKey.currentState!.push(route);
    }
    await attendi(giri: 20);
  }

  Future<void> imposta(String nuovoTema) async {
    tema = nuovoTema;
    s.themeMode.value = nuovoTema == 'scuro' ? ThemeMode.dark : ThemeMode.light;
    await attendi(giri: 10);
  }

  /// Salva lo schermo com'è.
  Future<void> scatta(String scena, int n) async {
    final nome =
        '${n.toString().padLeft(2, '0')}_${scena}_${formato.nome}_$tema$extra.png';
    if (_solo.isNotEmpty && !_solo.split('|').any(nome.contains)) return;
    await attendi(giri: 4);
    await t.runAsync(() async {
      final b = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final img = await b.toImage(pixelRatio: formato.dpr);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      dir.createSync(recursive: true);
      File(p.join(dir.path, nome))
          .writeAsBytesSync(bytes!.buffer.asUint8List());
      img.dispose();
    });
    // ignore: avoid_print
    print('screenshot: $nome');
    if (_giroDesign) await _controlla(nome);
  }

  /// Giri di design: le prove del kit di azienda-app sullo stato appena
  /// fotografato (testo tagliato, bersagli 48 con nome, contrasto) e i nomi
  /// che leggerebbe il lettore di schermo. Scrive, non ferma: il giudizio si
  /// dà guardando le immagini. Il contrasto del tema scuro è solo annotato.
  /// L'elemento si vede tutto senza scorrere: dentro lo schermo e dentro
  /// ogni riquadro che scorre che lo contiene, non nascosto (sfumato o
  /// spento); per i comandi anche raggiungibile al tocco.
  bool _intero(Finder f, {bool tocco = true}) {
    final el = f.evaluate().first;
    final box = el.renderObject;
    if (box is! RenderBox || !box.hasSize || !box.attached) return false;
    // con le trasformazioni (FittedBox rimpicciolito, scorrimenti): il
    // rettangolo che si vede davvero
    Rect onScreen(RenderBox b) =>
        MatrixUtils.transformRect(b.getTransformTo(null), Offset.zero & b.size);
    final r = onScreen(box);
    if (r.isEmpty) return false;
    var bounds = Offset.zero & t.view.physicalSize / t.view.devicePixelRatio;
    el.visitAncestorElements((a) {
      if (a.widget is Scrollable) {
        final sb = a.renderObject;
        if (sb is RenderBox && sb.hasSize) {
          bounds = bounds.intersect(onScreen(sb));
        }
      }
      final w = a.widget;
      if ((w is AnimatedOpacity && w.opacity == 0) ||
          (w is Opacity && w.opacity == 0) ||
          (w is IgnorePointer && w.ignoring)) {
        bounds = Rect.zero;
        return false;
      }
      return true;
    });
    const eps = 0.5;
    if (r.left < bounds.left - eps ||
        r.top < bounds.top - eps ||
        r.right > bounds.right + eps ||
        r.bottom > bounds.bottom + eps) {
      return false;
    }
    return !tocco || isVisibleNow(t, f.first);
  }

  Future<void> _controlla(String nome) async {
    final righe = <String>[];
    try {
      righe.addAll(cutTexts(t).map((x) => 'TAGLIATO $x'));
      // comandi di timer, cronometro, registrazione e onboarding: se ci
      // sono, almeno uno per gruppo è sullo schermo senza scorrere
      for (final gruppo in _comandiSempreVisibili) {
        final presenti = [
          for (final k in gruppo)
            if (find.byKey(Key(k)).evaluate().isNotEmpty) k,
        ];
        if (presenti.isEmpty) continue;
        // la barra del cronometro c'è sempre (nascosta): conta solo con il
        // cronometro avviato
        if (gruppo.any((k) => k.startsWith('session-bar')) &&
            !StudyTimer.instance.isActive) {
          continue;
        }
        if (!presenti.any((k) => _intero(find.byKey(Key(k))))) {
          righe.add('COMANDO FUORI SCHERMO ${presenti.join(' / ')}');
        }
      }
      // tempo di timer, cronometro e registrazione: intero, senza scorrere,
      // a ogni grandezza del testo e dello schermo
      for (final gruppo in _timerSempreInteri) {
        final presenti = [
          for (final k in gruppo)
            if (find.byKey(Key(k)).evaluate().isNotEmpty) k,
        ];
        if (presenti.isEmpty) continue;
        if (gruppo.any((k) => k.startsWith('s')) &&
            !StudyTimer.instance.isActive) {
          continue;
        }
        final interi = [
          for (final k in presenti)
            if (_intero(find.byKey(Key(k)), tocco: false)) k,
        ];
        righe.add(
          interi.isEmpty
              ? 'TIMER NON INTERO ${presenti.join(' / ')}'
              : 'timer intero ${interi.join(' / ')}',
        );
      }
      for (final g in [
        androidTapTargetGuideline,
        labeledTapTargetGuideline,
        textContrastGuideline,
      ]) {
        final r = await g.evaluate(t);
        if (!r.passed) {
          for (final l in (r.reason ?? '').split('\n')) {
            if (l.trim().isNotEmpty) righe.add('${g.description}: ${l.trim()}');
          }
        }
      }
    } catch (e) {
      righe.add('CONTROLLO NON RIUSCITO: $e');
    }
    dir.createSync(recursive: true);
    File(p.join(dir.path, 'controlli.txt')).writeAsStringSync(
      '== $nome (${righe.length})\n${righe.map((r) => '  $r\n').join()}',
      mode: FileMode.append,
    );
    if (extra.isEmpty || extra == '_x100') {
      File(p.join(dir.path, 'nomi.txt')).writeAsStringSync(
        '== $nome\n${tappableNames(t).map((n) => '  «$n»\n').join()}',
        mode: FileMode.append,
      );
    }
  }
}

typedef Scena = ({String id, int n, Future<void> Function(Ctx c) prepara});

// ---------------------------------------------------------------- scene

Future<void> _oggi(Ctx c) => c.vai('Home');

Future<void> _progressi(Ctx c) async {
  await c.vai('Home');
  await c.scorri(c.formato.logico.width < 700 ? 1000 : 0);
}

Future<void> _esami(Ctx c) async {
  await c.vai('Esami');
  // la scheda resta quella dell'ultima visita (es. «Medie» del formato
  // precedente): si riparte da «Da sostenere»
  if (_testo('Da sostenere').evaluate().isNotEmpty) {
    await c.tocca(_testo('Da sostenere'));
  }
  // schermo largo: l'elenco a sinistra e la prova scelta a destra
  if (c.formato.logico.width >= 700) {
    await c.tocca(_testo('Algoritmi e strutture dati'));
  }
}

Future<void> _esamiSostenuti(Ctx c) async {
  await c.vai('Esami');
  await c.tocca(_testo('Sostenuti'));
}

/// Impostazioni all'inizio della sezione Aspetto (tema chiaro, scuro, sistema).
Future<void> _impostazioniAspetto(Ctx c) async {
  await c.vai('Impostazioni');
  if (c.formato.logico.width >= 700) return;
  for (
    var dy = 600.0;
    dy < 3000 && _testo('Sistema').evaluate().isEmpty;
    dy += 300
  ) {
    await c.scorri(dy);
  }
  final e = _testo('Sistema').evaluate();
  if (e.isNotEmpty) {
    await Scrollable.ensureVisible(e.first, alignment: 0.15);
    await c.attendi(giri: 6);
  }
}

Future<void> _medie(Ctx c) async {
  await c.vai('Esami');
  await c.tocca(_testo('Medie'));
}

Future<void> _prova(Ctx c) async {
  if (c.formato.logico.width < 700) {
    final id = await c.t.runAsync(() async {
      final corsi = await c.s.courses.all();
      final corso = corsi.firstWhere(
        (x) => x.name == 'Algoritmi e strutture dati',
      );
      return (await c.s.exams.finalOf(corso.id!))!.id!;
    });
    await c.apri(ExamDetailScreen(examId: id!), sezione: 'Esami');
  } else {
    await c.vai('Esami');
    await c.tocca(_testo('Algoritmi e strutture dati'));
  }
}

Future<void> _studioArgomenti(Ctx c) async {
  await c.vai('Studio');
  await c.tocca(_testo('Argomenti'));
}

Future<void> _studioSessioni(Ctx c) async {
  await c.vai('Studio');
  await c.tocca(_testo('Sessioni Studio'));
}

Future<void> _studioStatistiche(Ctx c) async {
  await c.vai('Studio');
  await c.tocca(_testo('Statistiche'));
  // telefono: dalle card dei totali ai grafici
  if (c.formato.logico.width < 700) await c.scorri(1550);
}

Future<void> _libri(Ctx c) => c.vai('Libri');

Future<void> _collegamenti(Ctx c) => c.vai('Collegamenti');

Future<void> _collegamentiAi(Ctx c) async {
  await c.vai('Collegamenti');
  // dalla trascrizione (Whisper, Nemotron) alle AI di riferimento
  await c.scorri(2700);
}

Future<void> _impostazioni(Ctx c) async {
  await c.vai('Impostazioni');
  // telefono: da «Contrasto» in giù (in cima c'è il percorso)
  if (c.formato.logico.width < 700) await c.scorri(1450);
}

/// Registrazione in corso con il testo dal vivo: audio finto a pezzi di
/// 100 ms (come il microfono vero) e frasi del riconoscitore.
Future<void> _registra(Ctx c) async {
  // ignore: avoid_print
  print('registra: inizio');
  final corso = (await c.t.runAsync(() async {
    final corsi = await c.s.courses.all();
    return corsi.firstWhere((x) => x.name == 'Algoritmi e strutture dati');
  }))!;
  await c.riparti();
  await c.apri(RecorderScreen(initialCourse: corso));
  final rec = c.s.recorder;
  unawaited(() async {
    final ext = await rec.extension(corso);
    final path = await c.s.notes.newRecordingPath(corso, DateTime.now(), ext);
    await rec.start(
      path,
      course: corso.name,
      courseId: corso.id,
      language: 'it',
    );
  }());
  // ignore: avoid_print
  print('registra: avviata');
  for (var i = 0; i < 100 && !rec.active; i++) {
    await c.attendi(giri: 1);
  }
  // ignore: avoid_print
  print('registra: attesa finita, attiva=${rec.active}');
  final r = math.Random(5);
  // audio a pezzi di un secondo (pochi gestori da smaltire) e, alla fine,
  // a pezzi di 100 ms per la forma d'onda dal vivo
  void grosso(int secondi, double ampiezza) {
    final b = ByteData(32000 * secondi);
    for (var i = 0; i < 16000 * secondi; i++) {
      b.setInt16(
        i * 2,
        ((r.nextDouble() * 2 - 1) * ampiezza * 32767).round(),
        Endian.little,
      );
    }
    c.fakes.mic.pcm.add(b.buffer.asUint8List());
  }

  Future<void> audio(int pezzi, double base) async {
    for (var i = 0; i < pezzi; i += 1) {
      final onda = 0.5 + 0.5 * math.sin(i / 3.0) * math.cos(i / 11.0);
      c.fakes.mic.feed(
        r,
        chunks: 1,
        amplitude: (base * (0.25 + 0.75 * onda)).clamp(0.02, 0.9),
      );
    }
    await c.t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 4)),
    );
  }

  final frasi = [for (final sgm in kLezioneAvl.segmenti.take(5)) sgm.$2];
  for (final fr in frasi) {
    // ignore: avoid_print
    print('registra: frase');
    grosso(42, 0.3);
    await c.t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await c.t.runAsync(() => c.channels.speechEvent('result', fr));
    await c.attendi(giri: 2);
  }
  grosso(15, 0.3);
  await c.t.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 40)),
  );
  await c.t.runAsync(
    () => c.channels.speechEvent(
      'partial',
      'Il caso sinistra-sinistra si risolve con una rotazione a destra sul nodo',
    ),
  );
  // l'ultimo tratto, pezzo per pezzo, per la forma d'onda sotto il tempo
  for (var i = 0; i < 90; i++) {
    await audio(1, 0.15 + 0.5 * ((i * 7) % 13) / 13);
  }
  c.fakes.mic.feed(r, chunks: 1, amplitude: 0.3);
  await c.attendi(giri: 6);
  await c.scatta('registra', 6);
  // la scheda del testo dal vivo, sotto i comandi
  await c.scorri(c.formato.logico.height < 1200 ? 760 : 0);
  await c.scatta('registra_testo', 7);
  await _registraFine(c);
  c.giaScattato = true;
}

Future<void> _registraFine(Ctx c) async {
  final rec = c.s.recorder;
  // ignore: avoid_print
  print('registra: chiusura, attiva=${rec.active} saving=${rec.saving}');
  if (rec.active) {
    await c.pilota(() async {
      final take = await rec.stop();
      // ignore: avoid_print
      print('registra: fermata');
      if (take != null) {
        unawaited(take.live?.close());
        await take.session.delete();
      }
    });
    await c.attendi(giri: 6);
    // ignore: avoid_print
    print('registra: chiusa, attiva=${rec.active} saving=${rec.saving}');
  }
}

/// File [cartella] del corso [corso] il cui nome contiene [parte].
Future<(Course, NoteFile)> _file(
  Ctx c,
  String corso,
  NoteFolder cartella, {
  String parte = '',
  int numero = 0,
}) async {
  final r = await c.t.runAsync(() async {
    final corsi = await c.s.courses.all();
    final co = corsi.firstWhere((x) => x.name == corso);
    final elenco = (await c.s.notes.list(co))[cartella] ?? const <NoteFile>[];
    final scelti = [
      for (final f in elenco)
        if (f.name.contains(parte)) f,
    ]..sort((a, b) => b.name.compareTo(a.name));
    return (co, scelti[numero]);
  });
  return r!;
}

/// Nasconde il messaggio «Riproduzione non disponibile» del lettore (nei
/// test non c'è il motore audio): il testo si svuota nell'albero di
/// disposizione.
void _nascondiAvviso(Ctx c) {
  void visita(RenderObject o) {
    // italiano e inglese (screenshot con l'interfaccia in inglese)
    final testo = o is RenderParagraph ? o.text.toPlainText() : '';
    if (o is RenderParagraph &&
        (testo.contains('non disponibile in questo ambiente') ||
            testo.contains('not available in this environment'))) {
      o.text = const TextSpan(text: '');
    }
    o.visitChildren(visita);
  }

  visita(RendererBinding.instance.renderViews.first);
}

Future<void> _lezione(Ctx c) async {
  final (corso, file) = await _file(
    c,
    'Algoritmi e strutture dati',
    NoteFolder.recordings,
    parte: kLezioneAvl.quando.day.toString().padLeft(2, '0'),
  );
  await c.apri(
    RecordingPlayerScreen(course: corso, file: file.file),
    sezione: 'Registra',
  );
  for (var i = 0; i < 60; i++) {
    await c.t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await c.t.pump(const Duration(milliseconds: 500));
  }
  _nascondiAvviso(c);
  await c.attendi(giri: 2);
}

Future<void> _appunti(Ctx c) async {
  final (corso, file) = await _file(
    c,
    'Algoritmi e strutture dati',
    NoteFolder.notes,
    parte: 'AVL',
  );
  await c.apri(
    NoteViewerScreen(
      course: corso,
      note: file,
      // telefono: la barra del titolo non ha posto per titolo e ricerca
      query: c.formato.logico.width < 700 ? null : 'rotazion',
    ),
    sezione: 'Registra',
  );
}

Future<void> _corso(Ctx c) async {
  final (corso, _) = await _file(
    c,
    'Algoritmi e strutture dati',
    NoteFolder.notes,
    parte: 'AVL',
  );
  await c.apri(CourseNotesScreen(course: corso), sezione: 'Registra');
}

/// Primo avvio: aspetto, ricerca dell'ateneo e scelta del corso (catalogo
/// vero dell'app, nessun profilo).
Future<void> _onboarding(Ctx c) async {
  await c.attendi(giri: 20);
  await c.scatta('onboarding_aspetto', 20);
  // schermo basso o testo grande: «Continua» è sotto la piega (nei giri di
  // design questo stesso fatto è un risultato, vedi la foto 20)
  if (_testo('Continua').evaluate().isEmpty) {
    await c.t.scrollUntilVisible(
      _testo('Continua'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await c.attendi(giri: 4);
    await c.scatta('onboarding_aspetto_fondo', 27);
  }
  await c.tocca(_testo('Continua'));
  await c.t.enterText(find.byKey(const Key('onboarding-search')), 'Milano');
  await c.attendi(giri: 10);
  await c.scatta('onboarding_ateneo', 21);
  await c.t.enterText(find.byKey(const Key('onboarding-search')), 'Torino');
  await c.attendi(giri: 8);
  await c.tocca(_testo('Politecnico di Torino'));
  await c.attendi(giri: 10);
  await c.tocca(_testo('Laurea (triennale)'));
  await c.attendi(giri: 14);
  await c.t.enterText(find.byType(TextField).first, 'Informatica');
  await c.attendi(giri: 10);
  await c.scatta('onboarding_corso', 22);
}

/// Comandi che devono stare sullo schermo senza scorrere (gruppi: basta
/// uno dei tasti del gruppo, es. quello della card o quello della barra).
const _comandiSempreVisibili = <List<String>>[
  ['focus-pause', 'focus-resume'],
  ['focus-skip-break'],
  ['focus-stop'],
  ['recorder-record'],
  ['recorder-mark'],
  ['recorder-save'],
  [
    'stopwatch-pause',
    'stopwatch-start',
    'session-bar-pause',
    'session-bar-resume',
  ],
  ['stopwatch-save', 'session-bar-save'],
  ['onboarding-language'],
  ['onboarding-appearance-next'],
];

/// Tempo di timer, cronometro e registrazione (gruppi come sopra).
const _timerSempreInteri = <List<String>>[
  ['focus-ring'],
  ['recorder-time'],
  ['stopwatch-time', 'session-bar-time'],
];

/// Sessione Focus a 23 minuti da una sessione di 60.
Future<void> _focus(Ctx c) => _focusIn(c, 'focus', 12);

/// Giri di design: la stessa sessione in pausa (Riprendi).
Future<void> _focusPausa(Ctx c) => _focusIn(c, 'focus_pausa', 27, pausa: true);

/// Giri di design: durante la pausa di 5 minuti (Salta pausa).
Future<void> _focusRiposo(Ctx c) =>
    _focusIn(c, 'focus_riposo', 28, offset: const Duration(minutes: 26));

Future<void> _focusIn(
  Ctx c,
  String id,
  int n, {
  bool pausa = false,
  Duration offset = const Duration(minutes: 23, seconds: 12),
}) async {
  final corso = (await c.t.runAsync(() async {
    final corsi = await c.s.courses.all();
    return corsi.firstWhere((x) => x.name == 'Algoritmi e strutture dati');
  }))!;
  await c.riparti();
  unawaited(
    c.s.focus.start(
      const FocusSettings(minutes: 60, breakEvery: 25, breakMinutes: 5),
      FocusLink(
        courseId: corso.id,
        label: 'Algoritmi e strutture dati · Alberi AVL',
        activity: ActivityType.theory,
      ),
    ),
  );
  await c.attendi(giri: 10);
  c.fakes.clockOffset = offset;
  unawaited(openFocusScreen(appNavigatorKey.currentContext!));
  await c.attendi(giri: 10);
  await c.t.pump(const Duration(seconds: 2));
  if (pausa) {
    c.s.focus.pause();
    await c.attendi(giri: 4);
  }
  await c.scatta(id, n);
  c.giaScattato = true;
  await c.pilota(() => c.s.focus.discard());
  c.fakes.clockOffset = Duration.zero;
  await c.riparti();
}

/// Giri di design: «Segna come…» su una prova prenotata (foglio degli stati),
/// poi «Sostenuto» (finestra dell'esito con il voto).
Future<void> _esameVoto(Ctx c) async {
  final esame = (await c.t.runAsync(() async {
    final corsi = await c.s.courses.all();
    final corso = corsi.firstWhere(
      (x) => x.name == 'Algoritmi e strutture dati',
    );
    return c.s.exams.finalOf(corso.id!);
  }))!;
  await c.apri(ExamDetailScreen(examId: esame.id!), sezione: 'Esami');
  final ctx = c.t.element(find.byType(ExamDetailScreen));
  unawaited(changeExamStatus(ctx, esame));
  await c.attendi(giri: 10);
  await c.scatta('esame_stato', 24);
  await c.tocca(find.byKey(const ValueKey('status-taken')));
  await c.scatta('esame_voto', 25);
  c.giaScattato = true;
  await c.riparti();
}

/// Giri di design: Studio → Sessioni con il timer (scelta rapida Pomodoro).
Future<void> _studioTimer(Ctx c) async {
  StudySessionsTab.clock.value = StudyClock.timer;
  try {
    await _studioSessioni(c);
    await c.scatta('studio_timer', 26);
    c.giaScattato = true;
  } finally {
    StudySessionsTab.clock.value = StudyClock.stopwatch;
  }
}

/// Giri di design: cronometro in corso da 42 minuti, Sessioni Studio dall'alto
/// (la card del cronometro è in fondo: compare la barra con i comandi).
Future<void> _cronometro(Ctx c) async {
  final sw = StudyTimer.instance;
  StudySessionsTab.clock.value = StudyClock.stopwatch;
  sw.putBack(
    StudySession(
      start: DateTime.now().subtract(const Duration(minutes: 42)),
      durationMinutes: 42,
    ),
  );
  sw.start();
  try {
    await _studioSessioni(c);
    await c.attendi(giri: 6);
    await c.scatta('cronometro', 29);
    c.giaScattato = true;
  } finally {
    sw.reset();
  }
}

/// Giri di design: la lezione che suona in Registra mentre si guarda Studio
/// (desktop): il riquadro «In riproduzione» sopra le schermate (D9). Nelle
/// prove il lettore vero non c'è: si accende la sua voce nel riquadro.
Future<void> _riproduzione(Ctx c) async {
  await _lezione(c);
  final presenza = find.byType(PlaybackPresence);
  if (presenza.evaluate().isEmpty) return;
  final entry = c.t.widget<PlaybackPresence>(presenza.first).entry!;
  entry
    ..setTotal(const Duration(hours: 1, minutes: 38, seconds: 12))
    ..setPosition(const Duration(minutes: 41, seconds: 22))
    ..playing.value = true;
  try {
    c.sezione('Studio');
    await c.attendi(giri: 10);
    await c.scatta('riproduzione', 30);
    entry.playing.value = false;
    await c.attendi(giri: 4);
    await c.scatta('riproduzione_pausa', 31);
    c.giaScattato = true;
  } finally {
    entry.playing.value = false;
  }
}

List<Scena> _scene(Formato f) {
  final tutte = <Scena>[
    (id: 'oggi', n: 1, prepara: _oggi),
    (id: 'progressi', n: 2, prepara: _progressi),
    (id: 'esami', n: 3, prepara: _esami),
    (id: 'medie', n: 4, prepara: _medie),
    (id: 'esami_sostenuti', n: 18, prepara: _esamiSostenuti),
    (id: 'impostazioni_aspetto', n: 19, prepara: _impostazioniAspetto),
    (id: 'prova', n: 5, prepara: _prova),
    (id: 'lezione', n: 8, prepara: _lezione),
    (id: 'appunti', n: 9, prepara: _appunti),
    (id: 'studio_argomenti', n: 10, prepara: _studioArgomenti),
    (id: 'studio_statistiche', n: 11, prepara: _studioStatistiche),
    (id: 'studio_sessioni', n: 23, prepara: _studioSessioni),
    (id: 'focus', n: 12, prepara: _focus),
    (id: 'libri', n: 13, prepara: _libri),
    (id: 'collegamenti', n: 14, prepara: _collegamenti),
    (id: 'collegamenti_ai', n: 15, prepara: _collegamentiAi),
    (id: 'impostazioni', n: 16, prepara: _impostazioni),
    (id: 'corso', n: 17, prepara: _corso),
    if (_giroDesign) ...[
      (id: 'esame_voto', n: 24, prepara: _esameVoto),
      (id: 'studio_timer', n: 26, prepara: _studioTimer),
      (id: 'focus_pausa', n: 27, prepara: _focusPausa),
      (id: 'focus_riposo', n: 28, prepara: _focusRiposo),
      (id: 'cronometro', n: 29, prepara: _cronometro),
      (id: 'riproduzione', n: 30, prepara: _riproduzione),
    ],
    // 'registra' (6 e 7) per ultima: la registrazione in corso si scarta
    (id: 'registra', n: 6, prepara: _registra),
  ];
  const telefonoStore = {
    'oggi', 'esami', 'medie', 'lezione', 'appunti', 'studio_argomenti', //
    'libri', 'collegamenti', 'registra',
  };
  const perFormato = <String, Set<String>>{
    'tablet': {'oggi', 'esami', 'studio_argomenti', 'libri'},
    'desktop': {'oggi', 'esami', 'lezione', 'appunti', 'studio_statistiche'},
    'play_chromebook': {
      'oggi',
      'esami',
      'lezione',
      'appunti',
      'studio_statistiche',
    },
    'play_telefono': telefonoStore,
    'iphone': telefonoStore,
    'mac': {'oggi', 'esami', 'lezione', 'appunti', 'studio_statistiche'},
    'play_tablet': {
      'oggi',
      'esami',
      'lezione',
      'appunti',
      'studio_statistiche',
      'libri',
    },
  };
  // giri di design: tutte le scene in ogni formato
  final scelte = _giroDesign ? null : perFormato[f.nome];
  return [
    for (final sc in tutte)
      if (scelte == null || scelte.contains(sc.id)) sc,
  ];
}

// ------------------------------------------------------------------ test

SemanticsHandle? _semantica;

void _chiudiSemantica() {
  _semantica?.dispose();
  _semantica = null;
}

/// Margini di sistema e «riduci animazioni» dei giri di design.
void _vistaDesign(WidgetTester t, Formato f) {
  // la scala del testo si sceglie dentro la prova: tolta anche se si ferma
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  // i controlli del kit leggono l'albero del lettore di schermo (chiuso a
  // fine prova da _chiudiSemantica: un addTearDown arriva troppo tardi)
  if (_giroDesign) _semantica ??= t.ensureSemantics();
  if (_margini) {
    final m = FakeViewPadding(top: 24 * f.dpr, bottom: 48 * f.dpr);
    t.view.padding = m;
    t.view.viewPadding = m;
  }
  if (_senzaAnimazioni) {
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
}

/// Testo da cercare: in inglese quello tradotto dal testo italiano [it].
Finder _testo(String it) => find.text(AppLang.recordPairs?[it] ?? it);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = _attivo ? null : 'serve UNINOTES_SCREENSHOT=1';

  setUpAll(() async {
    if (!_attivo && _video.isEmpty) return;
    await _caricaFont();
    Intl.defaultLocale = 'it_IT';
    await initializeDateFormatting('it_IT');
    // UNINOTES_SCREENSHOT_LINGUA=en: interfaccia in inglese (controllo dei
    // testi tradotti e delle scritte troppo lunghe)
    if (Platform.environment['UNINOTES_SCREENSHOT_LINGUA'] == 'en') {
      AppLang.recordPairs = {};
      await AppLang.apply(AppLanguage.en);
    }
  });

  for (final formato in [
    _telefono,
    _tablet,
    _desktop,
    ..._formatiStore,
    _esplora,
    _a55,
    _piccolo,
    _orizzontale,
    _stretto,
    _basso,
  ]) {
    if (formato == _esplora && _formato != 'esplora') continue;
    if (formato == _a55 && _formato != 'a55') continue;
    if (formato == _piccolo && _formato != 'piccolo') continue;
    if (formato == _orizzontale && _formato != 'orizzontale') continue;
    if (formato == _stretto && _formato != 'stretto') continue;
    if (formato == _basso && _formato != 'basso') continue;
    if (_formato.isNotEmpty && !formato.nome.contains(_formato)) continue;
    testWidgets(
      'screenshot ${formato.nome}',
      (t) async {
        t.view.physicalSize = Size(
          formato.logico.width * formato.dpr,
          formato.logico.height * formato.dpr,
        );
        t.view.devicePixelRatio = formato.dpr;
        addTearDown(t.view.reset);
        // Windows e macOS: una pila di pagine per sezione, come nell'app
        // (decisione C-4); i formati Android e iOS restano senza
        if (formato.piattaforma case 'windows' || 'macos') {
          AppShell.sectionNavigatorsOverride = true;
          addTearDown(() => AppShell.sectionNavigatorsOverride = null);
        }
        _vistaDesign(t, formato);
        final tmp = await t.runAsync(
          () => Directory.systemTemp.createTemp('portfolio_'),
        );
        final fakes = MonkeyFakes();
        final db = await t.runAsync(AppDatabase.openInMemory);
        final s = (await t.runAsync(
          () => monkeyServices(
            db!,
            tmp!,
            fakes: fakes,
            options: MonkeyOptions(
              platform: formato.piattaforma,
              liveSpeech: true,
            ),
          ),
        ))!;
        await t.runAsync(
          () => switch (_dati) {
            'reale' => riempiReale(s),
            'pesante' => riempiReale(s, voci: 600),
            'vuoto' => riempiVuoto(s),
            _ => riempiPortfolio(s),
          },
        );
        final channels = MonkeyChannels(tmp!)..speech = true;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.allMessagesHandler = channels.handle;
        addTearDown(() => messenger.allMessagesHandler = null);
        StudyScreen.initialTab = 0;

        final key = GlobalKey();
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: UniversityNotesApp(services: s),
          ),
        );
        final c = Ctx(t, s, key, formato, _uscita, channels, fakes);
        await c.attendi(giri: 20);

        for (final scala in _scale.isEmpty ? const [0.0] : _scale) {
          if (scala > 0) {
            t.platformDispatcher.textScaleFactorTestValue = scala;
            c.extra = '_x${(scala * 100).round()}';
            await c.attendi(giri: 6);
          }
          for (final tema in const ['chiaro', 'scuro']) {
            await c.imposta(tema);
            for (final sc in _scene(formato)) {
              final nome = '${sc.n}_${sc.id}_${formato.nome}_$tema${c.extra}';
              if (_solo.isNotEmpty && !_solo.split('|').any(nome.contains)) {
                continue;
              }
              c.giaScattato = false;
              if (_giroDesign) {
                try {
                  await sc.prepara(c);
                } catch (e) {
                  // ignore: avoid_print
                  print('SCENA NON RIUSCITA: $nome: $e');
                }
              } else {
                await sc.prepara(c);
              }
              if (!c.giaScattato) await c.scatta(sc.id, sc.n);
              c.s.selectYear(2);
            }
          }
        }
        t.platformDispatcher.clearTextScaleFactorTestValue();
        _chiudiSemantica();

        // chiusura: nessun timer o servizio vivo
        await _registraFine(c);
        StudyTimer.instance.reset();
        for (final cl in s.clouds) {
          cl.stopAutoSync();
        }
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 1));
        await t.runAsync(s.database.close);
        await t.runAsync(() async {
          try {
            await tmp.delete(recursive: true);
          } catch (_) {}
        });
      },
      skip: skip != null,
      timeout: const Timeout(Duration(minutes: 20)),
    );
    // negli store bastano le schermate principali (l'onboarding ha già i suoi formati)
    if (formato == _esplora || _formatiStore.contains(formato)) continue;
    testWidgets(
      'onboarding ${formato.nome}',
      (t) async {
        t.view.physicalSize = Size(
          formato.logico.width * formato.dpr,
          formato.logico.height * formato.dpr,
        );
        t.view.devicePixelRatio = formato.dpr;
        addTearDown(t.view.reset);
        final tmp = await t.runAsync(
          () => Directory.systemTemp.createTemp('portfolio_onb_'),
        );
        final db = await t.runAsync(AppDatabase.openInMemory);
        final settings = SettingsRepository(db!);
        final assets = <String, String>{
          'assets/database/universita.json': File(
            'assets/database/universita.json',
          ).readAsStringSync(),
          'assets/database/indice_corsi.json': File(
            'assets/database/indice_corsi.json',
          ).readAsStringSync(),
        };
        final s = AppServices(
          db,
          catalog: fakeCatalog(settings, assets: assets, cacheDir: tmp),
        );
        final channels = MonkeyChannels(tmp!);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.allMessagesHandler = channels.handle;
        addTearDown(() => messenger.allMessagesHandler = null);
        final fakes = MonkeyFakes();
        _vistaDesign(t, formato);
        for (final scala in _scale.isEmpty ? const [0.0] : _scale) {
          if (scala > 0) t.platformDispatcher.textScaleFactorTestValue = scala;
          for (final tema in const ['chiaro', 'scuro']) {
            s.themeMode.value = tema == 'scuro'
                ? ThemeMode.dark
                : ThemeMode.light;
            final key = GlobalKey();
            await t.pumpWidget(
              RepaintBoundary(
                key: key,
                child: UniversityNotesApp(services: s),
              ),
            );
            final c = Ctx(t, s, key, formato, _uscita, channels, fakes)
              ..tema = tema
              ..extra = scala > 0 ? '_x${(scala * 100).round()}' : '';
            if (_giroDesign) {
              try {
                await _onboarding(c);
              } catch (e) {
                // ignore: avoid_print
                print('SCENA NON RIUSCITA: onboarding_${c.tema}${c.extra}: $e');
                await c.scatta('onboarding_errore', 29);
              }
            } else {
              await _onboarding(c);
            }
            await t.pumpWidget(const SizedBox());
          }
        }
        t.platformDispatcher.clearTextScaleFactorTestValue();
        _chiudiSemantica();
        await t.pump(const Duration(seconds: 1));
        await t.runAsync(s.database.close);
        await t.runAsync(() async {
          try {
            await tmp.delete(recursive: true);
          } catch (_) {}
        });
      },
      skip: skip != null,
      timeout: const Timeout(Duration(minutes: 20)),
    );
  }
  _testVideo();
}

// ------------------------------------------------------------------ video
//
// Video di presentazione per gli store: l'app vera (stessi widget e dati di
// prova degli screenshot) ripresa a 30 fotogrammi al secondo mentre un
// copione la usa. Didascalie, cerchio dei tocchi e cartelli sono disegnati
// sopra l'app nello stesso albero (font IBM Plex dell'app).
//
//   $env:UNINOTES_VIDEO='it'   # oppure 'en' (lingua delle didascalie)
//   $env:UNINOTES_VIDEO_FORMATO='desktop'   # oppure 'android', 'iphone'
//   & D:\tools\flutter\bin\flutter.bat test --no-pub test/screenshot/portfolio_screenshot_test.dart --plain-name video
//
// Fotogrammi in build/video/<formato>_<lingua>/<parte>/f00000.png; il
// montaggio (ffmpeg) è in privato/store/monta_video.py.

final _video = Platform.environment['UNINOTES_VIDEO'] ?? '';
final _videoFormato =
    Platform.environment['UNINOTES_VIDEO_FORMATO'] ?? 'desktop';

const _testi = <String, Map<String, String>>{
  'it': {
    'titolo': 'Tutta l\u2019università in un\u2019app',
    'scegli': 'Scegli ateneo e corso: il piano di studi è già pronto',
    'home': 'Il tuo percorso, a colpo d\u2019occhio',
    'registra': 'Registra la lezione: il testo compare mentre parli',
    'lezione': 'Lezioni trascritte, sul tuo dispositivo',
    'appunti': 'Cerca in tutti i tuoi appunti',
    'medie': 'Esami, medie e base di laurea',
    'libri': 'I libri di ogni insegnamento',
    'studio': 'Sessioni di studio e statistiche',
    'cloud': 'Niente account, niente pubblicità · OneDrive e Google Drive',
    'fine1': 'Gratis',
    'fine2': 'Windows · Mac · Android · iPhone',
  },
  'en': {
    'titolo': 'Your whole university life in one app',
    'scegli': 'Pick your university and degree: your study plan is ready',
    'home': 'Your progress at a glance',
    'registra': 'Record lectures: the transcript appears as you speak',
    'lezione': 'Lectures transcribed on your device',
    'appunti': 'Search across all your notes',
    'medie': 'Exams, averages and graduation score',
    'libri': 'Textbooks for every course',
    'studio': 'Study sessions and statistics',
    'cloud': 'No account, no ads · OneDrive and Google Drive',
    'fine1': 'Free',
    'fine2': 'Windows · Mac · Android · iPhone',
  },
};

String _t(String k) => _testi[_video]?[k] ?? _testi['it']![k]!;

final _didascalia = ValueNotifier<String?>(null);
final _tocco = ValueNotifier<(Offset, bool)?>(null);
final _cartello = ValueNotifier<Widget?>(null);
final _opacitaCartello = ValueNotifier<double>(1);

const _blu1 = Color(0xFF0E3B80);
const _blu2 = Color(0xFF1783F9);

/// Strato sopra l'app: didascalia, cerchio del tocco, cartello a schermo pieno.
class _Sopra extends StatelessWidget {
  const _Sopra({required this.child, required this.grande});
  final Widget child;
  final bool grande;

  @override
  Widget build(BuildContext context) {
    final fs = grande ? 30.0 : 22.0;
    return Directionality(
      // (TextDirection senza prefisso è quello di intl)
      textDirection: ui.TextDirection.ltr,
      child: Stack(
        fit: StackFit.expand,
        children: [
          child,
          IgnorePointer(
            child: ValueListenableBuilder<(Offset, bool)?>(
              valueListenable: _tocco,
              builder: (_, v, _) {
                if (v == null) return const SizedBox.shrink();
                final (o, premuto) = v;
                final r = premuto ? 22.0 : 30.0;
                return Stack(
                  children: [
                    Positioned(
                      left: o.dx - r,
                      top: o.dy - r,
                      child: Container(
                        width: r * 2,
                        height: r * 2,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _blu2.withValues(alpha: premuto ? 0.45 : 0.25),
                          border: Border.all(color: Colors.white, width: 3),
                          boxShadow: const [
                            BoxShadow(color: Color(0x55000000), blurRadius: 12),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          IgnorePointer(
            child: ValueListenableBuilder<String?>(
              valueListenable: _didascalia,
              builder: (_, testo, _) {
                if (testo == null) return const SizedBox.shrink();
                return Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: EdgeInsets.only(
                      bottom: grande ? 44 : 36,
                      left: 24,
                      right: 24,
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xEE0B1F3A),
                        borderRadius: BorderRadius.circular(40),
                        boxShadow: const [
                          BoxShadow(color: Color(0x66000000), blurRadius: 18),
                        ],
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: grande ? 34 : 22,
                          vertical: grande ? 16 : 12,
                        ),
                        child: Text(
                          testo,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: 'IBMPlexSans',
                            fontSize: fs,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                            decoration: TextDecoration.none,
                            height: 1.25,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          ValueListenableBuilder<Widget?>(
            valueListenable: _cartello,
            builder: (_, w, _) {
              if (w == null) return const SizedBox.shrink();
              return ValueListenableBuilder<double>(
                valueListenable: _opacitaCartello,
                builder: (_, o, _) => Opacity(opacity: o, child: w),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Cartello di apertura o chiusura: sfondo blu, logo nel riquadro bianco, testi.
Widget _cartelloLogo(
  ui.Image logo,
  String riga1,
  String riga2, {
  required bool grande,
}) {
  final lato = grande ? 260.0 : 200.0;
  TextStyle st(double s, FontWeight w, Color c) => TextStyle(
    fontFamily: 'IBMPlexSans',
    fontSize: s,
    fontWeight: w,
    color: c,
    decoration: TextDecoration.none,
    height: 1.2,
  );
  return DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [_blu1, _blu2],
      ),
    ),
    child: Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: lato,
              height: lato,
              padding: EdgeInsets.all(lato * 0.1),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(lato * 0.22),
                boxShadow: const [
                  BoxShadow(color: Color(0x55000000), blurRadius: 30),
                ],
              ),
              child: RawImage(image: logo, fit: BoxFit.contain),
            ),
            SizedBox(height: grande ? 40 : 30),
            // sempre su una riga (a 360 dp logici 72 pt sfioravano il bordo)
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                'UniNotes',
                maxLines: 1,
                softWrap: false,
                style: st(grande ? 104 : 72, FontWeight.w700, Colors.white),
              ),
            ),
            SizedBox(height: grande ? 14 : 10),
            Text(
              riga1,
              textAlign: TextAlign.center,
              style: st(grande ? 44 : 30, FontWeight.w600, Colors.white),
            ),
            SizedBox(height: grande ? 12 : 10),
            Text(
              riga2,
              textAlign: TextAlign.center,
              style: st(
                grande ? 30 : 22,
                FontWeight.w400,
                const Color(0xFFD6E8FF),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class Regia {
  Regia(this.c, this.cartella);
  final Ctx c;
  final Directory cartella;
  int n = 0;
  WidgetTester get t => c.t;

  /// Scene riprese: nome e primo fotogramma ('' = fine della scena prima).
  final scene = <(String, int)>[];

  /// Inizio di una scena; la didascalia si stampa sui fotogrammi solo con
  /// UNINOTES_VIDEO_DIDASCALIE=1 (di solito le aggiunge il montaggio).
  void segna(String nome) {
    scene.add((nome, n));
    if (Platform.environment['UNINOTES_VIDEO_DIDASCALIE'] == '1') {
      _didascalia.value = nome.isEmpty ? null : _t(nome);
    }
  }

  /// Scrive scene.json: per ogni scena il primo e l'ultimo fotogramma.
  void chiudi() {
    final out = <Map<String, Object>>[];
    for (var i = 0; i < scene.length; i++) {
      final (nome, da) = scene[i];
      if (nome.isEmpty) continue;
      final a = i + 1 < scene.length ? scene[i + 1].$2 : n;
      out.add({'scena': nome, 'da': da, 'a': a});
    }
    cartella.createSync(recursive: true);
    File(p.join(cartella.path, 'scene.json'))
        .writeAsStringSync(jsonEncode(out));
  }

  Future<void> cattura() async {
    await t.runAsync(() async {
      final b =
          c.key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final img = await b.toImage(pixelRatio: c.formato.dpr);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      cartella.createSync(recursive: true);
      File(p.join(cartella.path, 'f${(n++).toString().padLeft(5, '0')}.png'))
          .writeAsBytesSync(bytes!.buffer.asUint8List());
      img.dispose();
    });
  }

  /// Riprende [secondi] di app che vive (30 fotogrammi al secondo); [ogni]
  /// viene chiamata prima di ogni fotogramma.
  Future<void> gira(
    double secondi, {
    FutureOr<void> Function(int i)? ogni,
  }) async {
    final k = (secondi * 30).round();
    for (var i = 0; i < k; i++) {
      if (ogni != null) await ogni(i);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 3)),
      );
      await t.pump(const Duration(microseconds: 33333));
      await cattura();
    }
  }

  /// Tocco visibile: il cerchio compare, si «preme», poi sparisce.
  Future<void> tocca(Finder f, {bool premi = true, double dopo = 0.5}) async {
    expect(f, findsWidgets, reason: 'elemento da toccare non trovato');
    final centro = t.getCenter(f.first);
    _tocco.value = (centro, false);
    await gira(0.45);
    _tocco.value = (centro, true);
    if (premi) await t.tapAt(centro);
    await gira(0.2);
    _tocco.value = null;
    await gira(dopo);
  }

  /// Testo scritto lettera per lettera.
  Future<void> scrivi(Finder campo, String testo) async {
    for (var i = 1; i <= testo.length; i++) {
      await t.enterText(campo, testo.substring(0, i));
      await gira(0.09);
    }
  }

  Future<void> dissolvi({required bool entra, double secondi = 0.5}) async {
    await gira(
      secondi,
      ogni: (i) {
        final k = (secondi * 30).round();
        final x = (i + 1) / k;
        _opacitaCartello.value = entra ? x : 1 - x;
      },
    );
    if (!entra) _cartello.value = null;
  }
}

Future<ui.Image> _caricaLogo(WidgetTester t) async {
  return (await t.runAsync(() async {
    final bytes = File(
      p.join(
        '..',
        'grafica_play',
        'logo_cappello',
        'logo_cappello_trasparente_4k.png',
      ),
    ).readAsBytesSync();
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 520);
    return (await codec.getNextFrame()).image;
  }))!;
}

/// PC ripreso a 1280x720 logici con fattore 1,5 (= 1920x1080): l'interfaccia
/// si legge meglio in un video che a 1920x1080 con fattore 1.
/// UNINOTES_VIDEO_DPR=2 → 2560x1440 (video di Google Play/YouTube in 2K).
final _desktopVideo = Formato(
  'desktop',
  const Size(1280, 720),
  double.tryParse(Platform.environment['UNINOTES_VIDEO_DPR'] ?? '') ?? 1.5,
  'windows',
);

Formato get _formatoVideo => switch (_videoFormato) {
  'iphone' => _iphone,
  'android' => _play,
  _ => _desktopVideo,
};

Directory _cartellaVideo(String parte) => Directory(
  p.join(
    Directory.current.path,
    'build',
    'video',
    '${_formatoVideo.nome}_$_video',
    parte,
  ),
);

void _imposta(WidgetTester t, Formato f) {
  t.view.physicalSize = Size(f.logico.width * f.dpr, f.logico.height * f.dpr);
  t.view.devicePixelRatio = f.dpr;
  addTearDown(t.view.reset);
}

void _testVideo() {
  final skip = _video.isEmpty;
  final grande = _videoFormato == 'desktop';

  testWidgets(
    'video 1 apertura e primo avvio',
    (t) async {
      final f = _formatoVideo;
      _imposta(t, f);
      final tmp = await t.runAsync(
        () => Directory.systemTemp.createTemp('video_onb_'),
      );
      final db = await t.runAsync(AppDatabase.openInMemory);
      final settings = SettingsRepository(db!);
      final assets = <String, String>{
        'assets/database/universita.json': File(
          'assets/database/universita.json',
        ).readAsStringSync(),
        'assets/database/indice_corsi.json': File(
          'assets/database/indice_corsi.json',
        ).readAsStringSync(),
      };
      final s = AppServices(
        db,
        catalog: fakeCatalog(settings, assets: assets, cacheDir: tmp),
      );
      final channels = MonkeyChannels(tmp!);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.allMessagesHandler = channels.handle;
      addTearDown(() => messenger.allMessagesHandler = null);
      // tema scuro, come le immagini degli store
      s.themeMode.value = ThemeMode.dark;
      final logo = await _caricaLogo(t);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: _Sopra(
            grande: grande,
            child: UniversityNotesApp(services: s),
          ),
        ),
      );
      final c = Ctx(t, s, key, f, _uscita, channels, MonkeyFakes());
      final r = Regia(c, _cartellaVideo('1'));
      await c.attendi(giri: 20);

      r.segna('apertura');
      _opacitaCartello.value = 1;
      _cartello.value = _cartelloLogo(
        logo,
        '',
        '',
        grande: grande,
      ); // testi: li aggiunge il montaggio
      await r.gira(2.4);
      await r.dissolvi(entra: false);
      r.segna('scegli');
      await r.gira(0.6);
      await r.tocca(_testo('Continua'));
      await r.scrivi(find.byKey(const Key('onboarding-search')), 'Torino');
      await r.gira(0.4);
      await r.tocca(_testo('Politecnico di Torino'));
      await r.tocca(_testo('Laurea (triennale)'));
      await r.scrivi(find.byType(TextField).first, 'Informatica');
      await r.gira(1.0);
      r.segna('');
      r.chiudi();

      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
      await t.runAsync(s.database.close);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 30)),
  );

  testWidgets(
    'video 2 funzioni',
    (t) async {
      final f = _formatoVideo;
      _imposta(t, f);
      final tmp = await t.runAsync(
        () => Directory.systemTemp.createTemp('video_'),
      );
      final fakes = MonkeyFakes();
      final db = await t.runAsync(AppDatabase.openInMemory);
      final s = (await t.runAsync(
        () => monkeyServices(
          db!,
          tmp!,
          fakes: fakes,
          options: MonkeyOptions(platform: f.piattaforma, liveSpeech: true),
        ),
      ))!;
      await t.runAsync(() => riempiPortfolio(s));
      final channels = MonkeyChannels(tmp!)..speech = true;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.allMessagesHandler = channels.handle;
      addTearDown(() => messenger.allMessagesHandler = null);
      StudyScreen.initialTab = 0;
      final logo = await _caricaLogo(t);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: _Sopra(
            grande: grande,
            child: UniversityNotesApp(services: s),
          ),
        ),
      );
      final c = Ctx(t, s, key, f, _uscita, channels, fakes);
      final r = Regia(c, _cartellaVideo('2'));
      await c.attendi(giri: 20);
      await c.imposta('scuro');

      // Home
      await c.vai('Home');
      r.segna('home');
      await r.gira(2.4);

      // Registrazione con il testo dal vivo
      final corso = (await t.runAsync(() async {
        final corsi = await s.courses.all();
        return corsi.firstWhere((x) => x.name == 'Algoritmi e strutture dati');
      }))!;
      await c.apri(RecorderScreen(initialCourse: corso));
      r.segna('registra');
      await r.gira(0.3);
      final rec = s.recorder;
      await r.tocca(find.byIcon(Icons.mic), premi: false, dopo: 0);
      unawaited(() async {
        final ext = await rec.extension(corso);
        final path = await s.notes.newRecordingPath(corso, DateTime.now(), ext);
        await rec.start(
          path,
          course: corso.name,
          courseId: corso.id,
          language: 'it',
        );
      }());
      for (var i = 0; i < 100 && !rec.active; i++) {
        await c.attendi(giri: 1);
      }
      if (f.logico.height < 1200) {
        final e = find.byKey(const Key('live-engine')).evaluate();
        if (e.isNotEmpty) {
          await Scrollable.ensureVisible(e.first, alignment: 0.05);
        }
      }
      final rnd = math.Random(5);
      final frasi = [for (final sgm in kLezioneAvl.segmenti.take(2)) sgm.$2];
      for (final fr in frasi) {
        final parole = fr.split(' ');
        var k = 0;
        await r.gira(
          parole.length * 0.1 + 0.3,
          ogni: (i) async {
            for (var j = 0; j < 2; j++) {
              final onda = 0.5 + 0.5 * math.sin((r.n + j) / 3.0);
              c.fakes.mic.feed(
                rnd,
                chunks: 1,
                amplitude: (0.12 + 0.5 * onda).clamp(0.02, 0.9),
              );
            }
            if (i % 3 == 0 && k < parole.length) {
              k++;
              await t.runAsync(
                () =>
                    c.channels.speechEvent('partial', parole.take(k).join(' ')),
              );
            }
          },
        );
        await t.runAsync(() => c.channels.speechEvent('result', fr));
        await r.gira(0.3);
      }
      await _registraFine(c);

      // Lezione trascritta e ricerca negli appunti
      final (corsoL, lezione) = await _file(
        c,
        'Algoritmi e strutture dati',
        NoteFolder.recordings,
        parte: kLezioneAvl.quando.day.toString().padLeft(2, '0'),
      );
      await c.apri(RecordingPlayerScreen(course: corsoL, file: lezione.file));
      for (var i = 0; i < 40; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await t.pump(const Duration(milliseconds: 500));
      }
      _nascondiAvviso(c);
      r.segna('lezione');
      // l'avviso «Riproduzione non disponibile» del banco di prova si toglie a ogni fotogramma
      await r.gira(2.2, ogni: (_) => _nascondiAvviso(c));
      final (corsoA, appunti) = await _file(
        c,
        'Algoritmi e strutture dati',
        NoteFolder.notes,
        parte: 'AVL',
      );
      await c.apri(
        NoteViewerScreen(
          course: corsoA,
          note: appunti,
          query: f.logico.width < 700 ? null : 'rotazion',
        ),
      );
      r.segna('appunti');
      await r.gira(2.2);

      // Esami e medie
      await c.vai('Esami');
      r.segna('medie');
      await r.gira(0.6);
      await r.tocca(_testo('Medie'), dopo: 1.8);

      // Libri
      await c.vai('Libri');
      r.segna('libri');
      await r.gira(2.0);

      // Studio
      await c.vai('Studio');
      r.segna('studio');
      await r.gira(0.5);
      await r.tocca(_testo('Statistiche'), dopo: 1.6);

      // Collegamenti
      await c.vai('Collegamenti');
      r.segna('cloud');
      await r.gira(2.4);
      r.segna('');

      // Chiusura
      r.segna('chiusura');
      _opacitaCartello.value = 0;
      _cartello.value = _cartelloLogo(logo, '', '', grande: grande);
      await r.dissolvi(entra: true);
      await r.gira(2.6);
      r.segna('');
      r.chiudi();

      StudyTimer.instance.reset();
      for (final cl in s.clouds) {
        cl.stopAutoSync();
      }
      _cartello.value = null;
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
      await t.runAsync(s.database.close);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 40)),
  );
}
