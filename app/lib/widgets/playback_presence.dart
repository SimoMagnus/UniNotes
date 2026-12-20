import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../core/services/app_services.dart';
import '../core/services/now_playing.dart';
import 'section_active.dart';

/// Avvolge la pagina di un lettore (lezioni, audio e video dei file) e dice
/// a [NowPlaying] se la pagina si vede. Vale solo per le pagine nella pila di
/// una sezione (desktop): sul telefono le pagine stanno sopra tutta l'app e
/// non c'è nulla da segnalare. [entry] null = lettore non ancora pronto.
class PlaybackPresence extends StatefulWidget {
  const PlaybackPresence({super.key, required this.entry, required this.child});

  final PlaybackEntry? entry;
  final Widget child;

  @override
  State<PlaybackPresence> createState() => _PlaybackPresenceState();
}

class _PlaybackPresenceState extends State<PlaybackPresence> {
  NowPlaying? _service;
  PlaybackEntry? _added;
  bool? _visible;
  bool _queued = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = SectionActive.maybeOf(context);
    // fuori dalle sezioni (telefono, lettore usato da solo) non serve
    if (_visible != null) _service ??= context.read<AppServices>().nowPlaying;
    _sync();
  }

  @override
  void didUpdateWidget(covariant PlaybackPresence oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry != widget.entry) _sync();
  }

  /// La visibilità cambia mentre si costruisce (cambio di sezione): il
  /// servizio si avvisa a fotogramma finito.
  void _sync() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _queued = false;
        if (mounted) _apply();
      })
      ..scheduleFrame();
  }

  void _apply() {
    final service = _service;
    if (service == null) return;
    final entry = widget.entry;
    if (_added != null && _added != entry) {
      service.remove(_added!);
      _added = null;
    }
    final visible = _visible;
    if (entry == null || visible == null) return;
    entry.route = ModalRoute.of(context);
    if (_added == null) {
      service.add(entry);
      _added = entry;
    }
    service.setVisible(entry, visible);
  }

  @override
  void dispose() {
    if (_added case final e?) _service?.remove(e);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
