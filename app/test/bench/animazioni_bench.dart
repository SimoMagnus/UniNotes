// Misura delle animazioni dell'app per PC (fotogrammi veri, motore vero).
//
// Non è una prova della suite (il nome non finisce con _test.dart) e non
// entra nell'app: è un punto d'ingresso a parte, che parte solo con
// UNINOTES_BENCH=1 e con la cartella dei dati di prova (i dati dell'utente
// non si toccano). Riempie una cartella nuova con i dati fittizi degli
// screenshot (screenshot/portfolio_dati.dart), avvia l'app con il suo main()
// vero, guida da sola i passaggi tipici (sezioni, pagine, fogli, finestre,
// schede, liste che scorrono) e registra i FrameTiming del motore. Alla fine
// scrive le statistiche per scena (JSON e CSV) ed esce.
//
// Uso (PowerShell, da D:\University_Notes\app; mai in debug):
//   flutter build windows --profile -t test/bench/animazioni_bench.dart `
//     --dart-define=UNINOTES_BENCH=1 `
//     --dart-define=UNINOTES_CARTELLA_PROVA=$env:TEMP\uninotes_bench\dati
//   build\windows\x64\runner\Profile\uninotes.exe
// Risultati: %TEMP%\uninotes_bench\risultati_<ora>.json e .csv (il percorso
// esce anche su stdout). La cartella dei dati va svuotata prima di ogni giro.
// Altre opzioni (--dart-define): UNINOTES_BENCH_SCENE=a,b (solo quelle
// scene), UNINOTES_BENCH_TEMA=scuro|chiaro, UNINOTES_BENCH_DIETRO=true
// (finestra lasciata dov'è), UNINOTES_BENCH_SENZA_SVEGLIA=true (senza
// FrameKeepAlive, per il confronto), UNINOTES_BENCH_SEMANTICA=true (accende
// la semantica e controlla ogni aggiornamento come il ponte di accessibilità
// del motore: test/support/controllo_semantica.dart). Con UniNotes già
// aperto la copia unica chiude subito la misura: avviarla con
// `uninotes.exe --disinstalla` (salta solo il blocco nativo; la misura passa
// `const []` a main). Le opzioni del motore si passano anche
// dall'ambiente, senza ricostruire (solo build non release):
// FLUTTER_ENGINE_SWITCHES=1 e FLUTTER_ENGINE_SWITCH_1=<opzione>.
// Il mouse è finto ma si muove come una mano vera (~500 ms prima di ogni
// clic, di ogni pagina aperta o chiusa e di ogni foglio); i fotogrammi del
// movimento sono a parte («<scena> · mouse»). Misure e
// conclusioni del 06/11/2026: docs/personalizzazione.md, «Fluidità sul PC».
import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/feedback/app_modals.dart';
import 'package:university_notes/core/i18n/lang.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/services/test_data_dir.dart';
import 'package:university_notes/features/courses/course_detail_screen.dart';
import 'package:university_notes/features/exams/exam_detail.dart';
import 'package:university_notes/features/exams/exam_form.dart';
import 'package:university_notes/features/notes/course_notes_screen.dart';
import 'package:university_notes/features/notes/note_viewer_screen.dart';
import 'package:university_notes/features/notes/notes_store.dart';
import 'package:university_notes/features/notes/recorder/recording_overlay.dart'
    show appNavigatorKey;
import 'package:university_notes/features/notes/recording_player_screen.dart';
import 'package:university_notes/main.dart' as app;
import 'package:university_notes/models/course.dart';
import 'package:university_notes/widgets/frame_keep_alive.dart';
import 'package:window_manager/window_manager.dart';
// ignore: depend_on_referenced_packages (arriva con un altro pacchetto)
import 'package:window_to_front/window_to_front.dart';

import '../screenshot/portfolio_dati.dart';
import '../support/controllo_semantica.dart';

/// Acceso solo con `--dart-define=UNINOTES_BENCH=1`.
const bool kBench = String.fromEnvironment('UNINOTES_BENCH') == '1';

/// Scene da misurare (separate da virgole; vuoto = tutte).
const String kSoloScene = String.fromEnvironment('UNINOTES_BENCH_SCENE');

/// Tema da misurare: `scuro` o `chiaro` (vuoto = quello dell'app).
const String kTema = String.fromEnvironment('UNINOTES_BENCH_TEMA');

/// Finestra portata in primo piano e tenuta sopra le altre (predefinito).
const bool kPrimoPiano = !bool.fromEnvironment('UNINOTES_BENCH_DIETRO');

/// Confronto: senza [FrameKeepAlive] (la presentazione si riaddormenta
/// nelle pause, come prima del 06/11/2026).
const bool kSenzaSveglia = bool.fromEnvironment('UNINOTES_BENCH_SENZA_SVEGLIA');

/// Controllo dell'albero semantico come lo riceve il ponte di accessibilità
/// del motore (vedi controllo_semantica.dart): resoconto su stderr al primo
/// aggiornamento che il motore rifiuterebbe.
const bool kControlloSemantica = bool.fromEnvironment(
  'UNINOTES_BENCH_SEMANTICA',
);

final _controlloSemantica = ControlloAlberoSemantico(stderr.writeln);

/// La finestra aveva il fuoco all'inizio delle scene.
bool _primoPiano = false;

Future<void> main() async {
  if (!kBench || !testDataMode) {
    stderr.writeln(
      'Misura delle animazioni: servono --dart-define=UNINOTES_BENCH=1 e '
      '--dart-define=UNINOTES_CARTELLA_PROVA=<cartella>',
    );
    exit(2);
  }
  if (kControlloSemantica) {
    BindingConControlloSemantica(_controlloSemantica);
  }
  WidgetsFlutterBinding.ensureInitialized();
  if (kControlloSemantica) {
    stderr.writeln(
      'CONTROLLO_SEMANTICA: acceso (semantica chiesta dal sistema: '
      '${WidgetsBinding.instance.platformDispatcher.semanticsEnabled})',
    );
    // anche senza lettore di schermo: l'albero si controlla qui, in Dart
    WidgetsBinding.instance.ensureSemantics();
  }
  installTestDataDir();
  Intl.defaultLocale = 'it_IT';
  await initializeDateFormatting('it_IT');
  // dati fittizi (una volta per cartella)
  final db = await AppDatabase.open();
  final seed = AppServices(db);
  await seed.loadProfile();
  if (seed.profile.value == null) await riempiPortfolio(seed);
  await db.close();

  if (kSenzaSveglia) FrameKeepAlive.enabled = false;
  final m = _Misura()..avvia();
  unawaited(
    _pilota(m).catchError((Object e, StackTrace st) {
      stderr.writeln('Misura interrotta: $e\n$st');
      exit(3);
    }),
  );
  await app.main(const []);
}

// ------------------------------------------------------------- registro

class _Fotogramma {
  _Fotogramma(this.t, this.scena, this.pausa);
  final FrameTiming t;
  final String scena;

  /// Ms di riposo prima di questo fotogramma (dalla fine del precedente).
  final double pausa;
}

_Misura? _misura;

class _Misura {
  /// Scena in corso (null tra una scena e l'altra: fotogrammi ignorati).
  String? scena;

  /// Ora (Timeline.now) e scena di ogni fotogramma costruito.
  final _costruiti = <(int, String?)>[];
  final _tempi = <FrameTiming>[];
  final ordine = <String>[];

  /// Il mouse si sta muovendo verso il prossimo clic: i fotogrammi vanno in
  /// «`scena` · mouse», a parte da quelli delle animazioni.
  bool mouse = false;

  void avvia() {
    _misura = this;
    SchedulerBinding.instance.addTimingsCallback(_tempi.addAll);
    SchedulerBinding.instance.addPersistentFrameCallback((_) {
      final s = scena;
      _costruiti.add((Timeline.now, s == null || !mouse ? s : '$s · mouse'));
    });
  }

  void inizia(String nome) {
    scena = nome;
    // Sullo stesso flusso degli errori del motore: si vede in che scena
    // nascono (es. quelli dell'albero di accessibilità di Windows)
    stderr.writeln('BENCH_SCENA $nome');
    if (!ordine.contains(nome)) ordine.add(nome);
    if (!ordine.contains('$nome · mouse')) ordine.add('$nome · mouse');
  }

  void ferma() => scena = null;

  /// Fotogrammi con la loro scena. Timeline.now e i FrameTiming usano lo
  /// stesso orologio; il richiamo «persistente» del fotogramma gira dopo
  /// costruzione, disposizione e disegno, quindi cade fra l'inizio del suo
  /// fotogramma (buildStart) e quello del successivo.
  List<_Fotogramma> abbina() {
    final out = <_Fotogramma>[];
    final tempi = [..._tempi]
      ..sort(
        (a, b) => a
            .timestampInMicroseconds(ui.FramePhase.buildStart)
            .compareTo(b.timestampInMicroseconds(ui.FramePhase.buildStart)),
      );
    var j = 0;
    for (var i = 0; i < tempi.length; i++) {
      final a = tempi[i].timestampInMicroseconds(ui.FramePhase.buildStart);
      final b = i + 1 < tempi.length
          ? tempi[i + 1].timestampInMicroseconds(ui.FramePhase.buildStart)
          : 1 << 62;
      while (j < _costruiti.length && _costruiti[j].$1 < a) {
        j++;
      }
      if (j < _costruiti.length && _costruiti[j].$1 < b) {
        final s = _costruiti[j].$2;
        final pausa = i == 0
            ? 0.0
            : (a -
                      tempi[i - 1].timestampInMicroseconds(
                        ui.FramePhase.rasterFinish,
                      )) /
                  1000;
        if (s != null) out.add(_Fotogramma(tempi[i], s, pausa));
      }
    }
    return out;
  }

  int get fotogrammiTotali => _tempi.length;
}

/// Lavoro del thread dell'interfaccia: dall'inizio del fotogramma alla
/// consegna al raster (con il thread della piattaforma unito a quello
/// dell'interfaccia buildFinish arriva prima di layout e disegno).
Duration _ui(FrameTiming t) => Duration(
  microseconds:
      t.timestampInMicroseconds(ui.FramePhase.rasterStart) -
      t.timestampInMicroseconds(ui.FramePhase.buildStart),
);

double _ms(Duration d) => d.inMicroseconds / 1000;

double _perc(List<double> v, double q) {
  if (v.isEmpty) return 0;
  final s = [...v]..sort();
  final i = (q * s.length).ceil() - 1;
  return s[i.clamp(0, s.length - 1)];
}

Map<String, Object> _stat(List<double> v) => {
  'media': v.isEmpty ? 0 : v.reduce((a, b) => a + b) / v.length,
  'p90': _perc(v, 0.90),
  'p99': _perc(v, 0.99),
  'peggiore': v.isEmpty ? 0 : v.reduce((a, b) => a > b ? a : b),
};

String _f(Object? x) => x is double ? x.toStringAsFixed(2) : '$x';

Future<void> _scrivi(_Misura m, Map<String, Object> info) async {
  final frames = m.abbina();
  final perScena = <String, List<_Fotogramma>>{};
  for (final f in frames) {
    (perScena[f.scena] ??= []).add(f);
  }
  final scene = <Map<String, Object>>[];
  for (final nome in m.ordine) {
    final l = perScena[nome] ?? const <_Fotogramma>[];
    final build = [for (final f in l) _ms(_ui(f.t))];
    final raster = [for (final f in l) _ms(f.t.rasterDuration)];
    final total = [for (final f in l) _ms(f.t.totalSpan)];
    final peggiori = [...l]
      ..sort((a, b) => b.t.totalSpan.compareTo(a.t.totalSpan));
    scene.add({
      'scena': nome,
      'fotogrammi': l.length,
      'ui': _stat(build),
      'raster': _stat(raster),
      'totale': _stat(total),
      'oltre_16_7': total.where((x) => x > 16.7).length,
      'oltre_8_3': total.where((x) => x > 8.3).length,
      'oltre_50': total.where((x) => x > 50).length,
      // [totale, interfaccia, raster, attesa del vsync, riposo prima] in ms
      'peggiori': [
        for (final f in peggiori.take(5))
          [
            _ms(f.t.totalSpan),
            _ms(_ui(f.t)),
            _ms(f.t.rasterDuration),
            _ms(f.t.vsyncOverhead),
            f.pausa,
          ],
      ],
      // fotogrammi dopo almeno 100 ms di riposo (il primo di un'animazione)
      'dopo_riposo': [
        for (final f in l)
          if (f.pausa > 100) _ms(f.t.totalSpan),
      ],
      // tutti i fotogrammi: [ms dall'inizio della scena, totale, raster]
      'tutti': [
        for (final f in l)
          [
            ((f.t.timestampInMicroseconds(ui.FramePhase.vsyncStart) -
                        l.first.t.timestampInMicroseconds(
                          ui.FramePhase.vsyncStart,
                        )) /
                    1000)
                .round(),
            _ms(f.t.totalSpan).round(),
            _ms(f.t.rasterDuration).round(),
          ],
      ],
    });
  }
  final dir = Directory(p.join(Directory.systemTemp.path, 'uninotes_bench'))
    ..createSync(recursive: true);
  final ora = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
  final json = File(p.join(dir.path, 'risultati_$ora.json'));
  json.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      ...info,
      'fotogrammi_registrati': m.fotogrammiTotali,
      'fotogrammi_abbinati': frames.length,
      'note': _note,
      'scene': scene,
    }),
  );
  final csv = StringBuffer(
    'scena,fotogrammi,ui_media,ui_p99,raster_media,raster_p99,'
    'totale_media,totale_p90,totale_p99,totale_peggiore,oltre_16_7,'
    'oltre_8_3,oltre_50\n',
  );
  for (final s in scene) {
    final b = s['ui']! as Map;
    final r = s['raster']! as Map;
    final t = s['totale']! as Map;
    csv.writeln(
      [
        s['scena'],
        s['fotogrammi'],
        _f(b['media']),
        _f(b['p99']),
        _f(r['media']),
        _f(r['p99']),
        _f(t['media']),
        _f(t['p90']),
        _f(t['p99']),
        _f(t['peggiore']),
        s['oltre_16_7'],
        s['oltre_8_3'],
        s['oltre_50'],
      ].join(','),
    );
  }
  File(p.join(dir.path, 'risultati_$ora.csv')).writeAsStringSync('$csv');
  stdout.writeln('BENCH_RISULTATI ${json.path}');
  stdout.write(csv);
}

// --------------------------------------------------------------- guida

/// Cose andate storte durante la guida (finiscono nel JSON).
final _note = <String>[];

void _nota(String s) {
  _note.add(s);
  stdout.writeln('BENCH: $s');
}

Future<void> _pausa(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

/// Aspetta che non ci siano più fotogrammi in arrivo (al massimo [max] ms).
Future<void> _quiete({int max = 3000}) async {
  final s = SchedulerBinding.instance;
  var ferma = 0;
  for (var t = 0; t < max && ferma < 300; t += 50) {
    await _pausa(50);
    if (s.hasScheduledFrame || s.transientCallbackCount > 0) {
      ferma = 0;
    } else {
      ferma += 50;
    }
  }
}

List<Element> _elementi() {
  final out = <Element>[];
  void visita(Element e) {
    out.add(e);
    e.visitChildElements(visita);
  }

  final root = WidgetsBinding.instance.rootElement;
  if (root != null) visita(root);
  return out;
}

ui.FlutterView get _vista =>
    WidgetsBinding.instance.platformDispatcher.views.first;

/// Centro del widget se un tocco lì lo raggiunge davvero (visibile, non
/// coperto né in una sezione nascosta).
Offset? _centroColpibile(Element e) {
  final ro = e.renderObject;
  if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
  final c = ro.localToGlobal(ro.size.center(Offset.zero));
  final r = HitTestResult();
  WidgetsBinding.instance.hitTestInView(r, c, _vista.viewId);
  return r.path.any((h) => h.target == ro) ? c : null;
}

/// Testo visibile [testo] (dentro un widget di tipo [dentro], se dato).
Offset? _trovaTesto(String testo, {Type? dentro}) {
  for (final e in _elementi()) {
    final w = e.widget;
    if (w is! Text || w.data != testo) continue;
    if (dentro != null) {
      var ok = false;
      e.visitAncestorElements((a) {
        if (a.widget.runtimeType == dentro) {
          ok = true;
          return false;
        }
        return true;
      });
      if (!ok) continue;
    }
    final c = _centroColpibile(e);
    if (c != null) return c;
  }
  return null;
}

int _puntatore = 1000;

/// Il mouse finto: dove si trova.
Offset _mouse = const Offset(400, 300);
bool _mouseAggiunto = false;

/// Eventi di movimento (uno ogni 16 ms) per arrivare al prossimo clic: ~500
/// ms, il tempo di una mano vera da un punto all'altro della finestra.
const _passiMouse = 30;

/// Porta il mouse a [c] come una mano vera prima di un clic.
Future<void> _muovi(Offset c) async {
  final g = GestureBinding.instance;
  final v = _vista.viewId;
  if (!_mouseAggiunto) {
    _mouseAggiunto = true;
    g.handlePointerEvent(
      PointerAddedEvent(
        kind: PointerDeviceKind.mouse,
        device: 1,
        position: _mouse,
        viewId: v,
      ),
    );
  }
  final da = _mouse;
  _misura?.mouse = true;
  for (var i = 1; i <= _passiMouse; i++) {
    final p = Offset.lerp(da, c, i / _passiMouse)!;
    g.handlePointerEvent(
      PointerHoverEvent(
        kind: PointerDeviceKind.mouse,
        device: 1,
        position: p,
        viewId: v,
      ),
    );
    await _pausa(16);
  }
  _misura?.mouse = false;
  _mouse = c;
}

/// Clic del mouse in [c] (dopo averlo portato lì).
Future<void> _tocca(Offset c) async {
  await _muovi(c);
  final g = GestureBinding.instance;
  final id = _puntatore++;
  final v = _vista.viewId;
  g.handlePointerEvent(
    PointerDownEvent(
      pointer: id,
      kind: PointerDeviceKind.mouse,
      device: 1,
      buttons: kPrimaryButton,
      position: c,
      viewId: v,
    ),
  );
  await _pausa(90);
  g.handlePointerEvent(
    PointerUpEvent(
      pointer: id,
      kind: PointerDeviceKind.mouse,
      device: 1,
      position: c,
      viewId: v,
    ),
  );
}

Future<bool> _toccaTesto(String testo, {Type? dentro}) async {
  final c = _trovaTesto(testo, dentro: dentro);
  if (c == null) {
    _nota('«$testo» non trovato');
    return false;
  }
  await _tocca(c);
  return true;
}

/// Lista verticale visibile più lunga.
ScrollPosition? _listaPiuLunga() {
  ScrollPosition? best;
  var max = 0.0;
  for (final e in _elementi()) {
    if (e is! StatefulElement || e.state is! ScrollableState) continue;
    final pos = (e.state as ScrollableState).position;
    if (pos.axis != Axis.vertical || !pos.hasContentDimensions) continue;
    if (_centroColpibile(e) == null) continue;
    if (pos.maxScrollExtent > max) {
      max = pos.maxScrollExtent;
      best = pos;
    }
  }
  return best;
}

/// Scorre la lista più lunga in fondo e torna su: prima animata, poi con la
/// rotella del mouse (scatti da 100 px ogni 16 ms, come una rotella veloce).
Future<void> _scorri() async {
  final pos = _listaPiuLunga();
  if (pos == null) {
    _nota('nessuna lista da scorrere');
    return;
  }
  final fine = pos.maxScrollExtent.clamp(0, 4000).toDouble();
  // la mano va sulla lista prima di scorrere
  final lista = pos.context.notificationContext?.findRenderObject();
  if (lista is RenderBox) {
    await _muovi(lista.localToGlobal(lista.size.center(Offset.zero)));
  }
  await pos.animateTo(
    fine,
    duration: const Duration(milliseconds: 1500),
    curve: Curves.easeInOut,
  );
  await pos.animateTo(
    0,
    duration: const Duration(milliseconds: 1500),
    curve: Curves.easeInOut,
  );
  final ro = pos.context.notificationContext?.findRenderObject();
  if (ro is! RenderBox) return;
  final c = ro.localToGlobal(ro.size.center(Offset.zero));
  await _muovi(c);
  final g = GestureBinding.instance;
  for (final verso in [1.0, -1.0]) {
    for (var i = 0; i < 30; i++) {
      g.handlePointerEvent(
        PointerScrollEvent(
          position: c,
          scrollDelta: Offset(0, 100 * verso),
          kind: PointerDeviceKind.mouse,
          viewId: _vista.viewId,
        ),
      );
      await _pausa(16);
    }
  }
}

Future<void> _chiudiTutto() async {
  final nav = appNavigatorKey.currentState;
  if (nav == null) return;
  nav.popUntil((r) => r.isFirst);
  await _quiete();
}

/// Apre [pagina], la lascia ferma un momento e la chiude, [volte] volte.
Future<void> _apriChiudi(
  WidgetBuilder pagina, {
  int volte = 3,
  bool fullscreen = false,
}) async {
  for (var i = 0; i < volte; i++) {
    final nav = appNavigatorKey.currentState!;
    // il mouse va sulla voce da aprire, poi sulla freccia «Indietro»
    await _muovi(const Offset(500, 320));
    unawaited(
      nav.push(
        MaterialPageRoute<void>(builder: pagina, fullscreenDialog: fullscreen),
      ),
    );
    await _pausa(900);
    await _quiete(max: 1500);
    await _muovi(const Offset(30, 30));
    nav.pop();
    await _pausa(700);
    await _quiete(max: 1500);
  }
}

AppServices _servizi() {
  for (final e in _elementi()) {
    final w = e.widget;
    if (w is app.UniversityNotesApp) return w.services;
  }
  throw StateError('app non trovata');
}

bool _vuole(String scena) =>
    kSoloScene.isEmpty || kSoloScene.split(',').contains(scena);

Future<void> _pilota(_Misura m) async {
  // la shell è pronta quando c'è la colonna di navigazione (finestra larga)
  for (
    var i = 0;
    i < 300 && _trovaTesto('Home', dentro: NavigationRail) == null;
    i++
  ) {
    await _pausa(100);
  }
  // avvio: sezioni preparate in anticipo, controlli dell'avvio
  await _pausa(7000);
  await _chiudiTutto();
  final s = _servizi();
  // finestra in primo piano e sopra le altre, come la usa chi la guarda (una
  // finestra dietro le altre Windows la rallenta)
  if (kPrimoPiano) {
    // SetForegroundWindow da solo non basta a un processo avviato da dietro
    // (blocco del primo piano di Windows): WindowToFront si aggancia
    // all'input della finestra in primo piano
    await WindowToFront.activate();
    await windowManager.setAlwaysOnTop(true);
    await windowManager.focus();
    await _pausa(500);
  }
  _primoPiano = await windowManager.isFocused();
  // le scene cercano i testi italiani: senza scelta salvata la cartella di
  // prova segue la lingua di Windows (inglese su molti PC) e la misura non
  // trovava più le sezioni (dal 7eb40ef8a, lingua inglese; visto il
  // 05/12/2026)
  if (AppLang.current.value != AppLanguage.it) {
    await AppLang.apply(AppLanguage.it);
    await _pausa(1500);
  }
  if (kTema.isNotEmpty) {
    s.themeMode.value = kTema == 'chiaro' ? ThemeMode.light : ThemeMode.dark;
    await _pausa(1500);
  }
  final corsi = await s.courses.all();
  Course corso(String n) => corsi.firstWhere((c) => c.name == n);
  final algoritmi = corso('Algoritmi e strutture dati');
  final esame = (await s.exams.finalOf(algoritmi.id!))!;
  final file = await s.notes.list(algoritmi);
  final lezione = file[NoteFolder.recordings]!.first;
  final appunti = file[NoteFolder.notes]!.firstWhere(
    (f) => f.name.contains('AVL'),
  );
  final sezioni = [
    'Home',
    'Registra',
    'Studio',
    'Esami',
    'Libri',
    'Insegnamenti',
    'File',
    'Collegamenti',
    'Vantaggi',
    'Impostazioni',
  ];

  Future<void> scena(String nome, Future<void> Function() corpo) async {
    if (!_vuole(nome)) return;
    await _quiete();
    m.inizia(nome);
    await corpo();
    await _quiete();
    m.ferma();
    await _pausa(300);
  }

  Future<void> vai(String sezione) async {
    await _toccaTesto(sezione, dentro: NavigationRail);
    await _pausa(600);
    await _quiete(max: 1500);
  }

  // prima apertura di ogni sezione (costruzione) e poi il ritorno
  await scena('sezioni_prima_apertura', () async {
    for (final x in sezioni.skip(1)) {
      await vai(x);
    }
    await vai('Home');
  });
  await scena('sezioni_ritorno', () async {
    for (var giro = 0; giro < 2; giro++) {
      for (final x in [...sezioni.skip(1), 'Home']) {
        await vai(x);
      }
    }
  });
  for (final x in [
    'Home',
    'Esami',
    'Libri',
    'Insegnamenti',
    'Collegamenti',
    'Vantaggi',
    'Impostazioni',
  ]) {
    await vai(x);
    await scena('scorri_${x.toLowerCase()}', _scorri);
  }
  await vai('Esami');
  await scena('schede_esami', () async {
    for (var giro = 0; giro < 2; giro++) {
      for (final t in ['Sostenuti', 'Medie', 'Da sostenere']) {
        await _toccaTesto(t);
        await _pausa(700);
      }
    }
  });
  await scena('esami_dettaglio_laterale', () async {
    for (var giro = 0; giro < 2; giro++) {
      for (final t in ['Algoritmi e strutture dati', 'Basi di dati']) {
        await _toccaTesto(t);
        await _pausa(800);
      }
    }
  });
  await vai('Studio');
  await scena('schede_studio', () async {
    for (var giro = 0; giro < 2; giro++) {
      for (final t in ['Sessioni Studio', 'Statistiche', 'Argomenti']) {
        await _toccaTesto(t);
        await _pausa(700);
      }
    }
  });
  await vai('Home');
  await scena(
    'pagina_esame',
    () => _apriChiudi((_) => ExamDetailScreen(examId: esame.id!)),
  );
  await scena(
    'pagina_corso',
    () => _apriChiudi((_) => CourseDetailScreen(courseId: algoritmi.id!)),
  );
  await scena(
    'pagina_appunti_corso',
    () => _apriChiudi((_) => CourseNotesScreen(course: algoritmi)),
  );
  await scena(
    'pagina_nota',
    () =>
        _apriChiudi((_) => NoteViewerScreen(course: algoritmi, note: appunti)),
  );
  await scena(
    'pagina_registrazione',
    () => _apriChiudi(
      (_) => RecordingPlayerScreen(course: algoritmi, file: lezione.file),
    ),
  );
  await scena(
    'modulo_esame',
    () => _apriChiudi(
      (_) => ExamFormPage(exam: esame, initialCourseId: algoritmi.id),
      fullscreen: true,
    ),
  );
  // controlli: una pagina senza nulla dentro e un quadratino che si muove
  // (se anche qui ci sono scatti, non dipendono dalle schermate dell'app)
  await scena(
    'controllo_pagina_vuota',
    () => _apriChiudi(
      (_) => const ColoredBox(color: Colors.black, child: SizedBox.expand()),
    ),
  );
  await scena('controllo_quadratino', () async {
    final overlay = appNavigatorKey.currentState!.overlay!;
    for (var i = 0; i < 3; i++) {
      final x = ValueNotifier<double>(0);
      final entry = OverlayEntry(
        builder: (_) => ValueListenableBuilder<double>(
          valueListenable: x,
          builder: (_, v, _) => Positioned(
            left: 20 + v * 300,
            top: 20,
            child: const ColoredBox(
              color: Colors.orange,
              child: SizedBox(width: 40, height: 40),
            ),
          ),
        ),
      );
      await _muovi(Offset(300, 200 + i * 20));
      overlay.insert(entry);
      final c = AnimationController(
        vsync: overlay,
        duration: const Duration(milliseconds: 600),
      );
      c.addListener(() => x.value = c.value);
      await c.forward();
      entry.remove();
      c.dispose();
      x.dispose();
      await _pausa(800);
    }
  });
  await scena('foglio', () async {
    for (var i = 0; i < 3; i++) {
      await _muovi(const Offset(600, 420));
      final ctx = appNavigatorKey.currentContext!;
      unawaited(
        showAppSheet<void>(
          context: ctx,
          showDragHandle: true,
          builder: (c) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final x in sezioni.take(6))
                  ListTile(leading: const Icon(Icons.circle), title: Text(x)),
              ],
            ),
          ),
        ),
      );
      await _pausa(900);
      await _muovi(const Offset(600, 160));
      appNavigatorKey.currentState!.pop();
      await _pausa(700);
    }
  });
  await scena('finestra', () async {
    for (var i = 0; i < 3; i++) {
      await _muovi(const Offset(640, 380));
      final ctx = appNavigatorKey.currentContext!;
      unawaited(
        showAppDialog<void>(
          context: ctx,
          builder: (c) => AlertDialog(
            title: const Text('Eliminare la prova?'),
            content: const Text('La prova e i suoi materiali si tolgono.'),
            actions: [
              TextButton(onPressed: () {}, child: const Text('Annulla')),
              FilledButton(onPressed: () {}, child: const Text('Elimina')),
            ],
          ),
        ),
      );
      await _pausa(800);
      await _muovi(const Offset(600, 160));
      appNavigatorKey.currentState!.pop();
      await _pausa(600);
    }
  });

  await _chiudiTutto();
  await _pausa(1500); // i FrameTiming arrivano a gruppi
  final size = _vista.physicalSize / _vista.devicePixelRatio;
  await _scrivi(m, {
    'data': DateTime.now().toIso8601String(),
    'frequenza_schermo_hz': _vista.display.refreshRate,
    'finestra_logica': '${size.width.round()}x${size.height.round()}',
    'rapporto_pixel': _vista.devicePixelRatio,
    'cpu': Platform.numberOfProcessors,
    // vero solo con Impeller (filtri a shader): motore di disegno in uso
    'impeller': ui.ImageFilter.isShaderFilterSupported,
    'tema': Theme.of(appNavigatorKey.currentContext!).brightness.name,
    'primo_piano': _primoPiano,
    'presentazione_sveglia': FrameKeepAlive.enabled,
    if (kControlloSemantica)
      'semantica': {
        'aggiornamenti': _controlloSemantica.lotti,
        'errori': _controlloSemantica.errori,
        'riassunti': _controlloSemantica.riassunti,
      },
  });
  exit(0);
}
