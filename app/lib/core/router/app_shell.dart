import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:provider/provider.dart';

import '../../features/books/books_screen.dart';
import '../../features/cloud/incoming_files_host.dart';
import '../../features/courses/courses_screen.dart';
import '../../features/dashboard/dashboard_screen.dart';
import '../../features/exams/exam_detail.dart';
import '../../features/exams/exams_screen.dart';
import '../../features/exams/previous_years_screen.dart'
    show PreviousYearsScreen, openPreviousYears;
import '../../features/links/links_screen.dart';
import '../../features/links/whisper_card.dart' show WhisperCard;
import '../../features/notes/notes_screen.dart';
import '../../features/notes/recorder/overlay_logic.dart';
import '../../features/perks/perks_screen.dart';
import '../../features/reader/files_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/study/focus/focus_screen.dart' show openFocusScreen;
import '../../features/study/study_screen.dart';
import '../../features/study/study_sessions_tab.dart'
    show StudySessionsPage, StudySessionsTab;
import '../feedback/app_modals.dart';
import '../feedback/feedback_service.dart';
import '../feedback/motion.dart' show motion;
import '../i18n/lang.dart';
import '../reminders/notification_plan.dart';
import '../services/app_services.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import 'back_guard.dart';
import 'section_stack.dart';

class AppDestination {
  const AppDestination(this.label, this.icon, this.selectedIcon, this.builder);
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final WidgetBuilder builder;

  /// Nome mostrato all'utente; [label] resta l'identificativo italiano
  /// (`AppShell.goTo`, rotte).
  String get display => switch (label) {
    'Home' => 'Home',
    'Registra' => tr('Registra', 'Record'),
    'Studio' => tr('Studio', 'Study'),
    'Esami' => tr('Esami', 'Exams'),
    'Libri' => tr('Libri', 'Books'),
    'Insegnamenti' => tr('Insegnamenti', 'Courses'),
    'File' => tr('File', 'Files'),
    'Collegamenti' => tr('Collegamenti', 'Connections'),
    'Vantaggi' => tr('Vantaggi', 'Perks'),
    'Impostazioni' => tr('Impostazioni', 'Settings'),
    _ => label,
  };
}

/// Sezioni dell'app. Le prime [_AppShellState._mobilePrimary] sono nella barra
/// in basso sul telefono, le altre in "Altro".
final List<AppDestination> kDestinations = [
  AppDestination(
    'Home',
    Icons.dashboard_outlined,
    Icons.dashboard,
    (_) => const DashboardScreen(),
  ),
  AppDestination(
    'Registra',
    Icons.mic_none_outlined,
    Icons.mic,
    (_) => const NotesScreen(),
  ),
  AppDestination(
    'Studio',
    Icons.timer_outlined,
    Icons.timer,
    (_) => const StudyScreen(),
  ),
  AppDestination(
    'Esami',
    Icons.assignment_outlined,
    Icons.assignment,
    (_) => const ExamsScreen(),
  ),
  AppDestination(
    'Libri',
    Icons.menu_book_outlined,
    Icons.menu_book,
    (_) => const BooksScreen(),
  ),
  AppDestination(
    'Insegnamenti',
    Icons.school_outlined,
    Icons.school,
    (_) => const CoursesScreen(),
  ),
  // «File» tra «Insegnamenti» e «Collegamenti»
  AppDestination(
    'File',
    Icons.folder_open_outlined,
    Icons.folder_open,
    (_) => const FilesScreen(),
  ),
  AppDestination(
    'Collegamenti',
    Icons.hub_outlined,
    Icons.hub,
    (_) => const LinksScreen(),
  ),
  // offerte per studenti con l'email universitaria
  AppDestination(
    'Vantaggi',
    Icons.local_offer_outlined,
    Icons.local_offer,
    (_) => const PerksScreen(),
  ),
  AppDestination(
    'Impostazioni',
    Icons.settings_outlined,
    Icons.settings,
    (_) => const SettingsScreen(),
  ),
];

/// Su smartphone: barra in basso con le 4 sezioni principali + "Altro".
/// Su desktop/tablet largo: NavigationRail con tutte le sezioni.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  /// Permette a una schermata (es. dashboard) di cambiare sezione.
  static void goTo(BuildContext context, String label) {
    context.findAncestorStateOfType<_AppShellState>()?._select(
      kDestinations.indexWhere((d) => d.label == label),
    );
  }

  /// Sezioni preparate nascoste dopo l'avvio (le altre della barra in basso,
  /// vedi [SectionStack.prefetch]). Le prove possono spegnerlo.
  @visibleForTesting
  static bool prefetchSections = true;

  /// `registra:avvia` avvia subito la registrazione solo su Android, dove il
  /// lato nativo la accetta solo dai widget dell'app (codice segreto in
  /// WidgetSupport.routeOf). Su iOS e macOS lo schema `uninotes://` lo può
  /// aprire qualunque app o pagina web: lì la rotta apre solo il
  /// registratore. Le prove lo accendono.
  @visibleForTesting
  static bool quickStartFromWidget = Platform.isAndroid;

  /// Pila di pagine per sezione (decisione C-4): su desktop (Windows, macOS,
  /// Linux) ogni sezione ha il suo Navigator, a qualunque larghezza della
  /// finestra, così l'albero non cambia ridimensionandola. Su telefono e
  /// tablet no: le pagine si aprono sul Navigator dell'app, come prima.
  /// Le prove e il banco delle schermate lo possono forzare.
  @visibleForTesting
  static bool? sectionNavigatorsOverride;

  static bool get _sectionNavigators =>
      sectionNavigatorsOverride ??
      switch (defaultTargetPlatform) {
        TargetPlatform.windows ||
        TargetPlatform.macOS ||
        TargetPlatform.linux => true,
        _ => false,
      };

  /// Apre [route] nella sezione [label], da fuori delle sezioni (avvisi,
  /// riquadri flottanti): la sezione diventa visibile e la pagina va nella
  /// sua pila. False se non c'è la shell o le sezioni non hanno una pila
  /// (telefono): chi chiama apre la pagina sul Navigator dell'app.
  static bool openInSection(String label, Route<void> route) {
    final shell = _AppShellState._live;
    if (shell == null || !shell.mounted || !shell._nested) return false;
    final i = kDestinations.indexWhere((d) => d.label == label);
    if (i < 0) return false;
    shell._inSection(i, (nav) => unawaited(nav.push(route)));
    return true;
  }

  /// Riporta in vista la pagina [route] di una sezione (tocco sul riquadro
  /// «In riproduzione»): la sua sezione diventa visibile e si chiudono le
  /// pagine aperte sopra di lei. Le schermate sopra tutta l'app (Focus,
  /// registratore) si chiudono: continuano nei loro riquadri.
  static void reveal(Route<dynamic> route) {
    final shell = _AppShellState._live;
    final nav = route.navigator;
    if (shell == null || !shell.mounted || nav == null || !route.isActive) {
      return;
    }
    final i = shell._navs?.indexWhere((n) => n.state == nav) ?? -1;
    if (i < 0) return;
    final root = Navigator.of(shell.context);
    if (root != nav) root.popUntil((r) => r.isFirst);
    shell._select(i);
    nav.popUntil((r) => r == route);
  }

  /// Chi ha chiesto lo schermo intero da una pagina di sezione (lettore,
  /// F11): finché c'è, la colonna delle sezioni (o la barra in basso, con la
  /// finestra stretta) è nascosta. Cambiando sezione si spegne: chi l'ha
  /// chiesto ascolta e torna normale.
  static final ValueNotifier<Object?> fullscreenOwner = ValueNotifier(null);

  /// Accende o spegne lo schermo intero per [owner] (spegne solo il suo).
  static void setFullscreen(Object owner, bool on) {
    if (on) {
      fullscreenOwner.value = owner;
    } else if (fullscreenOwner.value == owner) {
      fullscreenOwner.value = null;
    }
  }

  /// Navigator delle sezioni già costruite (vuoto senza pile, telefono).
  @visibleForTesting
  static List<NavigatorState> get debugSectionNavigators => [
    for (final n in _AppShellState._live?._navs ?? const <SectionNavigator>[])
      if (n.state case final s? when s.mounted) s,
  ];

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  static const _mobilePrimary = 4; // Home, Registra, Studio, Esami

  /// Preparate nascoste dopo l'avvio: le altre sezioni della barra in basso
  /// (le più usate; le altre si costruiscono alla prima apertura).
  static final List<int> _prefetch = [
    for (var i = 1; i < _mobilePrimary; i++) i,
  ];
  int _index = 0;
  late final AppServices _services = context.read<AppServices>();

  /// La pila delle sezioni resta la stessa anche quando la finestra passa
  /// dalla barra in basso alla colonna di navigazione (rotazione del tablet,
  /// finestra ridimensionata): le sezioni non si ricostruiscono.
  final _stack = GlobalKey<SectionStackState>();

  /// Scorrimento principale di ogni sezione.
  final List<ScrollController> _scrollers = [
    for (var i = 0; i < kDestinations.length; i++) ScrollController(),
  ];

  /// Cambia quando cambiano corso, percorso o anno mostrato: le sezioni
  /// nascoste si ricostruiscono da zero (filtri e scelte del corso di prima).
  Object? _resetKey;

  /// Shell montata (per [AppShell.openInSection]).
  static _AppShellState? _live;

  /// Pila di pagine per sezione (desktop), decisa una volta all'avvio.
  late final bool _nested = AppShell._sectionNavigators;

  /// Navigator di ogni sezione (solo con [_nested]).
  late final List<SectionNavigator>? _navs = _nested
      ? [
          for (var i = 0; i < kDestinations.length; i++)
            SectionNavigator()..addListener(_onSectionPages),
        ]
      : null;

  /// Navigator della sezione visibile, se ha una pila e già esiste.
  NavigatorState? get _activeNav {
    final s = _navs?[_index].state;
    return s != null && s.mounted ? s : null;
  }

  /// Una pagina aperta o chiusa in una sezione: l'«Indietro» di sistema
  /// cambia (vedi [build]).
  void _onSectionPages() {
    if (mounted) setState(() {});
  }

  /// [user]: tocco sulla barra o sulla colonna. Sulla voce già attiva: se la
  /// sezione ha pagine aperte torna alla sua prima schermata, altrimenti la
  /// riporta in cima (come su iOS).
  void _select(int i, {bool user = false}) {
    if (i < 0) return;
    if (i == _index) {
      if (!user) return;
      final nav = _activeNav;
      if (nav != null && nav.canPop()) {
        nav.popUntil((r) => r.isFirst);
      } else {
        _stack.currentState?.scrollToTop();
      }
      return;
    }
    // lo schermo intero è della pagina che si lascia
    AppShell.fullscreenOwner.value = null;
    setState(() => _index = i);
  }

  /// Si chiama anche mentre si chiude una pagina (albero bloccato): allora
  /// il ridisegno va al fotogramma dopo.
  void _onFullscreen() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  /// Fa vedere la sezione [i] e chiama [open] con il suo Navigator. La
  /// sezione si costruisce alla prima apertura: se il suo Navigator non c'è
  /// ancora si riprova ai fotogrammi successivi. Solo con [_nested].
  void _inSection(int i, void Function(NavigatorState nav) open) {
    _select(i);
    void attempt(int n) {
      if (!mounted) return;
      final nav = _navs?[i].state;
      if (nav != null && nav.mounted) {
        open(nav);
      } else if (n < 10) {
        WidgetsBinding.instance
          ..addPostFrameCallback((_) => attempt(n + 1))
          ..scheduleFrame();
      }
    }

    attempt(0);
  }

  /// Pagine aperte da notifiche e widget nelle pile delle sezioni (una sola
  /// per richiesta, anche con due tocchi ravvicinati).
  final Map<Object, Route<void>> _linkPages = {};

  /// Apre (o riporta in vista) la pagina [key] nella pila della sezione [i].
  void _openLinkPage(int i, Object key, Route<void> Function() build) {
    _inSection(i, (nav) {
      final open = _linkPages[key];
      if (open != null && open.isActive && open.navigator == nav) {
        nav.popUntil((r) => r == open);
        return;
      }
      final page = build();
      _linkPages[key] = page;
      unawaited(
        nav.push(page).whenComplete(() {
          if (_linkPages[key] == page) _linkPages.remove(key);
        }),
      );
    });
  }

  Object _currentResetKey() {
    final p = _services.profile.value;
    return (
      p?.universityId,
      p?.degreeId,
      p?.curriculum,
      p?.currentYear,
      p?.startYear,
      p?.referenceAa.label,
      _services.selectedYear.value,
    );
  }

  void _onProfile() {
    final k = _currentResetKey();
    if (k != _resetKey && mounted) setState(() => _resetKey = k);
  }

  @override
  void initState() {
    super.initState();
    _live = this;
    if (_nested) BackGuard.innerNavigator = () => _activeNav;
    _resetKey = _currentResetKey();
    _services.profile.addListener(_onProfile);
    _services.selectedYear.addListener(_onProfile);
    _services.openRoute.addListener(_openRequested);
    AppShell.fullscreenOwner.addListener(_onFullscreen);
    // richiesta arrivata prima della shell (app aperta da una notifica)
    WidgetsBinding.instance.addPostFrameCallback((_) => _openRequested());
    // card di Whisper in Collegamenti già pronta alla prima apertura
    if (AppShell.prefetchSections) {
      _whisperPrefetch = Timer(
        const Duration(seconds: 4),
        () => WhisperCard.prefetch(_services.whisper),
      );
    }
  }

  Timer? _whisperPrefetch;

  /// Sessioni Studio aperta sopra una pagina dalla notifica del cronometro.
  MaterialPageRoute<void>? _stopwatchPage;

  @override
  void dispose() {
    if (_live == this) _live = null;
    if (_nested) BackGuard.innerNavigator = null;
    for (final n in _navs ?? const <SectionNavigator>[]) {
      n.dispose();
    }
    _whisperPrefetch?.cancel();
    _services.openRoute.removeListener(_openRequested);
    AppShell.fullscreenOwner.removeListener(_onFullscreen);
    _services.profile.removeListener(_onProfile);
    _services.selectedYear.removeListener(_onProfile);
    for (final c in _scrollers) {
      c.dispose();
    }
    super.dispose();
  }

  /// Apre la schermata chiesta da una notifica o da un widget della Home.
  void _openRequested() {
    if (!mounted) return;
    final route = _services.openRoute.take();
    if (route == null) return;
    int byLabel(String l) => kDestinations.indexWhere((d) => d.label == l);
    final examId = AppRoutes.examId(route);
    if (examId != null) {
      MaterialPageRoute<void> page() => MaterialPageRoute<void>(
        builder: (_) => ExamDetailScreen(examId: examId),
      );
      if (_nested) {
        // desktop: il dettaglio nella pila di Esami
        _openLinkPage(byLabel('Esami'), ('esame', examId), page);
      } else {
        _select(byLabel('Esami'));
        Navigator.of(context).push(page());
      }
    } else if (route == AppRoutes.focus) {
      // notifica della sessione Focus: Studio → Focus e la sessione in corso
      StudyScreen.initialTab = StudyScreen.focusTab;
      _select(byLabel('Studio'));
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        // app aperta dalla notifica (avvio a freddo): la sessione rimasta
        // aperta si rilegge dopo i promemoria, cioè dopo questo tocco; si
        // aspetta la lettura (la stessa dell'avvio) prima di decidere
        try {
          await _services.focus.load();
        } catch (_) {}
        if (mounted &&
            _services.focus.active &&
            !_services.focus.screenVisible) {
          unawaited(openFocusScreen(context));
        }
      });
    } else if (route == AppRoutes.stopwatch) {
      // notifica del cronometro: Studio → Sessioni Studio, sul cronometro
      // (scheda e card del cronometro, anche sotto una pagina aperta)
      StudySessionsTab.showStopwatch();
      StudyScreen.initialTab = StudyScreen.focusTab;
      _select(byLabel('Studio'));
      final studio = byLabel('Studio');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // una pagina sopra tutta l'app (Focus, registratore) o, su desktop,
        // sopra la prima schermata di Studio: Sessioni Studio in una pagina
        // a sé sopra (una sola, anche con due tocchi ravvicinati)
        final overApp = ModalRoute.of(context)?.isCurrent == false;
        final sectionNav = _navs?[studio];
        final overSection = sectionNav?.hasPages ?? false;
        if (!overApp && !overSection) return;
        if (_stopwatchPage?.isActive ?? false) return;
        final page = MaterialPageRoute<void>(
          builder: (_) => const StudySessionsPage(),
        );
        _stopwatchPage = page;
        final nav = overApp ? Navigator.of(context) : sectionNav!.state!;
        unawaited(
          nav.push(page).whenComplete(() {
            if (_stopwatchPage == page) _stopwatchPage = null;
          }),
        );
      });
    } else if (route == AppRoutes.previousYears) {
      // promemoria degli esami degli anni precedenti: Esami → Anni precedenti
      if (_nested) {
        // desktop: nella pila di Esami
        _openLinkPage(
          byLabel('Esami'),
          'anni precedenti',
          () => MaterialPageRoute<void>(
            builder: (_) => const PreviousYearsScreen(),
          ),
        );
      } else {
        _select(byLabel('Esami'));
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) openPreviousYears(context);
        });
      }
    } else if (route == AppRoutes.record || route == AppRoutes.recordStart) {
      // widget «Registra lezione» (Android): la schermata del registratore
      // avvia subito la registrazione e poi torna alla schermata Home
      if (route == AppRoutes.recordStart && AppShell.quickStartFromWidget) {
        _services.recorder.requestQuickStart();
      }
      _select(byLabel('Registra'));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) openRecorder(context);
      });
    } else if (AppRoutes.section(route) case final label?) {
      _select(byLabel(label));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Indietro (tasto del telefono): da una sezione si torna alla Home,
    // dalla Home si esce dall'app. Con una registrazione in corso l'app va
    // in background e continua a registrare.
    final recorder = _services.recorder;
    final focus = _services.focus;
    return ListenableBuilder(
      listenable: Listenable.merge([recorder, focus]),
      builder: (context, child) {
        // anche una sessione Focus continua con l'app in background
        final recording = recorder.active || focus.active;
        // desktop: prima si chiude una pagina della sezione visibile
        final sectionNav = _activeNav;
        final sectionPages = sectionNav?.canPop() ?? false;
        return PopScope(
          canPop:
              _index == 0 &&
              !(recording && Platform.isAndroid) &&
              !sectionPages,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            final nav = _activeNav;
            if (nav != null && nav.canPop()) {
              unawaited(nav.maybePop());
              return;
            }
            switch (rootBackAction(
              index: _index,
              recording: recording,
              android: Platform.isAndroid,
            )) {
              case RootBack.home:
                _select(0);
              case RootBack.background:
                FlutterForegroundTask.minimizeApp();
              case RootBack.exit:
                break;
            }
          },
          child: child!,
        );
      },
      // file condivisi, aperti con l'app o trascinati sulla finestra (nella
      // sezione File il trascinamento apre il file, come prima)
      child: IncomingFilesHost(
        dropEnabled: kDestinations[_index].label != 'File',
        child: _buildShell(context),
      ),
    );
  }

  Widget _buildShell(BuildContext context) {
    // sezioni persistenti con il passaggio animato (section_stack.dart): ogni
    // sezione si costruisce alla prima apertura e poi resta viva nascosta,
    // quindi tornandoci non riparte da zero (niente cerchio di caricamento)
    final body = SectionStack(
      key: _stack,
      index: _index,
      count: kDestinations.length,
      builder: (context, i) => kDestinations[i].builder(context),
      controllers: _scrollers,
      navigators: _navs,
      resetKey: _resetKey,
      prefetch: AppShell.prefetchSections ? _prefetch : const [],
    );

    // tocco sulla barra di stato di iOS (lo gestisce lo Scaffold della
    // shell): riporta in cima la sezione visibile
    return PrimaryScrollController(
      controller: _scrollers[_index],
      child: _frame(context, body),
    );
  }

  Widget _frame(BuildContext context, Widget body) {
    // schermo intero di una pagina di sezione: colonna e barra nascoste
    // (Offstage: l'albero resta lo stesso, le sezioni non si ricostruiscono)
    final full = AppShell.fullscreenOwner.value != null;
    if (context.isWide) {
      final t = context.tokens;
      return Scaffold(
        body: Row(
          children: [
            Offstage(
              offstage: full,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: t.navGradient,
                  ),
                  border: Border(right: BorderSide(color: t.navBorder)),
                ),
                child: SafeArea(
                  // dieci voci con le etichette: con i caratteri grandi o la
                  // finestra bassa la colonna scorre invece di uscire dallo
                  // schermo (la rail non scorre da sola)
                  child: LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                      // non è la lista della sezione: fuori dallo scorrimento
                      // principale (barra di stato, «torna in cima»)
                      primary: false,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: IntrinsicHeight(
                          child: NavigationRail(
                            selectedIndex: _index,
                            onDestinationSelected: (i) =>
                                _select(i, user: true),
                            labelType: NavigationRailLabelType.all,
                            minWidth: 84,
                            destinations: [
                              for (final d in kDestinations)
                                NavigationRailDestination(
                                  icon: Icon(d.icon),
                                  selectedIcon: Icon(d.selectedIcon),
                                  label: Text(d.display),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(child: body),
          ],
        ),
      );
    }

    final inMore = _index >= _mobilePrimary;
    return Scaffold(
      extendBody: false,
      body: body,
      bottomNavigationBar: full
          ? null
          : GlassNavBar(
              selectedIndex: inMore ? _mobilePrimary : _index,
              onSelected: (i) {
                if (i < _mobilePrimary) {
                  _select(i, user: true);
                } else {
                  _openMore();
                }
              },
              items: [
                for (final d in kDestinations.take(_mobilePrimary))
                  (
                    icon: d.icon,
                    selectedIcon: d.selectedIcon,
                    label: d.display,
                  ),
                (
                  icon: Icons.more_horiz,
                  selectedIcon: Icons.more_horiz,
                  label: inMore
                      ? kDestinations[_index].display
                      : tr('Altro', 'More'),
                ),
              ],
            ),
    );
  }

  Future<void> _openMore() async {
    final i = await showAppSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        // scorre se la finestra è bassa (320 px in orizzontale) o i caratteri
        // sono grandi: l'elenco non esce dal foglio
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = _mobilePrimary; i < kDestinations.length; i++)
                ListTile(
                  leading: Icon(kDestinations[i].icon),
                  title: Text(kDestinations[i].display),
                  selected: i == _index,
                  onTap: () => Navigator.pop(c, i),
                ),
            ],
          ),
        ),
      ),
    );
    if (i != null) _select(i, user: true);
  }
}

/// Barra di navigazione in vetro (58 px, raggio 29): voce attiva azzurra.
class GlassNavBar extends StatelessWidget {
  const GlassNavBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<({IconData icon, IconData selectedIcon, String label})> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Container(
        height: 58,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(29),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: t.navGradient,
            stops: const [0, 0.55, 1],
          ),
          border: Border.all(color: t.navBorder),
          boxShadow: t.floatShadows,
        ),
        // 4 sopra e sotto: voci alte 48, la misura minima di un tocco
        // (con 5 erano 46)
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        child: LayoutBuilder(
          builder: (context, c) {
            final widths = navItemWidths(context, items, c.maxWidth);
            return Row(
              children: [
                for (var i = 0; i < items.length; i++)
                  SizedBox(
                    width: widths[i],
                    child: _NavItem(
                      item: items[i],
                      active: i == selectedIndex,
                      onTap: () => onSelected(i),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Stile dell'etichetta di una voce della barra.
TextStyle _navLabelStyle(BuildContext context, bool active, Color color) =>
    DefaultTextStyle.of(context).style.merge(
      TextStyle(
        fontSize: 11,
        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
        color: color,
      ),
    );

/// Scala dei caratteri delle etichette: barra alta 58, le voci crescono
/// fino a 1,3× con i caratteri grandi.
TextScaler _navScaler(BuildContext context) =>
    MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);

/// Larghezze delle voci della barra: uguali finché ogni etichetta ci sta
/// intera; se una è più lunga della sua parte («Impostazioni», «Collegamenti»
/// sul telefono) prende il posto che le serve e le altre si dividono il
/// resto. Se nemmeno così ci stanno tutte, le larghezze seguono la lunghezza
/// delle etichette e il testo si rimpicciolisce (FittedBox) invece di
/// troncarsi con i puntini.
List<double> navItemWidths(
  BuildContext context,
  List<({IconData icon, IconData selectedIcon, String label})> items,
  double total,
) {
  final n = items.length;
  if (n == 0 || !total.isFinite || total <= 0) {
    return List<double>.filled(n, 0);
  }
  final scaler = _navScaler(context);
  final dir = Directionality.of(context);
  // margine interno di ogni voce (4 + 4) e peso massimo (la voce attiva)
  const pad = 8.0;
  final need = <double>[
    for (final it in items)
      () {
        final p = TextPainter(
          text: TextSpan(
            text: it.label,
            style: _navLabelStyle(context, true, Colors.black),
          ),
          textDirection: dir,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final w = p.width + pad;
        p.dispose();
        return w;
      }(),
  ];
  final base = total / n;
  if (need.every((w) => w <= base)) return List<double>.filled(n, base);
  // le voci troppo lunghe prendono quanto serve, le altre dividono il resto
  final long = [
    for (var i = 0; i < n; i++)
      if (need[i] > base) i,
  ];
  final longSum = long.fold<double>(0, (a, i) => a + need[i]);
  final others = n - long.length;
  if (others > 0) {
    final rest = (total - longSum) / others;
    final maxOther = [
      for (var i = 0; i < n; i++)
        if (need[i] <= base) need[i],
    ].fold<double>(0, (a, b) => b > a ? b : a);
    if (rest >= maxOther) {
      return [for (var i = 0; i < n; i++) need[i] > base ? need[i] : rest];
    }
  }
  final sum = need.fold<double>(0, (a, b) => a + b);
  return [for (final w in need) w * total / sum];
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.item,
    required this.active,
    required this.onTap,
  });
  final ({IconData icon, IconData selectedIcon, String label}) item;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final color = active ? t.navActiveText : t.textMuted;
    return Semantics(
      selected: active,
      button: true,
      label: item.label,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () {
          AppFeedback.of(context).toggle();
          onTap();
        },
        child: AnimatedContainer(
          duration: motion(context, const Duration(milliseconds: 200)),
          curve: Curves.easeOutCubic,
          decoration: active
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: t.navActive,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: t.cyan.withValues(alpha: 0.35),
                      offset: const Offset(0, 6),
                      blurRadius: 16,
                      spreadRadius: -8,
                    ),
                  ],
                )
              : null,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                active ? item.selectedIcon : item.icon,
                size: 21,
                color: color,
                shadows: active
                    ? [
                        Shadow(
                          color: t.cyanSoft.withValues(alpha: 0.8),
                          blurRadius: 6,
                        ),
                      ]
                    : null,
              ),
              const SizedBox(height: 2),
              // il nome si legge sempre intero: la voce è larga quanto serve
              // (navItemWidths); se non c'è posto per tutti il testo si
              // rimpicciolisce, mai puntini
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    item.label,
                    maxLines: 1,
                    softWrap: false,
                    textScaler: _navScaler(context),
                    style: _navLabelStyle(context, active, color),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
