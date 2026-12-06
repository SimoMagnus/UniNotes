// Icone dei programmi in «Apri con»: solo PNG piccoli (revisione di
// sicurezza del 05/12/2026: il logo di un'app dello Store arriva com'è nel
// pacchetto e uno con misure enormi esaurirebbe la memoria alla decodifica).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/services/external_launcher.dart';

/// Intestazione PNG con IHDR di [w]×[h] (il resto non serve al controllo).
Uint8List _png(int w, int h, {int extra = 0}) {
  final b = BytesBuilder()
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(const [0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]);
  final d = ByteData(8)
    ..setUint32(0, w)
    ..setUint32(4, h);
  b
    ..add(d.buffer.asUint8List())
    ..add(List.filled(5 + extra, 0));
  return b.toBytes();
}

void main() {
  test('icone ammesse e scartate', () {
    expect(ExternalLauncher.isSafeIconPng(_png(64, 64)), isTrue);
    expect(ExternalLauncher.isSafeIconPng(_png(1024, 1024)), isTrue);
    expect(ExternalLauncher.isSafeIconPng(_png(1025, 16)), isFalse);
    expect(ExternalLauncher.isSafeIconPng(_png(16, 40000)), isFalse);
    expect(ExternalLauncher.isSafeIconPng(_png(0, 16)), isFalse);
    expect(
      ExternalLauncher.isSafeIconPng(_png(64, 64, extra: 600 * 1024)),
      isFalse,
    );
    expect(ExternalLauncher.isSafeIconPng(Uint8List(10)), isFalse);
    final notPng = _png(64, 64)..[1] = 0x00;
    expect(ExternalLauncher.isSafeIconPng(notPng), isFalse);
  });
}
