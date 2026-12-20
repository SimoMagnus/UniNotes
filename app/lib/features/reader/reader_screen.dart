import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../widgets/adaptive_row.dart';
import '../../widgets/app_snack_action.dart';
import '../../core/feedback/app_modals.dart';
import '../../core/i18n/lang.dart';
import '../../core/reminders/notification_plan.dart' show AppRoutes;
import '../../core/router/app_shell.dart' show AppShell;
import '../../core/services/app_services.dart';
import '../../core/services/external_launcher.dart';
import '../../core/theme/app_tokens.dart';
import '../../widgets/common.dart';
import '../../widgets/share_files.dart';
import '../../widgets/undo_snack_bar.dart';
import '../../widgets/find_bar.dart';
import '../../widgets/section_active.dart';
import '../cloud/cloud_open.dart';
import '../cloud/onenote_screen.dart';
import 'open_choice_card.dart';
import 'reader_controller.dart';
import 'reader_fidelity.dart';
import 'reader_formats.dart';
import 'reader_loader.dart';
import 'reader_store.dart';
import 'views/djvu_view.dart';
import 'views/document_view.dart';
import 'views/file_info_view.dart';
import 'views/image_view.dart';
import 'views/ink_view.dart';
import 'views/media_view.dart';
import 'views/outline_view.dart';
import 'views/pdf_view.dart';

/// Collegamento [link] di un documento nella cartella [dir] che il lettore
/// può seguire: un file relativo vicino al documento (nella sua cartella o in
/// quella sopra), mai un indirizzo, un percorso assoluto o di rete
/// («\\server\x», «//server/x»: aprirlo farebbe accedere il PC a un altro
/// computer, che riceverebbe le credenziali di Windows).
bool isNearbyLink(String dir, String link) {
  if (link.trim().isEmpty ||
      link.contains('://') ||
      p.isAbsolute(link) ||
      link.startsWith(r'\\') ||
      link.startsWith('//') ||
      link.startsWith(r'/\') ||
      link.startsWith(r'\/')) {
    return false;
  }
  return p.isWithin(p.dirname(dir), p.normalize(p.join(dir, link)));
}

/// Apre [path] nel lettore dell'app (qualsiasi formato: quelli non
/// mostrabili hanno "Apri con…" e "Condividi").
///
/// [initialPosition] e [onPosition] servono a chi salva la posizione nel
/// proprio archivio (libri e materiali: pagina del PDF); senza, la posizione
/// si ricorda nelle impostazioni, per percorso e dimensione del file.
Future<void> openInReader(
  BuildContext context,
  String path, {
  String? title,
  int? initialPosition,
  Future<void> Function(int position, int? count)? onPosition,
  String? initialQuery,
  bool askPartial = true,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => ReaderScreen(
      path: path,
      title: title,
      initialPosition: initialPosition,
      onPosition: onPosition,
      initialQuery: initialQuery,
      askPartial: askPartial,
    ),
  ),
);

/// Apre [path] passando dalla scelta del programma ([openFileChoosing]): il
/// visualizzatore, se è quello scelto, senza la finestra «Anteprima
/// semplificata» (la scheda ha già chiesto, prima di aprire).
Future<OpenOutcome> openChoosingInReader(
  BuildContext context,
  String path, {
  String? title,
  bool change = false,
}) => openFileChoosing(
  context,
  path,
  title: title,
  change: change,
  openViewer: () async {
    if (!context.mounted) return;
    await openInReader(context, path, title: title, askPartial: false);
  },
);

/// Il lettore universale ("Lettore"): cornice comune a tutti i formati con
/// Ctrl+F, indice e segnalibri, vai a pagina, zoom, schermo intero,
/// condivisione e apertura esterna.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.path,
    this.title,
    this.initialPosition,
    this.onPosition,
    this.initialQuery,
    this.store,
    this.askPartial = true,
  });

  final String path;
  final String? title;
  final int? initialPosition;
  final Future<void> Function(int position, int? count)? onPosition;
  final String? initialQuery;

  /// Memoria delle posizioni (nei test); di norma quella dell'app.
  final ReaderStore? store;

  /// Per i file a resa parziale chiedere all'apertura se usare l'app di
  /// riferimento (vedi reader_fidelity.dart). false per chi arriva dalla
  /// scheda della scelta del programma, che ha già chiesto prima di aprire.
  final bool askPartial;

  @override
  State<ReaderScreen> createState() => ReaderScreenState();
}

class _Loaded {
  const _Loaded(this.format, this.content, this.state);
  final ReaderFormat format;
  final ReaderContent content;
  final ReaderFileState state;
}

class ReaderScreenState extends State<ReaderScreen> {
  final pane = ReaderPaneController();
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  final _scaffold = GlobalKey<ScaffoldState>();
  ReaderStore? _store;
  late final Future<_Loaded> _future;

  bool _findOpen = false;
  bool _fullscreen = false;

  /// Lo schermo intero è stato chiesto anche alla shell (pagina dentro una
  /// sezione, desktop): colonna delle sezioni nascosta.
  bool _shellFullscreen = false;
  bool _noticeHidden = false;
  List<ReaderBookmark> _bookmarks = const [];

  Timer? _saveTimer;
  int? _pendingPos;
  int? _savedPos;
  int _lastPos = -1;

  /// Vista del documento (creata al primo disegno, poi riusata).
  Widget? _content;

  /// «Apri in Excel», «Apri in Fogli Google»…: la copia del file sui
  /// servizi cloud collegati che lo sincronizzano (vuoto finché non si sa,
  /// e senza servizi collegati).
  final _cloud = ValueNotifier<List<CloudOpenOption>>(const []);

  ReaderStore? _appStore() {
    try {
      return ReaderStore(context.read<AppServices>().settings);
    } catch (_) {
      return null;
    }
  }

  /// Voci «Apri in …» cercate senza rete, senza ritardare il documento.
  Future<void> _loadCloud() async {
    final List<CloudOpenOption> found;
    try {
      final clouds = context.read<AppServices>().clouds;
      found = await cloudOpenOptions(clouds, widget.path);
    } catch (_) {
      return; // senza servizi dell'app (test) o dati non leggibili
    }
    if (mounted && found.isNotEmpty) _cloud.value = found;
  }

  /// «Apri in …»: la copia sul cloud nel programma della suite.
  Future<void> _openInCloud(CloudOpenOption o) async {
    final r = await openInCloudEditor(o, widget.path);
    if (mounted) showLaunchResult(context, r);
  }

  /// Voce `cloud:<n>` del menu.
  Future<void> _openCloudItem(String value) async {
    final i = int.tryParse(value.substring('cloud:'.length));
    final list = _cloud.value;
    if (i == null || i < 0 || i >= list.length) return;
    await _openInCloud(list[i]);
  }

  /// [FileInfoView] con le voci «Apri in …» (anche se arrivano dopo).
  Widget _infoView({
    required ReaderFormat format,
    String? message,
    VoidCallback? onOneNote,
  }) => ValueListenableBuilder<List<CloudOpenOption>>(
    valueListenable: _cloud,
    builder: (_, cloud, _) => FileInfoView(
      path: widget.path,
      format: format,
      message: message,
      onOpenExternal: _openDefault,
      onShare: _share,
      onOneNote: onOneNote,
      extraActions: [
        for (final o in cloud)
          (label: o.label, onPressed: () => _openInCloud(o)),
      ],
    ),
  );

  String get _title => widget.title ?? p.basename(widget.path);

  @override
  void initState() {
    super.initState();
    pane.addListener(_onPane);
    AppShell.fullscreenOwner.addListener(_onShellFullscreen);
    _store = widget.store ?? _appStore();
    _future = _prepare();
    _loadCloud();
  }

  Future<_Loaded> _prepare() async {
    final store = _store;
    final results = await Future.wait<Object>([
      loadReaderContent(widget.path),
      // posizione e segnalibri illeggibili (preferenze rovinate): il file
      // si apre lo stesso, dall'inizio
      if (store != null)
        store.load(widget.path).catchError((_) => const ReaderFileState())
      else
        Future.value(const ReaderFileState()),
    ]);
    final (format, content) = results[0] as (ReaderFormat, ReaderContent);
    final state = results[1] as ReaderFileState;
    _bookmarks = state.bookmarks;
    _savedPos = widget.initialPosition ?? state.position;
    try {
      await store?.addRecent(widget.path, title: widget.title);
    } catch (_) {}
    final loaded = _Loaded(format, content, state);
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkFidelity(loaded));
    final q = widget.initialQuery?.trim() ?? '';
    if (q.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _query.text = q;
        setState(() => _findOpen = true);
        pane.find(q);
      });
    }
    return loaded;
  }

  /// Resa parziale (formato o parti del file non mostrate): si chiede se
  /// aprire il file con l'app di riferimento, salvo una scelta già fatta
  /// con «Non chiedere più».
  Future<void> _checkFidelity(_Loaded l) async {
    if (!mounted || !widget.askPartial) return;
    final missing = readerShortfall(l.format, l.content);
    if (missing == null) return;
    final settings = _store?.settings;
    final saved = await savedPartialChoice(settings, l.format);
    if (!mounted || saved == PartialViewChoice.preview) return;
    if (saved == PartialViewChoice.external) {
      await _leaveTo(ExternalLauncher.openPath);
      return;
    }
    final choice = await askPartialView(
      context,
      format: l.format,
      missing: missing,
      settings: settings,
    );
    if (!mounted || choice != PartialViewChoice.external) return;
    await _leaveTo(ExternalLauncher.openWith);
  }

  /// Apre il file fuori dall'app e chiude il lettore (se l'apertura non
  /// riesce resta l'anteprima, con il messaggio).
  Future<void> _leaveTo(Future<LaunchResult> Function(String) open) async {
    final r = await open(widget.path);
    if (!mounted) return;
    if (r.ok) {
      _closeReader();
    } else {
      showLaunchResult(context, r);
    }
  }

  /// La finestra della domanda può essere ancora in chiusura: il lettore si
  /// toglie anche se non è in cima.
  void _closeReader() {
    final route = ModalRoute.of(context);
    if (route == null) return;
    final nav = Navigator.of(context);
    if (route.isCurrent) {
      nav.pop();
    } else if (route.isActive) {
      nav.removeRoute(route);
    }
  }

  @override
  void dispose() {
    _flush();
    pane
      ..removeListener(_onPane)
      ..dispose();
    _query.dispose();
    _queryFocus.dispose();
    _cloud.dispose();
    AppShell.fullscreenOwner.removeListener(_onShellFullscreen);
    if (_shellFullscreen) AppShell.setFullscreen(this, false);
    if (_fullscreen) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  void _onPane() {
    if (pane.position != _lastPos) {
      _lastPos = pane.position;
      _positionChanged(pane.position);
    }
    if (mounted) setState(() {});
  }

  // --------------------------------------------------------- Posizione

  void _positionChanged(int pos) {
    if (!pane.hasPositions) return;
    _pendingPos = pos;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), _flush);
  }

  Future<void> _flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    final pos = _pendingPos;
    _pendingPos = null;
    if (pos == null || pos == _savedPos) return;
    _savedPos = pos;
    final count = pane.unitCount > 0 ? pane.unitCount : null;
    try {
      final save = widget.onPosition;
      if (save != null) {
        await save(pos, count);
      } else {
        await _store?.savePosition(widget.path, pos);
      }
    } catch (_) {}
  }

  // ----------------------------------------------------------- Ricerca

  void _openFind() {
    if (!pane.canFind) return;
    setState(() => _findOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // la schermata può essere già chiusa (controller e fuoco eliminati)
      if (!mounted) return;
      _queryFocus.requestFocus();
      _query.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _query.text.length,
      );
    });
  }

  void _closeFind() {
    if (_fullscreen && !_findOpen) {
      _toggleFullscreen();
      return;
    }
    if (!_findOpen) return;
    pane.find('');
    setState(() => _findOpen = false);
  }

  // ------------------------------------------------------------ Azioni

  /// «Apri con…»: la stessa scheda degli elenchi di file, e la scelta si
  /// ricorda. Con un programma il file si apre solo lì: il lettore si chiude.
  Future<void> _openWith() async {
    final out = await openFileChoosing(
      context,
      widget.path,
      title: widget.title,
      change: true,
      fromViewer: true,
      settings: _store?.settings,
      cloud: _cloud.value,
      openViewer: () async {},
    );
    if (mounted && out == OpenOutcome.external) _closeReader();
  }

  /// «Apri con l'app predefinita» (pagina dei file non mostrabili).
  Future<void> _openDefault() async {
    final r = await ExternalLauncher.openPath(widget.path);
    if (mounted) showLaunchResult(context, r);
  }

  Future<void> _share() =>
      shareFiles(context, [File(widget.path)], subject: _title);

  void _toggleFullscreen() {
    setState(() => _fullscreen = !_fullscreen);
    SystemChrome.setEnabledSystemUIMode(
      _fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    // dentro una sezione (desktop) si nasconde anche la colonna delle sezioni
    if (_fullscreen && SectionActive.maybeOf(context) != null) {
      _shellFullscreen = true;
      AppShell.setFullscreen(this, true);
    } else if (!_fullscreen && _shellFullscreen) {
      _shellFullscreen = false;
      AppShell.setFullscreen(this, false);
    }
  }

  /// La shell ha spento lo schermo intero (cambio di sezione, un'altra
  /// pagina l'ha chiesto): si torna normali.
  void _onShellFullscreen() {
    if (!_shellFullscreen || AppShell.fullscreenOwner.value == this) return;
    _shellFullscreen = false;
    if (!mounted || !_fullscreen) return;
    setState(() => _fullscreen = false);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  Future<void> _goToDialog() async {
    if (!pane.canGoTo) return;
    final u = await showAppDialog<int>(
      context: context,
      builder: (_) => GoToDialog(
        label: pane.unitLabel,
        current: pane.unit,
        count: pane.unitCount,
      ),
    );
    // dopo l'attesa il documento può essere cambiato (nessuna unità: clamp
    // con minimo > massimo darebbe un errore)
    if (u != null && pane.unitCount >= 1) {
      pane.goToUnit(u.clamp(1, pane.unitCount));
    }
  }

  Future<void> _addBookmark() async {
    final store = _store;
    if (store == null || !pane.hasPositions) return;
    final pos = pane.position;
    final label =
        pane.describe?.call(pos) ?? '${unitName(pane.unitLabel)} ${pane.unit}';
    // segnalibro che c'era già in questo punto (si rimette con «Annulla»)
    ReaderBookmark? replaced;
    for (final b in _bookmarks) {
      if (b.position == pos) replaced = b;
    }
    final List<ReaderBookmark> list;
    try {
      list = await store.addBookmark(
        widget.path,
        ReaderBookmark(pos, label, DateTime.now()),
      );
    } catch (_) {
      // database non scrivibile (disco pieno): avviso invece di un errore
      if (mounted) {
        showSnack(
          context,
          tr(
            'Impossibile salvare il segnalibro.',
            'Could not save the bookmark.',
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    setState(() => _bookmarks = list);
    showUndoSnackBar(
      context,
      tr('Segnalibro aggiunto: $label', 'Bookmark added: $label'),
      onUndo: () async {
        var l = await store.removeBookmark(widget.path, pos);
        if (replaced != null) {
          l = await store.addBookmark(widget.path, replaced);
        }
        if (mounted) setState(() => _bookmarks = l);
      },
    );
  }

  Future<void> _removeBookmark(ReaderBookmark b) async {
    final store = _store;
    if (store == null) return;
    final List<ReaderBookmark> list;
    try {
      list = await store.removeBookmark(widget.path, b.position);
    } catch (_) {
      if (mounted) {
        showSnack(
          context,
          tr(
            'Impossibile eliminare il segnalibro.',
            'Could not delete the bookmark.',
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    setState(() => _bookmarks = list);
    showUndoSnackBar(
      context,
      tr(
        'Segnalibro eliminato: ${b.label.isEmpty ? '- -' : b.label}',
        'Bookmark deleted: ${b.label.isEmpty ? '- -' : b.label}',
      ),
      onUndo: () async {
        final l = await store.addBookmark(widget.path, b);
        if (mounted) setState(() => _bookmarks = l);
      },
    );
  }

  Future<void> _copyAll() async {
    final text = pane.plainText?.call();
    if (text == null) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      showSnack(
        context,
        tr('Testo copiato negli appunti.', 'Text copied to the clipboard.'),
      );
    }
  }

  Future<void> _openArchiveEntry(ArchiveEntry e) async {
    try {
      final out = await extractArchiveEntry(widget.path, e.name);
      if (mounted) await openInReader(context, out, title: p.basename(e.name));
    } catch (err) {
      if (!mounted) return;
      final why = switch (err) {
        FormatException(:final message) when message.trim().isNotEmpty =>
          ' ($message)',
        FileSystemException e => ': ${fileErrorMessage(e)}',
        ReaderFileTooLargeException() => tr(
          ': l\'archivio è troppo grande.',
          ': the archive is too large.',
        ),
        ReaderTimeoutException() => tr(
          ': l\'estrazione richiede troppo tempo.',
          ': the extraction is taking too long.',
        ),
        _ => tr(
          ': la voce è danneggiata o in un formato non supportato.',
          ': the entry is damaged or in an unsupported format.',
        ),
      };
      showSnack(
        context,
        tr('Impossibile aprire ${e.name}$why', 'Cannot open ${e.name}$why'),
      );
    }
  }

  /// Blocchi appunti di OneNote dall'account Microsoft collegato; senza
  /// OneDrive collegato un avviso con «Collega» (Collegamenti → OneDrive)
  /// invece di una schermata vuota con l'errore.
  Future<void> _openOneNote() async {
    final s = context.read<AppServices>();
    if (await s.onedrive.connected()) {
      if (!mounted) return;
      await Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => const OneNoteScreen()));
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            tr(
              'Per aprire OneNote collega l\'account Microsoft in '
                  'Collegamenti → OneDrive.',
              'To open OneNote, connect your Microsoft account in '
                  'Connections → OneDrive.',
            ),
          ),
          action: AppSnackBarAction(
            label: tr('Collega', 'Connect'),
            onPressed: () {
              if (!mounted) return;
              Navigator.of(context).popUntil((r) => r.isFirst);
              s.openRoute.call(AppRoutes.links);
            },
          ),
        ),
      );
  }

  /// Collegamento di un documento che non è una pagina web: nota di
  /// Obsidian ("note:nome"), etichetta ("tag:#nome", la si cerca) o file
  /// relativo (pagine di un'esportazione di Notion).
  Future<void> _openLink(String link) async {
    if (link.startsWith('tag:')) {
      final q = link.substring(4);
      _query.text = q;
      setState(() => _findOpen = true);
      pane.find(q);
      return;
    }
    if (link.startsWith('#')) return;
    final dir = p.dirname(widget.path);
    String? target;
    if (link.startsWith('note:')) {
      final name = link.substring(5).trim();
      final ext = p.extension(name).toLowerCase();
      final names = [
        if (ext.isEmpty || ext.length > 6) ...['$name.md', '$name.markdown'],
        name,
      ];
      for (final n in names) {
        // come per i link ai file qui sotto: solo note vicine al documento
        // (un «note:\\server\x» farebbe accedere il PC a un altro computer)
        if (!isNearbyLink(dir, n)) continue;
        final f = File(p.join(dir, n));
        if (f.existsSync()) {
          target = f.path;
          break;
        }
      }
      if (target == null) {
        for (final n in names) {
          target = findNear(dir, p.basename(n), depth: 2);
          if (target != null) break;
        }
      }
    } else {
      var rel = link.split('#').first;
      try {
        rel = Uri.decodeFull(rel);
      } catch (_) {}
      // solo file vicini al documento: niente percorsi di rete o assoluti
      // (un link «\\server\x» farebbe accedere il PC a un altro computer)
      if (isNearbyLink(dir, rel)) {
        final f = File(p.normalize(p.join(dir, rel)));
        if (f.existsSync()) target = f.path;
      }
    }
    if (!mounted) return;
    if (target == null) {
      showSnack(
        context,
        tr(
          'Nota non trovata: ${link.replaceFirst('note:', '')}',
          'Note not found: ${link.replaceFirst('note:', '')}',
        ),
      );
      return;
    }
    await openInReader(context, target);
  }

  void _info(ReaderFormat format) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: Text(tr('Informazioni file', 'File information')),
          ),
          body: _infoView(format: format),
        ),
      ),
    );
  }

  // ------------------------------------------------------------- Viste

  Widget _view(_Loaded l) {
    final start = _savedPos;
    return switch (l.content) {
      DocContent(:final doc) => DocumentView(
        doc: doc,
        controller: pane,
        initialPosition: start,
        onLink: _openLink,
      ),
      DjvuContent(:final doc, :final texts) => DjvuView(
        doc: doc,
        texts: texts,
        controller: pane,
        initialPage: start,
      ),
      PdfContent(:final path) => PdfView(
        path: path,
        controller: pane,
        initialPage: start,
      ),
      ImageContent(:final path, :final bytes, :final svg) => ImageView(
        path: path,
        bytes: bytes,
        svg: svg,
        controller: pane,
        onUnsupported: (context) => _infoView(
          format: l.format,
          message: tr(
            'Questa immagine (${l.format.label}) non si può decodificare su questo dispositivo.',
            'This image (${l.format.label}) cannot be decoded on this device.',
          ),
        ),
      ),
      MediaContent(
        :final path,
        :final video,
        :final transcript,
        :final transcriptPath,
      ) =>
        MediaView(
          path: path,
          video: video,
          controller: pane,
          transcript: transcript,
          transcriptName: transcriptPath == null
              ? null
              : p.basename(transcriptPath),
          initialSeconds: start,
        ),
      InkContent(:final doc) => InkView(
        doc: doc,
        controller: pane,
        initialPage: start,
      ),
      OutlineContent(:final doc) => OutlineView(
        doc: doc,
        controller: pane,
        initialPosition: start,
      ),
      ArchiveContent(:final entries) => ArchiveView(
        entries: entries,
        controller: pane,
        onOpen: _openArchiveEntry,
      ),
      InfoContent(:final message, :final onenote) => _infoView(
        format: l.format,
        message: message,
        onOneNote: onenote ? _openOneNote : null,
      ),
    };
  }

  String? _notice(ReaderContent c) => switch (c) {
    DocContent(:final doc) => doc.notice,
    PdfContent(:final notice) => notice,
    InkContent(:final doc) => doc.notice,
    DjvuContent(:final notice) => notice,
    ArchiveContent(:final notice) => notice,
    _ => null,
  };

  Set<ReaderAction> _actions(ReaderContent c) => switch (c) {
    DocContent(:final actions) => actions,
    ArchiveContent(:final actions) => actions,
    _ => const {},
  };

  String? get _positionLabel {
    if (pane.unitCount <= 0 || pane.unit <= 0) return null;
    final unit = unitName(pane.unitLabel);
    return tr(
      '${pane.unitLabel} ${pane.unit} di ${pane.unitCount}',
      '$unit ${pane.unit} of ${pane.unitCount}',
    );
  }

  /// Scorciatoie con Ctrl (e ⌘ su macOS).
  Map<ShortcutActivator, VoidCallback> get _shortcuts {
    final out = <ShortcutActivator, VoidCallback>{};
    void both(LogicalKeyboardKey key, VoidCallback f) {
      out[SingleActivator(key, control: true)] = f;
      out[SingleActivator(key, meta: true)] = f;
    }

    for (final k in [
      LogicalKeyboardKey.equal,
      LogicalKeyboardKey.add,
      LogicalKeyboardKey.numpadAdd,
    ]) {
      both(k, () => pane.zoom(1));
    }
    for (final k in [
      LogicalKeyboardKey.minus,
      LogicalKeyboardKey.numpadSubtract,
    ]) {
      both(k, () => pane.zoom(-1));
    }
    for (final k in [LogicalKeyboardKey.digit0, LogicalKeyboardKey.numpad0]) {
      both(k, () => pane.zoom(0));
    }
    both(LogicalKeyboardKey.keyD, _addBookmark);
    // ⌘G su macOS è "trova successivo": qui solo Ctrl+G.
    out[const SingleActivator(LogicalKeyboardKey.keyG, control: true)] =
        _goToDialog;
    out[const SingleActivator(LogicalKeyboardKey.f11)] = _toggleFullscreen;
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_Loaded>(
      future: _future,
      builder: (context, snap) {
        final l = snap.data;
        if (snap.hasError) {
          // errore imprevisto: messaggio con «Apri con…» e «Condividi»,
          // come per i file che il lettore non mostra
          return Scaffold(
            appBar: AppBar(title: Text(_title)),
            body: _infoView(
              format: detectFormat(widget.path),
              message: tr(
                'Impossibile aprire il file nell\'app: prova con un\'altra '
                    'app.',
                'Cannot open the file in the app: try another app.',
              ),
            ),
          );
        }
        if (l == null) {
          return Scaffold(
            appBar: AppBar(
              title: Text(_title, overflow: TextOverflow.ellipsis),
            ),
            body: const Center(child: CircularProgressIndicator()),
          );
        }
        return _scaffoldFor(context, l);
      },
    );
  }

  Widget _scaffoldFor(BuildContext context, _Loaded l) {
    final t = context.tokens;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final actions = _actions(l.content);
    var notice = _noticeHidden ? null : _notice(l.content);
    if (notice == null && actions.isNotEmpty && !_noticeHidden) {
      notice = actions.contains(ReaderAction.oneNote)
          ? tr(
              'Per la sezione completa usa OneNote.',
              'Use OneNote for the complete section.',
            )
          : tr(
              'Per la resa completa aprilo con un\'altra app.',
              'For the full rendering, open it with another app.',
            );
    }
    final pos = _positionLabel;
    final hasDrawer = pane.hasPositions || pane.outline.isNotEmpty;
    final canBookmark = pane.hasPositions && _store != null;
    final body = FindShortcuts(
      onFind: _openFind,
      onClose: _closeFind,
      onNext: _findOpen ? () => pane.step(1) : null,
      onPrevious: _findOpen ? () => pane.step(-1) : null,
      extra: _shortcuts,
      child: Column(
        children: [
          if (_findOpen)
            FindBar(
              controller: _query,
              focusNode: _queryFocus,
              onChanged: pane.find,
              onNext: () => pane.step(1),
              onPrevious: () => pane.step(-1),
              onClose: _closeFind,
              total: pane.matchCount,
              current: pane.matchIndex,
              searching: pane.searching,
            ),
          if (notice != null && !_fullscreen)
            // l'avviso non occupa più di un terzo dell'altezza: con la finestra
            // bassa e i caratteri grandi scorre invece di spingere fuori il
            // documento (Column senza spazio)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height / 3,
              ),
              child: SingleChildScrollView(
                child: Material(
                  color: t.navActive.first.withValues(alpha: 0.18),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                    // testo e pulsanti in una riga se c'è posto, altrimenti i
                    // pulsanti vanno sotto (finestra stretta, caratteri grandi:
                    // il testo non resta senza larghezza)
                    child: AdaptiveActionRow(
                      leading: Icon(
                        Icons.info_outline,
                        size: 18,
                        color: t.cyanSoft,
                      ),
                      gap: 10,
                      minBody: 160,
                      body: Text(
                        notice,
                        style: TextStyle(fontSize: 12, color: t.textSecondary),
                      ),
                      actionLabel: [
                        if (actions.contains(ReaderAction.oneNote)) 'OneNote',
                        if (actions.contains(ReaderAction.openWith))
                          tr('Apri con…', 'Open with…'),
                      ].join(' '),
                      actionExtra:
                          40.0 +
                          48.0 *
                              [
                                actions.contains(ReaderAction.oneNote),
                                actions.contains(ReaderAction.openWith),
                              ].where((x) => x).length,
                      action: Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (actions.contains(ReaderAction.oneNote))
                            TextButton(
                              onPressed: _openOneNote,
                              child: const Text('OneNote'),
                            ),
                          if (actions.contains(ReaderAction.openWith))
                            TextButton(
                              onPressed: _openWith,
                              child: Text(tr('Apri con…', 'Open with…')),
                            ),
                          IconButton(
                            tooltip: tr('Nascondi', 'Hide'),
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () =>
                                setState(() => _noticeHidden = true),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            child: Stack(
              children: [
                // Vista creata una volta sola: pagina, ricerca e zoom
                // aggiornano la barra senza ricostruire il documento.
                Positioned.fill(
                  child: RepaintBoundary(child: _content ??= _view(l)),
                ),
                if (_fullscreen)
                  Positioned(
                    top: MediaQuery.paddingOf(context).top + 8,
                    right: 8,
                    child: IconButton.filledTonal(
                      tooltip: tr(
                        'Esci da schermo intero (F11)',
                        'Exit full screen (F11)',
                      ),
                      icon: const Icon(Icons.fullscreen_exit),
                      onPressed: _toggleFullscreen,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    final menu = PopupMenuButton<String>(
      tooltip: tr('Altro', 'More'),
      onSelected: (v) => switch (v) {
        'zoomIn' => pane.zoom(1),
        'zoomOut' => pane.zoom(-1),
        'zoomReset' => pane.zoom(0),
        'fit' => pane.toggleFit(),
        'bookmark' => _addBookmark(),
        'full' => _toggleFullscreen(),
        'copy' => _copyAll(),
        'open' => _openWith(),
        'share' => _share(),
        'info' => _info(l.format),
        final v when v.startsWith('cloud:') => _openCloudItem(v),
        _ => null,
      },
      itemBuilder: (_) => [
        if (pane.canZoom) ...[
          PopupMenuItem(
            value: 'zoomIn',
            child: _MenuRow(
              Icons.zoom_in,
              tr('Ingrandisci', 'Zoom in'),
              'Ctrl +',
            ),
          ),
          PopupMenuItem(
            value: 'zoomOut',
            child: _MenuRow(Icons.zoom_out, tr('Riduci', 'Zoom out'), 'Ctrl −'),
          ),
          PopupMenuItem(
            value: 'zoomReset',
            child: _MenuRow(
              Icons.fit_screen_outlined,
              l.content is PdfContent
                  ? tr('Adatta alla larghezza', 'Fit to width')
                  : tr('Dimensione normale', 'Normal size'),
              'Ctrl 0',
            ),
          ),
        ],
        if (pane.onToggleFit != null)
          CheckedPopupMenuItem(
            value: 'fit',
            checked: pane.fitWidth,
            child: Text(tr('Testo a tutta larghezza', 'Full-width text')),
          ),
        if (narrow && canBookmark)
          PopupMenuItem(
            value: 'bookmark',
            child: _MenuRow(
              Icons.bookmark_add_outlined,
              tr('Aggiungi segnalibro', 'Add bookmark'),
              'Ctrl D',
            ),
          ),
        if (narrow)
          PopupMenuItem(
            value: 'full',
            child: _MenuRow(
              Icons.fullscreen,
              tr('Schermo intero', 'Full screen'),
              'F11',
            ),
          ),
        if (pane.plainText != null)
          PopupMenuItem(
            value: 'copy',
            child: _MenuRow(
              Icons.copy_all_outlined,
              tr('Copia tutto il testo', 'Copy all text'),
              null,
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'open',
          child: _MenuRow(
            Icons.open_in_new,
            tr('Apri con…', 'Open with…'),
            null,
          ),
        ),
        for (final (i, o) in _cloud.value.indexed)
          PopupMenuItem(
            value: 'cloud:$i',
            child: _MenuRow(Icons.cloud_outlined, o.label, null),
          ),
        PopupMenuItem(
          value: 'share',
          child: _MenuRow(Icons.ios_share, tr('Condividi', 'Share'), null),
        ),
        PopupMenuItem(
          value: 'info',
          child: _MenuRow(
            Icons.info_outline,
            tr('Informazioni file', 'File information'),
            null,
          ),
        ),
      ],
    );
    return Scaffold(
      key: _scaffold,
      appBar: _fullscreen
          ? null
          : AppBar(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_title, overflow: TextOverflow.ellipsis),
                  Text(
                    pos ?? l.format.label,
                    style: TextStyle(
                      fontSize: 12,
                      color: pos == null ? t.textMuted : t.cyanSoft,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
              actions: [
                if (pane.canFind)
                  IconButton(
                    tooltip: tr(
                      'Trova nel testo (Ctrl+F)',
                      'Find in text (Ctrl+F)',
                    ),
                    icon: const Icon(Icons.search),
                    onPressed: _openFind,
                  ),
                if (pane.canGoTo)
                  IconButton(
                    tooltip: pane.unitLabel == 'Pagina'
                        ? tr('Vai alla pagina (Ctrl+G)', 'Go to page (Ctrl+G)')
                        : tr('Vai a… (Ctrl+G)', 'Go to… (Ctrl+G)'),
                    icon: const Icon(Icons.find_in_page_outlined),
                    onPressed: _goToDialog,
                  ),
                if (hasDrawer)
                  IconButton(
                    tooltip: tr(
                      'Indice e segnalibri',
                      'Contents and bookmarks',
                    ),
                    icon: const Icon(Icons.toc),
                    onPressed: () => _scaffold.currentState?.openEndDrawer(),
                  ),
                if (!narrow && canBookmark)
                  IconButton(
                    tooltip: tr(
                      'Aggiungi segnalibro (Ctrl+D)',
                      'Add bookmark (Ctrl+D)',
                    ),
                    icon: const Icon(Icons.bookmark_add_outlined),
                    onPressed: _addBookmark,
                  ),
                if (!narrow)
                  IconButton(
                    tooltip: tr('Schermo intero (F11)', 'Full screen (F11)'),
                    icon: const Icon(Icons.fullscreen),
                    onPressed: _toggleFullscreen,
                  ),
                menu,
              ],
            ),
      endDrawer: hasDrawer
          ? ReaderOutlineDrawer(
              outline: pane.outline,
              bookmarks: _bookmarks,
              current: pane.position,
              canBookmark: canBookmark,
              onGo: (pos) {
                Navigator.of(context).pop();
                pane.goToPosition(pos);
              },
              onAddBookmark: () {
                Navigator.of(context).pop();
                _addBookmark();
              },
              onRemoveBookmark: _removeBookmark,
            )
          : null,
      body: body,
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow(this.icon, this.label, this.shortcut);
  final IconData icon;
  final String label;
  final String? shortcut;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 20),
      const SizedBox(width: 12),
      Expanded(child: Text(label)),
      if (shortcut != null)
        Text(
          shortcut!,
          style: TextStyle(fontSize: 12, color: context.tokens.textMuted),
        ),
    ],
  );
}

/// Indice del documento e segnalibri del file.
class ReaderOutlineDrawer extends StatelessWidget {
  const ReaderOutlineDrawer({
    super.key,
    required this.outline,
    required this.bookmarks,
    required this.current,
    required this.canBookmark,
    required this.onGo,
    required this.onAddBookmark,
    required this.onRemoveBookmark,
  });

  final List<ReaderTocItem> outline;
  final List<ReaderBookmark> bookmarks;
  final int current;
  final bool canBookmark;
  final ValueChanged<int> onGo;
  final VoidCallback onAddBookmark;
  final ValueChanged<ReaderBookmark> onRemoveBookmark;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    // Voce dell'indice in cui si trova la posizione corrente.
    var active = -1;
    for (var i = 0; i < outline.length; i++) {
      if (outline[i].position <= current) active = i;
    }
    return Drawer(
      width: 340,
      child: DefaultTabController(
        length: 2,
        child: SafeArea(
          child: Column(
            children: [
              TabBar(
                labelColor: t.navActiveText,
                indicatorColor: t.cyan,
                tabs: [
                  Tab(text: tr('Indice', 'Contents')),
                  Tab(
                    text: bookmarks.isEmpty
                        ? tr('Segnalibri', 'Bookmarks')
                        : tr(
                            'Segnalibri (${bookmarks.length})',
                            'Bookmarks (${bookmarks.length})',
                          ),
                  ),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    outline.isEmpty
                        ? EmptyState(
                            icon: Icons.toc,
                            message: tr(
                              'Questo file non ha un indice.',
                              'This file has no table of contents.',
                            ),
                          )
                        : ListView.builder(
                            itemCount: outline.length,
                            itemBuilder: (context, i) {
                              final e = outline[i];
                              return ListTile(
                                dense: true,
                                selected: i == active,
                                selectedColor: t.cyanSoft,
                                contentPadding: EdgeInsets.only(
                                  left: 16.0 + 16 * e.level.clamp(0, 6),
                                  right: 12,
                                ),
                                title: Text(
                                  e.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: e.level == 0
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ),
                                ),
                                onTap: () => onGo(e.position),
                              );
                            },
                          ),
                    Column(
                      children: [
                        if (canBookmark)
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                onPressed: onAddBookmark,
                                icon: const Icon(Icons.bookmark_add_outlined),
                                label: Text(
                                  tr(
                                    'Aggiungi segnalibro qui',
                                    'Add bookmark here',
                                  ),
                                ),
                              ),
                            ),
                          ),
                        Expanded(
                          child: bookmarks.isEmpty
                              ? EmptyState(
                                  icon: Icons.bookmark_border,
                                  message: tr(
                                    'Nessun segnalibro in questo file.',
                                    'No bookmarks in this file.',
                                  ),
                                )
                              : ListView(
                                  children: [
                                    for (final b in bookmarks)
                                      ListTile(
                                        leading: Icon(
                                          Icons.bookmark,
                                          color: t.cyanSoft,
                                        ),
                                        title: Text(
                                          b.label.isEmpty ? '- -' : b.label,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        onTap: () => onGo(b.position),
                                        trailing: IconButton(
                                          tooltip: tr(
                                            'Elimina segnalibro',
                                            'Delete bookmark',
                                          ),
                                          icon: const Icon(
                                            Icons.delete_outline,
                                          ),
                                          onPressed: () => onRemoveBookmark(b),
                                        ),
                                      ),
                                  ],
                                ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Finestra "Vai a…": possiede il proprio controller, così non viene
/// eliminato mentre l'animazione di chiusura lo usa ancora.
class GoToDialog extends StatefulWidget {
  const GoToDialog({
    super.key,
    required this.label,
    required this.current,
    required this.count,
  });
  final String label;
  final int current;
  final int count;

  @override
  State<GoToDialog> createState() => _GoToDialogState();
}

class _GoToDialogState extends State<GoToDialog> {
  late final _ctrl = TextEditingController(text: '${widget.current}');

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, int.tryParse(_ctrl.text.trim()));

  @override
  Widget build(BuildContext context) {
    final label = widget.label;
    return AlertDialog(
      scrollable: true,
      title: Text(
        label == 'Pagina'
            ? tr('Vai alla pagina', 'Go to page')
            : tr(
                'Vai a: ${label.toLowerCase()}',
                'Go to: ${unitName(label).toLowerCase()}',
              ),
      ),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(
          labelText: '${unitName(label)} (1–${widget.count})',
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annulla', 'Cancel')),
        ),
        FilledButton(onPressed: _submit, child: Text(tr('Vai', 'Go'))),
      ],
    );
  }
}
