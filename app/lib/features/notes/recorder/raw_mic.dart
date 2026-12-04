import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Microfono delle registrazioni senza gli effetti audio del driver (solo su
/// Windows). Con «Miglioramenti audio» su «Effetti predefiniti del
/// dispositivo» (Realtek, Dolby) una lezione ascoltata dal telefono arrivava
/// con lunghi tratti di zeri esatti, fino al 91%: niente forma d'onda, niente
/// testo, buchi nel file. Chiedere agli studenti di cambiare un'impostazione di
/// Windows non è una soluzione.
///
/// Il canale nativo (windows/runner/raw_mic.cpp) apre lo stesso microfono del
/// pacchetto `record` con WASAPI e AUDCLNT_STREAMOPTIONS_RAW e consegna PCM 16
/// bit, 16 kHz, mono: quello che il registratore riceve già da `record`.
/// Se il dispositivo dichiara di non supportarlo, se l'avvio non riesce per
/// qualunque motivo o se entro 2 s non arriva nessun pacchetto di audio,
/// [start] restituisce null e il registratore usa `record` come prima: una
/// registrazione non fallisce mai per colpa di questo.
///
/// Vedi docs/registratore.md, «Microfono grezzo su Windows».
abstract class RawMicCapture {
  /// Audio del microfono, o null se non è partito: si usa `record`. Non lancia
  /// mai. Il flusso finisce dopo [stop] o se il sistema chiude il microfono.
  Future<Stream<Uint8List>?> start();

  /// Finisce a flusso fermo, con l'audio rimasto già consegnato.
  Future<void> pause();

  /// Lancia se il microfono non riparte.
  Future<void> resume();

  /// Finisce quando tutto l'audio è stato consegnato e il flusso è chiuso.
  Future<void> stop();

  Future<void> dispose();

  /// Com'è andata, per il registro dell'app: quale percorso, formato, perché.
  String get status;
}

const kRawMicChannelName =
    'io.github.simomagnus.universitynotes/microfono_grezzo';

const _channel = MethodChannel(
  'io.github.simomagnus.universitynotes/microfono_grezzo',
);

/// Per confrontare i due percorsi sullo stesso PC: con `UNINOTES_MIC_NORMALE=1`
/// nell'ambiente si registra con `record`.
const kRawMicOffVariable = 'UNINOTES_MIC_NORMALE';

/// Il microfono grezzo esiste solo su Windows: telefoni e Mac non chiamano mai
/// il canale.
RawMicCapture? rawMicForPlatform({bool? windows}) =>
    (windows ?? Platform.isWindows) ? WindowsRawMic() : null;

String _hex(int? hr) =>
    '0x${((hr ?? 0) & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0')}';

/// Il valore di RawProcessingSupported letto da IMMDevice::OpenPropertyStore:
/// la prova con il microfono vero dice così se la proprietà si legge davvero.
String _rawProperty(Object? value) => switch (value) {
  1 => 'sì',
  0 => 'no',
  -1 => 'assente',
  _ => 'non letta',
};

/// Lo stream RAW è partito ma non consegna audio (ERROR_TIMEOUT, vedi
/// raw_mic_packets.h).
const kRawMicNoAudioHr = -2147023436;

class WindowsRawMic implements RawMicCapture {
  WindowsRawMic({
    // più dell'attesa del primo pacchetto nel nativo (2 s)
    this.startTimeout = const Duration(seconds: 6),
    this.stepTimeout = const Duration(seconds: 3),
    Map<String, String>? environment,
  }) : _environment = environment ?? Platform.environment;

  final Duration startTimeout;

  /// Limite di pausa, ripresa e stop (quest'ultimo per intero, compresa
  /// l'attesa dell'ultimo audio).
  final Duration stepTimeout;
  final Map<String, String> _environment;

  static int _nextSession = 0;

  int _session = 0;
  StreamController<Uint8List>? _ctrl;
  Future<void>? _closing;
  Completer<void>? _ended;

  String _base = 'microfono grezzo non provato';

  /// Come è finita. A parte: «ended» può arrivare prima della risposta a
  /// «start» (vedi raw_mic.h), e quella non deve cancellarne il motivo.
  String _end = '';

  @override
  String get status => '$_base$_end';

  /// Un avvio non riuscito non ha una «fine» da raccontare, in qualunque ordine
  /// arrivino la risposta e «ended».
  void _normal(String why) {
    _base = 'percorso normale (record): $why';
    _end = '';
  }

  @override
  Future<Stream<Uint8List>?> start() async {
    if (_environment[kRawMicOffVariable] == '1') {
      _normal('$kRawMicOffVariable=1');
      return null;
    }
    // ogni registrazione prova il microfono grezzo, anche dopo uno stream che
    // non ha consegnato niente: una partenza lenta (appena riaperto il
    // portatile) non deve lasciare un driver che funziona sul percorso filtrato
    // fino al riavvio dell'app
    final session = _session = ++_nextSession;
    final ctrl = _ctrl = StreamController<Uint8List>();
    try {
      _channel.setMethodCallHandler(_onNative);
      final reply = await _channel
          .invokeMapMethod<String, Object?>('start', {'session': session})
          .timeout(startTimeout);
      final property = _rawProperty(reply?['rawSupported']);
      if (reply?['ok'] == true) {
        final effects = reply?['effects'];
        _base =
            'grezzo (WASAPI RAW): ${reply?['rate']} Hz, '
            '${reply?['channels']} canali, ${reply?['bits']} bit '
            '${reply?['float'] == true ? 'float' : 'interi'}; '
            'RawProcessingSupported $property; effetti attivi sul flusso: '
            '${effects == -1 ? 'Windows non lo dice' : effects}';
        return ctrl.stream;
      }
      final hr = reply?['hr'] as int?;
      final why = hr == kRawMicNoAudioHr
          ? 'lo stream RAW non consegna audio entro 2 s'
          : reply?['rawSupported'] == 0
          ? 'il dispositivo dichiara RawProcessingSupported falso'
          : 'avvio non riuscito';
      _normal('$why (hr ${_hex(hr)}; RawProcessingSupported $property)');
    } catch (e) {
      // canale assente, nessuna risposta in tempo
      _normal('canale non disponibile ($e)');
      try {
        unawaited(
          _channel
              .invokeMethod<void>('stop', {'session': session})
              .catchError((Object _) {}),
        );
      } catch (_) {}
    }
    _forget();
    return null;
  }

  /// Niente più messaggi dal nativo per questa registrazione.
  void _forget() {
    _ctrl = null;
    _session = 0;
    try {
      _channel.setMethodCallHandler(null);
    } catch (_) {}
  }

  Future<Object?> _onNative(MethodCall call) async {
    final args = call.arguments;
    if (args is! Map || args['session'] != _session || _session == 0) {
      return null;
    }
    switch (call.method) {
      case 'pcm':
        final data = args['data'];
        if (data is Uint8List && data.isNotEmpty) _ctrl?.add(data);
      case 'ended':
        _onEnded(args);
    }
    return null;
  }

  void _onEnded(Map<Object?, Object?> args) {
    final hr = args['hr'];
    final reason = hr == kRawMicNoAudioHr
        ? ' per mancanza di audio dallo stream (hr ${_hex(kRawMicNoAudioHr)})'
        : hr is int && hr < 0
        ? ' per errore (hr ${_hex(hr)})'
        : '';
    _end =
        '; fine$reason: '
        'discontinuità ${args['discontinuities'] ?? 0}, '
        'frame persi riempiti di silenzio ${args['gapFrames'] ?? 0}, '
        'frame silenziosi ${args['silentFrames'] ?? 0}, '
        'riavvii del flusso ${args['restarts'] ?? 0}'
        '${rawMicStuckNote(args)}'
        '${rawMicChannelsNote(args)}';
    // chiude dopo l'ultimo audio ricevuto; onDone arriva al registratore
    _closing = _ctrl?.close();
    _forget();
    _ended?.complete();
    _ended = null;
  }

  @override
  Future<void> pause() async {
    if (_ctrl == null) return;
    await _channel
        .invokeMethod<void>('pause', {'session': _session})
        .timeout(stepTimeout);
  }

  @override
  Future<void> resume() async {
    if (_ctrl == null) {
      throw StateError('Il microfono si è fermato.');
    }
    await _channel
        .invokeMethod<void>('resume', {'session': _session})
        .timeout(stepTimeout);
  }

  @override
  Future<void> stop() async {
    final ctrl = _ctrl;
    final ended = ctrl == null ? null : (_ended = Completer<void>());
    final session = _session;
    Future<void> drain() async {
      if (ended != null) {
        await _channel.invokeMethod<void>('stop', {'session': session});
        await ended.future;
      }
      await _closing;
    }

    try {
      // un limite solo per tutto lo stop
      await drain().timeout(stepTimeout);
    } catch (e) {
      // il nativo non risponde: si chiude da qui, il WAV resta quello che è
      debugPrint('Arresto del microfono grezzo: $e');
      if (ctrl != null && _ctrl != null) {
        _end = '; fine senza risposta dal microfono';
        _closing = ctrl.close();
        _forget();
        _ended = null;
        try {
          // l'audio già in coda arriva al registratore subito
          await _closing?.timeout(const Duration(milliseconds: 200));
        } catch (_) {}
      }
    }
    _closing = null;
  }

  @override
  Future<void> dispose() => stop();
}

/// Ingresso bloccato su un valore fisso (tasto del microfono del portatile), già
/// diventato silenzio nel file: StuckInputFilter in raw_mic_convert.h.
String rawMicStuckNote(Map<Object?, Object?> args) {
  final all = args['stuckAllSeconds'];
  final any = args['stuckAnySeconds'];
  if (all is! num) return '';
  final one = any is num ? any - all : 0;
  return ', bloccati ${all.toStringAsFixed(1)} s'
      '${one >= 0.05 ? ' (un canale solo ${one.toStringAsFixed(1)} s)' : ''}';
}

/// I canali del dispositivo, per il registro. Con il microfono grezzo il driver
/// non mette più a posto un canale invertito o muto: qui si vede (correlazione
/// vicina a -1, un canale molto più basso) e si vede se ChannelMixer
/// (raw_mic_convert.h) ha usato un canale solo.
String rawMicChannelsNote(Map<Object?, Object?> args) {
  final rms = args['channelRms'];
  final correlation = args['channelCorrelation'];
  if (rms is! List || correlation is! List || rms.length < 2) {
    final n = args['channels'];
    return n is int && n > 0 ? '; canali: $n, nessuna analisi' : '';
  }
  String list(Iterable<Object?> values) =>
      values.map((v) => v is num ? v.toStringAsFixed(2) : '?').join(' / ');
  final seconds = args['strongestSeconds'];
  final strongest = args['strongestChannel'];
  final mix =
      seconds is num && seconds > 0 && strongest is int && strongest >= 0
      ? 'canale più forte (n. ${strongest + 1}) da solo per '
            '${seconds.toStringAsFixed(1)} s, cambi ${args['channelSwitches']}'
      : 'sempre la media dei canali';
  return '; canali: ${rms.length}, RMS ${list(rms)} dBFS, correlazione col '
      'primo ${list(correlation.skip(1))}, $mix';
}

/// Quanto è arrivato al registratore, da scrivere nel registro alla fine:
/// serve a confrontare il microfono grezzo con quello normale (zeri esatti,
/// livello) senza riascoltare niente.
class PcmLevelStats {
  int _count = 0;
  int _zeros = 0;
  int _peak = 0;
  double _sum = 0;

  void add(Int16List samples) {
    _count += samples.length;
    for (final s in samples) {
      if (s == 0) _zeros++;
      _sum += s * s;
      final a = s < 0 ? -s : s;
      if (a > _peak) _peak = a;
    }
  }

  double get seconds => _count / 16000;
  double get zeroPercent => _count == 0 ? 0 : 100 * _zeros / _count;

  static double _db(double v) =>
      v > 0 ? 20 * math.log(v / 32768) / math.ln10 : -120;

  double get rmsDb => _count == 0 ? -120 : _db(math.sqrt(_sum / _count));
  double get peakDb => _db(_peak.toDouble());

  @override
  String toString() =>
      '${seconds.toStringAsFixed(1)} s, zeri esatti '
      '${zeroPercent.toStringAsFixed(1)}%, RMS '
      '${rmsDb.toStringAsFixed(1)} dBFS, picco '
      '${peakDb.toStringAsFixed(1)} dBFS';
}
