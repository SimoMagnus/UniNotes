import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Pagina con i comandi fissi (Pausa, Riprendi, Termina, Salva…): il
/// contenuto scorre, i comandi restano sempre visibili senza scorrere, su un
/// telefono da 360×640, in orizzontale e con i caratteri grandi.
///
/// - In verticale i comandi stanno in fondo, sopra il margine del sistema.
/// - Su uno schermo basso e largo (telefono in orizzontale) stanno in una
///   colonna a destra, centrati in altezza.
///
/// I caratteri dei comandi crescono fino a ×1,3 (come le etichette della
/// barra in basso): al 200% tre pulsanti occuperebbero metà dello schermo.
/// Di lato, se la colonna non ci sta in altezza, si rimpicciolisce tutta
/// ([SideDock]): i comandi non scorrono mai fuori dallo schermo.
class DockedControls extends StatelessWidget {
  const DockedControls({
    super.key,
    required this.content,
    required this.controls,
    this.sideWidth = 300,
  });

  /// Contenuto che scorre (riceve se i comandi sono di lato).
  final Widget Function(BuildContext context, bool side) content;

  /// Comandi (riceve se sono di lato).
  final Widget Function(BuildContext context, bool side) controls;

  /// Larghezza massima della colonna dei comandi di lato.
  final double sideWidth;

  /// Ingrandimento massimo dei caratteri nei comandi.
  static const double maxControlsScale = 1.3;

  /// Schermo basso e largo: comandi di lato.
  static bool sideFor(BoxConstraints c) =>
      c.maxHeight.isFinite && c.maxHeight < 480 && c.maxWidth >= 560;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final side = sideFor(c);
        final dock = MediaQuery.withClampedTextScaling(
          maxScaleFactor: maxControlsScale,
          child: Builder(builder: (context) => controls(context, side)),
        );
        if (side) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: content(context, true)),
              SizedBox(
                width: math.min(sideWidth, c.maxWidth * 0.45),
                child: SafeArea(
                  left: false,
                  top: false,
                  child: SideDock(child: dock),
                ),
              ),
            ],
          );
        }
        return Column(
          children: [
            Expanded(child: content(context, false)),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: dock,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Pagina intera con i comandi fissi: come [DockedControls], ma in
/// verticale i comandi stanno nello spazio in basso dello [Scaffold]
/// (`bottomNavigationBar`), così i messaggi in basso (SnackBar) compaiono
/// sopra i comandi invece di coprirli.
class DockedScaffold extends StatelessWidget {
  const DockedScaffold({
    super.key,
    required this.appBar,
    required this.content,
    required this.controls,
    this.sideWidth = 300,
  });

  final PreferredSizeWidget appBar;
  final Widget Function(BuildContext context, bool side) content;
  final Widget Function(BuildContext context, bool side) controls;
  final double sideWidth;

  /// Finestra bassa e larga (telefono in orizzontale): comandi di lato.
  static bool sideFor(BoxConstraints c) =>
      c.maxHeight.isFinite && c.maxHeight < 560 && c.maxWidth >= 560;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final side = sideFor(c);
        final dock = MediaQuery.withClampedTextScaling(
          maxScaleFactor: DockedControls.maxControlsScale,
          child: Builder(builder: (context) => controls(context, side)),
        );
        if (side) {
          return Scaffold(
            appBar: appBar,
            body: SafeArea(
              top: false,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: content(context, true)),
                  SizedBox(
                    width: math.min(sideWidth, c.maxWidth * 0.45),
                    child: SideDock(child: dock),
                  ),
                ],
              ),
            ),
          );
        }
        return Scaffold(
          appBar: appBar,
          body: content(context, false),
          bottomNavigationBar: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: dock,
            ),
          ),
        );
      },
    );
  }
}

/// Colonna dei comandi di lato, centrata in altezza: se è più alta dello
/// spazio (telefono basso girato, caratteri grandi) si rimpicciolisce tutta
/// insieme invece di scorrere, così tempo e comandi restano interi.
class SideDock extends StatelessWidget {
  const SideDock({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
      child: LayoutBuilder(
        builder: (context, c) => Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(width: c.maxWidth, child: child),
          ),
        ),
      ),
    );
  }
}
