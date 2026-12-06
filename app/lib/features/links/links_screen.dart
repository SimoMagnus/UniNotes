import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../core/theme/app_tokens.dart';
import '../../widgets/section_active.dart';
import 'ai_reference_card.dart';
import 'google_drive_card.dart';
import 'onedrive_card.dart';
import 'whisper_card.dart';

/// Collegamenti: tutto ciò che collega l'app a servizi esterni, in
/// quest'ordine: OneDrive, Google Drive (file e dati su tutti i
/// dispositivi), Whisper (trascrizione) e AI di riferimento. Il resto
/// dell'app funziona senza internet. Stati e messaggi di ogni collegamento:
/// `docs/collegamenti_stati.md`.
class LinksScreen extends StatefulWidget {
  const LinksScreen({super.key});

  @override
  State<LinksScreen> createState() => _LinksScreenState();
}

class _LinksScreenState extends State<LinksScreen>
    with SectionReturn<LinksScreen> {
  late final AppServices _s = context.read<AppServices>();
  bool _onedrivePrimary = false;

  @override
  void initState() {
    super.initState();
    _updatePrimary();
  }

  /// Ritorno nella sezione (resta viva nascosta): collegamenti riletti.
  @override
  void onSectionReturn() => _updatePrimary();

  /// Il prossimo passo suggerito (azione arancione): collegare OneDrive,
  /// se non è collegato nessun servizio cloud.
  Future<void> _updatePrimary() async {
    final next =
        !await _s.onedrive.connected() && !await _s.googleDrive.connected();
    if (mounted && next != _onedrivePrimary) {
      setState(() => _onedrivePrimary = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cards = <Widget>[
      _SectionLabel(tr('Sincronizzazione', 'Sync')),
      _SectionNote(
        tr(
          'File e dati dell\'app (Studio, esami, voti) su tutti i tuoi '
              'dispositivi. Google Drive: l\'app vede i file che salva lei e quelli '
              'che importi. OneDrive: vede tutto quello che metti nella cartella '
              'UniNotes, anche dal sito.',
          'Files and app data (Study, exams, grades) on all your devices. '
              'Google Drive: the app sees the files it saves itself and the ones '
              'you import. OneDrive: it sees everything you put in the UniNotes '
              'folder, including from the website.',
        ),
      ),
      OneDriveCard(primary: _onedrivePrimary, onChanged: _updatePrimary),
      GoogleDriveCard(onChanged: _updatePrimary),
      _SectionLabel(
        tr('Trascrizione delle registrazioni', 'Transcription of recordings'),
      ),
      const WhisperCard(),
      _SectionLabel(tr('Studio con l\'AI', 'Studying with AI')),
      const AiReferenceCard(),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(tr('Collegamenti', 'Connections'))),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          // Non un ListView: costruisce le card solo quando entrano nello
          // schermo e le butta quando escono, e queste card (OneDrive, Google
          // Drive, Whisper) a ogni nuova costruzione rileggono il loro stato
          // in modo asincrono, mostrano la rotellina e poi cambiano altezza:
          // scorrendo su e giù la pagina scattava e saltava. Sono poche:
          // costruite una volta sola e tenute. Ogni card ha il suo
          // RepaintBoundary (come nel ListView): scorrendo si spostano le
          // immagini già disegnate, e una rotellina o una barra in una card
          // ridisegna solo quella.
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final c in cards) RepaintBoundary(child: c)],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 2),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall),
  );
}

/// Riga di spiegazione sotto il titolo di una sezione.
class _SectionNote extends StatelessWidget {
  const _SectionNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 2, 20, 4),
    child: Text(
      text,
      style: TextStyle(fontSize: 13, color: context.tokens.textSecondary),
    ),
  );
}
