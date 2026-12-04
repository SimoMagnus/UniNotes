import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/services/whisper_service.dart';
import 'package:university_notes/features/notes/recorder/live_input_gain.dart';
import 'package:university_notes/features/notes/recorder/live_transcriber.dart';
import 'package:university_notes/features/notes/recorder/recording_meta.dart';
import 'package:university_notes/features/notes/recorder/streaming_segmenter.dart';
import 'package:university_notes/features/notes/recorder/system_speech.dart';
import 'package:university_notes/features/notes/recorder/wav.dart';

import 'support/fake_nemotron.dart';

double _lin(double db) => math.pow(10, db / 20).toDouble();

double _db(double x) => x > 0 ? 20 * math.log(x) / math.ln10 : -120;

/// Parlato finto: un tono a sillabe (0,25 s sì, 0,15 s no) su un rumore di
/// fondo [noiseDb] sotto il massimo, con il tono a [db] dBFS di RMS.
Int16List _speech(double seconds, double db, {double noiseDb = -90}) {
  final r = math.Random(5);
  final n = (seconds * 16000).round();
  final s = Int16List(n);
  final a = _lin(db) * 32768 * math.sqrt2;
  final w = _lin(noiseDb) * 32768 * math.sqrt(3);
  for (var i = 0; i < n; i++) {
    final on = (i % 6400) < 4000;
    final v =
        (on ? a * math.sin(2 * math.pi * 200 * i / 16000) : 0) +
        (r.nextDouble() * 2 - 1) * w;
    s[i] = v.round().clamp(-32768, 32767);
  }
  return s;
}

double _rms(Int16List s) {
  var t = 0.0;
  for (final x in s) {
    t += x * x;
  }
  return _db(math.sqrt(t / math.max(1, s.length)) / 32768);
}

/// [s] a pezzi da 0,1 s come dal microfono.
Int16List _run(LiveInputGain g, Int16List s) {
  final out = Int16List(s.length);
  for (var i = 0; i < s.length; i += 1600) {
    final e = math.min(i + 1600, s.length);
    out.setRange(i, e, g.process(Int16List.sublistView(s, i, e)));
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(SystemSpeech.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Future<void> fromSystem(String method, Map<String, Object?> args) =>
      messenger.handlePlatformMessage(
        SystemSpeech.channelName,
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );

  group('guadagno sulla copia per Nemotron', () {
    test('volume normale: stesso audio, byte per byte, e nessun altro oggetto',
        () {
      final g = LiveInputGain();
      final s = _speech(60, -24, noiseDb: -60);
      for (var i = 0; i < s.length; i += 1600) {
        final piece = Int16List.sublistView(s, i, math.min(i + 1600, s.length));
        expect(identical(g.process(piece), piece), isTrue);
      }
      expect(g.gainDb, 0);
    });

    test('prime sillabe basse, poi volume normale: non parte, neanche per un '
        'attimo', () {
      final g = LiveInputGain();
      final s = Int16List.fromList([
        ..._speech(2.5, -45, noiseDb: -85),
        ..._speech(60, -22, noiseDb: -85),
      ]);
      for (var i = 0; i < s.length; i += 1600) {
        final piece = Int16List.sublistView(s, i, math.min(i + 1600, s.length));
        expect(identical(g.process(piece), piece), isTrue, reason: 'pezzo $i');
      }
    });

    test('voce bassa fin dall\'inizio: parte dopo qualche secondo di parlato',
        () {
      final g = LiveInputGain();
      _run(g, _speech(3, -50, noiseDb: -85));
      expect(g.gainDb, 0, reason: 'troppo presto per decidere');
      _run(g, _speech(10, -50, noiseDb: -85));
      expect(g.gainDb, greaterThan(20));
    });

    test('un po\' sotto il volume normale (-30 dBFS): non parte', () {
      final g = LiveInputGain();
      final s = _speech(60, -30, noiseDb: -70);
      expect(_run(g, s), s);
      expect(g.gainDb, 0);
    });

    test('voce bassa: sale verso il livello giusto e non si tocca l\'originale',
        () {
      final g = LiveInputGain();
      final s = _speech(60, -50, noiseDb: -85);
      final copy = Int16List.fromList(s);
      final out = _run(g, s);
      expect(s, copy, reason: 'l\'audio di partenza non cambia');
      expect(g.gainDb, greaterThan(20));
      expect(g.gainDb, lessThanOrEqualTo(kGainMaxDb));
      // gli ultimi 20 s (a regime) salgono di quanto serve al parlato per
      // arrivare al livello voluto, a ±1 dB
      final tail = Int16List.sublistView(out, 40 * 16000);
      final l = g.levelDb!;
      expect(_rms(tail) - _rms(Int16List.sublistView(s, 40 * 16000)), closeTo(kGainTargetDb - l, 1));
    });

    test('al massimo +30 dB', () {
      final g = LiveInputGain();
      _run(g, _speech(60, -68, noiseDb: -100));
      expect(g.gainDb, kGainMaxDb);
    });

    test('il rumore di fondo non sale oltre il tetto', () {
      final g = LiveInputGain();
      // parlato a -40 dBFS con il rumore a -52: il guadagno si ferma prima
      _run(g, _speech(60, -40, noiseDb: -52));
      expect(g.gainDb, lessThanOrEqualTo(kGainNoiseCeilDb - (-52) + 1.5));
    });

    test('silenzio, zeri e rumore costante: niente guadagno, zeri a zero', () {
      final zero = LiveInputGain();
      final z = Int16List(16000 * 30);
      expect(_run(zero, z), z);
      expect(zero.gainDb, 0);
      final r = math.Random(1);
      final noise = LiveInputGain();
      final n = Int16List.fromList([
        for (var i = 0; i < 16000 * 30; i++) (r.nextDouble() * 40 - 20).round(),
      ]);
      expect(_run(noise, n), n);
      expect(noise.gainDb, 0);
    });

    test('limitatore: una botta dopo il parlato basso non taglia mai', () {
      final g = LiveInputGain();
      final quiet = _speech(30, -55, noiseDb: -85);
      _run(g, quiet);
      expect(g.gainDb, greaterThan(20));
      // botta improvvisa vicino al massimo, con un picco a metà pezzo
      final bang = Int16List(16000);
      for (var i = 0; i < bang.length; i++) {
        bang[i] = (20000 * math.sin(2 * math.pi * 300 * i / 16000)).round();
      }
      final out = _run(g, bang);
      var peak = 0;
      for (final x in out) {
        if (x.abs() > peak) peak = x.abs();
      }
      expect(peak, lessThanOrEqualTo((0.89 * 32768).ceil() + 1));
      expect(g.gainDb, lessThan(5));
    });

    test('con il massimo all\'ingresso e senza guadagno resta com\'è', () {
      final g = LiveInputGain();
      final s = Int16List.fromList([
        for (var i = 0; i < 16000 * 5; i++)
          (32767 * math.sin(2 * math.pi * 200 * i / 16000)).round(),
      ]);
      expect(_run(g, s), s);
    });

    test('pezzi di qualunque lunghezza: la lunghezza non cambia', () {
      final g = LiveInputGain();
      final s = _speech(10, -55, noiseDb: -85);
      var i = 0;
      for (final n in [1, 7, 319, 320, 321, 1600, 3333]) {
        final p = Int16List.sublistView(s, i, i + n);
        expect(g.process(p), hasLength(n));
        i += n;
      }
      expect(g.process(Int16List(0)), isEmpty);
    });
  });

  group('suggerimento se arriva audio ma non parole', () {
    test('in lezione normale, parole recenti: niente', () {
      final g = LiveInputGain();
      _run(g, _speech(40, -24, noiseDb: -60));
      expect(g.hint(const Duration(seconds: 5)), isNull);
    });

    test('audio forte senza parole da 30 s: non si capisce', () {
      final g = LiveInputGain();
      _run(g, _speech(40, -24, noiseDb: -60));
      expect(g.hint(const Duration(seconds: 29)), isNull);
      expect(g.hint(const Duration(seconds: 30)), LiveInputHint.unclear);
    });

    test('audio a tratti con zeri esatti: un filtro lo taglia', () {
      final g = LiveInputGain();
      final s = _speech(40, -20);
      // zeri esatti per un terzo del tempo
      for (var i = 0; i < s.length; i += 48000) {
        s.fillRange(i, math.min(i + 16000, s.length), 0);
      }
      _run(g, s);
      expect(g.zeroFraction, greaterThan(0.15));
      expect(g.hint(const Duration(seconds: 40)), LiveInputHint.filtered);
    });

    test('filtro forte: pochi secondi di audio su 30 e il resto a zero', () {
      final g = LiveInputGain();
      final s = _speech(40, -20);
      // 2 s di audio ogni 6 s, come nella registrazione con il telefono
      for (var i = 0; i < s.length; i++) {
        if (i % (6 * 16000) >= 2 * 16000) s[i] = 0;
      }
      _run(g, s);
      expect(g.activeSeconds, lessThan(10));
      expect(g.activeSeconds, greaterThanOrEqualTo(3));
      expect(g.speechSeconds, greaterThanOrEqualTo(5));
      expect(g.hint(const Duration(seconds: 40)), LiveInputHint.filtered);
    });

    test('microfono che dà zeri nel silenzio, con 3 s di tosse su 30: niente, '
        'non è un filtro sulla voce', () {
      final g = LiveInputGain();
      // tre colpi da 1,2 s ogni 10 s, che si spengono, il resto a zero
      final s = Int16List(16000 * 40);
      for (var i = 0; i < s.length; i++) {
        final t = i % (10 * 16000);
        if (t < 1.2 * 16000) {
          final db = -15 - 30 * t / (1.2 * 16000);
          final a = _lin(db) * 32768 * math.sqrt2;
          s[i] = (a * math.sin(2 * math.pi * 300 * i / 16000)).round();
        }
      }
      _run(g, s);
      expect(g.zeroFraction, greaterThan(0.15));
      expect(g.activeSeconds, greaterThanOrEqualTo(3));
      expect(g.speechSeconds, lessThan(5));
      expect(g.hint(const Duration(seconds: 40)), isNull);
    });

    test('ventilatore costante a -45 dBFS in una pausa: udibile ma non è '
        'parlato, nessun suggerimento', () {
      final r = math.Random(4);
      final a = _lin(-45) * 32768 * math.sqrt(3);
      final g = LiveInputGain();
      _run(
        g,
        Int16List.fromList([
          for (var i = 0; i < 16000 * 40; i++)
            ((r.nextDouble() * 2 - 1) * a).round(),
        ]),
      );
      expect(g.activeSeconds, greaterThan(25), reason: 'si sente');
      expect(g.speechSeconds, lessThan(1), reason: 'ma non è parlato');
      expect(g.hint(const Duration(seconds: 40)), isNull);
    });

    test('voce sotto il rumore di fondo: non si distingue da una pausa, niente '
        'suggerimento e niente guadagno oltre il tetto', () {
      final g = LiveInputGain();
      _run(g, _speech(60, -55, noiseDb: -50));
      expect(g.speechSeconds, lessThan(1));
      expect(g.gainDb, lessThanOrEqualTo(5.5));
      expect(g.hint(const Duration(seconds: 60)), isNull);
    });

    test('voce riconosciuta 10 dB sopra un fondo alto: il guadagno la porta '
        'almeno a -35 dBFS, quindi non è «troppo bassa»', () {
      final g = LiveInputGain();
      _run(g, _speech(60, -50, noiseDb: -66));
      expect(g.levelDb! + g.gainDb, greaterThanOrEqualTo(-36));
      expect(g.hint(const Duration(seconds: 60)), isNot(LiveInputHint.quiet));
    });

    test('mic con il filtro in una pausa, senza niente: nessun suggerimento',
        () {
      final g = LiveInputGain();
      final s = _speech(40, -20);
      // qualche rumore breve, poco più di 1 s su 30, il resto a zero
      for (var i = 0; i < s.length; i++) {
        if (i % (20 * 16000) >= 8000) s[i] = 0;
      }
      _run(g, s);
      expect(g.zeroFraction, greaterThan(0.15));
      expect(g.hint(const Duration(seconds: 40)), isNull);
    });

    test('voce sotto quello che il guadagno recupera: troppo bassa', () {
      final g = LiveInputGain();
      _run(g, _speech(40, -68, noiseDb: -100));
      expect(g.hint(const Duration(seconds: 40)), LiveInputHint.quiet);
    });

    test('silenzio o stanza quieta: mai un suggerimento', () {
      final g = LiveInputGain();
      _run(g, Int16List(16000 * 40));
      expect(g.hint(const Duration(seconds: 40)), isNull);
      final r = math.Random(2);
      final n = LiveInputGain();
      _run(
        n,
        Int16List.fromList([
          for (var i = 0; i < 16000 * 40; i++) (r.nextDouble() * 60 - 30).round(),
        ]),
      );
      expect(n.hint(const Duration(seconds: 40)), isNull);
    });

    test('contano gli ultimi 30 s: dopo il filtro passa', () {
      final g = LiveInputGain();
      final s = _speech(20, -20);
      s.fillRange(0, 10 * 16000, 0);
      _run(g, s);
      _run(g, _speech(40, -24, noiseDb: -60));
      expect(g.zeroFraction, lessThan(0.05));
      expect(g.hint(const Duration(seconds: 60)), LiveInputHint.unclear);
    });

    test('testi: Windows dice dove guardare, gli altri no', () {
      final onWindows = liveInputHintText(LiveInputHint.filtered, windows: true);
      expect(onWindows, contains('Miglioramenti audio'));
      expect(onWindows, contains('disattivare'));
      expect(onWindows, contains('effetti audio del microfono'));
      // la causa provata sono gli effetti del microfono, non un filtro della voce
      expect(onWindows, isNot(contains('filtro')));
      expect(onWindows, isNot(contains('Voice Clarity')));
      expect(
        liveInputHintText(LiveInputHint.filtered, windows: false),
        isNot(contains('Windows')),
      );
      for (final h in LiveInputHint.values) {
        expect(liveInputHintText(h, windows: true), isNotEmpty);
      }
    });
  });

  group('nel registratore', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('un_gain_'));
    tearDown(() => tmp.delete(recursive: true));

    WhisperService service(FakeNemotron nm) => WhisperService(
      baseDir: () async => tmp,
      host: WhisperHost.windows,
      freeSpace: (_) async => null,
      nemotron: nm,
    );

    Future<(LiveTranscriber, _Capture)> start({bool words = false}) async {
      final eng = _Capture(words: words);
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = File('${tmp.path}/rec.wav');
      await writeWav16k(f, Int16List(1600));
      await live.begin(f, sampleRate: 16000, channels: 1);
      expect(live.engine, LiveEngine.nemotron);
      return (live, eng);
    }

    Future<void> feed(LiveTranscriber live, Int16List s) async {
      for (var i = 0; i < s.length; i += 1600) {
        final e = math.min(i + 1600, s.length);
        // i byte del microfono: non si devono toccare
        final bytes = Int16List.fromList(s.sublist(i, e)).buffer.asUint8List();
        final copy = Uint8List.fromList(bytes);
        live.onPcm(bytes);
        expect(bytes, copy);
        await live.settle();
      }
    }

    test('voce bassa: a Nemotron arriva più alta, e il suggerimento non serve',
        () async {
      final (live, eng) = await start(words: true);
      await feed(live, _speech(40, -50, noiseDb: -85));
      expect(_rms(eng.tail(10)), greaterThan(-35));
      expect(live.inputHint, isNull);
      await live.close();
    });

    test('volume normale: a Nemotron arriva identico', () async {
      final (live, eng) = await start(words: true);
      final s = _speech(20, -24, noiseDb: -60);
      await feed(live, s);
      expect(eng.all.length, s.length);
      for (var i = 0; i < s.length; i += 997) {
        expect(eng.all[i], closeTo(s[i], 0.5));
      }
      await live.close();
    });

    test('audio forte senza parole: il suggerimento compare, e sparisce con '
        'le parole', () async {
      final (live, eng) = await start();
      await feed(live, _speech(35, -24, noiseDb: -60));
      expect(live.inputHint, LiveInputHint.unclear);
      eng.words = true;
      await feed(live, _speech(1, -24, noiseDb: -60));
      expect(live.inputHint, isNull);
      await live.close();
    });

    test('il tempo senza parole conta da quando il modello riceve audio: dopo '
        'un download lungo il suggerimento non compare subito', () async {
      final eng = _Capture();
      final nm = FakeNemotron(tmp, isInstalled: false, engine: eng);
      final live = LiveTranscriber(service(nm));
      final f = File('${tmp.path}/rec.wav');
      await writeWav16k(f, Int16List(1600));
      final started = live.begin(f, sampleRate: 16000, channels: 1);
      await Future<void>.delayed(Duration.zero);
      // 60 s di voce forte durante il download, senza che il modello senta niente
      final s = _speech(60, -24, noiseDb: -60);
      for (var i = 0; i < s.length; i += 1600) {
        live.onPcm(Int16List.fromList(s.sublist(i, i + 1600)).buffer.asUint8List());
      }
      nm.finishDownload();
      await started;
      while (live.busy) {
        await live.settle();
      }
      expect(eng.all, isNotEmpty);
      expect(live.inputHint, isNull);
      // da lì contano 30 s di audio davvero ricevuti
      await feed(live, _speech(5, -24, noiseDb: -60));
      expect(live.inputHint, isNull);
      await feed(live, _speech(30, -24, noiseDb: -60));
      expect(live.inputHint, LiveInputHint.unclear);
      await live.close();
    });

    test('dopo un salto (PC indietro) il tempo riparte dalla ripresa', () async {
      final (live, eng) = await start();
      // il primo pezzo resta fermo mentre arrivano 40 s: poi si salta
      eng.gate = Completer<void>();
      final s = _speech(40, -24, noiseDb: -60);
      for (var i = 0; i < s.length; i += 1600) {
        live.onPcm(Int16List.fromList(s.sublist(i, i + 1600)).buffer.asUint8List());
      }
      final g = eng.gate!;
      eng.gate = null;
      g.complete();
      while (live.busy) {
        await live.settle();
      }
      expect(live.state, LiveState.lagging);
      // la fine dell'audio è oltre 30 s dall'inizio, ma il modello ne ha
      // sentiti solo gli ultimi 8 s
      expect(live.inputHint, isNull);
      await feed(live, _speech(30, -24, noiseDb: -60));
      expect(live.inputHint, LiveInputHint.unclear);
      await live.close();
    });

    test('quando Nemotron si ferma il suggerimento sparisce (ora decide un '
        'altro motore)', () async {
      final (live, eng) = await start();
      await feed(live, _speech(35, -24, noiseDb: -60));
      expect(live.inputHint, LiveInputHint.unclear);
      eng.fail = true;
      await feed(live, _speech(0.5, -24, noiseDb: -60));
      await Future<void>.delayed(Duration.zero);
      expect(live.engine, isNot(LiveEngine.nemotron));
      expect(live.inputHint, isNull);
      await live.close();
    });

    test('Mac: Apple si ferma, il tempo conta da quando parte Nemotron',
        () async {
      messenger.setMockMethodCallHandler(channel, (c) async {
        return switch (c.method) {
          'support' => {
            'available': true,
            'engine': 'speechanalyzer',
            'analyzer': 'installed',
          },
          'start' => true,
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final eng = _Capture();
      final live = LiveTranscriber(
        WhisperService(
          baseDir: () async => tmp,
          host: WhisperHost.macos,
          freeSpace: (_) async => null,
          nemotron: FakeNemotron(tmp, engine: eng, host: WhisperHost.macos),
          modelUrl: (_) => Uri.parse('http://127.0.0.1:9/m'),
        ),
        speech: SystemSpeech(),
        appleSpeech: true,
      );
      await live.begin(File('x.wav'), sampleRate: 16000, channels: 1);
      expect(live.engine, LiveEngine.system);
      // 25 s con Apple
      final s = _speech(25, -24, noiseDb: -60);
      for (var i = 0; i < s.length; i += 1600) {
        live.onPcm(Int16List.fromList(s.sublist(i, i + 1600)).buffer.asUint8List());
      }
      await fromSystem('error', {'session': 1, 'message': 'x', 'fatal': true});
      for (var i = 0; i < 3; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(live.engine, LiveEngine.nemotron);
      // 10 s: in tutto 35 s dall'inizio, ma il modello ne ha sentiti 10
      await feed(live, _speech(10, -24, noiseDb: -60));
      expect(live.inputHint, isNull);
      await feed(live, _speech(25, -24, noiseDb: -60));
      expect(live.inputHint, LiveInputHint.unclear);
      await live.close();
    });

    test('il suggerimento non lampeggia: se l\'audio cala resta finché non '
        'tornano le parole', () async {
      final (live, eng) = await start();
      await feed(live, _speech(35, -24, noiseDb: -60));
      expect(live.inputHint, LiveInputHint.unclear);
      // stanza quieta: da sola non farebbe comparire niente
      await feed(live, _speech(40, -110, noiseDb: -72));
      expect(live.inputHint, LiveInputHint.unclear);
      eng.words = true;
      await feed(live, _speech(1, -24, noiseDb: -60));
      expect(live.inputHint, isNull);
      await live.close();
    });
  });
}

/// Motore finto che conserva l'audio ricevuto, riportato a campioni a 16 bit.
class _Capture implements StreamingLiveEngine {
  _Capture({this.words = false});
  bool words;
  bool fail = false;
  Completer<void>? gate;
  final all = <double>[];

  Int16List tail(int seconds) {
    final n = seconds * 16000;
    return Int16List.fromList([
      for (final x in all.sublist(all.length - n)) x.round(),
    ]);
  }

  @override
  String get modelId => kNemotronId;

  @override
  Future<LiveStep> feed(
    int start,
    Float32List samples, {
    bool partial = true,
    bool resume = false,
  }) async {
    final g = gate;
    if (g != null) await g.future;
    if (fail) throw StateError('rotto');
    for (final x in samples) {
      all.add(x * 32768);
    }
    return LiveStep(partial: words ? 'parola' : null, speaking: true);
  }

  @override
  Future<LiveStep> flush() async => const LiveStep(partial: '');

  @override
  Future<List<TranscriptSegment>> transcribeRange(
    File wav,
    Duration start,
    Duration end,
  ) async => const [];

  @override
  Future<void> close() async {}
}
