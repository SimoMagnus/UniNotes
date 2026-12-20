import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/services/now_playing.dart';
import 'package:university_notes/core/services/system_media.dart';

class _FakeBackend implements SystemMediaBackend {
  void Function(SystemMediaCommand c)? command;
  final updates = <SystemMediaState>[];
  int clears = 0;

  @override
  set onCommand(void Function(SystemMediaCommand c)? f) => command = f;

  @override
  Future<void> update(SystemMediaState state) async => updates.add(state);

  @override
  Future<void> clear() async => clears++;
}

/// Riproduzione finta: play/pausa e salti cambiano subito lo stato.
class _Lesson {
  _Lesson(String title, {String course = 'Analisi I'}) {
    entry = PlaybackEntry(
      title: () => title,
      subtitle: () => course,
      onToggle: () => entry.playing.value = !entry.playing.value,
      onPause: () => entry.playing.value = false,
      onSeek: (to) {
        seeks.add(to);
        entry.setPosition(to);
      },
    );
    entry.setTotal(const Duration(minutes: 90));
  }

  late final PlaybackEntry entry;
  final seeks = <Duration>[];
}

void main() {
  late _FakeBackend backend;
  late DateTime now;
  late SystemMediaControls controls;

  setUp(() {
    backend = _FakeBackend();
    now = DateTime(2026, 12, 20, 10);
    controls = SystemMediaControls(backend, now: () => now);
  });

  test('i controlli compaiono al primo play, non all\'apertura', () {
    final a = _Lesson('20-12-2026, 10:00');
    controls.attach(a.entry);
    expect(backend.updates, isEmpty);
    a.entry.playing.value = true;
    expect(controls.current, a.entry);
    final s = backend.updates.last;
    expect(s.title, '20-12-2026, 10:00');
    expect(s.subtitle, 'Analisi I');
    expect(s.duration, const Duration(minutes: 90));
    expect(s.playing, isTrue);
    expect(s.rate, 1);
  });

  test('pausa: i controlli restano, con lo stato in pausa', () {
    final a = _Lesson('L');
    controls.attach(a.entry);
    a.entry.playing.value = true;
    a.entry.playing.value = false;
    expect(backend.updates.last.playing, isFalse);
    expect(backend.clears, 0);
  });

  test('±15 e ±30 dai pulsanti del sistema, entro inizio e fine', () {
    final a = _Lesson('L');
    controls.attach(a.entry);
    a.entry.playing.value = true;
    a.entry.setPosition(const Duration(minutes: 10));
    backend.command!(const MediaSeekBy(15));
    expect(a.seeks.last, const Duration(minutes: 10, seconds: 15));
    backend.command!(const MediaSeekBy(-30));
    expect(a.seeks.last, const Duration(minutes: 9, seconds: 45));
    expect(
      backend.updates.last.position,
      const Duration(minutes: 9, seconds: 45),
    );
    a.entry.setPosition(const Duration(seconds: 5));
    backend.command!(const MediaSeekBy(-15));
    expect(a.seeks.last, Duration.zero);
    a.entry.setPosition(const Duration(minutes: 89, seconds: 50));
    backend.command!(const MediaSeekBy(30));
    expect(a.seeks.last, const Duration(minutes: 90));
    backend.command!(const MediaSeekTo(Duration(minutes: 42)));
    expect(a.seeks.last, const Duration(minutes: 42));
  });

  test('i salti partono dalla posizione esatta, non arrotondata', () {
    final a = _Lesson('L');
    controls.attach(a.entry);
    a.entry.playing.value = true;
    a.entry.setPosition(const Duration(milliseconds: 10900));
    backend.command!(const MediaSeekBy(15));
    expect(a.seeks.last, const Duration(milliseconds: 25900));
    backend.command!(const MediaSeekBy(-30));
    expect(a.seeks.last, Duration.zero);
    a.entry.setPosition(const Duration(milliseconds: 60900));
    backend.command!(const MediaSeekBy(-30));
    backend.command!(const MediaSeekBy(30));
    expect(a.seeks.last, const Duration(milliseconds: 60900));
  });

  test('play, pausa e play/pausa dal sistema', () {
    final a = _Lesson('L');
    controls.attach(a.entry);
    a.entry.playing.value = true;
    backend.command!(const MediaPause());
    expect(a.entry.playing.value, isFalse);
    backend.command!(const MediaPause());
    expect(a.entry.playing.value, isFalse);
    backend.command!(const MediaPlay());
    expect(a.entry.playing.value, isTrue);
    backend.command!(const MediaPlay());
    expect(a.entry.playing.value, isTrue);
    backend.command!(const MediaToggle());
    expect(a.entry.playing.value, isFalse);
  });

  test('posizione mandata solo quando si allontana da quella attesa', () {
    final a = _Lesson('L');
    controls.attach(a.entry);
    a.entry.playing.value = true;
    final n = backend.updates.length;
    // un secondo dopo, un secondo avanti: nessun invio
    now = now.add(const Duration(seconds: 1));
    a.entry.setPosition(const Duration(seconds: 1));
    now = now.add(const Duration(seconds: 1));
    a.entry.setPosition(const Duration(seconds: 2));
    expect(backend.updates.length, n);
    // salto dalla pagina (tocco sulla forma d'onda): di nuovo al sistema
    a.entry.setPosition(const Duration(minutes: 30));
    expect(backend.updates.length, n + 1);
    expect(backend.updates.last.position, const Duration(minutes: 30));
  });

  test('cambio di velocità mandato al sistema', () {
    final a = _Lesson('L');
    controls.attach(a.entry);
    a.entry.playing.value = true;
    a.entry.rate.value = 1.5;
    expect(backend.updates.last.rate, 1.5);
  });

  test('la riproduzione partita per ultima prende i controlli', () {
    final a = _Lesson('A');
    final b = _Lesson('B');
    controls
      ..attach(a.entry)
      ..attach(b.entry);
    a.entry.playing.value = true;
    a.entry.playing.value = false;
    b.entry.playing.value = true;
    expect(controls.current, b.entry);
    expect(backend.updates.last.title, 'B');
    // A non manda più nulla
    final n = backend.updates.length;
    a.entry.setPosition(const Duration(minutes: 20));
    expect(backend.updates.length, n);
    // chiusa la pagina di B: controlli tolti
    controls.detach(b.entry);
    expect(backend.clears, 1);
    expect(controls.current, isNull);
  });

  test('chiusa una pagina non mostrata: i controlli restano', () {
    final a = _Lesson('A');
    final b = _Lesson('B');
    controls
      ..attach(a.entry)
      ..attach(b.entry);
    a.entry.playing.value = true;
    controls.detach(b.entry);
    expect(backend.clears, 0);
    expect(controls.current, a.entry);
  });

  test('notifica tolta: pausa e nessun invio fino al play', () {
    final a = _Lesson('L');
    controls.attach(a.entry);
    a.entry.playing.value = true;
    backend.command!(const MediaClose());
    expect(a.entry.playing.value, isFalse);
    expect(backend.clears, 1);
    final n = backend.updates.length;
    a.entry.setPosition(const Duration(minutes: 5));
    expect(backend.updates.length, n);
    a.entry.playing.value = true;
    expect(backend.updates.length, greaterThan(n));
    expect(backend.updates.last.playing, isTrue);
  });

  test('rinomina: titolo nuovo al sistema', () {
    var title = 'Vecchio';
    final e = PlaybackEntry(
      title: () => title,
      onToggle: () {},
      onPause: () {},
    );
    controls.attach(e);
    e.playing.value = true;
    title = 'Nuovo';
    controls.titleChanged(e);
    expect(backend.updates.last.title, 'Nuovo');
    expect(backend.updates.last.subtitle, '');
  });

  test('comandi del canale', () {
    expect(
      SystemMediaCommand.parse({'action': 'seekBy', 'seconds': -15}),
      isA<MediaSeekBy>().having((MediaSeekBy c) => c.seconds, 'seconds', -15),
    );
    expect(
      SystemMediaCommand.parse({'action': 'seekTo', 'positionMs': 61000}),
      isA<MediaSeekTo>().having(
        (MediaSeekTo c) => c.position,
        'position',
        const Duration(seconds: 61),
      ),
    );
    expect(SystemMediaCommand.parse({'action': 'toggle'}), isA<MediaToggle>());
    expect(SystemMediaCommand.parse({'action': 'close'}), isA<MediaClose>());
    expect(SystemMediaCommand.parse({'action': 'boh'}), isNull);
    expect(SystemMediaCommand.parse({'action': 'seekBy'}), isNull);
    expect(SystemMediaCommand.parse('play'), isNull);
  });

  test('canale: stato mandato e comandi ricevuti', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel(MethodChannelSystemMedia.channelName);
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
    final native = MethodChannelSystemMedia();
    SystemMediaCommand? got;
    native.onCommand = (c) => got = c;
    await native.update(
      const SystemMediaState(
        title: 'T',
        subtitle: 'C',
        duration: Duration(seconds: 100),
        position: Duration(seconds: 7),
        playing: true,
        rate: 1.25,
      ),
    );
    await native.clear();
    expect(calls.map((c) => c.method), ['update', 'clear']);
    final args = calls.first.arguments as Map;
    expect(args['title'], 'T');
    expect(args['subtitle'], 'C');
    expect(args['durationMs'], 100000);
    expect(args['positionMs'], 7000);
    expect(args['playing'], true);
    expect(args['rate'], 1.25);
    expect((args['labels'] as Map).keys, containsAll(['back15', 'forward30']));
    // comando dal codice nativo
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('command', {'action': 'seekBy', 'seconds': 30}),
          ),
          (_) {},
        );
    expect(
      got,
      isA<MediaSeekBy>().having((MediaSeekBy c) => c.seconds, 's', 30),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
}
