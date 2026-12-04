/// Resa parziale nel lettore: quando un file non si può mostrare come
/// nell'originale (formato a resa parziale, [ReaderFormat.limited], o parti
/// del singolo file non disegnate, [RDoc.limits]) all'apertura si chiede se
/// aprirlo con l'app di riferimento o vedere l'anteprima semplificata.
///
/// Libri, materiali, allegati e gli altri elenchi chiedono PRIMA di aprire,
/// con la scheda di open_choice_card.dart, e nel lettore arrivano con
/// `askPartial: false`: questa finestra resta per i file aperti da dentro il
/// lettore (voci di un archivio, collegamenti di un documento) e per quelli
/// trascinati nella sezione File.
///
/// La scelta con «Non chiedere più» vale per l'estensione e si salva in
/// `dont_ask_reader_partial_<estensione>`: "external" (si apre subito con
/// l'app predefinita del sistema) o "preview" (si mostra l'anteprima senza
/// chiedere). Impostazioni → «Ripristina le domande» la cancella. La scheda la
/// legge come scelta per quel tipo di file ([OpenChoiceStore.ofType]).
library;

import 'package:flutter/material.dart';

import '../../core/feedback/app_modals.dart';
import '../../core/i18n/lang.dart';
import '../../repositories/settings_repository.dart';
import 'reader_formats.dart';
import 'reader_loader.dart';

/// Prefisso delle scelte salvate (una per estensione).
const String kReaderPartialPrefix = 'dont_ask_reader_partial_';

/// Scelta per un file a resa parziale.
enum PartialViewChoice {
  /// «Apri con un'altra app».
  external,

  /// «Vedi anteprima semplificata».
  preview,
}

/// Cosa manca nella resa di [content] (formato [format]), o null se l'app
/// lo mostra per intero. Per i file che il lettore non mostra affatto
/// ([InfoContent]) non si chiede: la loro pagina ha già «Apri con…».
String? readerShortfall(ReaderFormat format, ReaderContent content) {
  if (content is InfoContent) return null;
  final parts = <String>[
    ?format.limited,
    if (content is DocContent) ...content.doc.limits,
  ];
  if (parts.isEmpty) return null;
  return _joinItalian(parts.toSet().toList());
}

String _joinItalian(List<String> parts) {
  if (parts.length == 1) return parts.first;
  return '${parts.sublist(0, parts.length - 1).join(', ')}'
      '${tr(' e ', ' and ')}${parts.last}';
}

String _key(ReaderFormat format) => partialChoiceKey(format.extension);

/// Chiave della scelta salvata per l'estensione [extension] (con il punto).
String partialChoiceKey(String extension) {
  final ext = extension.startsWith('.') ? extension.substring(1) : extension;
  return '$kReaderPartialPrefix${ext.isEmpty ? 'senza_estensione' : ext}';
}

/// Scelta salvata con «Non chiedere più» per il formato, o null.
Future<PartialViewChoice?> savedPartialChoice(
  SettingsRepository? settings,
  ReaderFormat format,
) async {
  if (settings == null) return null;
  try {
    return switch (await settings.get(_key(format))) {
      'external' => PartialViewChoice.external,
      'preview' => PartialViewChoice.preview,
      _ => null,
    };
  } catch (_) {
    return null;
  }
}

/// Finestra «Anteprima semplificata»: due pulsanti («Vedi anteprima
/// semplificata», «Apri con un'altra app») e la casella «Non chiedere più»
/// per questo tipo di file. null se l'utente chiude la finestra (si resta
/// nell'anteprima).
Future<PartialViewChoice?> askPartialView(
  BuildContext context, {
  required ReaderFormat format,
  required String missing,
  SettingsRepository? settings,
}) async {
  var dontAsk = false;
  final choice = await showAppDialog<PartialViewChoice>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setLocal) => AlertDialog(
        scrollable: true,
        icon: const Icon(Icons.preview_outlined),
        title: Text(tr('Anteprima semplificata', 'Simplified preview')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(
                'L\'app mostra questo file (${format.label}) in forma '
                    'semplificata. Non mostra: $missing. Per vederlo com\'è, '
                    'aprilo con la sua app di riferimento.',
                'The app shows this file (${format.label}) in a simplified '
                    'form. It does not show: $missing. To see it as it is, open '
                    'it with its preferred app.',
              ),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              key: const Key('reader-partial-dont-ask'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
              value: dontAsk,
              onChanged: (v) => setLocal(() => dontAsk = v ?? false),
              title: Text(tr('Non chiedere più', 'Don\'t ask again')),
              subtitle: Text(
                tr(
                  'Per i file ${format.extension}',
                  'For ${format.extension} files',
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            key: const Key('reader-partial-preview'),
            onPressed: () => Navigator.pop(c, PartialViewChoice.preview),
            child: Text(
              tr('Vedi anteprima semplificata', 'View simplified preview'),
            ),
          ),
          FilledButton(
            key: const Key('reader-partial-external'),
            onPressed: () => Navigator.pop(c, PartialViewChoice.external),
            child: Text(tr('Apri con un\'altra app', 'Open with another app')),
          ),
        ],
      ),
    ),
  );
  if (choice != null && dontAsk && settings != null) {
    try {
      await settings.set(
        _key(format),
        choice == PartialViewChoice.external ? 'external' : 'preview',
      );
    } catch (_) {}
  }
  return choice;
}
