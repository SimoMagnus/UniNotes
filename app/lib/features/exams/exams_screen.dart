import 'package:flutter/material.dart';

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
  late final TabController _tabs = TabController(length: 3, vsync: this)
    ..addListener(() {
      if (!_tabs.indexIsChanging) setState(() {});
    });
  int? _selectedId;

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _select(Exam e) {
    if (e.id == null) return;
    if (context.isWide) {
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
    final showDetail = wide && _tabs.index != 2;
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
          tabAlignment: scrollTabs ? TabAlignment.start : null,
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
          final tabs = TabBarView(
            controller: _tabs,
            children: [
              PendingExamsTab(
                data: data,
                selectedId: wide ? _selectedId : null,
                onSelect: _select,
              ),
              TakenExamsTab(
                data: data,
                selectedId: wide ? _selectedId : null,
                onSelect: _select,
              ),
              AveragesTab(data: data, onSelect: _select),
            ],
          );
          if (!showDetail) return tabs;
          return Row(
            children: [
              Expanded(flex: 3, child: tabs),
              const VerticalDivider(width: 1),
              Expanded(
                flex: 2,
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
                        onDeleted: () => setState(() => _selectedId = null),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}
