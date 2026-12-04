import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:university_notes/core/services/error_log.dart';
import 'package:university_notes/features/notes/lecture_recorder.dart';
import 'package:university_notes/features/notes/recorder/background_controls.dart';
import 'package:university_notes/features/notes/recorder/raw_mic.dart';
import 'package:university_notes/features/notes/recorder/wav.dart';

/// Microfono grezzo di Windows (recorder/raw_mic.dart) con un microfono finto:
/// nessun test qui apre il microfono vero. La conversione e il codice WASAPI
/// sono in test/raw_mic_native_test.dart.

Uint8List tone(double seconds, {double amp = 8000}) {
  final n = (seconds * 16000).round();
  final s = Int16List(n);
  for (var i = 0; i < n; i++) {
    s[i] = (amp * math.sin(2 * math.pi * 440 * i / 16000)).round();
  }
  return s.buffer.asUint8List();
}

Duration sec(num v) => Duration(milliseconds: (v * 1000).round());

/// Il plugin `record`, finto: segna cosa gli viene chiesto.
class FakeRecord implements AudioRecorder {
  final pcm = StreamController<Uint8List>.broadcast();
  final calls = <String>[];
  bool permission = true;

  @override
  Future<bool> hasPermission({bool request = true}) async => permission;
  @override
  Future<void> setOnConfigChanged(void Function(RecordConfig c)? cb) async =>
      calls.add('setOnConfigChanged');
  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    calls.add('startStream');
    return pcm.stream;
  }

  @override
  Stream<RecordState> onStateChanged() {
    calls.add('onStateChanged');
    return const Stream.empty();
  }

  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> resume() async => calls.add('resume');
  @override
  Future<String?> stop() async {
    calls.add('stop');
    return null;
  }

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeRaw implements RawMicCapture {
  FakeRaw({this.failStart = false, this.throwStart = false});

  bool failStart;
  final bool throwStart;
  final calls = <String>[];
  bool failResume = false;

  /// Durante «resume», prima che arrivi la risposta.
  void Function()? duringResume;

  /// Avvio che resta in attesa.
  Completer<void>? startGate;
  int get starts => calls.where((c) => c == 'start').length;

  /// Audio ancora nel buffer allo stop: si consegna durante [stop].
  Uint8List? tail;

  /// Audio consegnato prima della risposta a «resume».
  Uint8List? beforeResumeReply;
  StreamController<Uint8List>? ctrl;

  @override
  String status = 'grezzo finto';

  @override
  Future<Stream<Uint8List>?> start() async {
    calls.add('start');
    await startGate?.future;
    if (throwStart) throw StateError('canale rotto');
    if (failStart) {
      status = 'percorso normale (record): finto';
      return null;
    }
    return (ctrl = StreamController<Uint8List>()).stream;
  }

  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> resume() async {
    calls.add('resume');
    if (failResume) throw StateError('non riparte');
    duringResume?.call();
    final early = beforeResumeReply;
    if (early != null) {
      beforeResumeReply = null;
      ctrl!.add(early);
      await Future<void>.delayed(Duration.zero);
    }
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    final c = ctrl;
    if (c == null || c.isClosed) return;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    if (tail != null) c.add(tail!);
    await c.close();
  }

  @override
  Future<void> dispose() async => calls.add('dispose');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('un_raw_');
    ErrorLog.resetForTest();
    ErrorLog.directory = () async => Directory(p.join(tmp.path, 'log'));
  });
  tearDown(() async {
    await ErrorLog.read();
    for (var i = 0; i < 10 && await tmp.exists(); i++) {
      try {
        await tmp.delete(recursive: true);
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  });

  LectureRecorder recorder(FakeRecord fake, RawMicCapture? raw) =>
      LectureRecorder(
        recorder: () => fake,
        workDir: () async => Directory(p.join(tmp.path, 'lavoro')),
        controls: () => const NoBackgroundControls(),
        rawMic: () => raw,
      );
  String target() => p.join(tmp.path, 'Appunti', 'Corso', 'Reg', 'L.m4a');
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  group('registratore con il microfono grezzo', () {
    test(
      'il flusso va nel WAV e nelle barre, senza toccare il plugin',
      () async {
        final fake = FakeRecord();
        final raw = FakeRaw();
        final rec = recorder(fake, raw);
        await rec.start(target(), course: 'Corso');
        expect(rec.active, isTrue);
        raw.ctrl!.add(tone(1));
        await settle();
        expect(rec.elapsed, sec(1));
        // un livello ogni 100 ms: la forma d'onda si muove
        expect(rec.history.length, 10);
        expect(rec.history.last, greaterThan(0.5));
        await rec.stop().then((take) async {
          expect(take!.duration, sec(1));
          final info = (await readWavInfo(take.session.wav))!;
          expect(info.sampleRate, 16000);
          expect(info.channels, 1);
          expect(info.dataLength, 32000);
          // i campioni scritti sono quelli arrivati, senza guadagno
          final back = await readWavRange(
            take.session.wav,
            info,
            Duration.zero,
            sec(1),
          );
          expect(back, Int16List.view(tone(1).buffer));
          await take.live?.close();
          await take.session.delete();
        });
        // qualunque altra chiamata finirebbe su un plugin mai avviato
        expect(fake.calls, isEmpty);
        rec.dispose();
      },
    );

    test(
      'pausa e ripresa: microfono grezzo, plugin mai; tempo giusto',
      () async {
        final fake = FakeRecord();
        final raw = FakeRaw();
        final rec = recorder(fake, raw);
        await rec.start(target(), course: 'Corso');
        raw.ctrl!.add(tone(1));
        await settle();
        await rec.pause();
        expect(rec.paused, isTrue);
        expect(raw.calls, contains('pause'));
        // arrivato dopo la pausa (ritardatario): non conta nel tempo
        raw.ctrl!.add(tone(0.5));
        await settle();
        expect(rec.elapsed, sec(1));
        await rec.resume();
        expect(raw.calls, contains('resume'));
        raw.ctrl!.add(tone(0.5));
        await settle();
        expect(rec.elapsed, sec(1.5));
        final b = rec.addBookmark('dopo la pausa');
        expect(b.at, sec(1.5));
        final take = await rec.stop();
        expect(take!.duration, sec(1.5));
        await take.live?.close();
        await take.session.delete();
        expect(fake.calls, isEmpty);
        rec.dispose();
      },
    );

    test('lo stop aspetta l\'audio rimasto prima di chiudere il WAV', () async {
      final fake = FakeRecord();
      final raw = FakeRaw()..tail = tone(0.25);
      final rec = recorder(fake, raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await settle();
      final take = await rec.stop();
      expect(take!.duration, sec(1.25));
      final info = (await readWavInfo(take.session.wav))!;
      expect(info.dataLength, 40000);
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('il sistema chiude il microfono a metà: pausa con il motivo, '
        'l\'audio fin lì si salva', () async {
      final fake = FakeRecord();
      final raw = FakeRaw();
      final rec = recorder(fake, raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await raw.ctrl!.close();
      await settle();
      expect(rec.paused, isTrue);
      expect(rec.writeError, contains('Il microfono si è fermato'));
      expect(rec.micLost, isTrue);
      final take = await rec.stop();
      expect(take!.duration, sec(1));
      await take.live?.close();
      await take.session.delete();
      expect(fake.calls, isEmpty);
      expect(rec.micLost, isFalse);
      rec.dispose();
    });

    test('microfono perso a metà, «Riprendi»: cattura nuova nello stesso WAV, '
        'tempo allineato come dopo una pausa', () async {
      final fake = FakeRecord();
      final raw = FakeRaw();
      final rec = recorder(fake, raw);
      await rec.start(target(), course: 'Corso');
      final first = raw.ctrl!;
      first.add(tone(1));
      await first.close();
      await settle();
      expect(rec.paused, isTrue);
      expect(rec.micLost, isTrue);
      final wav = rec.session!.wav;
      final b = rec.addBookmark('prima');
      expect(b.at, sec(1));
      await rec.resume();
      expect(rec.paused, isFalse);
      expect(rec.micLost, isFalse);
      expect(rec.writeError, isNull);
      expect(raw.starts, 2);
      expect(raw.ctrl, isNot(same(first)));
      raw.ctrl!.add(tone(0.5, amp: 4000));
      await settle();
      expect(rec.elapsed, sec(1.5));
      expect(rec.history.length, 15);
      expect(rec.addBookmark('dopo').at, sec(1.5));
      final take = await rec.stop();
      expect(take!.duration, sec(1.5));
      expect(take.session.wav.path, wav.path);
      final info = (await readWavInfo(take.session.wav))!;
      expect(info.dataLength, 48000);
      // i due tratti, uno dopo l'altro, senza niente in mezzo
      final back = await readWavRange(
        take.session.wav,
        info,
        Duration.zero,
        sec(1.5),
      );
      expect(
        back,
        Int16List.fromList([
          ...Int16List.view(tone(1).buffer),
          ...Int16List.view(tone(0.5, amp: 4000).buffer),
        ]),
      );
      await take.live?.close();
      await take.session.delete();
      expect(fake.calls, isEmpty);
      rec.dispose();
    });

    test('si può perdere il microfono più volte', () async {
      final raw = FakeRaw();
      final rec = recorder(FakeRecord(), raw);
      await rec.start(target(), course: 'Corso');
      for (var i = 0; i < 3; i++) {
        raw.ctrl!.add(tone(0.5));
        await raw.ctrl!.close();
        await settle();
        expect(rec.micLost, isTrue);
        await rec.resume();
        expect(rec.paused, isFalse);
      }
      expect(rec.elapsed, sec(1.5));
      final take = await rec.stop();
      expect(take!.duration, sec(1.5));
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('il grezzo non riparte: si continua con record, senza cambiare '
        'formato', () async {
      final fake = FakeRecord();
      final raw = FakeRaw();
      final rec = recorder(fake, raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await raw.ctrl!.close();
      await settle();
      raw.failStart = true;
      await rec.resume();
      expect(rec.paused, isFalse);
      expect(fake.calls, ['startStream', 'onStateChanged']);
      fake.pcm.add(tone(0.5));
      await settle();
      expect(rec.elapsed, sec(1.5));
      await rec.pause();
      await rec.resume();
      expect(fake.calls, containsAll(['pause', 'resume']));
      final take = await rec.stop();
      expect(take!.duration, sec(1.5));
      expect(fake.calls, contains('stop'));
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('non riparte niente: resta in pausa con il motivo, si riprova o si '
        'salva, e lo stop non chiama il plugin', () async {
      final fake = _FailingRecord();
      final raw = FakeRaw();
      final rec = recorder(fake, raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await raw.ctrl!.close();
      await settle();
      raw.failStart = true;
      await rec.resume();
      expect(rec.paused, isTrue);
      expect(rec.micLost, isTrue);
      expect(rec.writeError, contains('non è ripartita'));
      // un secondo tentativo, con il microfono tornato
      raw.failStart = false;
      await rec.resume();
      expect(rec.paused, isFalse);
      expect(rec.writeError, isNull);
      raw.ctrl!.add(tone(0.5));
      await settle();
      await raw.ctrl!.close();
      await settle();
      raw.failStart = true;
      await rec.resume();
      expect(rec.paused, isTrue);
      final take = await rec.stop();
      expect(take!.duration, sec(1.5));
      expect(fake.calls, isNot(contains('stop')));
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test(
      'dopo un errore di scrittura il microfono perso non si riprende',
      () async {
        final raw = FakeRaw();
        final rec = recorder(FakeRecord(), raw);
        await rec.start(target(), course: 'Corso');
        raw.ctrl!.add(tone(1));
        await settle();
        rec.writeError = 'Scrittura dell\'audio non riuscita: disco pieno';
        await raw.ctrl!.close();
        await settle();
        expect(rec.micLost, isFalse);
        expect(rec.writeError, contains('disco pieno'));
        await rec.resume();
        expect(rec.paused, isTrue);
        expect(raw.starts, 1);
        final take = await rec.stop();
        await take!.live?.close();
        await take.session.delete();
        rec.dispose();
      },
    );

    test('«Salva» mentre la ripresa è in corso: una registrazione sola, '
        'tutto chiuso', () async {
      final fake = FakeRecord();
      final raw = FakeRaw();
      final rec = recorder(fake, raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await raw.ctrl!.close();
      await settle();
      final gate = raw.startGate = Completer<void>();
      final resuming = rec.resume();
      await settle();
      await settle();
      final stopping = rec.stop();
      await settle();
      gate.complete();
      await resuming;
      final take = await stopping;
      expect(take!.duration, sec(1));
      expect(rec.active, isFalse);
      expect(raw.ctrl!.isClosed, isTrue);
      expect(fake.calls, isEmpty);
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test(
      '«Salva» con il plugin che non risponde mai alla ripresa: si salva '
      'entro il limite, e la risposta tardiva non tiene il microfono',
      () async {
        final fake = _SlowRecord();
        final raw = FakeRaw();
        final rec = recorder(fake, raw)
          ..stopWaitsForReopen = const Duration(milliseconds: 60);
        await rec.start(target(), course: 'Corso');
        raw.ctrl!.add(tone(1));
        await raw.ctrl!.close();
        await settle();
        raw.failStart = true;
        fake.gate = Completer<void>();
        unawaited(rec.resume());
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(rec.reopening, isTrue);
        final take = await rec.stop().timeout(const Duration(seconds: 5));
        expect(take!.duration, sec(1));
        expect(rec.active, isFalse);
        expect(fake.calls, ['startStream']);
        // risponde dopo: il plugin si ferma e nessuno lo ascolta
        fake.gate!.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(fake.calls, ['startStream', 'stop']);
        expect(rec.active, isFalse);
        expect(rec.writeError, isNot(contains('tentativo')));
        await take.live?.close();
        await take.session.delete();
        rec.dispose();
      },
    );

    test(
      'il plugin non risponde mai: la ripresa finisce da sola con il motivo, '
      'e si può riprovare',
      () async {
        final fake = _SlowRecord();
        final raw = FakeRaw();
        final rec = recorder(fake, raw)
          ..reopenRecordLimit = const Duration(milliseconds: 30);
        await rec.start(target(), course: 'Corso');
        raw.ctrl!.add(tone(1));
        await raw.ctrl!.close();
        await settle();
        raw.failStart = true;
        fake.gate = Completer<void>();
        final changes = <bool>[];
        rec.addListener(() => changes.add(rec.reopening));
        await rec.resume().timeout(const Duration(seconds: 5));
        expect(rec.reopening, isFalse);
        expect(changes.first, isTrue);
        expect(changes.last, isFalse);
        expect(rec.paused, isTrue);
        expect(rec.reopenFailures, 1);
        expect(rec.writeError, contains('tentativo 1'));
        // la seconda volta il messaggio cambia: non sembra che non sia successo
        // niente
        await rec.resume().timeout(const Duration(seconds: 5));
        expect(rec.reopenFailures, 2);
        expect(rec.writeError, contains('tentativo 2'));
        // arriva la risposta del primo tentativo: nessun microfono preso per
        // sbaglio se poi la ripresa è andata col grezzo
        raw.failStart = false;
        await rec.resume().timeout(const Duration(seconds: 5));
        expect(rec.paused, isFalse);
        expect(rec.writeError, isNull);
        fake.gate!.complete();
        await settle();
        await settle();
        final take = await rec.stop();
        await take!.live?.close();
        await take.session.delete();
        rec.dispose();
      },
    );

    test(
      '«Salva» con il grezzo che non risponde alla ripresa: entro il limite, '
      'e il flusso che arriva tardi si chiude',
      () async {
        final fake = FakeRecord();
        final raw = FakeRaw();
        final rec = recorder(fake, raw)
          ..stopWaitsForReopen = const Duration(milliseconds: 40);
        await rec.start(target(), course: 'Corso');
        raw.ctrl!.add(tone(1));
        await raw.ctrl!.close();
        await settle();
        final gate = raw.startGate = Completer<void>();
        unawaited(rec.resume());
        await settle();
        final take = await rec.stop().timeout(const Duration(seconds: 5));
        expect(rec.active, isFalse);
        gate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(raw.ctrl!.isClosed, isTrue);
        expect(rec.active, isFalse);
        expect(fake.calls, isEmpty);
        await take!.live?.close();
        await take.session.delete();
        rec.dispose();
      },
    );

    test('fuori dal microfono grezzo un flusso finito resta come prima: niente '
        'ripresa', () async {
      final fake = FakeRecord();
      final rec = recorder(fake, null);
      await rec.start(target(), course: 'Corso');
      fake.pcm.add(tone(1));
      await fake.pcm.close();
      await settle();
      expect(rec.paused, isTrue);
      expect(rec.micLost, isFalse);
      expect(rec.writeError, contains('Il microfono si è fermato'));
      fake.calls.clear();
      await rec.resume();
      expect(rec.paused, isTrue);
      expect(fake.calls, isEmpty);
      final take = await rec.stop();
      await take!.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('scrittura non riuscita mentre si riprende: resta in pausa e il '
        'microfono si rispegne', () async {
      final raw = FakeRaw();
      final rec = recorder(FakeRecord(), raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await settle();
      await rec.pause();
      raw.calls.clear();
      raw.duringResume = () => rec.writeError = 'Scrittura non riuscita';
      await rec.resume();
      expect(rec.paused, isTrue);
      expect(raw.calls, ['resume', 'pause']);
      raw.duringResume = null;
      final take = await rec.stop();
      await take!.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('microfono perso proprio mentre si riprende: non sembra in '
        'registrazione', () async {
      final raw = FakeRaw();
      final rec = recorder(FakeRecord(), raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await settle();
      await rec.pause();
      final old = raw.ctrl!;
      raw.duringResume = () => unawaited(old.close());
      await rec.resume();
      await settle();
      expect(rec.paused, isTrue);
      expect(rec.micLost, isTrue);
      raw.duringResume = null;
      final take = await rec.stop();
      await take!.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('la ripresa non riesce: resta in pausa, si può salvare', () async {
      final raw = FakeRaw()..failResume = true;
      final rec = recorder(FakeRecord(), raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await settle();
      await rec.pause();
      await rec.resume();
      expect(rec.paused, isTrue);
      expect(rec.writeError, contains('non è ripartita'));
      expect(rec.micLost, isTrue);
      final take = await rec.stop();
      expect(take!.duration, sec(1));
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('la ripresa non riesce e poi «Riprendi» di nuovo: cattura nuova, '
        'stesso file', () async {
      final raw = FakeRaw()..failResume = true;
      final rec = recorder(FakeRecord(), raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await settle();
      await rec.pause();
      await rec.resume();
      expect(rec.paused, isTrue);
      await rec.resume();
      expect(rec.paused, isFalse);
      expect(rec.writeError, isNull);
      expect(raw.starts, 2);
      raw.ctrl!.add(tone(0.5));
      await settle();
      final take = await rec.stop();
      expect(take!.duration, sec(1.5));
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('il registro dice quale percorso e cosa è arrivato', () async {
      final raw = FakeRaw();
      final rec = recorder(FakeRecord(), raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      raw.ctrl!.add(Uint8List(32000));
      await settle();
      final take = await rec.stop();
      await take!.live?.close();
      await take.session.delete();
      final log = await ErrorLog.read();
      expect(log, contains('Microfono'));
      expect(log, contains('grezzo finto'));
      expect(log, contains('2.0 s'));
      // metà campioni a zero, più gli zeri del seno
      expect(
        RegExp(r'zeri esatti 5\d\.\d%').hasMatch(log),
        isTrue,
        reason: log,
      );
      rec.dispose();
    });

    test('audio che arriva prima della risposta a «resume»: non si perde '
        '(su Windows il primo audio può precederla)', () async {
      final raw = FakeRaw();
      final rec = recorder(FakeRecord(), raw);
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await settle();
      await rec.pause();
      raw.beforeResumeReply = tone(0.25);
      await rec.resume();
      expect(rec.paused, isFalse);
      expect(rec.elapsed, sec(1.25));
      // in pausa invece si scarta ancora
      await rec.pause();
      raw.ctrl!.add(tone(0.5));
      await settle();
      expect(rec.elapsed, sec(1.25));
      final take = await rec.stop();
      await take!.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('mentre si ferma, pausa e ripresa (icona, riquadro) non chiamano '
        'niente', () async {
      final fake = FakeRecord();
      final raw = FakeRaw();
      final controls = _GatedControls();
      final rec = LectureRecorder(
        recorder: () => fake,
        workDir: () async => Directory(p.join(tmp.path, 'lavoro')),
        controls: () => controls,
        rawMic: () => raw,
      );
      await rec.start(target(), course: 'Corso');
      raw.ctrl!.add(tone(1));
      await settle();
      final stopping = rec.stop();
      // `_stopTake` è fermo su _bg.stop(): il microfono è già chiuso e la fase
      // è ancora attiva
      await controls.stopping.future;
      expect(rec.active, isTrue);
      await rec.pause();
      expect(rec.paused, isFalse);
      await rec.resume();
      rec.command(RecorderCommand.toggle);
      await settle();
      controls.release.complete();
      final take = await stopping;
      expect(take!.duration, sec(1));
      expect(fake.calls, isEmpty);
      expect(raw.calls, ['start', 'stop']);
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test(
      'prima registrazione col ripiego, la seconda riprova il grezzo',
      () async {
        final fake = FakeRecord();
        final raws = [FakeRaw(failStart: true), FakeRaw()];
        var i = 0;
        final rec = LectureRecorder(
          recorder: () => fake,
          workDir: () async => Directory(p.join(tmp.path, 'lavoro')),
          controls: () => const NoBackgroundControls(),
          rawMic: () => raws[i++],
        );
        await rec.start(target(), course: 'Corso');
        expect(fake.calls, contains('startStream'));
        var take = await rec.stop();
        await take!.live?.close();
        await take.session.delete();
        fake.calls.clear();
        await rec.start(target(), course: 'Corso');
        expect(fake.calls, isEmpty);
        raws[1].ctrl!.add(tone(1));
        await settle();
        expect(rec.elapsed, sec(1));
        take = await rec.stop();
        await take!.live?.close();
        await take.session.delete();
        rec.dispose();
      },
    );
  });

  group('ripiego su record', () {
    Future<void> usesRecord(FakeRaw raw) async {
      final fake = FakeRecord();
      final rec = recorder(fake, raw);
      await rec.start(target(), course: 'Corso');
      expect(raw.calls, ['start']);
      expect(fake.calls, containsAll(['setOnConfigChanged', 'startStream']));
      fake.pcm.add(tone(1));
      await settle();
      expect(rec.elapsed, sec(1));
      await rec.pause();
      await rec.resume();
      final take = await rec.stop();
      expect(take!.duration, sec(1));
      expect(fake.calls, containsAll(['pause', 'resume', 'stop']));
      // il microfono grezzo non si chiama più
      expect(raw.calls, ['start']);
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    }

    test('il grezzo non parte', () => usesRecord(FakeRaw(failStart: true)));

    test('il grezzo lancia', () => usesRecord(FakeRaw(throwStart: true)));

    test('il canale non c\'è (WindowsRawMic vero, nessun nativo)', () async {
      final fake = FakeRecord();
      final raw = WindowsRawMic(environment: const {});
      final rec = recorder(fake, raw);
      await rec.start(target(), course: 'Corso');
      expect(fake.calls, contains('startStream'));
      expect(raw.status, contains('percorso normale'));
      fake.pcm.add(tone(1));
      await settle();
      expect(rec.elapsed, sec(1));
      final take = await rec.stop();
      expect(take!.duration, sec(1));
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('permesso negato: lo stesso messaggio di prima, grezzo mai '
        'avviato', () async {
      final fake = FakeRecord()..permission = false;
      final raw = FakeRaw();
      final rec = recorder(fake, raw);
      await expectLater(
        rec.start(target(), course: 'Corso'),
        throwsA(
          isA<RecorderException>().having(
            (e) => e.message,
            'messaggio',
            'Permesso del microfono negato: abilitalo nelle impostazioni del '
                'sistema (App → UniNotes → Autorizzazioni).',
          ),
        ),
      );
      expect(raw.calls, isEmpty);
      rec.dispose();
    });

    test('anche il ripiego non parte (microfono negato da Windows): lo stesso '
        'errore di prima, nessun file di lavoro', () async {
      final fake = _FailingRecord();
      final rec = recorder(fake, FakeRaw(failStart: true));
      await expectLater(
        rec.start(target(), course: 'Corso'),
        throwsA(
          isA<RecorderException>().having(
            (e) => e.message,
            'messaggio',
            startsWith('Impossibile avviare la registrazione:'),
          ),
        ),
      );
      expect(rec.active, isFalse);
      final wavs = Directory(p.join(tmp.path, 'lavoro'))
          .listSync()
          .where((f) => f.path.endsWith('.wav'));
      expect(wavs, isEmpty);
      rec.dispose();
    });
  });

  group('solo su Windows', () {
    late List<MethodCall> calls;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(kRawMicChannelName);

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        return {'ok': true};
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('telefoni e Mac non hanno il microfono grezzo', () {
      expect(rawMicForPlatform(windows: false), isNull);
      expect(rawMicForPlatform(windows: true), isA<WindowsRawMic>());
    });

    test('una registrazione fuori da Windows non chiama il canale', () async {
      final fake = FakeRecord();
      final rec = LectureRecorder(
        recorder: () => fake,
        workDir: () async => Directory(p.join(tmp.path, 'lavoro')),
        controls: () => const NoBackgroundControls(),
        rawMic: () => rawMicForPlatform(windows: false),
      );
      await rec.start(target(), course: 'Corso');
      fake.pcm.add(tone(1));
      await settle();
      await rec.pause();
      await rec.resume();
      final take = await rec.stop();
      await take!.live?.close();
      await take.session.delete();
      expect(calls, isEmpty);
      expect(fake.calls, contains('startStream'));
      rec.dispose();
    });

    test('un registratore finto non tocca mai il canale vero', () async {
      final fake = FakeRecord();
      final rec = LectureRecorder(
        recorder: () => fake,
        workDir: () async => Directory(p.join(tmp.path, 'lavoro')),
        controls: () => const NoBackgroundControls(),
      );
      await rec.start(target(), course: 'Corso');
      final take = await rec.stop();
      await take!.live?.close();
      await take.session.delete();
      expect(calls, isEmpty);
      rec.dispose();
    });

    test('la schermata dice che si può riprendere solo se si può', () {
      final src = File('lib/features/notes/recorder_screen.dart')
          .readAsStringSync();
      expect(src, contains('_rec.micLost'));
      expect(src, contains('premi «Riprendi» per continuare'));
    });

    test('il percorso del plugin non cambia: stessa configurazione', () {
      final src = File('lib/features/notes/lecture_recorder.dart')
          .readAsStringSync();
      expect(src, contains('noiseSuppress: true'));
      expect(src, contains('encoder: AudioEncoder.pcm16bits'));
      expect(
        src,
        contains(
          'rawMic ?? (recorder == null ? rawMicForPlatform : _noRawMic)',
        ),
      );
      final raw = File('lib/features/notes/recorder/raw_mic.dart')
          .readAsStringSync();
      expect(raw, contains('(windows ?? Platform.isWindows)'));
    });
  });

  group('WindowsRawMic e il canale', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(kRawMicChannelName);
    const codec = StandardMethodCodec();

    Future<void> fromNative(String method, Map<String, Object?> args) async {
      await messenger.handlePlatformMessage(
        kRawMicChannelName,
        codec.encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );
    }

    int sessionOf(MethodCall c) => (c.arguments as Map)['session'] as int;

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('disattivato con la variabile d\'ambiente: il canale non si '
        'chiama', () async {
      var called = false;
      messenger.setMockMethodCallHandler(channel, (c) async {
        called = true;
        return null;
      });
      final mic = WindowsRawMic(environment: const {kRawMicOffVariable: '1'});
      expect(await mic.start(), isNull);
      expect(called, isFalse);
      expect(mic.status, contains(kRawMicOffVariable));
    });

    for (final (rawSupported, text) in [
      (0, 'falso'),
      (-1, 'RawProcessingSupported assente'),
      (1, 'avvio non riuscito'),
    ]) {
      test('ok falso (RawProcessingSupported $rawSupported): null e il motivo '
          'nello stato', () async {
        messenger.setMockMethodCallHandler(
          channel,
          (c) async => {
            'ok': false,
            'hr': -2147483647,
            'rawSupported': rawSupported,
          },
        );
        final mic = WindowsRawMic(environment: const {});
        expect(await mic.start(), isNull);
        expect(mic.status, contains('percorso normale'));
        expect(mic.status, contains(text));
        expect(mic.status, contains('0x80000001'));
      });
    }

    test('lo stream non consegna audio: null, record parte, si dice perché e '
        'la proprietà letta', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (c) async => {'ok': false, 'hr': kRawMicNoAudioHr, 'rawSupported': 1},
      );
      final fake = FakeRecord();
      final mic = WindowsRawMic(environment: const {});
      final rec = recorder(fake, mic);
      await rec.start(target(), course: 'Corso');
      expect(fake.calls, contains('startStream'));
      expect(mic.status, contains('non consegna audio'));
      expect(mic.status, contains('0x800705b4'));
      expect(mic.status, contains('RawProcessingSupported sì'));
      fake.pcm.add(tone(1));
      await settle();
      expect(rec.elapsed, sec(1));
      final take = await rec.stop();
      await take!.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('nessun pacchetto a metà registrazione: come un microfono perso, '
        'l\'audio resta e «Riprendi» continua nello stesso WAV', () async {
      late int session;
      messenger.setMockMethodCallHandler(channel, (c) async {
        session = sessionOf(c);
        return c.method == 'start' ? {'ok': true, 'hr': 0} : null;
      });
      final mics = <WindowsRawMic>[];
      final rec = LectureRecorder(
        recorder: FakeRecord.new,
        workDir: () async => Directory(p.join(tmp.path, 'lavoro')),
        controls: () => const NoBackgroundControls(),
        rawMic: () {
          final m = WindowsRawMic(environment: const {});
          mics.add(m);
          return m;
        },
      );
      await rec.start(target(), course: 'Corso');
      await fromNative('pcm', {'session': session, 'data': tone(1)});
      await fromNative('ended', {
        'session': session,
        'hr': kRawMicNoAudioHr,
        'restarts': 1,
      });
      await settle();
      expect(rec.paused, isTrue);
      expect(rec.micLost, isTrue);
      expect(rec.writeError, contains('Il microfono si è fermato'));
      expect(mics.single.status, contains('mancanza di audio'));
      expect(mics.single.status, contains('riavvii del flusso 1'));
      final log = await ErrorLog.read();
      expect(log, contains('mancanza di audio'));

      await rec.resume();
      expect(rec.paused, isFalse);
      expect(mics.length, 2);
      await fromNative('pcm', {'session': session, 'data': tone(0.5)});
      await settle();
      expect(rec.elapsed, sec(1.5));
      final stopping = rec.stop();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await fromNative('ended', {'session': session, 'hr': 0});
      final take = await stopping;
      expect(take!.duration, sec(1.5));
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });

    test('proprietà assente ma stream partito: lo stato lo dice', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (c) async => c.method == 'start'
            ? {'ok': true, 'hr': 0, 'rawSupported': -1, 'effects': -1}
            : null,
      );
      final mic = WindowsRawMic(environment: const {});
      final stream = await mic.start();
      stream!.listen((_) {});
      expect(mic.status, contains('RawProcessingSupported assente'));
      expect(mic.status, contains('Windows non lo dice'));
    });

    test('«ended» prima della risposta a «start» (Windows): il motivo non si '
        'cancella', () async {
      messenger.setMockMethodCallHandler(channel, (c) async {
        if (c.method == 'start') {
          await fromNative('pcm', {
            'session': sessionOf(c),
            'data': Uint8List.fromList([1, 2]),
          });
          await fromNative('ended', {
            'session': sessionOf(c),
            'hr': -2004287484,
          });
          return {'ok': true, 'hr': 0, 'rawSupported': 1};
        }
        return null;
      });
      final mic = WindowsRawMic(environment: const {});
      final stream = await mic.start();
      expect(mic.status, contains('grezzo'));
      expect(mic.status, contains('fine per errore'));
      expect(mic.status, contains('0x88890004'));
      final got = <int>[];
      final done = Completer<void>();
      stream!.listen((d) => got.addAll(d), onDone: done.complete);
      await done.future;
      expect(got, [1, 2]);
      await mic.stop();
    });

    test('«ended» prima di una risposta negativa: si ripiega e resta il '
        'motivo', () async {
      messenger.setMockMethodCallHandler(channel, (c) async {
        await fromNative('ended', {
          'session': sessionOf(c),
          'hr': kRawMicNoAudioHr,
        });
        return {'ok': false, 'hr': kRawMicNoAudioHr, 'rawSupported': 1};
      });
      final mic = WindowsRawMic(environment: const {});
      expect(await mic.start(), isNull);
      expect(mic.status, contains('percorso normale'));
      expect(mic.status, contains('non consegna audio'));
      // una riga sensata: un avvio non riuscito non ha una «fine»
      expect(mic.status, isNot(contains('; fine')));
    });

    test('«ended» dopo una risposta negativa: la riga non cambia', () async {
      late int session;
      messenger.setMockMethodCallHandler(channel, (c) async {
        session = sessionOf(c);
        return {'ok': false, 'hr': kRawMicNoAudioHr, 'rawSupported': 1};
      });
      final mic = WindowsRawMic(environment: const {});
      expect(await mic.start(), isNull);
      final status = mic.status;
      await fromNative('ended', {'session': session, 'hr': kRawMicNoAudioHr});
      expect(mic.status, status);
      expect(mic.status, isNot(contains('; fine')));
    });

    test('uno stream senza pacchetti non pesa sulla registrazione dopo: si '
        'riprova il grezzo, che può partire', () async {
      var starts = 0;
      Object? answer = {'ok': false, 'hr': kRawMicNoAudioHr, 'rawSupported': 1};
      messenger.setMockMethodCallHandler(channel, (c) async {
        if (c.method == 'start') starts++;
        return c.method == 'start' ? answer : null;
      });
      final first = WindowsRawMic(environment: const {});
      expect(await first.start(), isNull);
      expect(first.status, contains('non consegna audio'));
      answer = {'ok': true, 'hr': 0, 'rawSupported': 1};
      final next = WindowsRawMic(environment: const {});
      final stream = await next.start();
      expect(stream, isNotNull);
      expect(starts, 2);
      expect(next.status, contains('grezzo'));
      stream!.listen((_) {});
    });

    test('risposta tardiva dopo il tempo massimo all\'avvio: ignorata, nessun '
        'audio dopo il ripiego', () async {
      final tardy = Completer<Map<String, Object?>>();
      late int session;
      messenger.setMockMethodCallHandler(channel, (c) async {
        session = sessionOf(c);
        return c.method == 'start' ? tardy.future : null;
      });
      final mic = WindowsRawMic(
        startTimeout: const Duration(milliseconds: 20),
        environment: const {},
      );
      expect(await mic.start(), isNull);
      final status = mic.status;
      expect(status, contains('percorso normale'));
      tardy.complete({'ok': true, 'hr': 0, 'rawSupported': 1});
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await fromNative('pcm', {
        'session': session,
        'data': Uint8List.fromList([1, 2]),
      });
      await fromNative('ended', {'session': session, 'hr': 0});
      expect(mic.status, status);
      await mic.stop();
    });

    test(
      'lo stop ha un limite solo, anche se il nativo risponde tardi',
      () async {
        messenger.setMockMethodCallHandler(channel, (c) async {
          if (c.method == 'start') return {'ok': true, 'hr': 0};
          // risposta a quasi tutto il limite, poi «ended» non arriva
          await Future<void>.delayed(const Duration(milliseconds: 500));
          return null;
        });
        final mic = WindowsRawMic(
          stepTimeout: const Duration(milliseconds: 700),
          environment: const {},
        );
        final stream = await mic.start();
        stream!.listen((_) {});
        final watch = Stopwatch()..start();
        await mic.stop();
        watch.stop();
        expect(
          watch.elapsed,
          greaterThanOrEqualTo(const Duration(milliseconds: 650)),
        );
        // con limiti in fila sarebbero 1200 ms
        expect(watch.elapsed, lessThan(const Duration(milliseconds: 1100)));
        expect(mic.status, contains('senza risposta'));
      },
    );

    test(
      'nessuna risposta all\'avvio: si ripiega e il nativo si ferma',
      () async {
        final seen = <String>[];
        messenger.setMockMethodCallHandler(channel, (c) async {
          seen.add(c.method);
          if (c.method == 'start') await Completer<void>().future;
          return null;
        });
        final mic = WindowsRawMic(
          startTimeout: const Duration(milliseconds: 20),
          environment: const {},
        );
        expect(await mic.start(), isNull);
        expect(seen, ['start', 'stop']);
      },
    );

    test('audio, sessioni vecchie ignorate, stato con il formato', () async {
      late int session;
      messenger.setMockMethodCallHandler(channel, (c) async {
        session = sessionOf(c);
        return {
          'ok': true,
          'hr': 0,
          'rawSupported': 1,
          'rate': 48000,
          'channels': 2,
          'bits': 32,
          'float': true,
          'effects': 0,
        };
      });
      final mic = WindowsRawMic(environment: const {});
      final stream = await mic.start();
      expect(stream, isNotNull);
      expect(mic.status, contains('grezzo (WASAPI RAW): 48000 Hz, 2 canali'));
      expect(mic.status, contains('effetti attivi sul flusso: 0'));
      final got = <int>[];
      final done = Completer<void>();
      stream!.listen((d) => got.addAll(d), onDone: done.complete);
      await fromNative('pcm', {
        'session': session,
        'data': Uint8List.fromList([1, 2]),
      });
      await fromNative('pcm', {
        'session': session + 100,
        'data': Uint8List.fromList([9, 9]),
      });
      await fromNative('ended', {'session': session, 'hr': 0});
      await done.future;
      expect(got, [1, 2]);
    });

    test('lo stop finisce solo dopo l\'audio rimasto e «ended», nell\'ordine '
        'in cui arrivano', () async {
      late int session;
      messenger.setMockMethodCallHandler(channel, (c) async {
        session = sessionOf(c);
        switch (c.method) {
          case 'start':
            return {'ok': true, 'hr': 0};
          case 'stop':
            // risponde subito; il resto dell'audio arriva dopo
            unawaited(() async {
              await Future<void>.delayed(const Duration(milliseconds: 20));
              await fromNative('pcm', {
                'session': session,
                'data': Uint8List.fromList([3, 4]),
              });
              await Future<void>.delayed(const Duration(milliseconds: 20));
              await fromNative('pcm', {
                'session': session,
                'data': Uint8List.fromList([5, 6]),
              });
              await fromNative('ended', {
                'session': session,
                'hr': 0,
                'discontinuities': 2,
                'gapFrames': 480,
                'silentFrames': 0,
              });
            }());
        }
        return null;
      });
      final mic = WindowsRawMic(environment: const {});
      final stream = await mic.start();
      final got = <int>[];
      var closed = false;
      stream!.listen((d) => got.addAll(d), onDone: () => closed = true);
      await mic.stop();
      expect(got, [3, 4, 5, 6]);
      expect(closed, isTrue);
      expect(mic.status, contains('discontinuità 2'));
      expect(mic.status, contains('frame persi riempiti di silenzio 480'));
    });

    test(
      'stop senza «ended» dal nativo: nessun blocco, flusso chiuso',
      () async {
        messenger.setMockMethodCallHandler(channel, (c) async {
          return c.method == 'start' ? {'ok': true, 'hr': 0} : null;
        });
        final mic = WindowsRawMic(
          stepTimeout: const Duration(milliseconds: 30),
          environment: const {},
        );
        final stream = await mic.start();
        var closed = false;
        stream!.listen((_) {}, onDone: () => closed = true);
        await mic.stop();
        expect(closed, isTrue);
        expect(mic.status, contains('senza risposta'));
        // una seconda volta non chiama e non blocca
        await mic.stop();
      },
    );

    test('errore del dispositivo a metà: il flusso finisce con il motivo nello '
        'stato, lo stop non aspetta più', () async {
      late int session;
      messenger.setMockMethodCallHandler(channel, (c) async {
        session = sessionOf(c);
        return c.method == 'start' ? {'ok': true, 'hr': 0} : null;
      });
      final mic = WindowsRawMic(environment: const {});
      final stream = await mic.start();
      final done = Completer<void>();
      stream!.listen((_) {}, onDone: done.complete);
      // AUDCLNT_E_DEVICE_INVALIDATED
      await fromNative('ended', {'session': session, 'hr': -2004287484});
      await done.future;
      expect(mic.status, contains('fine per errore'));
      expect(mic.status, contains('0x88890004'));
      await mic.pause();
      await expectLater(mic.resume(), throwsStateError);
      await mic.stop();
    });

    test('pausa e ripresa arrivano al nativo; una ripresa rifiutata '
        'lancia', () async {
      final seen = <String>[];
      messenger.setMockMethodCallHandler(channel, (c) async {
        seen.add(c.method);
        if (c.method == 'resume') {
          throw PlatformException(code: 'microfono');
        }
        return c.method == 'start' ? {'ok': true, 'hr': 0} : null;
      });
      final mic = WindowsRawMic(
        stepTimeout: const Duration(milliseconds: 30),
        environment: const {},
      );
      final stream = await mic.start();
      stream!.listen((_) {});
      await mic.pause();
      await expectLater(mic.resume(), throwsA(isA<PlatformException>()));
      expect(seen, ['start', 'pause', 'resume']);
    });

    test('dal registratore: audio e stop passando dal canale', () async {
      late int session;
      messenger.setMockMethodCallHandler(channel, (c) async {
        session = sessionOf(c);
        if (c.method == 'start') {
          return {'ok': true, 'hr': 0, 'rawSupported': 1};
        }
        if (c.method == 'stop') {
          unawaited(() async {
            await fromNative('pcm', {'session': session, 'data': tone(0.5)});
            await fromNative('ended', {'session': session, 'hr': 0});
          }());
        }
        return null;
      });
      final fake = FakeRecord();
      final rec = recorder(fake, WindowsRawMic(environment: const {}));
      await rec.start(target(), course: 'Corso');
      await fromNative('pcm', {'session': session, 'data': tone(1)});
      await settle();
      expect(rec.elapsed, sec(1));
      await rec.pause();
      await rec.resume();
      final take = await rec.stop();
      expect(take!.duration, sec(1.5));
      expect(fake.calls, isEmpty);
      await take.live?.close();
      await take.session.delete();
      rec.dispose();
    });
  });

  group('rawMicStuckNote', () {
    test('microfono muto dal tasto: i secondi nel registro', () {
      expect(
        rawMicStuckNote({'stuckAllSeconds': 31.25, 'stuckAnySeconds': 31.25}),
        ', bloccati 31.3 s',
      );
    });

    test('un canale solo: si distingue', () {
      expect(
        rawMicStuckNote({'stuckAllSeconds': 0.0, 'stuckAnySeconds': 4.0}),
        ', bloccati 0.0 s (un canale solo 4.0 s)',
      );
    });

    test('dal nativo arriva nella riga finale', () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel(kRawMicChannelName);
      late int session;
      messenger.setMockMethodCallHandler(channel, (c) async {
        session = (c.arguments as Map)['session'] as int;
        return c.method == 'start' ? {'ok': true, 'hr': 0} : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final mic = WindowsRawMic(environment: const {});
      final stream = await mic.start();
      stream!.listen((_) {});
      await messenger.handlePlatformMessage(
        kRawMicChannelName,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('ended', {
            'session': session,
            'hr': 0,
            'stuckAllSeconds': 2.5,
            'stuckAnySeconds': 2.5,
          }),
        ),
        (_) {},
      );
      expect(mic.status, contains('bloccati 2.5 s'));
    });
  });

  group('rawMicChannelsNote', () {
    test('canale invertito: si vede dal registro', () {
      final note = rawMicChannelsNote({
        'channels': 2,
        'channelRms': [-30.25, -30.5],
        'channelCorrelation': [1.0, -0.98],
        'strongestChannel': 1,
        'strongestSeconds': 12.34,
        'channelSwitches': 1,
      });
      expect(note, contains('canali: 2'));
      expect(note, contains('RMS -30.25 / -30.50 dBFS'));
      expect(note, contains('correlazione col primo -0.98'));
      expect(note, contains('canale più forte (n. 2) da solo per 12.3 s'));
    });

    test('canali normali: sempre la media', () {
      final note = rawMicChannelsNote({
        'channels': 2,
        'channelRms': [-30.0, -30.0],
        'channelCorrelation': [1.0, 0.95],
        'strongestChannel': -1,
        'strongestSeconds': 0.0,
        'channelSwitches': 0,
      });
      expect(note, contains('sempre la media dei canali'));
    });

    test('un canale, o nessun dato', () {
      expect(rawMicChannelsNote({'channels': 1}), contains('canali: 1'));
      expect(rawMicChannelsNote({}), isEmpty);
    });
  });

  group('PcmLevelStats', () {
    test('zeri, livello e picco', () {
      final s = PcmLevelStats();
      expect(s.zeroPercent, 0);
      expect(s.rmsDb, -120);
      s.add(Int16List.fromList(List.filled(16000, 0)));
      s.add(Int16List.fromList(List.filled(16000, 16384)));
      expect(s.seconds, 2);
      expect(s.zeroPercent, 50);
      expect(s.peakDb, closeTo(-6.02, 0.01));
      expect(s.rmsDb, closeTo(-9.03, 0.01));
    });

    test('-32768 non diventa negativo', () {
      final s = PcmLevelStats()..add(Int16List.fromList([-32768]));
      expect(s.peakDb, closeTo(0, 0.001));
    });
  });
}

/// Notifica che si ferma su `stop`: il registratore resta a metà dello stop.
class _GatedControls extends NoBackgroundControls {
  _GatedControls();

  final stopping = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> stop() async {
    if (!stopping.isCompleted) stopping.complete();
    await release.future;
  }
}

/// `startStream` che resta in attesa finché il test non lo sblocca.
class _SlowRecord extends FakeRecord {
  Completer<void>? gate;

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    final stream = await super.startStream(config);
    await gate?.future;
    return stream;
  }
}

class _FailingRecord extends FakeRecord {
  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    throw Exception('Accesso negato');
  }
}
