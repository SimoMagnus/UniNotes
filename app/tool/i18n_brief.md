# Traduzione inglese dell'interfaccia (regole per chi traduce)

App Flutter «UniNotes» in `D:\University_Notes\app`, interfaccia in italiano. Si aggiunge l'inglese con
`tr(italiano, inglese)` da `lib/core/i18n/lang.dart` (già pronto, non modificarlo):

```dart
import '<percorso relativo>/core/i18n/lang.dart';
Text(tr('Salva', 'Save'))
```

La lingua si sceglie all'avvio; nei test resta l'italiano. Quindi **l'italiano deve restare identico
carattere per carattere** (spazi, punteggiatura, virgolette «», apostrofi, a capo): copia esattamente il
testo originale nel primo argomento. Le stringhe adiacenti `'a ' 'b'` possono restare tali dentro il primo
argomento.

## Cosa tradurre
Tutto il testo che l'utente vede o sente: `Text`, etichette, `tooltip`, `hintText`, `labelText`,
`helperText`, `Semantics(label/hint)`, `semanticLabel`, titoli e testi di dialoghi, SnackBar, pulsanti,
messaggi di errore mostrati, titoli e testi delle notifiche, etichette degli enum mostrate nell'interfaccia
(`label`, `description`…), testi con interpolazione (`'$n sessioni'` → `tr('$n sessioni', '$n
${n == 1 ? 'session' : 'sessions'}')`).

## Cosa NON tradurre (resta com'è)
- Identificativi che passano per codice: chiavi delle impostazioni e del database, `Key(...)`, nomi di rotte,
  payload, id di canali, nomi di file e cartelle, chiavi JSON, regex, confronti tra stringhe, valori salvati.
  **Attenzione**: alcune etichette fanno anche da identificativo (es. `AppShell.goTo(context, 'Studio')`,
  `kDestinations`, `NotificationType.section` → `groupId`). In quel caso l'identificativo resta italiano e si
  traduce solo dove il testo viene mostrato (aggiungi un getter `display`/`shownLabel` o simile). Se non sei
  sicuro, non tradurlo e segnalalo nel resoconto.
- Messaggi solo per gli sviluppatori: `debugPrint`, `ErrorLog.record(... context: ...)`, `assert`, eccezioni
  interne non mostrate.
- Dati del catalogo (atenei, corsi, insegnamenti), dati dei «Vantaggi», testi dei prompt inviati alle AI
  esterne (`ai_prompts.dart`, testi costruiti per ChatGPT/Gemini), commenti nel codice.

## Tecnica
- I widget `const` con testo tradotto non possono più essere `const`: togli `const` solo dove serve.
- Costanti di stringa mostrate (`static const x = '...'`, `const kTesto = '...'`) → getter
  (`static String get x => tr(...)`, `String get kTesto => tr(...)`) e aggiorna chi le usa nelle tue cartelle.
  Se una costante è usata fuori dalle tue cartelle, lascia il nome uguale (diventa getter con lo stesso nome).
- Date: `DateFormat(..., 'it_IT')` → `DateFormat(..., AppLang.intlLocale)`. Nomi di giorni/mesi scritti a
  mano → `tr`.
- Non cambiare logica, layout, stili, ordine dei widget o nomi pubblici (salvo costante → getter).

## Inglese
Inglese americano semplice e naturale, frasi brevi, maiuscola solo all'inizio (sentence case) come
nell'italiano. Glossario (usalo sempre):

| Italiano | English |
|---|---|
| Home / Registra / Studio / Esami / Altro | Home / Record / Study / Exams / More |
| Insegnamento/i | Course/s |
| Corso di laurea | Degree program |
| Ateneo / Università | University |
| Piano di studi | Study plan |
| CFU | credits (CFU) la prima volta in una schermata, poi «credits» |
| Esame (finale) / Prova | Exam / Test |
| Prova in itinere / esonero | Midterm / partial exam |
| Appello / date d'appello | Exam date / exam dates |
| Sessione d'esame | Exam session |
| Voto / media ponderata / media aritmetica | Grade / weighted average / arithmetic average |
| Base di laurea (su 110) | Graduation base score (out of 110) |
| Fuori corso | Overdue (beyond the standard duration) |
| Lezione / registrazione / trascrizione | Lecture / recording / transcript |
| Trascrizione istantanea / dal vivo | Live transcription |
| Appunti / Note | Notes / Notes |
| Riassunto | Summary |
| Libri / Lettore | Books / Reader |
| File / Cartella | Files / Folder |
| Collegamenti | Connections |
| AI di riferimento | Preferred AI |
| Vantaggi da studente | Student perks |
| Impostazioni / Aspetto | Settings / Appearance |
| Sessione Focus / Sessioni Studio | Focus session / Study sessions |
| Cronometro / Timer / Pausa | Stopwatch / Timer / Break (pausa di studio) o Pause (pulsante) |
| Obiettivo di oggi / obiettivo giornaliero | Today's goal / daily goal |
| Serie / Record | Streak / Best |
| Argomento / Modulo | Topic / Module |
| Da ripassare / completato | To review / completed |
| Salva / Annulla / Elimina / Modifica / Aggiungi / Chiudi / Riprova | Save / Cancel / Delete / Edit / Add / Close / Retry |
| Eliminati di recente | Recently deleted |
| Sincronizzazione | Sync |
| Promemoria / notifiche | Reminders / notifications |
| Non disturbare | Do Not Disturb |
| Sostieni il progetto | Support the project |

## Verifica prima di finire
1. `D:/tools/flutter/bin/cache/dart-sdk/bin/dart.exe analyze <le tue cartelle>`: nessun errore né warning nuovi.
2. `D:/tools/flutter/bin/cache/dart-sdk/bin/dart.exe format <file cambiati>`.
3. Non eseguire `flutter test` (gira altrove). Non toccare file fuori dalle tue cartelle: se serve, segnalalo.
4. Nessun commit.

## Resoconto (breve)
File cambiati, numero approssimativo di testi tradotti, testi lasciati in italiano e perché, identificativi
trovati, cose da fare fuori dalle tue cartelle.
