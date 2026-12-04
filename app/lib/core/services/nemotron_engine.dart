import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

import '../../features/notes/recorder/streaming_segmenter.dart';
import '../i18n/lang.dart';

/// Nemotron (sherpa-onnx, `OnlineRecognizer`) in un isolate tutto suo: la
/// decodifica è una chiamata FFI sincrona e non deve fermare l'interfaccia
/// né la registrazione.
///
/// Un solo modello in memoria (~1 GB) per tutta l'app; ogni utilizzo (testo
/// dal vivo, recupero dei tratti, trascrizione di un file) apre una
/// **sessione** con il suo flusso, nella lingua della lezione
/// (`OnlineStream.setOption('language', …)`), e il suo [StreamingSegmenter].
/// Le richieste si eseguono una alla volta, nell'ordine di arrivo.
///
/// Pochi thread di calcolo ([threads], 2 di solito): misurato su un
/// portatile a 8 core, 0,13 s di calcolo per secondo di audio.

/// Percorsi dei file del modello.
class NemotronPaths {
  const NemotronPaths({
    required this.encoder,
    required this.decoder,
    required this.joiner,
    required this.tokens,
    this.libDir,
  });
  final String encoder;
  final String decoder;
  final String joiner;
  final String tokens;

  /// Cartella delle librerie native di sherpa-onnx (null = quelle dell'app,
  /// accanto all'eseguibile; i test passano quella del pacchetto).
  final String? libDir;
}

class NemotronWorker {
  NemotronWorker._(this._send, this._isolate, this._replies);

  final SendPort _send;
  final Isolate _isolate;
  final ReceivePort _replies;
  final Map<int, Completer<Object?>> _pending = {};
  int _next = 0;
  bool _closed = false;

  /// Avvia l'isolate e carica il modello (~2 s). Errore se il modello non
  /// si carica (file danneggiati, libreria mancante).
  static Future<NemotronWorker> start(
    NemotronPaths paths, {
    int threads = 2,
  }) async {
    final ready = ReceivePort();
    final isolate = await Isolate.spawn(
      _main,
      (ready.sendPort, paths, threads),
      debugName: 'nemotron',
      onError: ready.sendPort,
    );
    final first = Completer<Object?>();
    final replies = ReceivePort();
    ready.listen((m) {
      if (!first.isCompleted) first.complete(m);
    });
    final m = await first.future.timeout(
      const Duration(minutes: 2),
      onTimeout: () => 'Nemotron non risponde.',
    );
    ready.close();
    if (m is! SendPort) {
      isolate.kill(priority: Isolate.immediate);
      replies.close();
      throw NemotronException('$m');
    }
    final w = NemotronWorker._(m, isolate, replies);
    replies.listen(w._onReply);
    // l'isolate si ferma (errore non gestito, memoria esaurita): le richieste
    // in corso falliscono invece di restare in attesa per sempre (il testo
    // dal vivo passerebbe a Whisper solo dopo un errore)
    final exit = w._exit = RawReceivePort((Object? m) => w._died(m));
    isolate
      ..addOnExitListener(exit.sendPort, response: 'uscita')
      ..addErrorListener(exit.sendPort);
    return w;
  }

  RawReceivePort? _exit;

  void _died(Object? m) {
    if (_closed) return;
    final why = m is List && m.isNotEmpty ? ': ${m.first}' : '.';
    _closed = true;
    _exit?.close();
    _replies.close();
    _isolate.kill(priority: Isolate.immediate);
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(
          NemotronException(
            tr('Nemotron si è fermato$why', 'Nemotron stopped$why'),
          ),
        );
      }
    }
    _pending.clear();
  }

  void _onReply(Object? m) {
    if (m is! List || m.length != 3) return;
    final c = _pending.remove(m[0]);
    if (c == null) return;
    if (m[1] == true) {
      c.complete(m[2]);
    } else {
      c.completeError(NemotronException('${m[2]}'));
    }
  }

  Future<Object?> _call(String op, List<Object?> args) {
    if (_closed) {
      return Future.error(
        NemotronException(tr('Nemotron chiuso.', 'Nemotron closed.')),
      );
    }
    final id = _next++;
    final c = _pending[id] = Completer<Object?>();
    _send.send([id, op, args, _replies.sendPort]);
    return c.future;
  }

  /// Nuova sessione nella lingua [language] («it», «en»…; vuoto = la sceglie
  /// il modello). Con [skipUntil] (campione della registrazione) le parole
  /// dell'audio prima di lì si scartano (recupero di un tratto con un po' di
  /// audio prima); con [keepUntil] si scartano quelle che iniziano da lì in
  /// poi (l'audio dopo serve solo a finire l'ultima parola).
  Future<void> open(
    int session, {
    String language = 'it',
    int? skipUntil,
    int? keepUntil,
  }) => _call('open', [session, language, skipUntil, keepUntil]);

  Future<LiveStep> feed(
    int session,
    int start,
    Float32List samples, {
    bool partial = true,
    bool resume = false,
  }) async => await _call('feed', [
    session,
    start,
    TransferableTypedData.fromList([samples]),
    partial,
    resume,
  ]) as LiveStep;

  /// Fine dell'audio della sessione: il testo provvisorio diventa
  /// definitivo.
  Future<LiveStep> flush(int session) async =>
      await _call('flush', [session]) as LiveStep;

  Future<void> closeSession(int session) => _call('close', [session]);

  /// Libera il modello e chiude l'isolate.
  Future<void> dispose() async {
    if (_closed) return;
    try {
      await _call('dispose', const []).timeout(const Duration(seconds: 5));
    } catch (_) {}
    _closed = true;
    _exit?.close();
    _replies.close();
    _isolate.kill();
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(
          NemotronException(tr('Nemotron chiuso.', 'Nemotron closed.')),
        );
      }
    }
    _pending.clear();
  }
}

class NemotronException implements Exception {
  NemotronException(this.message);
  final String message;
  @override
  String toString() => message;
}

// ------------------------------------------------------------- isolate

void _main((SendPort, NemotronPaths, int) args) {
  final (ready, paths, threads) = args;
  final so.OnlineRecognizer rec;
  try {
    _loadNative(paths.libDir);
    rec = so.OnlineRecognizer(
      so.OnlineRecognizerConfig(
        model: so.OnlineModelConfig(
          transducer: so.OnlineTransducerModelConfig(
            encoder: paths.encoder,
            decoder: paths.decoder,
            joiner: paths.joiner,
          ),
          tokens: paths.tokens,
          numThreads: threads,
          debug: false,
        ),
        decodingMethod: 'greedy_search',
        // le frasi le chiude StreamingSegmenter dai tempi delle parole: le
        // regole di fine frase di sherpa-onnx valgono solo con il flusso
        // azzerato, che fa perdere parole
        enableEndpoint: false,
      ),
    );
  } catch (e) {
    ready.send('Nemotron non si avvia: $e');
    return;
  }
  final sessions = <int, StreamingSegmenter>{};
  final port = ReceivePort();
  ready.send(port.sendPort);
  port.listen((m) {
    if (m is! List || m.length != 4) return;
    final id = m[0] as int;
    final op = m[1] as String;
    final a = m[2] as List;
    final reply = m[3] as SendPort;
    try {
      Object? out;
      switch (op) {
        case 'open':
          sessions.remove(a[0])?.close();
          final seg = StreamingSegmenter(
            SherpaStreamingRecognizer(rec, language: a[1] as String),
          );
          final skip = a[2] as int?;
          if (skip != null) seg.skipUntil(skip);
          final keep = a[3] as int?;
          if (keep != null) seg.keepUntil(keep);
          sessions[a[0] as int] = seg;
        case 'feed':
          final s = sessions[a[0]];
          if (s == null) throw StateError('sessione chiusa');
          final data = (a[2] as TransferableTypedData)
              .materialize()
              .asFloat32List();
          out = s.feed(
            a[1] as int,
            data,
            partial: a[3] as bool,
            resume: a[4] as bool,
          );
        case 'flush':
          final s = sessions[a[0]];
          out = s?.flush() ?? const LiveStep();
        case 'close':
          sessions.remove(a[0])?.close();
        case 'dispose':
          for (final s in sessions.values) {
            s.close();
          }
          sessions.clear();
          rec.free();
          reply.send([id, true, null]);
          port.close();
          return;
      }
      reply.send([id, true, out]);
    } catch (e) {
      reply.send([id, false, '$e']);
    }
  });
}

/// Librerie native: su Windows l'onnxruntime.dll accanto a uninotes.exe va
/// caricato per primo, altrimenti Windows 11 può dare quello di System32
/// (ONNX Runtime 1.17, troppo vecchio per sherpa-onnx: l'app si chiude).
void _loadNative(String? libDir) {
  if (Platform.isWindows) {
    final dir = libDir ?? p.dirname(Platform.resolvedExecutable);
    final ort = File(p.join(dir, 'onnxruntime.dll'));
    if (ort.existsSync()) DynamicLibrary.open(ort.path);
  }
  so.initBindings(libDir);
}

/// Un flusso di `OnlineRecognizer` di sherpa-onnx con la lingua fissata.
class SherpaStreamingRecognizer implements StreamingRecognizer {
  SherpaStreamingRecognizer(this.rec, {this.language = 'it', this.tail = 1.5});
  final so.OnlineRecognizer rec;

  /// Lingua del flusso («it», «en»…; vuoto = automatica).
  final String language;

  /// Silenzio dato in coda alla fine dell'audio (secondi): il modello
  /// guarda un po' avanti e senza non chiude l'ultima parola.
  final double tail;

  so.OnlineStream? _stream;

  @override
  void open() {
    _stream?.free();
    final s = _stream = rec.createStream();
    if (language.isNotEmpty) s.setOption(key: 'language', value: language);
  }

  @override
  bool accept(Float32List samples) {
    final s = _stream;
    if (s == null) return false;
    s.acceptWaveform(samples: samples, sampleRate: 16000);
    return _decode(s);
  }

  bool _decode(so.OnlineStream s) {
    var n = 0;
    while (rec.isReady(s)) {
      rec.decode(s);
      n++;
    }
    return n > 0;
  }

  @override
  void finish() {
    final s = _stream;
    if (s == null) return;
    s.acceptWaveform(
      samples: Float32List((tail * 16000).round()),
      sampleRate: 16000,
    );
    s.inputFinished();
    _decode(s);
  }

  @override
  DecodedText result() {
    final s = _stream;
    if (s == null) return const DecodedText('');
    final r = rec.getResult(s);
    return DecodedText(r.text, tokens: r.tokens, timestamps: r.timestamps);
  }

  @override
  void close() {
    _stream?.free();
    _stream = null;
  }
}
