import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../widgets/common.dart' show showSnack;
import 'ai_assistants.dart';
import 'link_status.dart' show aiChosenMessage;
import 'links_widgets.dart';
import 'link_settings.dart';

/// Pagina dell'offerta di Google per gli studenti (piano, prezzo e durata
/// cambiano: a ottobre 2026 Google AI Plus, gratis per un periodo con la
/// verifica dello status e poi a pagamento). La pagina ufficiale è la fonte:
/// la nota non nomina piano né costi e non dice che ci sia di sicuro,
/// così non diventa falsa quando l'offerta finisce.
const kGoogleStudentOffer = 'https://gemini.google/students/';

/// «AI di riferimento»: l'assistente con cui lo studente lavora sul
/// materiale (ChatGPT, Claude, Copilot, Perplexity, NotebookLM, Gemini).
/// Nelle sezioni Studio e Registra l'app propone il prompt e i file da
/// allegare nella sua chat.
class AiReferenceCard extends StatefulWidget {
  const AiReferenceCard({super.key});

  @override
  State<AiReferenceCard> createState() => _AiReferenceCardState();
}

class _AiReferenceCardState extends State<AiReferenceCard> {
  late final AppServices _s = context.read<AppServices>();
  late Future<ReferenceAi> _future = _s.settings.referenceAi();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ReferenceAi>(
      future: _future,
      builder: (context, snap) {
        final ai = snap.data;
        return LinksCard(
          title: tr('AI di riferimento', 'Preferred AI'),
          icon: Icons.psychology_alt_outlined,
          subtitle: tr(
            'Scegli l\'assistente che utilizzerai per lavorare sul materiale '
                'da studiare.',
            'Choose the assistant you will use to work on your study '
                'material.',
          ),
          children: ai == null
              ? const [SizedBox(height: 48)]
              : [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final a in ReferenceAi.values)
                        ChoiceChip(
                          label: Text(a.label),
                          selected: a == ai,
                          onSelected: (_) async {
                            if (a == ai) return;
                            await _s.settings.setReferenceAi(a);
                            _s.revision.bump();
                            if (!context.mounted) return;
                            setState(() {
                              _future = Future.value(a);
                            });
                            showSnack(context, aiChosenMessage(a));
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      LinkText(
                        tr('Apri ${ai.label}', 'Open ${ai.label}'),
                        ai.web,
                      ),
                      if (Platform.isAndroid)
                        LinkText(
                          tr('Installa l\'app', 'Install the app'),
                          '${ai.playStoreUri}',
                          icon: Icons.shop_outlined,
                        ),
                      if (Platform.isIOS)
                        LinkText(
                          tr('Installa l\'app', 'Install the app'),
                          '${ai.appStoreUri}',
                          icon: Icons.shop_outlined,
                        ),
                    ],
                  ),
                  StatusLine(
                    tr(
                      'In uso: ${ai.label}. ${ai.hint}',
                      'In use: ${ai.label}. ${ai.hint}',
                    ),
                    ok: true,
                  ),
                  // Gemini (ex card «Gemini»): offerta studenti e
                  // trascrizione delle lezioni con l'account universitario
                  if (ai == ReferenceAi.gemini) ...[
                    NoteText(
                      tr(
                        'Google a volte ha offerte per gli studenti '
                            'universitari: se ce ne sono, piano, durata ed '
                            'eventuali costi sono nella pagina di Google. '
                            'Sulle registrazioni «Trascrivi con Gemini» apre Gemini '
                            'con il file e il prompt pronti.',
                        'Google sometimes has offers for university students: '
                            'if there are any, the plan, duration and any costs '
                            'are on the Google page. On recordings, "Transcribe '
                            'with Gemini" opens Gemini with the file and the '
                            'prompt ready.',
                      ),
                      icon: Icons.school_outlined,
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: LinkText(
                        tr(
                          'Offerte di Google per studenti',
                          'Google offers for students',
                        ),
                        kGoogleStudentOffer,
                      ),
                    ),
                  ] else
                    NoteText(
                      tr(
                        'Per trascrivere una lezione con Gemini usa «Trascrivi '
                            'con Gemini» sulla registrazione: si apre con il tuo '
                            'account Google.',
                        'To transcribe a lecture with Gemini, use "Transcribe '
                            'with Gemini" on the recording: it opens with your '
                            'Google account.',
                      ),
                      icon: Icons.info_outline,
                    ),
                  NoteText(
                    tr(
                      'Privacy: i file che condividi vanno all\'AI scelta con il tuo '
                          'account e seguono le sue regole. Non condividere dati personali '
                          'di altre persone.',
                      'Privacy: the files you share go to the chosen AI with your '
                          'account and follow its rules. Do not share personal data '
                          'of other people.',
                    ),
                    icon: Icons.privacy_tip_outlined,
                  ),
                ],
        );
      },
    );
  }
}
