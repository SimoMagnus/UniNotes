// Prova del canale «apri_con» → handlerIcons nell'app Windows vera (thread a
// parte, PostMessage, risposta sul thread della finestra). Non è una prova
// della suite e non entra nell'app: punto d'ingresso a parte.
//
// Uso (da D:\University_Notes\app):
//   flutter build windows --profile -t test/bench/icone_canale.dart
//   build\windows\x64\runner\Profile\uninotes.exe
// Scrive l'esito in %TEMP%\uninotes_icone_canale.txt ed esce.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:university_notes/core/services/external_launcher.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final out = File(
    p.join(Directory.systemTemp.path, 'uninotes_icone_canale.txt'),
  );
  final lines = <String>[];
  try {
    final dir = Directory.systemTemp.createTempSync('icone_canale_');
    for (final ext in ['pdf', 'odt', 'txt']) {
      final f = File(p.join(dir.path, 'prova.$ext'))..writeAsStringSync('x');
      final sw = Stopwatch()..start();
      final handlers = await ExternalLauncher.listHandlers(f.path) ?? const [];
      final icons = await ExternalLauncher.handlerIcons(f.path);
      final again = await ExternalLauncher.handlerIcons(f.path);
      sw.stop();
      final known = {for (final h in handlers) h.id};
      final unknown = icons.keys.where((k) => !known.contains(k)).length;
      lines.add(
        '.$ext programmi ${handlers.length} icone ${icons.length} '
        '(seconda richiesta ${again.length}) id sconosciuti $unknown '
        '${sw.elapsedMilliseconds} ms',
      );
    }
    dir.deleteSync(recursive: true);
  } catch (e) {
    lines.add('ERRORE $e');
  }
  out.writeAsStringSync('${lines.join('\n')}\n');
  exit(0);
}
