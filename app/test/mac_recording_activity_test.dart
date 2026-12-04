import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/features/notes/recorder/background_controls.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(MacRecordingActivity.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'inizio e fine della registrazione aprono e chiudono l\'attività',
    () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      final a = MacRecordingActivity();
      expect(
        await a.start(course: 'Analisi', elapsed: Duration.zero, paused: false),
        isNull,
      );
      await a.update(elapsed: const Duration(seconds: 5), paused: true);
      await a.stop();
      expect(calls, ['begin', 'end']);
    },
  );

  test('senza il canale nativo la registrazione va avanti lo stesso', () async {
    // nessun gestore: MissingPluginException, che non deve uscire
    final a = MacRecordingActivity();
    expect(
      await a.start(course: 'Analisi', elapsed: Duration.zero, paused: false),
      isNull,
    );
    await a.stop();
  });

  test('un errore del sistema non blocca la registrazione', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'errore');
    });
    final a = MacRecordingActivity();
    expect(
      await a.start(course: 'Analisi', elapsed: Duration.zero, paused: false),
      isNull,
    );
    await a.stop();
  });
}
