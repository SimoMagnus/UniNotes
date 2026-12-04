import 'dart:io' show Platform;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Windows: tiene sveglia la presentazione dei fotogrammi mentre si usa il
/// mouse (o il touchpad, la penna, il dito) sulla finestra.
///
/// Misurato il 06/11/2026 sul PC (Intel Core Ultra 5 226V, grafica integrata
/// Arc, schermo a 60 Hz): dopo una pausa di 150 ms o più senza fotogrammi
/// il primo o il secondo fotogramma nuovo resta fermo 160-500 ms nella
/// presentazione (raster), poi i successivi tornano da 2-3 ms. Succede anche
/// con un'app Flutter vuota (un quadratino che si muove), con tutti e due i
/// motori di disegno e con il risparmio energetico del processo spento: è la
/// catena di presentazione di Windows e della scheda grafica che si
/// riaddormenta, non il disegno delle schermate. Ogni animazione partiva
/// quindi con uno scatto da un quarto a mezzo secondo. Con un fotogramma a
/// ogni vsync la catena resta sveglia e lo scatto non c'è (con uno ogni
/// 50 ms non basta).
///
/// Qui, solo su Windows: da quando arriva un movimento o un tocco del
/// puntatore fino a [linger] dopo l'ultimo, un [Ticker] chiede un fotogramma
/// a ogni vsync (fotogrammi vuoti: niente da ricostruire né ridisegnare,
/// ~2-3 ms di lavoro ciascuno). Prima di un clic il mouse si muove, quindi
/// lo scatto cade mentre si muove il puntatore (disegnato da Windows, non
/// dall'app) e l'animazione che parte trova la catena già sveglia. A
/// puntatore fermo (lettura, app in secondo piano, finestra ridotta a icona)
/// nessun fotogramma in più.
class FrameKeepAlive extends StatefulWidget {
  const FrameKeepAlive({
    super.key,
    required this.child,
    this.linger = const Duration(seconds: 2),
  });

  final Widget child;

  /// Quanto resta sveglia dopo l'ultimo evento del puntatore.
  final Duration linger;

  /// Acceso dove serve (Windows), spento nelle prove con flutter test (il
  /// tempo finto non deve aspettare [linger] dopo ogni tocco). La misura
  /// delle animazioni lo cambia.
  @visibleForTesting
  static bool enabled =
      Platform.isWindows && !Platform.environment.containsKey('FLUTTER_TEST');

  @override
  State<FrameKeepAlive> createState() => _FrameKeepAliveState();
}

class _FrameKeepAliveState extends State<FrameKeepAlive>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);

  /// Tempo del ticker oltre il quale si ferma (dall'ultimo evento).
  Duration? _stopAt;
  Duration _now = Duration.zero;

  void _onTick(Duration elapsed) {
    _now = elapsed;
    final stop = _stopAt;
    if (stop == null || elapsed >= stop) {
      _stopAt = null;
      _ticker.stop();
    }
  }

  void _poke(PointerEvent _) {
    if (!FrameKeepAlive.enabled || !mounted) return;
    if (_ticker.isActive) {
      _stopAt = _now + widget.linger;
    } else {
      _now = Duration.zero;
      _stopAt = widget.linger;
      _ticker.start();
    }
  }

  @override
  void dispose() {
    _ticker
      ..stop()
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!FrameKeepAlive.enabled) return widget.child;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerHover: _poke,
      onPointerMove: _poke,
      onPointerDown: _poke,
      onPointerSignal: _poke,
      onPointerPanZoomUpdate: _poke,
      child: widget.child,
    );
  }
}
