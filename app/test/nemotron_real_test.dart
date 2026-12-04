import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/services/nemotron_engine.dart';
import 'package:university_notes/core/services/whisper_service.dart';
import 'package:university_notes/features/notes/recorder/streaming_segmenter.dart';
import 'package:university_notes/features/notes/recorder/wav.dart';

/// Prova con il modello vero (sherpa-onnx, FFI): solo se la variabile
/// d'ambiente NEMOTRON_MODEL_DIR indica la cartella con i file del modello
/// (quella della build, es. build/windows/x64/runner/Release/data/nemotron,
/// o i file estratti dall'archivio) e NEMOTRON_TEST_WAV un WAV con parlato
/// italiano. Su Windows SHERPA_ONNX_LIB_DIR indica la cartella con
/// sherpa-onnx-c-api.dll e onnxruntime.dll (la cartella `windows` del
/// pacchetto sherpa_onnx_windows nella cache di pub o quella dell'app).
/// Misura anche i tempi (stampati).
void main() {
  final dir = Platform.environment['NEMOTRON_MODEL_DIR'];
  final wavPath = Platform.environment['NEMOTRON_TEST_WAV'];
  final libDir = Platform.environment['SHERPA_ONNX_LIB_DIR'];
  final skip = dir == null || wavPath == null
      ? 'NEMOTRON_MODEL_DIR e NEMOTRON_TEST_WAV non impostate'
      : null;

  NemotronService service(Directory tmp) => NemotronService(
    baseDir: () async => tmp,
    host: WhisperHost.windows,
    bundledDir: () => Directory(dir!),
    // un download sarebbe un errore: indirizzo che non risponde
    archiveUrl: Uri.parse('http://127.0.0.1:9/archivio.tar.bz2'),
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

  test(
    'Nemotron vero: testo dal vivo a pezzi da 0,1 s, nella lingua fissata',
    () async {
      final tmp = await Directory.systemTemp.createTemp('nm_vero_');
      addTearDown(() => tmp.delete(recursive: true));
      final nm = service(tmp);
      expect(await nm.isBundled(), isTrue);
      final live = await nm.liveEngine(language: 'it');
      final f = File(wavPath!);
      final info = (await readWavInfo(f))!;
      final audio = int16ToFloat(
        toMono16k(
          await readWavRange(f, info, Duration.zero, info.duration),
          info.sampleRate,
          info.channels,
        ),
      );
      final out = <String>[];
      var partials = 0;
      final sw = Stopwatch()..start();
      for (var i = 0; i < audio.length; i += 1600) {
        final end = i + 1600 < audio.length ? i + 1600 : audio.length;
        final step = await live.feed(i, Float32List.sublistView(audio, i, end));
        if (step.partial?.isNotEmpty ?? false) partials++;
        for (final s in step.committed) {
          out.add(
            '[${s.start.inMilliseconds}-${s.end.inMilliseconds}] '
            '${s.text}',
          );
        }
      }
      final total = sw.elapsedMilliseconds;
      await live.close();
      // ignore: avoid_print
      print(
        'Nemotron: ${out.length} frasi, $partials provvisori; '
        '${info.duration.inSeconds} s di audio in $total ms (fattore '
        '${(total / info.duration.inMilliseconds).toStringAsFixed(3)})',
      );
      // ignore: avoid_print
      out.forEach(print);
      expect(partials, greaterThan(0));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 30)),
  );

  test(
    'modello incluso nella build: «Trascrivi con Nemotron» senza download',
    () async {
      final tmp = await Directory.systemTemp.createTemp('nm_incluso_');
      addTearDown(() => tmp.delete(recursive: true));
      final nm = service(tmp);
      expect(await nm.installed(), isTrue);
      final segs = await nm.transcribeFile(File(wavPath!));
      expect(segs, isNotEmpty);
      // ignore: avoid_print
      print('Dal modello incluso: ${segs.length} frasi');
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
