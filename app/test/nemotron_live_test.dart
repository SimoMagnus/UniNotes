import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:university_notes/core/services/whisper_service.dart';
import 'package:university_notes/features/notes/recorder/live_agreement.dart';
import 'package:university_notes/features/notes/recorder/live_transcriber.dart';
import 'package:university_notes/features/notes/recorder/live_transcript.dart';
import 'package:university_notes/features/notes/recorder/recording_meta.dart';
import 'package:university_notes/features/notes/recorder/streaming_segmenter.dart';
import 'package:university_notes/features/notes/recorder/system_speech.dart';
import 'package:university_notes/features/notes/recorder/wav.dart';

import 'support/fake_nemotron.dart';

/// Riconoscitore in streaming finto: le parole del copione (tempo nella
/// registrazione, pezzo) compaiono quando il flusso ha ricevuto l'audio fino
/// a [latency] dopo il loro inizio, come Nemotron con i pezzi da 1,12 s. I
/// campioni dell'audio di prova valgono il loro indice nella registrazione:
/// il primo campione di un flusso dice dove inizia.
///
/// Come il modello vero, flussi diversi possono dare tempi un po' diversi
/// alla stessa parola: il flusso k sposta i tempi di [shifts] (k-esimo, a
/// ciclo; ±1 passo da 80 ms). Alla fine del flusso ([finish]) compaiono
/// anche le parole il cui tempo (spostato) cade fino a [tailPad] dopo la
/// fine dell'audio, se la parola è iniziata davvero prima (la coda di
/// silenzio di sherpa-onnx).
class _ScriptRecognizer implements StreamingRecognizer {
  _ScriptRecognizer(
    this.script, {
    this.shifts = const [0],
    this.tailPad = 0,
    this.coldWords = const {},
  });
  final List<(double, String)> script;
  final List<double> shifts;
  final double tailPad;

  /// Pezzi in più di un flusso che parte a freddo al campione (chiave) a
  /// metà parola: il resto della parola iniziata prima, come lo scrive il
  /// modello vero.
  final Map<int, List<(double, String)>> coldWords;

  /// Le parole compaiono quando l'audio è arrivato fino a qui dopo il loro
  /// inizio (secondi).
  static const latency = 1.12;

  int opens = 0;
  int finishes = 0;
  int closes = 0;
  final fedPerStream = <int>[];

  /// Inizio del flusso nella registrazione detto da chi lo usa (audio vero,
  /// i cui campioni non sono indici): [locate] (di norma
  /// StreamingSegmenter.origin), altrimenti [hint]; null = dal primo
  /// campione.
  int? hint;
  int Function()? locate;
  int? _origin;
  int _count = 0;
  bool _finished = false;
  int _shown = 0;

  @override
  void open() {
    opens++;
    _origin = null;
    _count = 0;
    _finished = false;
    _shown = 0;
    fedPerStream.add(0);
  }

  @override
  bool accept(Float32List samples) {
    if (samples.isEmpty) return false;
    _origin ??= locate?.call() ?? hint ?? samples.first.round();
    _count += samples.length;
    fedPerStream[fedPerStream.length - 1] += samples.length;
    final n = _visible().length;
    final changed = n != _shown;
    _shown = n;
    return changed;
  }

  double get _shift => shifts[(opens - 1) % shifts.length];

  /// Parole visibili con il tempo del flusso (spostato).
  List<(double, String)> _visible() {
    final o = _origin;
    if (o == null) return const [];
    final end = (o + _count) / 16000;
    final until = end + (_finished ? tailPad : -latency);
    final sh = _shift;
    return [
      for (final w in [...?coldWords[o], ...script]..sort(
        (a, b) => a.$1.compareTo(b.$1),
      ))
        if (w.$1 * 16000 >= o && w.$1 < end && w.$1 + sh < until)
          (math.max(o / 16000, w.$1 + sh), w.$2),
    ];
  }

  @override
  void finish() {
    finishes++;
    _finished = true;
  }

  @override
  DecodedText result() {
    final o = (_origin ?? 0) / 16000;
    final v = _visible();
    return DecodedText(
      v.map((w) => w.$2).join().trim(),
      tokens: [for (final w in v) w.$2],
      timestamps: [for (final w in v) w.$1 - o],
    );
  }

  @override
  void close() => closes++;
}

/// Nemotron finto per LiveTranscriber, con lo [StreamingSegmenter] vero e
/// il riconoscitore del copione: [gate] ferma i pezzi (PC indietro);
/// [transcribeRange] fa come NemotronService ([kStreamRangeLead] di audio prima con le
/// parole scartate, [kStreamRangeTail] dopo con le parole che iniziano dopo
/// la fine scartate).
class _SegEngine implements StreamingLiveEngine {
  _SegEngine(
    this.script, {
    required this.duration,
    this.liveShifts = const [0],
    this.rangeShifts = const [0],
    this.tailPad = 0,
    this.restartAfter = 0,
    this.coldWords = const {},
  });
  final List<(double, String)> script;
  final Duration duration;
  final Map<int, List<(double, String)>> coldWords;

  /// Spostamento dei tempi dei flussi dal vivo (uno per flusso, a ciclo) e
  /// dei recuperi (uno per recupero, a ciclo): [_ScriptRecognizer.shifts].
  final List<double> liveShifts;
  final List<double> rangeShifts;
  final double tailPad;
  final double restartAfter;
  late final rec = _ScriptRecognizer(
    script,
    shifts: liveShifts,
    tailPad: tailPad,
    coldWords: coldWords,
  );
  late final seg = () {
    final s = StreamingSegmenter(rec, restartAfter: restartAfter);
    rec.locate = () => s.origin;
    return s;
  }();
  Completer<void>? gate;

  /// [flush] aspetta questo (worker lento o fermo) e poi fallisce con
  /// [flushError] (worker morto), se c'è.
  Completer<void>? flushGate;
  Object? flushError;
  int flushes = 0;

  /// Il pezzo numero [failFeed] (contando da 1) fallisce.
  int? failFeed;
  final feeds = <(int, int)>[];
  final resumes = <bool>[];
  final ranges = <(Duration, Duration)>[];

  @override
  String get modelId => kNemotronId;

  @override
  Future<LiveStep> feed(
    int start,
    Float32List samples, {
    bool partial = true,
    bool resume = false,
  }) async {
    feeds.add((start, samples.length));
    resumes.add(resume);
    final fails = failFeed == feeds.length;
    final g = gate;
    if (g != null) await g.future;
    if (fails) throw StateError('rotto');
    return seg.feed(start, samples, partial: partial, resume: resume);
  }

  @override
  Future<LiveStep> flush() async {
    flushes++;
    final g = flushGate;
    if (g != null) await g.future;
    final err = flushError;
    if (err != null) throw err;
    return seg.flush();
  }

  @override
  Future<List<TranscriptSegment>> transcribeRange(
    File wav,
    Duration start,
    Duration end,
  ) async {
    final k = ranges.length;
    ranges.add((start, end));
    const pre = kStreamRangeLead;
    final r = _ScriptRecognizer(
      script,
      shifts: [rangeShifts[k % rangeShifts.length]],
      tailPad: tailPad,
    );
    final s = StreamingSegmenter(r, restartAfter: 0);
    r.locate = () => s.origin;
    final lead = start > pre ? start - pre : Duration.zero;
    final more = end + kStreamRangeTail;
    final readTo = end < duration ? (more < duration ? more : duration) : end;
    if (start > Duration.zero) s.skipUntil(durationToSamples(start));
    if (readTo > end) s.keepUntil(durationToSamples(end));
    r.hint = durationToSamples(lead);
    final out = <TranscriptSegment>[];
    var at = durationToSamples(lead);
    final stop = durationToSamples(readTo);
    while (at < stop) {
      final n = math.min(30 * 16000, stop - at);
      out.addAll(s.feed(at, Float32List(n), partial: false).committed);
      at += n;
    }
    out.addAll(s.flush().committed);
    return out;
  }

  @override
  Future<void> close() async => seg.close();
}

/// Parole di [segs] senza punteggiatura né maiuscole.
List<String> _plain(Iterable<TranscriptSegment> segs) => [
  for (final s in segs)
    for (final w in s.text.toLowerCase().replaceAll('.', ' ').split(' '))
      if (w.isNotEmpty) w,
];

/// Audio di prova da [start] (campione della registrazione): ogni campione
/// vale il suo indice.
Float32List _span(int start, int n) =>
    Float32List.fromList([for (var i = 0; i < n; i++) (start + i).toDouble()]);

/// [seg] riceve l'audio da [from] a [to] secondi a pezzi da 0,1 s: frasi
/// confermate, in ordine.
List<TranscriptSegment> _feed(
  StreamingSegmenter seg,
  double from,
  double to, {
  List<LiveStep>? steps,
}) {
  final out = <TranscriptSegment>[];
  var at = (from * 16000).round();
  final end = (to * 16000).round();
  while (at < end) {
    final n = math.min(1600, end - at);
    final s = seg.feed(at, _span(at, n));
    steps?.add(s);
    out.addAll(s.committed);
    at += n;
  }
  return out;
}

/// Parole di [text] come pezzi, una ogni [gap] secondi da [start].
List<(double, String)> _words(String text, double start, {double gap = 0.3}) {
  final ws = text.split(' ');
  return [for (var i = 0; i < ws.length; i++) (start + i * gap, ' ${ws[i]}')];
}

Uint8List _pcm(double seconds) {
  final n = (seconds * 16000).round();
  final s = Int16List(n);
  for (var i = 0; i < n; i++) {
    s[i] = (8000 * math.sin(2 * math.pi * 220 * i / 16000)).round();
  }
  return s.buffer.asUint8List();
}

Duration sec(num s) => Duration(milliseconds: (s * 1000).round());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const speechChannel = MethodChannel(SystemSpeech.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Future<void> fromSystem(String method, Map<String, Object?> args) =>
      messenger.handlePlatformMessage(
        SystemSpeech.channelName,
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );
  tearDown(() => messenger.setMockMethodCallHandler(speechChannel, null));

  group('Nemotron: un flusso solo, frasi dai tempi delle parole', () {
    test('testo provvisorio mentre si parla, frase definitiva appena inizia '
        'la parola dopo il punto, tempi della registrazione', () {
      final rec = _ScriptRecognizer([
        ..._words('Buongiorno a tutti.', 2.0),
        // pausa breve dopo il punto (meno di [commitGap] con il ritardo)
        ..._words('Oggi parliamo di integrali.', 2.9),
      ]);
      final seg = StreamingSegmenter(rec);
      final steps = <LiveStep>[];
      // la registrazione è già a 2 s quando parte il testo dal vivo
      final committed = _feed(seg, 2, 5, steps: steps);
      expect(committed.single.text, 'Buongiorno a tutti.');
      expect(committed.single.start.inMilliseconds, closeTo(2000, 1));
      expect(committed.single.end.inMilliseconds, closeTo(2900, 1));
      // prima della frase definitiva il testo provvisorio la mostrava
      final partials = [
        for (final s in steps)
          if (s.partial case final t? when t.isNotEmpty) t,
      ];
      expect(partials.first, 'Buongiorno');
      expect(partials, contains('Buongiorno a tutti.'));
      // la frase dopo resta provvisoria, con le parole e i loro tempi
      final last = steps.lastWhere((s) => s.partial != null);
      expect(last.partial, startsWith('Oggi'));
      expect(last.partialWords.first.start!.inMilliseconds, closeTo(2900, 1));
      expect(last.speaking, isTrue);
      expect(last.stableUntil.inMilliseconds, closeTo(2900, 1));
      expect(rec.opens, 1);
    });

    test('a una pausa il testo provvisorio diventa definitivo senza '
        'azzerare il flusso (nessuna parola persa)', () {
      final rec = _ScriptRecognizer([
        ..._words('non appena usciti dalla corrente', 1),
        // 2 s di pausa
        ..._words('tornare a nuoto non risulterà difficile', 4.5),
        ..._words('nelle loro celle', 8),
      ]);
      final seg = StreamingSegmenter(rec);
      final out = _feed(seg, 0, 12);
      out.addAll(seg.flush().committed);
      final text = out.map((s) => s.text).join(' ');
      expect(
        text,
        'non appena usciti dalla corrente tornare a nuoto non risulterà '
        'difficile nelle loro celle',
      );
      expect(out.length, greaterThanOrEqualTo(2));
      // un flusso solo per tutta la lezione: mai riaperto alle pause
      expect(rec.opens, 1);
      for (var i = 1; i < out.length; i++) {
        expect(out[i].start, greaterThanOrEqualTo(out[i - 1].end));
      }
    });

    test('parlato senza pause né punti: si chiude nel punto con la pausa più '
        'lunga, dopo ~20 s', () {
      final words = [
        ..._words(List.filled(40, 'parola').join(' '), 0),
        // pausa un po' più lunga fra due parole a ~12 s (con il ritardo del
        // modello resta sotto [commitGap]: nessuna frase chiusa lì)
        ..._words(List.filled(50, 'ancora').join(' '), 12.06),
      ];
      final rec = _ScriptRecognizer(words);
      final seg = StreamingSegmenter(rec);
      final out = _feed(seg, 0, 24);
      expect(out, isNotEmpty);
      expect(out.first.text.split(' ').every((w) => w == 'parola'), isTrue);
      expect(out.first.end.inMilliseconds, closeTo(12060, 1));
    });

    test('dopo [restartAfter] e a una pausa lunga si apre un flusso nuovo con '
        'un po\' di audio prima: niente parole doppie o perse', () {
      final rec = _ScriptRecognizer([
        ..._words('prima frase della lezione', 1),
        ..._words('seconda frase dopo la pausa lunga', 9),
        ..._words('terza frase nel flusso nuovo', 14),
      ]);
      final seg = StreamingSegmenter(rec, restartAfter: 5, preroll: 1);
      final out = _feed(seg, 0, 20);
      out.addAll(seg.flush().committed);
      expect(rec.opens, greaterThanOrEqualTo(2));
      expect(
        out.map((s) => s.text).join(' '),
        'prima frase della lezione seconda frase dopo la pausa lunga terza '
        'frase nel flusso nuovo',
      );
      final second = out.firstWhere((s) => s.text.startsWith('seconda'));
      expect(second.start.inMilliseconds, closeTo(9000, 1));
    });

    test('flusso nuovo con una parola appena iniziata nell\'audio non ancora '
        'decodificato: è del flusso nuovo, intera, una volta sola', () {
      final rec = _ScriptRecognizer([
        ..._words('prima frase della lezione', 5.1),
        // inizia 0,4 s prima del cambio di flusso (a 9 s di audio, dopo 3 s
        // senza parole): il vecchio flusso non l'ha ancora data
        (8.6, ' attraversa'),
        ..._words('il cambio di flusso', 9.2),
      ]);
      final seg = StreamingSegmenter(rec, restartAfter: 7, preroll: 1);
      final out = _feed(seg, 0, 13);
      out.addAll(seg.flush().committed);
      expect(rec.opens, 2);
      expect(
        out.map((s) => s.text).join(' '),
        'prima frase della lezione attraversa il cambio di flusso',
      );
      final w = out.firstWhere((s) => s.text.startsWith('attraversa'));
      expect(w.start.inMilliseconds, closeTo(8600, 1));
    });

    test('dopo un buco le parole dei primi 0,8 s sono del recupero; un '
        'recupero tiene solo le parole che iniziano prima della sua fine', () {
      final words = [
        ..._words('prima del buco', 0.2),
        (21.6, ' sua'),
        (22.0, ' mia'),
      ];
      final rec = _ScriptRecognizer(words);
      final seg = StreamingSegmenter(rec);
      _feed(seg, 0, 1.5);
      _feed(seg, 21, 23);
      expect(seg.flush().committed.single.text, 'mia');
      // il recupero dello stesso tratto, fino a 21,8 s, con l'audio dopo
      final rr = _ScriptRecognizer(words);
      final r = StreamingSegmenter(rr)
        ..skipUntil(19 * 16000)
        ..keepUntil((21.8 * 16000).round());
      final got = _feed(r, 19, 23)..addAll(r.flush().committed);
      expect(got.single.text, 'sua');
    });

    test('tratto saltato (PC indietro): flusso chiuso e uno nuovo dal punto '
        'dopo il buco, tempi giusti', () {
      final rec = _ScriptRecognizer([
        ..._words('prima del buco', 0.2),
        // dopo i primi 0,8 s (quelli sono del recupero)
        ..._words('dopo il buco', 21.9),
      ]);
      final seg = StreamingSegmenter(rec);
      final before = _feed(seg, 0, 1.5);
      expect(before, isEmpty);
      final after = _feed(seg, 21, 23);
      expect(after.first.text, 'prima del buco');
      expect(rec.finishes, 1);
      expect(rec.opens, 2);
      final last = seg.flush().committed.single;
      expect(last.text, 'dopo il buco');
      expect(last.start.inMilliseconds, closeTo(21900, 1));
    });

    test('buco con i tempi spostati di un passo: la parola che il vecchio '
        'flusso data dopo la fine del suo audio è del recupero, una volta '
        'sola', () {
      final words = [
        ..._words('prima del', 0.2),
        // il vecchio flusso (+160 ms) la data a 1,51 s, entro un passo dalla
        // fine del suo audio (1,5 s): sua; il recupero (+100 ms) la data a
        // 1,45 s e la scarta
        (1.35, ' due'),
        // il vecchio flusso la data a 1,61 s, oltre un passo dalla fine,
        // nella coda di silenzio: è del recupero, che la data a 1,55 s
        (1.45, ' tre'),
        ..._words('dopo il buco', 21.9),
      ];
      final seg = StreamingSegmenter(
        _ScriptRecognizer(words, shifts: const [0.16], tailPad: 0.3),
      );
      final live = _feed(seg, 0, 1.5)..addAll(_feed(seg, 21, 23));
      live.addAll(seg.flush().committed);
      final r = StreamingSegmenter(
        _ScriptRecognizer(words, shifts: const [0.1], tailPad: 0.3),
      )
        ..skipUntil(24000)
        ..keepUntil((21.8 * 16000).round());
      final got = _feed(r, 0, 23)..addAll(r.flush().committed);
      expect(_plain(live), ['prima', 'del', 'due', 'dopo', 'il', 'buco']);
      expect(_plain(got), ['tre']);
    });

    test('buco: la parola che il vecchio flusso data proprio alla fine del suo '
        'audio, e il recupero prima, resta del vecchio flusso (non si perde)',
        () {
      final words = [
        ..._words('prima del', 0.2),
        // vecchio flusso (+80 ms): 1,50 s, la fine del suo audio; recupero
        // (+30 ms): 1,45 s, prima dell'inizio del recupero
        (1.42, ' con'),
        ..._words('dopo il buco', 21.9),
      ];
      final seg = StreamingSegmenter(
        _ScriptRecognizer(words, shifts: const [0.08], tailPad: 0.3),
      );
      final live = _feed(seg, 0, 1.5)..addAll(_feed(seg, 21, 23));
      live.addAll(seg.flush().committed);
      final r = StreamingSegmenter(
        _ScriptRecognizer(words, shifts: const [0.03], tailPad: 0.3),
      )
        ..skipUntil(24000)
        ..keepUntil((21.8 * 16000).round());
      final got = _feed(r, 0, 23)..addAll(r.flush().committed);
      expect([..._plain(live), ..._plain(got)], [
        'prima',
        'del',
        'con',
        'dopo',
        'il',
        'buco',
      ]);
    });

    test('una parola iniziata prima di un limite resta intera, con i pezzi '
        'dopo il limite; chi ha l\'audio dopo ne scarta i pezzi', () {
      // il flusso dal vivo (+100 ms) data «ci» a 1,50 s e i pezzi dopo a
      // 1,57 e 1,59 s: l'ultimo oltre il limite (fine dell'audio, 1,5 s, più
      // un passo)
      final words = [
        (0.4, ' sì'),
        (1.40, ' ci'),
        (1.47, 'a'),
        (1.49, 'o'),
        (22.0, ' dopo'),
      ];
      final seg = StreamingSegmenter(
        _ScriptRecognizer(words, shifts: const [0.1], tailPad: 0.3),
      );
      final live = _feed(seg, 0, 1.5)..addAll(_feed(seg, 21, 23));
      live.addAll(seg.flush().committed);
      expect(_plain(live), ['sì', 'ciao', 'dopo']);
      final r = StreamingSegmenter(_ScriptRecognizer(words))
        ..skipUntil(24000)
        ..keepUntil((21.8 * 16000).round());
      final got = _feed(r, 0, 23)..addAll(r.flush().committed);
      expect(got, isEmpty);
    });

    test('recupero di un tratto: le parole dell\'audio dato prima si '
        'scartano', () {
      final rec = _ScriptRecognizer([
        ..._words('già trascritto', 3),
        ..._words('da recuperare adesso', 5.2),
      ]);
      final seg = StreamingSegmenter(rec)..skipUntil(5 * 16000);
      final out = _feed(seg, 3, 7);
      out.addAll(seg.flush().committed);
      expect(out.map((s) => s.text).join(' '), 'da recuperare adesso');
    });

    test('etichette della lingua tolte dal testo', () {
      final rec = _ScriptRecognizer([
        (0.1, '<it-IT>'),
        ..._words('ciao a tutti', 0.2),
      ]);
      final seg = StreamingSegmenter(rec);
      _feed(seg, 0, 2);
      expect(seg.flush().committed.single.text, 'ciao a tutti');
    });
  });

  group('testo: frasi, ripetizioni, audio in attesa', () {
    test('parole ripetute a ciclo tolte, le ripetizioni vere restano', () {
      expect(
        collapseRepeats(
          'Non è veramente gestando, stiamo stando stando stando stando '
          'stando.',
        ),
        'Non è veramente gestando, stiamo stando.',
      );
      expect(collapseRepeats('bene, bene, bene noi'), 'bene, bene, bene noi');
      expect(collapseRepeats('seminando piano piano'), 'seminando piano piano');
      expect(collapseRepeats('a metà a metà a metà a Apple'), 'a metà a Apple');
      final ws = collapseRepeatedWords([
        for (var i = 0; i < 5; i++)
          HypWord('stando', start: sec(i), end: sec(i + 1)),
      ]);
      expect(ws.single.text, 'stando');
      expect((ws.single.start, ws.single.end), (sec(0), sec(5)));
    });

    test('frasi divise alla punteggiatura con i tempi dei pezzi', () {
      const d = DecodedText(
        'Buongiorno a tutti. Oggi parliamo di integrali. Bene.',
        tokens: [
          '▁Buon',
          'giorno',
          '▁a',
          '▁tutti',
          '.',
          '▁Oggi',
          '▁parliamo',
          '▁di',
          '▁integrali',
          '.',
          '▁Bene',
          '.',
        ],
        timestamps: [
          0.0,
          0.2,
          0.5,
          0.6,
          0.9,
          1.4,
          1.7,
          2.0,
          2.2,
          2.8,
          3.2,
          3.5,
        ],
      );
      final out = splitSentences(
        d,
        const Duration(seconds: 10),
        const Duration(seconds: 14),
      );
      expect(out.map((s) => s.text), [
        'Buongiorno a tutti.',
        // «Bene.» (una parola) si unisce alla frase prima
        'Oggi parliamo di integrali. Bene.',
      ]);
      expect(out[0].start, const Duration(seconds: 10));
      expect(out[0].end, const Duration(milliseconds: 11400));
      expect(out[1].start, const Duration(milliseconds: 11400));
      expect(out[1].end, const Duration(seconds: 14));
      // senza pezzi: una frase sola con i tempi del tratto
      final one = splitSentences(
        const DecodedText('ciao'),
        Duration.zero,
        sec(1),
      ).single;
      expect((one.start, one.end, one.text), (Duration.zero, sec(1), 'ciao'));
      expect(splitSentences(const DecodedText(' '), Duration.zero, sec(1)), []);
    });

    test('parole con i tempi dai pezzi (spazio o «▁» all\'inizio)', () {
      const d = DecodedText(
        'Oggi parliamo.',
        tokens: [' Og', 'gi', ' parl', 'iamo', '.'],
        timestamps: [0.0, 0.1, 0.4, 0.6, 0.8],
      );
      final w = wordsOfDecoded(d, sec(10), sec(11));
      expect(w.map((x) => x.text), ['Oggi', 'parliamo.']);
      expect(w[1].start, const Duration(milliseconds: 10400));
    });

    test('copyWith: con un testo nuovo l\'inizio dell\'ultima parola si perde, '
        'salvo passarlo', () {
      const s = TranscriptSegment(
        Duration(seconds: 1),
        Duration(seconds: 2),
        'detto di',
        lastWordStart: Duration(milliseconds: 1700),
      );
      expect(s.copyWith(text: 'detto').lastWordStart, isNull);
      expect(
        s.copyWith(text: 'di', lastWordStart: const Duration(seconds: 1))
            .lastWordStart,
        const Duration(seconds: 1),
      );
      expect(
        s.copyWith(end: const Duration(seconds: 3)).lastWordStart,
        const Duration(milliseconds: 1700),
      );
      expect(s.copyWith(start: Duration.zero).lastWordStart, s.lastWordStart);
    });

    test('unione: un pezzo che rilegge la fine del testo già scritto e va '
        'oltre si mette dopo, senza ripetere e senza perdere le parole nuove',
        () {
      TranscriptSegment w(double t, String x) => TranscriptSegment(
        sec(t),
        sec(t + 0.25),
        x,
      );
      final m = TranscriptMerger()
        ..add([
          for (var i = 0; i < 4; i++) w(48 + i * 0.3, 'parola${160 + i}'),
        ]);
      // l'ultimo tratto a fine registrazione: da 48 s, un secondo prima
      // della fine dell'ultima finestra
      m.add([for (var i = 0; i < 6; i++) w(48 + i * 0.3, 'parola${160 + i}')]);
      expect(m.text, 'parola160 parola161 parola162 parola163 parola164 '
          'parola165');
      // un pezzo che sta prima del testo dopo (con un buco in mezzo) resta
      // prima, e la fine ripetuta si toglie
      final n = TranscriptMerger()
        ..add([w(0, 'inizio')])
        ..add([w(10, 'dopo'), w(10.3, 'ancora')]);
      n.add([w(5, 'recupero'), w(9.9, 'dopo')]);
      expect(n.text, 'inizio recupero dopo ancora');
    });

    test('frasi con l\'inizio della loro ultima parola dai pezzi (anche di più '
        'pezzi)', () {
      final segs = splitSentences(
        const DecodedText(
          'Va bene così. Allora diciamo ciao',
          tokens: [
            ' Va',
            ' bene',
            ' così',
            '.',
            ' Allora',
            ' diciamo',
            ' ci',
            'ao',
          ],
          timestamps: [0.0, 0.3, 0.5, 0.7, 1.0, 1.2, 1.4, 1.48],
        ),
        const Duration(seconds: 10),
        const Duration(seconds: 12),
      );
      expect(segs.map((s) => s.text), ['Va bene così.', 'Allora diciamo ciao']);
      expect(segs[0].lastWordStart, const Duration(milliseconds: 10500));
      expect(segs[1].lastWordStart, const Duration(milliseconds: 11400));
      // non si salva
      expect(segs[1].toJson().keys, ['s', 'e', 't']);
    });

    test('parola ripetuta al confine di un tratto recuperato: tolta anche se '
        'corta, solo nel tratto sovrapposto apposta; fuori una ripetizione '
        'vera resta', () {
      TranscriptSegment seg(int ms, int endMs, String t) => TranscriptSegment(
        Duration(milliseconds: ms),
        Duration(milliseconds: endMs),
        t,
      );
      const d = Duration(milliseconds: 1000);
      List<String> head(TranscriptSegment s, {Duration? limit = d}) => [
        for (final x in trimJoinRepeats(
          [s],
          before: seg(0, 1000, 'uno due tre e'),
          headBefore: limit,
        ))
          '$x',
      ];
      // prima del confine (1 s): la stessa parola data da tutti e due
      expect(head(seg(920, 2000, 'E quattro')), ['[920-2000] quattro']);
      expect(head(seg(990, 1300, 'e.')), isEmpty);
      // dal confine in poi: ripetizione vera, anche subito dopo
      expect(head(seg(1000, 2000, 'e quattro')), ['[1000-2000] e quattro']);
      expect(head(seg(1100, 2000, 'e quattro')), ['[1100-2000] e quattro']);
      // senza confine (tratti contigui fra due recuperi): niente
      expect(head(seg(920, 2000, 'e quattro'), limit: null), [
        '[920-2000] e quattro',
      ]);
      // parola diversa
      expect(head(seg(950, 2000, 'di quattro')), ['[950-2000] di quattro']);

      // dalla parte dopo: l'ultima parola recuperata (inizio dai pezzi del
      // riconoscitore) da 4 s in poi e la prima del testo dopo entro 0,5 s
      List<String> tail(int lastMs, int afterMs, {bool known = true}) => [
        for (final x in trimJoinRepeats(
          [
            TranscriptSegment(
              const Duration(milliseconds: 3000),
              const Duration(milliseconds: 4700),
              'detto di',
              lastWordStart: known ? Duration(milliseconds: lastMs) : null,
            ),
          ],
          after: seg(afterMs, afterMs + 900, 'di nuovo'),
          tailFrom: const Duration(milliseconds: 4000),
        ))
          '$x',
      ];
      expect(tail(4100, 4400), ['[3000-4700] detto']);
      // ultima parola prima del tratto sovrapposto: resta
      expect(tail(3900, 4300), ['[3000-4700] detto di']);
      // la parola dopo più lontana di 0,5 s: resta
      expect(tail(4100, 4700), ['[3000-4700] detto di']);
      // senza l'inizio dell'ultima parola (più parole): niente
      expect(tail(4100, 4400, known: false), ['[3000-4700] detto di']);
      // overlapWords da solo non toglie una parola corta
      expect(overlapWords(['tre', 'e'], ['e', 'quattro']), 0);
    });

    test('audio in attesa: al massimo 4 s per passo, con il resto in ordine; '
        'tutto con all', () {
      final b = PcmBacklog();
      for (var i = 0; i < 100; i++) {
        b.add(i * 1600, Float32List.fromList(List.filled(1600, i / 100)));
      }
      final got = <int>[];
      var next = 0;
      for (var t = b.take(); t != null; t = b.take()) {
        expect(t.start, next);
        expect(t.samples.length, lessThanOrEqualTo(4 * 16000));
        // i campioni restano quelli giusti anche a metà di un pezzo
        expect(t.samples.first, closeTo((t.start ~/ 1600) / 100, 1e-6));
        final lastAt = t.start + t.samples.length - 1;
        expect(t.samples.last, closeTo((lastAt ~/ 1600) / 100, 1e-6));
        next = t.start + t.samples.length;
        got.add(t.samples.length);
      }
      expect(got, [64000, 64000, 32000]);
      expect(b.length, 0);
      for (var i = 0; i < 60; i++) {
        b.add(160000 + i * 1600, Float32List(1600));
      }
      final all = b.take(all: true)!;
      expect(all.samples.length, 96000);
      expect(all.start, 160000);
    });

    test('audio in attesa: si manda tutto, oltre 30 s si salta il vecchio', () {
      final b = PcmBacklog();
      expect(b.take(), isNull);
      b.add(0, Float32List(1600));
      expect(b.take(), isNull, reason: 'meno di 0,2 s');
      b.add(1600, Float32List(4800));
      final t = b.take()!;
      expect(t.start, 0);
      expect(t.samples.length, 6400);
      expect(t.dropped, isNull);
      // 40 s in attesa: restano gli ultimi ~8 s, il resto è da recuperare
      for (var i = 0; i < 400; i++) {
        b.add(6400 + i * 1600, Float32List(1600));
      }
      final late = b.take(all: true)!;
      expect(late.dropped!.from, 6400);
      expect(late.dropped!.to, late.start);
      expect(late.samples.length, 8 * 16000);
      expect(late.start + late.samples.length, 6400 + 400 * 1600);
    });
  });

  group('Nemotron nel registratore (PC e Mac)', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('un_nm_'));
    tearDown(() => tmp.delete(recursive: true));

    WhisperService service(
      FakeNemotron nm, {
      WhisperHost host = WhisperHost.windows,
      List<String>? used,
    }) => WhisperService(
      baseDir: () async => tmp,
      host: host,
      freeSpace: (_) async => null,
      nemotron: nm,
      livePlugin: (model, id) {
        used?.add(id);
        return _NoLive(id);
      },
    );

    Future<File> wav(double seconds) async {
      final f = File(p.join(tmp.path, 'rec.wav'));
      await writeWav16k(f, Int16List.view(_pcm(seconds).buffer));
      return f;
    }

    test('testo dal vivo con Nemotron nella lingua della lezione, tratti '
        'mancanti recuperati', () async {
      final eng = FakeStreamEngine();
      final nm = FakeNemotron(tmp, engine: eng);
      final live = LiveTranscriber(service(nm));
      final f = await wav(3);
      await live.begin(f, sampleRate: 16000, channels: 1);
      expect(live.engine, LiveEngine.nemotron);
      expect(live.state, LiveState.running);
      expect(live.sourceLabel, 'trascrizione dal vivo con Nemotron');
      expect(nm.liveLanguage, 'it');
      for (var i = 0; i < 10; i++) {
        live.onPcm(_pcm(0.2));
        live.onAudio(Duration(milliseconds: 200 * (i + 1)));
        await live.settle();
      }
      expect(live.segments, isNotEmpty);
      expect(live.segments.first.start, Duration.zero);
      // orari continui: ogni pezzo parte dove finisce il precedente
      final starts = eng.feeds.map((f) => f.$1).toList();
      for (var i = 1; i < eng.feeds.length; i++) {
        expect(starts[i], eng.feeds[i - 1].$1 + eng.feeds[i - 1].$2);
      }
      // fine: l'audio dopo l'ultimo tratto definitivo si recupera
      final pending = live.finish(const Duration(seconds: 3));
      expect(
        pending.single.start,
        lessThanOrEqualTo(const Duration(seconds: 2)),
      );
      expect(pending.single.end, const Duration(seconds: 3));
      await live.recover(pending, f);
      expect(eng.ranges.single.$2, const Duration(seconds: 3));
      expect(live.segments.where((s) => s.text.startsWith('recupero')), [
        isA<TranscriptSegment>(),
      ]);
      await live.close();
      expect(eng.closed, isTrue);
    });

    test('lezione in inglese: Nemotron fissato sull\'inglese', () async {
      final nm = FakeNemotron(tmp, engine: FakeStreamEngine());
      final live = LiveTranscriber(service(nm), locale: 'en-US');
      await live.begin(await wav(1), sampleRate: 16000, channels: 1);
      expect(nm.liveLanguage, 'en');
      await live.close();
    });

    test(
      'modello da scaricare: si registra intanto, poi tutto con Nemotron',
      () async {
        final eng = FakeStreamEngine();
        final nm = FakeNemotron(tmp, isInstalled: false, engine: eng);
        final live = LiveTranscriber(service(nm));
        final f = await wav(4);
        final started = live.begin(f, sampleRate: 16000, channels: 1);
        await Future<void>.delayed(Duration.zero);
        expect(nm.downloadStarted, isTrue);
        expect(live.downloading, isTrue);
        expect(live.downloadWhat, contains('Nemotron'));
        for (var i = 0; i < 20; i++) {
          live.onPcm(_pcm(0.2));
          live.onAudio(Duration(milliseconds: 200 * (i + 1)));
        }
        expect(eng.feeds, isEmpty);
        // fine registrazione con il download ancora in corso
        final pending = live.finish(const Duration(seconds: 4));
        expect(pending.first.start, Duration.zero);
        expect(pending.last.end, const Duration(seconds: 4));
        expect(live.busy, isTrue);
        nm.finishDownload();
        await started;
        await live.recover(pending, f);
        expect(eng.ranges.first.$1, Duration.zero);
        expect(live.segments.first.text, 'recupero 0');
        await live.close();
      },
    );

    test(
      'modello incluso nell\'app: subito Nemotron, nessun download',
      () async {
        final nm = FakeNemotron(
          tmp,
          isInstalled: false,
          engine: FakeStreamEngine(),
        )..bundled = true;
        final live = LiveTranscriber(service(nm));
        await live.begin(await wav(1), sampleRate: 16000, channels: 1);
        expect(nm.downloadStarted, isFalse);
        expect(live.downloading, isFalse);
        expect(live.engine, LiveEngine.nemotron);
        expect(live.state, LiveState.running);
        await live.close();
      },
    );

    test('download annullato: niente Nemotron, la registrazione va', () async {
      final nm = FakeNemotron(tmp, isInstalled: false);
      final live = LiveTranscriber(service(nm));
      final started = live.begin(
        File(p.join(tmp.path, 'x.wav')),
        sampleRate: 16000,
        channels: 1,
      );
      await Future<void>.delayed(Duration.zero);
      live.cancelDownload();
      await started;
      expect(live.downloading, isFalse);
      // nessun modello Whisper scaricato: niente testo dal vivo
      expect(live.engine, LiveEngine.none);
      expect(live.state, LiveState.unavailable);
      await live.close();
    });

    test(
      'Nemotron non può girare (RAM): ripiego sul modello Whisper scaricato',
      () async {
        final models = Directory(p.join(tmp.path, 'whisper', 'models'))
          ..createSync(recursive: true);
        File(p.join(models.path, 'ggml-small.bin')).writeAsStringSync('m');
        final used = <String>[];
        final nm = FakeNemotron(tmp, reason: 'Servono 4 GB di RAM.');
        final w = WhisperService(
          baseDir: () async => tmp,
          host: WhisperHost.macos,
          freeSpace: (_) async => null,
          nemotron: nm,
          macCliCandidates: const [],
          processRunner: (_, _) async => ProcessResult(0, 1, '', ''),
          livePlugin: (model, id) {
            used.add(id);
            return _NoLive(id);
          },
        );
        final live = LiveTranscriber(w);
        await live.begin(
          File(p.join(tmp.path, 'x.wav')),
          sampleRate: 16000,
          channels: 1,
        );
        expect(live.nemotronUnavailable, 'Servono 4 GB di RAM.');
        expect(live.engine, LiveEngine.whisper);
        expect(used, ['small']);
        expect(live.quick, isFalse);
        await live.close();
      },
    );

    test('PC indietro: il tratto saltato si recupera dopo il salvataggio senza '
        'parole doppie né perse', () async {
      // parlato continuo: una parola ogni 0,3 s per 60 s, un punto ogni 8
      final script = [
        for (var i = 0; i < 200; i++) (i * 0.3, ' p$i${i % 8 == 7 ? '.' : ''}'),
      ];
      final eng = _SegEngine(script, duration: const Duration(seconds: 60));
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(60);
      await live.begin(f, sampleRate: 16000, channels: 1);
      // il primo pezzo resta fermo mentre arrivano 40 s di audio
      eng.gate = Completer<void>();
      for (var i = 0; i < 200; i++) {
        live.onPcm(_pcm(0.2));
        live.onAudio(Duration(milliseconds: 200 * (i + 1)));
      }
      final g = eng.gate!;
      eng.gate = null;
      g.complete();
      while (live.busy) {
        await live.settle();
      }
      expect(live.state, LiveState.lagging);
      for (var i = 200; i < 300; i++) {
        live.onPcm(_pcm(0.2));
        live.onAudio(Duration(milliseconds: 200 * (i + 1)));
        await live.settle();
      }
      final pending = live.finish(const Duration(seconds: 60));
      // il tratto saltato parte dove l'audio è stato tolto, non prima
      expect(pending.first.start, const Duration(milliseconds: 200));
      await live.recover(pending, f);
      expect(_plain(live.segments), [for (var i = 0; i < 200; i++) 'p$i']);
      await live.close();
    });

    test('fine registrazione a metà frase: le parole ancora da decodificare '
        'si recuperano, nessuna doppia', () async {
      final script = [
        for (var i = 0; i < 40; i++) (i * 0.3, ' w$i${i % 6 == 5 ? '.' : ''}'),
      ];
      final eng = _SegEngine(script, duration: const Duration(seconds: 12));
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(12);
      await live.begin(f, sampleRate: 16000, channels: 1);
      for (var i = 0; i < 60; i++) {
        live.onPcm(_pcm(0.2));
        live.onAudio(Duration(milliseconds: 200 * (i + 1)));
        await live.settle();
      }
      final pending = live.finish(const Duration(seconds: 12));
      await live.recover(pending, f);
      expect(_plain(live.segments), [for (var i = 0; i < 40; i++) 'w$i']);
      await live.close();
    });

    test(
      'fine registrazione con flush (come il registratore): l\'ultimo '
      'audio va al flusso, niente da recuperare dopo, nessuna parola persa',
      () async {
        final script = [
          for (var i = 0; i < 40; i++)
            (i * 0.3, ' w$i${i % 6 == 5 ? '.' : ''}'),
        ];
        final eng = _SegEngine(script, duration: const Duration(seconds: 12));
        final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
        final f = await wav(12);
        await live.begin(f, sampleRate: 16000, channels: 1);
        // l'ultimo pezzo (0,1 s, meno del minimo) resta in attesa fino al flush
        for (var i = 0; i < 119; i++) {
          live.onPcm(_pcm(0.1));
          live.onAudio(Duration(milliseconds: 100 * (i + 1)));
          await live.settle();
        }
        live.onPcm(_pcm(0.1));
        await live.flush();
        final pending = live.finish(const Duration(seconds: 12));
        expect(pending, isEmpty);
        expect(eng.ranges, isEmpty);
        expect(_plain(live.segments), [for (var i = 0; i < 40; i++) 'w$i']);
        await live.close();
      },
    );

    // ---- fine della registrazione con Nemotron lento, fermo o morto

    /// Parlato continuo: una parola ogni 0,3 s, un punto ogni 8.
    List<(double, String)> speech(int n, {double from = 0}) => [
      for (var i = 0; i < n; i++)
        (from + i * 0.3, ' p$i${i % 8 == 7 ? '.' : ''}'),
    ];

    /// Pezzi da 0,2 s dal pezzo [from] a [to] (escluso).
    Future<void> push(
      LiveTranscriber live,
      int from,
      int to, {
      bool settle = true,
    }) async {
      for (var i = from; i < to; i++) {
        live.onPcm(_pcm(0.2));
        live.onAudio(Duration(milliseconds: 200 * (i + 1)));
        if (settle) await live.settle();
      }
    }

    test('fine registrazione con il PC indietro (tratti già saltati): niente '
        'attesa del flusso nemmeno con un passo fermo, il tratto finale si '
        'recupera dopo, nessuna parola doppia o persa', () async {
      final eng = _SegEngine(speech(200), duration: const Duration(seconds: 60));
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(60);
      await live.begin(f, sampleRate: 16000, channels: 1);
      eng.gate = Completer<void>();
      await push(live, 0, 200, settle: false);
      var g = eng.gate!;
      eng.gate = null;
      g.complete();
      while (live.busy) {
        await live.settle();
      }
      expect(live.state, LiveState.lagging);
      await push(live, 200, 280);
      // il PC si blocca sugli ultimi 4 s
      eng.gate = Completer<void>();
      await push(live, 280, 300, settle: false);
      expect(live.busy, isTrue);
      final sw = Stopwatch()..start();
      await live.flush();
      expect(sw.elapsedMilliseconds, lessThan(500));
      expect(eng.flushes, 0);
      final pending = live.finish(const Duration(seconds: 60));
      expect(pending.last.end, const Duration(seconds: 60));
      g = eng.gate!;
      eng.gate = null;
      g.complete();
      await live.recover(pending, f);
      expect(_plain(live.segments), [for (var i = 0; i < 200; i++) 'p$i']);
      await live.close();
    });

    test('fine registrazione mentre il passo che chiude il flusso dopo un buco '
        'è ancora in corso: le parole provvisorie prima del buco si recuperano',
        () async {
      final eng = _SegEngine(speech(166), duration: const Duration(seconds: 50));
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(50);
      await live.begin(f, sampleRate: 16000, channels: 1);
      // 10 s al passo: le ultime parole sono ancora provvisorie
      await push(live, 0, 50);
      expect(live.partial, isNotEmpty);
      // un passo fermo mentre arrivano 40 s: poi si salta
      eng.gate = Completer<void>();
      await push(live, 50, 250, settle: false);
      final g = eng.gate!;
      // il passo dopo il buco (che chiude il flusso vecchio) resta fermo
      eng.gate = Completer<void>();
      final fed = eng.feeds.length;
      g.complete();
      while (eng.feeds.length == fed) {
        await Future<void>.delayed(Duration.zero);
      }
      final sw = Stopwatch()..start();
      await live.flush();
      expect(sw.elapsedMilliseconds, lessThan(500));
      final pending = live.finish(const Duration(seconds: 50));
      // il tratto prima del buco, il buco e la fine
      expect(pending.first.end, const Duration(milliseconds: 10200));
      final g2 = eng.gate!;
      eng.gate = null;
      g2.complete();
      await live.recover(pending, f);
      expect(_plain(live.segments), [for (var i = 0; i < 166; i++) 'p$i']);
      await live.close();
    });

    test('fine registrazione con più di 5 s in attesa (PC lento, non ancora '
        'indietro): il flusso non riceve altri passi e non si svuota, il tratto '
        'finale si recupera dopo', () async {
      final eng = _SegEngine(speech(60), duration: const Duration(seconds: 18));
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(18);
      await live.begin(f, sampleRate: 16000, channels: 1);
      await push(live, 0, 50);
      // un passo lento mentre arrivano altri 8 s
      eng.gate = Completer<void>();
      await push(live, 50, 90, settle: false);
      final fed = eng.feeds.length;
      final sw = Stopwatch()..start();
      final flushing = live.flush();
      final g = eng.gate!;
      eng.gate = null;
      g.complete();
      await flushing;
      expect(sw.elapsedMilliseconds, lessThan(500));
      expect(eng.feeds, hasLength(fed), reason: 'nessun passo dopo il flush');
      expect(eng.flushes, 0);
      final pending = live.finish(const Duration(seconds: 18));
      expect(pending, isNotEmpty);
      await live.recover(pending, f);
      expect(_plain(live.segments), [for (var i = 0; i < 60; i++) 'p$i']);
      await live.close();
    });

    test('fine del flusso che non risponde: dopo streamTimeout si va avanti, il '
        'risultato arrivato tardi non cambia niente', () async {
      final eng = _SegEngine(speech(40), duration: const Duration(seconds: 12))
        ..flushGate = Completer<void>();
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(12);
      await live.begin(f, sampleRate: 16000, channels: 1);
      await push(live, 0, 60);
      final sw = Stopwatch()..start();
      await live.flush(streamTimeout: const Duration(milliseconds: 300));
      expect(sw.elapsedMilliseconds, inInclusiveRange(250, 2000));
      expect(eng.flushes, 1);
      final pending = live.finish(const Duration(seconds: 12));
      expect(pending, isNotEmpty);
      await live.recover(pending, f);
      final text = _plain(live.segments);
      expect(text, [for (var i = 0; i < 40; i++) 'p$i']);
      eng.flushGate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(_plain(live.segments), text);
      await live.close();
    });

    test('worker morto alla fine: si va avanti subito, il tratto finale si '
        'recupera dopo', () async {
      final eng = _SegEngine(speech(40), duration: const Duration(seconds: 12))
        ..flushError = StateError('Nemotron si è fermato.');
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(12);
      await live.begin(f, sampleRate: 16000, channels: 1);
      await push(live, 0, 60);
      final sw = Stopwatch()..start();
      await live.flush();
      expect(sw.elapsedMilliseconds, lessThan(500));
      final pending = live.finish(const Duration(seconds: 12));
      expect(pending, isNotEmpty);
      await live.recover(pending, f);
      expect(_plain(live.segments), [for (var i = 0; i < 40; i++) 'p$i']);
      await live.close();
    });

    for (final shift in [-0.08, 0.08]) {
      test('tratto finale recuperato con i tempi spostati di un passo '
          '(${shift > 0 ? '+' : ''}${(shift * 1000).round()} ms): la prima '
          'parola provvisoria non si perde e non si ripete', () async {
        final eng = _SegEngine(
          speech(40),
          duration: const Duration(seconds: 12),
          rangeShifts: [shift],
        )..flushError = StateError('fermo');
        final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
        final f = await wav(12);
        await live.begin(f, sampleRate: 16000, channels: 1);
        await push(live, 0, 60);
        await live.flush();
        final pending = live.finish(const Duration(seconds: 12));
        await live.recover(pending, f);
        expect(_plain(live.segments), [for (var i = 0; i < 40; i++) 'p$i']);
        await live.close();
      });
    }

    /// Lezione di 60 s con il PC indietro all'inizio: il primo pezzo (0,2 s)
    /// resta fermo mentre arrivano 40 s, poi si salta; parole del testo
    /// salvato dopo il recupero.
    Future<List<String>> gapRun(
      List<(double, String)> script, {
      List<double> shifts = const [0],
    }) async {
      final eng = _SegEngine(
        script,
        duration: const Duration(seconds: 60),
        liveShifts: shifts,
        rangeShifts: shifts,
        tailPad: 0.3,
      );
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(60);
      await live.begin(f, sampleRate: 16000, channels: 1);
      eng.gate = Completer<void>();
      await push(live, 0, 200, settle: false);
      final g = eng.gate!;
      eng.gate = null;
      g.complete();
      while (live.busy) {
        await live.settle();
      }
      expect(live.state, LiveState.lagging);
      await push(live, 200, 300);
      await live.flush();
      final pending = live.finish(const Duration(seconds: 60));
      expect(pending.first.start, const Duration(milliseconds: 200));
      await live.recover(pending, f);
      final out = _plain(live.segments);
      await live.close();
      return out;
    }

    final rest = [
      for (var i = 0; i < 190; i++)
        (0.5 + i * 0.3, ' p$i${i % 8 == 7 ? '.' : ''}'),
    ];
    final restWords = [for (var i = 0; i < 190; i++) 'p$i'];

    test('buco: una parola corta nel passo in più (80 ms) dopo la fine '
        'dell\'audio del vecchio flusso, tenuta anche dal recupero, resta una '
        'volta sola', () async {
      // «e» inizia a 0,15 s: il vecchio flusso (audio fino a 0,2 s) e il
      // recupero la datano tutti e due a 0,21 s (+60 ms)
      expect(
        await gapRun([(0.15, ' e'), ...rest], shifts: const [0.06]),
        ['e', ...restWords],
      );
    });

    for (final second in [0.35, 0.45]) {
      test('buco: una ripetizione vera subito dopo il confine (la seconda a '
          '$second s) resta', () async {
        // la prima «e» è del vecchio flusso (fino a 0,2 s), la seconda è del
        // recupero e inizia dopo il passo in più (0,28 s)
        expect(
          await gapRun([(0.0, ' e'), (second, ' e'), ...rest]),
          ['e', 'e', ...restWords],
        );
      });
    }

    test('tratto finale: una parola corta già definitiva nel margine di 120 ms '
        'resta una volta sola; una ripetizione vera nel tratto resta',
        () async {
      // «e.» (0,92 s) chiude la frase appena inizia «quattro» (1,0 s): il
      // tratto finale parte a 0,88 s e la ridà
      final script = [
        (0.0, ' uno'),
        (0.3, ' due'),
        (0.6, ' tre'),
        (0.92, ' e.'),
        (1.0, ' quattro'),
        (1.3, ' cinque'),
        // ripetizione vera dentro il tratto recuperato: non si tocca
        (1.6, ' e'),
        (2.1, ' e'),
        (2.4, ' sei'),
      ];
      final eng = _SegEngine(script, duration: const Duration(seconds: 3))
        ..flushError = StateError('fermo');
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(3);
      await live.begin(f, sampleRate: 16000, channels: 1);
      await push(live, 0, 15);
      await live.flush();
      final pending = live.finish(const Duration(seconds: 3));
      expect(pending.single.start, const Duration(milliseconds: 880));
      await live.recover(pending, f);
      expect(_plain(live.segments), [
        'uno',
        'due',
        'tre',
        'e',
        'quattro',
        'cinque',
        'e',
        'e',
        'sei',
      ]);
      await live.close();
    });

    test('tratto finale: una ripetizione vera proprio al confine («bene. '
        'Bene») resta', () async {
      // «bene.» si chiude appena inizia «Bene,» (1,0 s, la prima parola
      // provvisoria): il tratto finale la ridà dal confine, non prima
      final script = [
        (0.0, ' tutto'),
        (0.3, ' va'),
        (0.6, ' bene.'),
        (1.0, ' Bene,'),
        (1.3, ' allora'),
        (1.6, ' andiamo'),
      ];
      final eng = _SegEngine(script, duration: const Duration(seconds: 3))
        ..flushError = StateError('fermo');
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(3);
      await live.begin(f, sampleRate: 16000, channels: 1);
      await push(live, 0, 15);
      await live.flush();
      final pending = live.finish(const Duration(seconds: 3));
      expect(pending.single.start, const Duration(milliseconds: 880));
      await live.recover(pending, f);
      expect(_plain(live.segments), [
        'tutto',
        'va',
        'bene',
        'bene,',
        'allora',
        'andiamo',
      ]);
      await live.close();
    });

    test('ripresa dopo il download: la parola data dal recupero e dal flusso '
        'nuovo nella guardia (tempi diversi) resta una volta sola', () async {
      // «p76» (22,95 s) è del recupero (fino a 23,0 s); il flusso nuovo
      // (+100 ms) la data a 23,05 s e la tiene anche lui
      final eng = _SegEngine(
        speech(200, from: 0.15),
        duration: const Duration(seconds: 60),
        liveShifts: const [0.1],
      );
      final nm = FakeNemotron(tmp, isInstalled: false, engine: eng);
      final live = LiveTranscriber(service(nm));
      final f = await wav(60);
      final started = live.begin(f, sampleRate: 16000, channels: 1);
      await Future<void>.delayed(Duration.zero);
      await push(live, 0, 200, settle: false);
      nm.finishDownload();
      await started;
      while (live.busy) {
        await live.settle();
      }
      await push(live, 200, 300);
      await live.flush();
      final pending = live.finish(const Duration(seconds: 60));
      expect(pending.first.end, const Duration(milliseconds: 23000));
      await live.recover(pending, f);
      expect(_plain(live.segments), [for (var i = 0; i < 200; i++) 'p$i']);
      await live.close();
    });

    test('ripresa dopo il download: una ripetizione vera nella guardia («sì» a '
        '0,3 s dalla ripresa, «sì» a 0,9 s) resta', () async {
      // ripresa a 22,2 s, guardia fino a 23,0 s: il primo «sì» è del
      // recupero (lontano dalla fine della guardia), il secondo del flusso
      final script = [
        for (final w in speech(200, from: 0.15))
          if (w.$1 < 22.3 || w.$1 >= 23.3) w,
        (22.5, ' sì'),
        (23.1, ' sì'),
      ]..sort((a, b) => a.$1.compareTo(b.$1));
      final eng = _SegEngine(script, duration: const Duration(seconds: 60));
      final nm = FakeNemotron(tmp, isInstalled: false, engine: eng);
      final live = LiveTranscriber(service(nm));
      final f = await wav(60);
      final started = live.begin(f, sampleRate: 16000, channels: 1);
      await Future<void>.delayed(Duration.zero);
      await push(live, 0, 200, settle: false);
      nm.finishDownload();
      await started;
      while (live.busy) {
        await live.settle();
      }
      await push(live, 200, 300);
      await live.flush();
      final pending = live.finish(const Duration(seconds: 60));
      expect(pending.first.end, const Duration(milliseconds: 23000));
      await live.recover(pending, f);
      expect(_plain(live.segments), [
        for (final w in script) normWord(w.$2.trim()) == 'sì' ? 'sì' : w.$2.trim().replaceAll('.', ''),
      ]);
      await live.close();
    });

    /// Servizio con il ripiego su Whisper (modello scaricato, Whisper finto
    /// che sente le parole di [script] da un WAV di [_rampPcm]).
    (WhisperService, _ScriptWhisper) withWhisper(
      FakeNemotron nm,
      List<(double, String)> script,
    ) {
      final models = Directory(p.join(tmp.path, 'whisper', 'models'))
        ..createSync(recursive: true);
      File(p.join(models.path, 'ggml-small.bin')).writeAsStringSync('m');
      final whisper = _ScriptWhisper(script, 'small');
      return (
        WhisperService(
          baseDir: () async => tmp,
          host: WhisperHost.macos,
          freeSpace: (_) async => null,
          nemotron: nm,
          macCliCandidates: const [],
          processRunner: (_, _) async => ProcessResult(0, 1, '', ''),
          livePlugin: (model, id) => whisper,
        ),
        whisper,
      );
    }

    /// Ogni istante dei tratti da recuperare una volta sola, a parte la
    /// sovrapposizione delle finestre di Whisper ([overlap]).
    void coveredOnce(List<LiveChunk> chunks, Duration overlap) {
      final s = [...chunks]..sort((a, b) => a.start.compareTo(b.start));
      for (var i = 1; i < s.length; i++) {
        expect(
          s[i].start,
          greaterThanOrEqualTo(s[i - 1].end - overlap),
          reason: '${s[i - 1]} e ${s[i]}',
        );
      }
    }

    test('download di Nemotron oltre 30 s di audio, poi annullato: Whisper da '
        'capo, ogni tratto una volta, ogni parola una volta', () async {
      final script = [
        for (var i = 0; i < 166; i++)
          (i * 0.3, ' parola$i${i % 8 == 7 ? '.' : ''}'),
      ];
      final nm = FakeNemotron(
        tmp,
        isInstalled: false,
        engine: _SegEngine(script, duration: const Duration(seconds: 50)),
      );
      final (w, _) = withWhisper(nm, script);
      final live = LiveTranscriber(w);
      final f = File(p.join(tmp.path, 'rec.wav'));
      await writeWav16k(f, _rampPcm(50));
      final started = live.begin(f, sampleRate: 16000, channels: 1);
      await Future<void>.delayed(Duration.zero);
      expect(live.downloading, isTrue);
      // 40 s durante il download: i primi ~22 s sono già un tratto saltato
      await push(live, 0, 200, settle: false);
      live.cancelDownload();
      await started;
      expect(live.engine, LiveEngine.whisper);
      await push(live, 200, 250);
      await live.flush();
      final pending = live.finish(const Duration(seconds: 50));
      coveredOnce(pending, live.planner.overlap);
      await live.recover(pending, f);
      expect(_plain(live.segments), [for (var i = 0; i < 166; i++) 'parola$i']);
      await live.close();
    });

    test('Mac: Apple si ferma a metà, Nemotron non parte (download oltre 30 s, '
        'poi non riuscito): Whisper da dove si è fermato Apple, ogni parola '
        'una volta', () async {
      messenger.setMockMethodCallHandler(speechChannel, (c) async {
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
      // Apple trascrive i primi 3 s, poi le parole per Whisper
      final script = [
        for (var i = 0; i < 150; i++)
          (3.1 + i * 0.3, ' parola$i${i % 8 == 7 ? '.' : ''}'),
      ];
      final nm = FakeNemotron(
        tmp,
        isInstalled: false,
        host: WhisperHost.macos,
        engine: _SegEngine(script, duration: const Duration(seconds: 50)),
      );
      final (w, _) = withWhisper(nm, script);
      final live = LiveTranscriber(
        w,
        speech: SystemSpeech(),
        appleSpeech: true,
      );
      final f = File(p.join(tmp.path, 'rec.wav'));
      await writeWav16k(f, _rampPcm(50));
      await live.begin(f, sampleRate: 16000, channels: 1);
      expect(live.engine, LiveEngine.system);
      for (var i = 0; i < 15; i++) {
        live.onPcm(_pcm(0.2));
      }
      live.onAudio(const Duration(seconds: 3));
      await fromSystem('result', {'session': 1, 'text': 'Prima parte.'});
      await fromSystem('error', {
        'session': 1,
        'message': 'rotto',
        'fatal': true,
      });
      for (var i = 0; i < 3; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(live.engine, LiveEngine.nemotron);
      expect(live.downloading, isTrue);
      // 40 s durante il download
      await push(live, 15, 215, settle: false);
      nm.failDownload();
      while (live.engine != LiveEngine.whisper) {
        await Future<void>.delayed(Duration.zero);
      }
      await push(live, 215, 250);
      await live.flush();
      final pending = live.finish(const Duration(seconds: 50));
      coveredOnce(pending, live.planner.overlap);
      // da dove si è fermato Apple (con la sovrapposizione di Whisper)
      expect(
        pending.first.start,
        const Duration(seconds: 3) - live.planner.overlap,
      );
      await live.recover(pending, f);
      expect(_plain(live.segments), [
        'prima',
        'parte',
        for (var i = 0; i < 150; i++) 'parola$i',
      ]);
      await live.close();
    });

    test('il passo che chiude il flusso dopo un buco fallisce: Whisper '
        'continua dalla ripresa, le parole provvisorie prima del buco e il buco '
        'si recuperano con Whisper, nessuna parola due volte', () async {
      final models = Directory(p.join(tmp.path, 'whisper', 'models'))
        ..createSync(recursive: true);
      File(p.join(models.path, 'ggml-small.bin')).writeAsStringSync('m');
      final script = [
        for (var i = 0; i < 166; i++)
          (i * 0.3, ' parola$i${i % 8 == 7 ? '.' : ''}'),
      ];
      final eng = _SegEngine(script, duration: const Duration(seconds: 50));
      final whisper = _ScriptWhisper(script, 'small');
      // ripiego sul modello Whisper scaricato (come per la RAM)
      final w = WhisperService(
        baseDir: () async => tmp,
        host: WhisperHost.macos,
        freeSpace: (_) async => null,
        nemotron: FakeNemotron(tmp, engine: eng),
        macCliCandidates: const [],
        processRunner: (_, _) async => ProcessResult(0, 1, '', ''),
        livePlugin: (model, id) => whisper,
      );
      final live = LiveTranscriber(w);
      final f = File(p.join(tmp.path, 'rec.wav'));
      await writeWav16k(f, _rampPcm(50));
      await live.begin(f, sampleRate: 16000, channels: 1);
      expect(live.engine, LiveEngine.nemotron);
      await push(live, 0, 50);
      expect(live.partial, isNotEmpty);
      eng.gate = Completer<void>();
      await push(live, 50, 250, settle: false);
      final g = eng.gate!;
      eng.gate = null;
      // il passo dopo il buco (quello dopo il passo fermo) fallisce
      eng.failFeed = eng.feeds.length + 1;
      g.complete();
      while (live.busy || live.state == LiveState.starting) {
        await live.settle();
        await Future<void>.delayed(Duration.zero);
      }
      expect(live.engine, LiveEngine.whisper);
      final pending = live.finish(const Duration(seconds: 50));
      // Whisper dal vivo riparte alla ripresa (42 s), non alla fine della
      // guardia (42,8 s): il suo tratto (qui ancora da trascrivere) parte da
      // lì con la sovrapposizione solita delle sue finestre (1 s)
      final whisperLive = pending.last;
      expect(whisperLive.end, const Duration(seconds: 50));
      expect(
        whisperLive.start,
        const Duration(seconds: 42) - live.planner.overlap,
      );
      // un pezzo solo dalle parole non confermate alla ripresa: niente
      // guardia (Whisper la scriverebbe due volte), niente confine a metà
      final gap = [
        for (final c in pending)
          if (c.start < const Duration(milliseconds: 10200) &&
              c.end > const Duration(milliseconds: 10200))
            c,
      ];
      expect(gap, hasLength(1));
      expect(gap.single.end, const Duration(seconds: 42));
      expect(pending.where((c) => c.end == const Duration(milliseconds: 42800)), isEmpty);
      await live.recover(pending, f);
      expect(_plain(live.segments), [for (var i = 0; i < 166; i++) 'parola$i']);
      // il tratto di prima del passaggio non va oltre la ripresa (la guardia
      // non si rilegge): solo le finestre di Whisper partono poco prima
      expect(whisper.heard.where((h) => h.$1 < 41 && h.$2 > 42.01), isEmpty);
      await live.close();
    });

    test('modello scaricato a registrazione iniziata: il flusso parte a freddo '
        'dopo il tratto da recuperare, la parola a cavallo una volta sola',
        () async {
      // una parola ogni 0,3 s da 0,05 s: «p73» (21,95 s) attraversa 22,2 s,
      // dove parte il flusso (gli ultimi 17,8 s in attesa del download)
      final script = speech(200, from: 0.05);
      final eng = _SegEngine(
        script,
        duration: const Duration(seconds: 60),
        // il flusso a freddo scrive il resto di «p73» come una parola
        coldWords: {
          355200: [(22.22, ' x73')],
        },
      );
      final nm = FakeNemotron(tmp, isInstalled: false, engine: eng);
      final live = LiveTranscriber(service(nm));
      final f = await wav(60);
      final started = live.begin(f, sampleRate: 16000, channels: 1);
      await Future<void>.delayed(Duration.zero);
      expect(live.downloading, isTrue);
      await push(live, 0, 200, settle: false);
      nm.finishDownload();
      await started;
      while (live.busy) {
        await live.settle();
      }
      expect(eng.feeds.first.$1, 355200);
      expect(eng.resumes.first, isTrue);
      await push(live, 200, 300);
      await live.flush();
      final pending = live.finish(const Duration(seconds: 60));
      // il tratto scaricato finisce 0,8 s dopo l'inizio del flusso
      expect(pending.first.start, Duration.zero);
      expect(pending.first.end, const Duration(milliseconds: 23000));
      await live.recover(pending, f);
      expect(_plain(live.segments), [for (var i = 0; i < 200; i++) 'p$i']);
      await live.close();
    });

    test('flussi nuovi durante la registrazione (restartAfter) con i tempi '
        'diversi da un flusso all\'altro: nessuna parola doppia o persa',
        () async {
      // frasi di 8 s separate da 4,5 s di silenzio, per 62 s
      final script = <(double, String)>[];
      var n = 0;
      for (var s = 0; s < 5; s++) {
        final t0 = 0.5 + s * 12.5;
        for (var i = 0; i < 27; i++) {
          script.add((t0 + i * 0.3, ' q$n${i == 26 ? '.' : ''}'));
          n++;
        }
      }
      final eng = _SegEngine(
        script,
        duration: const Duration(seconds: 62),
        restartAfter: 10,
        liveShifts: const [0, 0.08, -0.08],
        tailPad: 0.3,
      );
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      final f = await wav(62);
      await live.begin(f, sampleRate: 16000, channels: 1);
      await push(live, 0, 310);
      expect(eng.rec.opens, greaterThanOrEqualTo(4));
      await live.flush();
      final pending = live.finish(const Duration(seconds: 62));
      expect(pending, isEmpty);
      expect(_plain(live.segments), [for (var i = 0; i < n; i++) 'q$i']);
      await live.close();
    });

    test('Nemotron si rompe a metà: si passa a Whisper se c\'è', () async {
      final eng = FakeStreamEngine();
      final live = LiveTranscriber(service(FakeNemotron(tmp, engine: eng)));
      await live.begin(await wav(2), sampleRate: 16000, channels: 1);
      live.onPcm(_pcm(0.5));
      await live.settle();
      eng.failWith = StateError('rotto');
      live.onPcm(_pcm(0.5));
      await live.settle();
      await Future<void>.delayed(Duration.zero);
      // Windows senza modelli Whisper scaricati: testo dal vivo interrotto
      expect(live.state, LiveState.failed);
      expect(live.error, contains('rotto'));
      expect(eng.closed, isTrue);
      await live.close();
    });
  });

  group('scelta del motore per piattaforma', () {
    test('telefono: riconoscitore del sistema, poi Whisper; PC e Mac: '
        'Nemotron, poi Whisper (mai il riconoscitore del sistema)', () {
      expect(liveEngineOrder(phone: true), [
        LiveEngine.system,
        LiveEngine.whisper,
      ]);
      expect(liveEngineOrder(phone: false), [
        LiveEngine.nemotron,
        LiveEngine.whisper,
      ]);
    });

    test('sul telefono Nemotron non si usa mai', () async {
      final tmp = await Directory.systemTemp.createTemp('un_nm_phone_');
      addTearDown(() => tmp.delete(recursive: true));
      final nm = FakeNemotron(
        tmp,
        engine: FakeStreamEngine(),
        host: WhisperHost.android,
      );
      expect(nm.platformSupported, isFalse);
      expect(await nm.installed(), isFalse);
      final w = WhisperService(
        baseDir: () async => tmp,
        host: WhisperHost.android,
        nemotron: nm,
      );
      expect(await w.nemotronReady(), isFalse);
      expect(w.builtInSupported, isTrue);
      expect(
        WhisperService(
          baseDir: () async => tmp,
          host: WhisperHost.windows,
        ).builtInSupported,
        isFalse,
      );
    });
  });
}

/// Whisper finto che non trascrive niente.
/// Registrazione di prova in cui ogni campione dice dove si trova (a passi
/// di 10 ms): [_ScriptWhisper] ricava dal primo campione di un pezzo il suo
/// inizio nella registrazione.
Int16List _rampPcm(double seconds) {
  final n = (seconds * 16000).round();
  return Int16List.fromList([
    for (var i = 0; i < n; i++) 10000 + (i ~/ 160) % 20000,
  ]);
}

/// Whisper finto che «sente» le parole del copione che iniziano nel pezzo
/// (letto da un WAV di [_rampPcm]).
class _ScriptWhisper extends LiveWhisper {
  _ScriptWhisper(this.script, this.modelId);
  final List<(double, String)> script;
  @override
  final String modelId;

  /// Inizio e fine (secondi della registrazione) dei pezzi trascritti.
  final heard = <(double, double)>[];

  @override
  Future<List<WhisperSegment>> transcribeWav(File wav16k) async {
    final info = (await readWavInfo(wav16k))!;
    final pcm = await readWavRange(wav16k, info, Duration.zero, info.duration);
    if (pcm.isEmpty) return const [];
    final from = (pcm.first - 10000) * 0.01;
    final to = from + pcm.length / 16000;
    heard.add((from, to));
    return [
      for (final (t, w) in script)
        if (t >= from && t < to)
          WhisperSegment(
            Duration(microseconds: ((t - from) * 1e6).round()),
            w.trim(),
            end: Duration(microseconds: ((t - from + 0.25) * 1e6).round()),
          ),
    ];
  }

  @override
  Future<void> close() async {}
}

class _NoLive extends LiveWhisper {
  _NoLive(this.modelId);
  @override
  final String modelId;
  @override
  Future<List<WhisperSegment>> transcribeWav(File wav16k) async => const [];
  @override
  Future<void> close() async {}
}
