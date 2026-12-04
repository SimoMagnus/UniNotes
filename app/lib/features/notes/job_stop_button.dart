import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/services/app_services.dart';
import '../../widgets/common.dart';
import 'background_jobs.dart';
import '../../core/i18n/lang.dart';

/// «Ferma» per un'operazione lunga in corso (trascrizione con Whisper o
/// Nemotron, riassunto…), dopo una conferma: il lavoro fatto finora si
/// perde, la trascrizione che c'era resta. Niente pulsante se l'operazione
/// non si può fermare o la si sta già fermando. whisper-cli si chiude
/// subito, Whisper dentro l'app e Nemotron alla fine del blocco in corso
/// (30 s di audio).
class JobStopButton extends StatelessWidget {
  const JobStopButton({super.key, required this.job, this.jobs});
  final BackgroundJob job;

  /// Elenco delle operazioni (null = quello dei servizi dell'app).
  final BackgroundJobs? jobs;

  Future<void> _stop(BuildContext context) async {
    final jobs = this.jobs ?? context.read<AppServices>().jobs;
    final ok = await confirmDialog(
      context,
      tr('Fermare «${job.title}»?', 'Stop "${job.title}"?'),
      tr(
        'Il lavoro fatto finora si perde; la trascrizione che c\'era già resta '
            'com\'era. Si può ricominciare quando si vuole.',
        'The work done so far is lost; any transcript that was already there '
            'stays as it was. You can start again whenever you like.',
      ),
    );
    if (ok && job.state == JobState.running) jobs.cancel(job);
  }

  @override
  Widget build(BuildContext context) {
    if (job.onCancel == null || job.state != JobState.running) {
      return const SizedBox.shrink();
    }
    return TextButton.icon(
      key: const Key('job-stop'),
      onPressed: job.cancelled ? null : () => _stop(context),
      icon: const Icon(Icons.stop_circle_outlined, size: 20),
      label: Text(
        job.cancelled ? tr('Mi fermo…', 'Stopping…') : tr('Ferma', 'Stop'),
      ),
    );
  }
}
