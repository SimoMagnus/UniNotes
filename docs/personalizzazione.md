# Suoni, aspetto e formule

Tre cose che valgono in tutta l'app: suoni e vibrazioni con le
microinterazioni, contrasto e grandezza dei caratteri, formule LaTeX nel
testo dell'utente.

## Suoni e vibrazioni

Impostazioni → **Suoni e vibrazioni**: interruttori **Suoni** (predefinito
attivo: suoni brevi e discreti) e **Vibrazioni** (solo sul telefono,
predefinito attivo; sul PC il sistema non le ha e l'interruttore non c'è).

Un servizio unico (`app/lib/core/feedback/`): le schermate chiamano un
evento (`FeedbackEvent`), il servizio sceglie suono e vibrazione secondo le
preferenze (`feedbackFor`, logica pura).

| Evento | Suono | Vibrazione | Dove |
|---|---|---|---|
| tocco | — | leggera | pulsanti principali (Avvia, pulsante flottante +, voci della barra) |
| scelta | — | selezione | interruttori, schede, scelte |
| conferma | `conferma` | leggera | appunto salvato, sessione del cronometro salvata, esame salvato |
| traguardo | `conferma` | media | argomento completato, esame superato |
| avviso | `avviso` | media | errore del registratore |
| inizio / fine Focus | `focus_inizio` / `focus_fine` | media / forte | sessione Focus |
| inizio / fine pausa | `pausa_inizio` / `pausa_fine` | leggera | sessione Focus |
| inizio / fine registrazione | `registrazione_inizio` / `registrazione_fine` | media | registratore |

I suoni sono **generati da codice**, nessun file preso da internet:
`app/tool/genera_suoni.py` (Python, solo libreria standard) scrive in
`app/assets/suoni/` dei WAV mono 16 bit a 44,1 kHz, da 35 ms a 2,2 s, con
picco tra il 22 e il 34% del massimo. Per rigenerarli:
`python tool/genera_suoni.py` dalla cartella `app/`. Li riproduce media_kit
(già usato dal lettore), con due lettori a turno; se l'audio non si apre i
suoni si spengono senza errori.

**Microinterazioni** (`core/feedback/motion.dart`): pulsanti principali che
si abbassano appena alla pressione (`Pressable`, scala 0,96), contatori che
scorrono al nuovo valore (`AnimatedCount`: argomenti completati, minuti di
oggi, settimana Focus), spunta con un piccolo rimbalzo nelle conferme
(`showSuccessSnack`).

**Animazioni come su iOS, su tutte le piattaforme** (dal 24/10/2026):

- **Cambio di pagina** (`IosPageTransitionsBuilder` in `motion.dart`, nel tema
  per Android, iOS, Windows, macOS e Linux): la pagina nuova entra da destra
  con la curva e la durata di iOS (500 ms) e l'ombra sul bordo sinistro;
  quella sotto scorre a sinistra di un terzo (parallasse) e si scurisce appena.
  Si torna indietro trascinando dal bordo sinistro (dito, o mouse su PC), con
  il gesto «Indietro» di Android 14+ (la pagina segue il dito invece di
  chiudersi solo alla fine), con due dita verso destra sul touchpad del PC e
  con il tasto «Indietro» del mouse. Il tasto «Indietro» di Android e i tasti
  di navigazione funzionano come prima. I gesti non partono sulla prima pagina,
  durante una transizione e sui moduli che chiedono conferma prima di chiudere
  (`PopScope`).
- **Moduli a schermo intero** (aggiungi/modifica libro, esame, insegnamento,
  voti dell'anno, onboarding: route con `fullscreenDialog`): salgono dal basso
  come i moduli di iOS; la pagina sotto resta ferma. «Aggiungi libro» aveva una
  dissolvenza propria (`PageRouteBuilder`) che lasciava vedere la lista dei
  libri attraverso il form: ora usa la stessa route degli altri moduli.
- **Finestre e fogli dal basso** (`showAppDialog`, `showAppSheet` in
  `core/feedback/app_modals.dart`, usati da tutta l'app al posto di
  `showDialog`/`showModalBottomSheet`): la molla di iOS (`kIosSpring`,
  smorzamento critico, rigidità 522,35 come `CASpringAnimation`). Le finestre
  compaiono con dissolvenza e un leggero ingrandimento all'indietro (da 1,15 a
  1, come gli avvisi di iOS) in 404 ms e si chiudono con una dissolvenza rapida;
  i fogli salgono in 450 ms e scendono in 320 ms con la molla rovesciata. Il
  fondo sotto si scurisce come prima, senza contenuti sovrapposti.
- **Riquadri che si aprono** (`ExpansionTile`): la molla al posto di 200 ms che
  acceleravano verso la fine (`kIosExpansionAnimation` nel tema).
- **Sezioni principali** (barra in basso sul telefono, colonna di navigazione
  su tablet e PC; `SectionStack` in `core/router/section_stack.dart`):
  dissolvenza «fade through» di Material in 240 ms (curva easeOutCubic): la
  sezione uscente sparisce nel primo terzo, poi la nuova compare con un
  leggero ingrandimento (da 0,96 a 1). Le due non si vedono mai insieme, quindi
  la sezione sotto non traspare attraverso quella nuova (fondo trasparente
  sopra quello dell'app) e non c'è nessun lampo nel tema scuro.

**Sezioni persistenti**: ogni sezione si costruisce la prima volta che si apre
e poi resta viva nascosta (prima si ricostruiva da zero a ogni cambio, con il
cerchio di caricamento). Tornandoci restano scheda interna, scorrimento,
filtri e ricerca, e i dati si rileggono senza cerchio (`RevisionBuilder`
mostra quelli di prima finché arrivano i nuovi; con la sezione nascosta un
`revision.bump()` non ricarica niente, si rilegge al ritorno). Le sezioni
nascoste non si disegnano, non ricevono tocchi, tasti né fuoco, il lettore
dello schermo non le legge, le loro animazioni sono ferme (`TickerMode`), gli
`Hero` spenti, e la sezione File nascosta non prende i file trascinati sulla
finestra. `SectionActive` (in `widgets/section_active.dart`) dice ai widget se
la loro sezione è visibile; il mixin `SectionReturn` rilegge al ritorno ciò
che si leggeva a ogni apertura (stato di OneDrive, Google Drive e Whisper,
permessi del calendario e delle notifiche). Dettagli:
- dopo l'avvio (1,5 s, una alla volta) si preparano nascoste Registra, Studio
  ed Esami: anche la prima apertura è senza attesa; le altre sezioni si
  costruiscono alla prima apertura. Il cerchio di caricamento compare solo se
  un caricamento dura più di 250 ms (`DelayedSpinner`);
- corso, percorso o anno mostrato cambiati («Cambia corso», selettore
  dell'anno, nuovo anno accademico): le sezioni nascoste si ricreano da zero
  alla prossima apertura; con poca memoria (avviso del sistema) si buttano;
- una richiesta di scheda di Studio (notifica Focus, «Avvia» nella Home) vale
  anche con Studio già costruita (`StudyScreen.tabRequest`);
- toccare la voce già attiva riporta la sezione in cima, come su iOS (anche il
  tocco sulla barra di stato di iOS); ogni sezione ha il suo
  `PrimaryScrollController`, quindi le liste delle sezioni nascoste non si
  agganciano a quello della pagina;
- passando dalla barra in basso alla colonna di navigazione (rotazione del
  tablet, finestra ridimensionata) le sezioni restano le stesse.

Test: `tab_switch_test.dart`.

**Pagine opache durante le transizioni** (`PageBackdrop` in `motion.dart`): le
schermate hanno lo Scaffold trasparente e le card sono di vetro traslucido.
Sotto la pagina che entra (o esce) si stende lo stesso fondo dell'app, pieno e
già disegnato come immagine (`RepaintBoundary`), e scorre con la pagina: della
pagina sotto si vede solo la parte scoperta, come nella parallasse di iOS, e si
compone una sola pagina alla volta. A transizione finita il fondo si toglie
(identico a quello dell'app) e le pagine sotto non si disegnano più (route
opache), quindi non costa nulla a regime.

**Fluidità**: la transizione si ricostruisce a ogni fotogramma, quindi lì ci
sono solo widget leggeri (la pagina è già salvata come immagine dalla route);
le vecchie transizioni proprie di «Aggiungi libro» e dell'ordine dei moduli
creavano una curva nuova a ogni fotogramma (ascoltatori che si accumulavano),
ora tolte. Il vetro non usa `BackdropFilter`. Le immagini del lettore sono già
ridotte alla decodifica (`limitedImage`).

**«Riduci animazioni»** (sistema o app): pagine, sezioni, finestre, fogli e
riquadri compaiono e scompaiono subito; durante un gesto «Indietro» la pagina segue
comunque il dito. Finché la route è in movimento la pagina resta opaca.
Restano con le animazioni di Material i menu a tendina e i menu dei tre
puntini (brevi).

Test: `page_transitions_test.dart` (transizioni, opacità, gesti, «Riduci
animazioni») e `ios_motion_test.dart` (finestre, fogli, molla e controllo che
nel codice non ci siano `showDialog`, `showModalBottomSheet`,
`PageRouteBuilder` o route trasparenti). Da provare su un telefono vero: la
fluidità (profilo della timeline) e il gesto «Indietro» di Android 14+.

### Fluidità sul PC (06/11/2026)

Segnalazione: «le animazioni dell'app per PC sono ancora lente e laggose»,
anche senza trascrizioni in corso. Misurato sul PC di sviluppo (Intel Core
Ultra 5 226V, 8 core, grafica integrata Arc 130V, schermo 1920×1080 a
**60 Hz**, Windows al 125%, finestra 1266×762 dp, tema scuro) con la misura
automatica `test/bench/animazioni_bench.dart` (build di profilo, mai debug):
dati finti degli screenshot, l'app vera con il suo `main()`, un mouse finto
che si muove come una mano (~500 ms prima di ogni clic) e i `FrameTiming`
del motore. Obiettivo a 60 Hz: p99 sotto 16,7 ms e nessun fotogramma oltre
50 ms durante le transizioni.

Cause trovate, in ordine di peso:

1. **Impeller su Windows** (il motore di disegno predefinito di questa
   versione di Flutter, qui OpenGL ES sopra ANGLE): con le schermate di
   vetro dell'app ogni fotogramma di una transizione costava 100-500 ms
   (pagine a 5-10 fotogrammi al secondo, media 96-144 ms per fotogramma),
   anche una pagina nera che entra sopra la Home. Con Skia (ANGLE,
   Direct3D) gli stessi fotogrammi costano 2-5 ms. Ora il runner
   (`windows/runner/main.cpp`) chiede Skia:
   `project.set_impeller_switch(flutter::ImpellerSwitch::Disabled)`. Il
   disegno è lo stesso (l'app non usa shader propri né filtri di Impeller).
2. **Scatto al primo fotogramma dopo una pausa**: dopo 150 ms o più senza
   fotogrammi, il primo (o il secondo) fotogramma nuovo resta fermo
   160-500 ms nella presentazione, poi si torna a 2-3 ms. Succede anche con
   un'app Flutter vuota (un quadratino arancione che si muove: 6 scatti su
   6 animazioni, 158-181 ms) e con tutti e due i motori, con la finestra
   portata in primo piano e con il risparmio energetico del processo spento: è la
   catena di presentazione di Windows e della grafica integrata che si
   riaddormenta, non il disegno dell'app. Con un fotogramma a ogni vsync
   non succede (con uno ogni 50 ms sì). `FrameKeepAlive`
   (`widgets/frame_keep_alive.dart`, solo Windows, intorno a tutta l'app in
   `main.dart`): da un movimento o un tocco del puntatore fino a 2 s dopo
   l'ultimo, un fotogramma vuoto a ogni vsync (~2-3 ms di lavoro ciascuno;
   a puntatore fermo, app in secondo piano o ridotta a icona nessuno). Lo
   scatto cade così mentre il mouse si muove verso il clic (il puntatore lo
   disegna Windows) e l'animazione parte con la catena già sveglia.
3. **Ombre delle card** (`OutsetShadowPainter` in `widgets/glass.dart`): la
   sfocatura sotto un ritaglio a cornice si ridisegnava a ogni fotogramma
   per ogni card; con Impeller toglierla dimezzava il tempo dei fotogrammi
   delle pagine (media 354 → 181 ms). Ora l'ombra si disegna una volta in
   un'immagine «a nove parti» per tema, densità e misura della card modello
   e si stende sulla card: stesso aspetto (`glass_shadow_test.dart`
   confronta i pixel con l'ombra diretta: in media nessuna differenza,
   qualche livello su 255 solo sui pixel del bordo).

Non erano la causa: `BackdropFilter` (non c'è), sezioni nascoste (non si
disegnano), ricostruzioni durante i passaggi e lavoro sincrono all'apertura
delle pagine (dopo le correzioni il lavoro dell'interfaccia sta sotto 7 ms
al p99 in tutte le scene; un solo fotogramma da 40 ms all'apertura della
nota con le formule), immagini (già ridotte alla decodifica), frequenza
(60 fotogrammi al secondo, come lo schermo). Durate e curve sono rimaste
quelle di iOS: a 60 fotogrammi pieni non sembrano più lente.

Prima (file di HEAD: Impeller, ombre dirette, senza `FrameKeepAlive`) e
dopo, stessa misura (07/11/2026 00:11 e 00:26). Tempo totale del
fotogramma in ms (dal vsync alla fine del raster): media / p99 / peggiore
/ fotogrammi oltre 50 ms. Dopo, la media comprende anche i fotogrammi vuoti
di `FrameKeepAlive`; p99 e peggiore no, contano quelli veri.

| Scena | Prima | Dopo |
| --- | --- | --- |
| sezioni, prima apertura | 20,3 / 79,0 / 95,9 / 33 | 3,0 / 13,9 / 56,8 / 2 |
| sezioni, ritorno (×2 giri) | 19,8 / 91,3 / 118,4 / 69 | 2,7 / 6,2 / 18,4 / 0 |
| scorri Home | 37,1 / 479,5 / 482,5 / 15 | 3,1 / 8,2 / 23,8 / 0 |
| scorri Esami | 11,9 / 500,9 / 513,3 / 2 | 2,8 / 4,3 / 5,0 / 0 |
| scorri Libri | 13,3 / 12,2 / 453,1 / 2 | 3,1 / 4,9 / 5,5 / 0 |
| scorri Vantaggi | 9,8 / 14,6 / 15,6 / 0 | 2,8 / 4,9 / 5,2 / 0 |
| scorri Impostazioni | 31,3 / 488,1 / 497,8 / 5 | 3,7 / 6,0 / 9,3 / 0 |
| schede di Esami | 14,2 / 41,2 / 375,2 / 2 | 3,2 / 8,7 / 27,7 / 0 |
| Esami, dettaglio a destra | 7,7 / 15,9 / 23,0 / 0 | 3,1 / 6,1 / 6,8 / 0 |
| schede di Studio | 19,5 / 53,0 / 364,2 / 3 | 3,1 / 9,7 / 13,0 / 0 |
| pagina della prova | 144,4 / 857,8 / 857,8 / 39 | 2,5 / 4,5 / 8,4 / 0 |
| pagina dell'insegnamento | 132,9 / 446,2 / 446,2 / 41 | 2,3 / 4,9 / 10,6 / 0 |
| appunti dell'insegnamento | 136,1 / 389,3 / 389,3 / 50 | 2,6 / 5,2 / 16,3 / 0 |
| nota (Markdown e formule) | 114,6 / 299,2 / 299,2 / 39 | 2,4 / 5,0 / 44,0 / 0 |
| lettore della registrazione | 121,2 / 364,1 / 364,1 / 42 | 2,5 / 5,7 / 16,7 / 0 |
| modulo della prova (dal basso) | 96,2 / 259,2 / 259,2 / 49 | 2,4 / 5,1 / 15,1 / 0 |
| foglio dal basso | 26,4 / 274,4 / 277,8 / 6 | 2,6 / 8,7 / 23,6 / 0 |
| finestra (avviso) | 17,1 / 184,0 / 184,2 / 6 | 2,6 / 4,9 / 16,5 / 0 |
| controllo: pagina nera | 134,1 / 442,7 / 442,7 / 37 | 2,2 / 4,2 / 5,6 / 0 |
| controllo: quadratino | 16,7 / 180,4 / 180,4 / 4 | 2,3 / 3,6 / 4,1 / 0 |

Tema chiaro (dopo, stessa misura alle 00:33): p99 fra 4,4 e 15,9 ms in tutte
le scene; nessun fotogramma oltre 50 ms tranne la prima apertura delle
sezioni (78 ms), le schede di Studio (106 ms, uno) e la finestra (due da
~500 ms a metà scena: lo stesso scatto della presentazione; non si è
ripresentato nel tema scuro, una seconda misura non è arrivata in fondo).

Ogni scena apre e chiude 3 volte (pagine, fogli, finestre), o passa per
tutte le dieci sezioni (due giri al ritorno), o scorre in fondo e su
(animato, poi rotella). «Insegnamenti» non scorre: con l'anno scelto la lista
sta nella finestra.

Resta:

- lo scatto della presentazione (160-500 ms) al primo movimento del mouse
  dopo più di 2 s di puntatore fermo: cade nei fotogrammi del movimento
  (scene «· mouse» nel JSON), non nelle animazioni; un clic che arriva meno
  di ~0,5 s dopo aver ripreso il mouse lo può ancora incontrare. Non si
  toglie dall'app senza fotogrammi continui anche da fermi (consumo);
- la prima apertura di Registra e di Studio (preparate nascoste all'avvio,
  disegnate la prima volta lì) ha due fotogrammi da 51-57 ms, tutti di
  raster: una volta per avvio, con ogni probabilità la preparazione degli
  shader di Skia per gli strati nuovi; dalla seconda volta niente.

Rifare la misura: istruzioni in testa a `test/bench/animazioni_bench.dart`
(build di profilo con `--dart-define=UNINOTES_BENCH=1` e
`UNINOTES_CARTELLA_PROVA`, cartella dei dati nuova a ogni giro); risultati
in `%TEMP%\uninotes_bench\risultati_<ora>.json` e `.csv`.

### Scatti tornati (05/12/2026): cause e regole

Segnalazione sullo zip per Windows: scatti passando da «Da sostenere» o
«Sostenuti» a «Medie» in Esami, e scorrendo su e giù in Collegamenti. Non
era il motore (Skia e `FrameKeepAlive` erano ancora attivi): erano
**ricostruzioni e cambi di misura** introdotti nelle schermate, che il
fotogramma per fotogramma non sempre mostra (un salto di larghezza costa
poco al motore ma si vede).

1. **Esami → Medie**: con la finestra larga il corpo era
   `Row(schede, dettaglio)` su «Da sostenere» e «Sostenuti» e le sole
   schede su «Medie», scelto con un `setState` alla *fine* dell'animazione.
   Cambiando il genitore, Flutter buttava e ricreava tutto il `TabBarView`
   (tre schede, stato e scorrimento persi) e la larghezza saltava da 3/5 a
   tutta la finestra subito dopo lo scorrimento. Ora la struttura è sempre
   la stessa (`exams_screen.dart`): le schede occupano tutta la larghezza,
   «Da sostenere» e «Sostenuti» lasciano libero lo spazio del pannello, che
   sta sopra e scorre via con un solo `Transform`, con un buco nel disegno
   delle schede (`ClipPath`) perché le liste non gli passino sotto. Lo
   spostamento si legge dalla **posizione vera delle pagine** (eventi di
   scorrimento del TabBarView: posizione - 1, fra 0 e 1), non dal valore
   di `TabController.animation`: con un tocco su una scheda a due posti
   («Da sostenere» → «Medie») il valore va da 0 a 2 mentre il TabBarView
   scorre di una sola pagina, e con un tocco a metà di un altro passaggio
   pagina e valore non vanno più insieme (le prime due versioni della
   correzione lasciavano il pannello fuori posto). In più
   il tocco su un corso in «Medie» apre
   il dettaglio a pagina intera (prima non mostrava niente). Prova:
   `exams_screens_test.dart`, «Esami largo: verso «Medie» le schede
   restano…».
2. **Collegamenti**: le card stavano in un `ListView`, che costruisce solo
   ciò che entra nello schermo e butta ciò che esce. Le card di OneDrive,
   Google Drive e Whisper, a ogni nuova costruzione, rileggono il loro stato
   in modo asincrono, mostrano la rotellina e poi cambiano altezza: scorrendo
   la pagina saltava. Ora sono in un `SingleChildScrollView` con una
   `Column` (costruite una volta, tenute) dentro un `RepaintBoundary`. Lo
   stesso schema c'era in Impostazioni a una colonna (telefono, finestra
   stretta: Calendario e Notifiche): corretto allo stesso modo.

Misura dopo le correzioni (05/12/2026 22:02, stessa macchina e stessa
misura di sopra; media / p99 / peggiore in ms, nessun fotogramma oltre
50 ms in queste scene): schede di Esami 4,1 / 11,6 / 28,9; Esami, dettaglio
a destra 4,1 / 7,8 / 11,6; scorri Collegamenti (scena nuova) 2,5 / 4,3 /
8,4; scorri Impostazioni 3,8 / 5,7 / 6,4. Il salto di larghezza e la
ricostruzione non si vedono nei tempi dei fotogrammi (costano poco al
motore): li controllano la prova in `exams_screens_test.dart` e lo sguardo
sulla finestra vera. La misura ora imposta l'italiano all'avvio: dalla
lingua inglese (7eb40ef8a) la cartella di prova seguiva la lingua di
Windows e le scene non trovavano più le sezioni.

Misura sulla versione finale del pannello (06/12/2026 04:08, pannello
guidato dalla posizione vera delle pagine): schede di Esami 4,1 / 14,2 /
30,1 (2 fotogrammi oltre 16,7 ms su 366, come i 1–2 dei giri precedenti);
dettaglio a destra 4,1 / 8,0 / 9,9; scorri Collegamenti 2,8 / 4,5 / 8,9;
scorri Impostazioni 4,0 / 6,7 / 11,3; nessun fotogramma oltre 50 ms.

Correzioni dopo il giro sull'app vera (06/12/2026, build 151–152):

- il pannello traslato si disegnava fuori dall'area delle schede (sopra la
  barra delle sezioni): uno Stack non taglia ciò che un `Transform` sposta
  fuori, serve un `ClipRect` intorno;
- nel salto all'indietro «Medie» → «Da sostenere» il TabBarView scambia le
  pagine e mette «Medie» al secondo posto: la formula «posizione - 1»
  (con «Medie» sempre terza) lasciava il pannello fermo e una striscia
  vuota. Ora il pannello si attacca a «Medie» dov'è davvero (layoutOffset
  della sua pagina, letto al momento del disegno, dopo la disposizione).
  Regola: con un TabBarView non dare per fisso il posto di una pagina
  durante un salto di più schede.

Telefono (Pixel 9a, 120 Hz, build 152, tempi di SurfaceFlinger): ogni
cambio di scheda in Esami e lo scorrimento di Collegamenti con al massimo
un fotogramma da 16,7 ms (un periodo perso), nessuno oltre.

Nella stessa misura il motore scrive su stderr circa 3.400 righe
«Failed to update ui::AXTree … will not be in the tree» (albero di
accessibilità di Windows), circa 200 per scena e sempre sullo stesso nodo
dall'avvio. Ci sono uguali con `app/lib` di prima delle correzioni
(121b071d3: 3.352 righe), quindi non vengono da queste modifiche. La misura
scrive ora `BENCH_SCENA <nome>` su stderr, per vedere in che scena nascono.
Causa trovata e corretta il 06/12/2026 (difetto di Flutter con gli
OverlayPortal, lo Slider di Impostazioni nella sezione nascosta): vedi
docs/avvio_ed_errori.md, «Albero di accessibilità di Windows rotto
fino alla chiusura».

Regole per le modifiche future:

- non cambiare il **genitore** di un sottoalbero grande in base a uno stato
  (`if (x) return a; return Row(children: [a, b])`): il sottoalbero si
  ricrea. Tenere la stessa struttura e nascondere o spostare il resto
  (`Offstage`, `Visibility(maintainState)`, `Transform`), oppure dare al
  sottoalbero una `GlobalKey`;
- niente `setState` di tutta la schermata in un listener del
  `TabController` (ricostruisce tutte le schede alla fine di ogni
  passaggio): ciò che segue le schede ascolta la posizione vera delle
  pagine (eventi di scorrimento del TabBarView, `depth == 0`) con un
  `ListenableBuilder` piccolo; `controller.animation` non coincide con la
  pagina nei salti di più schede e nei passaggi interrotti;
- nelle animazioni cambiare **posizione o opacità**, non la larghezza o
  l'altezza di contenuti grandi (che si rimisurano a ogni fotogramma);
- un elenco **corto** di card con stato proprio (caricamenti, `Future`,
  abbonamenti) va in `SingleChildScrollView` + `Column`, non in
  `ListView(children: …)`; un elenco **lungo** resta pigro
  (`ListView.builder`), ma i suoi elementi non devono caricare nulla in
  `initState` che ne cambi l'altezza (o usano `AutomaticKeepAliveClientMixin`
  e un'altezza riservata);
- il lavoro nativo che si può fare dopo (icone dei programmi nella scheda
  «Apri con») si chiede **dopo** l'animazione d'apertura e si tiene in
  cache.

## Aspetto

Contrasto e grandezza del testo si scelgono già nel **primo passo
dell'onboarding** («Come preferisci leggere?», prima della ricerca
dell'ateneo, con la stessa anteprima): le schermate successive si leggono
subito come preferisce lo studente. Poi si cambiano in Impostazioni →
**Aspetto**, oltre al tema:

- **Contrasto**: Standard o **Alto contrasto** (`AppTokens.highContrast`):
  testi più chiari nel tema scuro e più scuri nel tema chiaro (testo
  secondario almeno 10:1, testo spento almeno 7:1 sulle card), bordi più
  marcati, card quasi opache invece delle trasparenze deboli. Arancione
  delle azioni e azzurro restano quelli di Design 3.
- **Grandezza dei caratteri**: cinque passi (Piccolo 0,9 · Standard ·
  Grande 1,15 · Più grande 1,3 · Massimo 1,5) con anteprima. Si moltiplica
  per la grandezza scelta nel sistema (anche quella non lineare di Android
  14+), entro 0,85–2× (`AppTextScaler` in `core/theme/display_prefs.dart`),
  ed è applicata a tutta l'app con il `textScaler` del MediaQuery.
- **Riduci animazioni**: oltre all'impostazione del sistema, che è sempre
  rispettata. Pagine, finestre, fogli dal basso, riquadri che si aprono,
  contatori e conferme compaiono senza movimento.
- **Ripristina le domande**: dopo una conferma azzera tutte le scelte «Non
  chiedere più» dell'app (le impostazioni con il prefisso `dont_ask_`, es.
  `dont_ask_attachment_kind`, `dont_ask_delete_recording`,
  `dont_ask_delete_exam`:
  `resetDontAskQuestions` in `features/settings/sections/questions_reset.dart`).
  Ogni nuova casella «Non chiedere più» usa una chiave con quel prefisso.

Con i caratteri grandi le schermate principali non si rompono:
`app/test/large_text_test.dart` apre Studio (tutte le schede), la sessione
Focus, Impostazioni, Home, Esami, Insegnamenti, Libri e la barra in basso a
1,5× e 2× su un telefono da 400 px e fallisce a ogni testo che esce dal suo
spazio. Le righe che uscivano ora vanno a capo (data della Home, contatori
degli esami, intestazione degli atenei negli Insegnamenti, percentuali di
avanzamento). La barra in basso e i riquadri flottanti hanno un'altezza
fissa di Design 3: lì i caratteri crescono fino a 1,3×.

## Formule LaTeX

Le formule scritte nel testo dell'utente si vedono disegnate (pacchetto
`flutter_math_fork` 0.7.4) in: appunti, trascrizioni, riassunti e risposte
dell'AI (vista Markdown, `features/notes/markdown_view.dart`), nomi e note di
moduli e argomenti di Studio, programmi e descrizioni degli insegnamenti,
argomenti delle prove.

| Scrittura | Risultato |
|---|---|
| `$x^2$`, `\(x^2\)` | formula nella riga |
| `$$E = mc^2$$` dentro una riga | formula «a sé» nella riga |
| `$$` … `$$` o `\[` … `\]` su righe proprie | formula centrata su righe proprie (scorre se è larga) |
| `\$` | il simbolo del dollaro |

**Il `$` usato come valuta non apre una formula**: dopo il `$` non ci deve
essere uno spazio, un `$` seguito da un numero e poi da uno spazio, dalla
punteggiatura o dalla fine è un prezzo (`costa $5 al mese`, `$10,50`,
`5$ e 10$`), e serve un `$` di chiusura non preceduto da uno spazio e non
seguito da una cifra. Nei blocchi di codice e nel codice in linea niente
formule. Logica in `features/notes/markdown_lite.dart` (`parseInline`,
`parseMathOnly`, `parseMarkdown`), test in `app/test/math_latex_test.dart`.

**Errori**: una formula con un errore di sintassi (o un comando non
supportato) resta scritta così com'è, in rosso, con i suoi delimitatori:
mai un crash.

**Editor degli appunti**: il pulsante **Σ Inserisci formula** apre un campo
LaTeX con i modelli rapidi (frazione, potenza, radice, somma, integrale,
limite, matrice, lettere greche) e l'**anteprima dal vivo**; si sceglie «Nella
riga» o «Su una riga a sé» e la formula entra al cursore (o al posto del
testo selezionato). Se `$…$` si confonderebbe con un prezzo (es. `2 x`) si
usa `\(…\)`.

**AI**: le richieste di riassunti, domande, flashcard e trascrizioni
(`features/notes/ai_prompts.dart`, da usare nell'app dell'AI di riferimento)
chiedono formule in LaTeX tra `$…$` (o `$$…$$` su una riga a sé) e di non
usare il `$` per altro.

Limiti: nell'esportazione in PDF e nel lettore universale (file Markdown
aperti da File) le formule restano in LaTeX, in carattere monospaziato; le
formule non si selezionano né si cercano con «Trova nel testo».
