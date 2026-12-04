import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/reminders/notification_plan.dart';
import 'package:university_notes/core/reminders/notification_platform.dart';
import 'package:university_notes/core/reminders/reminders_service.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/features/study/stopwatch_notification.dart';
import 'package:university_notes/features/study/study_timer.dart';

import 'support/fake_reminders.dart';

Future<(AppServices, FakeNotificationPlatform)> _services(String os) async {
  final db = await AppDatabase.openInMemory();
  addTearDown(db.close);
  final platform = FakeNotificationPlatform();
  final s = AppServices(
    db,
    reminders: (s) => RemindersService(
      s,
      platform: platform,
      calendarBackend: FakeCalendarBackend(),
      widgets: FakeHomeWidgets(),
      platformName: os,
      isRecording: () => false,
    ),
  );
  await s.reminders.start();
  return (s, platform);
}

Iterable<PlannedNotification> _mine(FakeNotificationPlatform p) =>
    p.shown.where((x) => x.id == StopwatchNotification.id);

List<String> _buttons(PlannedNotification n) => [for (final a in n.actions) a.$2];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Android: uscendo con il cronometro avviato arriva la notifica fissa '
      'con il tempo che sale; rientrando si toglie', () async {
    final (s, platform) = await _services('android');
    var now = DateTime(2026, 11, 21, 10);
    final timer = StudyTimer(clock: () => now, tick: false);
    final n = StopwatchNotification(s, timer: timer);

    timer.start();
    now = now.add(const Duration(minutes: 5));
    n.background = true;
    await n.update();
    final shown = _mine(platform);
    expect(shown, hasLength(1));
    final x = shown.single;
    expect(x.title, 'Cronometro avviato');
    expect(x.ongoing, isTrue);
    expect(x.silent, isTrue);
    expect(x.countdownTo, isNull);
    expect(x.countUpFrom, isNotNull);
    // pulsanti e tocco: Pausa e Giro, il tocco apre il cronometro
    expect(_buttons(x), ['Pausa', 'Giro']);
    expect(x.payload, AppRoutes.stopwatch);

    // nessuna nuova notifica a ogni secondo
    await n.update();
    expect(_mine(platform), hasLength(1));

    n.background = false;
    await n.update();
    expect(platform.cancelled, contains(StopwatchNotification.id));
  });

  test('cronometro in pausa o fermo: nessuna notifica', () async {
    final (s, platform) = await _services('android');
    final timer = StudyTimer(tick: false);
    final n = StopwatchNotification(s, timer: timer);
    n.background = true;
    await n.update();
    timer
      ..start()
      ..pause();
    await n.update();
    expect(_mine(platform), isEmpty);
  });

  test('pulsanti: Pausa → Riprendi/Azzera col tempo fermo, Riprendi → '
      'di nuovo Pausa/Giro, Giro segnato nel cronometro', () async {
    final (s, platform) = await _services('android');
    var now = DateTime(2026, 11, 21, 10);
    final timer = StudyTimer(clock: () => now, tick: false);
    final n = StopwatchNotification(s, timer: timer, clock: () => now);
    timer.start();
    n.background = true;
    await n.update();

    now = now.add(const Duration(minutes: 3));
    await n.handleAction(NotificationActions.stopwatchPause);
    expect(timer.isPaused, isTrue);
    final paused = _mine(platform).last;
    expect(paused.title, 'Cronometro in pausa');
    expect(_buttons(paused), ['Riprendi', 'Azzera']);
    expect(paused.body, startsWith('00:03:00'));
    expect(paused.countUpFrom, isNull);
    expect(paused.ongoing, isTrue);
    expect(paused.payload, AppRoutes.stopwatch);

    // la pausa non conta
    now = now.add(const Duration(minutes: 10));
    await n.handleAction(NotificationActions.stopwatchResume);
    expect(timer.isRunning, isTrue);
    final running = _mine(platform).last;
    expect(_buttons(running), ['Pausa', 'Giro']);
    // cronometro del sistema dall'ora vera: 3 minuti fa
    expect(DateTime.now().difference(running.countUpFrom!).inMinutes, 3);

    now = now.add(const Duration(minutes: 2));
    await n.handleAction(NotificationActions.stopwatchLap);
    expect(timer.laps, [const Duration(minutes: 5)]);
    expect(_mine(platform).last.body, startsWith('Giro 1: 00:05:00'));

    now = now.add(const Duration(minutes: 1));
    await n.handleAction(NotificationActions.stopwatchLap);
    expect(timer.laps, hasLength(2));
    expect(_mine(platform).last.body, startsWith('Giro 2: 00:01:00'));
    expect(timer.elapsed, const Duration(minutes: 6));
  });

  test('Azzera: tempo e giri scartati, notifica tolta', () async {
    final (s, platform) = await _services('android');
    var now = DateTime(2026, 11, 21, 10);
    final timer = StudyTimer(clock: () => now, tick: false);
    final n = StopwatchNotification(s, timer: timer, clock: () => now);
    timer.start();
    n.background = true;
    await n.update();
    now = now.add(const Duration(minutes: 1));
    await n.handleAction(NotificationActions.stopwatchLap);
    now = now.add(const Duration(minutes: 1));
    await n.handleAction(NotificationActions.stopwatchPause);
    // in pausa la notifica ha «Azzera»
    now = now.add(const Duration(seconds: 2));
    await n.handleAction(NotificationActions.stopwatchReset);
    expect(timer.isActive, isFalse);
    expect(timer.laps, isEmpty);
    expect(timer.elapsed, Duration.zero);
    expect(platform.cancelled, contains(StopwatchNotification.id));
  });

  test('doppio tocco rapido e pulsanti di uno stato già passato: ignorati', () async {
    final (s, platform) = await _services('android');
    var now = DateTime(2026, 11, 21, 10);
    final timer = StudyTimer(clock: () => now, tick: false);
    final n = StopwatchNotification(s, timer: timer, clock: () => now);
    timer.start();
    n.background = true;
    await n.update();

    now = now.add(const Duration(minutes: 1));
    await n.handleAction(NotificationActions.stopwatchPause);
    // secondo tocco nello stesso punto (ora «Riprendi") subito dopo
    now = now.add(const Duration(milliseconds: 200));
    await n.handleAction(NotificationActions.stopwatchResume);
    expect(timer.isPaused, isTrue);
    // «Pausa» di una notifica non ancora aggiornata: già in pausa
    now = now.add(const Duration(seconds: 2));
    await n.handleAction(NotificationActions.stopwatchPause);
    await n.handleAction(NotificationActions.stopwatchLap);
    expect(timer.isPaused, isTrue);
    expect(timer.laps, isEmpty);
    // «Azzera» con il cronometro che va (notifica vecchia): nulla
    now = now.add(const Duration(seconds: 2));
    await n.handleAction(NotificationActions.stopwatchResume);
    now = now.add(const Duration(seconds: 2));
    await n.handleAction(NotificationActions.stopwatchReset);
    expect(timer.isRunning, isTrue);
    expect(_mine(platform).last.title, 'Cronometro avviato');
  });

  test('cronometro fermato dall\'app (Salva o Elimina): notifica tolta', () async {
    final (s, platform) = await _services('android');
    final timer = StudyTimer(tick: false)..start();
    final n = StopwatchNotification(s, timer: timer);
    n.background = true;
    await n.update();
    expect(_mine(platform), hasLength(1));
    timer.reset();
    await n.update();
    expect(platform.cancelled, contains(StopwatchNotification.id));
  });

  test('avvio dell\'app: notifica rimasta da un\'app chiusa dal sistema '
      'tolta; i pulsanti arrivano all\'app dalla porta con nome', () async {
    final (s, platform) = await _services('android');
    var now = DateTime(2026, 11, 21, 10);
    final timer = StudyTimer(clock: () => now, tick: false);
    final n = StopwatchNotification(s, timer: timer, clock: () => now);
    addTearDown(n.dispose);
    n.attach();
    await pumpEventQueue();
    expect(platform.cancelled, contains(StopwatchNotification.id));

    timer.start();
    now = now.add(const Duration(minutes: 1));
    expect(
      await LiveNotificationActions.forward(
        NotificationActions.stopwatchPause,
      ),
      isTrue,
    );
    expect(timer.isPaused, isTrue);

    // nessuno ascolta più: il motore in background lo sa (e toglie la
    // notifica)
    n.dispose();
    expect(
      await LiveNotificationActions.forward(
        NotificationActions.stopwatchResume,
        timeout: const Duration(milliseconds: 200),
      ),
      isFalse,
    );
    expect(timer.isPaused, isTrue);
  });

  test('computer: nessuna notifica', () async {
    final (s, platform) = await _services('windows');
    final timer = StudyTimer(tick: false)..start();
    final n = StopwatchNotification(s, timer: timer);
    n.background = true;
    await n.update();
    expect(_mine(platform), isEmpty);
  });

  test('iPhone: avviso silenzioso, senza notifica fissa, con le sue '
      'categorie di pulsanti', () async {
    final (s, platform) = await _services('ios');
    final timer = StudyTimer(tick: false)..start();
    final n = StopwatchNotification(s, timer: timer);
    n.background = true;
    await n.update();
    final x = _mine(platform).single;
    expect(x.ongoing, isFalse);
    expect(x.silent, isTrue);
    expect(x.type, NotificationType.focus);
    expect(LocalNotificationPlatform.categoryOf(x), 'uninotes_cronometro');
    await n.handleAction(NotificationActions.stopwatchPause);
    expect(
      LocalNotificationPlatform.categoryOf(_mine(platform).last),
      'uninotes_cronometro_pausa',
    );
  });

  test('aspetto: pulsanti senza aprire l\'app né togliere la notifica; '
      'categorie iOS a parte (la sessione Focus resta senza pulsanti)', () {
    PlannedNotification of({required bool paused}) => PlannedNotification(
      id: StopwatchNotification.id,
      type: NotificationType.focus,
      at: DateTime(2026, 11, 21, 10),
      title: 't',
      body: 'b',
      payload: AppRoutes.stopwatch,
      actions: LocalNotificationPlatform.stopwatchActions(paused: paused),
      ongoing: true,
      silent: true,
    );
    for (final paused in [false, true]) {
      final d = LocalNotificationPlatform.detailsFor(of(paused: paused));
      final actions = d.android!.actions!;
      expect(actions, hasLength(2));
      for (final AndroidNotificationAction a in actions) {
        expect(a.showsUserInterface, isFalse);
        expect(a.cancelNotification, isFalse);
        expect(NotificationActions.stopwatch, contains(a.id));
      }
      expect(
        d.iOS!.categoryIdentifier,
        paused ? 'uninotes_cronometro_pausa' : 'uninotes_cronometro',
      );
    }
    final cats = {
      for (final c in LocalNotificationPlatform.categoriesFor(
        donationsAllowed: false,
      ))
        c.identifier: [for (final a in c.actions) a.identifier],
    };
    expect(cats['uninotes_cronometro'], [
      NotificationActions.stopwatchPause,
      NotificationActions.stopwatchLap,
    ]);
    expect(cats['uninotes_cronometro_pausa'], [
      NotificationActions.stopwatchResume,
      NotificationActions.stopwatchReset,
    ]);
    expect(cats['uninotes_focus'], isEmpty);
  });
}
