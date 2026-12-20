import 'package:flutter/widgets.dart';

/// Una riproduzione aperta in una pagina (lettore delle lezioni, audio e
/// video dei file), vista dal riquadro «In riproduzione». Il lettore vero
/// resta della pagina: qui ci sono solo nome, stato e comandi.
class PlaybackEntry {
  PlaybackEntry({
    required this.title,
    required this.onToggle,
    required this.onPause,
    this.subtitle,
    this.onSeek,
  });

  /// Nome mostrato (la lezione o il file; cambia con una rinomina).
  String Function() title;
  final VoidCallback onToggle;
  final VoidCallback onPause;

  /// Riga sotto il titolo nei controlli del sistema (il corso), se c'è.
  final String Function()? subtitle;

  /// Salto alla posizione data (pulsanti ±15 e ±30 e barra della posizione
  /// dei controlli del sistema, [SystemMediaControls]); null se la pagina
  /// non lo permette.
  final void Function(Duration to)? onSeek;

  /// In riproduzione adesso.
  final ValueNotifier<bool> playing = ValueNotifier(false);

  /// Posizione e durata, a secondi interi (il riquadro si ridisegna una
  /// volta al secondo).
  final ValueNotifier<Duration> position = ValueNotifier(Duration.zero);
  final ValueNotifier<Duration> total = ValueNotifier(Duration.zero);

  /// Velocità di riproduzione (1 = normale).
  final ValueNotifier<double> rate = ValueNotifier(1);

  /// Pagina della riproduzione (per riportarla in vista).
  Route<dynamic>? route;

  /// La pagina si vede (la sua sezione è quella visibile).
  bool _visible = true;

  /// Riquadro mostrato: dal momento in cui la pagina sparisce mentre suona
  /// finché non torna in vista, si chiude con la X o la pagina si chiude.
  /// Una pausa dal riquadro non lo toglie (si deve poter riprendere).
  bool _shown = false;

  /// Posizione esatta (non arrotondata): i salti dei controlli del sistema
  /// partono da qui, senza perdere i decimi di secondo a ogni tocco.
  Duration get exactPosition => _exact;
  Duration _exact = Duration.zero;

  void setPosition(Duration d) {
    _exact = d;
    final s = Duration(seconds: d.inSeconds);
    if (s != position.value) position.value = s;
  }

  void setTotal(Duration d) {
    final s = Duration(seconds: d.inSeconds);
    if (s != total.value) total.value = s;
  }

  /// Chiamata dalla pagina che l'ha creata, quando si chiude.
  void dispose() {
    playing.dispose();
    position.dispose();
    total.dispose();
    rate.dispose();
  }
}

/// Riproduzioni aperte (decisione C-4, D9): su desktop una pagina con un
/// lettore resta viva nella pila della sua sezione anche quando si passa a
/// un'altra sezione, e l'audio continua. Il riquadro «In riproduzione»
/// (sopra tutte le schermate, come quelli della registrazione e del Focus)
/// la mostra con play/pausa e X finché la pagina non torna in vista.
class NowPlaying extends ChangeNotifier {
  final List<PlaybackEntry> _entries = [];

  /// Riproduzioni da mostrare nel riquadro, nell'ordine in cui sono
  /// sparite dalla vista.
  List<PlaybackEntry> get shown => [
    for (final e in _entries)
      if (e._shown) e,
  ];

  /// Una pagina ha aperto il suo lettore.
  void add(PlaybackEntry e) {
    if (_entries.contains(e)) return;
    _entries.add(e);
    e.playing.addListener(_onPlaying);
  }

  /// La pagina si chiude (o la sua sezione è buttata via): via il riquadro.
  void remove(PlaybackEntry e) {
    if (!_entries.remove(e)) return;
    e.playing.removeListener(_onPlaying);
    if (e._shown) {
      e._shown = false;
      notifyListeners();
    }
  }

  /// La pagina di [e] è in vista o no. Nascosta mentre suona: compare il
  /// riquadro; di nuovo in vista: il riquadro sparisce.
  void setVisible(PlaybackEntry e, bool visible) {
    if (!_entries.contains(e) || e._visible == visible) return;
    e._visible = visible;
    final shown = visible ? false : (e._shown || e.playing.value);
    if (shown != e._shown) {
      e._shown = shown;
      notifyListeners();
    }
  }

  /// X del riquadro: pausa e riquadro chiuso (la pagina resta dov'è).
  void dismiss(PlaybackEntry e) {
    e.onPause();
    if (!e._shown) return;
    e._shown = false;
    notifyListeners();
  }

  /// Riproduzione partita mentre la pagina è nascosta (per esempio dalla
  /// pagina stessa poco prima del cambio di sezione): il riquadro compare.
  void _onPlaying() {
    var changed = false;
    for (final e in _entries) {
      if (!e._visible && !e._shown && e.playing.value) {
        e._shown = true;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }
}
