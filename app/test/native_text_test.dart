import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/i18n/lang.dart';
import 'package:university_notes/core/i18n/native_text.dart';

void main() {
  tearDown(() => AppLang.current.value = AppLanguage.it);

  test('italiano: i messaggi nativi restano come sono', () {
    expect(nativeText('Calendario non trovato.'), 'Calendario non trovato.');
    expect(
      nativeText('Il riconoscimento vocale si è fermato (errore 7).'),
      'Il riconoscimento vocale si è fermato (errore 7).',
    );
  });

  test('inglese: tradotti, anche con i valori variabili', () {
    AppLang.current.value = AppLanguage.en;
    expect(nativeText('Calendario non trovato.'), 'Calendar not found.');
    expect(
      nativeText('Il calendario è di sola lettura.'),
      'The calendar is read-only.',
    );
    expect(
      nativeText('Il riconoscimento vocale si è fermato (errore 7).'),
      'Speech recognition stopped (error 7).',
    );
    expect(
      nativeText('Il riconoscimento vocale non supporta la lingua it-IT.'),
      'Speech recognition does not support the language it-IT.',
    );
    // già tradotto dal sistema o sconosciuto: invariato
    expect(
      nativeText('Siri and Dictation are disabled'),
      'Siri and Dictation are disabled',
    );
    expect(nativeText('dictation'), 'dictation');
  });
}
