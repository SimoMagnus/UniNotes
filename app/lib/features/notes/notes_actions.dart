import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/feedback/app_modals.dart';
import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../core/services/external_launcher.dart';
import '../../core/services/whisper_service.dart';
import '../links/ai_assistants.dart';
import '../reader/open_choice.dart';
import '../../models/course.dart';
import '../../widgets/common.dart';
import '../../widgets/share_files.dart';
import '../../widgets/undo_snack_bar.dart';
import '../study/study_widgets.dart';
import 'ai_files.dart';
import 'ai_prompts.dart';
import '../../core/services/power.dart';
import 'ai_request_dialog.dart';
import 'background_jobs.dart';
import 'lesson_names.dart';
import 'lesson_transcripts.dart';
import 'markdown_view.dart';
import 'notes_store.dart';
import 'recorder/better_transcription.dart' show recordWhisperSpeed;
import 'recorder/course_vocabulary.dart';
import 'recorder/recording_meta.dart';
import 'recorder/recording_overlay.dart' show confirmDeleteRecording;
import 'recorder/lecture_language.dart';
import 'recorder/speech_language.dart';
import 'recorder/live_transcript.dart' show TranscriptMerger;
import 'recycle_bin.dart' show TrashEntry;
import 'safe_files.dart';
import '../links/link_settings.dart';

/// Sul PC Whisper usa `whisper-cli`; sul telefono il motore incluso.
bool get isDesktop =>
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

/// Trascrizione locale con Whisper (PC, Mac e telefono), in background e
/// annullabile. Se non riesce, l'errore non diventa una card a parte: la
/// card della registrazione mostra «Impossibile trascrivere con Whisper: …»
/// con cosa provare (vedi [whisperFailureMessage]).
///
/// Modello: [model] se scelto per questa trascrizione («Trascrivi con…»),
/// altrimenti quello predefinito o il più accurato fra quelli scaricati che
/// il dispositivo regge; senza modelli scaricati il modello integrato (vedi
/// [WhisperService.pickModel]). Il modello usato si scrive nella
/// trascrizione e nei dati della registrazione. Con [again] la trascrizione
/// di prima va in «Eliminati di recente».
///
/// Se sulla registrazione c'è già un'operazione in corso (es. «Completo la
/// trascrizione» subito dopo il salvataggio) Whisper parte quando finisce,
/// così non scrivono la trascrizione in due. La velocità della
/// trascrizione si ricorda per stimare il tempo delle prossime
/// (recorder/better_transcription.dart). [startedMessage] sostituisce
/// l'avviso «Trascrizione avviata…».
void transcribeWithWhisper(
  BuildContext context,
  Course course,
  NoteFile rec, {
  String? model,
  bool again = false,
  String? startedMessage,
  String? language,
}) {
  final s = context.read<AppServices>();
  final cancel = CancelToken();
  // un errore precedente sulla stessa registrazione si toglie
  for (final j in s.jobs.failedOn(rec.file.path, kind: JobKind.whisper)) {
    s.jobs.dismiss(j);
  }
  final before = s.jobs.runningOn(rec.file.path);
  s.jobs.start(
    '${model == kNemotronId ? tr('Trascrizione Nemotron', 'Nemotron transcription') : tr('Trascrizione Whisper', 'Whisper transcription')}'
    ' · ${lessonTitleNow(rec).line}',
    courseId: course.id,
    target: rec.file.path,
    kind: JobKind.whisper,
    onCancel: cancel.cancel,
    (report) async {
      if (before != null) {
        report(
          tr('In attesa: ${before.title}', 'Waiting: ${before.title}'),
          null,
        );
        await before.done;
        if (cancel.isCancelled) {
          throw WhisperException(
            tr('Trascrizione annullata.', 'Transcription canceled.'),
          );
        }
      }
      final chosen = await s.whisper.resolveModel(requested: model);
      if (chosen == null) {
        final st = await s.whisper.status();
        throw WhisperException(
          s.whisper.isPhone
              ? (st.engineReady
                    ? tr(
                        'Nessun modello Whisper scaricato.',
                        'No Whisper model downloaded.',
                      )
                    : tr(
                        'Whisper non è installato.',
                        'Whisper is not installed.',
                      ))
              : tr(
                  'Nessun motore di trascrizione: scarica Nemotron o un '
                      'modello Whisper da Collegamenti → Whisper.',
                  'No transcription engine: download Nemotron or a Whisper '
                      'model from Connections → Whisper.',
                ),
        );
      }
      // lingua sempre fissata: quella scelta, altrimenti quella della
      // registrazione o della lezione (recorder/lecture_language.dart)
      final lang = language == null
          ? await recordingLanguageOf(s.settings, course, rec.file.path)
          : lectureLanguage(language);
      // vocabolario del corso per Whisper (nome, moduli, argomenti)
      final vocabulary = await loadCourseVocabulary(
        s.study,
        course.id,
        course.name,
      );
      final prompt = chosen.isNemotron ? null : buildWhisperPrompt(vocabulary);
      if (await Power.whisperOnlyCharging(s.settings) &&
          !await Power.charging()) {
        report(
          tr('In attesa del caricabatterie…', 'Waiting for the charger…'),
          null,
        );
        await Power.waitForCharging(cancelled: () => cancel.isCancelled);
        if (cancel.isCancelled) {
          throw WhisperException(
            tr('Trascrizione annullata.', 'Transcription canceled.'),
          );
        }
      }
      final took = Stopwatch()..start();
      final result = await s.whisper.transcribeWith(
        rec.file,
        model: chosen.id,
        cancel: cancel,
        prompt: prompt,
        language: lang,
        onProgress: (pr) => report(
          '${pr.phase} · ${whisperModelLabel(chosen.id)}',
          pr.fraction,
        ),
      );
      took.stop();
      // maiuscole a inizio pezzo senza punto prima (come dal vivo)
      final raw = result.segments;
      final texts = TranscriptMerger.recaseTexts(
        [for (final x in raw) x.text],
        english: lang == 'en',
        names: vocabulary,
      );
      final segs = [
        for (var i = 0; i < raw.length; i++)
          WhisperSegment(raw[i].start, texts[i], end: raw[i].end),
      ];
      final used = result.model.id;
      try {
        final audio = (await RecordingMeta.load(rec.file.path)).duration;
        if (audio != null) {
          await recordWhisperSpeed(
            s.settings,
            used,
            took: took.elapsed,
            audio: audio,
          );
        }
      } catch (_) {}
      if (segs.isEmpty) {
        throw WhisperException(
          tr(
            'Nessun parlato riconosciuto nell\'audio.',
            'No speech recognized in the audio.',
          ),
        );
      }
      final when = await recordingStart(rec.file.path);
      final heading = transcriptHeading(rec.name, when: when);
      final md = segmentsToMarkdown(
        segs,
        title: heading,
        subtitle:
            '${course.name} · trascritta con ${transcriptionEngineLabel(used)}',
      );
      if (again) {
        // la trascrizione di prima resta recuperabile per 30 giorni
        final dir = await s.notes.courseDir(course, NoteFolder.transcripts);
        final old = File(p.join(dir.path, '${rec.name}.md'));
        if (await old.exists()) {
          await s.trash.trash(
            [old],
            title: lessonTitleFor(rec.name, NoteFolder.transcripts, when).line,
            course: course.name,
          );
        }
      }
      final f = await s.notes.writeText(
        course,
        NoteFolder.transcripts,
        rec.name,
        md,
      );
      // segmenti con i tempi accanto alla registrazione (testo sincronizzato
      // con l'audio nel lettore delle registrazioni)
      try {
        final meta = await RecordingMeta.load(rec.file.path);
        meta
          ..segments = [
            for (var i = 0; i < segs.length; i++)
              TranscriptSegment(
                segs[i].start,
                segs[i].end ??
                    (i + 1 < segs.length
                        ? segs[i + 1].start
                        : segs[i].start + const Duration(seconds: 5)),
                segs[i].text,
              ),
          ]
          ..transcriptSource = transcriptionEngineLabel(used);
        await meta.save(rec.file.path);
      } catch (_) {
        // la trascrizione Markdown basta
      }
      s.revision.bump();
      return f.path;
    },
    onFinished: (j) {
      // annullata: niente messaggio d'errore sulla card
      if (j.state == JobState.failed && j.cancelled) s.jobs.dismiss(j);
    },
  );
  showSnack(
    context,
    startedMessage ??
        tr(
          'Trascrizione avviata: puoi continuare a usare l\'app.',
          'Transcription started: you can keep using the app.',
        ),
  );
}

/// «Trascrivi con…» / «Trascrivi di nuovo con…»: sceglie il modello per
/// questa trascrizione fra quelli scaricati e il modello integrato, poi la
/// avvia. [current] è il modello della trascrizione che c'è già (segnato
/// nell'elenco).
Future<void> chooseWhisperModelAndTranscribe(
  BuildContext context,
  Course course,
  NoteFile rec, {
  bool again = false,
  String? current,
}) async {
  final s = context.read<AppServices>();
  final models = await s.whisper.availableModels();
  final auto = await s.whisper.resolveModel();
  final device = await s.whisper.deviceProfile();
  if (!context.mounted) return;
  if (models.isEmpty) {
    showSnack(
      context,
      s.whisper.isPhone
          ? tr(
              'Nessun modello Whisper: scaricane uno da Collegamenti → Whisper.',
              'No Whisper model: download one from Connections → Whisper.',
            )
          : tr(
              'Nessun motore: scarica Nemotron o un modello Whisper da '
                  'Collegamenti → Whisper.',
              'No engine: download Nemotron or a Whisper model from '
                  'Connections → Whisper.',
            ),
    );
    return;
  }
  // lingua della lezione: quella della registrazione o dell'insegnamento,
  // cambiabile qui (mai il rilevamento automatico)
  var lang = await recordingLanguageOf(s.settings, course, rec.file.path);
  if (!context.mounted) return;
  final picked = await showAppSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                again
                    ? tr('Trascrivi di nuovo con…', 'Transcribe again with…')
                    : tr('Trascrivi con…', 'Transcribe with…'),
                style: Theme.of(c).textTheme.titleMedium,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: StatefulBuilder(
                builder: (c, setLocal) => Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('Lingua della lezione', 'Lecture language'),
                        style: Theme.of(c).textTheme.bodyMedium,
                      ),
                    ),
                    SegmentedButton<String>(
                      key: const Key('transcribe-language'),
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(
                          value: 'it',
                          label: Text(tr('Italiano', 'Italian')),
                        ),
                        ButtonSegment(
                          value: 'en',
                          label: Text(tr('Inglese', 'English')),
                        ),
                      ],
                      selected: {lang},
                      onSelectionChanged: (v) => setLocal(() => lang = v.first),
                    ),
                  ],
                ),
              ),
            ),
            for (final m in models)
              ListTile(
                leading: Icon(
                  m.id == auto?.id
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(whisperModelLabel(m.id)),
                subtitle: Text(
                  [
                    if (m.id == kBuiltInWhisperModel.id)
                      'base q5_1, ${m.disk}'
                    else if (m.isNemotron)
                      tr('NVIDIA, veloce, ${m.disk}', 'NVIDIA, fast, ${m.disk}')
                    else
                      '${m.disk} · RAM ${m.ram}',
                    if (m.id == auto?.id) tr('usato di solito', 'usually used'),
                    if (m.id == current)
                      tr('trascrizione attuale', 'current transcript'),
                    if (!deviceCanRun(m, device))
                      tr(
                        'pesante per questo dispositivo',
                        'heavy for this device',
                      ),
                  ].join(' · '),
                ),
                onTap: () => Navigator.pop(c, m.id),
              ),
          ],
        ),
      ),
    ),
  );
  if (picked == null || !context.mounted) return;
  transcribeWithWhisper(
    context,
    course,
    rec,
    model: picked,
    again: again,
    language: lang,
  );
}

/// I tre passi mostrati nel riquadro dell'AI (Registra → insegnamento).
List<String> get kAiSteps => [
  tr(
    '1) Avvia una chat con il tuo modello AI di riferimento.',
    '1) Start a chat with your preferred AI model.',
  ),
  tr(
    '2) Allega i file da far analizzare e incolla il prompt consigliato.',
    '2) Attach the files to analyze and paste the suggested prompt.',
  ),
  tr(
    '3) Leggi la risposta nella chat della tua AI.',
    '3) Read the answer in your AI chat.',
  ),
];

/// Passi quando la risposta torna nell'app da sola (trascrizione, riassunto).
List<String> _captureSteps(String ai, String what) => [
  tr(
    '1) Apri $ai con il tuo account universitario.',
    '1) Open $ai with your university account.',
  ),
  tr(
    '2) Allega il file e incolla il prompt (è già copiato).',
    '2) Attach the file and paste the prompt (it is already copied).',
  ),
  tr(
    '3) Copia $what e torna in UniNotes: si salva da sola.',
    '3) Copy $what and go back to UniNotes: it saves by itself.',
  ),
];

/// «Trascrivi con Gemini», con l'account (universitario) dell'utente e senza
/// chiave API: si apre Gemini con il file della registrazione da allegare e
/// il prompt da inviare; la trascrizione copiata in Gemini si salva da sola
/// al ritorno nell'app (`Trascrizioni/<lezione> (Gemini).md`).
Future<void> transcribeWithGemini(
  BuildContext context,
  Course course,
  NoteFile rec,
) async {
  final s = context.read<AppServices>();
  final name = transcriptName(rec.name, TranscriptKind.gemini);
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  await showAiRequestDialog(
    context,
    title: tr('Trascrivi con Gemini', 'Transcribe with Gemini'),
    ai: ReferenceAi.gemini,
    steps: _captureSteps('Gemini', tr('la trascrizione', 'the transcript')),
    prompt: manualTranscriptionPrompt(course.name),
    files: [rec.file],
    onCapture: (text) => _saveCaptured(
      s,
      messenger,
      course,
      NoteFolder.transcripts,
      name,
      text,
      tr('Trascrizione di Gemini salvata.', 'Gemini transcript saved.'),
    ),
  );
}

/// «Riassumi con Gemini»: riassunto formattato della trascrizione; il
/// riassunto copiato in Gemini si salva da solo nei Riassunti.
Future<void> summarizeWithGemini(
  BuildContext context,
  Course course,
  NoteFile transcript,
) async {
  final s = context.read<AppServices>();
  final messenger = ScaffoldMessenger.maybeOf(context);
  await showAiRequestDialog(
    context,
    title: tr('Riassumi con Gemini', 'Summarize with Gemini'),
    ai: ReferenceAi.gemini,
    steps: _captureSteps('Gemini', tr('il riassunto', 'the summary')),
    prompt: summaryOfTranscriptPrompt(
      course.name,
      p.basename(transcript.file.path),
    ),
    files: [transcript.file],
    onCapture: (text) => _saveCaptured(
      s,
      messenger,
      course,
      NoteFolder.summaries,
      lessonOfTranscript(transcript.name),
      text,
      tr('Riassunto salvato.', 'Summary saved.'),
    ),
  );
}

/// Salva il testo copiato dall'app AI in [folder]/[name].md; l'avviso
/// permette di annullare (torna il file di prima, se c'era).
Future<void> _saveCaptured(
  AppServices s,
  ScaffoldMessengerState? messenger,
  Course course,
  NoteFolder folder,
  String name,
  String text,
  String done,
) async {
  final dir = await s.notes.courseDir(course, folder);
  final target = File(p.join(dir.path, '${NotesStore.safeName(name)}.md'));
  // i byte, non il testo: un file non in UTF-8 con «Annulla» torna identico
  // (letto come testo diventava «�» al posto delle lettere accentate)
  final before = await target.exists() ? await target.readAsBytes() : null;
  await s.notes.writeText(course, folder, name, text);
  s.revision.bump();
  // «Annulla»: il file torna com'era (o sparisce, se era nuovo)
  showUndoSnackBarOn(
    messenger,
    done,
    onUndo: () async {
      if (before == null) {
        if (await target.exists()) await target.delete();
      } else {
        // (scrittura sicura: con il disco pieno il testo di prima non si
        // perde troncando il file)
        await writeBytesAtomic(target, before);
      }
      s.revision.bump();
    },
  );
}

/// «Allega» nei Riassunti: copia i file scelti (Markdown, PDF, Word…) nella
/// cartella Riassunti del corso.
Future<void> attachSummaries(BuildContext context, Course course) async {
  final s = context.read<AppServices>();
  final List<PlatformFile> picked;
  try {
    picked = await FilePicker.pickFiles(
      dialogTitle: tr(
        'Scegli i riassunti da allegare',
        'Choose the summaries to attach',
      ),
    );
  } catch (e) {
    if (context.mounted) {
      showSnack(
        context,
        tr('Selezione non riuscita: $e', 'Selection failed: $e'),
      );
    }
    return;
  }
  if (picked.isEmpty) return;
  var n = 0;
  Object? error;
  try {
    final dir = await s.notes.courseDir(course, NoteFolder.summaries);
    for (final f in picked) {
      final src = f.path;
      if (src == null) continue;
      var dest = p.join(dir.path, p.basename(src));
      for (var i = 2; await File(dest).exists(); i++) {
        dest = p.join(
          dir.path,
          '${p.basenameWithoutExtension(src)} ($i)${p.extension(src)}',
        );
      }
      try {
        // (via un file temporaneo: con il disco pieno non resta un riassunto
        // troncato che sembra un file buono)
        await copyFileSafely(File(src), dest);
        n++;
      } on FileSystemException catch (e) {
        // file sparito o bloccato, disco pieno: si allegano gli altri
        error ??= e;
      }
    }
  } on FileSystemException catch (e) {
    error ??= e;
  }
  s.revision.bump();
  if (error != null && context.mounted) {
    showSnack(
      context,
      tr(
        'Alcuni file non sono stati allegati: $error',
        'Some files were not attached: $error',
      ),
    );
    if (n == 0) return;
  }
  if (context.mounted && n > 0) {
    showSnack(
      context,
      n == 1
          ? tr('Riassunto allegato.', 'Summary attached.')
          : tr('$n riassunti allegati.', '$n summaries attached.'),
    );
  }
}

/// «Studia con la tua AI di riferimento» (Registra → insegnamento): prompt
/// per [task] e file del corso da allegare.
Future<void> askReferenceAi(
  BuildContext context,
  Course course,
  AiTask task,
) async {
  final s = context.read<AppServices>();
  final ai = await s.settings.referenceAi();
  final files = await collectAiFiles(s, course);
  if (!context.mounted) return;
  await showAiRequestDialog(
    context,
    title: tr(
      'Apri con la tua app di riferimento',
      'Open with your preferred app',
    ),
    ai: ai,
    steps: kAiSteps,
    prompt: task.prompt(
      course,
      ai,
      files: [for (final f in files) p.basename(f.path)],
      today: DateTime.now(),
    ),
    files: files,
  );
}

/// «Apri in (AI)» per una sola trascrizione, riassunto o appunto.
Future<void> openNoteInAi(
  BuildContext context,
  Course course,
  NoteFile note,
) async {
  final s = context.read<AppServices>();
  final ai = await s.settings.referenceAi();
  if (!context.mounted) return;
  final t = await showAppSheet<AiTask>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                lessonTitleNow(note).line,
                style: Theme.of(c).textTheme.titleMedium,
              ),
            ),
            for (final t in AiTask.values)
              ListTile(
                title: Text(t.label),
                subtitle: Text(t.description),
                onTap: () => Navigator.pop(c, t),
              ),
          ],
        ),
      ),
    ),
  );
  if (t == null || !context.mounted) return;
  await showAiRequestDialog(
    context,
    title: tr(
      'Apri con la tua app di riferimento',
      'Open with your preferred app',
    ),
    ai: ai,
    steps: kAiSteps,
    prompt: t.prompt(
      course,
      ai,
      files: [p.basename(note.file.path)],
      today: DateTime.now(),
    ),
    files: [note.file],
  );
}

// PDF del Markdown: sul PC accanto al file e aperto; sul telefono
/// "Salva con nome".
Future<void> exportPdf(
  BuildContext context,
  NoteFile note, {
  required String subtitle,
}) async {
  try {
    // trascrizioni del vecchio formato: senza gli orari delle frasi
    final bytes = await markdownToPdf(
      stripTranscriptTimes(await readTextLenient(note.file)),
      title: lessonTitleNow(note).line,
      subtitle: subtitle,
    );
    if (isDesktop) {
      final out = File(p.setExtension(note.file.path, '.pdf'));
      // (scrittura sicura: il PDF esportato prima non si perde se il disco
      // è pieno)
      await writeBytesAtomic(out, bytes);
      final r = await ExternalLauncher.openPath(out.path);
      if (context.mounted) showLaunchResult(context, r);
      return;
    }
    final dest = await FilePicker.saveFile(
      dialogTitle: tr('Salva PDF', 'Save PDF'),
      fileName: '${note.name}.pdf',
      bytes: Uint8List.fromList(bytes),
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );
    if (dest != null && context.mounted) {
      showSnack(context, tr('PDF salvato.', 'PDF saved.'));
    }
  } catch (e) {
    if (context.mounted) {
      showSnack(
        context,
        tr('Esportazione PDF non riuscita: $e', 'PDF export failed: $e'),
      );
    }
  }
}

/// Copia del file sul telefono (cartella scelta) o condivisione.
Future<void> saveCopy(BuildContext context, NoteFile note) async {
  try {
    final dest = await FilePicker.saveFile(
      dialogTitle: tr('Salva una copia', 'Save a copy'),
      fileName: p.basename(note.file.path),
      bytes: await note.file.readAsBytes(),
    );
    if (dest != null && context.mounted) {
      showSnack(context, tr('Copia salvata.', 'Copy saved.'));
    }
  } catch (e) {
    if (context.mounted) {
      showSnack(
        context,
        tr('Salvataggio non riuscito: $e', 'Could not save: $e'),
      );
    }
  }
}

Future<void> shareNote(BuildContext context, NoteFile note) =>
    shareFiles(context, [note.file], subject: lessonTitleNow(note).line);

/// Rinomina un file degli appunti. Una lezione si rinomina insieme a
/// trascrizione, riassunto e PDF con lo stesso nome; gli allegati di Studio
/// che li collegano vengono aggiornati.
Future<String?> renameNote(
  BuildContext context,
  Course course,
  NoteFile f,
) async {
  final s = context.read<AppServices>();
  if (s.jobs.runningOn(f.file.path) != null) {
    showSnack(
      context,
      tr(
        'Attendi la fine della trascrizione o del riassunto.',
        'Wait for the transcription or summary to finish.',
      ),
    );
    return null;
  }
  if (s.recorder.active && s.recorder.path == f.file.path) {
    showSnack(
      context,
      tr(
        'La registrazione è ancora in corso.',
        'The recording is still in progress.',
      ),
    );
    return null;
  }
  final lesson = NotesStore.lessonFolders.contains(f.folder);
  final name = await promptText(
    context,
    title: lesson
        ? tr('Rinomina la lezione', 'Rename the lecture')
        : tr('Rinomina', 'Rename'),
    label: lesson
        ? tr(
            'Nuovo nome (anche per trascrizione e riassunto)',
            'New name (also for transcript and summary)',
          )
        : tr('Nuovo nome', 'New name'),
    // il nome come lo vede l'utente (orario con «:»)
    initial: f.title,
  );
  if (name == null || !context.mounted) return null;
  // data e ora della lezione, lette prima che il .json cambi nome
  final when = lessonWhenNow(f);
  // la lezione si rinomina insieme (registrazione, trascrizione, riassunto):
  // senza parola davanti la parte uguale per tutti e tre
  final shownStyle = isLessonFolder(f.folder)
      ? NoteFolder.recordings
      : f.folder;
  try {
    final moves = await s.notes.rename(course, f, name);
    if (moves.isEmpty) return null;
    // il nome davvero dato ai file (ripulito e, su Windows, accorciato
    // perché il percorso non superi i 260 caratteri)
    final newName = moves[f.file.path] == null
        ? NotesStore.fileStem(name)
        : p.basenameWithoutExtension(moves[f.file.path]!);
    await s.study.renameAttachmentPaths(
      moves,
      oldName: f.name,
      newName: newName,
      oldTitle: f.title,
      newTitle: NotesStore.displayName(newName),
      // titoli salvati come le card («Riassunto 16-12-2026, 10:30 · …»): si
      // cambia la parte dopo la parola, uguale per registrazione,
      // trascrizione e riassunto
      oldShown: lessonTitleFor(f.name, shownStyle, when).line,
      newShown: lessonTitleFor(newName, shownStyle, when).line,
    );
    // il programma scelto per aprire il file segue il nuovo nome
    final choices = OpenChoiceStore(s.settings);
    for (final m in moves.entries) {
      await choices.moveFile(m.key, m.value);
    }
    s.revision.bump();
    if (context.mounted) {
      showSnack(
        context,
        moves.length == 1
            ? tr('Rinominato.', 'Renamed.')
            : tr(
                'Rinominati ${moves.length} file.',
                'Renamed ${moves.length} files.',
              ),
      );
    }
    return newName;
  } on FileSystemException catch (e) {
    if (context.mounted) showSnack(context, '${e.message}.');
    return null;
  }
}

/// File che si stanno spostando in «Eliminati di recente».
final Set<String> _trashing = {};

/// «Elimina»: il file (per una registrazione anche i suoi dati) va in
/// «Eliminati di recente» per 30 giorni; l'avviso permette di annullare.
Future<bool> trashNote(BuildContext context, Course course, NoteFile f) async {
  final s = context.read<AppServices>();
  if (s.jobs.runningOn(f.file.path) != null) {
    showSnack(
      context,
      tr(
        'Attendi la fine della trascrizione o del riassunto.',
        'Wait for the transcription or summary to finish.',
      ),
    );
    return false;
  }
  // nome come nelle card: «Riassunto 16-12-2026, 10:30 · Appunti Rossi»
  final shown = (await lessonTitleOf(f)).line;
  if (!context.mounted) return false;
  final ok = f.isAudio
      ? await confirmDeleteRecording(context, name: shown)
      : await confirmDialog(
          context,
          tr('Eliminare "$shown"?', 'Delete "$shown"?'),
          tr(
            'Il file va in «Eliminati di recente» per 30 giorni.',
            'The file goes to «Recently deleted» for 30 days.',
          ),
        );
  if (!ok || !context.mounted) return false;
  // doppio tocco su «Elimina» mentre il primo sposta ancora il file (copia
  // fra unità diverse): un solo spostamento
  if (!_trashing.add(f.file.path)) return false;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final TrashEntry? entry;
  try {
    entry = await s.trash.trash(
      [f.file, if (f.isAudio) RecordingMeta.sidecarOf(f.file.path)],
      title: shown,
      course: course.name,
    );
  } catch (e) {
    // file in uso, disco pieno: il file resta al suo posto
    if (context.mounted) {
      showSnack(
        context,
        tr('Eliminazione non riuscita: $e', 'Could not delete: $e'),
      );
    }
    return false;
  } finally {
    _trashing.remove(f.file.path);
  }
  s.revision.bump();
  final done = entry;
  // il programma scelto per aprirlo va via con il file (non con «Annulla»)
  Future<void> forgetChoice() =>
      OpenChoiceStore(s.settings).forgetFile(f.file.path);
  if (done != null && messenger != null && context.mounted) {
    showUndoSnackBar(
      context,
      tr('Spostato in «Eliminati di recente».', 'Moved to «Recently deleted».'),
      messenger: messenger,
      undoneMessage: tr('«$shown» ripristinato.', '«$shown» restored.'),
      onUndo: () async {
        await s.trash.restore(done);
        s.revision.bump();
      },
      onCommit: forgetChoice,
    );
  } else if (done != null) {
    await forgetChoice();
  }
  return entry != null;
}
