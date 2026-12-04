// Ombra delle card di vetro disegnata da un'immagine «a nove parti»
// (OutsetShadowPainter): deve restare uguale a quella disegnata direttamente
// (sfocatura sotto un ritaglio a cornice), in tutte e due i temi, per card
// grandi (lati allungati) e piccole (immagine della misura esatta).
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/theme/app_tokens.dart';
import 'package:university_notes/widgets/glass.dart';

Future<Uint8List> _pixels(void Function(Canvas c) paint, int w, int h) async {
  final rec = ui.PictureRecorder();
  paint(Canvas(rec));
  final pic = rec.endRecording();
  final img = await pic.toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  pic.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  for (final dark in [true, false]) {
    final shadows = (dark ? AppTokens.dark : AppTokens.light).cardShadows;
    for (final (size, dpr) in [
      (const Size(520, 260), 1.0),
      (const Size(520, 260), 1.25),
      (const Size(300, 90), 1.5),
      (const Size(140, 60), 1.0),
    ]) {
      testWidgets('${dark ? 'scuro' : 'chiaro'} ${size.width.toInt()}×'
          '${size.height.toInt()} a $dpr: uguale all\'ombra diretta', (
        t,
      ) async {
        await t.runAsync(() async {
          final radius = BorderRadius.circular(AppScale.radiusCard);
          const margin = 80.0;
          final w = ((size.width + 2 * margin) * dpr).ceil();
          final h = ((size.height + 2 * margin) * dpr).ceil();
          final direct = await _pixels(
            (c) {
              c.scale(dpr);
              paintOutsetShadows(
                c,
                const Offset(margin, margin) & size,
                shadows,
                radius,
              );
            },
            w,
            h,
          );
          final nine = await _pixels(
            (c) {
              c.scale(dpr);
              c.translate(margin, margin);
              OutsetShadowPainter(
                shadows,
                radius,
                pixelRatio: dpr,
              ).paint(c, size);
            },
            w,
            h,
          );
          var worst = 0;
          var sum = 0;
          var visible = 0;
          for (var i = 0; i < direct.length; i++) {
            final d = (direct[i] - nine[i]).abs();
            sum += d;
            if (d > worst) worst = d;
            if (d > 4) visible++;
          }
          // differenze solo di ricampionamento: qualche livello su 255 sui
          // pixel a cavallo del bordo della card (lì l'immagine e la card
          // possono cadere a frazioni di pixel diverse; sopra c'è il bordo
          // della card), in media niente
          expect(worst, lessThanOrEqualTo(24));
          expect(visible / (direct.length / 4), lessThan(0.01));
          expect(sum / direct.length, lessThan(0.2));
        });
      });
    }
  }
}
