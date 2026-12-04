import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/feedback/app_modals.dart';
import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../core/services/external_launcher.dart';
import '../../repositories/settings_repository.dart';
import '../../widgets/common.dart';
import '../cloud/cloud_open.dart';
import 'open_choice.dart';
import 'reader_formats.dart';

/// Voce dei menu per riaprire la scheda anche con una scelta già salvata.
String get kChangeProgramLabel => tr('Cambia programma', 'Change program');

/// Com'è finita un'apertura.
enum OpenOutcome {
  /// Il visualizzatore di UniNotes.
  viewer,

  /// Un programma fuori dall'app.
  external,

  /// La copia sul cloud («Apri in Word»…).
  cloud,

  /// Non si è aperto niente (scheda o scelta del sistema chiuse).
  dismissed,
}

/// Apre [path] con quel che è stato scelto o, se non c'è una scelta, chiede con
/// la scheda, sempre prima di aprire: il programma scelto per il file, la
/// scelta per il suo tipo, altrimenti la scheda ([OpenChoiceStore.resolve]).
/// Se il programma salvato non c'è più o non si apre, torna la scheda con un
/// messaggio breve: mai il visualizzatore al suo posto.
///
/// [change] («Cambia programma») mostra la scheda anche con una scelta già
/// salvata. [openViewer] apre il visualizzatore, senza la finestra «Anteprima
/// semplificata» (`askPartial: false`). [fromViewer]: si è già nel
/// visualizzatore, e sceglierlo significa restarci. [settings] e [cloud]
/// sostituiscono quelli dell'app (senza servizi niente si ricorda).
Future<OpenOutcome> openFileChoosing(
  BuildContext context,
  String path, {
  required Future<void> Function() openViewer,
  String? title,
  bool change = false,
  bool fromViewer = false,
  SettingsRepository? settings,
  List<CloudOpenOption>? cloud,
}) async {
  if (!openChoiceApplies(path)) {
    await openViewer();
    return OpenOutcome.viewer;
  }
  final services = _servicesOf(context);
  final store = OpenChoiceStore(settings ?? services?.settings);
  String? notice;
  if (!change) {
    final saved = await store.resolve(path);
    if (!context.mounted) return OpenOutcome.dismissed;
    switch (saved?.kind) {
      case null:
        break;
      case OpenChoiceKind.viewer:
        await openViewer();
        return OpenOutcome.viewer;
      case OpenChoiceKind.app:
        final name = saved!.name!;
        final r = await ExternalLauncher.openWithHandler(
          path,
          id: saved.id!,
          name: name,
        );
        if (r.ok) return OpenOutcome.external;
        notice = r.gone ? _goneMessage(name) : _failedMessage(name);
      case OpenChoiceKind.system:
        final r = await ExternalLauncher.openWith(path);
        if (r.cancelled) return OpenOutcome.dismissed;
        if (r.ok) return OpenOutcome.external;
        notice = r.message;
      case OpenChoiceKind.systemDefault:
        final r = await ExternalLauncher.openPath(path);
        if (r.ok) return OpenOutcome.external;
        notice = r.message;
    }
  }
  while (true) {
    final handlers = await ExternalLauncher.listHandlers(path);
    final options = cloud ?? await _cloudOptions(services, path);
    final typeChoice = await store.ofType(path);
    if (!context.mounted) return OpenOutcome.dismissed;
    final pick = await showAppDialog<_Pick>(
      context: context,
      builder: (_) => _OpenChoiceCard(
        path: path,
        title: title,
        handlers: handlers,
        cloud: options,
        notice: notice,
        dontAsk: typeChoice != null,
        fromViewer: fromViewer,
      ),
    );
    if (pick == null) return OpenOutcome.dismissed;
    notice = null;
    switch (pick.kind) {
      case _PickKind.viewer:
        await store.remember(path, OpenChoice.viewer, forType: pick.dontAsk);
        if (!context.mounted) return OpenOutcome.dismissed;
        await openViewer();
        return OpenOutcome.viewer;
      case _PickKind.app:
        final h = pick.app!;
        final r = await ExternalLauncher.openWithHandler(
          path,
          id: h.id,
          name: h.name,
        );
        if (r.ok) {
          await store.remember(
            path,
            OpenChoice.app(h.id, h.name),
            forType: pick.dontAsk,
          );
          return OpenOutcome.external;
        }
        notice = r.gone ? _goneMessage(h.name) : _failedMessage(h.name);
      case _PickKind.system:
        final r = await ExternalLauncher.openWith(path);
        if (r.cancelled) continue;
        if (r.ok) {
          await store.remember(path, OpenChoice.system, forType: pick.dontAsk);
          return OpenOutcome.external;
        }
        notice = r.message;
      case _PickKind.cloud:
        // solo per questa volta: non si ricorda
        final r = await openInCloudEditor(pick.cloud!, path);
        if (context.mounted) showLaunchResult(context, r);
        return r.ok ? OpenOutcome.cloud : OpenOutcome.dismissed;
    }
  }
}

String _goneMessage(String name) => tr(
  '«$name» non è più disponibile: scegli come aprire il file.',
  '«$name» is no longer available: choose how to open the file.',
);

String _failedMessage(String name) => tr(
  '«$name» non si è aperto: scegli un altro programma.',
  '«$name» did not open: choose another program.',
);

AppServices? _servicesOf(BuildContext context) {
  try {
    return context.read<AppServices>();
  } catch (_) {
    return null; // schermata senza i servizi dell'app (test)
  }
}

/// Voci «Apri in …», senza rete.
Future<List<CloudOpenOption>> _cloudOptions(
  AppServices? services,
  String path,
) async {
  if (services == null) return const [];
  try {
    return await cloudOpenOptions(services.clouds, path);
  } catch (_) {
    return const [];
  }
}

enum _PickKind { app, viewer, system, cloud }

class _Pick {
  const _Pick(this.kind, this.dontAsk, {this.app, this.cloud});
  final _PickKind kind;
  final bool dontAsk;
  final AppHandler? app;
  final CloudOpenOption? cloud;
}

/// La scheda: programmi del sistema, visualizzatore, «Altra app…», «Apri in …»
/// e «Non chiedermelo più». Dove il sistema non elenca i programmi
/// ([handlers] null): visualizzatore e «Scegli un'app».
class _OpenChoiceCard extends StatefulWidget {
  const _OpenChoiceCard({
    required this.path,
    required this.handlers,
    required this.cloud,
    required this.dontAsk,
    required this.fromViewer,
    this.title,
    this.notice,
  });

  final String path;
  final String? title;
  final List<AppHandler>? handlers;
  final List<CloudOpenOption> cloud;
  final String? notice;
  final bool dontAsk;
  final bool fromViewer;

  @override
  State<_OpenChoiceCard> createState() => _OpenChoiceCardState();
}

class _OpenChoiceCardState extends State<_OpenChoiceCard> {
  late bool _dontAsk = widget.dontAsk;
  bool _showOthers = false;

  void _pick(_PickKind kind, {AppHandler? app, CloudOpenOption? cloud}) =>
      Navigator.pop(context, _Pick(kind, _dontAsk, app: app, cloud: cloud));

  /// Cosa cambia aprendolo qui: l'avviso che prima arrivava dentro il lettore.
  String? get _viewerNote {
    if (widget.fromViewer) return tr('Resti qui', 'You stay here');
    final format = detectFormat(widget.path);
    if (!format.supported) {
      return tr(
        'Mostra solo le informazioni del file',
        'Shows only the file information',
      );
    }
    final limited = format.limited;
    return limited == null
        ? null
        : tr(
            'Anteprima semplificata: non mostra $limited',
            'Simplified preview: does not show $limited',
          );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final handlers = widget.handlers;
    final recommended = [...?handlers?.where((h) => h.recommended)];
    final others = [...?handlers?.where((h) => !h.recommended)];
    // senza programmi consigliati si vedono subito tutti
    final visible = recommended.isEmpty || _showOthers
        ? [...recommended, ...others]
        : recommended;
    final ext = readerExtension(widget.path);
    return AlertDialog(
      key: const Key('open-choice-card'),
      scrollable: true,
      title: Text(
        tr('Con cosa vuoi aprirlo?', 'What do you want to open it with?'),
      ),
      contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Text(
                widget.title ?? p.basename(widget.path),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
            if (widget.notice != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Text(
                  widget.notice!,
                  key: const Key('open-notice'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            for (final h in visible)
              ListTile(
                key: ValueKey('open-app-${h.id}'),
                leading: const Icon(Icons.apps_outlined),
                title: Text(h.name),
                onTap: () => _pick(_PickKind.app, app: h),
              ),
            if (recommended.isNotEmpty && others.isNotEmpty && !_showOthers)
              ListTile(
                key: const Key('open-more-apps'),
                leading: const Icon(Icons.expand_more),
                title: Text(
                  tr('Mostra altri programmi', 'Show other programs'),
                ),
                onTap: () => setState(() => _showOthers = true),
              ),
            ListTile(
              key: const Key('open-viewer'),
              leading: const Icon(Icons.chrome_reader_mode_outlined),
              title: Text(tr('Visualizzatore di UniNotes', 'UniNotes viewer')),
              subtitle: _viewerNote == null ? null : Text(_viewerNote!),
              onTap: () => _pick(_PickKind.viewer),
            ),
            ListTile(
              key: const Key('open-system'),
              leading: const Icon(Icons.open_in_new),
              title: Text(
                handlers == null
                    ? tr('Scegli un\'app', 'Choose an app')
                    : tr('Altra app…', 'Other app…'),
              ),
              onTap: () => _pick(_PickKind.system),
            ),
            for (final (i, o) in widget.cloud.indexed)
              ListTile(
                key: ValueKey('open-cloud-$i'),
                leading: const Icon(Icons.cloud_outlined),
                title: Text(o.label),
                subtitle: Text(tr('Solo questa volta', 'Just this time')),
                onTap: () => _pick(_PickKind.cloud, cloud: o),
              ),
            CheckboxListTile(
              key: const Key('open-dont-ask'),
              controlAffinity: ListTileControlAffinity.leading,
              value: _dontAsk,
              onChanged: (v) => setState(() => _dontAsk = v ?? false),
              title: Text(tr('Non chiedermelo più', 'Don\'t ask me again')),
              subtitle: Text(
                ext.isEmpty
                    ? tr(
                        'Per i file senza estensione',
                        'For files without an extension',
                      )
                    : tr('Per i file $ext', 'For $ext files'),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
      ],
    );
  }
}

/// Menu con la sola voce «Cambia programma», per gli elenchi di file senza un
/// menu proprio (materiali, sezione File). Niente menu per i file che non
/// passano dalla scheda ([openChoiceAppliesToName]).
class ChangeProgramMenu extends StatelessWidget {
  const ChangeProgramMenu({
    super.key,
    required this.path,
    required this.onChange,
  });

  final String path;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    if (!openChoiceAppliesToName(path)) return const SizedBox.shrink();
    return PopupMenuButton<bool>(
      tooltip: tr('Altro', 'More'),
      icon: const Icon(Icons.more_vert, size: 20),
      onSelected: (_) => onChange(),
      itemBuilder: (_) => [
        PopupMenuItem(value: true, child: Text(kChangeProgramLabel)),
      ],
    );
  }
}
