import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:university_notes/core/services/nemotron_engine.dart';
import 'package:university_notes/core/services/whisper_service.dart';
import 'package:university_notes/features/notes/recorder/live_input_gain.dart';
import 'package:university_notes/features/notes/recorder/live_transcriber.dart';
import 'package:university_notes/features/notes/recorder/streaming_segmenter.dart';
import 'package:university_notes/features/notes/recorder/wav.dart';

/// Banco locale del testo dal vivo con i formati audio possibili sul Mac:
/// la stessa catena dell'app (LiveTranscriber.onPcm →
/// conversione a mono 16 kHz → LiveInputGain → Nemotron vero con il suo
/// isolate e StreamingSegmenter → flush, finish e recupero), con l'audio
/// della lezione di prova convertito in vari formati, e il WER rispetto alla
/// trascrizione di riferimento.
///
/// **Solo in locale**: la lezione di prova è privata e non entra né nella
/// repo né in CI. Il test si salta se mancano le variabili:
/// - NEMOTRON_MODEL_DIR: cartella con i file del modello (quella della
///   build, es. build/windows/x64/runner/Release/data/nemotron);
/// - SHERPA_ONNX_LIB_DIR: cartella con sherpa-onnx-c-api.dll e
///   onnxruntime.dll;
/// - MAC_BENCH_AUDIO: la registrazione (qualunque formato letto da ffmpeg,
///   che deve essere nel PATH);
/// - MAC_BENCH_REF: la trascrizione di riferimento (.txt; la prima riga, di
///   presentazione, e i titoli delle sezioni si tolgono);
/// - facoltative: MAC_BENCH_SECONDS (secondi di audio usati, quelli coperti
///   dal riferimento; senza, tutto il file), MAC_BENCH_ONLY (nomi dei formati
///   separati da virgole), MAC_BENCH_TMP (cartella per i file intermedi, tolti
///   alla fine);
/// - MAC_BENCH_CPU=1: anche il secondo test, il tempo della catena (senza
///   modello) per 60 s di audio nei vari formati.
///
/// Stampa solo numeri (niente testo della lezione). Formati:
/// - `base16k`: mono 16 kHz int16, pezzi da 0,1 s (quello che il plugin
///   `record` consegna sul Mac: AVAudioConverter dentro record_macos
///   converte già a 16 kHz mono int16, e `onConfigChanged` non arriva mai in
///   streaming); `base16k_1024` lo stesso a pezzi da 1024 campioni (rumore
///   di misura);
/// - `nat_*`: un formato del microfono del Mac (48/44,1 kHz, mono o stereo,
///   float32) convertito a 16 kHz mono int16 con un resampler di qualità
///   (soxr, al posto di AVAudioConverter, primo canale): il percorso vero;
/// - `dart_*`: lo stesso formato dato così com'è a LiveTranscriber
///   (toMono16k a ogni pezzo da 1024 frame): il percorso che si avrebbe se
///   il plugin consegnasse il formato del microfono;
/// - `*_hf`: con un rumore ultrasonico (~20–24 kHz, −45 dBFS) che rivela
///   l'aliasing di un ricampionamento senza filtro;
/// - `lvl_m20/m30/m40`: base16k più basso di 20/30/40 dB (microfono del Mac
///   senza AGC), guadagno automatico dell'app compreso.
///
/// Lo stereo ha il canale destro ritardato di 0,25 ms e 3 dB più basso (due
/// capsule vicine): la media dei canali è un filtro a pettine.
void main() {
  final env = Platform.environment;
  final modelDir = env['NEMOTRON_MODEL_DIR'];
  final libDir = env['SHERPA_ONNX_LIB_DIR'];
  final audio = env['MAC_BENCH_AUDIO'];
  final refPath = env['MAC_BENCH_REF'];
  final skip =
      modelDir == null || libDir == null || audio == null || refPath == null
      ? 'NEMOTRON_MODEL_DIR, SHERPA_ONNX_LIB_DIR, MAC_BENCH_AUDIO e '
            'MAC_BENCH_REF non impostate'
      : null;

  test(
    'formati del Mac nella catena dal vivo: WER contro il riferimento',
    () async {
      final secondsText = env['MAC_BENCH_SECONDS'];
      final seconds = secondsText == null ? null : double.parse(secondsText);
      final only = {
        for (final s in (env['MAC_BENCH_ONLY'] ?? '').split(','))
          if (s.trim().isNotEmpty) s.trim(),
      };
      final tmpRoot = env['MAC_BENCH_TMP'];
      final tmp =
          await (tmpRoot == null ? Directory.systemTemp : Directory(tmpRoot))
              .createTemp('un_mac_bench_');
      addTearDown(() async {
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final ref = normWords(
        cleanReference(await File(refPath!).readAsString()),
      );

      // audio di partenza: mono 16 kHz int16, tagliato al tratto del
      // riferimento
      final base = File(p.join(tmp.path, 'base16k.wav'));
      await _ffmpeg([
        '-i', audio!, if (seconds != null) ...['-t', '$seconds'], //
        '-ac', '1', '-ar', '16000', //
        '-c:a', 'pcm_s16le', base.path,
      ]);

      final formats = <_Format>[
        _Format('base16k', () async => (base, 16000, 1, 1600)),
        _Format('base16k_1024', () async => (base, 16000, 1, 1024)),
        for (final db in [20, 30, 40])
          _Format('lvl_m$db', () async {
            final f = File(p.join(tmp.path, 'lvl_m$db.wav'));
            await _attenuate(base, f, db.toDouble());
            return (f, 16000, 1, 1600);
          }),
        for (final rate in [48000, 44100])
          for (final ch in [1, 2])
            for (final hf in rate == 48000 ? [false, true] : [false]) ...[
              _Format('nat_${rate ~/ 1000}k_f32_${ch == 1 ? 'mono' : 'st'}'
                  '${hf ? '_hf' : ''}', () async {
                final src = await _source(tmp, base, rate, ch, hf: hf);
                final out = File(p.join(tmp.path, 'nat.wav'));
                // come AVAudioConverter in record_macos: resampler di
                // qualità, mono dal primo canale, int16
                await _ffmpeg([
                  '-f', 'f32le', '-ar', '$rate', '-ac', '$ch', //
                  '-i', src.path,
                  '-af', 'pan=mono|c0=c0,aresample=16000:resampler=soxr',
                  '-c:a', 'pcm_s16le', out.path,
                ]);
                await src.delete();
                return (out, 16000, 1, 1600);
              }),
              for (final fmt in ['s16', 'f32'])
                if (fmt == 's16' || (ch == 2 && !hf))
                  _Format(
                    'dart_${rate ~/ 1000}k_${fmt}_${ch == 1 ? 'mono' : 'st'}'
                    '${hf ? '_hf' : ''}',
                    () async {
                      final src = await _source(tmp, base, rate, ch, hf: hf);
                      final out = File(p.join(tmp.path, 'dart.wav'));
                      await _floatToWav16(
                        src,
                        out,
                        rate,
                        ch,
                        ffmpegS16: fmt == 's16',
                      );
                      await src.delete();
                      return (out, rate, ch, 1024);
                    },
                  ),
            ],
      ];

      final nm = NemotronService(
        baseDir: () async => tmp,
        host: WhisperHost.macos,
        bundledDir: () => Directory(modelDir!),
        archiveUrl: Uri.parse('http://127.0.0.1:9/no.tar.bz2'),
        workerFactory: (paths) => NemotronWorker.start(
          NemotronPaths(
            encoder: paths.encoder,
            decoder: paths.decoder,
            joiner: paths.joiner,
            tokens: paths.tokens,
            libDir: libDir,
          ),
        ),
      );
      final w = WhisperService(
        baseDir: () async => tmp,
        host: WhisperHost.macos,
        freeSpace: (_) async => null,
        nemotron: nm,
      );
      // ignore: avoid_print
      print(
        'RIF ${ref.length} parole, audio ${seconds?.round() ?? 'intero'} s',
      );
      for (final f in formats) {
        if (only.isNotEmpty && !only.contains(f.name)) continue;
        final (wav, rate, ch, chunk) = await f.build();
        final r = await _runLive(w, wav, rate, ch, chunk);
        final hyp = normWords(r.text);
        final e = wordErrors(ref, hyp);
        // ignore: avoid_print
        print(
          'RIGA ${f.name.padRight(22)} WER ${(e / ref.length * 100).toStringAsFixed(1)}% '
          '($e/${ref.length}) parole ${hyp.length} frasi ${r.segments} '
          'recuperati ${r.pending} dal_vivo ${r.liveMs} ms '
          'guadagno_max ${r.maxGain.toStringAsFixed(1)} dB',
        );
        if (wav.path != base.path) await wav.delete();
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(hours: 4)),
  );

  test(
    'costo della catena per formato (pcm16, toMono16k, guadagno, float)',
    () async {
      final rnd = math.Random(7);
      for (final (rate, ch) in [
        (16000, 1),
        (48000, 1),
        (48000, 2),
        (44100, 2),
      ]) {
        // 60 s di segnale simile al parlato (rumore modulato), a pezzi da
        // 1024 frame come dal microfono
        final frames = 60 * rate;
        final all = Int16List(frames * ch);
        for (var i = 0; i < frames; i++) {
          final amp = 0.5 + 0.5 * math.sin(i * 2 * math.pi * 3 / rate);
          final v = ((rnd.nextDouble() * 2 - 1) * 3000 * amp).round();
          for (var c = 0; c < ch; c++) {
            all[i * ch + c] = v;
          }
        }
        final bytes = all.buffer.asUint8List();
        const chunkFrames = 1024;
        final chunkBytes = chunkFrames * ch * 2;
        var best = 1 << 62;
        for (var rep = 0; rep < 7; rep++) {
          final gain = LiveInputGain();
          final sw = Stopwatch()..start();
          for (var o = 0; o < bytes.length; o += chunkBytes) {
            final e = math.min(o + chunkBytes, bytes.length);
            final s = pcm16(Uint8List.sublistView(bytes, o, e));
            final mono = rate == 16000 && ch == 1 ? s : toMono16k(s, rate, ch);
            int16ToFloat(gain.process(mono));
          }
          best = math.min(best, sw.elapsedMicroseconds);
        }
        // ignore: avoid_print
        print(
          'CPU ${rate}Hz x$ch: ${(best / 1000).toStringAsFixed(1)} ms per '
          '60 s di audio (minimo di 7)',
        );
      }
    },
    skip: env['MAC_BENCH_CPU'] == '1' ? null : 'MAC_BENCH_CPU non impostata',
  );
}

class _Format {
  _Format(this.name, this.build);
  final String name;
  final Future<(File, int, int, int)> Function() build;
}

Future<void> _ffmpeg(List<String> args) async {
  final r = await Process.run('ffmpeg', ['-v', 'error', '-y', ...args]);
  if (r.exitCode != 0) {
    throw StateError('ffmpeg: ${r.stderr}');
  }
}

/// [base] (mono 16 kHz) a [rate] Hz in float32 grezzo interlacciato, con
/// [ch] canali (il destro ritardato di 0,25 ms e 3 dB più basso) e, con
/// [hf], un rumore ultrasonico a −45 dBFS.
Future<File> _source(
  Directory tmp,
  File base,
  int rate,
  int ch, {
  bool hf = false,
}) async {
  final up = File(p.join(tmp.path, 'up_$rate.f32'));
  if (!await up.exists()) {
    await _ffmpeg([
      '-i', base.path, '-af', 'aresample=$rate:resampler=soxr', //
      '-f', 'f32le', '-ac', '1', up.path,
    ]);
  }
  if (ch == 1 && !hf) {
    final copy = File(p.join(tmp.path, 'src.f32'));
    return up.copy(copy.path);
  }
  final out = File(p.join(tmp.path, 'src.f32'));
  final sink = out.openWrite();
  final raf = await up.open();
  final delay = (rate * 0.00025).round();
  final hist = Float32List(delay + 1);
  var hi = 0;
  final rnd = math.Random(11);
  var prev = 0.0;
  var sign = 1.0;
  // rumore vicino a metà della frequenza di campionamento: bianco filtrato
  // (media di due campioni) e moltiplicato per (−1)^n; RMS ~ −45 dBFS
  const noiseAmp = 0.0056 * 1.73 * 1.41;
  try {
    while (true) {
      final bytes = await raf.read(1 << 18);
      if (bytes.isEmpty) break;
      final x = bytes.buffer.asFloat32List(
        bytes.offsetInBytes,
        bytes.lengthInBytes ~/ 4,
      );
      final o = Float32List(x.length * ch);
      for (var i = 0; i < x.length; i++) {
        var v = x[i];
        if (hf) {
          final r = rnd.nextDouble() * 2 - 1;
          v += sign * (r + prev) / 2 * noiseAmp;
          prev = r;
          sign = -sign;
        }
        hist[hi] = v;
        if (ch == 1) {
          o[i] = v;
        } else {
          final d = hist[(hi + 1) % hist.length];
          o[i * 2] = v;
          o[i * 2 + 1] = d * 0.708;
        }
        hi = (hi + 1) % hist.length;
      }
      sink.add(o.buffer.asUint8List());
    }
  } finally {
    await raf.close();
    await sink.close();
  }
  return out;
}

/// WAV int16 da float32 grezzo: quantizzato qui (come fa un convertitore
/// senza ricampionare) o, con [ffmpegS16], da ffmpeg.
Future<void> _floatToWav16(
  File src,
  File out,
  int rate,
  int ch, {
  required bool ffmpegS16,
}) async {
  if (ffmpegS16) {
    await _ffmpeg([
      '-f', 'f32le', '-ar', '$rate', '-ac', '$ch', '-i', src.path, //
      '-c:a', 'pcm_s16le', out.path,
    ]);
    return;
  }
  final len = await src.length();
  final sink = out.openWrite();
  sink.add(wavHeader(sampleRate: rate, channels: ch, dataLength: len ~/ 2));
  final raf = await src.open();
  try {
    while (true) {
      final bytes = await raf.read(1 << 18);
      if (bytes.isEmpty) break;
      final x = bytes.buffer.asFloat32List(
        bytes.offsetInBytes,
        bytes.lengthInBytes ~/ 4,
      );
      final o = Int16List(x.length);
      for (var i = 0; i < x.length; i++) {
        o[i] = (x[i] * 32768).round().clamp(-32768, 32767);
      }
      sink.add(o.buffer.asUint8List());
    }
  } finally {
    await raf.close();
    await sink.close();
  }
}

Future<void> _attenuate(File src, File out, double db) async {
  final info = (await readWavInfo(src))!;
  final s = await readWavRange(src, info, Duration.zero, info.duration);
  final k = math.pow(10, -db / 20).toDouble();
  await writeWav16k(
    out,
    Int16List.fromList([for (final x in s) (x * k).round()]),
  );
}

typedef _LiveResult = ({
  String text,
  int segments,
  int pending,
  int liveMs,
  double maxGain,
});

/// La catena dell'app come la usa LectureRecorder: pezzi di [chunkFrames]
/// frame del WAV a onPcm, poi flush, finish e recupero dal WAV stesso. Ogni
/// pezzo aspetta il passo in corso (nessun ritardo finto del PC).
Future<_LiveResult> _runLive(
  WhisperService w,
  File wav,
  int rate,
  int ch,
  int chunkFrames,
) async {
  final info = (await readWavInfo(wav))!;
  final live = LiveTranscriber(w, locale: 'it-IT');
  await live.begin(wav, sampleRate: rate, channels: ch);
  expect(live.engine, LiveEngine.nemotron);
  final raf = await wav.open();
  final sw = Stopwatch()..start();
  // copia del guadagno dell'app sullo stesso audio (è deterministico): solo
  // per sapere fin dove è salito
  final gain = LiveInputGain();
  var maxGain = 0.0;
  try {
    await raf.setPosition(info.dataOffset);
    final chunkBytes = chunkFrames * ch * 2;
    var done = 0;
    while (done < info.dataLength) {
      final bytes = await raf.read(
        math.min(chunkBytes, info.dataLength - done),
      );
      if (bytes.isEmpty) break;
      done += bytes.length;
      live.onPcm(bytes);
      live.onAudio(
        Duration(microseconds: (done / (2 * ch) / rate * 1e6).round()),
      );
      await live.settle();
      final s = pcm16(bytes);
      gain.process(rate == 16000 && ch == 1 ? s : toMono16k(s, rate, ch));
      if (gain.gainDb > maxGain) maxGain = gain.gainDb;
    }
  } finally {
    await raf.close();
  }
  sw.stop();
  await live.settle();
  final liveMs = sw.elapsedMilliseconds;
  await live.flush();
  final pending = live.finish(info.duration);
  await live.recover(pending, wav);
  final text = live.segments.map((s) => s.text).join(' ');
  final n = live.segments.length;
  await live.close();
  return (
    text: text,
    segments: n,
    pending: pending.length,
    liveMs: liveMs,
    maxGain: maxGain,
  );
}

/// Il riferimento senza la prima riga (presentazione del testo) e senza i
/// titoli (righe brevi senza punteggiatura finale).
String cleanReference(String text) {
  final lines = text.split(RegExp(r'\r?\n'));
  final keep = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final s = lines[i].trim();
    if (s.isEmpty) continue;
    if (i == 0) continue;
    if (s.length < 80 && !'.?!…»"'.contains(s[s.length - 1])) continue;
    keep.add(s);
  }
  return keep.join('\n');
}

/// Parole minuscole senza punteggiatura (l'apostrofo divide).
List<String> normWords(String text) => text
    .toLowerCase()
    .replaceAll(RegExp(r"['’`]"), ' ')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .split(' ')
    .where((w) => w.isNotEmpty)
    .toList();

/// Distanza di Levenshtein a parole (sostituzioni, cancellazioni e
/// inserimenti).
int wordErrors(List<String> ref, List<String> hyp) {
  var prev = Int32List(hyp.length + 1);
  var cur = Int32List(hyp.length + 1);
  for (var j = 0; j <= hyp.length; j++) {
    prev[j] = j;
  }
  for (var i = 1; i <= ref.length; i++) {
    cur[0] = i;
    final r = ref[i - 1];
    for (var j = 1; j <= hyp.length; j++) {
      final sub = prev[j - 1] + (r == hyp[j - 1] ? 0 : 1);
      final del = prev[j] + 1;
      final ins = cur[j - 1] + 1;
      cur[j] = sub < del ? (sub < ins ? sub : ins) : (del < ins ? del : ins);
    }
    final t = prev;
    prev = cur;
    cur = t;
  }
  return prev[hyp.length];
}
