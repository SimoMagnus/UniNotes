import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/i18n/lang.dart';
import '../../core/feedback/app_modals.dart';
import '../../core/router/safe_pop.dart';
import '../../core/services/app_services.dart';
import 'logic/data_eraser.dart';

/// Da dove parte l'eliminazione dei dati.
enum EraseFlowMode {
  /// Impostazioni → «Elimina tutti i dati»: l'app resta installata (per
  /// toglierla si usa il sistema: l'app non ha un tasto per disinstallarsi).
  eraseOnly,

  /// Windows, disinstallazione avviata da «App installate»: il
  /// disinstallatore lancia `uninotes.exe --disinstalla` e, alla chiusura
  /// dell'app, toglie i file del programma.
  windowsUninstaller,
}

/// Impostazioni → «Elimina tutti i dati».
Future<void> eraseAllData(BuildContext context) => runEraseFlow(
  context,
  mode: EraseFlowMode.eraseOnly,
  eraser: DataEraser(context.read<AppServices>()),
);

void _exitApp() => exit(0);

/// Il flusso unico di eliminazione dei dati (due pulsanti per dialogo):
/// 1. «Elimina tutto» oppure «Scegli cosa eliminare» (elenco con spunte e
///    dimensioni);
/// 2. conferma con il riepilogo;
/// 3. eliminazione ([DataEraser]);
/// 4. chiusura dell'app (su iPhone e iPad la chiude l'utente).
///
/// L'app non si disinstalla da sola: lo fa il sistema (nella modalità
/// [EraseFlowMode.windowsUninstaller] è il disinstallatore di Windows a
/// togliere i file del programma dopo la chiusura).
Future<void> runEraseFlow(
  BuildContext context, {
  required EraseFlowMode mode,
  required DataEraser eraser,
  VoidCallback quit = _exitApp,
}) async {
  // un doppio tocco su «Elimina tutti i dati» aprirebbe due giri di dialoghi
  // (e due eliminazioni una sopra l'altra)
  // (per navigatore: una pagina nuova riparte da capo)
  final Object owner = Navigator.maybeOf(context) ?? context;
  if (_eraseRunning[owner] == true) return;
  _eraseRunning[owner] = true;
  try {
    await _runEraseFlow(context, mode: mode, eraser: eraser, quit: quit);
  } finally {
    _eraseRunning[owner] = null;
  }
}

final _eraseRunning = Expando<bool>('eliminazione in corso');

Future<void> _runEraseFlow(
  BuildContext context, {
  required EraseFlowMode mode,
  required DataEraser eraser,
  required VoidCallback quit,
}) async {
  final windows = mode == EraseFlowMode.windowsUninstaller;
  final options = await eraser.options();
  if (!context.mounted) return;
  final available = {
    for (final o in options)
      if (o.available) o.item,
  };
  final action = tr('Elimina', 'Delete');
  final all = await askTwoChoices(
    context,
    title: mode == EraseFlowMode.eraseOnly
        ? tr('Eliminare i dati?', 'Delete your data?')
        : tr('Disinstalla UniNotes', 'Uninstall UniNotes'),
    body: switch (mode) {
      EraseFlowMode.eraseOnly => tr(
        'Puoi eliminare tutti i dati dell\'app (anche quelli collegati nel '
            'cloud e nel calendario) oppure scegliere cosa eliminare.',
        'You can delete all the app data (including data linked in the cloud '
            'and in the calendar) or choose what to delete.',
      ),
      EraseFlowMode.windowsUninstaller => tr(
        'Il programma si sta disinstallando. Scegli quali dati eliminare: '
            'chiudendo questa finestra restano tutti sul PC.',
        'The program is being uninstalled. Choose which data to delete: if '
            'you close this window, all of it stays on the PC.',
      ),
    },
    no: tr('Scegli cosa eliminare', 'Choose what to delete'),
    yes: tr('Elimina tutto', 'Delete everything'),
    danger: true,
  );
  if (all == null || !context.mounted) {
    if (windows) quit();
    return;
  }
  final items = all
      ? available
      : await showAppDialog<Set<EraseItem>>(
          context: context,
          builder: (_) => EraseChecklist(options: options, action: action),
        );
  if (items == null || items.isEmpty || !context.mounted) {
    if (windows) quit();
    return;
  }
  final ok = await askTwoChoices(
    context,
    title: tr('Confermi?', 'Are you sure?'),
    body: [
      tr('Si eliminano:', 'These will be deleted:'),
      for (final o in options)
        if (items.contains(o.item))
          '• ${o.item.label}'
              '${o.bytes != null && o.bytes! > 0 ? ' (${formatBytes(o.bytes!)})' : ''}',
      tr('\nNon si può annullare.', '\nThis cannot be undone.'),
    ].join('\n'),
    no: tr('Annulla', 'Cancel'),
    yes: action,
    danger: true,
  );
  if (ok != true || !context.mounted) {
    if (windows) quit();
    return;
  }
  final EraseReport report;
  try {
    report = await runEraseWithProgress(context, eraser, items);
  } catch (e) {
    // errore a metà (cartella non leggibile…): il database può essere già
    // chiuso, quindi l'app non può restare aperta come se nulla fosse
    if (!context.mounted) {
      quit();
      return;
    }
    await _finalDialog(
      context,
      tr('Eliminazione interrotta', 'Deletion interrupted'),
      [
        tr(
          'Non tutto si è potuto eliminare: $e',
          'Not everything could be deleted: $e',
        ),
        Platform.isIOS
            ? tr(
                'Chiudi l\'app, riaprila e riprova.',
                'Close the app, reopen it and try again.',
              )
            : tr(
                'L\'app ora si chiude: riaprila e riprova.',
                'The app will now close: reopen it and try again.',
              ),
      ],
      quit,
    );
    return;
  }
  if (!context.mounted) return;
  final problems = eraseProblems(report);

  if (windows) {
    if (problems.isNotEmpty) {
      await _info(
        context,
        tr('Disinstallazione', 'Uninstall'),
        problems.join('\n\n'),
      );
    }
    quit();
    return;
  }
  await _finalDialog(context, tr('Dati eliminati', 'Data deleted'), [
    ...problems,
    Platform.isIOS
        ? tr(
            'Chiudi l\'app e riaprila per ricominciare.',
            'Close the app and reopen it to start over.',
          )
        : tr(
            'L\'app ora si chiude: riaprila per ricominciare.',
            'The app will now close: reopen it to start over.',
          ),
  ], quit);
}

/// Ultimo messaggio: dopo l'eliminazione il database è chiuso e l'app va
/// chiusa (su iPhone e iPad la chiude l'utente).
Future<void> _finalDialog(
  BuildContext context,
  String title,
  List<String> lines,
  VoidCallback quit,
) => showAppDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (c) => PopScope(
    canPop: false,
    child: AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Text(lines.join('\n\n'))),
      actions: [
        if (!Platform.isIOS)
          FilledButton(onPressed: quit, child: Text(tr('Chiudi', 'Close'))),
      ],
    ),
  ),
);

Future<void> _info(BuildContext context, String title, String text) =>
    showAppDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(text)),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('OK'),
          ),
        ],
      ),
    );

/// «Scegli cosa eliminare»: elenco con spunte e dimensioni; le voci senza
/// niente da eliminare sono spente con il motivo. Restituisce le voci
/// scelte (null = Annulla).
class EraseChecklist extends StatefulWidget {
  const EraseChecklist({
    super.key,
    required this.options,
    required this.action,
  });
  final List<EraseOption> options;

  /// Testo del pulsante di conferma.
  final String action;

  @override
  State<EraseChecklist> createState() => _EraseChecklistState();
}

class _EraseChecklistState extends State<EraseChecklist> {
  final Set<EraseItem> _chosen = {};

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(tr('Scegli cosa eliminare', 'Choose what to delete')),
      contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final o in widget.options)
                CheckboxListTile(
                  key: ValueKey('erase-${o.item.name}'),
                  value: o.available && _chosen.contains(o.item),
                  onChanged: o.available
                      ? (v) => setState(
                          () => v == true
                              ? _chosen.add(o.item)
                              : _chosen.remove(o.item),
                        )
                      : null,
                  title: Text(o.item.label),
                  subtitle: _subtitle(o),
                  controlAffinity: ListTileControlAffinity.leading,
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
          ),
          onPressed: _chosen.isEmpty
              ? null
              : () => Navigator.pop(context, Set.of(_chosen)),
          child: Text(widget.action),
        ),
      ],
    );
  }

  Widget? _subtitle(EraseOption o) {
    final parts = [if (o.bytes != null) formatBytes(o.bytes!), ?o.detail];
    return parts.isEmpty ? null : Text(parts.join(' · '));
  }
}

/// Dimensione leggibile («0 KB», «12 KB», «3,4 MB», «1,2 GB»).
String formatBytes(int bytes) {
  String one(double v) => AppLang.isEnglish
      ? v.toStringAsFixed(1)
      : v.toStringAsFixed(1).replaceAll('.', ',');
  if (bytes < 1024 * 1024) return '${(bytes / 1024).ceil()} KB';
  final mb = bytes / (1024 * 1024);
  if (mb < 1024) return '${one(mb)} MB';
  return '${one(mb / 1024)} GB';
}

/// Dialogo con due soli pulsanti: true = [yes], false = [no], null = chiuso
/// senza scegliere (tasto Indietro, Esc).
Future<bool?> askTwoChoices(
  BuildContext context, {
  required String title,
  required String body,
  required String no,
  required String yes,
  bool danger = false,
}) => showAppDialog<bool>(
  context: context,
  builder: (c) {
    final scheme = Theme.of(c).colorScheme;
    return AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Text(body)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(no)),
        FilledButton(
          style: danger
              ? FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                )
              : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(yes),
        ),
      ],
    );
  },
);

/// Esegue l'eliminazione con un dialogo di avanzamento che non si chiude.
Future<EraseReport> runEraseWithProgress(
  BuildContext context,
  DataEraser eraser,
  Set<EraseItem> items,
) async {
  final step = ValueNotifier(tr('Elimino i dati…', 'Deleting data…'));
  final nav = Navigator.of(context);
  // contesto del riquadro: alla fine si chiude lui, anche se nel frattempo
  // si è aperta un'altra pagina sopra (tocco su una notifica); un semplice
  // pop avrebbe tolto quella e lasciato il riquadro senza fine
  BuildContext? dialog;
  // il riquadro resta aperto durante l'eliminazione: si chiude sotto
  unawaited(
    showAppDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => PopScope(
        canPop: false,
        child: Builder(
          builder: (c) {
            dialog = c;
            return AlertDialog(
              content: Row(
                children: [
                  const SizedBox.square(
                    dimension: 28,
                    child: CircularProgressIndicator(),
                  ),
                  const SizedBox(width: 20),
                  Expanded(
                    child: ValueListenableBuilder(
                      valueListenable: step,
                      builder: (_, v, _) => Text(v),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );
  try {
    return await eraser.run(items, onStep: (v) => step.value = v);
  } finally {
    final d = dialog;
    if (d != null && d.mounted) {
      popIfCurrent(d);
    } else if (nav.mounted) {
      // riquadro non ancora costruito: è in cima
      nav.pop();
    }
  }
}

/// Righe per le parti non riuscite (cloud, calendario).
List<String> eraseProblems(EraseReport r) => [
  if (r.problems.isNotEmpty)
    tr(
      'Non tutto si è potuto eliminare:\n'
          '${r.problems.map((p) => '• $p').join('\n')}\n'
          'Puoi toglierlo a mano dal sito del servizio o dal calendario.',
      'Not everything could be deleted:\n'
          '${r.problems.map((p) => '• $p').join('\n')}\n'
          'You can remove it by hand from the service website or the calendar.',
    ),
];
