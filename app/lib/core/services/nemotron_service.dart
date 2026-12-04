import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import '../../features/notes/recorder/live_input_gain.dart';
import '../../features/notes/recorder/recording_meta.dart';
import '../../features/notes/recorder/streaming_segmenter.dart';
import '../../features/notes/recorder/wav.dart';
import '../i18n/lang.dart';
import 'file_downloader.dart';
import 'nemotron_engine.dart';
import 'whisper_service.dart';

export '../../features/links/nemotron_model.dart';

/// NVIDIA Nemotron 3.5 ASR Streaming 0.6B su PC e Mac (Windows, macOS,
/// Linux): il testo istantaneo del registratore e il ripiego di «Trascrivi
/// con…», sempre nella lingua della lezione.
///
/// - **Consegna**: i quattro file ONNX int8 (650 MiB) sono **inclusi nelle
///   build desktop** ([bundledModelDir]): su Windows (e Linux) in
///   `data/nemotron/` accanto all'eseguibile (windows/CMakeLists.txt li
///   estrae dall'archivio durante la build e li installa lì: installatore,
///   zip e MSIX), su macOS in `UniNotes.app/Contents/Resources/nemotron/`
///   (copiati dal workflow prima della firma,
///   tool/prepara_modello_nemotron.py). Si leggono da lì, senza copiarli.
///   Solo se mancano o sono incompleti (build fatte a mano senza modello)
///   si scarica l'archivio ufficiale (475 MB) alla prima registrazione o
///   dalla card dei collegamenti, con ripresa (`.part`), spazio libero
///   controllato prima di iniziare, SHA-256 verificato e annullamento, e se
///   ne estraggono i quattro file (ognuno con il suo SHA-256) ([download]);
///   un solo download alla volta, condiviso fra card e registratore.
/// - **Modelli precedenti**: la cartella di Parakeet scaricata dalle
///   versioni fino al 07/11/2026 si toglie alla prima occasione
///   ([deleteOldModels]).
/// - **Motore**: un isolate con sherpa-onnx ([NemotronWorker]) e il
///   modello in memoria finché qualcuno lo usa ([liveEngine],
///   [transcribeFile]).
class NemotronService {
  NemotronService({
    required this._baseDir,
    required this.host,
    FileDownloader? downloader,
    this._device,
    Future<NemotronWorker> Function(NemotronPaths paths)? workerFactory,
    Uri? archiveUrl,
    this._toWav,
    this.files = kNemotronFiles,
    this.archiveBytes = kNemotronArchiveBytes,
    this.archiveSha256 = kNemotronArchiveSha256,
    Directory? Function()? bundledDir,
    Directory? Function()? oldBundledDir,
    this.oldBundledSizes = kOldBundledSizes,
    Future<void> Function(String archive, String dir, List<String> names)?
    extractor,
  }) : _bundledDir = bundledDir ?? defaultBundledDir,
       _oldBundledDir = oldBundledDir ?? defaultOldBundledDir,
       _extractor = extractor ?? _extractInIsolate,
       _downloader = downloader ?? FileDownloader(),
       _workerFactory =
           workerFactory ?? ((paths) => NemotronWorker.start(paths)),
       _archiveUrl = archiveUrl ?? Uri.parse(kNemotronArchiveUrl);

  final Future<Directory> Function() _baseDir;
  final WhisperHost host;
  final FileDownloader _downloader;
  final Future<DeviceProfile> Function()? _device;
  final Future<NemotronWorker> Function(NemotronPaths paths) _workerFactory;
  final Uri _archiveUrl;
  final Future<File?> Function(File audio, Directory tmp)? _toWav;

  /// File del modello (sostituibili nei test).
  final List<NemotronFile> files;

  /// Peso e impronta dell'archivio da scaricare (sostituibili nei test).
  final int archiveBytes;
  final String? archiveSha256;

  /// Nemotron c'è solo nelle build desktop (sul telefono resta Whisper).
  bool get platformSupported =>
      host == WhisperHost.windows ||
      host == WhisperHost.macos ||
      host == WhisperHost.linux;

  final Directory? Function() _bundledDir;
  final Directory? Function() _oldBundledDir;

  /// Estrae l'archivio (in un isolate; sostituibile nei test).
  final Future<void> Function(String archive, String dir, List<String> names)
  _extractor;

  static Future<void> _extractInIsolate(
    String archive,
    String dir,
    List<String> names,
  ) => Isolate.run(() => _extract(archive, dir, names));

  /// Peso esatto dei file che riconoscono il modello precedente accanto
  /// all'eseguibile ([kOldBundledSizes]; sostituibile nei test).
  final Map<String, int> oldBundledSizes;

  /// Cartella del modello incluso nella build: `data/nemotron/` accanto
  /// all'eseguibile (Windows, Linux), `Contents/Resources/nemotron/` nel
  /// bundle (macOS). null se non si sa.
  static Directory? defaultBundledDir() {
    try {
      final exe = p.dirname(Platform.resolvedExecutable);
      if (Platform.isMacOS) {
        return Directory(
          p.normalize(p.join(exe, '..', 'Resources', 'nemotron')),
        );
      }
      if (Platform.isWindows || Platform.isLinux) {
        return Directory(p.join(exe, 'data', 'nemotron'));
      }
    } catch (_) {}
    return null;
  }

  Future<Directory?>? _bundled;

  /// Il modello incluso nell'app, se c'è tutto (file con la dimensione
  /// giusta: lo SHA-256 si controlla durante la build). Letto una volta.
  Future<Directory?> bundledModelDir() => _bundled ??= () async {
    if (!platformSupported) return null;
    final d = _bundledDir();
    if (d == null) return null;
    for (final f in files) {
      if (!await _complete(f, d)) return null;
    }
    return d;
  }();

  /// Il modello è quello incluso nell'app (niente da scaricare né eliminare).
  Future<bool> isBundled() async => await bundledModelDir() != null;

  Future<Directory> _parent() async =>
      Directory(p.join((await _baseDir()).path, 'nemotron'));

  /// Cartella del modello scaricato dall'app (ripiego).
  Future<Directory> downloadDir() async {
    final d = Directory(p.join((await _parent()).path, kNemotronDir));
    await d.create(recursive: true);
    return d;
  }

  /// Cartella da cui si legge il modello: quello incluso, altrimenti quello
  /// scaricato.
  Future<Directory> modelDir() async =>
      await bundledModelDir() ?? await downloadDir();

  Future<File> _file(NemotronFile f) async =>
      File(p.join((await downloadDir()).path, f.name));

  Future<File> _archive() async =>
      File(p.join((await _parent()).path, '$kNemotronDir.tar.bz2'));

  Future<bool> _complete(NemotronFile f, [Directory? dir]) async {
    final file = dir == null ? await _file(f) : File(p.join(dir.path, f.name));
    try {
      return await file.exists() && await file.length() == f.bytes;
    } catch (_) {
      return false;
    }
  }

  Future<void>? _oldCleaned;

  /// Il modello c'è: incluso nell'app o scaricato (file con la dimensione
  /// giusta: lo SHA-256 si controlla durante la build o l'estrazione). La
  /// prima volta toglie anche i modelli precedenti ([deleteOldModels]).
  Future<bool> installed() async {
    if (!platformSupported) return false;
    unawaited(_oldCleaned ??= deleteOldModels());
    if (await isBundled()) return true;
    for (final f in files) {
      if (!await _complete(f)) return false;
    }
    return true;
  }

  /// File che può contenere la cartella del modello precedente accanto
  /// all'eseguibile (`data/parakeet/` delle build fino al 07/11/2026).
  static const _oldBundledNames = {
    'encoder.int8.onnx',
    'decoder.int8.onnx',
    'joiner.int8.onnx',
    'tokens.txt',
    'silero_vad.onnx',
    'LICENSE.txt',
    'NOTICE.txt',
    'silero_vad_LICENSE.txt',
    'onnxruntime_LICENSE.txt',
    'sherpa-onnx_LICENSE.txt',
  };

  /// Cartella del modello precedente accanto all'eseguibile: `data/parakeet/`
  /// su Windows e Linux (chi scompatta lo zip nuovo sopra quello vecchio la
  /// tiene). Sul Mac il bundle si sostituisce tutto: null.
  static Directory? defaultOldBundledDir() {
    try {
      if (Platform.isWindows || Platform.isLinux) {
        final exe = p.dirname(Platform.resolvedExecutable);
        return Directory(p.join(exe, 'data', kNemotronOldParent));
      }
    } catch (_) {}
    return null;
  }

  /// Toglie i modelli precedenti (Parakeet fino al 07/11/2026, ~670 MB):
  /// - le cartelle scaricate dall'app ([kNemotronOldDirs]) e, se resta vuota,
  ///   la cartella che le conteneva;
  /// - `data/parakeet/` accanto all'eseguibile, ma solo se contiene soltanto
  ///   i file di quel modello (nome fisso, nessuna sottocartella, encoder e
  ///   token presenti con il peso esatto, [kOldBundledSizes]) e non è un
  ///   collegamento (giunzione, link simbolico) a un'altra cartella: una
  ///   cartella diversa non si tocca. In una cartella protetta (MSIX) non si
  ///   può e resta.
  ///
  /// Un file in uso (Windows) resta: si riprova al prossimo avvio (in
  /// `data/parakeet/` encoder e token si tolgono per ultimi, e ci si ferma al
  /// primo file che resta, così la cartella si riconosce ancora).
  Future<void> deleteOldModels() async {
    await _deleteOldBundled();
    try {
      final parent = Directory(
        p.join((await _baseDir()).path, kNemotronOldParent),
      );
      if (!await parent.exists()) return;
      for (final name in kNemotronOldDirs) {
        final d = Directory(p.join(parent.path, name));
        try {
          if (await d.exists()) await d.delete(recursive: true);
        } catch (_) {}
      }
      // il VAD copiato accanto ai modelli vecchi, poi la cartella se è vuota
      for (final e in await parent.list().toList()) {
        if (e is File && p.basename(e.path) == 'silero_vad.onnx') {
          try {
            await e.delete();
          } catch (_) {}
        }
      }
      if (await parent.list().isEmpty) await parent.delete();
    } catch (_) {}
  }

  Future<void> _deleteOldBundled() async {
    try {
      final d = _oldBundledDir();
      if (d == null) return;
      // un collegamento (giunzione, link simbolico) porta altrove: non si tocca
      final type = await FileSystemEntity.type(d.path, followLinks: false);
      if (type != FileSystemEntityType.directory) return;
      if (!await _sameDir(d)) return;
      final entries = await d.list(followLinks: false).toList();
      final names = {for (final e in entries) p.basename(e.path)};
      if (!entries.every((e) => e is File) ||
          !names.every(_oldBundledNames.contains)) {
        return;
      }
      for (final e in oldBundledSizes.entries) {
        final f = File(p.join(d.path, e.key));
        if (!names.contains(e.key) || await f.length() != e.value) return;
      }
      // i file che riconoscono il modello per ultimi, e solo se tutto il resto
      // se n'è andato: se qualcosa resta (file in uso), al prossimo avvio la
      // cartella si riconosce ancora e si riprova
      final last = [
        for (final name in oldBundledSizes.keys)
          for (final e in entries)
            if (p.basename(e.path) == name) e,
      ];
      for (final e in [
        for (final e in entries)
          if (!last.contains(e)) e,
        ...last,
      ]) {
        try {
          await e.delete();
        } catch (_) {
          return;
        }
      }
      if (await d.list().isEmpty) await d.delete();
    } catch (_) {}
  }

  /// [d] è proprio la cartella che dice il suo percorso (la cartella che la
  /// contiene più il nome), non un collegamento verso un'altra.
  static Future<bool> _sameDir(Directory d) async {
    final real = await d.resolveSymbolicLinks();
    final parent = await d.parent.resolveSymbolicLinks();
    final want = p.join(parent, p.basename(d.path));
    return Platform.isWindows
        ? p.equals(real.toLowerCase(), want.toLowerCase())
        : p.equals(real, want);
  }

  /// Byte già scaricati (file estratti completi e parte dell'archivio), per
  /// «Riprendi».
  Future<int> downloadedBytes() async {
    var n = 0;
    for (final f in files) {
      if (await _complete(f)) n += f.bytes;
    }
    if (n > 0) return n;
    final part = File('${(await _archive()).path}.part');
    if (await part.exists()) return part.length();
    return 0;
  }

  /// Perché Nemotron non può girare qui (null = può): sistema, RAM.
  Future<String?> unavailableReason() async {
    if (!platformSupported) {
      return tr(
        'Nemotron si usa solo su PC e Mac.',
        'Nemotron only works on PC and Mac.',
      );
    }
    try {
      final d = await _device?.call();
      final ram = d?.ramBytes;
      if (ram != null && ram < kNemotronMinRam * 0.9) {
        return tr(
          'Nemotron richiede almeno 4 GB di RAM (questo dispositivo ne '
              'ha ${d!.ramGb}).',
          'Nemotron requires at least 4 GB of RAM (this device has '
              '${d.ramGb}).',
        );
      }
    } catch (_) {}
    return null;
  }

  // -------------------------------------------------------------- download

  _SharedDownload? _running;

  /// Download in corso (dalla card o dal registratore).
  bool get downloading => _running != null;

  /// Avanzamento del download in corso (0–1).
  double? get progress => _running?.last?.fraction;

  /// Scarica e estrae i file che mancano. Se un download è già in corso si
  /// segue quello; [cancel] lo annulla (la parte scaricata resta per
  /// riprendere).
  Stream<WhisperProgress> download({CancelToken? cancel}) {
    final r = _running ??= _SharedDownload(_downloadAll)
      ..done.whenComplete(() => _running = null).ignore();
    if (cancel != null) r.follow(cancel);
    return r.stream();
  }

  Future<bool> _allComplete() async {
    for (final f in files) {
      if (!await _complete(f)) return false;
    }
    return true;
  }

  Future<void> _downloadAll(
    void Function(WhisperProgress) report,
    CancelToken cancel,
  ) async {
    await deleteOldModels();
    // modello incluso nell'app o già estratto: niente da scaricare
    if (await isBundled() || await _allComplete()) {
      report(WhisperProgress(tr('Pronto', 'Ready'), 1));
      return;
    }
    final dir = await downloadDir();
    final archive = await _archive();
    // file a metà di un'estrazione interrotta (app chiusa, disco pieno)
    await _deleteExtractLeftovers();
    final part = File('${archive.path}.part');
    final have = await archive.exists()
        ? archiveBytes
        : (await part.exists() ? await part.length() : 0);
    // archivio, il tar intermedio e i file estratti
    const extractShare = 0.1;
    try {
      await _downloader.checkSpace(
        dir,
        archiveBytes - have + 2 * kNemotronBytes,
      );
      report(WhisperProgress(_label(have), have / archiveBytes * 0.9));
      if (!await archive.exists() || await archive.length() != archiveBytes) {
        await for (final d in _downloader.download(
          _archiveUrl,
          archive,
          cancel: cancel,
          expectedBytes: archiveBytes,
          sha256: archiveSha256,
        )) {
          report(
            WhisperProgress(
              _label(d.received),
              d.received / archiveBytes * (1 - extractShare),
            ),
          );
        }
      }
    } on DownloadException catch (e) {
      throw WhisperException(e.message);
    }
    if (cancel.isCancelled) throw DownloadCancelled();
    report(
      WhisperProgress(
        tr('Estraggo Nemotron…', 'Extracting Nemotron…'),
        1 - extractShare,
      ),
    );
    final names = [for (final f in files) f.name];
    try {
      await _extractor(archive.path, dir.path, names);
    } catch (e) {
      await _deleteExtractLeftovers();
      throw WhisperException(
        tr(
          'Archivio di Nemotron non leggibile: $e',
          'Nemotron archive is not readable: $e',
        ),
      );
    }
    // annullato («Elimina» o «Annulla») mentre si estraeva: l'estrazione non
    // si interrompe a metà, i file appena estratti si tolgono
    if (cancel.isCancelled) {
      await _deleteModelFiles();
      throw DownloadCancelled();
    }
    for (final f in files) {
      final file = await _file(f);
      if (!await _complete(f) ||
          await FileDownloader.sha256Of(file) != f.sha256) {
        try {
          await file.delete();
        } catch (_) {}
        throw WhisperException(
          tr(
            'File di Nemotron danneggiato (${f.name}): riprova il download.',
            'Nemotron file is damaged (${f.name}): try the download again.',
          ),
        );
      }
    }
    try {
      await archive.delete();
    } catch (_) {}
    report(WhisperProgress(tr('Pronto', 'Ready'), 1));
  }

  static String _label(int got) => tr(
    'Scarico Nemotron (${DownloadProgress.mb(got)} di '
        '${DownloadProgress.mb(kNemotronArchiveBytes)})',
    'Downloading Nemotron (${DownloadProgress.mb(got)} of '
        '${DownloadProgress.mb(kNemotronArchiveBytes)})',
  );

  /// Elimina il modello scaricato (si potrà riscaricare) e quelli
  /// precedenti; quello incluso nell'app non si tocca. Un download in corso
  /// si annulla e si aspetta che si fermi: un'estrazione già partita non
  /// rimette i file a posto dopo.
  Future<void> delete() async {
    final running = _running;
    running?.cancel();
    try {
      await running?.done;
    } catch (_) {}
    await deleteOldModels();
    await _deleteModelFiles();
    for (final path in [
      (await _archive()).path,
      '${(await _archive()).path}.part',
    ]) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  /// Toglie i file del modello scaricato e quelli a metà dell'estrazione.
  Future<void> _deleteModelFiles() async {
    final d = await downloadDir();
    for (final f in files) {
      try {
        final file = File(p.join(d.path, f.name));
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    await _deleteExtractLeftovers();
  }

  /// File a metà di un'estrazione (`<nome>.estratto`, fino a ~630 MB) e il
  /// tar intermedio.
  Future<void> _deleteExtractLeftovers() async {
    final d = await downloadDir();
    for (final path in [
      for (final f in files) p.join(d.path, '${f.name}.estratto'),
      '${(await _archive()).path}.tar',
    ]) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  // --------------------------------------------------------------- motore

  Future<NemotronWorker>? _worker;
  int _users = 0;
  int _nextSession = 0;

  Future<NemotronWorker> _acquire() async {
    _users++;
    try {
      return await (_worker ??= _startWorker());
    } catch (e) {
      _users--;
      _worker = null;
      rethrow;
    }
  }

  Future<NemotronWorker> _startWorker() async {
    if (!await installed()) {
      throw NemotronException(
        tr(
          'Il modello Nemotron non è scaricato.',
          'The Nemotron model is not downloaded.',
        ),
      );
    }
    final d = (await modelDir()).path;
    return _workerFactory(
      NemotronPaths(
        encoder: p.join(d, 'encoder.int8.onnx'),
        decoder: p.join(d, 'decoder.int8.onnx'),
        joiner: p.join(d, 'joiner.int8.onnx'),
        tokens: p.join(d, 'tokens.txt'),
      ),
    );
  }

  Future<void> _release() async {
    _users--;
    if (_users > 0) return;
    _users = 0;
    final w = _worker;
    _worker = null;
    try {
      await (await w)?.dispose();
    } catch (_) {}
  }

  /// Nemotron per il testo dal vivo nella lingua della lezione [language]
  /// («it» o «en»; errore se non può partire: modello mancante o
  /// danneggiato, libreria nativa assente).
  Future<StreamingLiveEngine> liveEngine({String language = 'it'}) async {
    final w = await _acquire();
    final session = _nextSession++;
    try {
      await w.open(session, language: language);
    } catch (e) {
      await _release();
      rethrow;
    }
    return _NemotronLive(this, w, session, language);
  }

  /// Audio prima di un tratto recuperato su cui il guadagno impara il livello
  /// (oltre a quello dato al modello, [kStreamRangeLead]).
  static const _gainWarm = Duration(seconds: 10);

  /// Audio dall'inizio del file su cui il guadagno impara il livello, se il
  /// tratto parte dall'inizio («Trascrivi con Nemotron», i primi 4 s).
  static const _gainStart = Duration(seconds: 15);

  /// Trascrive [from]–[to] del WAV [wav] in una sessione a parte (blocchi
  /// da 30 s, senza testo provvisorio), nella lingua [language]: le parole
  /// che iniziano nel tratto. Si legge anche un po' di audio prima (le sue
  /// parole si scartano) e, se il tratto finisce prima della fine del file,
  /// [kStreamRangeTail] dopo, perché la parola che attraversa la fine resti
  /// intera.
  Future<List<TranscriptSegment>> _transcribeWav(
    NemotronWorker w,
    File wav,
    WavInfo info,
    Duration from,
    Duration to, {
    required String language,
    void Function(double fraction)? progress,
    CancelToken? cancel,
  }) async {
    final session = _nextSession++;
    // un po' di audio prima del tratto, con le sue parole scartate
    final lead = from > kStreamRangeLead
        ? from - kStreamRangeLead
        : Duration.zero;
    final more = to + kStreamRangeTail;
    final readTo = to < info.duration
        ? (more < info.duration ? more : info.duration)
        : to;
    await w.open(
      session,
      language: language,
      skipUntil: from > Duration.zero ? durationToSamples(from) : null,
      keepUntil: readTo > to ? durationToSamples(to) : null,
    );
    try {
      final out = <TranscriptSegment>[];
      const block = Duration(seconds: 30);
      // come dal vivo: la voce molto bassa si alza, il volume normale resta
      // identico, il file non si tocca
      final gain = LiveInputGain();
      // il guadagno sente prima un po' di audio (non va al modello), così
      // conosce già il livello quando parte il tratto: quello precedente o,
      // all'inizio del file, l'inizio stesso, che poi si rilegge da capo
      final learnFrom = lead > _gainWarm ? lead - _gainWarm : Duration.zero;
      final learnTo = lead > Duration.zero
          ? lead
          : (_gainStart < info.duration ? _gainStart : info.duration);
      final learn = await readWavRange(wav, info, learnFrom, learnTo);
      if (learn.isNotEmpty) {
        gain.process(toMono16k(learn, info.sampleRate, info.channels));
      }
      var next = durationToSamples(lead);
      final total = (readTo - lead).inMilliseconds;
      for (var t = lead; t < readTo; t += block) {
        if (cancel?.isCancelled ?? false) {
          throw WhisperException(
            tr('Trascrizione annullata.', 'Transcription canceled.'),
          );
        }
        final e = t + block < readTo ? t + block : readTo;
        final raw = await readWavRange(wav, info, t, e);
        if (raw.isEmpty) break;
        final mono = toMono16k(raw, info.sampleRate, info.channels);
        final step = await w.feed(
          session,
          next,
          int16ToFloat(gain.process(mono)),
          partial: false,
        );
        next += mono.length;
        out.addAll(step.committed);
        if (total > 0) {
          progress?.call(((e - lead).inMilliseconds / total).clamp(0, 1));
        }
      }
      out.addAll((await w.flush(session)).committed);
      return out;
    } finally {
      try {
        await w.closeSession(session);
      } catch (_) {}
    }
  }

  /// «Trascrivi con Nemotron»: tutto [audio] (anche ore), a blocchi, nella
  /// lingua della lezione [language] (fissata: niente frasi in altre
  /// lingue).
  Future<List<WhisperSegment>> transcribeFile(
    File audio, {
    void Function(WhisperProgress)? onProgress,
    CancelToken? cancel,
    String language = 'it',
  }) async {
    if (!await audio.exists()) {
      throw WhisperException(
        tr(
          'File audio non trovato: ${audio.path}',
          'Audio file not found: ${audio.path}',
        ),
      );
    }
    onProgress?.call(
      WhisperProgress(tr('Preparo l\'audio…', 'Preparing the audio…'), null),
    );
    final tmp = await Directory.systemTemp.createTemp('uninotes_nemotron_');
    try {
      var wav = audio;
      var info = p.extension(audio.path).toLowerCase() == '.wav'
          ? await readWavInfo(audio)
          : null;
      if (info == null) {
        final conv = await _toWav?.call(audio, tmp);
        if (conv == null) {
          throw WhisperException(
            tr(
              'Conversione dell\'audio non riuscita: prova a trascrivere con '
                  'Gemini.',
              'Audio conversion failed: try transcribing with Gemini.',
            ),
          );
        }
        wav = conv;
        info = await readWavInfo(wav);
        if (info == null) {
          throw WhisperException(
            tr(
              'Audio vuoto o non leggibile.',
              'The audio is empty or not readable.',
            ),
          );
        }
      }
      onProgress?.call(
        WhisperProgress(tr('Avvio Nemotron…', 'Starting Nemotron…'), 0),
      );
      final NemotronWorker w;
      try {
        w = await _acquire();
      } on NemotronException catch (e) {
        throw WhisperException(e.message);
      }
      try {
        final segs = await _transcribeWav(
          w,
          wav,
          info,
          Duration.zero,
          info.duration,
          language: language,
          cancel: cancel,
          progress: (f) => onProgress?.call(
            WhisperProgress(
              tr(
                'Trascrizione con Nemotron: ${(f * 100).round()}%',
                'Transcribing with Nemotron: ${(f * 100).round()}%',
              ),
              f,
            ),
          ),
        );
        return [
          for (final s in segs) WhisperSegment(s.start, s.text, end: s.end),
        ];
      } on NemotronException catch (e) {
        throw WhisperException(
          tr(
            'Nemotron non è riuscito a trascrivere: $e',
            'Nemotron could not transcribe: $e',
          ),
        );
      } finally {
        await _release();
      }
    } finally {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    }
  }
}

/// Estrae dall'archivio tar.bz2 [archive] i file [names] (dentro la sua
/// cartella) in [dir]: prima il tar (accanto all'archivio, tolto alla fine),
/// poi i file, senza tenere niente in memoria. Gira in un isolate.
void _extract(String archive, String dir, List<String> names) {
  final tar = '$archive.tar';
  final input = InputFileStream(archive);
  final output = OutputFileStream(tar);
  try {
    BZip2Decoder().decodeStream(input, output);
  } finally {
    input.closeSync();
    output.closeSync();
  }
  final tin = InputFileStream(tar);
  try {
    final entries = TarDecoder().decodeStream(tin);
    for (final e in entries.files) {
      final name = e.name.split('/').last;
      if (!e.isFile || !names.contains(name)) continue;
      final out = OutputFileStream(p.join(dir, '$name.estratto'));
      try {
        e.writeContent(out);
      } finally {
        out.closeSync();
      }
      final target = File(p.join(dir, name));
      if (target.existsSync()) target.deleteSync();
      File(p.join(dir, '$name.estratto')).renameSync(target.path);
    }
  } finally {
    tin.closeSync();
    try {
      File(tar).deleteSync();
    } catch (_) {}
  }
}

/// Nemotron per il testo dal vivo: una sessione sul modello condiviso.
class _NemotronLive implements StreamingLiveEngine {
  _NemotronLive(this._s, this._w, this._session, this._language);
  final NemotronService _s;
  final NemotronWorker _w;
  final int _session;
  final String _language;
  bool _closed = false;

  @override
  String get modelId => kNemotronId;

  @override
  Future<LiveStep> feed(
    int start,
    Float32List samples, {
    bool partial = true,
    bool resume = false,
  }) => _w.feed(_session, start, samples, partial: partial, resume: resume);

  @override
  Future<LiveStep> flush() => _w.flush(_session);

  @override
  Future<List<TranscriptSegment>> transcribeRange(
    File wav,
    Duration start,
    Duration end,
  ) async {
    final info = await readWavInfo(wav);
    if (info == null) return const [];
    final to = end < info.duration ? end : info.duration;
    if (to <= start) return const [];
    return _s._transcribeWav(_w, wav, info, start, to, language: _language);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _w.closeSession(_session);
    } catch (_) {}
    await _s._release();
  }
}

/// Un download seguito da più parti dell'app (card e registratore): ultimo
/// avanzamento, fine (o errore) e annullamento condivisi.
class _SharedDownload {
  _SharedDownload(
    Future<void> Function(void Function(WhisperProgress), CancelToken) run,
  ) {
    done = run((pr) {
      last = pr;
      _events.add(pr);
    }, _cancel).whenComplete(() => _events.close());
    done.ignore();
  }

  final _cancel = CancelToken();
  final _events = StreamController<WhisperProgress>.broadcast();
  late final Future<void> done;
  WhisperProgress? last;

  void follow(CancelToken t) => t.addListener(cancel);
  void cancel() => _cancel.cancel();

  Stream<WhisperProgress> stream() async* {
    final l = last;
    if (l != null) yield l;
    if (!_events.isClosed) {
      yield* _events.stream;
    }
    try {
      await done;
    } on DownloadCancelled {
      throw WhisperException(tr('Download annullato.', 'Download canceled.'));
    }
  }
}
