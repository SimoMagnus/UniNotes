import 'package:flutter/material.dart';

/// Ingrandimento massimo dei caratteri delle schede in alto (come le
/// etichette della barra in basso): con tre schede a 360 dp è il modo di
/// averle tutte sullo schermo con le parole intere.
const double kTabsMaxTextScale = 1.3;

/// Barra delle schede con i caratteri fino a ×1,3 e le scritte che si
/// rimpiccioliscono invece di andare a capo ([FitTabLabel]): le tre schede
/// restano sempre visibili (prima, con i caratteri grandi, la barra
/// scorreva e «Medie» o «Statistiche» finivano fuori schermo).
class FitTabBar extends StatelessWidget implements PreferredSizeWidget {
  const FitTabBar({super.key, required this.tabBar});
  final TabBar tabBar;

  @override
  Size get preferredSize => tabBar.preferredSize;

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: kTabsMaxTextScale,
    child: tabBar,
  );
}

/// Scritta di una scheda: una riga, intera, rimpicciolita se non ci sta.
class FitTabLabel extends StatelessWidget {
  const FitTabLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Text(text, maxLines: 1, softWrap: false),
  );
}
