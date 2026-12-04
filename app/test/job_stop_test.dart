import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/features/notes/background_jobs.dart';
import 'package:university_notes/features/notes/job_stop_button.dart';

/// «Ferma» sulle trascrizioni in corso (6/11/2026): prima la si poteva
/// fermare solo durante il download dei modelli.
void main() {
  Future<void> pump(WidgetTester t, BackgroundJobs jobs, BackgroundJob job) =>
      t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: JobStopButton(job: job, jobs: jobs),
          ),
        ),
      );

  testWidgets('si ferma dopo la conferma', (t) async {
    final jobs = BackgroundJobs();
    final stop = Completer<void>();
    final job = jobs.start('Trascrizione con Whisper', (report) async {
      await stop.future;
      throw Exception('annullata');
    }, onCancel: () => stop.complete());
    await pump(t, jobs, job);
    expect(find.text('Ferma'), findsOneWidget);

    // «Annulla» nella finestra: la trascrizione continua
    await t.tap(find.text('Ferma'));
    await t.pumpAndSettle();
    await t.tap(find.text('Annulla'));
    await t.pumpAndSettle();
    expect(job.cancelled, isFalse);

    await t.tap(find.text('Ferma'));
    await t.pumpAndSettle();
    await t.tap(find.text('Conferma'));
    await t.pumpAndSettle();
    expect(job.cancelled, isTrue);
    await job.done;
    expect(job.state, JobState.failed);
  });

  testWidgets('niente pulsante se l\'operazione non si può fermare', (t) async {
    final jobs = BackgroundJobs();
    final end = Completer<String?>();
    final job = jobs.start('Riassunto', (report) => end.future);
    await pump(t, jobs, job);
    expect(find.byKey(const Key('job-stop')), findsNothing);
    end.complete(null);
    await job.done;
  });

  test('il pulsante c\'è dove si vede l\'avanzamento', () {
    for (final f in [
      'lib/features/notes/course_notes_screen.dart',
      'lib/features/notes/recording_player_screen.dart',
    ]) {
      expect(
        File(f).readAsStringSync(),
        contains('JobStopButton(job:'),
        reason: f,
      );
    }
    // la scheda delle operazioni e la card della registrazione
    expect(
      'JobStopButton(job:'
          .allMatches(
            File('lib/features/notes/course_notes_screen.dart')
                .readAsStringSync(),
          )
          .length,
      2,
    );
  });
}
