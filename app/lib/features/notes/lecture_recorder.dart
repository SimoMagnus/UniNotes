import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../core/i18n/lang.dart';
import '../../core/services/error_log.dart';
import '../../core/services/whisper_service.dart';
import 'recorder/background_controls.dart';
import 'recorder/live_transcriber.dart';
import 'recorder/live_transcript.dart' show LiveChunk;
import 'recorder/raw_mic.dart';
import 'recorder/recording_meta.dart';
import 'recorder/recording_session.dart';
import 'recorder/system_speech.dart';
import 'recorder/wav.dart';

export 'recorder/background_controls.dart'
    show RecorderCommand, recordingServiceCallback;

class RecorderException implements Exception {
  RecorderException(this.message);
  final String message;
  @override
  String toString() => message;
}

enum RecorderPhase { idle, recording, paused }

/// Registratore delle lezioni, come Memo Vocali: audio PCM 16 kHz mono dal
/// microfono (`record`, flusso PCM su Android, iOS, macOS e Windows; su
/// Windows, dove si può, senza gli effetti del driver: recorder/raw_mic.dart)
/// scritto man mano in un WAV di lavoro (niente audio perso se l'app si
/// chiude), forma d'onda, segnalibri e trascrizione dal vivo (Nemotron su
/// PC e Mac, Whisper con il modello integrato sul telefono; vedi
/// recorder/live_transcriber.dart).
/// Al salvataggio (recorder/recording_save.dart) il WAV diventa un `.m4a`.
///
/// Con l'app in background la registrazione continua: servizio in primo
/// piano con notifica su Android, Live Activity su iOS, icona nell'area di
/// notifica sul PC.
class LectureRecorder extends ChangeNotifier {
  LectureRecorder({
    AudioRecorder Function()? recorder,
    Future<Directory> Function()? workDir,
    this._whisper,
    BackgroundControls Function()? controls,
    this._speech,
    RawMicCapture? Function()? rawMic,
  }) : _factory = recorder ?? AudioRecorder.new,
       _workDir = workDir ?? _defaultWorkDir,
       _controlsFactory = controls ?? BackgroundControls.forPlatform,
       // con un registratore finto (test) il canale vero non si tocca
       _rawMicFactory =
           rawMic ?? (recorder == null ? rawMicForPlatform : _noRawMic);

  static RawMicCapture? _noRawMic() => null;

  final AudioRecorder Function() _factory;
  final RawMicCapture? Function() _rawMicFactory;

  /// Microfono grezzo se questa registrazione lo usa: allora il plugin `record`
  /// non è avviato e non va chiamato per pausa, ripresa e stop.
  RawMicCapture? _raw;

  /// Cosa è arrivato al registratore, per il registro (null se non si annota).
  PcmLevelStats? _micStats;
  String? _micStatus;
  final Future<Directory> Function() _workDir;
  final WhisperService? _whisper;
  final BackgroundControls Function() _controlsFactory;

  /// Riconoscimento vocale del sistema per il testo istantaneo (test): null
  /// (il predefinito) = lo crea il registratore solo se [liveEngineOrder]
  /// lo prevede per questa piattaforma. Su Windows con «Riconoscimento
  /// vocale online» il testo istantaneo del sistema non arrivava.
  final SystemSpeech? _speech;

  // il registratore del sistema si crea al primo uso (nei test non serve)
  AudioRecorder? _rec;
  AudioRecorder get _audio => _rec ??= _factory();
  BackgroundControls? _controls;
  BackgroundControls get _bg =>
      _controls ??= _controlsFactory()..onCommand = _onCommand;

  static Future<Directory> _defaultWorkDir() async => Directory(
    p.join(
      (await getApplicationSupportDirectory()).path,
      'registrazioni_in_corso',
    ),
  );

  /// Cartella del WAV di lavoro e dei suoi dati.
  Future<Directory> workDir() => _workDir();

  RecorderPhase phase = RecorderPhase.idle;

  /// Percorso previsto della registrazione salvata (.m4a).
  String? path;
  String? courseName;
  int? courseId;
  RecordingSession? session;
  WavWriter? _writer;
  StreamSubscription<Uint8List>? _pcm;
  StreamSubscription<RecordState>? _state;
  LevelBinner? _binner;

  /// Trascrizione dal vivo (null a registratore fermo).
  LiveTranscriber? live;

  /// Schermata del registratore aperta (il riquadro sopra le altre
  /// schermate si nasconde).
  bool _screenVisible = false;
  bool get screenVisible => _screenVisible;
  set screenVisible(bool v) {
    if (v == _screenVisible) return;
    _screenVisible = v;
    // Uscendo dal registratore il valore cambia mentre la pagina si chiude,
    // a metà di un fotogramma: lì un rebuild non chiede un fotogramma nuovo
    // e il riquadro comparirebbe solo al tocco successivo. Si avvisa a
    // fotogramma finito, chiedendone subito un altro.
    final binding = _binding;
    if (binding != null &&
        binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      binding
        ..addPostFrameCallback((_) => notifyListeners())
        ..scheduleFrame();
      return;
    }
    notifyListeners();
  }

  static SchedulerBinding? get _binding {
    try {
      return SchedulerBinding.instance;
    } catch (_) {
      return null;
    }
  }

  /// Salvataggio in corso (compressione).
  bool _saving = false;
  bool get saving => _saving;
  set saving(bool v) {
    if (v == _saving) return;
    _saving = v;
    notifyListeners();
  }

  /// Livello d'ingresso 0–1 per l'indicatore.
  double level = 0;

  /// Livelli recenti (uno ogni [sampleEvery]): la forma d'onda che scorre
  /// mentre si registra.
  final List<double> history = [];
  static const sampleEvery = Duration(milliseconds: 100);
  static const maxHistory = 600;

  /// Forma d'onda dell'intera registrazione (0–255 ogni [sampleEvery]).
  /// Con `copy: false` ogni [BytesBuilder.addByte] era un array a sé (~50
  /// byte per livello: 4 ore ≈ 7,5 MB invece di 144 KB, 40 ore 75 MB);
  /// quello che copia scrive in un buffer unico.
  final BytesBuilder _peaks = BytesBuilder();

  final List<Bookmark> bookmarks = [];

  /// Comandi da fuori dell'app che richiedono l'interfaccia (salvare,
  /// eliminare dal widget, aprire il registratore). Pausa e ripresa li
  /// esegue il registratore.
  final _commands = StreamController<RecorderCommand>.broadcast();
  Stream<RecorderCommand> get commands => _commands.stream;

  /// Primo errore di scrittura (es. spazio esaurito).
  String? writeError;

  /// Con l'app in background (schermo spento, altra app) nessuno vede la
  /// forma d'onda: l'interfaccia si aggiorna una volta al secondo.
  static const backgroundEvery = Duration(seconds: 1);
  bool _background = false;
  AppLifecycleListener? _lifecycle;
  Timer? _ticker;

  Duration get elapsed => _writer?.duration ?? Duration.zero;
  bool get active => phase != RecorderPhase.idle;
  bool get paused => phase == RecorderPhase.paused;

  void _listenLifecycle() {
    if (_lifecycle != null) return;
    try {
      _lifecycle = AppLifecycleListener(
        onStateChange: (st) {
          _background = st != AppLifecycleState.resumed;
          if (active) _startTicker();
        },
      );
    } catch (_) {
      // nessun binding (test)
    }
  }

  /// Orologio dell'interfaccia (l'audio arriva a pezzi irregolari).
  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(
      _background ? backgroundEvery : sampleEvery,
      (_) => notifyListeners(),
    );
  }

  /// Formato del file finale.
  Future<String> extension([Object? _]) async => '.m4a';

  /// Avvia la registrazione. [outputPath] è dove verrà salvata (cartella
  /// Registrazioni del corso, nome della lezione): fino al salvataggio
  /// l'audio sta nel WAV di lavoro.
  Future<void> start(
    String outputPath, {
    required String course,
    int? courseId,
    String? language,
    List<String> vocabulary = const [],
  }) async {
    // doppio tocco su «Registra» (schermata, riquadro, widget): una sola
    // registrazione, l'altra chiamata riceve l'errore
    if (active || saving || _startingNow) {
      throw RecorderException(
        tr(
          'Una registrazione è già in corso.',
          'A recording is already in progress.',
        ),
      );
    }
    _startingNow = true;
    try {
      await _start(
        outputPath,
        course: course,
        courseId: courseId,
        language: language,
        vocabulary: vocabulary,
      );
    } on RecorderException {
      rethrow;
    } catch (e) {
      // disco pieno o cartella non scrivibile, canale del sistema assente…
      throw RecorderException(
        tr(
          'Impossibile avviare la registrazione: $e',
          'Could not start the recording: $e',
        ),
      );
    } finally {
      _startingNow = false;
    }
  }

  bool _startingNow = false;

  static const _micConfig = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: 16000,
    numChannels: 1,
    noiseSuppress: true,
    // iOS: la registrazione continua in background (UIBackgroundModes
    // audio) e si mette in pausa durante le telefonate
    iosConfig: IosRecordConfig(
      categoryOptions: [
        IosAudioCategoryOption.defaultToSpeaker,
        IosAudioCategoryOption.allowBluetooth,
        IosAudioCategoryOption.allowBluetoothA2DP,
      ],
    ),
  );

  Future<void> _start(
    String outputPath, {
    required String course,
    int? courseId,
    String? language,
    List<String> vocabulary = const [],
  }) async {
    final AudioRecorder audio;
    try {
      audio = _audio;
      if (!await audio.hasPermission()) {
        throw RecorderException(
          tr(
            'Permesso del microfono negato: abilitalo nelle impostazioni del '
                'sistema (App → UniNotes → Autorizzazioni).',
            'Microphone permission denied: enable it in the system '
                'settings (Apps → UniNotes → Permissions).',
          ),
        );
      }
    } on RecorderException {
      rethrow;
    } catch (e) {
      throw RecorderException(
        tr('Microfono non disponibile: $e', 'Microphone unavailable: $e'),
      );
    }
    final dir = await _workDir();
    await dir.create(recursive: true);
    final now = DateTime.now();
    final wavFile = File(
      p.join(dir.path, 'registrazione_${now.millisecondsSinceEpoch}.wav'),
    );
    final s = RecordingSession(
      wav: wavFile,
      targetDir: p.dirname(outputPath),
      baseName: p.basenameWithoutExtension(outputPath),
      course: course,
      courseId: courseId,
      started: now,
    );
    final writer = await WavWriter.create(
      wavFile,
      sampleRate: 16000,
      channels: 1,
    );
    try {
      await s.save();
    } catch (e) {
      // disco pieno: niente registrazione (non si saprebbe recuperarla)
      await writer.close();
      await s.delete();
      throw RecorderException(
        tr(
          'Impossibile avviare la registrazione: $e',
          'Could not start the recording: $e',
        ),
      );
    }

    final String? bgError;
    try {
      bgError = await _bg.start(
        course: course,
        elapsed: Duration.zero,
        paused: false,
      );
    } catch (e) {
      await writer.close();
      await s.delete();
      throw RecorderException(
        tr(
          'Impossibile avviare la registrazione: $e',
          'Could not start the recording: $e',
        ),
      );
    }
    if (bgError != null) {
      await writer.close();
      await s.delete();
      throw RecorderException(bgError);
    }
    _raw = null;
    _micStats = null;
    _micStatus = null;
    _micLost = false;
    _reopenFailures = 0;
    final Stream<Uint8List> stream;
    final raw = await _openRawMic();
    if (raw != null) {
      _raw = raw.$1;
      stream = raw.$2;
    } else {
      try {
        await audio.setOnConfigChanged((c) {
          // formato scelto dal sistema (prima dei dati); 0 Hz o nessun canale
          // (microfono scollegato mentre parte) non sono un formato
          if (c.sampleRate <= 0 || c.numChannels <= 0) return;
          writer.setFormat(c.sampleRate, c.numChannels);
          s
            ..sampleRate = c.sampleRate
            ..channels = c.numChannels;
          _binner = LevelBinner(
            sampleRate: c.sampleRate,
            channels: c.numChannels,
          );
          live?.setFormat(c.sampleRate, c.numChannels);
          unawaited(s.save().catchError((Object _) {}));
        });
        _recordStarts++;
        stream = await _startStreamApple(audio);
      } catch (e) {
        // microfono occupato da un'altra app o assente
        try {
          await _bg.stop();
        } catch (_) {}
        await writer.close();
        await s.delete();
        throw RecorderException(
          tr(
            'Impossibile avviare la registrazione: $e',
            'Could not start the recording: $e',
          ),
        );
      }
    }
    _writer = writer;
    session = s;
    path = outputPath;
    courseName = course;
    this.courseId = courseId;
    phase = RecorderPhase.recording;
    writeError = null;
    history.clear();
    bookmarks.clear();
    _peaks.clear();
    level = 0;
    _binner = LevelBinner(
      sampleRate: writer.sampleRate,
      channels: writer.channels,
    );
    _pcm = stream.listen(
      _onPcm,
      onError: (Object e) {
        debugPrint('Flusso del microfono: $e');
      },
      // il sistema ha chiuso il microfono (preso da un'altra app, dispositivo
      // scollegato): la registrazione va in pausa con il motivo, invece di
      // sembrare in corso senza audio
      onDone: _onStreamDone,
    );
    _watchFirstAudio();
    _watchStall();
    // col microfono grezzo pausa e ripresa le decide solo il registratore
    if (_raw == null) {
      _state = audio.onStateChanged().listen(_onState, onError: (_) {});
    }
    // riconoscitore del sistema solo se la scelta per piattaforma lo
    // prevede (liveEngineOrder: telefono e Mac con macOS 26)
    final phone = _whisper?.isPhone ?? (Platform.isAndroid || Platform.isIOS);
    final apple =
        !phone &&
        macAppleSpeech(
          macOS: Platform.isMacOS,
          osVersion: Platform.operatingSystemVersion,
        );
    final lt = LiveTranscriber(
      _whisper,
      speech:
          _speech ??
          (liveEngineOrder(
                phone: phone,
                appleSpeech: apple,
              ).contains(LiveEngine.system)
              ? SystemSpeech()
              : null),
      locale: speechLocaleFor(language),
      vocabulary: vocabulary,
      appleSpeech: apple,
    )..onSegments = _saveSessionSoon;
    live = lt;
    unawaited(
      lt
          .begin(
            wavFile,
            sampleRate: writer.sampleRate,
            channels: writer.channels,
          )
          .catchError((Object e) {
            // il testo dal vivo non parte: la registrazione continua
            debugPrint('Trascrizione dal vivo: $e');
          }),
    );
    _listenLifecycle();
    _startTicker();
    notifyListeners();
  }

  /// Avvio del flusso del microfono con `record`. Su iPhone e Mac, se non
  /// parte, un secondo tentativo dopo una breve attesa; se non parte neanche
  /// quello, l'errore porta lo stato dell'audio letto dal sistema (sessione,
  /// percorso, permesso, formato del microfono). 06/12/2026: «Format
  /// conversion is not possible» del plugin su iPhone 6s con iOS 15, a ogni
  /// tentativo, senza sapere quale formato desse il microfono.
  Future<Stream<Uint8List>> _startStreamApple(AudioRecorder audio) async {
    _firstStartError = null;
    if (Platform.isIOS) await _prepareIosSession(audio);
    try {
      return await audio.startStream(_micConfig);
    } catch (e) {
      if (!(Platform.isIOS || Platform.isMacOS)) rethrow;
      _firstStartError = e;
      debugPrint('Microfono, primo avvio: $e');
    }
    await Future<void>.delayed(const Duration(milliseconds: 600));
    try {
      return await audio.startStream(_micConfig);
    } catch (e) {
      final info = await (_speech ?? SystemSpeech()).audioInfo();
      unawaited(
        ErrorLog.record(
          e,
          null,
          context: "Microfono (${info ?? "stato dell'audio non letto"})",
        ),
      );
      throw _MicStartError(info == null ? '$e' : '$e [$info]');
    }
  }

  /// Errore del primo tentativo di [_startStreamApple] (per la diagnosi se
  /// poi l'audio non arriva).
  Object? _firstStartError;

  /// iPhone: sessione audio pronta per registrare prima che il plugin crei il
  /// suo AVAudioEngine. Ipotesi (06/12/2026, iPhone 6s con iOS 15, da
  /// confermare): il motore creato con la sessione ancora per la sola
  /// riproduzione vede il microfono senza formato (0 Hz, nessun canale) e il
  /// convertitore non si crea («Format conversion is not possible»). Stesse
  /// opzioni di [_micConfig]; un errore qui non ferma l'avvio.
  ///
  /// Prima il lato nativo (canale speech, «prepareRecording»): anche 16 kHz e
  /// mono, cioè quello che il plugin chiede subito dopo, così l'hardware
  /// cambia configurazione prima che il motore parta e non un secondo dopo
  /// (06/12/2026: a volte la registrazione si fermava dopo circa un secondo).
  /// Poi un attimo perché il cambio si assesti.
  Future<void> _prepareIosSession(AudioRecorder audio) async {
    final native = await (_speech ?? SystemSpeech()).prepareRecording();
    if (native == null) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return;
    }
    debugPrint('Sessione audio (nativa): $native');
    try {
      final ios = audio.ios;
      if (ios == null) return;
      await ios.setAudioSessionCategory(
        options: const [
          IosAudioCategoryOptions.defaultToSpeaker,
          IosAudioCategoryOptions.allowBluetooth,
          IosAudioCategoryOptions.allowBluetoothA2DP,
        ],
      );
      await ios.setAudioSessionActive(true);
    } catch (e) {
      debugPrint('Sessione audio: $e');
    }
  }

  /// iPhone e Mac: se dal microfono non arriva audio entro qualche secondo
  /// dall'avvio, lo si dice con lo stato dell'audio letto dal sistema
  /// (06/12/2026: build 153 su iPhone 6s, registrazione ferma a 00:00:00 e
  /// onda piatta, senza errori). La registrazione resta aperta.
  void _watchFirstAudio() {
    if (!(Platform.isIOS || Platform.isMacOS) || _raw != null) return;
    _firstAudioWatch?.cancel();
    _stallWatch?.cancel();
    _firstAudioWatch = Timer(const Duration(seconds: 4), () async {
      final w = _writer;
      if (w == null || !active || w.duration > Duration.zero) return;
      final info = await (_speech ?? SystemSpeech()).audioInfo();
      final first = _firstStartError;
      final detail = [
        ?info,
        if (first != null) '${tr('primo avvio', 'first start')}: $first',
      ].join('; ');
      unawaited(
        ErrorLog.record(
          'Nessun audio dal microfono',
          null,
          context: 'Microfono ($detail)',
        ),
      );
      if (_writer != w || w.duration > Duration.zero) return;
      writeError ??= tr(
        'Dal microfono non arriva audio. Dettagli: $detail',
        'No audio is coming from the microphone. Details: $detail',
      );
      notifyListeners();
    });
  }

  Timer? _firstAudioWatch;

  /// Ultimo audio arrivato dal microfono (iPhone e Mac, controllo dei blocchi).
  DateTime? _lastPcmAt;

  /// Riavvii automatici del microfono in questa registrazione.
  int _autoRestarts = 0;
  Timer? _stallWatch;

  /// iPhone e Mac: se durante la registrazione l'audio smette di arrivare per
  /// più di 2,5 s (il motore audio di iOS si ferma a un cambio di
  /// configurazione e il plugin non lo riavvia: 06/12/2026, iPhone 6s, a
  /// volte dopo circa un secondo), il microfono si riapre da solo nello
  /// stesso file, come «Riprendi» dopo un microfono perso; il buco resta di
  /// qualche secondo. Dopo 5 riavvii la registrazione va in pausa con il
  /// motivo. Ogni riavvio finisce nel registro con lo stato dell'audio.
  void _watchStall() {
    _stallWatch?.cancel();
    _autoRestarts = 0;
    _lastPcmAt = null;
    if (!(Platform.isIOS || Platform.isMacOS) || _raw != null) return;
    _stallWatch = Timer.periodic(const Duration(seconds: 1), (_) async {
      final last = _lastPcmAt;
      if (last == null ||
          _stopping ||
          phase != RecorderPhase.recording ||
          _reopening != null ||
          writeError != null ||
          DateTime.now().difference(last) <
              const Duration(milliseconds: 2500)) {
        return;
      }
      _lastPcmAt = null;
      _autoRestarts++;
      final info = await (_speech ?? SystemSpeech()).audioInfo();
      unawaited(
        ErrorLog.record(
          'Microfono fermo durante la registrazione',
          null,
          context: 'Riavvio $_autoRestarts (${info ?? '-'})',
        ),
      );
      if (_stopping || phase != RecorderPhase.recording) return;
      if (_autoRestarts > 5) {
        writeError ??= tr(
          'Il microfono continua a fermarsi: registrazione in pausa. '
              'Dettagli: ${info ?? '-'}',
          'The microphone keeps stopping: recording paused. '
              'Details: ${info ?? '-'}',
        );
        phase = RecorderPhase.paused;
        level = 0;
        live?.pause();
        unawaited(_afterPauseChange());
        notifyListeners();
        return;
      }
      unawaited(_reopenMic());
    });
  }

  /// Microfono grezzo e il suo flusso, se parte; null = si usa `record`.
  /// Qualunque cosa vada storta qui, la registrazione parte lo stesso.
  Future<(RawMicCapture, Stream<Uint8List>)?> _openRawMic() async {
    final RawMicCapture? mic;
    try {
      mic = _rawMicFactory();
    } catch (e) {
      debugPrint('Microfono grezzo: $e');
      return null;
    }
    if (mic == null) return null;
    Stream<Uint8List>? stream;
    try {
      stream = await mic.start();
    } catch (e) {
      debugPrint('Microfono grezzo: $e');
    }
    _micStats ??= PcmLevelStats();
    _micStatus = mic.status;
    unawaited(ErrorLog.record(mic.status, null, context: 'Microfono'));
    return stream == null ? null : (mic, stream);
  }

  /// Riga nel registro a fine registrazione: quale percorso e cosa è arrivato.
  void _logMicEnd() {
    final stats = _micStats;
    if (stats == null) return;
    final status = _raw?.status ?? _micStatus;
    unawaited(
      ErrorLog.record('$status. Arrivato: $stats', null, context: 'Microfono'),
    );
    _micStats = null;
    _micStatus = null;
  }

  void _onPcm(Uint8List data) {
    final w = _writer;
    if (w == null || (phase != RecorderPhase.recording && !_resuming)) return;
    if (data.isNotEmpty) _lastPcmAt = DateTime.now();
    w.add(data);
    live?.onPcm(data);
    if (w.error != null && writeError == null) {
      writeError = tr(
        'Scrittura dell\'audio non riuscita: ${w.error}',
        'Could not write the audio: ${w.error}',
      );
      unawaited(pause());
    }
    final samples = pcm16(data);
    _micStats?.add(samples);
    final levels = _binner?.add(samples) ?? const <double>[];
    for (final l in levels) {
      level = l;
      _peaks.addByte((l * 255).round());
      if (!_background) {
        history.add(l);
        if (history.length > maxHistory) history.removeAt(0);
      }
    }
    live?.onAudio(w.duration);
  }

  /// Pausa decisa dal sistema (es. telefonata su iOS).
  void _onState(RecordState st) {
    if (st == RecordState.pause && phase == RecorderPhase.recording) {
      phase = RecorderPhase.paused;
      level = 0;
      live?.pause();
      unawaited(_afterPauseChange());
      notifyListeners();
    }
  }

  /// Flusso del microfono finito mentre si registra (non per [stop]).
  void _onStreamDone() {
    _pcm = null;
    if (_stopping || !active) return;
    final raw = _raw;
    if (raw != null) {
      // col microfono grezzo si può continuare nello stesso file: [resume].
      // Non dopo un errore di scrittura (disco pieno, 4 GB)
      if (writeError == null) _micLost = true;
      unawaited(ErrorLog.record(raw.status, null, context: 'Microfono'));
    }
    writeError ??= tr(
      'Il microfono si è fermato (forse lo usa un\'altra app o è stato '
          'scollegato).',
      'The microphone stopped (maybe another app is using it or it was '
          'unplugged).',
    );
    if (phase == RecorderPhase.recording) {
      phase = RecorderPhase.paused;
      level = 0;
      live?.pause();
      unawaited(_afterPauseChange());
    }
    notifyListeners();
  }

  /// Intestazione del WAV, dati della sessione e notifica dopo una pausa:
  /// mai un errore (con il disco pieno la pausa arriva proprio da lì).
  Future<void> _afterPauseChange() async {
    try {
      await _writer?.updateHeader();
      await session?.save();
      await _bg.update(elapsed: elapsed, paused: paused);
    } catch (e) {
      debugPrint('Pausa: dati non aggiornati: $e');
    }
  }

  /// Col microfono grezzo, ripresa chiesta ma risposta non ancora arrivata: su
  /// Windows il primo audio può precederla (raw_mic.h) e non va perso.
  bool _resuming = false;

  Future<void> pause() async {
    // fermando, `_raw` torna null mentre la fase resta attiva fino alla fine:
    // la chiamata finirebbe su un plugin mai avviato (icona, riquadro)
    if (_stopping) return;
    if (phase != RecorderPhase.recording) return;
    try {
      await (_raw?.pause() ?? _audio.pause());
    } catch (e) {
      debugPrint('Pausa non riuscita: $e');
    }
    phase = RecorderPhase.paused;
    level = 0;
    live?.pause();
    notifyListeners();
    await _afterPauseChange();
  }

  Future<void> resume() async {
    if (_stopping) return;
    if (phase != RecorderPhase.paused) return;
    if (_micLost) return _reopenMic();
    if (writeError != null) return;
    // iPhone: «Riprendi» riapre il microfono da capo invece di riavviare il
    // motore audio del plugin, che riparte con il formato letto all'avvio:
    // dopo una telefonata o un cambio di cuffie/Bluetooth il formato può
    // essere cambiato e iOS chiude l'app con un'eccezione che non si può
    // intercettare. La riapertura continua nello stesso file.
    if (Platform.isIOS && _raw == null) return _reopenMic();
    _resuming = _raw != null;
    try {
      await (_raw?.resume() ?? _audio.resume());
    } catch (e) {
      // dopo una telefonata (iOS) o con il microfono preso da un'altra app
      // il sistema può non ripartire: resta in pausa, l'audio fin qui è
      // salvo e si può salvare (col microfono grezzo anche riprovare)
      debugPrint('Ripresa non riuscita: $e');
      writeError = tr(
        'La registrazione non è ripartita (microfono non disponibile).',
        'The recording did not restart (microphone unavailable).',
      );
      _micLost = _raw != null;
      notifyListeners();
      return;
    } finally {
      _resuming = false;
    }
    if (_stopping || phase != RecorderPhase.paused) return;
    if (writeError != null) {
      // scrittura non riuscita o microfono perso proprio adesso: il pulsante
      // resta su «Riprendi», e il microfono appena riacceso si spegne di nuovo
      try {
        await (_raw?.pause() ?? _audio.pause());
      } catch (e) {
        debugPrint('Pausa non riuscita: $e');
      }
      return;
    }
    _continueRecording();
  }

  void _continueRecording() {
    phase = RecorderPhase.recording;
    if (_lastPcmAt != null) _lastPcmAt = DateTime.now();
    live?.resume();
    notifyListeners();
    unawaited(
      _bg.update(elapsed: elapsed, paused: false).catchError((Object _) {}),
    );
  }

  /// Microfono grezzo finito a metà (scollegato, riapertura del portatile, stream
  /// che non consegna più): «Riprendi» è possibile. Il messaggio resta in
  /// [writeError] finché non riparte.
  bool _micLost = false;
  bool get micLost => _micLost;

  /// «Riprendi» dopo aver perso il microfono: la cattura nuova sta partendo (può
  /// volerci qualche secondo, l'interfaccia lo mostra).
  bool get reopening => _reopening != null;
  Future<void>? _reopening;

  /// Tentativi di «Riprendi» non riusciti: un altro tentativo fallito si deve
  /// vedere, anche se il motivo è lo stesso.
  int get reopenFailures => _reopenFailures;
  int _reopenFailures = 0;

  /// Registrazione a cui appartiene una ripresa: cambia con [stop] e [dispose],
  /// e quello che la ripresa ottiene dopo si chiude invece di usarlo.
  int _takeId = 0;

  /// Avvii di `record`: una risposta in ritardo ferma il plugin solo se dopo non
  /// è partito altro.
  int _recordStarts = 0;

  /// Limite di `record` nella ripresa: il plugin può non rispondere mai.
  @visibleForTesting
  Duration reopenRecordLimit = const Duration(seconds: 8);

  /// Quanto «Salva» e l'uscita aspettano una ripresa: più di quello che può
  /// durare la parte col microfono grezzo (3,2 s per chiudere il vecchio, 6 s per
  /// aprire il nuovo).
  @visibleForTesting
  Duration stopWaitsForReopen = const Duration(seconds: 10);

  Future<void> _reopenMic() {
    final running = _reopening;
    if (running != null) return running;
    final take = _takeId;
    late final Future<void> reopening;
    reopening = _reopenNow(take).whenComplete(() {
      if (!identical(_reopening, reopening)) return;
      _reopening = null;
      if (take == _takeId) notifyListeners();
    });
    _reopening = reopening;
    notifyListeners();
    return reopening;
  }

  /// Una cattura nuova, grezza o con `record`, che continua nello stesso WAV:
  /// il tempo del file è l'audio scritto, quindi è come dopo una pausa.
  Future<void> _reopenNow(int take) async {
    try {
      await _pcm?.cancel();
    } catch (_) {}
    _pcm = null;
    try {
      await _raw?.stop();
    } catch (e) {
      debugPrint('Arresto del microfono: $e');
    }
    if (take != _takeId) return;
    final raw = await _openRawMic();
    if (take != _takeId) {
      // fermata la registrazione intanto: il microfono non resta preso
      if (raw != null) {
        raw.$2.listen(null);
        try {
          await raw.$1.stop();
        } catch (e) {
          debugPrint('Arresto del microfono: $e');
        }
      }
      return;
    }
    final Stream<Uint8List> stream;
    if (raw != null) {
      _raw = raw.$1;
      stream = raw.$2;
    } else {
      final Stream<Uint8List>? fromRecord = await _startRecordAgain(take);
      if (take != _takeId) return;
      if (fromRecord == null) {
        _reopenFailures++;
        writeError = tr(
          'La registrazione non è ripartita (microfono non disponibile, '
              'tentativo $_reopenFailures).',
          'The recording did not restart (microphone unavailable, '
              'attempt $_reopenFailures).',
        );
        notifyListeners();
        return;
      }
      stream = fromRecord;
      _raw = null;
      unawaited(_state?.cancel());
      _state = _audio.onStateChanged().listen(_onState, onError: (_) {});
    }
    _pcm = stream.listen(
      _onPcm,
      onError: (Object e) {
        debugPrint('Flusso del microfono: $e');
      },
      onDone: _onStreamDone,
    );
    // riavvio automatico (iPhone e Mac): si riparte a contare da adesso
    _lastPcmAt = DateTime.now();
    if (phase != RecorderPhase.paused) return;
    _micLost = false;
    writeError = null;
    _continueRecording();
  }

  /// `record` per la ripresa, con un limite. Una risposta che arriva tardi (dopo
  /// il limite o dopo lo stop) non tiene il microfono: si ferma il plugin.
  Future<Stream<Uint8List>?> _startRecordAgain(int take) async {
    final mine = ++_recordStarts;
    Future<void> release() async {
      if (mine != _recordStarts) return;
      try {
        await _audio.stop();
      } catch (e) {
        debugPrint('Arresto del microfono: $e');
      }
    }

    // iPhone: sessione pronta anche per la ripresa (vedi [_prepareIosSession])
    if (Platform.isIOS) await _prepareIosSession(_audio);
    if (take != _takeId) return null;
    final Future<Stream<Uint8List>> pending;
    try {
      pending = _audio.startStream(_micConfig);
    } catch (e) {
      debugPrint('Ripresa non riuscita: $e');
      return null;
    }
    try {
      final stream = await pending.timeout(reopenRecordLimit);
      if (take == _takeId) return stream;
      await release();
    } on TimeoutException catch (e) {
      debugPrint('Ripresa non riuscita: $e');
      // se risponde più avanti, il microfono non resta preso
      unawaited(pending.then<void>((_) => release(), onError: (Object _) {}));
    } catch (e) {
      debugPrint('Ripresa non riuscita: $e');
    }
    return null;
  }

  Future<void> togglePause() => paused ? resume() : pause();

  /// «Segna»: segnalibro all'istante attuale (nota facoltativa).
  Bookmark addBookmark([String note = '']) {
    final b = Bookmark(elapsed, note.trim());
    bookmarks.add(b);
    _syncBookmarks();
    notifyListeners();
    return b;
  }

  void setBookmarkNote(Bookmark b, String note) {
    final i = bookmarks.indexOf(b);
    if (i < 0) return;
    bookmarks[i] = b.withNote(note);
    _syncBookmarks();
    notifyListeners();
  }

  void removeBookmark(Bookmark b) {
    if (!bookmarks.remove(b)) return;
    _syncBookmarks();
    notifyListeners();
  }

  void _syncBookmarks() {
    final s = session;
    if (s != null) {
      s.bookmarks
        ..clear()
        ..addAll(bookmarks);
    }
    _saveSessionSoon();
  }

  Timer? _sessionSave;
  void _saveSessionSoon() {
    _sessionSave?.cancel();
    _sessionSave = Timer(const Duration(seconds: 2), () {
      final s = session;
      if (s == null) return;
      s.segments = [...?live?.segments];
      unawaited(s.save().catchError((_) {}));
    });
  }

  void _onCommand(RecorderCommand c) {
    switch (c) {
      case RecorderCommand.pause:
        unawaited(pause());
      case RecorderCommand.resume:
        unawaited(resume());
      case RecorderCommand.toggle:
        unawaited(togglePause());
      case RecorderCommand.save ||
          RecorderCommand.open ||
          RecorderCommand.discard:
        _commands.add(c);
    }
  }

  /// Avvio chiesto dal widget «Registra lezione» (rotta `registra:avvia`):
  /// lo esegue la schermata del registratore appena è pronta, con lo stesso
  /// percorso del pulsante «Registra» (vedi RecorderScreen).
  bool _quickStart = false;

  /// C'è un avvio dal widget in attesa.
  bool get quickStartPending => _quickStart;

  /// Chiede l'avvio dal widget (niente se si registra già).
  void requestQuickStart() {
    if (active || saving) return;
    _quickStart = true;
    notifyListeners();
  }

  /// Prende la richiesta d'avvio dal widget, una sola volta.
  bool takeQuickStart() {
    final q = _quickStart;
    _quickStart = false;
    return q;
  }

  /// Comando dall'icona nell'area di notifica del PC.
  void command(RecorderCommand c) => _onCommand(c);

  /// Ferma la registrazione e restituisce l'audio da salvare (WAV di lavoro
  /// con intestazione aggiornata, segnalibri, trascrizione).
  ///
  /// Due chiamate insieme (doppio tocco su «Salva», comando dalla notifica)
  /// ricevono la stessa registrazione: una sola si salva. Un errore di
  /// scrittura qui (disco pieno) non blocca il registratore: il WAV di
  /// lavoro resta e la registrazione si salva lo stesso.
  Future<RecordingTake?> stop() {
    final running = _stoppingFuture;
    if (running != null) return running;
    if (!active) return Future.value(null);
    final f = _stoppingFuture = _stop();
    return f.whenComplete(() => _stoppingFuture = null);
  }

  Future<RecordingTake?>? _stoppingFuture;
  bool _stopping = false;

  Future<RecordingTake?> _stop() async {
    final w = _writer;
    final s = session;
    if (w == null || s == null) return null;
    _stopping = true;
    // una ripresa in corso non usa più quello che ottiene: lo chiude da sé
    _takeId++;
    try {
      // con un limite: «Salva» e l'uscita non restano appesi a un plugin che non
      // risponde. Quello che arriva dopo si chiude comunque
      try {
        await _reopening?.timeout(stopWaitsForReopen);
      } catch (e) {
        debugPrint('Ripresa ancora in corso allo stop: $e');
      }
      _reopening = null;
      return await _stopTake(w, s);
    } finally {
      _stopping = false;
    }
  }

  Future<RecordingTake?> _stopTake(WavWriter w, RecordingSession s) async {
    try {
      // col microfono grezzo finisce a audio rimasto già nel WAV di lavoro
      await (_raw?.stop() ?? _audio.stop());
    } catch (e) {
      debugPrint('Arresto del microfono: $e');
    }
    _logMicEnd();
    _raw = null;
    _micLost = false;
    _reopenFailures = 0;
    try {
      await _pcm?.cancel();
    } catch (_) {}
    _pcm = null;
    try {
      await _state?.cancel();
    } catch (_) {}
    _state = null;
    _ticker?.cancel();
    _firstAudioWatch?.cancel();
    _stallWatch?.cancel();
    _ticker = null;
    _sessionSave?.cancel();
    await w.close();
    final lt = live;
    final duration = w.duration;
    // ultimo testo dal vivo: il riconoscitore del sistema aspetta al massimo
    // 2 s, Nemotron al massimo 10 s e solo se il PC sta al passo (altrimenti
    // niente attesa: il tratto finale si recupera dopo il salvataggio)
    try {
      await lt?.flush();
    } catch (_) {}
    var pending = const <LiveChunk>[];
    try {
      pending = lt?.finish(duration) ?? const [];
    } catch (e) {
      debugPrint('Fine della trascrizione dal vivo: $e');
    }
    s.bookmarks
      ..clear()
      ..addAll(bookmarks);
    s.segments = [...?lt?.segments];
    try {
      await s.save();
    } catch (e) {
      // disco pieno: i dati restano in memoria e vanno nel salvataggio
      debugPrint('Dati della registrazione non scritti: $e');
    }
    try {
      await _bg.stop();
    } catch (e) {
      debugPrint('Notifica della registrazione: $e');
    }
    final take = RecordingTake(
      session: s,
      duration: duration,
      peaks: _peaks.takeBytes(),
      live: lt,
      pending: pending,
    );
    _writer = null;
    session = null;
    live = null;
    phase = RecorderPhase.idle;
    level = 0;
    history.clear();
    bookmarks.clear();
    path = null;
    courseName = null;
    courseId = null;
    notifyListeners();
    return take;
  }

  /// Registrazioni rimaste da una chiusura improvvisa dell'app.
  Future<List<RecordingSession>> orphans() async =>
      RecordingSession.orphans(await _workDir(), except: session?.wav.path);

  @override
  void dispose() {
    _takeId++;
    _ticker?.cancel();
    _firstAudioWatch?.cancel();
    _stallWatch?.cancel();
    _sessionSave?.cancel();
    _pcm?.cancel();
    _state?.cancel();
    _lifecycle?.dispose();
    unawaited(_commands.close());
    unawaited(_raw?.dispose());
    unawaited(_rec?.dispose());
    super.dispose();
  }
}

/// Avvio del microfono non riuscito, con lo stato dell'audio (iPhone e Mac).
class _MicStartError implements Exception {
  _MicStartError(this.text);
  final String text;
  @override
  String toString() => text;
}
