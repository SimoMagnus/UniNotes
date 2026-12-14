// Controlla che i documenti dimostrativi del pacchetto «popolamento» si aprano
// nel lettore dell'app (stesso caricatore del lettore interno).
// Salta se manca UNINOTES_DEMO_FILES (cartella file/ del pacchetto):
//   $env:UNINOTES_DEMO_FILES='D:\...\UniNotes_popolamento\file'
//   & D:\tools\flutter\bin\flutter.bat test --no-pub test/screenshot/demo_file_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:university_notes/features/reader/reader_loader.dart';

final _dir = Platform.environment['UNINOTES_DEMO_FILES'] ?? '';

void main() {
  final attese = <String, String>{
    'dispense/Basi_di_dati_dispensa.pdf': '',
    'slide/Architettura_RISC-V_slide.pdf': '',
    'slide/Architettura_RISC-V_slide.pptx': 'Formato R',
    'documenti/Calcolo_probabilita_esercizi.docx': 'Bayes',
    'documenti/Piano_di_studi_voti.xlsx': 'Algoritmi e strutture dati',
    'libri/Appunti_di_algoritmi.epub': 'Alberi AVL',
    'appunti/Normalizzazione.md': 'BCNF',
    'appunti/Bayes_e_probabilita_condizionata.md': 'Bayes',
    'appunti/Formati_RISC-V.md': 'salti condizionati',
    'immagini/Schema_ER_esempio.png': '',
    'immagini/Lavagna_Bayes.png': '',
    'molti_pdf/analisi_lezione_07.pdf': '',
  };
  for (final e in attese.entries) {
    test(
      'si apre: ${e.key}',
      () async {
        final path = p.join(_dir, e.key);
        expect(File(path).existsSync(), isTrue, reason: path);
        final (formato, contenuto) = await loadReaderContent(path);
        expect(formato.extension, p.extension(path));
        switch (p.extension(path)) {
          case '.pdf':
            expect(contenuto, isA<PdfContent>());
            expect((contenuto as PdfContent).notice, isNull);
          case '.png':
            expect(contenuto, isA<ImageContent>());
          default:
            expect(contenuto, isA<DocContent>());
            final testo = (contenuto as DocContent).doc.plainText;
            expect(testo, contains(e.value), reason: e.key);
        }
      },
      skip: _dir.isEmpty,
    );
  }
}
