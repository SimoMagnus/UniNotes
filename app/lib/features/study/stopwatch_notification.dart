import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../core/reminders/notification_plan.dart';
import '../../core/reminders/notification_platform.dart';
import '../../core/services/app_services.dart';
import 'study_timer.dart';
import '../../core/i18n/lang.dart';

/// Notifica del cronometro di Sessioni Studio quando si esce dall'app con il
/// cronometro avviato:
/// - Android: notifica fissa e silenziosa con il tempo che sale (cronometro
///   del sistema, si aggiorna da solo anche ad app chiusa);
/// - iPhone e iPad: un avviso silenzioso «Cronometro avviato» (il sistema
///   non ha notifiche con il tempo che scorre).
/// Pulsanti «Pausa» e «Giro»; dopo «Pausa» la notifica resta («Cronometro
/// in pausa», con il tempo fermo) con «Riprendi» e «Azzera». I pulsanti
/// agiscono sul cronometro dell'app ([StudyTimer.instance], lo stesso della
/// schermata) senza aprirla (vedi [LiveNotificationActions]); «Azzera»
/// scarta il tempo e toglie la notifica. Il tocco sul testo apre Studio →
/// Sessioni Studio sul cronometro ([AppRoutes.stopwatch]).
/// Tornando nell'app, o fermando il cronometro, la notifica si toglie;
/// uscendo con il cronometro già in pausa non c'è notifica. Sul computer
/// nulla (come per la sessione Focus: niente notifica né pulsanti). Con una
/// sessione Focus in corso c'è già la sua notifica. Stesso canale della
/// sessione Focus (sezione Studio): nessun canale né impostazione in più.
class StopwatchNotification {
  StopwatchNotification(
    this._s, {
    StudyTimer? timer,
    DateTime Function()? clock,
  }) : _timer = timer ?? StudyTimer.instance,
       _clock = clock ?? DateTime.now;

  final AppServices _s;
  final StudyTimer _timer;
  final DateTime Function() _clock;
  AppLifecycleListener? _lifecycle;
  bool _attached = false;
  bool _background = false;

  /// Stato già mostrato (null = nessuna notifica): evita di rifarla a ogni
  /// secondo del cronometro.
  String? _shown;

  /// Ultimo pulsante eseguito: un secondo tocco ravvicinato (doppio tocco:
  /// dopo «Pausa» allo stesso posto c'è «Riprendi») si ignora.
  DateTime? _lastAction;
  static const actionGap = Duration(milliseconds: 700);

  static int get id => kStopwatchNotificationId;

  bool get _mobile =>
      const {'android', 'ios'}.contains(_s.reminders.platformName);

  bool get _ready =>
      _mobile && _s.remindersStarted && _s.reminders.notificationsSupported;

  /// Avvio dell'app (dopo i promemoria).
  void attach() {
    if (_attached) return;
    _attached = true;
    _timer.addListener(_changed);
    if (_mobile) {
      LiveNotificationActions.listen(handleAction);
      // notifica rimasta da un'app chiusa dal sistema: quel cronometro non
      // c'è più
      if (!_timer.isActive) unawaited(_cancelStale());
    }
    try {
      _lifecycle = AppLifecycleListener(
        onHide: () {
          _background = true;
          unawaited(update());
        },
        onShow: () {
          _background = false;
          unawaited(update());
        },
      );
    } catch (_) {}
  }

  Future<void> _cancelStale() async {
    if (!_ready) return;
    try {
      await _s.reminders.platform.cancel(id);
    } catch (_) {}
  }

  /// Segna l'uscita dall'app o il ritorno (test).
  @visibleForTesting
  set background(bool v) => _background = v;

  void _changed() {
    // il cronometro avvisa ogni secondo: conta solo avvio, pausa, giro e fine
    if (_signature != _shown) unawaited(update());
  }

  String? get _signature {
    if (!_background || !_timer.isActive || _s.focus.active) return null;
    final start = _timer.startedAt?.millisecondsSinceEpoch;
    final laps = _timer.laps.length;
    if (_timer.isRunning) return 'avviato:$start:$laps';
    // in pausa solo continuando una notifica già mostrata («Pausa» dalla
    // notifica); uscendo dall'app con il cronometro in pausa niente
    if (_shown == null) return null;
    return 'pausa:$start:${_timer.elapsed.inSeconds}:$laps';
  }

  /// Pulsante della notifica (dal motore in background, vedi
  /// [LiveNotificationActions]). Un pulsante di uno stato già passato
  /// (notifica non ancora aggiornata) non fa nulla.
  @visibleForTesting
  Future<void> handleAction(String action) async {
    final now = _clock();
    final last = _lastAction;
    if (last != null && now.difference(last).abs() < actionGap) return;
    final t = _timer;
    switch (action) {
      case NotificationActions.stopwatchPause when t.isRunning:
        t.pause();
      case NotificationActions.stopwatchLap when t.isRunning:
        t.lap();
      case NotificationActions.stopwatchResume when t.isPaused:
        t.start();
      case NotificationActions.stopwatchReset when t.isPaused:
        t.reset();
      default:
        await update();
        return;
    }
    _lastAction = now;
    await update();
  }

  Future<void> update() async {
    if (!_ready) return;
    final want = _signature;
    if (want == _shown) return;
    final platform = _s.reminders.platform;
    _shown = want;
    try {
      if (want == null) {
        await platform.cancel(id);
        return;
      }
      final now = DateTime.now();
      final android = _s.reminders.platformName == 'android';
      final paused = !_timer.isRunning;
      final elapsed = _timer.elapsed;
      final laps = _timer.laps;
      final tap = tr(
        'tocca per tornare al cronometro',
        'tap to return to the stopwatch',
      );
      String? lapLine;
      if (laps.isNotEmpty) {
        final n = laps.length;
        final split = formatElapsed(
          laps.last - (n > 1 ? laps[n - 2] : Duration.zero),
        );
        lapLine = tr('Giro $n: $split', 'Lap $n: $split');
      }
      final body = paused
          ? [formatElapsed(elapsed), ?lapLine, tap].join(' · ')
          : (lapLine == null
                ? tr(
                    'Sessione Studio in corso · tocca per tornare al cronometro',
                    'Study session in progress · tap to return to the stopwatch',
                  )
                : '$lapLine · $tap');
      await platform.show(
        PlannedNotification(
          id: id,
          type: NotificationType.focus,
          at: now,
          title: paused
              ? tr('Cronometro in pausa', 'Stopwatch paused')
              : tr('Cronometro avviato', 'Stopwatch started'),
          body: body,
          payload: AppRoutes.stopwatch,
          actions: LocalNotificationPlatform.stopwatchActions(paused: paused),
          ongoing: android,
          silent: true,
          countUpFrom: android && !paused ? now.subtract(elapsed) : null,
        ),
      );
    } catch (e) {
      debugPrint('Notifica del cronometro non aggiornata: $e');
    }
  }

  void dispose() {
    _timer.removeListener(_changed);
    _lifecycle?.dispose();
    _lifecycle = null;
    if (_attached && _mobile) LiveNotificationActions.close();
    _attached = false;
  }
}
