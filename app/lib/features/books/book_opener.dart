import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../core/services/book_library.dart';
import '../../core/services/external_launcher.dart';
import '../../models/book.dart';
import '../../widgets/common.dart';
import '../reader/open_choice_card.dart';
import '../reader/reader_screen.dart';
import 'pdf_reader_screen.dart';
import '../notes/safe_files.dart';

/// «Aggiungi» su un libro senza file: l'utente sceglie il file (l'app non
/// può verificare che sia davvero quel libro), che viene copiato nell'app;
/// il libro diventa «Scaricato». true se è stato associato un file.
Future<bool> attachBookFile(BuildContext context, Book book) async {
  final s = context.read<AppServices>();
  final PlatformFile? picked;
  try {
    picked = await FilePicker.pickFile(
      dialogTitle: tr(
        'Scegli il file di «${book.title}»',
        'Choose the file for «${book.title}»',
      ),
    );
  } catch (e) {
    if (context.mounted) {
      showSnack(
        context,
        tr('Selezione non riuscita: $e', 'Selection failed: $e'),
      );
    }
    return false;
  }
  final path = picked?.path;
  if (path == null) return false;
  try {
    final name = await s.library.store(path);
    await s.books.update(book.withFile(storedFile: () => name));
    s.revision.bump();
    if (context.mounted) {
      showSnack(
        context,
        tr('«${book.title}»: scaricato.', '«${book.title}»: downloaded.'),
      );
    }
    return true;
  } catch (e) {
    if (context.mounted) {
      showSnack(
        context,
        tr(
          'Copia nell\'app non riuscita: $e',
          'Could not copy into the app: $e',
        ),
      );
    }
    return false;
  }
}

/// Apre un libro:
/// - file nell'app: con il programma scelto o, se non c'è una scelta, dopo
///   aver chiesto con la scheda ([openFileChoosing]; [change] la mostra
///   comunque, «Cambia programma»); nel lettore interno PDF all'ultima pagina
///   letta salvata nel catalogo; EPUB, MOBI, DOCX, ... con la posizione del
///   lettore;
/// - solo percorso esterno a un file esistente: lo copia prima nell'app;
/// - cartella o percorso mancante: lo apre con il sistema (o lo segnala).
Future<void> openBook(
  BuildContext context,
  Book book, {
  bool change = false,
}) async {
  try {
    await _openBook(context, book, change);
  } on FileSystemException catch (e) {
    // cartella dei libri non accessibile, file sparito durante la copia
    if (context.mounted) {
      showSnack(
        context,
        tr(
          'Impossibile aprire "${book.title}": ${e.osError?.message ?? e.message}.',
          'Cannot open "${book.title}": ${e.osError?.message ?? e.message}.',
        ),
      );
    }
  }
}

Future<void> _openBook(BuildContext context, Book book, bool change) async {
  final s = context.read<AppServices>();
  var b = book;
  var file = await s.library.fileOf(b);
  final path = b.filePath?.trim();
  if (file == null && path != null && path.isNotEmpty) {
    if (await fileExistsQuick(path)) {
      if (context.mounted) {
        showSnack(
          context,
          tr(
            'Copio "${b.title}" nell\'app…',
            'Copying "${b.title}" into the app…',
          ),
        );
      }
      try {
        final name = await s.library.store(path);
        b = b.withFile(storedFile: () => name);
        await s.books.update(b);
        s.revision.bump();
        file = await s.library.fileOf(b);
      } catch (e) {
        if (context.mounted) {
          showSnack(
            context,
            tr(
              'Copia nell\'app non riuscita: $e',
              'Could not copy into the app: $e',
            ),
          );
        }
        return;
      }
    } else {
      final r = await ExternalLauncher.openPath(path);
      if (context.mounted) showLaunchResult(context, r);
      return;
    }
  }
  if (!context.mounted) return;
  if (file == null) {
    showSnack(
      context,
      b.storedFile != null
          ? tr(
              'Il file di "${b.title}" non è più nell\'app su questo dispositivo. '
                  'Modifica il libro per sceglierlo di nuovo.',
              'The file of "${b.title}" is no longer in the app on this device. '
                  'Edit the book to choose it again.',
            )
          : tr(
              'Nessun file associato a "${b.title}". '
                  'Modifica il libro per aggiungerlo all\'app.',
              'No file attached to "${b.title}". '
                  'Edit the book to add it to the app.',
            ),
    );
    return;
  }
  final local = file;
  final opened = b;
  await openFileChoosing(
    context,
    local.path,
    title: b.title,
    change: change,
    openViewer: () async {
      if (!context.mounted) return;
      final id = opened.id;
      if (BookLibrary.isPdf(local.path) && id != null) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PdfReaderScreen(
              title: opened.title,
              file: local,
              lastPage: opened.lastPage,
              pageCount: opened.pageCount,
              savePosition: (page, count) =>
                  s.books.saveReadingPosition(id, page: page, pageCount: count),
            ),
          ),
        );
        s.revision.bump();
        return;
      }
      await openInReader(
        context,
        local.path,
        title: opened.title,
        askPartial: false,
      );
    },
  );
}
