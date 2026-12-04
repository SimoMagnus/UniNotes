part of 'onboarding_flow.dart';

// Passi dell'onboarding fuori dalla scelta del percorso: aspetto (prima
// della ricerca dell'ateneo) e, dopo l'import del piano, AI di riferimento,
// avvisi, calendario e gruppi da nascondere. Ognuno ha al massimo due
// pulsanti.

/// Pulsanti in fondo a un passo: [secondary] (testo) a sinistra di
/// [primary] (pieno), allineati a destra.
class _StepButtons extends StatelessWidget {
  const _StepButtons({required this.primary, this.secondary});
  final Widget primary;
  final Widget? secondary;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [?secondary, primary],
      ),
    );
  }
}

/// Riga con icona e testo dentro una card di spiegazione.
class _Point extends StatelessWidget {
  const _Point(this.icon, this.text);
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: t.cyanSoft),
          const SizedBox(width: 12),
          Expanded(child: Text(text)),
        ],
      ),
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
      builder: (context, p, _) => ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          _StepHeader(
            tr('Come preferisci leggere?', 'How do you prefer to read?'),
            tr(
              'Scegli lingua, tema, contrasto e grandezza del testo. Potrai '
                  'cambiarli in Impostazioni → Aspetto.',
              'Choose language, theme, contrast and text size. You can change '
                  'them in Settings → Appearance.',
            ),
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
                  const SizedBox(height: 4),
                  Text(
                    tr(
                      'Alto contrasto: testi più chiari, bordi più marcati e '
                          'card meno trasparenti.',
                      'High contrast: lighter text, bolder borders and less '
                          'transparent cards.',
                    ),
                    style: theme.textTheme.bodySmall,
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
          _StepButtons(
            primary: FilledButton.icon(
              key: const Key('onboarding-appearance-next'),
              onPressed: onNext,
              icon: const Icon(Icons.arrow_forward),
              label: Text(tr('Continua', 'Continue')),
            ),
          ),
        ],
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
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _StepHeader(
          tr('Con quale AI studi?', 'Which AI do you study with?'),
          tr(
            'UniNotes prepara il prompt e i file da allegare (trascrizioni, '
                'appunti, argomenti) e apre la tua AI con il tuo account. Puoi '
                'cambiarla in Collegamenti.',
            'UniNotes prepares the prompt and the files to attach '
                '(transcripts, notes, topics) and opens your AI with your '
                'account. You can change it in Connections.',
          ),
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
        _StepButtons(
          primary: TextButton(
            key: const Key('onboarding-ai-skip'),
            onPressed: onNext,
            child: Text(tr('Decido più tardi', 'Decide later')),
          ),
        ),
      ],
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
          tr(
            'Scegli la lingua della maggior parte delle lezioni che '
                'registrerai: la trascrizione userà solo parole di questa lingua '
                '(nomi e termini tecnici a parte). Puoi cambiarla in Registra '
                'prima di ogni registrazione.',
            'Choose the language of most of the lectures you will record: the '
                'transcript will only use words of this language (names and '
                'technical terms aside). You can change it in Record before '
                'each recording.',
          ),
        ),
        _OptionTile(
          icon: Icons.record_voice_over_outlined,
          title: tr('Italiano', 'Italian'),
          subtitle: tr(
            'Quasi tutte le lezioni sono in italiano',
            'Almost all lectures are in Italian',
          ),
          onTap: () => pick('it'),
        ),
        _OptionTile(
          icon: Icons.translate,
          title: tr('Inglese', 'English'),
          subtitle: tr(
            'Quasi tutte le lezioni sono in inglese',
            'Almost all lectures are in English',
          ),
          onTap: () => pick('en'),
        ),
      ],
    );
  }
}

// -------------------------------------------------------------- avvisi

/// Permesso delle notifiche al primo ingresso, spiegato prima del dialogo
/// del sistema: cosa arriva e perché. «Non ora» non chiede più nulla
/// (resta l'interruttore in Impostazioni → Notifiche).
class _NotificationsStep extends StatefulWidget {
  const _NotificationsStep({required this.onNext});
  final VoidCallback onNext;

  @override
  State<_NotificationsStep> createState() => _NotificationsStepState();
}

class _NotificationsStepState extends State<_NotificationsStep> {
  late final AppServices _s = context.read<AppServices>();
  bool _busy = false;

  Future<void> _enable() async {
    if (_busy) return;
    setState(() => _busy = true);
    var ok = false;
    try {
      ok = await _s.reminders.enableNotifications();
    } catch (e) {
      // senza questo i due pulsanti resterebbero spenti per sempre
      debugPrint('Onboarding: notifiche: $e');
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) {
      showSnack(
        context,
        tr(
          'Permesso non concesso: puoi attivare le notifiche dalle '
              'impostazioni del sistema.',
          'Permission not granted: you can turn on notifications in the '
              'system settings.',
        ),
      );
    }
    widget.onNext();
  }

  Future<void> _later() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _s.settings.set(NotificationKeys.asked, '1');
    } catch (e) {
      debugPrint('Onboarding: notifiche: $e');
    }
    if (!mounted) return;
    setState(() => _busy = false);
    widget.onNext();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _StepHeader(
          tr('Vuoi gli avvisi?', 'Want reminders?'),
          tr(
            'UniNotes avvisa solo per lo studio. Toccando «Attiva gli avvisi» '
                'il sistema ti chiede il permesso.',
            'UniNotes only notifies you about studying. When you tap "Turn on '
                'reminders" the system asks for permission.',
          ),
        ),
        GlassCard(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Point(
                  Icons.event_outlined,
                  tr(
                    'Esami, prove in itinere ed esoneri: 7 giorni prima e il '
                        'giorno prima.',
                    'Exams, midterms and partial exams: 7 days before and the '
                        'day before.',
                  ),
                ),
                _Point(
                  Icons.timer_outlined,
                  tr(
                    'Fine delle sessioni di studio con il timer e delle pause, '
                        'anche con il Non disturbare attivo.',
                    'End of study sessions with the timer and of breaks, even '
                        'with Do Not Disturb on.',
                  ),
                ),
                _Point(
                  Icons.mic_none_outlined,
                  tr(
                    'Registrazione delle lezioni in corso quando esci dall\'app.',
                    'Lecture recording in progress when you leave the app.',
                  ),
                ),
                _Point(
                  Icons.star_outline,
                  tr(
                    'Una sola volta la richiesta di una recensione'
                        '${kShowDonationLink ? ' e, al massimo ogni sei mesi, '
                                  'l\'invito facoltativo a sostenere il progetto' : ''}.',
                    'A single review request'
                        '${kShowDonationLink ? ' and, at most every six months, '
                                  'the optional invitation to support the project' : ''}.',
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  tr(
                    'Puoi cambiare tutto in Impostazioni → Notifiche.',
                    'You can change everything in Settings → Notifications.',
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        _StepButtons(
          secondary: TextButton(
            key: const Key('onboarding-notifications-later'),
            onPressed: _busy ? null : _later,
            child: Text(tr('Non ora', 'Not now')),
          ),
          primary: FilledButton.icon(
            key: const Key('onboarding-notifications-on'),
            onPressed: _busy ? null : _enable,
            icon: const Icon(Icons.notifications_active_outlined),
            label: Text(tr('Attiva gli avvisi', 'Turn on reminders')),
          ),
        ),
      ],
    );
  }
}

// ----------------------------------------------------------- calendario

/// Calendario del telefono (Android, iOS): proposto una volta qui, così
/// il primo esame con una data non lo richiede di nuovo
/// ([kCalendarOfferedKey]). Su Windows e macOS resta in Impostazioni.
class _CalendarStep extends StatefulWidget {
  const _CalendarStep({required this.onNext});
  final VoidCallback onNext;

  @override
  State<_CalendarStep> createState() => _CalendarStepState();
}

class _CalendarStepState extends State<_CalendarStep> {
  late final AppServices _s = context.read<AppServices>();
  bool _busy = false;

  Future<void> _answer(bool yes) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _s.settings.set(kCalendarOfferedKey, '1');
    } catch (e) {
      // solo il «già chiesto»: si va avanti lo stesso
      debugPrint('Onboarding: calendario: $e');
    }
    if (yes) {
      try {
        await _s.reminders.enableCalendar();
      } catch (e) {
        if (mounted) showSnack(context, '$e');
      }
    }
    if (!mounted) return;
    setState(() => _busy = false);
    widget.onNext();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _StepHeader(
          tr('Vuoi le prove nel calendario?', 'Want tests in your calendar?'),
          tr(
            'UniNotes scrive esami, prove in itinere ed esoneri nel calendario '
                '«UniNotes» del telefono e li aggiorna quando cambi data o '
                'stato. Le altre date le aggiungi tu, a mano, in Esami.',
            'UniNotes writes exams, midterms and partial exams to the '
                '"UniNotes" calendar on your phone and updates them when you '
                'change the date or status. You add the other dates yourself, '
                'by hand, in Exams.',
          ),
        ),
        GlassCard(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Point(
                  Icons.lock_outline,
                  tr(
                    'Il sistema ti chiede il permesso del calendario: l\'app '
                        'tocca solo il calendario «UniNotes».',
                    'The system asks for calendar permission: the app only '
                        'touches the "UniNotes" calendar.',
                  ),
                ),
                _Point(
                  Icons.settings_outlined,
                  tr(
                    'Puoi scollegarlo in Impostazioni → Calendario: le prove '
                        'si tolgono dal calendario.',
                    'You can disconnect it in Settings → Calendar: the tests '
                        'are removed from the calendar.',
                  ),
                ),
              ],
            ),
          ),
        ),
        _StepButtons(
          secondary: TextButton(
            key: const Key('onboarding-calendar-later'),
            onPressed: _busy ? null : () => _answer(false),
            child: Text(tr('Non ora', 'Not now')),
          ),
          primary: FilledButton.icon(
            key: const Key('onboarding-calendar-on'),
            onPressed: _busy ? null : () => _answer(true),
            icon: const Icon(Icons.event_available_outlined),
            label: Text(tr('Collega il calendario', 'Connect the calendar')),
          ),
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
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _StepHeader(
          tr('Vuoi nascondere qualcosa?', 'Want to hide anything?'),
          tr(
            'Lezioni, esami e libri di questi gruppi spariscono da Esami, '
                'Studio e Libri. Puoi cambiare idea in Impostazioni → '
                'Esclusioni.',
            'Lectures, exams and books of these groups disappear from Exams, '
                'Study and Books. You can change your mind in Settings → '
                'Exclusions.',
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
        _StepButtons(
          primary: FilledButton.icon(
            key: const Key('onboarding-done'),
            onPressed: _busy ? null : _done,
            icon: const Icon(Icons.arrow_forward),
            label: Text(tr('Vai all\'app', 'Go to the app')),
          ),
        ),
      ],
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
