import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:university_notes/core/services/file_downloader.dart';
import 'package:university_notes/core/services/nemotron_engine.dart';
import 'package:university_notes/core/services/whisper_service.dart';
import 'package:university_notes/features/notes/recorder/streaming_segmenter.dart';
import 'package:university_notes/features/notes/recorder/wav.dart';

void main() {
  group('download di Nemotron (archivio tar.bz2)', () {
    late Directory tmp;
    late HttpServer server;
    final bodies = <String, List<int>>{
      'tokens.txt': List.generate(3000, (i) => i % 97),
      'encoder.int8.onnx': List.generate(120000, (i) => i % 251),
    };
    final hits = <String>[];
    late Uint8List archive;

    Uint8List makeArchive(Map<String, List<int>> files) {
      final a = Archive();
      a.add(ArchiveFile.string('$kNemotronDir/README.md', 'prova'));
      for (final e in files.entries) {
        a.add(ArchiveFile.bytes('$kNemotronDir/${e.key}', e.value));
      }
      return BZip2Encoder().encodeBytes(TarEncoder().encodeBytes(a));
    }

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('nm_dl_');
      hits.clear();
      archive = makeArchive(bodies);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        hits.add(req.uri.pathSegments.last);
        req.response.contentLength = archive.length;
        req.response.add(archive);
        await req.response.close();
      });
    });
    tearDown(() async {
      await server.close(force: true);
      await tmp.delete(recursive: true);
    });

    NemotronFile file(String name, {String? sha}) => NemotronFile(
      name,
      bodies[name]!.length,
      sha ?? sha256.convert(bodies[name]!).toString(),
    );

    NemotronService service({
      List<NemotronFile>? files,
      int? free,
      String? archiveSha,
      Directory? Function()? bundled,
      Future<void> Function(String archive, String dir, List<String> names)?
      extractor,
    }) => NemotronService(
      baseDir: () async => tmp,
      host: WhisperHost.windows,
      downloader: FileDownloader(freeSpace: (_) async => free),
      archiveUrl: Uri.parse('http://127.0.0.1:${server.port}/a.tar.bz2'),
      files: files ?? [file('tokens.txt'), file('encoder.int8.onnx')],
      archiveBytes: archive.length,
      archiveSha256: archiveSha ?? sha256.convert(archive).toString(),
      bundledDir: bundled ?? () => null,
      extractor: extractor,
    );

    test('archivio scaricato, file estratti e controllati, poi installato; '
        'l\'archivio si toglie', () async {
      final nm = service();
      expect(await nm.installed(), isFalse);
      final events = await nm.download().toList();
      expect(events.last.fraction, 1);
      expect(
        events.map((e) => e.fraction ?? 0).toList(),
        orderedEquals([...events.map((e) => e.fraction ?? 0)]..sort()),
      );
      expect(events.map((e) => e.phase), contains('Estraggo Nemotron…'));
      expect(await nm.installed(), isTrue);
      expect(await nm.downloadedBytes(), 123000);
      final dir = await nm.downloadDir();
      expect(
        File(p.join(dir.path, 'encoder.int8.onnx')).readAsBytesSync(),
        bodies['encoder.int8.onnx'],
      );
      // niente archivio né tar intermedio rimasti
      final left = Directory(p.dirname(dir.path))
          .listSync()
          .map((e) => p.basename(e.path))
          .where((n) => n.contains('.tar'));
      expect(left, isEmpty);
      // già scaricato: niente richieste
      hits.clear();
      await nm.download().toList();
      expect(hits, isEmpty);
      await nm.delete();
      expect(await nm.installed(), isFalse);
    });

    test('SHA-256 dell\'archivio diverso: scartato, errore chiaro', () async {
      final nm = service(archiveSha: 'a' * 64);
      await expectLater(
        nm.download().toList(),
        throwsA(
          isA<WhisperException>().having(
            (e) => e.message,
            'm',
            contains('SHA-256'),
          ),
        ),
      );
      expect(await nm.installed(), isFalse);
    });

    test('un file estratto con l\'impronta sbagliata: errore, niente '
        'modello a metà', () async {
      final nm = service(
        files: [
          file('tokens.txt', sha: 'b' * 64),
          file('encoder.int8.onnx'),
        ],
      );
      await expectLater(
        nm.download().toList(),
        throwsA(
          isA<WhisperException>().having(
            (e) => e.message,
            'm',
            contains('danneggiato'),
          ),
        ),
      );
      expect(await nm.installed(), isFalse);
    });

    test('spazio insufficiente: niente download', () async {
      final nm = service(free: 1000);
      await expectLater(
        nm.download().toList(),
        throwsA(isA<WhisperException>()),
      );
      expect(hits, isEmpty);
    });

    test('un download solo, seguito da più parti', () async {
      final nm = service();
      final a = nm.download().toList();
      final b = nm.download().toList();
      expect(nm.downloading, isTrue);
      await Future.wait([a, b]);
      expect(hits, hasLength(1));
      expect(nm.downloading, isFalse);
    });

    test('modello incluso nell\'app: si usa da lì, niente download', () async {
      final inc = Directory(p.join(tmp.path, 'app', 'data', 'nemotron'))
        ..createSync(recursive: true);
      for (final n in bodies.keys) {
        File(p.join(inc.path, n)).writeAsBytesSync(bodies[n]!);
      }
      final nm = service(bundled: () => inc);
      expect(await nm.isBundled(), isTrue);
      expect(await nm.installed(), isTrue);
      expect((await nm.modelDir()).path, inc.path);
      // «scarica» non scarica niente, «elimina» non tocca il modello incluso
      expect((await nm.download().toList()).last.fraction, 1);
      expect(hits, isEmpty);
      await nm.delete();
      expect(File(p.join(inc.path, 'encoder.int8.onnx')).existsSync(), isTrue);

      // modello incluso incompleto (build a mano): ripiego sul download
      File(p.join(inc.path, 'tokens.txt')).writeAsStringSync('rotto');
      final broken = service(bundled: () => inc);
      expect(await broken.isBundled(), isFalse);
      expect(await broken.installed(), isFalse);
      await broken.download().toList();
      expect(hits, hasLength(1));
      expect(await broken.installed(), isTrue);
      expect((await broken.modelDir()).path, isNot(inc.path));
    });

    // estrazione finta: scrive i file giusti (impronte corrette) e si ferma
    // finché il test non la lascia finire, così l'annullamento arriva proprio
    // mentre l'isolate estrae
    final cancelled = isA<WhisperException>().having(
      (e) => e.message,
      'messaggio',
      'Download annullato.',
    );

    Future<Object?> outcome(Stream<WhisperProgress> s) {
      final ended = Completer<Object?>();
      s.listen(
        (_) {},
        onError: (Object e) {
          if (!ended.isCompleted) ended.complete(e);
        },
        onDone: () {
          if (!ended.isCompleted) ended.complete(null);
        },
      );
      return ended.future;
    }

    test('«Annulla» durante l\'estrazione: annullato, i file appena estratti '
        'si tolgono', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final nm = service(
        extractor: (archive, dir, names) async {
          for (final n in names) {
            File(p.join(dir, n)).writeAsBytesSync(bodies[n]!);
          }
          started.complete();
          await release.future;
        },
      );
      final cancel = CancelToken();
      final ended = outcome(nm.download(cancel: cancel));
      await started.future;
      final dir = await nm.downloadDir();
      // l'estrazione ha già scritto il modello completo e giusto
      expect(File(p.join(dir.path, 'encoder.int8.onnx')).existsSync(), isTrue);
      cancel.cancel();
      release.complete();
      expect(await ended, cancelled);
      expect(await nm.installed(), isFalse);
      expect(dir.listSync(), isEmpty);
    });

    test('«Elimina» durante l\'estrazione: annullato, aspetta la fine '
        'dell\'estrazione e il modello non torna al suo posto', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final nm = service(
        extractor: (archive, dir, names) async {
          for (final n in names) {
            File(p.join(dir, n)).writeAsBytesSync(bodies[n]!);
          }
          started.complete();
          await release.future;
        },
      );
      final ended = outcome(nm.download());
      await started.future;
      var deleted = false;
      final deleting = nm.delete().then((_) => deleted = true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(deleted, isFalse, reason: '«Elimina» aspetta l\'estrazione');
      release.complete();
      await deleting;
      expect(await ended, cancelled);
      expect(await nm.installed(), isFalse);
      final dir = await nm.downloadDir();
      expect(dir.listSync(), isEmpty);
      // un download dopo funziona di nuovo
      await service().download().toList();
      expect(await service().installed(), isTrue);
    });

    test('file a metà di un\'estrazione interrotta: tolti da «Elimina» e '
        'prima di un nuovo download', () async {
      final nm = service();
      final dir = await nm.downloadDir();
      final half = File(p.join(dir.path, 'encoder.int8.onnx.estratto'))
        ..writeAsBytesSync(List.filled(1000, 1));
      final tar = File(
        p.join(tmp.path, 'nemotron', '$kNemotronDir.tar.bz2.tar'),
      )..writeAsBytesSync(List.filled(1000, 2));
      await nm.delete();
      expect(half.existsSync(), isFalse);
      expect(tar.existsSync(), isFalse);
      half.writeAsBytesSync(List.filled(1000, 1));
      await nm.download().toList();
      expect(half.existsSync(), isFalse);
      expect(await nm.installed(), isTrue);
    });

    test('modello delle versioni precedenti accanto all\'eseguibile (zip '
        'nuovo scompattato sopra il vecchio): si toglie solo se è proprio '
        'quello', () async {
      // pesi dei file che riconoscono il modello (quelli veri sono in
      // kOldBundledSizes: 652184281 e 93939 byte)
      const sizes = {'encoder.int8.onnx': 7, 'tokens.txt': 3};
      void fill(Directory d, List<String> files) {
        for (final f in files) {
          File(p.join(d.path, f)).writeAsStringSync('x' * (sizes[f] ?? 1));
        }
      }

      Directory oldDir(String name, List<String> files) {
        final d = Directory(p.join(tmp.path, name, 'data', 'parakeet'))
          ..createSync(recursive: true);
        fill(d, files);
        return d;
      }

      NemotronService withOld(Directory d) => NemotronService(
        baseDir: () async => tmp,
        host: WhisperHost.windows,
        bundledDir: () => null,
        oldBundledDir: () => d,
        oldBundledSizes: sizes,
      );

      final old = oldDir('app1', [
        'encoder.int8.onnx',
        'decoder.int8.onnx',
        'joiner.int8.onnx',
        'tokens.txt',
        'silero_vad.onnx',
        'LICENSE.txt',
        'NOTICE.txt',
      ]);
      await withOld(old).deleteOldModels();
      expect(old.existsSync(), isFalse);

      // con un file che non è del modello vecchio: non si tocca niente
      final other = oldDir('app2', [
        'encoder.int8.onnx',
        'tokens.txt',
        'LICENSE.txt',
        'mio_appunto.txt',
      ]);
      await withOld(other).deleteOldModels();
      expect(
        other.listSync().map((e) => p.basename(e.path)).toSet(),
        {'encoder.int8.onnx', 'tokens.txt', 'LICENSE.txt', 'mio_appunto.txt'},
      );

      // con una sottocartella neanche
      final nested = oldDir('app3', ['encoder.int8.onnx', 'tokens.txt']);
      Directory(p.join(nested.path, 'dentro')).createSync();
      await withOld(nested).deleteOldModels();
      expect(nested.existsSync(), isTrue);
      expect(File(p.join(nested.path, 'tokens.txt')).existsSync(), isTrue);

      // stessi nomi ma pesi diversi (un altro modello): resta
      final resized = oldDir('app4', ['tokens.txt', 'LICENSE.txt']);
      File(p.join(resized.path, 'encoder.int8.onnx')).writeAsStringSync('y');
      await withOld(resized).deleteOldModels();
      expect(resized.listSync(), hasLength(3));
      // senza i file che lo riconoscono: resta
      final partial = oldDir('app5', ['encoder.int8.onnx', 'LICENSE.txt']);
      await withOld(partial).deleteOldModels();
      expect(partial.listSync(), hasLength(2));

      // un file in uso (Windows): encoder e token restano, così la cartella si
      // riconosce ancora e al prossimo avvio si riprova
      if (Platform.isWindows) {
        final busy = oldDir('app6', [
          'encoder.int8.onnx',
          'tokens.txt',
          'LICENSE.txt',
          'NOTICE.txt',
        ]);
        final open = File(p.join(busy.path, 'LICENSE.txt')).openSync();
        await withOld(busy).deleteOldModels();
        expect(File(p.join(busy.path, 'encoder.int8.onnx')).existsSync(), isTrue);
        expect(File(p.join(busy.path, 'tokens.txt')).existsSync(), isTrue);
        open.closeSync();
        await withOld(busy).deleteOldModels();
        expect(busy.existsSync(), isFalse);
      }

      // con i pesi veri del modello di prima
      expect(kOldBundledSizes, {
        'encoder.int8.onnx': 652184281,
        'tokens.txt': 93939,
      });
    });

    test('modello delle versioni precedenti accanto all\'eseguibile: un '
        'collegamento (giunzione, link simbolico) non si segue', () async {
      const sizes = {'encoder.int8.onnx': 7, 'tokens.txt': 3};
      // la cartella vera, altrove, con proprio i file del modello vecchio
      final target = Directory(p.join(tmp.path, 'altrove'))..createSync();
      for (final f in ['encoder.int8.onnx', 'tokens.txt', 'LICENSE.txt']) {
        File(p.join(target.path, f)).writeAsStringSync('x' * (sizes[f] ?? 1));
      }
      final data = Directory(p.join(tmp.path, 'app', 'data'))
        ..createSync(recursive: true);
      final link = Link(p.join(data.path, 'parakeet'));
      try {
        // su Windows Dart crea una giunzione verso una cartella
        link.createSync(target.path);
      } on FileSystemException catch (e) {
        markTestSkipped('collegamenti non disponibili: $e');
        return;
      }
      await NemotronService(
        baseDir: () async => tmp,
        host: WhisperHost.windows,
        bundledDir: () => null,
        oldBundledDir: () => Directory(link.path),
        oldBundledSizes: sizes,
      ).deleteOldModels();
      expect(target.listSync(), hasLength(3));
      expect(link.existsSync(), isTrue);
      link.deleteSync();
    });

    test('modello delle versioni precedenti (Parakeet) scaricato: si toglie, '
        'il resto della cartella dell\'app no', () async {
      final parent = Directory(p.join(tmp.path, kNemotronOldParent));
      final old = Directory(p.join(parent.path, kNemotronOldDirs.single))
        ..createSync(recursive: true);
      File(p.join(old.path, 'encoder.int8.onnx')).writeAsStringSync('vecchio');
      File(p.join(parent.path, 'silero_vad.onnx')).writeAsStringSync('vad');
      final nm = service();
      // un vecchio modello non conta come modello installato
      expect(await nm.installed(), isFalse);
      await nm.deleteOldModels();
      expect(parent.existsSync(), isFalse);

      // una cartella che non è dell'app accanto ai modelli vecchi resta
      old.createSync(recursive: true);
      final other = Directory(p.join(parent.path, 'altro'))..createSync();
      await nm.download().toList();
      expect(old.existsSync(), isFalse);
      expect(other.existsSync(), isTrue);
    });
  });

  group('guadagno quando si trascrive da un file', () {
    late Directory tmp;
    late _RecordingWorker worker;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('nm_gain_');
      worker = _RecordingWorker();
    });
    tearDown(() => tmp.delete(recursive: true));

    NemotronService service() {
      final inc = Directory(p.join(tmp.path, 'incluso'))..createSync();
      final body = [1, 2, 3];
      File(p.join(inc.path, 'tokens.txt')).writeAsBytesSync(body);
      return NemotronService(
        baseDir: () async => tmp,
        host: WhisperHost.windows,
        files: [
          NemotronFile('tokens.txt', 3, sha256.convert(body).toString()),
        ],
        bundledDir: () => inc,
        workerFactory: (_) async => worker,
      );
    }

    /// Parlato finto a sillabe, con [db] dBFS di RMS mentre suona, su un
    /// leggero rumore di fondo.
    Int16List speech(double seconds, double db) {
      final r = math.Random(5);
      final n = (seconds * 16000).round();
      final a = math.pow(10, db / 20) * 32768 * math.sqrt2;
      return Int16List.fromList([
        for (var i = 0; i < n; i++)
          ((i % 6400) < 4000 ? a * math.sin(2 * math.pi * 200 * i / 16000) : 0)
                  .round() +
              r.nextInt(5) -
              2,
      ]);
    }

    Future<File> wavOf(Int16List s) async {
      final f = File(p.join(tmp.path, 'a.wav'));
      await writeWav16k(f, s);
      return f;
    }

    test('«Trascrivi con Nemotron», file a volume molto basso: alzato già dal '
        'primo campione, con tutto l\'audio una volta sola; il file non '
        'cambia', () async {
      final s = speech(40, -50);
      final f = await wavOf(s);
      final before = f.readAsBytesSync();
      await service().transcribeFile(f);
      expect(worker.starts.first, 0);
      expect(worker.samples, hasLength(s.length));
      // i primi 2 s arrivano già molto più forti di com'erano
      expect(
        worker.rmsDb(0, 2 * 16000),
        greaterThan(_rmsDb(s, 0, 2 * 16000) + 15),
      );
      expect(f.readAsBytesSync(), before);
    });

    test('«Trascrivi con Nemotron», volume normale: al modello gli stessi '
        'campioni', () async {
      final s = speech(40, -24);
      await service().transcribeFile(await wavOf(s));
      expect(worker.samples, hasLength(s.length));
      for (var i = 0; i < s.length; i += 997) {
        expect(worker.samples[i], closeTo(s[i], 0.5));
      }
    });

    test('tratto recuperato nei primi secondi (senza audio prima): il livello '
        'lo impara dall\'inizio del file', () async {
      final s = speech(40, -50);
      final e = await service().liveEngine();
      worker.samples.clear();
      worker.starts.clear();
      await e.transcribeRange(
        await wavOf(s),
        const Duration(seconds: 2),
        const Duration(seconds: 8),
      );
      await e.close();
      expect(worker.starts.first, 0);
      expect(
        worker.rmsDb(0, 2 * 16000),
        greaterThan(_rmsDb(s, 0, 2 * 16000) + 15),
      );
    });

    test('tratto recuperato più avanti: il livello lo impara dall\'audio '
        'prima, che al modello non arriva', () async {
      final s = speech(60, -50);
      final e = await service().liveEngine();
      worker.samples.clear();
      worker.starts.clear();
      await e.transcribeRange(
        await wavOf(s),
        const Duration(seconds: 40),
        const Duration(seconds: 44),
      );
      await e.close();
      // dal modello solo i 4 s prima del tratto (kStreamRangeLead), il tratto
      // e la coda; i 10 s di prima servono solo al guadagno
      expect(worker.starts.first, 36 * 16000);
      expect(worker.samples.length, closeTo(9.5 * 16000, 1));
      expect(
        worker.rmsDb(0, 2 * 16000),
        greaterThan(_rmsDb(s, 36 * 16000, 38 * 16000) + 15),
      );
    });
  });

  group('dati del modello', () {
    test(
      'file pubblicati: pesi e impronte; id vecchio letto come Nemotron',
      () {
        expect(kNemotronFiles, hasLength(4));
        expect(kNemotronBytes, 682215474);
        expect(kNemotronModel.approxBytes, kNemotronBytes);
        for (final f in kNemotronFiles) {
          expect(f.sha256, hasLength(64));
        }
        expect(kNemotronArchiveSha256, hasLength(64));
        expect(kNemotronArchiveUrl, endsWith('$kNemotronDir.tar.bz2'));
        expect(kNemotronArchiveUrl, startsWith('https://github.com/k2-fsa/'));
        expect(canonicalEngineId(kLegacyEngineId), kNemotronId);
        expect(canonicalEngineId('small'), 'small');
        expect(whisperModelById(kNemotronId), kNemotronModel);
        expect(whisperModelLabel(kNemotronId), 'Nemotron');
        expect(whisperModelLabel(kLegacyEngineId), kLegacyEngineName);
        expect(
          File(
            p.join(
              Directory.current.path,
              'assets',
              'vad',
              'ggml-silero-v5.1.2.bin',
            ),
          ).lengthSync(),
          kWhisperVadBytes,
        );
        // licenza del modello e avviso inclusi nell'app
        for (final f in ['OpenMDW-1.1.txt', 'nemotron_NOTICE.txt']) {
          final t = File(
            p.join(Directory.current.path, 'assets', 'licenses', f),
          ).readAsStringSync();
          expect(t, contains('OpenMDW'));
        }
      },
    );

    test('su telefono Nemotron non c\'è', () async {
      final tmp = await Directory.systemTemp.createTemp('nm_phone_');
      addTearDown(() => tmp.delete(recursive: true));
      final nm = NemotronService(
        baseDir: () async => tmp,
        host: WhisperHost.android,
      );
      expect(nm.platformSupported, isFalse);
      expect(await nm.installed(), isFalse);
      expect(await nm.unavailableReason(), contains('PC e Mac'));
    });
  });
}

double _rmsDb(List<num> s, int from, int to) {
  var t = 0.0;
  for (var i = from; i < to; i++) {
    t += s[i] * s[i];
  }
  final r = math.sqrt(t / (to - from)) / 32768;
  return r > 0 ? 20 * math.log(r) / math.ln10 : -120;
}

/// Il worker di Nemotron senza modello: conserva l'audio ricevuto.
class _RecordingWorker implements NemotronWorker {
  final samples = <double>[];
  final starts = <int>[];

  double rmsDb(int from, int to) => _rmsDb(samples, from, to);

  @override
  Future<void> open(
    int session, {
    String language = 'it',
    int? skipUntil,
    int? keepUntil,
  }) async {}

  @override
  Future<LiveStep> feed(
    int session,
    int start,
    Float32List data, {
    bool partial = true,
    bool resume = false,
  }) async {
    starts.add(start);
    for (final x in data) {
      samples.add(x * 32768);
    }
    return const LiveStep();
  }

  @override
  Future<LiveStep> flush(int session) async => const LiveStep();

  @override
  Future<void> closeSession(int session) async {}

  @override
  Future<void> dispose() async {}
}
