part of 'onboarding_flow.dart';

// Passi dell'onboarding fuori dalla scelta del percorso: aspetto (prima
// della ricerca dell'ateneo) e, dopo l'import del piano, AI di riferimento,
// lingua delle lezioni e gruppi da nascondere.

/// Pulsante in fondo a un passo, allineato a destra.
class _StepButtons extends StatelessWidget {
  const _StepButtons({required this.primary});
  final Widget primary;

  @override
  Widget build(BuildContext context) {
    // i margini li mette [DockedControls]
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [primary],
    );
  }
}

/// Passo con i pulsanti fissi ([DockedControls]): il contenuto scorre e
/// «Continua» resta sempre visibile, in fondo o, sul telefono in
/// orizzontale, a destra (così la domanda e le prime scelte restano nella
/// prima schermata anche con i caratteri grandi).
class _StepPage extends StatelessWidget {
  const _StepPage({required this.content, this.buttons});
  final List<Widget> content;
  final Widget? buttons;

  @override
  Widget build(BuildContext context) {
    final list = ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: content,
    );
    final buttons = this.buttons;
    if (buttons == null) return list;
    return DockedControls(
      sideWidth: 260,
      // telefono basso girato (meno di 220 punti per il passo): caratteri
      // fino a ×1,3, così la domanda e la prima scelta restano nella prima
      // schermata anche al 200%
      content: (context, side) => LayoutBuilder(
        builder: (context, c) => c.maxHeight < 220
            ? MediaQuery.withClampedTextScaling(
                maxScaleFactor: DockedControls.maxControlsScale,
                child: list,
              )
            : list,
      ),
      controls: (context, side) => buttons,
    );
  }
}

// ------------------------------------------------------------- aspetto

/// Tema, contrasto e grandezza del testo, scelti prima di tutto il resto:
/// le schermate successive si leggono già come preferisce lo studente.
/// Si applicano e si salvano subito, come in Impostazioni → Aspetto (stesso
/// selettore del tema, [ThemeModeSelector]).
class _AppearanceStep extends StatelessWidget {
  const _AppearanceStep({required this.onNext});
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final s = context.read<AppServices>();
    final theme = Theme.of(context);
    return ValueListenableBuilder<DisplayPrefs>(
      valueListenable: s.display,
      builder: (context, p, _) => _StepPage(
        content: [
          _StepHeader(
            tr('Come preferisci leggere?', 'How do you prefer to read?'),
            null,
          ),
          GlassCard(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // lingua dell'app (preimpostata su quella del sistema)
                  Text(
                    tr('Lingua', 'Language'),
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  const LanguageSelector(key: Key('onboarding-language')),
                  const SizedBox(height: 16),
                  Text(tr('Tema', 'Theme'), style: theme.textTheme.titleSmall),
                  const SizedBox(height: 8),
                  const ThemeModeSelector(key: Key('onboarding-theme')),
                  const SizedBox(height: 16),
                  Text(
                    tr('Contrasto', 'Contrast'),
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  FitSegmentedButton<ContrastMode>(
                    key: const Key('onboarding-contrast'),
                    segments: [
                      const FitSegment(
                        value: ContrastMode.standard,
                        label: 'Standard',
                      ),
                      FitSegment(
                        value: ContrastMode.high,
                        label: tr('Alto contrasto', 'High contrast'),
                        icon: Icons.contrast,
                      ),
                    ],
                    selected: {p.contrast},
                    onSelectionChanged: (v) {
                      AppFeedback.of(context).toggle();
                      AppearanceSection.saveDisplay(
                        s,
                        p.copyWith(contrast: v.first),
                      );
                    },
                  ),
                  const SizedBox(height: 16),
                  Text(
                    tr('Grandezza del testo', 'Text size'),
                    style: theme.textTheme.titleSmall,
                  ),
                  Slider(
                    key: const Key('onboarding-text-size'),
                    value: p.textStep.toDouble(),
                    min: 0,
                    max: (kTextSizeSteps.length - 1).toDouble(),
                    divisions: kTextSizeSteps.length - 1,
                    label: kTextSizeLabels[p.textStep],
                    semanticFormatterCallback: (v) => tr(
                      'Caratteri: ${kTextSizeLabels[v.round()]}',
                      'Text: ${kTextSizeLabels[v.round()]}',
                    ),
                    onChanged: (v) {
                      if (v.round() == p.textStep) return;
                      AppFeedback.of(context).toggle();
                      AppearanceSection.saveDisplay(
                        s,
                        p.copyWith(textStep: v.round()),
                      );
                    },
                  ),
                  TextSizePreview(label: kTextSizeLabels[p.textStep]),
                ],
              ),
            ),
          ),
        ],
        buttons: _StepButtons(
          primary: FilledButton.icon(
            key: const Key('onboarding-appearance-next'),
            onPressed: onNext,
            icon: const Icon(Icons.arrow_forward),
            label: Text(tr('Continua', 'Continue')),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------- AI di riferimento

/// «Con quale AI studi?»: la scelta diventa l'AI di riferimento
/// (Collegamenti → AI di riferimento la mostra già impostata).
class _AiStep extends StatelessWidget {
  const _AiStep({required this.onNext});
  final VoidCallback onNext;

  static String _detail(ReferenceAi a) => switch (a) {
    ReferenceAi.chatgpt => 'OpenAI',
    ReferenceAi.claude => 'Anthropic',
    ReferenceAi.copilot => 'Microsoft',
    ReferenceAi.perplexity => tr(
      'Risposte con le fonti',
      'Answers with sources',
    ),
    ReferenceAi.notebooklm => tr(
      'Google: taccuini dai tuoi file',
      'Google: notebooks from your files',
    ),
    ReferenceAi.gemini => 'Google',
  };

  @override
  Widget build(BuildContext context) {
    final s = context.read<AppServices>();
    return _StepPage(
      content: [
        _StepHeader(
          tr('Con quale AI studi?', 'Which AI do you study with?'),
          null,
        ),
        for (final a in ReferenceAi.values)
          _OptionTile(
            icon: Icons.psychology_alt_outlined,
            title: a.label,
            subtitle: _detail(a),
            onTap: () async {
              try {
                await s.settings.setReferenceAi(a);
              } catch (e) {
                debugPrint('Onboarding: AI di riferimento: $e');
              }
              onNext();
            },
          ),
      ],
      buttons: _StepButtons(
        primary: TextButton(
          key: const Key('onboarding-ai-skip'),
          onPressed: onNext,
          child: Text(tr('Decido più tardi', 'Decide later')),
        ),
      ),
    );
  }
}

// ------------------------------------------------- lingua delle lezioni

/// «In che lingua sono le tue lezioni?»: Italiano o Inglese (due opzioni,
/// un tocco va avanti). La trascrizione delle registrazioni usa solo il
/// vocabolario di questa lingua; in Registra si cambia prima di registrare
/// e la scelta resta per quell'insegnamento.
class _LectureLanguageStep extends StatelessWidget {
  const _LectureLanguageStep({required this.onNext});
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final s = context.read<AppServices>();
    Future<void> pick(String lang) async {
      try {
        await setGeneralLectureLanguage(s.settings, lang);
      } catch (e) {
        debugPrint('Onboarding: lingua delle lezioni: $e');
      }
      onNext();
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _StepHeader(
          tr(
            'In che lingua sono le tue lezioni?',
            'What language are your lectures in?',
          ),
          null,
        ),
        _OptionTile(
          icon: Icons.record_voice_over_outlined,
          title: tr('Italiano', 'Italian'),
          onTap: () => pick('it'),
        ),
        _OptionTile(
          icon: Icons.translate,
          title: tr('Inglese', 'English'),
          onTap: () => pick('en'),
        ),
      ],
    );
  }
}

// ----------------------------------------------------------- esclusioni

/// Ultimo passo: nascondere OFA, inglese e lingua straniera, corsi
/// facoltativi (le esclusioni di Impostazioni → Esclusioni). Il piano è già
/// importato: gli elementi di quei gruppi si tolgono subito.
class _ExclusionsStep extends StatefulWidget {
  const _ExclusionsStep({required this.onDone});
  final Future<void> Function() onDone;

  @override
  State<_ExclusionsStep> createState() => _ExclusionsStepState();
}

class _ExclusionsStepState extends State<_ExclusionsStep> {
  late final AppServices _s = context.read<AppServices>();
  final Set<String> _hidden = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _s.settings
        .exclusionPatterns()
        .then((patterns) {
          if (!mounted) return;
          setState(() {
            for (final g in kExclusionPresets) {
              if (g.patterns.every(patterns.contains)) _hidden.add(g.id);
            }
          });
        })
        .catchError((Object e) => debugPrint('Onboarding: esclusioni: $e'));
  }

  Future<void> _done() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await applyExclusionPresets(_s, _hidden);
    } catch (e) {
      if (mounted) {
        showSnack(
          context,
          tr('Esclusioni non applicate: $e', 'Exclusions not applied: $e'),
        );
      }
    }
    await widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    return _StepPage(
      content: [
        _StepHeader(
          tr('Vuoi nascondere qualcosa?', 'Want to hide anything?'),
          tr(
            'Lezioni, esami e libri di questi gruppi spariscono da Esami, '
                'Studio e Libri.',
            'Lectures, exams and books of these groups disappear from Exams, '
                'Study and Books.',
          ),
        ),
        GlassCard(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Column(
            children: [
              for (final g in kExclusionPresets)
                SwitchListTile(
                  key: Key('onboarding-exclude-${g.id}'),
                  title: Text(tr('Nascondi: ${g.label}', 'Hide: ${g.label}')),
                  subtitle: Text(g.description),
                  value: _hidden.contains(g.id),
                  onChanged: _busy
                      ? null
                      : (v) {
                          AppFeedback.of(context).toggle();
                          setState(
                            () => v ? _hidden.add(g.id) : _hidden.remove(g.id),
                          );
                        },
                ),
            ],
          ),
        ),
      ],
      buttons: _StepButtons(
        primary: FilledButton.icon(
          key: const Key('onboarding-done'),
          onPressed: _busy ? null : _done,
          icon: const Icon(Icons.arrow_forward),
          label: Text(tr('Vai all\'app', 'Go to the app')),
        ),
      ),
    );
  }
}

/// Salva le esclusioni pronte scelte ([ids] di [kExclusionPresets]; le
/// altre si tolgono) e cancella gli elementi già importati che vi
/// corrispondono. Restituisce quanti elementi sono stati tolti.
Future<int> applyExclusionPresets(AppServices s, Set<String> ids) async {
  final current = await s.settings.exclusionPatterns();
  final next = [
    for (final p in current)
      if (!kAllPresetPatterns.contains(p)) p,
    for (final g in kExclusionPresets)
      if (ids.contains(g.id)) ...g.patterns,
  ];
  await s.settings.setExclusionPatterns(next);
  var n = 0;
  if (ids.isNotEmpty) {
    final cleanup = ExclusionCleanup(s.database);
    final matches = await cleanup.find(next);
    if (!matches.isEmpty) n = await cleanup.apply(matches);
  }
  s.revision.bump();
  return n;
}
