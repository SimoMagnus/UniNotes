import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../core/services/power.dart';
import '../../core/services/whisper_service.dart';
import '../../core/theme/app_tokens.dart';
import '../../repositories/settings_repository.dart';
import '../../widgets/common.dart';
import '../../widgets/glass.dart' show kMissing;
import '../../widgets/section_active.dart';
import '../notes/background_jobs.dart';
import 'link_status.dart' show whisperDownloadDone, whisperDownloadFailed;
import 'links_widgets.dart';

/// Nome del lavoro in background che scarica [m].
String whisperDownloadTitle(WhisperModelInfo m) => 'Download Whisper · ${m.id}';

class _WhisperState {
  const _WhisperState(
    this.status,
    this.ffmpeg,
    this.partial,
    this.selected, {
    required this.available,
    required this.defaultId,
    required this.recommendation,
    required this.device,
    this.included = false,
  });
  final WhisperStatus status;

  /// PC e Mac: Whisper small q5_1 incluso nell'app ([kDesktopWhisperModel]).
  final bool included;
  final String? ffmpeg;
  final Map<String, int> partial;

  /// Modello che userà «Trascrivi con Whisper» (null = nessuno).
  final WhisperModelInfo? selected;

  /// Modelli con cui si può trascrivere (scaricati e integrato).
  final List<WhisperModelInfo> available;

  /// Modello predefinito scelto (null = automatico).
  final String? defaultId;
  final WhisperRecommendation recommendation;
  final DeviceProfile device;
}

/// Valore «Automatico» del menu del modello predefinito.
const _auto = 'auto';

/// Whisper in locale: tabella dei modelli con download, programma
/// whisper.cpp (PC), modello predefinito per le trascrizioni e modello
/// «Consigliato per questo dispositivo» (RAM, core, piattaforma e spazio
/// libero, vedi `whisper_device.dart`).
///
/// Con più modelli scaricati: si usa il predefinito scelto qui; se è
/// «Automatico» il più accurato fra quelli scaricati che il dispositivo
/// regge; senza modelli scaricati il modello integrato. Per una singola
/// trascrizione se ne sceglie un altro tenendo premuto «Trascrivi con
/// Whisper» o con «Trascrivi di nuovo con…».
class WhisperCard extends StatefulWidget {
  const WhisperCard({super.key});

  /// Stato della card preparato in anticipo (poco dopo l'avvio, a riposo):
  /// aprendo Collegamenti la card è già pronta come le altre, senza la
  /// rotellina mentre si leggono modelli, programma e dispositivo.
  static Future<void> prefetch(WhisperService w) async {
    try {
      _WhisperCardState._last = await _WhisperCardState._loadFor(w);
    } catch (_) {
      // la card lo rilegge da sola all'apertura
    }
  }

  @override
  State<WhisperCard> createState() => _WhisperCardState();
}

class _WhisperCardState extends State<WhisperCard>
    with SectionReturn<WhisperCard> {
  late final AppServices _s = context.read<AppServices>();
  WhisperService get _w => _s.whisper;
  late Future<_WhisperState> _future = _load();

  /// Ultimo stato letto (anche da [WhisperCard.prefetch]): mostrato subito
  /// mentre si rilegge, invece della rotellina.
  static _WhisperState? _last;

  Future<_WhisperState> _load() async {
    final d = await _loadFor(_w);
    _last = d;
    return d;
  }

  static Future<_WhisperState> _loadFor(WhisperService w) async {
    final st = await w.status();
    final available = await w.availableModels(known: st);
    return _WhisperState(
      st,
      st.engine == WhisperEngineKind.cli ? await w.ffmpeg() : null,
      {for (final m in kWhisperModels) m.id: await w.partialBytes(m)},
      await w.pickModel({for (final m in available) m.id}),
      available: available,
      defaultId: await w.selectedModelId(),
      recommendation: await w.recommendation(),
      device: await w.deviceProfile(),
      included: await w.includedModelFile() != null,
    );
  }

  void _reload() {
    if (mounted) {
      setState(() {
        _future = _load();
      });
    }
  }

  /// Ritorno in Collegamenti: modelli e stato riletti (la sezione resta
  /// viva nascosta).
  @override
  void onSectionReturn() {
    _future = _load();
  }

  Future<void> _download(WhisperModelInfo m) async {
    if (!m.italianOk) {
      final ok = await confirmDialog(
        context,
        tr('Modello non adatto all\'italiano', 'Model not suited to Italian'),
        tr(
          '${m.id} è addestrato solo in inglese: le lezioni in italiano verrebbero '
              'trascritte male o tradotte. Scaricarlo comunque?',
          '${m.id} is trained on English only: lectures in Italian would be '
              'transcribed badly or translated. Download it anyway?',
        ),
      );
      if (!ok) return;
    }
    // doppio tocco su «Scarica» prima che compaia l'avanzamento: due
    // download dello stesso modello scriverebbero sullo stesso file
    if (_s.jobs.runningTitled(whisperDownloadTitle(m)) != null) return;
    final cancel = CancelToken();
    _s.jobs.start(whisperDownloadTitle(m), onCancel: cancel.cancel, (
      report,
    ) async {
      await for (final p in _w.install(m, cancel: cancel)) {
        report(p.phase, p.fraction);
      }
      // nessun predefinito impostato: resta «Automatico» (il più accurato
      // scaricato), così un modello migliore si usa appena arriva
      return null;
    }, onFinished: (job) => _finished(job, m.id));
  }

  /// Fine di un download: card aggiornata e messaggio con l'esito (causa e
  /// cosa fare se non è riuscito).
  void _finished(BackgroundJob job, String what) {
    _reload();
    if (!mounted) return;
    showSnack(
      context,
      job.state == JobState.done
          ? whisperDownloadDone(what)
          : whisperDownloadFailed(what, job.error),
    );
  }

  void _installFfmpeg() {
    // un solo download alla volta (doppio tocco)
    if (_s.jobs.runningTitled('Download ffmpeg') != null) return;
    final cancel = CancelToken();
    _s.jobs.start('Download ffmpeg', onCancel: cancel.cancel, (report) async {
      await for (final p in _w.installFfmpeg(cancel: cancel)) {
        report(p.phase, p.fraction);
      }
      return null;
    }, onFinished: (job) => _finished(job, 'ffmpeg'));
  }

  Future<void> _delete(WhisperModelInfo m) async {
    final included =
        m.id == kDesktopWhisperModel && await _w.includedModelFile() != null;
    if (!mounted) return;
    if (!await confirmDialog(
      context,
      tr('Eliminare ${m.id}?', 'Delete ${m.id}?'),
      included
          ? tr(
              'La copia scaricata (${m.disk}) viene cancellata: resta quella '
                  'inclusa nell\'app.',
              'The downloaded copy (${m.disk}) will be deleted: the one '
                  'included in the app stays.',
            )
          : tr(
              'Il file del modello (${m.disk}) viene cancellato. Potrai '
                  'riscaricarlo.',
              'The model file (${m.disk}) will be deleted. You can download '
                  'it again.',
            ),
    )) {
      return;
    }
    try {
      await _w.deleteModel(m);
      if (await _w.selectedModelId() == m.id) await _w.setSelectedModel(null);
    } catch (e) {
      // es. su Windows il file è in uso da una trascrizione in corso
      if (mounted) {
        showSnack(
          context,
          tr('Modello non eliminato: $e', 'Model not deleted: $e'),
        );
      }
    }
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _s.jobs,
      builder: (context, _) => FutureBuilder<_WhisperState>(
        future: _future,
        initialData: _last,
        builder: (context, snap) {
          final d = snap.data;
          return LinksCard(
            title: 'Whisper',
            icon: Icons.graphic_eq,
            subtitle: tr(
              'Trascrizione offline. Scarica il modello più adatto per il tuo '
                  'dispositivo.',
              'Offline transcription. Download the model best suited to your '
                  'device.',
            ),
            children: d == null
                ? const [
                    Padding(
                      padding: EdgeInsets.all(12),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  ]
                : _content(context, d),
          );
        },
      ),
    );
  }

  List<Widget> _content(BuildContext context, _WhisperState d) {
    final st = d.status;
    final rec = d.recommendation.model;
    final models = whisperModelsFor(_w.platform);
    final installed = [
      for (final m in kWhisperModels)
        if (st.models.contains(m.id)) m,
    ];
    final builtIn = d.available.any((m) => m.id == kBuiltInWhisperModel.id);
    final nemotron = d.available.any((m) => m.isNemotron);
    final used = d.selected == null
        ? kMissing
        : whisperModelLabel(d.selected!.id);
    return [
      // PC e Mac: Nemotron fa il testo istantaneo (e trascrive dopo)
      if (!_w.isPhone) ...[
        _NemotronSection(onChanged: _reload),
        const SizedBox(height: 12),
      ],
      // PC e Mac: Whisper small q5_1 incluso nell'app, come Nemotron: niente
      // da scaricare né da eliminare
      if (d.included) ...[
        StatusLine(
          tr(
            'Whisper $kDesktopWhisperModel incluso nell\'app '
                '(${whisperModelById(kDesktopWhisperModel)!.disk}): fa il testo '
                'dal vivo quando Nemotron non può girare.',
            'Whisper $kDesktopWhisperModel included in the app '
                '(${whisperModelById(kDesktopWhisperModel)!.disk}): it does the '
                'live text when Nemotron cannot run.',
          ),
          ok: true,
        ),
        const SizedBox(height: 6),
      ],
      StatusLine(_engineText(st), ok: st.engineReady),
      const SizedBox(height: 6),
      StatusLine(
        // (un predefinito scelto fra i motori senza download, es. small q5_1
        // incluso: si dice quello)
        installed.isEmpty && !d.available.any((m) => m.id == d.defaultId)
            ? (builtIn
                  ? tr(
                      'Nessun modello scaricato: «Trascrivi con Whisper» usa il '
                          'modello integrato (base, ${kBuiltInWhisperModel.disk}).',
                      'No model downloaded: "Transcribe with Whisper" uses the '
                          'built-in model (base, ${kBuiltInWhisperModel.disk}).',
                    )
                  : (nemotron
                        ? tr(
                            'Nessun modello Whisper scaricato: «Trascrivi con…» '
                                'usa Nemotron.',
                            'No Whisper model downloaded: "Transcribe with…" '
                                'uses Nemotron.',
                          )
                        : (d.included
                              ? tr(
                                  'Nessun modello Whisper scaricato: «Trascrivi '
                                      'con…» usa $kDesktopWhisperModel, incluso '
                                      'nell\'app.',
                                  'No Whisper model downloaded: "Transcribe '
                                      'with…" uses $kDesktopWhisperModel, '
                                      'included in the app.',
                                )
                              : tr(
                                  'Nessun modello scaricato.',
                                  'No model downloaded.',
                                ))))
            : tr(
                'Le trascrizioni usano: $used'
                    '${d.defaultId == null ? ' (automatico)' : ''}',
                'Transcripts use: $used'
                    '${d.defaultId == null ? ' (automatic)' : ''}',
              ),
        ok: installed.isNotEmpty || builtIn || nemotron || d.included,
      ),
      // consiglio in base al dispositivo
      NoteText(
        tr(
          'Consigliato per questo dispositivo: ${rec.id} (${rec.disk}) – '
              '${d.recommendation.reason}.'
              '${d.device.summary.isEmpty ? '' : ' ${d.device.summary}.'}'
              '${st.models.contains(rec.id) ? ' Già scaricato.' : ''}',
          'Recommended for this device: ${rec.id} (${rec.disk}) – '
              '${d.recommendation.reason}.'
              '${d.device.summary.isEmpty ? '' : ' ${d.device.summary}.'}'
              '${st.models.contains(rec.id) ? ' Already downloaded.' : ''}',
        ),
        icon: Icons.recommend_outlined,
      ),
      NoteText(
        _w.isPhone
            ? tr(
                'Il modello integrato fa il testo istantaneo mentre registri. '
                    'Con un modello scaricato più accurato, a fine registrazione '
                    'l\'app propone di trascrivere di nuovo la lezione.',
                'The built-in model does the live text while you record. With '
                    'a more accurate downloaded model, at the end of the '
                    'recording the app offers to transcribe the lecture again.',
              )
            : tr(
                'Un modello Whisper large scaricato è più accurato di '
                    'Nemotron: a fine registrazione l\'app propone di trascrivere '
                    'di nuovo la lezione con quello.',
                'A downloaded Whisper large model is more accurate than '
                    'Nemotron: at the end of the recording the app offers to '
                    'transcribe the lecture again with it.',
              ),
        icon: Icons.subtitles_outlined,
      ),
      if (_w.isPhone)
        NoteText(
          tr(
            'Sul telefono un\'ora di lezione può richiedere da 20 minuti a oltre '
                'un\'ora con «small» (molto di più con i modelli grandi): tieni l\'app '
                'aperta e il telefono in carica. Per lezioni lunghe Gemini è più rapido.',
            'On the phone, one hour of lecture can take from 20 minutes to '
                'over an hour with "small" (much more with the large models): '
                'keep the app open and the phone charging. For long lectures '
                'Gemini is faster.',
          ),
          icon: Icons.battery_charging_full,
        ),
      if (d.available.length > 1) ...[
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: const Key('whisper-default-model'),
          style: Theme.of(context).textTheme.bodyLarge,
          isExpanded: true,
          initialValue: d.available.any((m) => m.id == d.defaultId)
              ? d.defaultId
              : _auto,
          decoration: InputDecoration(
            labelText: tr('Modello predefinito', 'Default model'),
            helperText: tr(
              'Per una sola trascrizione: tieni premuto «Trascrivi con '
                  'Whisper».',
              'For a single transcript: long-press "Transcribe with '
                  'Whisper".',
            ),
          ),
          items: [
            DropdownMenuItem(
              value: _auto,
              child: Text(
                tr(
                  'Automatico: il più accurato che il dispositivo regge',
                  'Automatic: the most accurate one the device can handle',
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            for (final m in d.available)
              DropdownMenuItem(
                value: m.id,
                child: Text(whisperModelLabel(m.id)),
              ),
          ],
          onChanged: (v) async {
            await _w.setSelectedModel(v == _auto ? null : v);
            _reload();
          },
        ),
      ],
      if (!st.engineReady && _w.canDownloadCli) ...[
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            LinkButton(
              label: tr(
                'Scarica il programma whisper.cpp (≈ 8 MB)',
                'Download the whisper.cpp program (≈ 8 MB)',
              ),
              icon: Icons.download_outlined,
              onPressed: () async {
                final cancel = CancelToken();
                _s.jobs.start('Download whisper.cpp', onCancel: cancel.cancel, (
                  report,
                ) async {
                  await for (final p in _w.installCli(cancel: cancel)) {
                    report(p.phase, p.fraction);
                  }
                  return null;
                }, onFinished: (job) => _finished(job, 'whisper.cpp'));
              },
            ),
          ],
        ),
      ],
      for (final j in _s.jobs.all.where(
        (j) =>
            j.state != JobState.done &&
            (j.title == 'Download whisper.cpp' || j.title == 'Download ffmpeg'),
      ))
        _JobProgress(job: j),
      const SizedBox(height: 4),
      // Elenco dei modelli a tendina, chiuso: occuperebbe mezza pagina.
      AdvancedSection(
        key: const Key('whisper-models'),
        title: d.selected == null
            ? tr('Modelli di trascrizione', 'Transcription models')
            : tr(
                'Modelli di trascrizione · in uso: $used',
                'Transcription models · in use: $used',
              ),
        children: [
          Text(
            tr(
              'Fonti: whisper.cpp e OpenAI',
              'Sources: whisper.cpp and OpenAI',
            ),
            style: TextStyle(fontSize: 11, color: context.tokens.textMuted),
          ),
          const SizedBox(height: 4),
          LayoutBuilder(
            builder: (context, c) => c.maxWidth >= 900
                ? _table(context, models, d, rec)
                : Column(
                    children: [
                      for (final m in models) _tile(context, m, d, rec),
                    ],
                  ),
          ),
        ],
      ),
      _ChargingOnlySwitch(settings: _s.settings, phone: _w.isPhone),
      if (_w.isPhone)
        _SecondPassSwitch(
          whisper: _w,
          downloaded: st.models.contains(kSecondPassModel),
        ),
      // Sul telefono non c'è nulla di avanzato: niente sezione vuota.
      if (_advanced(context, d) case final adv when adv.isNotEmpty)
        AdvancedSection(children: adv),
    ];
  }

  String _engineText(WhisperStatus st) {
    if (_w.isPhone) {
      return tr(
        'whisper.cpp incluso nell\'app, con il modello integrato: per '
            'trascrizioni più precise scarica un modello.',
        'whisper.cpp is included in the app, with the built-in model: for '
            'more accurate transcripts, download a model.',
      );
    }
    if (st.engine == WhisperEngineKind.plugin) {
      return tr(
        'Mac: uso whisper.cpp incluso nell\'app. Per lezioni lunghe è più '
            'veloce whisper-cli di Homebrew («brew install whisper-cpp»): verrà '
            'trovato da solo.',
        'Mac: I use the whisper.cpp included in the app. For long lectures, '
            'whisper-cli from Homebrew ("brew install whisper-cpp") is '
            'faster: it will be found automatically.',
      );
    }
    if (st.cli != null) {
      return tr(
        'Programma whisper.cpp pronto (${st.cli!.path}).',
        'whisper.cpp program ready (${st.cli!.path}).',
      );
    }
    if (_w.host == WhisperHost.macos) {
      return tr(
        'whisper-cli non trovato: installalo con Homebrew o indicalo in Avanzate.',
        'whisper-cli not found: install it with Homebrew or point to it in '
            'Advanced.',
      );
    }
    return tr(
      'Manca il programma whisper.cpp (≈ 8 MB): si scarica insieme al primo '
          'modello.',
      'The whisper.cpp program is missing (≈ 8 MB): it downloads together '
          'with the first model.',
    );
  }

  List<Widget> _advanced(BuildContext context, _WhisperState d) => [
    if (!_w.isPhone)
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          LinkButton(
            label: tr('Indica whisper-cli…', 'Locate whisper-cli…'),
            icon: Icons.folder_open_outlined,
            onPressed: () async {
              final f = await FilePicker.pickFile(
                dialogTitle: tr('Seleziona whisper-cli', 'Select whisper-cli'),
              );
              if (f?.path == null) return;
              await _w.setCliPath(f!.path);
              _reload();
            },
          ),
          if (d.status.engine == WhisperEngineKind.cli && d.ffmpeg == null)
            LinkButton(
              label: _w.canDownloadCli
                  ? tr(
                      'Scarica ffmpeg (riserva per i formati audio rari)',
                      'Download ffmpeg (fallback for rare audio formats)',
                    )
                  : tr(
                      'ffmpeg mancante: «brew install ffmpeg»',
                      'ffmpeg missing: "brew install ffmpeg"',
                    ),
              icon: Icons.transform,
              onPressed: _w.canDownloadCli
                  ? () async => _installFfmpeg()
                  : null,
            ),
        ],
      ),
    if (!_w.isPhone)
      NoteText(
        tr(
          '«Indica whisper-cli…» serve solo se hai già whisper.cpp (il programma '
              'whisper-cli) in un\'altra cartella: sceglilo e l\'app userà quello al '
              'posto del suo. Le registrazioni .m4a si convertono con gli strumenti '
              'del sistema (Windows, macOS); «Scarica ffmpeg» serve solo se la '
              'conversione non riesce (formati audio rari).',
          '"Locate whisper-cli…" is only needed if you already have '
              'whisper.cpp (the whisper-cli program) in another folder: pick it '
              'and the app will use it instead of its own. .m4a recordings are '
              'converted with the system tools (Windows, macOS); "Download '
              'ffmpeg" is only needed if the conversion fails (rare audio '
              'formats).',
        ),
      ),
    if (_w.host == WhisperHost.macos)
      NoteText(
        tr(
          'Mac: non serve installare nulla, l\'app usa il suo whisper.cpp. Per '
              'trascrivere più in fretta le lezioni lunghe apri il Terminale e scrivi '
              '«brew install whisper-cpp ffmpeg» (serve Homebrew, brew.sh): al '
              'riavvio l\'app trova e usa da sola quella versione.',
          'Mac: nothing to install, the app uses its own whisper.cpp. To '
              'transcribe long lectures faster, open Terminal and type '
              '"brew install whisper-cpp ffmpeg" (Homebrew is required, '
              'brew.sh): after a restart the app finds and uses that version '
              'by itself.',
        ),
      ),
  ];

  Widget _actions(BuildContext context, WhisperModelInfo m, _WhisperState d) {
    final job = _s.jobs.runningTitled(whisperDownloadTitle(m));
    if (job != null) return _JobProgress(job: job, compact: true);
    final failed = _s.jobs.all
        .where(
          (j) =>
              j.title == whisperDownloadTitle(m) && j.state == JobState.failed,
        )
        .lastOrNull;
    final installed = d.status.models.contains(m.id);
    final partial = d.partial[m.id] ?? 0;
    // incluso nell'app (PC e Mac): non si scarica né si elimina, come
    // Nemotron; una copia scaricata prima si può ancora togliere
    final included = d.included && m.id == kDesktopWhisperModel;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (included && !installed)
          const SizedBox.shrink()
        else if (installed)
          OutlinedButton.icon(
            onPressed: () => _delete(m),
            icon: const Icon(Icons.delete_outline, size: 18),
            label: Text(tr('Elimina', 'Delete')),
          )
        else
          OutlinedButton.icon(
            onPressed: () => _download(m),
            icon: const Icon(Icons.download_outlined, size: 18),
            label: Text(
              partial > 0
                  ? tr('Riprendi', 'Resume')
                  : tr('Scarica', 'Download'),
            ),
          ),
        LinkText(
          tr('Pagina ufficiale del modello', 'Official model page'),
          '${m.officialPageUrl}',
        ),
        if (failed != null && !installed)
          Tooltip(
            message: failed.error ?? '',
            child: Icon(
              Icons.error_outline,
              size: 18,
              color: Theme.of(context).colorScheme.error,
            ),
          ),
      ],
    );
  }

  Widget _name(
    BuildContext context,
    WhisperModelInfo m,
    _WhisperState d,
    WhisperModelInfo rec,
  ) {
    final t = context.tokens;
    final installed = d.status.models.contains(m.id);
    return Wrap(
      spacing: 6,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(m.id, style: const TextStyle(fontWeight: FontWeight.w600)),
        if (m.id == rec.id)
          Container(
            key: const Key('whisper-recommended'),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: t.cyanSoft.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              tr(
                'Consigliato per questo dispositivo',
                'Recommended for this device',
              ),
              style: TextStyle(fontSize: 11, color: t.cyanSoft),
            ),
          ),
        if (d.included && m.id == kDesktopWhisperModel)
          Text(
            tr('incluso nell\'app', 'included in the app'),
            key: const Key('whisper-included'),
            style: TextStyle(fontSize: 11, color: t.cyanSoft),
          )
        else if (installed)
          Text(
            tr('scaricato', 'downloaded'),
            style: TextStyle(fontSize: 11, color: t.cyanSoft),
          ),
        if (!m.italianOk)
          Text(
            tr('non adatto all\'italiano', 'not suited to Italian'),
            style: TextStyle(
              fontSize: 11,
              color: Theme.of(context).colorScheme.error,
            ),
          ),
      ],
    );
  }

  Widget _table(
    BuildContext context,
    List<WhisperModelInfo> models,
    _WhisperState d,
    WhisperModelInfo rec,
  ) {
    final cols = [
      tr('Modello', 'Model'),
      tr('Parametri', 'Parameters'),
      tr('Peso su disco', 'Size on disk'),
      'RAM',
      'GPU/VRAM',
      tr('Velocità', 'Speed'),
      tr('Italiano', 'Italian'),
      tr('Lingue', 'Languages'),
      tr('Hardware minimo', 'Minimum hardware'),
      tr('Piattaforme', 'Platforms'),
      '',
    ];
    Widget cell(String s, {double w = 110}) => SizedBox(
      width: w,
      child: Text(s, style: const TextStyle(fontSize: 12)),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columnSpacing: 14,
        dataRowMinHeight: 56,
        dataRowMaxHeight: 96,
        headingTextStyle: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: context.tokens.textSecondary,
        ),
        columns: [for (final c in cols) DataColumn(label: Text(c))],
        rows: [
          for (final m in models)
            DataRow(
              cells: [
                DataCell(
                  SizedBox(width: 170, child: _name(context, m, d, rec)),
                ),
                DataCell(cell(m.params, w: 64)),
                DataCell(cell(m.disk, w: 80)),
                DataCell(cell(m.ramText, w: 100)),
                DataCell(cell(m.gpuText, w: 130)),
                DataCell(cell(m.speedText, w: 90)),
                DataCell(cell(m.italianText, w: 170)),
                DataCell(cell(m.languages, w: 100)),
                DataCell(cell(m.minHardwareText, w: 190)),
                DataCell(
                  cell(m.platforms.map((p) => p.label).join(', '), w: 90),
                ),
                DataCell(SizedBox(width: 200, child: _actions(context, m, d))),
              ],
            ),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext context,
    WhisperModelInfo m,
    _WhisperState d,
    WhisperModelInfo rec,
  ) {
    final t = context.tokens;
    Widget row(String k, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(k, style: TextStyle(fontSize: 12, color: t.textMuted)),
          ),
          Expanded(child: Text(v, style: const TextStyle(fontSize: 12))),
        ],
      ),
    );
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: _name(context, m, d, rec),
        subtitle: Text(
          '${m.disk} · RAM ${m.ramText} · ${m.italianText}',
          style: const TextStyle(fontSize: 12),
        ),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row(tr('Parametri', 'Parameters'), m.params),
          row('GPU/VRAM', m.gpuText),
          row(tr('Velocità', 'Speed'), m.speedText),
          row(tr('Lingue', 'Languages'), m.languages),
          row(tr('Hardware minimo', 'Minimum hardware'), m.minHardwareText),
          row(
            tr('Piattaforme', 'Platforms'),
            m.platforms.map((p) => p.label).join(', '),
          ),
          if (m.noteText != null) row(tr('Nota', 'Note'), m.noteText!),
          const SizedBox(height: 6),
          _actions(context, m, d),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// Avanzamento di un download con «Annulla».
class _JobProgress extends StatelessWidget {
  const _JobProgress({required this.job, this.compact = false});
  final BackgroundJob job;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final s = context.read<AppServices>();
    final theme = Theme.of(context);
    final failed = job.state == JobState.failed;
    return Padding(
      padding: EdgeInsets.only(top: compact ? 0 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            failed ? (job.error ?? tr('Non riuscito', 'Failed')) : job.phase,
            maxLines: compact ? 2 : 4,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: failed ? theme.colorScheme.error : null,
            ),
          ),
          if (!failed) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(value: job.fraction),
          ],
          Align(
            alignment: Alignment.centerRight,
            child: failed
                ? TextButton(
                    onPressed: () => s.jobs.dismiss(job),
                    child: Text(tr('Chiudi', 'Close')),
                  )
                : TextButton(
                    onPressed: job.onCancel == null || job.cancelled
                        ? null
                        : () => s.jobs.cancel(job),
                    child: Text(tr('Annulla', 'Cancel')),
                  ),
          ),
        ],
      ),
    );
  }
}

/// «Trascrivi solo quando il computer (o il telefono) si sta caricando»: le
/// trascrizioni avviate a batteria aspettano il caricabatterie (risparmio
/// energetico; Whisper usa molto il processore).
class _ChargingOnlySwitch extends StatefulWidget {
  const _ChargingOnlySwitch({required this.settings, required this.phone});
  final SettingsRepository settings;
  final bool phone;

  @override
  State<_ChargingOnlySwitch> createState() => _ChargingOnlySwitchState();
}

class _ChargingOnlySwitchState extends State<_ChargingOnlySwitch> {
  bool? _on;

  @override
  void initState() {
    super.initState();
    Power.whisperOnlyCharging(widget.settings).then((v) {
      if (mounted) setState(() => _on = v);
    });
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    dense: true,
    title: Text(
      tr(
        'Trascrivi solo quando il ${widget.phone ? 'telefono' : 'computer'} '
            'si sta caricando',
        'Transcribe only when the ${widget.phone ? 'phone' : 'computer'} '
            'is charging',
      ),
    ),
    subtitle: Text(
      tr(
        'Le trascrizioni avviate a batteria partono appena colleghi il '
            'caricabatterie.',
        'Transcripts started on battery begin as soon as you plug in the '
            'charger.',
      ),
    ),
    value: _on ?? false,
    onChanged: _on == null
        ? null
        : (v) async {
            await Power.setWhisperOnlyCharging(widget.settings, v);
            if (mounted) setState(() => _on = v);
          },
  );
}

/// Nome del lavoro in background che scarica Nemotron.
const kNemotronDownloadTitle = 'Download Nemotron';

/// PC e Mac: Nemotron, il motore del testo istantaneo (e il ripiego di
/// «Trascrivi con…»): peso, licenza, pagina ufficiale, download con
/// «Annulla» e «Riprendi», «Elimina».
class _NemotronSection extends StatefulWidget {
  const _NemotronSection({required this.onChanged});
  final VoidCallback onChanged;

  @override
  State<_NemotronSection> createState() => _NemotronSectionState();
}

class _NemotronSectionState extends State<_NemotronSection> {
  late final AppServices _s = context.read<AppServices>();
  late Future<({bool installed, bool bundled, int partial, String? reason})>
  _future = _load();

  Future<({bool installed, bool bundled, int partial, String? reason})>
  _load() async {
    final nm = _s.whisper.nemotron;
    return (
      installed: await nm.installed(),
      bundled: await nm.isBundled(),
      partial: await nm.downloadedBytes(),
      reason: await nm.unavailableReason(),
    );
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _future = _load();
    });
    widget.onChanged();
  }

  void _download() {
    // un solo download alla volta (doppio tocco prima che compaia
    // l'avanzamento: due download sugli stessi file)
    if (_s.jobs.runningTitled(kNemotronDownloadTitle) != null) return;
    final cancel = CancelToken();
    _s.jobs.start(
      kNemotronDownloadTitle,
      onCancel: cancel.cancel,
      (report) async {
        await for (final p in _s.whisper.nemotron.download(cancel: cancel)) {
          report(p.phase, p.fraction);
        }
        return null;
      },
      onFinished: (job) {
        _reload();
        if (!mounted) return;
        showSnack(
          context,
          job.state == JobState.done
              ? tr(
                  'Nemotron scaricato: il testo istantaneo è pronto.',
                  'Nemotron downloaded: live text is ready.',
                )
              : whisperDownloadFailed('Nemotron', job.error),
        );
      },
    );
  }

  Future<void> _delete() async {
    if (!await confirmDialog(
      context,
      tr('Eliminare Nemotron?', 'Delete Nemotron?'),
      tr(
        'I file del modello (${kNemotronModel.disk}) vengono cancellati: senza '
            'Nemotron il registratore non mostra il testo istantaneo (salvo un '
            'modello Whisper). Potrai riscaricarlo.',
        'The model files (${kNemotronModel.disk}) will be deleted: without '
            'Nemotron the recorder does not show live text (unless a Whisper '
            'model is used). You can download it again.',
      ),
    )) {
      return;
    }
    try {
      await _s.whisper.nemotron.delete();
      if (await _s.whisper.selectedModelId() == kNemotronId) {
        await _s.whisper.setSelectedModel(null);
      }
    } catch (e) {
      // es. su Windows il modello è in uso dal testo istantaneo
      if (mounted) {
        showSnack(
          context,
          tr('Nemotron non eliminato: $e', 'Nemotron not deleted: $e'),
        );
      }
    }
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return FutureBuilder(
      future: _future,
      builder: (context, snap) {
        final d = snap.data;
        final job = _s.jobs.runningTitled(kNemotronDownloadTitle);
        return Column(
          key: const Key('nemotron-section'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr('Testo istantaneo: Nemotron', 'Live text: Nemotron'),
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            NoteText(
              tr(
                'NVIDIA Nemotron 3.5 ASR Streaming 0.6B · '
                    '${kNemotronModel.disk} · RAM ${kNemotronModel.ram} · nella '
                    'lingua della lezione, con punteggiatura e maiuscole. Trascrive '
                    'mentre registri, offline: le parole compaiono circa un secondo '
                    'dopo essere dette. Dopo il salvataggio è il ripiego di '
                    '«Trascrivi con…».',
                'NVIDIA Nemotron 3.5 ASR Streaming 0.6B · '
                    '${kNemotronModel.disk} · RAM ${kNemotronModel.ram} · in '
                    'the language of the lecture, with punctuation and capital '
                    'letters. It transcribes while you record, offline: words '
                    'appear about a second after they are spoken. After saving, '
                    'it is the fallback of "Transcribe with…".',
              ),
              icon: Icons.bolt_outlined,
            ),
            if (d != null)
              StatusLine(
                d.reason ??
                    (d.bundled
                        ? tr(
                            "Nemotron incluso nell'app: pronto, niente da "
                                'scaricare.',
                            'Nemotron included in the app: ready, nothing to '
                                'download.',
                          )
                        : d.installed
                        ? tr(
                            'Nemotron scaricato: pronto.',
                            'Nemotron downloaded: ready.',
                          )
                        : tr(
                            'Non ancora scaricato: si scarica da solo alla prima '
                                'registrazione (o adesso, qui sotto).',
                            'Not downloaded yet: it downloads by itself at the '
                                'first recording (or now, below).',
                          )),
                ok: d.reason == null && d.installed,
                error: d.reason != null,
              ),
            if (job != null)
              _JobProgress(job: job)
            else if (d != null && d.reason == null)
              Wrap(
                spacing: 4,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  // il modello incluso nell'app non si scarica né si elimina
                  if (d.bundled)
                    const SizedBox.shrink()
                  else if (d.installed)
                    OutlinedButton.icon(
                      onPressed: _delete,
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: Text(tr('Elimina', 'Delete')),
                    )
                  else
                    OutlinedButton.icon(
                      key: const Key('nemotron-download'),
                      onPressed: _download,
                      icon: const Icon(Icons.download_outlined, size: 18),
                      label: Text(
                        d.partial > 0
                            ? tr('Riprendi', 'Resume')
                            : tr('Scarica', 'Download'),
                      ),
                    ),
                  LinkText(
                    tr('Pagina ufficiale del modello', 'Official model page'),
                    kNemotronPage,
                  ),
                ],
              ),
            Text(
              kNemotronAttribution,
              style: TextStyle(fontSize: 11, color: t.textMuted),
            ),
            LinkText(
              tr('Licenza OpenMDW-1.1', 'OpenMDW-1.1 license'),
              kOpenMdwPage,
            ),
          ],
        );
      },
    );
  }
}

/// Telefono: «Seconda passata con small mentre registri» (accesa di
/// predefinito: parte solo dove il telefono regge, vedi
/// `WhisperService.secondPassUnfit`).
class _SecondPassSwitch extends StatefulWidget {
  const _SecondPassSwitch({required this.whisper, required this.downloaded});
  final WhisperService whisper;
  final bool downloaded;

  @override
  State<_SecondPassSwitch> createState() => _SecondPassSwitchState();
}

class _SecondPassSwitchState extends State<_SecondPassSwitch> {
  bool? _on;
  String? _unfit;

  @override
  void initState() {
    super.initState();
    () async {
      final on = await widget.whisper.secondPassEnabled();
      final unfit = await widget.whisper.secondPassUnfit();
      if (mounted) {
        setState(() {
          _on = on;
          _unfit = unfit;
        });
      }
    }();
  }

  @override
  Widget build(BuildContext context) {
    final small = whisperModelById(kSecondPassModel)!;
    final sub = _unfit != null
        ? tr(
            '$_unfit Resta il testo del modello integrato.',
            '$_unfit The text of the built-in model stays.',
          )
        : (widget.downloaded
              ? tr(
                  'Quando il testo dal vivo è del modello integrato (senza il '
                      'riconoscitore del telefono), il testo già confermato si '
                      'ritrascrive a blocchi di 30 s con small, più preciso (le '
                      'frasi che hai corretto restano). Si ferma da sola se il '
                      'telefono resta indietro, si scalda o ha meno del 20% di '
                      'batteria.',
                  'When the live text comes from the built-in model (without '
                      'the phone\'s recognizer), the already confirmed text is '
                      'transcribed again in 30 s blocks with small, which is '
                      'more accurate (the sentences you corrected stay). It '
                      'stops by itself if the phone falls behind, gets hot or '
                      'has less than 20% battery.',
                )
              : tr(
                  'Quando il testo dal vivo è del modello integrato (senza il '
                      'riconoscitore del telefono), il testo già confermato si '
                      'ritrascrive con small, più preciso. small q5_1 '
                      '(${small.disk}) si scarica da solo con il Wi‑Fi alla '
                      'prossima registrazione che ne ha bisogno.',
                  'When the live text comes from the built-in model (without '
                      'the phone\'s recognizer), the already confirmed text is '
                      'transcribed again with small, which is more accurate. '
                      'small q5_1 (${small.disk}) downloads by itself over '
                      'Wi‑Fi at the next recording that needs it.',
                ));
    return SwitchListTile(
      key: const Key('whisper-second-pass'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(
        tr(
          'Seconda passata con small mentre registri',
          'Second pass with small while you record',
        ),
      ),
      subtitle: Text(sub),
      value: (_on ?? true) && _unfit == null,
      onChanged: _on == null || _unfit != null
          ? null
          : (v) async {
              await widget.whisper.setSecondPass(v);
              if (mounted) setState(() => _on = v);
            },
    );
  }
}
