import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/feedback/app_modals.dart';
import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../core/services/external_launcher.dart';
import '../../core/theme/app_tokens.dart';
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

/// Svuota la cache delle icone dei programmi (solo per i test).
@visibleForTesting
void resetOpenChoiceIcons() {
  _OpenChoiceCardState._iconCache.clear();
  _OpenChoiceCardState._noIcon.clear();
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

  /// Icone dei programmi già lette (id → PNG), per tutta la vita dell'app:
  /// la seconda apertura della scheda le ha subito.
  static final Map<String, Uint8List> _iconCache = {};

  /// Programmi chiesti al sistema che non hanno un'icona leggibile: non si
  /// richiedono a ogni apertura. Una risposta vuota (errore, metodo assente)
  /// non segna niente: si riprova la volta dopo; un programma installato
  /// dopo ha un id nuovo e la sua icona si chiede.
  static final Set<String> _noIcon = {};

  bool _iconsRequested = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_iconsRequested) return;
    _iconsRequested = true;
    final handlers = widget.handlers;
    if (handlers == null ||
        handlers.every(
          (h) => _iconCache.containsKey(h.id) || _noIcon.contains(h.id),
        )) {
      return;
    }
    final ids = [for (final h in handlers) h.id];
    // le icone si leggono dopo l'animazione d'apertura (sul PC il lavoro è
    // sul thread della finestra): la scheda si apre subito con quelle
    // generiche e poi le cambia
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.isCompleted) {
      _loadIcons(ids);
      return;
    }
    void onStatus(AnimationStatus status) {
      if (status != AnimationStatus.completed) return;
      animation.removeStatusListener(onStatus);
      _loadIcons(ids);
    }

    animation.addStatusListener(onStatus);
  }

  Future<void> _loadIcons(List<String> ids) async {
    final icons = await ExternalLauncher.handlerIcons(widget.path, size: 64);
    if (icons.isEmpty) return;
    _iconCache.addAll(icons);
    _noIcon.addAll(ids.where((id) => !icons.containsKey(id)));
    if (mounted) setState(() {});
  }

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

  Widget _appIcon(AppHandler h) {
    final png = _iconCache[h.id];
    if (png == null) return const _GenericAppIcon();
    return Image(
      // decodificata già piccola (al massimo 64 px per lato, proporzioni
      // tenute), anche con un PNG grande accettato
      image: ResizeImage(
        MemoryImage(png),
        width: 64,
        height: 64,
        policy: ResizeImagePolicy.fit,
      ),
      width: 32,
      height: 32,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      // PNG rovinato o vuoto: l'icona generica
      errorBuilder: (_, _, _) => const _GenericAppIcon(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = context.tokens;
    final handlers = widget.handlers;
    final recommended = [...?handlers?.where((h) => h.recommended)];
    final others = [...?handlers?.where((h) => !h.recommended)];
    // senza programmi consigliati si vedono subito tutti
    final top = recommended.isEmpty ? others : recommended;
    final rest = recommended.isEmpty ? const <AppHandler>[] : others;
    final ext = readerExtension(widget.path);
    final appRows = [
      for (final h in top)
        _ChoiceRow(
          key: ValueKey('open-app-${h.id}'),
          icon: _appIcon(h),
          title: h.name,
          onTap: () => _pick(_PickKind.app, app: h),
        ),
    ];
    final viewer = _ChoiceRow(
      key: const Key('open-viewer'),
      icon: Image.asset(
        'assets/tray/app_icon.png',
        width: 32,
        height: 32,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => Icon(
          Icons.chrome_reader_mode_outlined,
          size: 28,
          color: theme.colorScheme.primary,
        ),
      ),
      title: tr('Visualizzatore di UniNotes', 'UniNotes viewer'),
      subtitle: _viewerNote,
    );
    return AlertDialog(
      key: const Key('open-choice-card'),
      scrollable: true,
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
      title: Text(
        tr('Con cosa vuoi aprirlo?', 'What do you want to open it with?'),
        style: theme.textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      contentPadding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Text(
                widget.title ?? p.basename(widget.path),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: t.textSecondary,
                ),
              ),
            ),
            if (widget.notice != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Text(
                  widget.notice!,
                  key: const Key('open-notice'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            if (appRows.isNotEmpty) ...[
              _GroupLabel(
                recommended.isEmpty
                    ? tr('Programmi', 'Programs')
                    : tr('Consigliati', 'Suggested'),
              ),
              ...appRows,
            ],
            viewer.withTap(() => _pick(_PickKind.viewer)),
            _GroupLabel(tr('Altre opzioni', 'More options')),
            if (rest.isNotEmpty && _showOthers)
              for (final h in rest)
                _ChoiceRow(
                  key: ValueKey('open-app-${h.id}'),
                  icon: _appIcon(h),
                  title: h.name,
                  onTap: () => _pick(_PickKind.app, app: h),
                ),
            if (rest.isNotEmpty && !_showOthers)
              _ChoiceRow(
                key: const Key('open-more-apps'),
                icon: const _SymbolIcon(Icons.expand_more),
                title: tr('Mostra altri programmi', 'Show other programs'),
                subtitle: tr(
                  '${rest.length} sul dispositivo',
                  '${rest.length} on this device',
                ),
                onTap: () => setState(() => _showOthers = true),
              ),
            _ChoiceRow(
              key: const Key('open-system'),
              icon: const _SymbolIcon(Icons.manage_search_rounded),
              title: handlers == null
                  ? tr('Scegli un\'app', 'Choose an app')
                  : tr('Altra app…', 'Other app…'),
              subtitle: handlers == null
                  ? null
                  : tr(
                      'Cerca fra tutte le app del dispositivo',
                      'Look through all the apps on this device',
                    ),
              onTap: () => _pick(_PickKind.system),
            ),
            for (final (i, o) in widget.cloud.indexed)
              _ChoiceRow(
                key: ValueKey('open-cloud-$i'),
                icon: const _SymbolIcon(Icons.cloud_outlined),
                title: o.label,
                subtitle: tr('Solo questa volta', 'Just this time'),
                onTap: () => _pick(_PickKind.cloud, cloud: o),
              ),
            const SizedBox(height: 6),
            const Divider(height: 1),
            CheckboxListTile(
              key: const Key('open-dont-ask'),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              value: _dontAsk,
              onChanged: (v) => setState(() => _dontAsk = v ?? false),
              title: Text(tr('Non chiedermelo più', 'Don\'t ask me again')),
              subtitle: Text(
                ext.isEmpty
                    ? tr(
                        'Per i file senza estensione',
                        'For files without an extension',
                      )
                    : tr(
                        'Usa sempre questa scelta per i file $ext',
                        'Always use this choice for $ext files',
                      ),
              ),
            ),
          ],
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
      ],
    );
  }
}

/// Intestazione di un gruppo della scheda («Consigliati», «Altre opzioni»),
/// come nella finestra «Apri con» di Windows.
class _GroupLabel extends StatelessWidget {
  const _GroupLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: context.tokens.textSecondary,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}

/// Riga della scheda: icona di 32 px, nome e una riga sotto facoltativa;
/// alta almeno 52 px, con l'evidenziazione al passaggio del mouse.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
  });

  final Widget icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;

  _ChoiceRow withTap(VoidCallback tap) => _ChoiceRow(
    key: key,
    icon: icon,
    title: title,
    subtitle: subtitle,
    onTap: tap,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = context.tokens;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                ExcludeSemantics(
                  child: SizedBox.square(
                    dimension: 32,
                    child: Center(child: icon),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: t.textPrimary,
                        ),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: t.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Icona generica di un programma (finché non arriva quella vera, o dove il
/// sistema non la dà).
class _GenericAppIcon extends StatelessWidget {
  const _GenericAppIcon();

  @override
  Widget build(BuildContext context) => const _SymbolIcon(Icons.apps_rounded);
}

/// Simbolo su un riquadro arrotondato tenue, della misura delle icone vere.
class _SymbolIcon extends StatelessWidget {
  const _SymbolIcon(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(icon, size: 20, color: scheme.primary),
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
