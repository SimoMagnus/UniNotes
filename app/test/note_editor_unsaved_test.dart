// Editor delle note: chiudendo con testo non salvato si chiede prima
// (05/12/2026: con la X o Indietro il testo si perdeva senza avviso).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/features/notes/note_viewer_screen.dart';
import 'package:university_notes/models/course.dart';

void main() {
  Future<AppServices> pump(WidgetTester t) async {
    final db = (await t.runAsync(AppDatabase.openInMemory))!;
    addTearDown(() => t.runAsync(db.close));
    final s = AppServices(db);
    await t.pumpWidget(
      Provider<AppServices>.value(
        value: s,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Builder(
            builder: (c) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(c).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const NoteEditorScreen(
                        course: Course(id: 1, name: 'Analisi I'),
                      ),
                    ),
                  ),
                  child: const Text('apri'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('apri'));
    await t.pumpAndSettle();
    expect(find.byType(NoteEditorScreen), findsOneWidget);
    return s;
  }

  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
  }

  testWidgets('senza modifiche si chiude subito', (t) async {
    await pump(t);
    await back(t);
    expect(find.byType(NoteEditorScreen), findsNothing);
    expect(find.text('Uscire senza salvare?'), findsNothing);
  });

  testWidgets('con testo non salvato chiede: Annulla resta, Conferma esce', (
    t,
  ) async {
    await pump(t);
    await t.enterText(find.byType(TextField).last, 'appunti importanti');
    await t.pump();
    await back(t);
    expect(find.text('Uscire senza salvare?'), findsOneWidget);
    await t.tap(find.text('Annulla'));
    await t.pumpAndSettle();
    expect(find.byType(NoteEditorScreen), findsOneWidget);
    expect(find.text('appunti importanti'), findsOneWidget);

    await back(t);
    await t.tap(find.text('Conferma'));
    await t.pumpAndSettle();
    expect(find.byType(NoteEditorScreen), findsNothing);
    expect(t.takeException(), isNull);
  });
}
