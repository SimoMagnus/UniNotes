import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/widgets/glass.dart';

/// C-8 (19/12/2026): il pulsante flottante («Nuova prova», «Aggiungi
/// libro», «Registra lezione») copriva righe e bollini. Scorrendo verso il
/// basso resta solo l'icona, con il nome per il lettore di schermo; risalendo
/// o in cima torna intero.
void main() {
  bool extended(WidgetTester t) => t
      .widget<FloatingActionButton>(find.byType(FloatingActionButton))
      .isExtended;

  testWidgets('pulsante flottante: solo icona scorrendo giù, intero su', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          floatingActionButton: GlowFab(
            onPressed: () {},
            icon: const Icon(Icons.add),
            label: const Text('Nuova prova'),
          ),
          body: ListView(
            children: [
              for (var i = 0; i < 60; i++) ListTile(title: Text('Riga $i')),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(extended(t), isTrue, reason: 'in cima: intero');
    expect(find.text('Nuova prova'), findsOneWidget);

    // giù: solo icona, il nome resta come suggerimento
    await t.drag(find.byType(ListView), const Offset(0, -400));
    await t.pumpAndSettle();
    expect(extended(t), isFalse, reason: 'scorrendo giù: solo icona');
    expect(find.text('Nuova prova'), findsNothing);
    expect(find.byTooltip('Nuova prova'), findsOneWidget);

    // su: di nuovo intero
    await t.drag(find.byType(ListView), const Offset(0, 120));
    await t.pumpAndSettle();
    expect(extended(t), isTrue, reason: 'risalendo: intero');

    // in cima: intero
    await t.drag(find.byType(ListView), const Offset(0, -200));
    await t.pumpAndSettle();
    await t.drag(find.byType(ListView), const Offset(0, 2000));
    await t.pumpAndSettle();
    expect(extended(t), isTrue, reason: 'in cima: intero');
    expect(t.takeException(), isNull);
  });
}
