import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/i18n/lang.dart';
import '../../../core/academic/student_profile.dart';
import '../../../core/catalog/catalog_models.dart';
import '../../../core/catalog/catalog_service.dart';
import '../../../core/catalog/curricula.dart';
import '../../../core/catalog/path_setup.dart';
import '../../../core/feedback/app_modals.dart';
import '../../../core/services/app_services.dart';
import '../../../core/services/calendar_export.dart';
import '../../../utils/dates.dart';
import '../../../widgets/adaptive_row.dart';
import '../../../widgets/catalog_download.dart';
import '../../../widgets/common.dart';
import '../../onboarding/onboarding_flow.dart' show showChangePath;
import '../../onboarding/percorso_field.dart';
import '../dialogs/text_edit_dialog.dart';
import '../logic/formatting.dart';
import '../widgets/async_action_button.dart';
import '../widgets/settings_card.dart';

class _ProfileData {
  const _ProfileData(
    this.profile,
    this.baseUrl,
    this.meta,
    this.ammissione,
    this.percorsi,
    this.dati,
    this.mirror,
  );
  final StudentProfile? profile;
  final String baseUrl;

  /// Copia di riserva del database (Cloudflare) quando si usa l'indirizzo
  /// predefinito su GitHub; null altrimenti.
  final String? mirror;
  final DatabaseMeta? meta;
  final Ammissione? ammissione;

  /// Dati del corso del profilo salvati sul dispositivo.
  final AteneoSulDispositivo? dati;

  /// Percorsi del corso di laurea, se sono più d'uno.
  final PercorsiCorso? percorsi;
}

/// "Il mio percorso": ateneo, corso, anno e anno accademico con «Cambia
/// corso» accanto al titolo; aggiorna il database pubblico e indirizzo del
/// database (sulla stessa riga). Senza connessione l'aggiornamento mostra il
/// messaggio che la chiede, con «Riprova» ([aggiornaDatabase]).
class ProfileSection extends StatelessWidget {
  const ProfileSection({super.key});

  static Future<_ProfileData> _load(AppServices s) async {
    final p = await s.profiles.load();
    // requisiti di accesso dalla copia salvata del file del corso (niente
    // rete: se manca si scarica con «Riprova», non aprendo le Impostazioni)
    final file = p == null
        ? null
        : await s.catalog.corsiAteneo(
            p.universityId,
            remote: false,
            scarica: false,
            corso: p.degreeId,
          );
    final corso = p == null ? null : file?.data.corso(p.degreeId);
    final percorsi = corso == null ? null : PercorsiCorso.di(corso);
    final base = await s.catalog.baseUrl();
    return _ProfileData(
      p,
      base,
      await s.catalog.localMeta(),
      corso?.ammissione,
      percorsi != null && percorsi.daScegliere ? percorsi : null,
      p == null ? null : await s.catalog.datiCorso(p.universityId, p.degreeId),
      base == kDefaultCatalogBaseUrl ? s.catalog.mirrorBaseUrl : null,
    );
  }

  /// «Dati del corso»: spazio occupato e data dell'ultimo download.
  static String _datiLabel(AteneoSulDispositivo d) {
    if (!d.corsi) return tr('non ancora scaricati', 'not downloaded yet');
    return [
      if (d.byte > 0)
        tr(
          '${formatBytes(d.byte)} sul dispositivo',
          '${formatBytes(d.byte)} on the device',
        ),
      if (d.scaricatoIl != null)
        tr(
          'scaricati il ${formatDmy(d.scaricatoIl!)}',
          'downloaded on ${formatDmy(d.scaricatoIl!)}',
        ),
    ].join(' · ').ifEmpty(tr('inclusi nell\'app', 'included in the app'));
  }

  @override
  Widget build(BuildContext context) {
    return SettingsCard(
      title: tr('Il mio percorso', 'My path'),
      icon: Icons.school_outlined,
      // cambio del corso di laurea (università, corso, anno) dentro la card
      trailing: TextButton.icon(
        key: const Key('change-path'),
        onPressed: () => showChangePath(context),
        icon: const Icon(Icons.swap_horiz),
        label: Text(tr('Cambia corso', 'Change program')),
      ),
      children: [
        RevisionBuilder<_ProfileData>(
          load: _load,
          builder: (context, d) {
            final p = d.profile;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (p == null)
                  InfoRow(
                    tr('Percorso', 'Path'),
                    tr('non ancora scelto', 'not chosen yet'),
                  )
                else ...[
                  InfoRow(tr('Università', 'University'), p.universityName),
                  InfoRow(
                    tr('Corso', 'Program'),
                    [
                      p.degreeName,
                      if (p.classCode != null)
                        tr('classe ${p.classCode}', 'class ${p.classCode}'),
                    ].join(' · '),
                  ),
                  InfoRow(
                    tr('Tipo', 'Type'),
                    TipoCorso.fromKey(p.degreeType).label,
                  ),
                  InfoRow(
                    tr('Anno', 'Year'),
                    p.fuoriCorso
                        ? tr(
                            'Fuori corso · ${p.currentYear}° anno del piano',
                            'Overdue · year ${p.currentYear} of the plan',
                          )
                        : tr(
                            '${p.currentYear}° anno di ${p.durationYears}',
                            'Year ${p.currentYear} of ${p.durationYears}',
                          ),
                  ),
                  InfoRow(
                    tr('Anno accademico', 'Academic year'),
                    p.academicYearOf(p.currentYear).label,
                  ),
                  if (d.percorsi case final ps?)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: PercorsoField(
                        percorsi: ps,
                        value: p.curriculum,
                        onChanged: (v) => _changeCurriculum(context, v),
                      ),
                    ),
                  if (d.ammissione case final a?) ..._ammissione(context, a),
                ],
                InfoRow(
                  'Database',
                  [
                        if (d.meta?.versione != null)
                          tr(
                            'versione ${formatDmyString(d.meta!.versione!)}',
                            'version ${formatDmyString(d.meta!.versione!)}',
                          ),
                        if (p?.catalogVersion != null)
                          tr(
                            'importato ${formatDmyString(p!.catalogVersion!)}',
                            'imported ${formatDmyString(p.catalogVersion!)}',
                          ),
                      ]
                      .join(' · ')
                      .ifEmpty(
                        tr('non ancora scaricato', 'not downloaded yet'),
                      ),
                ),
                if (d.dati case final dati?)
                  InfoRow(
                    tr('Dati del corso', 'Course data'),
                    _datiLabel(dati),
                  ),
                InfoRow(tr('Indirizzo', 'Address'), d.baseUrl),
                // copia su Cloudflare, usata quando GitHub non risponde
                if (d.mirror case final m?)
                  InfoRow(tr('Copia di riserva', 'Backup copy'), m),
                // percorso dal catalogo ma dati del corso non scaricati
                // (es. primo avvio offline): avviso con «Riprova»
                if (p != null && !p.manual && d.dati?.corsi == false)
                  CatalogOfflineNotice(onRetry: () => _refresh(context)),
              ],
            );
          },
        ),
        // «Aggiorna database» e «Indirizzo del database» sulla stessa riga se
        // c'è posto per tutte e due le scritte, altrimenti una sotto l'altra
        // (finestra stretta o caratteri grandi)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: LayoutBuilder(
            builder: (context, c) {
              final refresh = AsyncActionButton(
                key: const Key('catalog-refresh'),
                label: tr('Aggiorna database', 'Update database'),
                icon: Icons.cloud_download_outlined,
                filled: true,
                errorTitle: tr('Aggiornamento non riuscito', 'Update failed'),
                onPressed: () => _refresh(context),
              );
              final url = OutlinedButton.icon(
                key: const Key('catalog-url'),
                onPressed: () => _editUrl(context),
                icon: const Icon(Icons.link),
                label: Text(tr('Indirizzo del database', 'Database address')),
              );
              // le scritte vanno a capo, ma una parola sola non si spezza: ogni
              // pulsante deve avere posto per la sua parola più lunga, più
              // l'icona, lo spazio e i margini interni (80 px)
              final word = AdaptiveActionRow.measure(
                context,
                tr('Indirizzo', 'Address'),
                80,
                null,
              );
              final need = 2 * word + 8;
              if (!c.hasBoundedWidth || c.maxWidth >= need) {
                return Row(
                  children: [
                    Expanded(child: refresh),
                    const SizedBox(width: 8),
                    Expanded(child: url),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [refresh, const SizedBox(height: 8), url],
              );
            },
          ),
        ),
        const CatalogDownloadProgress(),
      ],
    );
  }

  /// Accesso, test d'ingresso, OFA e inglese come li descrive l'ateneo; il
  /// testo completo («Accesso e OFA») si apre dalla riga «Accesso».
  List<Widget> _ammissione(BuildContext context, Ammissione a) {
    final dettagli = a.requisiti == null
        ? null
        : TextButton.icon(
            key: const Key('accesso-ofa'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: () => _showRequisiti(context, a),
            icon: const Icon(Icons.rule_outlined, size: 18),
            label: Text(tr('Accesso e OFA', 'Admission and OFA')),
          );
    return [
      if (a.accesso != null)
        AccessoRow(value: a.accesso!, action: dettagli)
      else if (dettagli != null)
        Align(alignment: Alignment.centerLeft, child: dettagli),
      if (a.test.isNotEmpty)
        InfoRow(tr("Test d'ingresso", 'Entrance test'), a.test.join(', ')),
      if (a.ofa != null)
        InfoRow(
          'OFA',
          a.ofa!
              ? tr(
                  'previsti se la verifica iniziale non è superata',
                  'expected if the initial assessment is not passed',
                )
              : tr('non previsti', 'not expected'),
        ),
      if (a.livelloInglese != null)
        InfoRow(
          tr('Inglese richiesto', 'English required'),
          tr('livello ${a.livelloInglese}', 'level ${a.livelloInglese}'),
        ),
    ];
  }

  /// Testo completo dei requisiti di accesso e degli OFA, con la fonte.
  Future<void> _showRequisiti(BuildContext context, Ammissione a) =>
      showAppDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tr('Accesso e OFA', 'Admission and OFA')),
          content: SingleChildScrollView(
            child: SelectableText(
              [
                a.requisiti!,
                if (a.fonte != null)
                  tr('Fonte: ${a.fonte}', 'Source: ${a.fonte}'),
              ].join('\n\n'),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(tr('Chiudi', 'Close')),
            ),
          ],
        ),
      );

  Future<void> _changeCurriculum(BuildContext context, String? v) async {
    final s = context.read<AppServices>();
    try {
      final r = await PathSetupService(s).changeCurriculum(v);
      if (context.mounted) {
        showSnack(
          context,
          r.imported
              ? tr(
                  'Percorso aggiornato: ${r.courses} insegnamenti nel piano.',
                  'Path updated: ${r.courses} courses in the plan.',
                )
              : (r.message ?? tr('Percorso aggiornato.', 'Path updated.')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        showSnack(context, tr('Cambio non riuscito: $e', 'Change failed: $e'));
      }
    }
  }

  Future<void> _refresh(BuildContext context) async {
    final s = context.read<AppServices>();
    final cal = CalendarExport(s);
    // file .ics solo dove il calendario di sistema non si collega (macOS) e
    // se lo studente l'ha scelto; altrove le nuove prove ci vanno da sole
    final AggiornamentoDatabase agg;
    var ics = false;
    var before = <int?>{};
    try {
      ics = !s.reminders.calendar.supported && await cal.enabled();
      before = {
        if (ics)
          for (final e in await cal.pendingWithDate()) e.id,
      };
      agg = await aggiornaDatabase(s);
    } catch (e) {
      if (context.mounted) {
        showSnack(
          context,
          tr('Aggiornamento non riuscito: $e', 'Update failed: $e'),
        );
      }
      return;
    }
    if (!context.mounted) return;
    // senza connessione: messaggio che la chiede, con «Riprova»
    if (agg.offline) {
      mostraServeConnessione(
        context,
        message: agg.messaggioOffline,
        onRetry: () => _refresh(context),
      );
      return;
    }
    final r = agg.result!;
    // Nuove prove con una data dal database: «Aggiungi al calendario»?
    final added = [
      if (ics)
        for (final e in await cal.pendingWithDate())
          if (!before.contains(e.id)) e,
    ];
    if (added.isNotEmpty && context.mounted) {
      final ok = await confirmDialog(
        context,
        tr('Nuove date d\'esame', 'New exam dates'),
        tr(
          'Il database ha aggiunto ${added.length} '
              '${added.length == 1 ? 'prova' : 'prove'} con una data. '
              'Aggiungerle al calendario?',
          'The database added ${added.length} '
              '${added.length == 1 ? 'test' : 'tests'} with a date. '
              'Add them to the calendar?',
        ),
      );
      if (ok) {
        final opened = await cal.open(added, name: 'nuove prove');
        if (context.mounted) showLaunchResult(context, opened);
      }
    }
    if (!context.mounted) return;
    showSnack(
      context,
      r.imported
          ? tr(
              'Piano aggiornato: ${r.courses} insegnamenti, ${r.books} libri '
                  '(${r.source?.label ?? ''}).',
              'Plan updated: ${r.courses} courses, ${r.books} books '
                  '(${r.source?.label ?? ''}).',
            )
          : (r.message ?? tr('Nessun aggiornamento.', 'No updates.')),
    );
  }

  Future<void> _editUrl(BuildContext context) async {
    final s = context.read<AppServices>();
    final current = await s.catalog.baseUrl();
    if (!context.mounted) return;
    final v = await showTextEditDialog(
      context,
      title: tr('Indirizzo del database', 'Database address'),
      initialValue: current,
      label: tr('Cartella del database (URL)', 'Database folder (URL)'),
      hint: kDefaultCatalogBaseUrl,
      validator: (v) {
        if (v.isEmpty) return null;
        final uri = Uri.tryParse(v);
        return (uri == null ||
                !(uri.isScheme('https') || uri.isScheme('http')) ||
                uri.host.isEmpty)
            ? tr('Usa un URL http(s)://…', 'Use an http(s)://… URL')
            : null;
      },
    );
    if (v == null) return;
    await s.catalog.setBaseUrl(v);
    s.revision.bump();
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

/// Riga «Accesso» con, sulla stessa riga, «Accesso e OFA» (testo completo).
/// Su schermi stretti il pulsante va sotto il valore, sempre nella riga.
class AccessoRow extends StatelessWidget {
  const AccessoRow({super.key, required this.value, this.action});
  final String value;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final action = this.action;
    if (action == null) return InfoRow(tr('Accesso', 'Admission'), value);
    final theme = Theme.of(context);
    final label = SizedBox(
      width: 150,
      child: Text(
        tr('Accesso', 'Admission'),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
    final text = SelectableText(value, style: theme.textTheme.bodyMedium);
    return Padding(
      key: const Key('accesso-row'),
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= 480;
          return Row(
            crossAxisAlignment: wide
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            children: [
              label,
              Expanded(
                child: wide
                    ? text
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [text, action],
                      ),
              ),
              if (wide) ...[const SizedBox(width: 8), action],
            ],
          );
        },
      ),
    );
  }
}
