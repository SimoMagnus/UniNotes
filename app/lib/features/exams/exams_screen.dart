import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../core/constants/enums.dart';
import '../../core/feedback/app_modals.dart';
import '../../core/i18n/lang.dart';
import '../../core/theme/app_theme.dart';
import '../../models/exam.dart';
import '../../widgets/common.dart';
import '../../widgets/glass.dart';
import '../../widgets/tab_fit.dart';
import 'averages_tab.dart';
import 'exam_detail.dart';
import 'exam_form.dart';
import 'exam_stats.dart';
import 'pending_exams_tab.dart';
import 'taken_exams_tab.dart';

/// Sezione Esami: "Da sostenere", "Sostenuti", "Medie".
/// Su schermi larghi (Windows) mostra il dettaglio della prova a destra.
class ExamsScreen extends StatefulWidget {
  const ExamsScreen({super.key});

  @override
  State<ExamsScreen> createState() => _ExamsScreenState();
}

class _ExamsScreenState extends State<ExamsScreen>
    with SingleTickerProviderStateMixin {
  // Niente setState al cambio di scheda: prima, alla fine dell'animazione
  // verso o da «Medie», il pannello del dettaglio spariva o tornava e il
  // corpo passava da Row(…schede…) alle sole schede. Così tutto il TabBarView
  // si ricostruiva da capo (stato e scorrimento persi) e la larghezza saltava
  // da 3/5 a tutta la finestra: lo scatto visto su Windows. Ora la struttura
  // resta la stessa e il pannello segue l'animazione delle schede
  // ([_DetailPane]).
  late final TabController _tabs = TabController(length: 3, vsync: this);
  late final _PaneShift _shift = _PaneShift(_tabs.index);
  int? _selectedId;

  @override
  void dispose() {
    _shift.dispose();
    _tabs.dispose();
    super.dispose();
  }

  void _select(Exam e) {
    if (e.id == null) return;
    // in «Medie» il pannello a destra non c'è: il dettaglio si apre a pagina
    // intera come sul telefono (prima il tocco non mostrava niente)
    if (context.isWide && _tabs.index != 2) {
      setState(() => _selectedId = e.id);
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => ExamDetailScreen(examId: e.id!)),
      );
    }
  }

  /// «Nuova prova»: due scelte. L'esame a scelta fuori piano si indica nel
  /// modulo dell'esame finale (ultima voce del menù del corso).
  Future<void> _add() async {
    final kind = await showAppSheet<ExamKind>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        // scorre se lo spazio è poco (finestra bassa, caratteri grandi)
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.flag_outlined),
                title: Text(tr('Esame finale', 'Final exam')),
                subtitle: Text(
                  tr(
                    'Anche un esame a scelta fuori piano',
                    'Also an elective exam outside the study plan',
                  ),
                ),
                onTap: () => Navigator.pop(c, ExamKind.finalExam),
              ),
              ListTile(
                leading: const Icon(Icons.timelapse),
                title: Text(
                  tr('Prova in itinere o Esonero', 'Midterm or partial exam'),
                ),
                onTap: () => Navigator.pop(c, ExamKind.midterm),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || kind == null) return;
    await openExamForm(context, kind: kind);
  }

  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    final scrollTabs = tabsNeedScroll(context, [
      tr('Da sostenere', 'To take'),
      tr('Sostenuti', 'Taken'),
      tr('Medie', 'Averages'),
    ], MediaQuery.sizeOf(context).width);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Esami', 'Exams')),
        bottom: TabBar(
          controller: _tabs,
          // le scritte restano intere: con poco spazio le schede scorrono
          isScrollable: scrollTabs,
          // centrate se ci stanno, scorrono da sinistra solo se non ci stanno
          tabAlignment: scrollTabs ? TabAlignment.center : null,
          tabs: [
            Tab(
              text: tr('Da sostenere', 'To take'),
              icon: const Icon(Icons.event_note_outlined),
            ),
            Tab(
              text: tr('Sostenuti', 'Taken'),
              icon: const Icon(Icons.assignment_turned_in_outlined),
            ),
            Tab(
              text: tr('Medie', 'Averages'),
              icon: const Icon(Icons.calculate_outlined),
            ),
          ],
        ),
      ),
      floatingActionButton: GlowFab(
        onPressed: _add,
        icon: const Icon(Icons.add),
        label: Text(tr('Nuova prova', 'New test')),
      ),
      body: RevisionBuilder<ExamsData>(
        load: loadExamsData,
        builder: (context, data) {
          if (data.courses.isEmpty) {
            return EmptyState(
              icon: Icons.school_outlined,
              message: tr(
                'Nessun corso presente.\nAggiungi i tuoi corsi nella sezione Insegnamenti o aggiorna il database in Impostazioni.',
                'No courses yet.\nAdd your courses in the Courses section or update the database in Settings.',
              ),
            );
          }
          final pending = PendingExamsTab(
            data: data,
            selectedId: wide ? _selectedId : null,
            onSelect: _select,
          );
          final taken = TakenExamsTab(
            data: data,
            selectedId: wide ? _selectedId : null,
            onSelect: _select,
          );
          final averages = AveragesTab(data: data, onSelect: _select);
          if (!wide) {
            // tornando larghi il TabBarView nuovo parte dalla scheda attuale
            _shift.reset(_tabs.index);
            return TabBarView(
              controller: _tabs,
              children: [pending, taken, averages],
            );
          }
          // PC: «Da sostenere» e «Sostenuti» lasciano libera a destra la
          // larghezza del pannello (2/5), che sta sopra le schede e scorre
          // via insieme a «Sostenuti» quando entra «Medie» (a tutta
          // larghezza). Durante il passaggio cambia solo la traslazione del
          // pannello: nessuna ricostruzione e nessuna nuova misura.
          return LayoutBuilder(
            builder: (context, box) {
              final paneWidth = (box.maxWidth - 1) * 2 / 5 + 1;
              Widget leaveRoom(Widget tab) => Row(
                children: [
                  Expanded(child: tab),
                  SizedBox(width: paneWidth),
                ],
              );
              // il pannello che scorre via è solo traslato (Transform): lo
              // Stack non lo vede uscire e senza questo taglio il pannello
              // si disegnava sopra la barra delle sezioni a sinistra
              return ClipRect(
                child: Stack(
                  children: [
                    Positioned.fill(
                      // le liste che scorrono fra «Da sostenere» e
                      // «Sostenuti» non passano sotto il pannello: il suo
                      // rettangolo è tagliato via dal disegno delle schede
                      child: ClipPath(
                        clipper: _PaneHole(_shift, paneWidth),
                        // rettangoli dritti: niente antialias su tutta la
                        // superficie delle schede
                        clipBehavior: Clip.hardEdge,
                        child: NotificationListener<ScrollNotification>(
                          onNotification: _shift.onScroll,
                          child: TabBarView(
                            controller: _tabs,
                            children: [
                              leaveRoom(pending),
                              leaveRoom(taken),
                              // posto vero di «Medie» per il pannello
                              _MedieProbe(shift: _shift, child: averages),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 0,
                      bottom: 0,
                      right: 0,
                      width: paneWidth,
                      child: _DetailPane(
                        shift: _shift,
                        pageWidth: box.maxWidth,
                        child: Row(
                          children: [
                            const VerticalDivider(width: 1),
                            Expanded(
                              child: _selectedId == null
                                  ? EmptyState(
                                      icon: Icons.touch_app_outlined,
                                      message: tr(
                                        'Seleziona un esame o una prova per vederne il dettaglio.',
                                        'Select an exam or a test to see its details.',
                                      ),
                                    )
                                  : ExamDetailView(
                                      key: ValueKey(_selectedId),
                                      examId: _selectedId!,
                                      onDeleted: () =>
                                          setState(() => _selectedId = null),
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Quanto il pannello del dettaglio è uscito: 0 al suo posto (accanto a «Da
/// sostenere» e «Sostenuti»), 1 fuori (su «Medie»).
///
/// Si legge dalla posizione vera delle pagine del TabBarView (eventi di
/// scorrimento), non dal valore dell'animazione del TabController: con un
/// tocco su una scheda a due posti il TabBarView mette la pagina di partenza
/// accanto a «Medie» e scorre di una sola larghezza, e con un tocco a metà
/// di un altro passaggio pagina e valore non vanno più insieme (05/12/2026:
/// pannello fuori posto di centinaia di pixel).
///
/// Il pannello sta attaccato a sinistra di «Medie», ovunque sia: nel salto
/// all'indietro «Medie» → «Da sostenere» il TabBarView sposta «Medie» al
/// secondo posto e scorre da lì (06/12/2026: con «Medie» data sempre per
/// terza il pannello restava fermo e si vedeva una striscia vuota). Il posto
/// vero di «Medie» si legge dalla sua posizione nella lista delle pagine
/// ([_MedieProbe], layoutOffset); spostamento = posizione - (posto - 1), fra 0 e
/// 1. Il valore si legge al momento del disegno (buco nelle schede e
/// traslazione del pannello), dopo la disposizione delle pagine dello
/// stesso fotogramma: il primo fotogramma di un salto è già giusto.
class _PaneShift extends ChangeNotifier {
  _PaneShift(int index) : _page = index.toDouble();

  /// Pagina «Medie» quando è disposta (solo nella disposizione larga).
  RenderObject? _medie;

  double _page;
  double _viewport = 0;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Posto di «Medie» fra le pagine (2 se non è disposta, cioè lontana).
  double get _medieSlot {
    if (_viewport <= 0) return 2;
    RenderObject? ro = _medie;
    if (ro == null || !ro.attached) return 2;
    while (ro != null && ro.parent is! RenderSliverMultiBoxAdaptor) {
      ro = ro.parent;
    }
    final data = ro?.parentData;
    if (data is! SliverMultiBoxAdaptorParentData) return 2;
    final offset = data.layoutOffset;
    if (offset == null) return 2;
    return (offset / _viewport).roundToDouble();
  }

  double get value => (_page - (_medieSlot - 1)).clamp(0.0, 1.0);

  /// Disposizione stretta: senza pannello; alla prossima larga si riparte
  /// dalla scheda [index] (nessun avviso: si sta costruendo).
  void reset(int index) => _page = index.toDouble();

  /// Scorrimento del TabBarView (solo il suo, non quello delle liste dentro).
  bool onScroll(ScrollNotification n) {
    final m = n.metrics;
    if (n.depth != 0 ||
        m.axis != Axis.horizontal ||
        !m.hasContentDimensions ||
        !m.hasViewportDimension ||
        m.viewportDimension <= 0) {
      return false;
    }
    final page = m.pixels / m.viewportDimension;
    _viewport = m.viewportDimension;
    if (page == _page) return false;
    _page = page;
    // un salto di pagina può arrivare durante la costruzione o la
    // disposizione (TabBarView che si allinea alla scheda): l'avviso allora
    // va dopo il fotogramma
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) notifyListeners();
      });
    } else {
      notifyListeners();
    }
    return false;
  }
}

/// Disegno delle schede con un buco dove sta il pannello (che si sposta con
/// [_PaneShift]): le liste non gli passano sotto.
class _PaneHole extends CustomClipper<Path> {
  _PaneHole(this.shift, this.paneWidth) : super(reclip: shift);

  final _PaneShift shift;
  final double paneWidth;

  @override
  Path getClip(Size size) {
    final left = size.width - paneWidth - shift.value * size.width;
    return Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(Rect.fromLTWH(left, 0, paneWidth, size.height));
  }

  @override
  bool shouldReclip(_PaneHole old) =>
      old.paneWidth != paneWidth || old.shift != shift;
}

/// Pannello del dettaglio su PC: fermo tra «Da sostenere» e «Sostenuti»,
/// trascinato a sinistra insieme a «Sostenuti» quando si va su «Medie»,
/// nascosto su «Medie» (fuori scena, senza fuoco, tocchi né animazioni, ma
/// con lo stato tenuto). Solo una traslazione per fotogramma: il contenuto
/// non si ricostruisce né si rimisura.
class _DetailPane extends StatelessWidget {
  const _DetailPane({
    required this.shift,
    required this.pageWidth,
    required this.child,
  });

  final _PaneShift shift;
  final double pageWidth;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // il figlio è lo stesso a ogni fotogramma: si ricostruisce solo ciò che
    // gli sta intorno
    final content = RepaintBoundary(child: child);
    return ListenableBuilder(
      listenable: shift,
      child: content,
      builder: (context, child) {
        final s = shift.value;
        final gone = s >= 1;
        return Offstage(
          offstage: gone,
          child: TickerMode(
            enabled: !gone,
            child: ExcludeFocus(
              excluding: s > 0,
              child: IgnorePointer(
                ignoring: s > 0,
                child: _PaneSlide(
                  shift: shift,
                  pageWidth: pageWidth,
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Traslazione del pannello letta al momento del disegno (dopo la
/// disposizione delle pagine), non durante la costruzione: vedi
/// [_PaneShift]. Livello a sé: a ogni fotogramma si ridisegna solo lui.
class _PaneSlide extends SingleChildRenderObjectWidget {
  const _PaneSlide({
    required this.shift,
    required this.pageWidth,
    required super.child,
  });

  final _PaneShift shift;
  final double pageWidth;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPaneSlide(shift, pageWidth);

  @override
  void updateRenderObject(BuildContext context, _RenderPaneSlide ro) {
    ro
      ..shift = shift
      ..pageWidth = pageWidth;
  }
}

class _RenderPaneSlide extends RenderProxyBox {
  _RenderPaneSlide(this._shift, this._pageWidth);

  _PaneShift _shift;
  double _pageWidth;

  set shift(_PaneShift v) {
    if (identical(v, _shift)) return;
    if (attached) _shift.removeListener(markNeedsPaint);
    _shift = v;
    if (attached) _shift.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  set pageWidth(double v) {
    if (v == _pageWidth) return;
    _pageWidth = v;
    markNeedsPaint();
  }

  double get _dx => -_shift.value * _pageWidth;

  @override
  bool get isRepaintBoundary => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _shift.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _shift.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = child;
    if (c != null) context.paintChild(c, offset.translate(_dx, 0));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final c = child;
    if (c == null) return false;
    return result.addWithPaintOffset(
      offset: Offset(_dx, 0),
      position: position,
      hitTest: (r, p) => c.hitTest(r, position: p),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.multiply(Matrix4.translationValues(_dx, 0, 0));
  }
}

/// Segna la pagina «Medie» per [_PaneShift] finché è nell'albero di
/// disposizione (attach/detach), senza chiavi globali.
class _MedieProbe extends SingleChildRenderObjectWidget {
  const _MedieProbe({required this.shift, required super.child});

  final _PaneShift shift;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMedieProbe(shift);

  @override
  void updateRenderObject(BuildContext context, _RenderMedieProbe ro) {
    ro.shift = shift;
  }
}

class _RenderMedieProbe extends RenderProxyBox {
  _RenderMedieProbe(this._shift);

  _PaneShift _shift;

  set shift(_PaneShift v) {
    if (identical(v, _shift)) return;
    if (identical(_shift._medie, this)) _shift._medie = null;
    _shift = v;
    if (attached) _shift._medie = this;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _shift._medie = this;
  }

  @override
  void detach() {
    if (identical(_shift._medie, this)) _shift._medie = null;
    super.detach();
  }
}
