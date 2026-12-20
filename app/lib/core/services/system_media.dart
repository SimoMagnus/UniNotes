import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../i18n/lang.dart';
import 'now_playing.dart';

/// Stato mandato ai comandi multimediali del sistema.
@immutable
class SystemMediaState {
  const SystemMediaState({
    required this.title,
    required this.subtitle,
    required this.duration,
    required this.position,
    required this.playing,
    required this.rate,
  });

  final String title;

  /// Corso della lezione (al posto dell'artista).
  final String subtitle;
  final Duration duration;
  final Duration position;
  final bool playing;
  final double rate;

  Map<String, Object?> toMap() => {
    'title': title,
    'subtitle': subtitle,
    'durationMs': duration.inMilliseconds,
    'positionMs': position.inMilliseconds,
    'playing': playing,
    'rate': rate,
    // scritte dei pulsanti (lettori di schermo, suggerimenti del PC) nella
    // lingua scelta nell'app
    'labels': SystemMediaControls.labels(),
  };
}

/// Comando arrivato dai controlli del sistema.
sealed class SystemMediaCommand {
  const SystemMediaCommand();

  /// Dal messaggio del canale (`action`, `seconds`, `positionMs`); null se
  /// non è un comando conosciuto.
  static SystemMediaCommand? parse(Object? args) {
    if (args is! Map) return null;
    final action = args['action'];
    switch (action) {
      case 'play':
        return const MediaPlay();
      case 'pause':
        return const MediaPause();
      case 'toggle':
        return const MediaToggle();
      case 'close':
        return const MediaClose();
      case 'seekBy':
        final s = args['seconds'];
        return s is num ? MediaSeekBy(s.toInt()) : null;
      case 'seekTo':
        final ms = args['positionMs'];
        return ms is num
            ? MediaSeekTo(Duration(milliseconds: ms.toInt()))
            : null;
    }
    return null;
  }
}

class MediaPlay extends SystemMediaCommand {
  const MediaPlay();
}

class MediaPause extends SystemMediaCommand {
  const MediaPause();
}

class MediaToggle extends SystemMediaCommand {
  const MediaToggle();
}

/// Notifica tolta dall'utente (Android): pausa e niente controlli finché
/// non riparte.
class MediaClose extends SystemMediaCommand {
  const MediaClose();
}

class MediaSeekBy extends SystemMediaCommand {
  const MediaSeekBy(this.seconds);
  final int seconds;
}

class MediaSeekTo extends SystemMediaCommand {
  const MediaSeekTo(this.position);
  final Duration position;
}

/// Lato del sistema dei comandi multimediali.
abstract class SystemMediaBackend {
  set onCommand(void Function(SystemMediaCommand c)? f);

  /// Mostra o aggiorna i controlli.
  Future<void> update(SystemMediaState state);

  /// Toglie i controlli.
  Future<void> clear();
}

/// Nessun controllo (test, Linux).
class NoSystemMedia implements SystemMediaBackend {
  const NoSystemMedia();
  @override
  set onCommand(void Function(SystemMediaCommand c)? f) {}
  @override
  Future<void> update(SystemMediaState state) async {}
  @override
  Future<void> clear() async {}
}

/// Canale verso il codice nativo:
/// - **Android**: notifica multimediale (stile di Spotify e YouTube, sessione
///   multimediale del sistema) con −30, −15, play/pausa, +15, +30 e la barra
///   della posizione, dal servizio «riproduzione» in primo piano
///   (PlaybackControls.kt);
/// - **iPhone** e **Mac**: «In riproduzione» della schermata di blocco, del
///   Centro di Controllo e della barra dei menu, con −15, play/pausa, +15 e
///   la posizione (UniNotesNowPlaying in AppDelegate.swift e
///   MainFlutterWindow.swift);
/// - **Windows**: pannello multimediale del sistema (tasti multimediali, −15
///   e +15 al posto di brano precedente e successivo) e cinque pulsanti
///   nell'anteprima dell'icona sulla barra delle applicazioni
///   (windows/runner/media_controls.cpp).
class MethodChannelSystemMedia implements SystemMediaBackend {
  MethodChannelSystemMedia({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName) {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'command') return null;
      final c = SystemMediaCommand.parse(call.arguments);
      if (c != null) _onCommand?.call(c);
      return null;
    });
  }

  static const channelName =
      'io.github.simomagnus.universitynotes/riproduzione';

  final MethodChannel _channel;
  void Function(SystemMediaCommand c)? _onCommand;

  @override
  set onCommand(void Function(SystemMediaCommand c)? f) => _onCommand = f;

  @override
  Future<void> update(SystemMediaState state) async {
    try {
      await _channel.invokeMethod<void>('update', state.toMap());
    } on MissingPluginException {
      // versione del codice nativo senza il canale
    } on PlatformException {
      // il sistema non mostra i controlli: la riproduzione va avanti
    }
  }

  @override
  Future<void> clear() async {
    try {
      await _channel.invokeMethod<void>('clear');
    } on MissingPluginException {
      // come sopra
    } on PlatformException {
      // come sopra
    }
  }
}

/// Controlli multimediali del sistema per le registrazioni riascoltate:
/// segue la riproduzione partita per ultima (una sola alla volta, come
/// Spotify e YouTube) e manda al sistema titolo, corso, durata, posizione,
/// stato e velocità; i pulsanti premuti lì tornano alla pagina della
/// riproduzione. I controlli compaiono al primo play e restano anche in
/// pausa, finché la pagina non si chiude.
///
/// La posizione non si manda a ogni secondo: il sistema la fa avanzare da
/// solo con la velocità; si manda di nuovo a ogni play, pausa, cambio di
/// velocità o salto (posizione lontana più di [_drift] da quella attesa).
class SystemMediaControls {
  SystemMediaControls(this._backend, {DateTime Function()? now})
    : _now = now ?? DateTime.now {
    _backend.onCommand = _onCommand;
  }

  /// Per la piattaforma corrente (nessun controllo nei test e su Linux).
  factory SystemMediaControls.forPlatform() {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return SystemMediaControls(const NoSystemMedia());
    }
    if (Platform.isAndroid ||
        Platform.isIOS ||
        Platform.isMacOS ||
        Platform.isWindows) {
      return SystemMediaControls(MethodChannelSystemMedia());
    }
    return SystemMediaControls(const NoSystemMedia());
  }

  /// Salto dei pulsanti corti e di quelli lunghi.
  static const shortJump = 15;
  static const longJump = 30;

  /// Scritte dei pulsanti.
  static Map<String, String> labels() => {
    'back30': tr('Indietro di 30 secondi', 'Back 30 seconds'),
    'back15': tr('Indietro di 15 secondi', 'Back 15 seconds'),
    'play': tr('Riproduci', 'Play'),
    'pause': tr('Pausa', 'Pause'),
    'forward15': tr('Avanti di 15 secondi', 'Forward 15 seconds'),
    'forward30': tr('Avanti di 30 secondi', 'Forward 30 seconds'),
  };

  static const _drift = Duration(seconds: 2);

  final SystemMediaBackend _backend;
  final DateTime Function() _now;

  final List<PlaybackEntry> _entries = [];

  /// Riproduzione mostrata dal sistema.
  PlaybackEntry? _current;

  /// Riproduzione mostrata dal sistema (per i test).
  @visibleForTesting
  PlaybackEntry? get current => _current;

  /// Controlli tolti dall'utente (notifica scartata): tornano al play.
  bool _closed = false;

  /// Ultimo stato mandato, e quando.
  SystemMediaState? _sent;
  DateTime? _sentAt;

  /// Una pagina con una registrazione: i suoi controlli compaiono quando
  /// parte.
  void attach(PlaybackEntry e) {
    if (_entries.contains(e)) return;
    _entries.add(e);
    e.playing.addListener(_onAnyPlaying);
  }

  /// La pagina si chiude: se era quella mostrata, i controlli spariscono.
  void detach(PlaybackEntry e) {
    if (!_entries.remove(e)) return;
    e.playing.removeListener(_onAnyPlaying);
    if (_current == e) {
      _unlisten(e);
      _current = null;
      _closed = false;
      _sent = null;
      unawaited(_backend.clear());
    }
  }

  /// Il titolo è cambiato (rinomina): di nuovo al sistema.
  void titleChanged(PlaybackEntry e) {
    if (_current == e) _push();
  }

  void _onAnyPlaying() {
    for (final e in _entries) {
      if (e.playing.value && e != _current) {
        // un'altra riproduzione è partita: diventa quella mostrata
        final old = _current;
        if (old != null) _unlisten(old);
        _current = e;
        _closed = false;
        e.position.addListener(_onPosition);
        e.total.addListener(_onState);
        e.rate.addListener(_onState);
        e.playing.addListener(_onState);
        _push();
        return;
      }
    }
  }

  void _unlisten(PlaybackEntry e) {
    e.position.removeListener(_onPosition);
    e.total.removeListener(_onState);
    e.rate.removeListener(_onState);
    e.playing.removeListener(_onState);
  }

  void _onState() {
    final e = _current;
    if (e == null) return;
    if (e.playing.value) _closed = false;
    _push();
  }

  void _onPosition() {
    final e = _current;
    final sent = _sent;
    final at = _sentAt;
    if (e == null || sent == null || at == null) return;
    final expected = sent.playing
        ? sent.position +
              Duration(
                microseconds: (_now().difference(at).inMicroseconds * sent.rate)
                    .round(),
              )
        : sent.position;
    final diff = (e.exactPosition - expected).abs();
    if (diff > _drift) _push();
  }

  SystemMediaState _stateOf(PlaybackEntry e) => SystemMediaState(
    title: e.title(),
    subtitle: e.subtitle?.call() ?? '',
    duration: e.total.value,
    position: e.exactPosition,
    playing: e.playing.value,
    rate: e.rate.value,
  );

  void _push() {
    final e = _current;
    if (e == null || _closed) return;
    final state = _stateOf(e);
    _sent = state;
    _sentAt = _now();
    unawaited(_backend.update(state));
  }

  void _onCommand(SystemMediaCommand c) {
    final e = _current;
    if (e == null) return;
    switch (c) {
      case MediaPlay():
        _closed = false;
        if (!e.playing.value) e.onToggle();
      case MediaPause():
        if (e.playing.value) e.onPause();
      case MediaToggle():
        _closed = false;
        e.onToggle();
      case MediaClose():
        e.onPause();
        _closed = true;
        _sent = null;
        unawaited(_backend.clear());
      case MediaSeekBy(:final seconds):
        _seek(e, e.exactPosition + Duration(seconds: seconds));
      case MediaSeekTo(:final position):
        _seek(e, position);
    }
  }

  void _seek(PlaybackEntry e, Duration to) {
    final seek = e.onSeek;
    if (seek == null) return;
    var t = to < Duration.zero ? Duration.zero : to;
    final total = e.total.value;
    if (total > Duration.zero && t > total) t = total;
    seek(t);
    // subito la posizione nuova al sistema (il lettore la conferma poco dopo)
    e.setPosition(t);
    _push();
  }
}
