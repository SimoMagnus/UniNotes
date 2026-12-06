import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Pagine del sito che contano le visite (06/12/2026): tutte quelle pubbliche
/// tranne informativa sulla privacy e termini. Restano fuori anche le pagine
/// tecniche: selettore di Google Drive (usato dall'app), file di verifica di
/// Google, pagina di prova per iPhone (solo per i dispositivi dello
/// sviluppatore) e link per le bio, che portano alla pagina dei link e la
/// contano lì con ?s=<sigla>.
void main() {
  final sito = Directory('../sito');
  String rel(File f) =>
      p.relative(f.path, from: sito.path).replaceAll(r'\', '/');
  bool conta(String s) => s.contains('goatcounter.com/count');

  const contano = {
    'index.html',
    'link/index.html',
    'sostieni.html',
    'database.html',
    'amministratori.html',
    'faq.html',
  };
  const nonContano = {
    'privacy.html',
    'termini.html',
    'drive-picker.html',
    'ios-prova/index.html',
  };

  test('contano le pagine pubbliche, non privacy e termini', () {
    final pagine = {
      for (final f
          in sito
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.html')))
        rel(f): f.readAsStringSync(),
    };
    for (final n in contano) {
      expect(pagine[n], isNotNull, reason: n);
      expect(conta(pagine[n]!), isTrue, reason: '$n deve contare le visite');
    }
    for (final n in nonContano) {
      expect(pagine[n], isNotNull, reason: n);
      expect(conta(pagine[n]!), isFalse, reason: '$n non deve contare');
    }
    // ogni link corto conta il clic verso la sua destinazione
    final corti = pagine.keys.where((k) => k.startsWith('go/')).toList();
    expect(corti, isNotEmpty);
    for (final k in corti) {
      expect(conta(pagine[k]!), isTrue, reason: k);
    }
    // nessuna pagina nuova resta fuori senza deciderlo: ogni altra pagina è
    // un link per le bio (reindirizzamento) o il file di verifica di Google
    for (final k in pagine.keys) {
      if (contano.contains(k) ||
          nonContano.contains(k) ||
          k.startsWith('go/') ||
          RegExp(r'^google[0-9a-f]+\.html$').hasMatch(k)) {
        continue;
      }
      expect(
        pagine[k],
        contains('http-equiv="refresh"'),
        reason: '$k: pagina nuova, va messa tra quelle che contano o no',
      );
    }
    // l'interruttore per spegnere il conteggio sul proprio browser resta
    // anche nelle pagine che non contano
    expect(pagine['privacy.html'], contains('#toggle-conteggio'));
  });
}
