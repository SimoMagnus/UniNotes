import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/i18n/lang.dart';
import '../../../core/services/app_services.dart';
import '../../../core/services/backup_service.dart';
import '../../../widgets/common.dart';
import '../logic/file_transfer.dart';
import '../logic/formatting.dart';
import '../widgets/async_action_button.dart';
import '../widgets/settings_card.dart';

const _maxBackupBytes = 200 * 1024 * 1024;

BackupService _backupService(BuildContext context) =>
    BackupService(context.read<AppServices>().database);

/// Ripristina un backup (JSON) dopo aver mostrato data e numero di elementi.
Future<void> restoreBackupJson(BuildContext context, String json) async {
  final service = _backupService(context);
  final info = service.inspect(json);
  final created = info.createdAt == null
      ? tr('data sconosciuta', 'unknown date')
      : formatIsoDateTime(info.createdAt!.toIso8601String());
  final ok = await confirmDialog(
    context,
    tr('Ripristinare i dati?', 'Restore your data?'),
    tr(
      'File del $created (${info.totalRows} elementi).\n\n'
          'Tutti i dati personali attuali (corsi, eventi, esami e voti, studio, '
          'libri, materiali, note, preferiti, impostazioni) verranno SOSTITUITI '
          'da quelli del file. I dati pubblici non cambiano.\n\n'
          'Consiglio: esporta prima i dati attuali.',
      'File from $created (${info.totalRows} items).\n\n'
          'All your current personal data (courses, events, exams and grades, '
          'study, books, materials, notes, favorites, settings) will be '
          'REPLACED by the data in the file. Public data does not change.\n\n'
          'Tip: export your current data first.',
    ),
  );
  if (!ok || !context.mounted) return;
  final services = context.read<AppServices>();
  final restored = await service.importJson(json);
  // percorso del backup (anche di un altro dispositivo o di nessuno): le
  // schermate non restano su quello di prima
  try {
    await services.loadProfile();
  } catch (_) {
    // profilo non leggibile: si rilegge al prossimo avvio
  }
  services.revision.bump();
  if (!context.mounted) return;
  final total = restored.values.fold(0, (a, b) => a + b);
  showSnack(
    context,
    tr('Dati ripristinati ($total elementi).', 'Data restored ($total items).'),
  );
}

/// "Esporta/importa dati": i dati personali in un file JSON e il loro
/// ripristino. Due sole caselle.
class BackupSection extends StatelessWidget {
  const BackupSection({super.key});

  Future<void> _exportJson(BuildContext context) async {
    final json = await _backupService(context).exportJson();
    final saved = await FileTransfer.saveBytes(
      dialogTitle: tr('Salva i dati', 'Save your data'),
      fileName: 'university_notes_backup_${fileStamp()}.json',
      bytes: Uint8List.fromList(utf8.encode(json)),
      mimeType: 'application/json',
      extensions: const ['json'],
    );
    if (saved != null && context.mounted) {
      showSnack(context, tr('Dati salvati: $saved', 'Data saved: $saved'));
    }
  }

  Future<void> _import(BuildContext context) async {
    final picked = await FileTransfer.pickBytes(
      dialogTitle: tr(
        'Scegli i dati esportati (.json)',
        'Choose the exported data (.json)',
      ),
      extensions: const ['json'],
      maxBytes: _maxBackupBytes,
    );
    if (picked == null || !context.mounted) return;
    final json = picked.asText();
    if (!BackupService.looksLikeBackup(json)) {
      throw BackupException(
        tr(
          'Il file non contiene dati esportati da UniNotes.',
          'The file does not contain data exported from UniNotes.',
        ),
      );
    }
    await restoreBackupJson(context, json);
  }

  @override
  Widget build(BuildContext context) {
    return SettingsCard(
      title: tr('Esporta/importa dati', 'Export/import data'),
      icon: Icons.backup_outlined,
      subtitle: tr(
        'Il file contiene i tuoi dati personali: corsi, eventi, esami e voti, '
            'sessioni di studio, libri, materiali, preferiti, note e impostazioni.',
        'The file contains your personal data: courses, events, exams and '
            'grades, study sessions, books, materials, favorites, notes and '
            'settings.',
      ),
      children: [
        ActionWrap(
          children: [
            AsyncActionButton(
              key: const Key('export-json'),
              label: tr('Esporta dati (.json)', 'Export data (.json)'),
              icon: Icons.file_download_outlined,
              filled: true,
              errorTitle: tr('Esportazione non riuscita', 'Export failed'),
              onPressed: () => _exportJson(context),
            ),
            AsyncActionButton(
              key: const Key('import-json'),
              label: tr('Importa dati (.json)', 'Import data (.json)'),
              icon: Icons.file_upload_outlined,
              errorTitle: tr('Importazione non riuscita', 'Import failed'),
              onPressed: () => _import(context),
            ),
          ],
        ),
      ],
    );
  }
}
