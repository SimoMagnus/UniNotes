import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/constants/enums.dart';
import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../core/services/book_library.dart';
import '../../core/services/external_launcher.dart';
import '../../models/book.dart';
import '../../widgets/common.dart';
import '../books/pdf_reader_screen.dart';
import '../reader/open_choice_card.dart';
import '../reader/reader_screen.dart';
import '../notes/safe_files.dart';

/// Il materiale ha un file (nell'app o in un percorso locale).
bool materialHasFile(StudyMaterial m) =>
    (m.storedFile ?? '').isNotEmpty || (m.localPath ?? '').trim().isNotEmpty;

/// Apre un materiale con il programma scelto o, se non c'è una scelta, dopo
/// aver chiesto con la scheda ([openFileChoosing]; [change] la mostra
/// comunque, «Cambia programma»). Nel lettore interno: PDF all'ultima pagina
/// letta (salvata nel catalogo), gli altri formati con la posizione del
/// lettore. Un file con solo percorso esterno viene prima copiato nell'app.
Future<void> openMaterial(
  BuildContext context,
  StudyMaterial material, {
  bool change = false,
}) async {
  final s = context.read<AppServices>();
  var m = material;
  var file = await s.materialsLibrary.fileNamed(m.storedFile);
  final path = m.localPath?.trim();
  if (file == null && path != null && path.isNotEmpty) {
    if (await fileExistsQuick(path)) {
      try {
        final name = await s.materialsLibrary.store(path);
        m = m.withFile(storedFile: () => name);
        await s.books.updateMaterial(m);
        s.revision.bump();
        file = await s.materialsLibrary.fileNamed(name);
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
      tr(
        'Il file di "${m.title}" non è disponibile su questo dispositivo.',
        'The file for "${m.title}" is not available on this device.',
      ),
    );
    return;
  }
  final local = file;
  final opened = m;
  await openFileChoosing(
    context,
    local.path,
    title: m.title,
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
              savePosition: (page, count) => s.books.saveMaterialPosition(
                id,
                page: page,
                pageCount: count,
              ),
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

/// Sceglie uno o più file e li aggiunge al materiale del corso, copiandoli
/// dentro l'app.
Future<void> addMaterialFiles(BuildContext context, int courseId) async {
  final s = context.read<AppServices>();
  final List<PlatformFile> files;
  try {
    files = await FilePicker.pickFiles(
      dialogTitle: tr('Aggiungi materiale', 'Add material'),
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
  var added = 0;
  for (final f in files) {
    final path = f.path;
    if (path == null) continue;
    try {
      final name = await s.materialsLibrary.store(path);
      await s.books.insertMaterial(
        StudyMaterial(
          courseId: courseId,
          title: p.basenameWithoutExtension(f.name),
          kind: MaterialKind.other,
          storedFile: name,
          source: 'aggiunto dall\'utente',
        ),
      );
      added++;
    } catch (e) {
      if (context.mounted) showSnack(context, '${f.name}: $e');
    }
  }
  s.revision.bump();
  if (context.mounted && added > 0) {
    showSnack(
      context,
      added == 1
          ? tr('Materiale aggiunto', 'Material added')
          : tr('$added materiali aggiunti', '$added materials added'),
    );
  }
}
