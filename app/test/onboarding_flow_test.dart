import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:university_notes/core/catalog/catalog_service.dart';
import 'package:university_notes/core/database/app_database.dart';
import 'package:university_notes/core/reminders/notification_prefs.dart';
import 'package:university_notes/core/reminders/reminders_service.dart';
import 'package:university_notes/core/services/app_services.dart';
import 'package:university_notes/core/theme/app_theme.dart';
import 'package:university_notes/core/theme/display_prefs.dart';
import 'package:university_notes/features/exams/exam_form.dart'
    show kCalendarOfferedKey;
import 'package:university_notes/features/links/ai_assistants.dart';
import 'package:university_notes/features/links/link_settings.dart';
import 'package:university_notes/features/notes/recorder/lecture_language.dart'
    show kLectureLanguageKey;
import 'package:university_notes/features/onboarding/onboarding_flow.dart';
import 'package:university_notes/features/settings/sections/appearance_section.dart';
import 'package:university_notes/repositories/settings_repository.dart';

import 'support/catalog_fixtures.dart';
import 'support/fake_reminders.dart';

const _phone = Size(400, 800);
const _desktop = Size(1400, 900);

/// [remote]: database online (mappa modificabile dal test); di default
/// i corsi di PoliTO se [online], niente rete altrimenti.
Future<AppServices> _services({
  bool online = true,
  Map<String, String>? remote,
  List<Uri>? requests,
  Future<void>? Function(String relative)? attesa,
}) async {
  final db = await AppDatabase.openInMemory();
  // telefono Android finto: notifiche e calendario del dispositivo in memoria
  return AppServices(
    db,
    reminders: (s) => RemindersService(
      s,
      platform: FakeNotificationPlatform(),
      calendarBackend: FakeCalendarBackend(),
      widgets: FakeHomeWidgets(),
      platformName: 'android',
      isRecording: () => false,
      focusQuietUntil: () => null,
    ),
    catalog: fakeCatalog(
      SettingsRepository(db),
      requests: requests,
      attesa: attesa,
      remote:
          remote ??
          (online
              ? {'corsi/polito.json': jsonEncode(corsiPolitoFixture())}
              : const {}),
    ),
  );
}

Future<void> _settle(WidgetTester tester, [int rounds = 6]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();
  }
}

/// Come [_settle] finché compare [f] (download e import fanno molti accessi
/// al disco: il numero di giri necessari varia).
Future<void> _settleUntil(WidgetTester tester, Finder f) async {
  for (var i = 0; i < 150 && f.evaluate().isEmpty; i++) {
    await _settle(tester, 1);
  }
  await _settle(tester, 2);
}

Future<(AppServices, List<bool>)> _start(
  WidgetTester tester,
  Size size, {
  bool online = true,
  Map<String, String>? remote,
  bool changing = false,
  bool skipAppearance = true,
  List<Uri>? requests,
  Future<void>? Function(String relative)? attesa,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final s = (await tester.runAsync(
    () => _services(
      online: online,
      remote: remote,
      requests: requests,
      attesa: attesa,
    ),
  ))!;
  addTearDown(() => tester.runAsync(s.database.close));
  final finished = <bool>[];
  await tester.pumpWidget(
    Provider.value(
      value: s,
      child: MaterialApp(
        home: OnboardingFlow(
          canCancel: changing,
          onFinished: () => finished.add(true),
        ),
      ),
    ),
  );
  await _settle(tester);
  // primo passo del primo avvio: tema, contrasto e grandezza del testo
  if (!changing && skipAppearance) {
    await _tap(tester, find.byKey(const Key('onboarding-appearance-next')));
  }
  return (s, finished);
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  // con tutta la suite in parallelo il passo può non essere ancora pronto: si
  // aspetta che compaia una lista o il pulsante, al massimo qualche decina di
  // secondi, poi qualche giro ancora prima di decidere di scorrere
  for (
    var i = 0;
    i < 300 &&
        f.evaluate().isEmpty &&
        find.byType(Scrollable).evaluate().isEmpty;
    i++
  ) {
    await _settle(tester, 1);
  }
  for (var i = 0; i < 10 && f.evaluate().isEmpty; i++) {
    await _settle(tester, 1);
  }
  // passi lunghi su telefono: si scorre fino al pulsante
  if (f.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      f,
      200,
      scrollable: find.byType(Scrollable).last,
    );
  }
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await tester.pump();
  await _settle(tester, 2);
}

/// Statale → Piemonte → PoliTO → triennale → Ingegneria Informatica →
/// 1° anno: il riepilogo (il passo del percorso, se il corso ne ha uno
/// solo, si salta da solo dopo aver letto il file del corso).
Future<void> _toSummary(WidgetTester tester) async {
  await _toYear(tester);
  await _tap(tester, find.text('1° anno'));
  await _settleUntil(tester, find.text('Tutto giusto?'));
  expect(find.text('Tutto giusto?'), findsOneWidget);
}

/// Fino alla scelta dell'anno.
Future<void> _toYear(WidgetTester tester) async {
  await _tap(tester, find.text('Statale'));
  await _tap(tester, find.text('Piemonte'));
  await _tap(tester, find.text('Politecnico di Torino'));
  await _tap(tester, find.text('Laurea (triennale)'));
  await _tap(tester, find.text('Ingegneria Informatica'));
}

Future<void> _fullFlow(WidgetTester tester, Size size) async {
  final (s, finished) = await _start(tester, size, skipAppearance: false);
  // 1. aspetto, prima della ricerca dell'ateneo
  expect(find.text('Come preferisci leggere?'), findsOneWidget);
  // aspetto, 7 passi del percorso, AI, avvisi, calendario, esclusioni
  expect(find.text('Passo 1 di 13'), findsOneWidget);
  await _tap(tester, find.text('Alto contrasto'));
  expect(s.display.value.highContrast, isTrue);
  expect(
    await tester.runAsync(() => s.settings.get('display_contrast')),
    'alto',
  );
  await _tap(tester, find.byKey(const Key('onboarding-appearance-next')));

  expect(find.text('Che università frequenti?'), findsOneWidget);
  expect(find.text('Passo 2 di 13'), findsOneWidget);

  await _tap(tester, find.text('Statale'));
  expect(find.text('In quale regione?'), findsOneWidget);
  // Solo le regioni con atenei statali.
  expect(find.text('Piemonte'), findsOneWidget);
  expect(find.text('Lazio'), findsNothing);

  await _tap(tester, find.text('Piemonte'));
  expect(find.text('Qual è la tua università?'), findsOneWidget);
  expect(find.text('Torino'), findsOneWidget);

  await _tap(tester, find.text('Politecnico di Torino'));
  expect(find.text('Che tipo di corso frequenti?'), findsOneWidget);
  expect(find.text('Laurea (triennale)'), findsOneWidget);
  expect(find.text('Laurea magistrale'), findsOneWidget);
  expect(find.text('Laurea magistrale a ciclo unico'), findsNothing);
  expect(find.text('Altro'), findsOneWidget);

  await _tap(tester, find.text('Laurea (triennale)'));
  expect(find.text('Qual è il tuo corso di laurea?'), findsOneWidget);
  expect(find.text('Classe L-8 · Torino · italiano · 3 anni'), findsOneWidget);

  await _tap(tester, find.text('Ingegneria Informatica'));
  expect(find.text('Che anno frequenti?'), findsOneWidget);
  expect(find.text('3° anno'), findsOneWidget);
  expect(find.text('Fuori corso'), findsOneWidget);

  await _tap(tester, find.text('2° anno'));
  // un solo percorso: il passo del percorso si salta da solo
  await _settleUntil(tester, find.text('Tutto giusto?'));
  expect(find.text('Tutto giusto?'), findsOneWidget);
  expect(find.text('Passo 8 di 13'), findsOneWidget);
  // niente più casella del calendario (.ics) nel riepilogo
  expect(find.byKey(const Key('onboarding-calendar')), findsNothing);

  await _tap(tester, find.byKey(const Key('onboarding-confirm')));
  await _settleUntil(tester, find.byKey(const Key('onboarding-next')));
  expect(find.text('Importati 4 insegnamenti e 2 libri.'), findsOneWidget);
  expect(s.profile.value, isNull, reason: 'ancora nel riepilogo');

  // 9. AI di riferimento: la scelta va in Collegamenti
  await _tap(tester, find.byKey(const Key('onboarding-next')));
  expect(find.text('Con quale AI studi?'), findsOneWidget);
  expect(find.text('Passo 9 di 13'), findsOneWidget);
  await _tap(tester, find.text('Claude'));
  expect(
    await tester.runAsync(() => s.settings.referenceAi()),
    ReferenceAi.claude,
  );

  // 10. lingua delle lezioni: due opzioni, la scelta va nelle impostazioni
  expect(find.text('In che lingua sono le tue lezioni?'), findsOneWidget);
  expect(find.text('Passo 10 di 13'), findsOneWidget);
  expect(find.byType(FilledButton), findsNothing);
  expect(find.byType(TextButton), findsNothing);
  await _tap(tester, find.text('Inglese'));
  expect(
    await tester.runAsync(() => s.settings.get(kLectureLanguageKey)),
    'en',
  );

  // 11. avvisi: spiegazione, poi il permesso del sistema
  expect(find.text('Vuoi gli avvisi?'), findsOneWidget);
  expect(find.byType(FilledButton), findsOneWidget);
  await _tap(tester, find.byKey(const Key('onboarding-notifications-on')));
  await _settleUntil(tester, find.text('Vuoi le prove nel calendario?'));
  expect(
    await tester.runAsync(() => s.settings.get(NotificationKeys.consent)),
    '1',
  );

  // 12. calendario del telefono: proposto qui, non al primo esame
  await _tap(tester, find.byKey(const Key('onboarding-calendar-on')));
  await _settleUntil(tester, find.text('Vuoi nascondere qualcosa?'));
  expect(await tester.runAsync(() => s.settings.get(kCalendarOfferedKey)), '1');
  expect(await tester.runAsync(s.reminders.calendar.enabled), isTrue);

  // 13. gruppi da nascondere
  expect(find.text('Passo 13 di 13'), findsOneWidget);
  await _tap(tester, find.byKey(const Key('onboarding-exclude-ofa')));
  await _tap(tester, find.byKey(const Key('onboarding-done')));
  await _settle(tester, 20);
  expect(finished, [true]);
  expect(
    await tester.runAsync(s.settings.exclusionPatterns),
    containsAll(kExclusionPresets.first.patterns),
  );
  expect(s.profile.value?.degreeName, 'Ingegneria Informatica');
  expect(s.selectedYear.value, 2);
  expect(tester.takeException(), isNull);
}

/// Onboarding dentro un'app costruita come UniversityNotesApp (main.dart):
/// tema chiaro/scuro con l'alto contrasto da [AppServices.display], modo da
/// [AppServices.themeMode] e caratteri sistema × scelta nell'app.
Future<void> _pumpThemed(WidgetTester tester, AppServices s, Widget home) =>
    tester.pumpWidget(
      Provider.value(
        value: s,
        child: ListenableBuilder(
          listenable: Listenable.merge([s.themeMode, s.display]),
          builder: (context, _) {
            final hc = s.display.value.highContrast;
            return MaterialApp(
              theme: AppTheme.light(highContrast: hc),
              darkTheme: AppTheme.dark(highContrast: hc),
              themeMode: s.themeMode.value,
              builder: (context, child) {
                final media = MediaQuery.of(context);
                return MediaQuery(
                  data: media.copyWith(
                    textScaler: AppTextScaler(
                      media.textScaler,
                      s.display.value.textFactor,
                    ),
                  ),
                  child: child ?? const SizedBox(),
                );
              },
              home: home,
            );
          },
        ),
      ),
    );

Future<AppServices> _themedOnboarding(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final s = (await tester.runAsync(() => _services(online: false)))!;
  addTearDown(() => tester.runAsync(s.database.close));
  return s;
}

/// Modo scelto nel selettore del tema [within].
Set<ThemeMode> _themeSelected(WidgetTester tester, Finder within) => tester
    .widget<SegmentedButton<ThemeMode>>(
      find.descendant(
        of: within,
        matching: find.byType(SegmentedButton<ThemeMode>),
      ),
    )
    .selected;

const _corso = 'polito-l8-ingegneria-informatica';
const _relCorso = 'per_corso/polito/$_corso.json';

void main() {
  testWidgets('percorso completo su telefono', (tester) async {
    await _fullFlow(tester, _phone);
  });

  testWidgets('percorso completo su desktop', (tester) async {
    await _fullFlow(tester, _desktop);
  });

  testWidgets('telematica: salta la regione', (tester) async {
    await _start(tester, _phone);
    await _tap(tester, find.text('Telematica'));
    expect(find.text('In quale regione?'), findsNothing);
    expect(find.text('Qual è la tua università?'), findsOneWidget);
    await _tap(tester, find.text('Università telematica “Pegaso”'));
    await _tap(tester, find.text('Laurea (triennale)'));
    await _tap(tester, find.text('Economia aziendale'));
    expect(find.text('Che anno frequenti?'), findsOneWidget);
    // Indietro: di nuovo i corsi, poi i tipi, poi gli atenei.
    await _tap(tester, find.byTooltip('Indietro'));
    expect(find.text('Qual è il tuo corso di laurea?'), findsOneWidget);
  });

  testWidgets('ricerca diretta: "bicocca" salta tipo, regione e ateneo', (
    tester,
  ) async {
    await _start(tester, _desktop);
    await tester.enterText(
      find.byKey(const Key('onboarding-search')),
      'bicocca',
    );
    await tester.pump();
    expect(find.text('Statale'), findsNothing);
    await _tap(tester, find.text('Università degli Studi di Milano “Bicocca”'));
    expect(find.text('Che tipo di corso frequenti?'), findsOneWidget);
    expect(find.text('Passo 5 di 13'), findsOneWidget);
    await _tap(tester, find.text('Laurea (triennale)'));
    expect(find.text('Scienze psicologiche'), findsOneWidget);
    // Indietro torna alla ricerca.
    await _tap(tester, find.byTooltip('Indietro'));
    await _tap(tester, find.byTooltip('Indietro'));
    expect(find.text('Che università frequenti?'), findsOneWidget);
  });

  testWidgets('corso non presente: inserimento a mano, fuori corso, offline', (
    tester,
  ) async {
    final (s, _) = await _start(tester, _phone, online: false);
    await tester.enterText(
      find.byKey(const Key('onboarding-search')),
      'Napoli',
    );
    await tester.pump();
    await _tap(tester, find.text('Università degli Studi “Federico II”'));
    // Nessun corso nell'indice: resta "Altro".
    expect(find.text('Laurea (triennale)'), findsNothing);
    await _tap(tester, find.text('Altro'));
    await _tap(tester, find.text('Aggiungi corso'));
    await tester.enterText(find.byKey(const Key('manual-name')), 'Fisica');
    await _tap(tester, find.text('Continua'));
    await _tap(tester, find.text('Fuori corso'));
    expect(find.text('Quale anno del piano stai completando?'), findsOneWidget);
    await _tap(tester, find.text('3° anno'));
    expect(find.text('Fuori corso · completo il 3° anno'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('onboarding-confirm')));
    await _settle(tester, 20);
    expect(find.textContaining('Corso inserito a mano'), findsOneWidget);
    final p = (await tester.runAsync(s.profiles.load))!;
    expect(p.manual, isTrue);
    expect(p.fuoriCorso, isTrue);
    expect(p.currentYear, 3);
    expect(p.universityId, 'unina');
  });

  testWidgets('senza rete e senza copia: «Serve una connessione», Riprova', (
    tester,
  ) async {
    final remote = <String, String>{}; // offline
    final (s, _) = await _start(tester, _phone, remote: remote);
    await _toYear(tester);
    // niente download finché non si sceglie l'anno
    await _settle(tester, 6);
    expect(find.byKey(const Key('catalog-offline')), findsNothing);
    await _tap(tester, find.text('1° anno'));
    // i percorsi del corso si leggono dal file del corso: l'avviso arriva
    // già qui, nel passo del percorso, con «Riprova»
    await _settleUntil(tester, find.byKey(const Key('catalog-offline')));
    expect(find.text(kServeConnessione), findsOneWidget);
    expect(
      (await tester.runAsync(() => s.catalog.datiCorso('polito', _corso)))!
          .corsi,
      isFalse,
    );
    expect(await tester.runAsync(s.profiles.load), isNull);

    // di nuovo online: Riprova scarica i dati del solo corso scelto, non ci
    // sono percorsi da scegliere e si arriva al riepilogo; il pulsante
    // importa il piano
    remote['corsi/polito.json'] = jsonEncode(corsiPolitoFixture());
    await _tap(tester, find.byKey(const Key('catalog-retry')));
    await _settleUntil(tester, find.text('Tutto giusto?'));
    expect(await tester.runAsync(s.profiles.load), isNull);
    await _tap(tester, find.byKey(const Key('onboarding-confirm')));
    await _settleUntil(tester, find.byKey(const Key('onboarding-next')));
    expect(find.byKey(const Key('catalog-offline')), findsNothing);
    expect(find.text('Importati 4 insegnamenti e 2 libri.'), findsOneWidget);
    expect(
      (await tester.runAsync(() => s.catalog.datiCorso('polito', _corso)))!
          .corsi,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('senza rete: «Conferma senza piano» salva il percorso', (
    tester,
  ) async {
    final remote = <String, String>{}; // offline
    final (s, _) = await _start(tester, _phone, remote: remote);
    await _toYear(tester);
    await _tap(tester, find.text('1° anno'));
    // nel passo del percorso: senza rete si può continuare senza scegliere
    await _settleUntil(tester, find.byKey(const Key('catalog-offline')));
    await _tap(tester, find.text('Continua senza scegliere'));
    expect(find.text('Tutto giusto?'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('onboarding-confirm')));
    await _settleUntil(tester, find.byKey(const Key('catalog-offline')));
    await _tap(tester, find.text('Conferma senza piano'));
    await _settleUntil(tester, find.byKey(const Key('onboarding-next')));
    expect(find.text('Pronto!'), findsOneWidget);
    expect(find.byKey(const Key('catalog-offline')), findsOneWidget);
    final p = (await tester.runAsync(s.profiles.load))!;
    expect(p.degreeName, 'Ingegneria Informatica');
    // online: Riprova importa il piano anche dopo la conferma
    remote['corsi/polito.json'] = jsonEncode(corsiPolitoFixture());
    await _tap(tester, find.byKey(const Key('catalog-retry')));
    await _settleUntil(
      tester,
      find.text('Importati 4 insegnamenti e 2 libri.'),
    );
    expect(find.byKey(const Key('catalog-offline')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nessun download finché non si sceglie l\'anno; il file del '
      'corso si scarica una volta sola', (tester) async {
    final requests = <Uri>[];
    final (s, _) = await _start(tester, _phone, requests: requests);
    await _toYear(tester);
    await _settle(tester, 10);
    expect(find.text('Che anno frequenti?'), findsOneWidget);
    expect(requests, isEmpty);
    expect(s.catalog.progresso.value, isNull);
    await _tap(tester, find.text('1° anno'));
    await _settleUntil(tester, find.text('Tutto giusto?'));
    // il file del corso (con i percorsi) è già sul dispositivo, ma il piano
    // non è ancora importato
    expect(find.text('Scarica il piano di studi'), findsOneWidget);
    expect(
      (await tester.runAsync(() => s.catalog.datiCorso('polito', _corso)))!
          .corsi,
      isTrue,
    );
    expect(await tester.runAsync(s.profiles.load), isNull);
    await _tap(tester, find.byKey(const Key('onboarding-confirm')));
    await _settleUntil(tester, find.byKey(const Key('onboarding-next')));
    expect(find.text('Importati 4 insegnamenti e 2 libri.'), findsOneWidget);
    expect(requests.where((u) => u.path.endsWith('/$_relCorso')), hasLength(1));
  });

  testWidgets(
    'doppio tocco e ritorno indietro durante il download: un solo download, '
    'nessun errore',
    (tester) async {
      final requests = <Uri>[];
      final gate = Completer<void>();
      await _start(
        tester,
        _phone,
        requests: requests,
        attesa: (r) => r == _relCorso ? gate.future : null,
      );
      await _toYear(tester);
      await _tap(tester, find.text('1° anno'));
      expect(find.text('Scarico i dati del tuo corso…'), findsOneWidget);
      // indietro e di nuovo all'anno mentre il download continua
      await _tap(tester, find.byTooltip('Indietro'));
      expect(find.text('Che anno frequenti?'), findsOneWidget);
      await _tap(tester, find.text('1° anno'));
      gate.complete();
      await _settleUntil(tester, find.text('Tutto giusto?'));
      await _tap(tester, find.byKey(const Key('onboarding-confirm')));
      await _settleUntil(tester, find.byKey(const Key('onboarding-next')));
      expect(find.text('Importati 4 insegnamenti e 2 libri.'), findsOneWidget);
      expect(
        requests.where((u) => u.path.endsWith('/$_relCorso')),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('file dei corsi non valido: messaggio chiaro e Riprova', (
    tester,
  ) async {
    final remote = {'corsi/polito.json': '<html>errore</html>'};
    await _start(tester, _phone, remote: remote);
    await _toYear(tester);
    await _tap(tester, find.text('1° anno'));
    await _settleUntil(tester, find.byKey(const Key('catalog-offline')));
    expect(find.textContaining('incompleto o non valido'), findsOneWidget);
    remote['corsi/polito.json'] = jsonEncode(corsiPolitoFixture());
    await _tap(tester, find.byKey(const Key('catalog-retry')));
    await _settleUntil(tester, find.text('Tutto giusto?'));
    await _tap(tester, find.byKey(const Key('onboarding-confirm')));
    await _settleUntil(tester, find.byKey(const Key('onboarding-next')));
    expect(find.text('Importati 4 insegnamenti e 2 libri.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Map<String, String> conPercorsi() {
    final corsi = corsiPolitoFixture();
    final corso = (corsi['corsi'] as List).single as Map<String, Object?>;
    final ins = corso['insegnamenti'] as List;
    (ins[1] as Map)['curriculum'] = 'Percorso A';
    (ins[2] as Map)['curriculum'] = 'Percorso A';
    (ins[3] as Map)['curriculum'] = 'Percorso B';
    return {'corsi/polito.json': jsonEncode(corsi)};
  }

  testWidgets(
    'corso con più percorsi: si sceglie prima del riepilogo, il piano si '
    'importa e si scarica una volta sola',
    (tester) async {
      final requests = <Uri>[];
      final (s, _) = await _start(
        tester,
        _phone,
        requests: requests,
        remote: conPercorsi(),
      );
      await _toYear(tester);
      expect(find.byKey(const Key('percorso')), findsNothing);
      await _tap(tester, find.text('1° anno'));
      // il passo del percorso viene prima del riepilogo
      await _settleUntil(tester, find.byKey(const Key('percorso')));
      expect(find.text('Quale percorso segui?'), findsOneWidget);
      expect(find.text('Tutto giusto?'), findsNothing);
      // solo il file del corso, niente import né profilo prima della scelta
      expect(requests.map((u) => u.path.split('/database/').last), [
        'meta.json',
        'per_corso/polito/indice.json',
        _relCorso,
      ]);
      expect(await tester.runAsync(s.profiles.load), isNull);
      await _tap(tester, find.byKey(const Key('percorso')));
      await _tap(tester, find.text('Percorso B').last);
      await _tap(tester, find.byKey(const Key('onboarding-percorso-next')));
      // riepilogo: percorso scelto, un solo pulsante per scaricare il piano
      expect(find.text('Tutto giusto?'), findsOneWidget);
      expect(find.byKey(const Key('percorso')), findsNothing);
      expect(find.text('Percorso B'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('onboarding-confirm')));
      await _settleUntil(tester, find.byKey(const Key('onboarding-next')));
      expect(find.text('Importati 2 insegnamenti e 2 libri.'), findsOneWidget);
      expect(
        (await tester.runAsync(s.profiles.load))!.curriculum,
        'Percorso B',
      );
      expect(
        requests.where((u) => u.path.endsWith('/$_relCorso')),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('percorso: indietro dal riepilogo torna alla scelta, la scelta '
      'resta e non si riscarica nulla', (tester) async {
    final requests = <Uri>[];
    final (s, _) = await _start(
      tester,
      _phone,
      requests: requests,
      remote: conPercorsi(),
    );
    await _toYear(tester);
    await _tap(tester, find.text('1° anno'));
    await _settleUntil(tester, find.byKey(const Key('percorso')));
    await _tap(tester, find.byKey(const Key('percorso')));
    await _tap(tester, find.text('Percorso B').last);
    await _tap(tester, find.byKey(const Key('onboarding-percorso-next')));
    expect(find.text('Tutto giusto?'), findsOneWidget);
    final prima = requests.length;
    await _tap(tester, find.byTooltip('Indietro'));
    expect(find.text('Quale percorso segui?'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('onboarding-percorso-next')));
    expect(find.text('Percorso B'), findsOneWidget);
    expect(requests.length, prima, reason: 'file del corso già scaricato');
    // indietro fino all'anno: senza percorsi da cambiare non si riscarica
    await _tap(tester, find.byTooltip('Indietro'));
    await _tap(tester, find.byTooltip('Indietro'));
    expect(find.text('Che anno frequenti?'), findsOneWidget);
    await _tap(tester, find.text('2° anno'));
    await _settleUntil(tester, find.byKey(const Key('percorso')));
    expect(requests.length, prima);
    expect(await tester.runAsync(s.profiles.load), isNull);
  });

  testWidgets('percorso: i corsi con un solo percorso non mostrano il passo '
      'e indietro torna all\'anno', (tester) async {
    await _start(tester, _phone);
    await _toSummary(tester);
    expect(find.text('Percorso'), findsNothing);
    await _tap(tester, find.byTooltip('Indietro'));
    expect(find.text('Che anno frequenti?'), findsOneWidget);
  });

  testWidgets('percorso: nel cambio corso si sceglie prima dell\'import', (
    tester,
  ) async {
    final (s, finished) = await _start(
      tester,
      _phone,
      changing: true,
      remote: conPercorsi(),
    );
    expect(find.text('Passo 1 di 7'), findsOneWidget);
    await _toYear(tester);
    await _tap(tester, find.text('1° anno'));
    await _settleUntil(tester, find.byKey(const Key('percorso')));
    expect(find.text('Passo 7 di 8'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('onboarding-percorso-next')));
    expect(find.text('Passo 8 di 8'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('onboarding-confirm')));
    await _settleUntil(tester, find.byKey(const Key('onboarding-done')));
    // percorso principale (il più seguito): 3 insegnamenti comuni o di A
    expect((await tester.runAsync(s.profiles.load))!.curriculum, 'Percorso A');
    await _tap(tester, find.byKey(const Key('onboarding-done')));
    await _settle(tester);
    expect(finished, [true]);
  });

  testWidgets(
    'avvisi e calendario «Non ora»: niente permessi, una volta sola',
    (tester) async {
      final (s, finished) = await _start(tester, _phone);
      await _tap(tester, find.text('Statale'));
      await _tap(tester, find.text('Piemonte'));
      await _tap(tester, find.text('Politecnico di Torino'));
      await _tap(tester, find.text('Laurea (triennale)'));
      await _tap(tester, find.text('Ingegneria Informatica'));
      await _tap(tester, find.text('1° anno'));
      await _settleUntil(tester, find.byKey(const Key('onboarding-confirm')));
      await _tap(tester, find.byKey(const Key('onboarding-confirm')));
      await _settleUntil(tester, find.byKey(const Key('onboarding-next')));
      await _tap(tester, find.byKey(const Key('onboarding-next')));
      // dopo l'import non si torna al riepilogo
      expect(find.byTooltip('Indietro'), findsNothing);
      await _tap(tester, find.byKey(const Key('onboarding-ai-skip')));
      await _tap(tester, find.text('Italiano'));
      await _tap(
        tester,
        find.byKey(const Key('onboarding-notifications-later')),
      );
      await _settleUntil(tester, find.text('Vuoi le prove nel calendario?'));
      await _tap(tester, find.byKey(const Key('onboarding-calendar-later')));
      await _settleUntil(tester, find.byKey(const Key('onboarding-done')));
      await _tap(tester, find.byKey(const Key('onboarding-done')));
      await _settle(tester, 20);
      expect(finished, [true]);
      final settings = (await tester.runAsync(s.settings.allSettings))!;
      expect(settings[NotificationKeys.asked], '1');
      expect(settings[NotificationKeys.consent], isNull);
      expect(settings[kCalendarOfferedKey], '1');
      expect(await tester.runAsync(s.reminders.calendar.enabled), isFalse);
      expect(await tester.runAsync(s.settings.exclusionPatterns), isEmpty);
      expect(settings[kLectureLanguageKey], 'it');
    },
  );

  testWidgets('cambio corso: solo i passi del percorso, poi l\'app', (
    tester,
  ) async {
    final (s, finished) = await _start(tester, _phone, changing: true);
    expect(find.text('Che università frequenti?'), findsOneWidget);
    expect(find.text('Passo 1 di 7'), findsOneWidget);
    await _tap(tester, find.text('Statale'));
    await _tap(tester, find.text('Piemonte'));
    await _tap(tester, find.text('Politecnico di Torino'));
    await _tap(tester, find.text('Laurea (triennale)'));
    await _tap(tester, find.text('Ingegneria Informatica'));
    await _tap(tester, find.text('1° anno'));
    await _settleUntil(tester, find.byKey(const Key('onboarding-confirm')));
    await _tap(tester, find.byKey(const Key('onboarding-confirm')));
    await _settleUntil(tester, find.byKey(const Key('onboarding-done')));
    expect(find.text('Vai all\'app'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('onboarding-done')));
    await _settle(tester);
    expect(finished, [true]);
    expect(find.text('Con quale AI studi?'), findsNothing);
    expect(s.profile.value?.degreeName, 'Ingegneria Informatica');
  });

  testWidgets('aspetto: il tema parte da quello attuale, si applica subito, '
      'anche con l\'alto contrasto, e Impostazioni → Aspetto lo mostra', (
    tester,
  ) async {
    final s = await _themedOnboarding(tester, _phone);
    // tema già scelto (letto all'avvio come in main.dart)
    await tester.runAsync(() => s.settings.set(SettingKeys.themeMode, 'light'));
    s.themeMode.value = parseThemeMode(
      await tester.runAsync<String?>(
        () => s.settings.get(SettingKeys.themeMode),
      ),
    );
    await _pumpThemed(
      tester,
      s,
      OnboardingFlow(canCancel: false, onFinished: () {}),
    );
    await _settle(tester);
    expect(find.text('Come preferisci leggere?'), findsOneWidget);
    expect(
      find.text(
        'Scegli lingua, tema, contrasto e grandezza del testo. Potrai '
        'cambiarli in Impostazioni → Aspetto.',
      ),
      findsOneWidget,
    );
    final selector = find.byKey(const Key('onboarding-theme'));
    // la sezione del tema viene prima del contrasto
    expect(
      tester.getTopLeft(find.text('Tema')).dy,
      lessThan(tester.getTopLeft(find.text('Contrasto')).dy),
    );
    expect(
      tester.getTopLeft(selector).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const Key('onboarding-contrast'))).dy,
      ),
    );
    expect(_themeSelected(tester, selector), {ThemeMode.light});
    Brightness brightness() =>
        Theme.of(tester.element(find.text('Contrasto'))).brightness;
    expect(brightness(), Brightness.light);

    await _tap(tester, find.text('Alto contrasto'));
    expect(s.display.value.highContrast, isTrue);

    for (final (label, mode, key, look) in [
      ('Scuro', ThemeMode.dark, 'dark', Brightness.dark),
      ('Chiaro', ThemeMode.light, 'light', Brightness.light),
      // sistema del test: chiaro
      ('Sistema', ThemeMode.system, 'system', Brightness.light),
      ('Scuro', ThemeMode.dark, 'dark', Brightness.dark),
    ]) {
      await _tap(
        tester,
        find.descendant(of: selector, matching: find.text(label)),
      );
      // fine del passaggio animato di MaterialApp tra i due temi
      await tester.pump(const Duration(milliseconds: 400));
      // si applica subito, con lo stesso stato e la stessa chiave delle
      // Impostazioni
      expect(s.themeMode.value, mode, reason: label);
      expect(_themeSelected(tester, selector), {mode}, reason: label);
      expect(brightness(), look, reason: label);
      expect(
        await tester.runAsync(() => s.settings.get(SettingKeys.themeMode)),
        key,
        reason: label,
      );
      expect(s.display.value.highContrast, isTrue, reason: label);
      expect(tester.takeException(), isNull, reason: label);
    }

    // l'onboarding va avanti come prima
    await _tap(tester, find.byKey(const Key('onboarding-appearance-next')));
    expect(find.text('Che università frequenti?'), findsOneWidget);

    // Impostazioni → Aspetto: stessa scelta, e da lì si cambia lo stesso tema
    await _pumpThemed(
      tester,
      s,
      Scaffold(body: ListView(children: const [AppearanceSection()])),
    );
    await _settle(tester);
    final settings = find.byType(AppearanceSection);
    expect(_themeSelected(tester, settings), {ThemeMode.dark});
    await _tap(
      tester,
      find.descendant(of: settings, matching: find.text('Sistema')),
    );
    expect(s.themeMode.value, ThemeMode.system);
    expect(
      await tester.runAsync(() => s.settings.get(SettingKeys.themeMode)),
      'system',
    );
    expect(tester.takeException(), isNull);
  });

  for (final dark in [true, false]) {
    for (final high in [false, true]) {
      testWidgets('aspetto: niente overflow con i caratteri al massimo a '
          '360 px (${dark ? 'scuro' : 'chiaro'}'
          '${high ? ', alto contrasto' : ''})', (tester) async {
        final s = await _themedOnboarding(tester, const Size(360, 800));
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        s.themeMode.value = dark ? ThemeMode.dark : ThemeMode.light;
        s.display.value = DisplayPrefs(
          contrast: high ? ContrastMode.high : ContrastMode.standard,
          textStep: kTextSizeSteps.length - 1,
        );
        await _pumpThemed(
          tester,
          s,
          OnboardingFlow(canCancel: false, onFinished: () {}),
        );
        await _settle(tester);
        final selector = find.byKey(const Key('onboarding-theme'));
        // scala più grande possibile (sistema × «Massimo», entro il limite)
        expect(
          MediaQuery.textScalerOf(tester.element(selector)).scale(14),
          14 * kMaxTextScale,
        );
        expect(tester.takeException(), isNull);
        // le scritte dei segmenti restano su una riga, intere
        for (final label in ['Scuro', 'Chiaro', 'Sistema']) {
          final f = find.descendant(of: selector, matching: find.text(label));
          expect(f, findsOneWidget, reason: label);
          final ro = tester.renderObject(f) as RenderParagraph;
          expect(ro.didExceedMaxLines, isFalse, reason: label);
          expect(tester.getSize(f).width, lessThanOrEqualTo(360));
        }
        // area di tocco di almeno 48 px, dentro la larghezza della card
        final box = tester.getRect(selector);
        expect(box.height, greaterThanOrEqualTo(48));
        expect(box.left, greaterThanOrEqualTo(0));
        expect(box.right, lessThanOrEqualTo(360));
        final segments = find.descendant(
          of: selector,
          matching: find.byType(TextButton),
        );
        expect(segments, findsNWidgets(3));
        for (var i = 0; i < 3; i++) {
          expect(
            tester.getSize(segments.at(i)).height,
            greaterThanOrEqualTo(48),
          );
        }
        // fino in fondo al passo (si scorre): nessun overflow, «Continua»
        // raggiungibile
        await _tap(tester, find.byKey(const Key('onboarding-appearance-next')));
        // il passo dopo arriva in modo asincrono (elenco degli atenei): con
        // tutta la suite in corso può tardare
        for (
          var i = 0;
          i < 300 && find.text('Che università frequenti?').evaluate().isEmpty;
          i++
        ) {
          await _settle(tester, 1);
        }
        expect(find.text('Che università frequenti?'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
