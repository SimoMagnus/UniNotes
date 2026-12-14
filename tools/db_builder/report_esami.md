# Appelli e insegnamenti: controllo del 06/12/2026

Controllo: `python tools/db_builder/controllo_esami.py --contrib <cartella con contrib/auto>`
(sola lettura; le categorie sono spiegate in cima allo script). Confronto con il commit e
applicazione dei soli appelli sui file del commit: `tools/db_builder/confronto_esami.py`.

## Cause trovate e corrette (nella build e negli adattatori, non a mano)

1. **Stesso codice d'attività in più corsi, appelli di tutti a tutti.** Gli appelli sono per
   codice e per ateneo: un codice presente in più corsi (attività generiche come Sapienza
   AAF1433 «ADE» in 97 corsi, «Prova finale», «Tirocinio», «Lingua inglese», ma anche
   insegnamenti condivisi con un docente per corso) riceveva gli appelli di ogni corso.
   - Fonti con la pagina degli esami del corso (Sapienza, Bologna, Catania): ogni appello porta
     le pagine dei corsi che lo elencano (`pagine`) e la build lo dà solo a quei corsi
     (`build_db.PagineCorsi`).
   - Bacheche Esse3 e simili (una fonte per tutto l'ateneo): un appello che ha i docenti di un
     altro insegnamento con lo stesso codice (in un altro corso) e nessuno di questo resta solo
     all'altro (`build_db.appelli_dei_docenti`; per gli insegnamenti dello stesso corso, cioè i
     canali, solo se a questo resta almeno un appello dei suoi docenti).
2. **Sapienza: codice del vecchio ordinamento.** La pagina del corso elenca spesso l'esame con il
   codice di un ordinamento precedente; l'adattatore lo dava all'insegnamento omonimo solo se il
   suo codice non aveva appelli in nessun corso. Ora vale la pagina del corso stesso.
3. **Bologna: moduli dei corsi integrati.** Il modulo prende gli appelli del corso integrato
   elencati nel sito del suo corso (prima bastava un appello del modulo in un altro corso per
   lasciarlo senza); il codice del corso integrato si ricava anche dal nome.
4. **Abbinamento per nome** (insegnamento senza codice o con un codice diverso da quello della
   bacheca): i docenti si confrontano come persone (nome e cognome), non per una parola in
   comune (bastava «Giuseppe»); tra più codici omonimi si sceglie quello dei suoi docenti e se
   ne prendono solo gli appelli con i suoi docenti.

Tutti i 4.841 appelli aggiunti sono nelle fonti; nessun insegnamento perso; cambiano solo
`esami` e `stato_esami` (gli altri cambiamenti della build, es. citazioni dei libri, non sono
stati applicati).

## Effetti da sapere

- **Tolti 144.480 appelli**: 124.560 futuri (dal 07/12/2026) e 19.919 già passati. Sapienza,
  Bologna e Catania: prima ogni appello conservava solo la prima pagina che lo elencava, quindi
  tra i passati tolti ce ne sono anche di condivisi davvero con il corso (i futuri sono stati
  riletti con tutte le pagine, i passati non si possono rileggere).
- **Insegnamenti rimasti senza appelli**: 2.423 per la regola delle pagine (Sapienza, Bologna,
  Catania: la pagina del loro corso non li elenca) e 1.194 per la regola dei docenti, di cui 508
  avevano appelli con una commissione di più docenti. Qui c'è il caso dubbio: catalogo con docenti
  diversi da corso a corso e un solo appello nella bacheca (es. UniCh L0040 «Letteratura
  serbo-croata I», docente Lazarevic nel piano, appelli solo con Leto, che lo insegna in un altro
  corso).
- Le riletture di Sapienza, Bologna e Catania (con le pagine) sono solo nel contrib/auto del
  worktree; la build va rifatta da lì o rilanciando gli adattatori.

## Casi rimasti (non correggibili senza inventare)

- **C** (insegnamento senza appelli, codice omonimo nella fonte): quasi tutti nomi generici
  (Lingua inglese/francese, Prova finale, Tirocinio, ADE) con molti codici e senza docenti o con
  docenti diversi: la fonte non dice di quale corso sono. Unicatt, Unisa, Unilink, eCampus,
  Sapienza.
- **A_cod** (appello elencato solo sotto un altro codice): per lo più moduli di corsi integrati
  con l'appello del corso integrato (Bologna, Brescia), che è l'esame giusto.
- **Docente non legato**: il docente dell'appello non è tra quelli di nessun insegnamento con
  quel codice (commissione, docente di un'altra coorte, docenti non indicati nel catalogo):
  resta, perché non si può dire di chi è.
- **Esempio UniBas, Biotecnologie** (segnalato): «Biochimica applicata» e «Biotecnologie medico
  diagnostiche» hanno appelli diversi (date e codici diversi), giusti; «Citogenetica» con
  LIOI MARIA BRIGIDA e «Chimica generale» con MARICONDA ANNALUISA sono come nella bacheca Esse3
  (commissione); gli insegnamenti senza appelli non ne hanno nella bacheca né sotto altri nomi.

## Per ateneo (75 atenei con appelli)

«Di altro corso/insegnamento» = DOC_altro + PAG del controllo.

| Ateneo | Appelli prima → dopo | Tolti | Aggiunti | Di altro corso/insegnamento (prima → dopo) | C prima → dopo | A_cod prima → dopo | Docente non legato (resta) |
|---|---|---:|---:|---|---|---|---:|
| uniroma1 | 108818 → 46388 | 64578 | 2148 | 122162 → 126 | 560 → 867 | 219 → 28 | 1522 |
| unibo | 60231 → 33223 | 28838 | 1830 | 41187 → 4 | 176 → 459 | 4299 → 1505 | 7264 |
| uniba | 41572 → 31721 | 9852 | 1 | 9854 → 2 | 81 → 85 | 101 → 91 | 4044 |
| unipd | 37224 → 29519 | 7722 | 17 | 7578 → 0 | 238 → 242 | 14 → 4 | 1149 |
| unife | 29181 → 23244 | 5937 | 0 | 5958 → 21 | 44 → 44 | 0 → 0 | 1744 |
| unipv | 37586 → 32706 | 4882 | 2 | 4882 → 0 | 5 → 5 | 59 → 54 | 735 |
| unipr | 25332 → 22187 | 3145 | 0 | 3145 → 0 | 172 → 176 | 25 → 3 | 1526 |
| unito | 56131 → 53939 | 2193 | 1 | 2266 → 76 | 883 → 886 | 587 → 571 | 2732 |
| univpm | 12690 → 10515 | 2178 | 3 | 2048 → 0 | 28 → 27 | 0 → 0 | 1101 |
| unime | 9033 → 7223 | 1810 | 0 | 1812 → 3 | 91 → 101 | 0 → 0 | 597 |
| uniss | 14656 → 12979 | 1680 | 3 | 1682 → 2 | 197 → 197 | 17 → 16 | 1007 |
| univr | 5569 → 4288 | 1285 | 4 | 1285 → 0 | 54 → 61 | 0 → 0 | 685 |
| unipi | 22454 → 21347 | 1159 | 52 | 1177 → 18 | 725 → 721 | 9 → 7 | 1170 |
| uniud | 16521 → 15634 | 895 | 8 | 928 → 33 | 70 → 72 | 0 → 0 | 438 |
| unisi | 11201 → 10316 | 887 | 2 | 883 → 0 | 10 → 9 | 6 → 2 | 1043 |
| unior | 12561 → 11817 | 744 | 0 | 780 → 36 | 5 → 11 | 0 → 0 | 625 |
| unica | 22419 → 21769 | 681 | 31 | 689 → 8 | 99 → 96 | 35 → 35 | 519 |
| uniparthenope | 6172 → 5537 | 636 | 1 | 642 → 10 | 18 → 19 | 0 → 0 | 176 |
| unibs | 24035 → 23454 | 585 | 4 | 585 → 0 | 266 → 269 | 976 → 975 | 11363 |
| unich | 15071 → 14514 | 575 | 18 | 575 → 0 | 487 → 486 | 3 → 3 | 840 |
| unifi | 17260 → 16846 | 453 | 39 | 450 → 2 | 100 → 105 | 31 → 29 | 652 |
| unict | 5581 → 5294 | 405 | 118 | 435 → 0 | 0 → 0 | 291 → 286 | 127 |
| univaq | 3655 → 3255 | 408 | 8 | 408 → 0 | 78 → 74 | 0 → 0 | 240 |
| unilink | 1826 → 1512 | 318 | 4 | 318 → 0 | 1363 → 1362 | 0 → 0 | 152 |
| unite | 1945 → 1658 | 287 | 0 | 288 → 1 | 2 → 2 | 0 → 0 | 289 |
| uniupo | 10871 → 10640 | 259 | 28 | 259 → 0 | 61 → 56 | 5 → 5 | 270 |
| unige | 22650 → 22501 | 234 | 85 | 234 → 0 | 141 → 124 | 356 → 354 | 849 |
| unisalento | 5464 → 5277 | 209 | 22 | 209 → 0 | 324 → 319 | 0 → 0 | 416 |
| unical | 3482 → 3291 | 195 | 4 | 195 → 0 | 20 → 22 | 0 → 0 | 184 |
| unipg | 9484 → 9297 | 188 | 1 | 188 → 0 | 684 → 685 | 57 → 57 | 1603 |
| unimc | 6224 → 6106 | 120 | 2 | 143 → 23 | 55 → 53 | 1 → 1 | 768 |
| unicampania | 6671 → 6550 | 131 | 10 | 131 → 0 | 498 → 497 | 24 → 20 | 248 |
| unina | 8863 → 8757 | 106 | 0 | 117 → 11 | 199 → 199 | 3 → 3 | 711 |
| unicas | 3170 → 3059 | 112 | 1 | 115 → 3 | 119 → 118 | 0 → 0 | 100 |
| unicam | 5653 → 5565 | 89 | 1 | 89 → 0 | 113 → 112 | 0 → 0 | 222 |
| uninsubria | 7463 → 7376 | 88 | 1 | 88 → 0 | 28 → 27 | 20 → 20 | 20 |
| unicatt | 27213 → 27132 | 81 | 0 | 84 → 3 | 4160 → 4160 | 19 → 19 | 1081 |
| lumsa | 3977 → 3921 | 83 | 27 | 83 → 0 | 43 → 27 | 0 → 0 | 406 |
| uniroma2 | 7700 → 7637 | 82 | 19 | 82 → 0 | 3 → 2 | 61 → 61 | 37 |
| poliba | 1993 → 1919 | 74 | 0 | 74 → 0 | 5 → 5 | 0 → 0 | 158 |
| unitn | 7280 → 7236 | 66 | 22 | 66 → 1 | 138 → 127 | 2 → 2 | 151 |
| unive | 3856 → 3807 | 50 | 1 | 52 → 2 | 24 → 25 | 0 → 0 | 162 |
| unifg | 11531 → 11526 | 23 | 18 | 44 → 21 | 556 → 554 | 1 → 1 | 436 |
| unimore | 7351 → 7342 | 38 | 29 | 38 → 0 | 486 → 482 | 0 → 0 | 322 |
| unirc | 6019 → 5981 | 38 | 0 | 38 → 0 | 52 → 52 | 0 → 0 | 87 |
| unicz | 1737 → 1712 | 26 | 1 | 26 → 0 | 727 → 726 | 0 → 0 | 97 |
| units | 12354 → 12341 | 19 | 6 | 19 → 0 | 223 → 218 | 5 → 5 | 421 |
| unitelma | 5267 → 5260 | 9 | 2 | 18 → 9 | 125 → 123 | 28 → 28 | 140 |
| unibas | 1395 → 1382 | 13 | 0 | 13 → 0 | 98 → 98 | 1 → 1 | 91 |
| iulm | 1800 → 1789 | 11 | 0 | 11 → 0 | 0 → 0 | 0 → 0 | 90 |
| polimi | 12950 → 12948 | 2 | 0 | 9 → 9 | 0 → 0 | 652 → 652 | 719 |
| uniecampus | 1989 → 1990 | 0 | 1 | 8 → 8 | 1216 → 1215 | 0 → 0 | 194 |
| unibg | 11094 → 11096 | 0 | 2 | 3 → 3 | 27 → 26 | 11 → 11 | 814 |
| unisa | 9690 → 9691 | 0 | 1 | 0 → 0 | 1914 → 1913 | 8 → 8 | 579 |
| unimol | 1609 → 1617 | 1 | 9 | 0 → 0 | 698 → 694 | 0 → 0 | 85 |
| unimi | 26664 → 26698 | 0 | 34 | 0 → 0 | 519 → 516 | 22 → 22 | 1711 |
| uniurb | 2234 → 2394 | 0 | 160 | 0 → 0 | 350 → 304 | 0 → 0 | 178 |
| unistrasi | 1126 → 1126 | 0 | 0 | 0 → 0 | 289 → 289 | 0 → 0 | 0 |
| unimarconi | 10788 → 10826 | 0 | 38 | 0 → 0 | 259 → 257 | 0 → 0 | 1099 |
| unimib | 11047 → 11050 | 0 | 3 | 0 → 0 | 176 → 175 | 54 → 54 | 265 |
| unisannio | 3274 → 3274 | 0 | 0 | 0 → 0 | 193 → 193 | 0 → 0 | 70 |
| lum | 662 → 679 | 0 | 17 | 0 → 0 | 191 → 188 | 0 → 0 | 24 |
| unicampus | 1100 → 1100 | 0 | 0 | 0 → 0 | 58 → 58 | 0 → 0 | 0 |
| unisob | 2244 → 2244 | 0 | 0 | 0 → 0 | 50 → 50 | 0 → 0 | 46 |
| unisr | 3542 → 3542 | 0 | 0 | 0 → 0 | 50 → 50 | 0 → 0 | 52 |
| unidav | 108 → 108 | 0 | 0 | 0 → 0 | 38 → 38 | 0 → 0 | 0 |
| unibocconi | 6900 → 6900 | 0 | 0 | 0 → 0 | 9 → 9 | 12 → 12 | 0 |
| unidarc | 74 → 76 | 0 | 2 | 0 → 0 | 15 → 13 | 0 → 0 | 3 |
| liuc | 973 → 973 | 0 | 0 | 0 → 0 | 1 → 1 | 9 → 9 | 0 |
| uninettuno | 843 → 843 | 0 | 0 | 0 → 0 | 10 → 10 | 0 → 0 | 0 |
| unistrapg | 289 → 289 | 0 | 0 | 0 → 0 | 1 → 1 | 0 → 0 | 18 |
| polito | 12813 → 12813 | 0 | 0 | 0 → 0 | 0 → 0 | 0 → 0 | 252 |
| unicusano | 95 → 95 | 0 | 0 | 0 → 0 | 0 → 0 | 0 → 0 | 13 |
| unisg | 369 → 369 | 0 | 0 | 0 → 0 | 0 → 0 | 0 → 0 | 1 |
| univda | 162 → 162 | 0 | 0 | 0 → 0 | 0 → 0 | 0 → 0 | 18 |

## Nome dell'appello e nome dell'insegnamento (07/12/2026)

Richiesta: che il nome di ogni appello (il titolo nella fonte) corrisponda al nome
dell'insegnamento a cui è attaccato. Controllo in sola lettura:
`tools/db_builder/controllo_nomi_appelli.py` (cerca ogni appello del database nella fonte
grezza per data, ora e docenti, sotto qualunque codice).

### Cause trovate e corrette (nella build)

1. **Date vecchie fuse con le nuove.** La build unisce gli appelli nuovi con quelli già nel
   database: una data spostata o tolta dalla fonte restava, e a volte è la data di un altro
   insegnamento. Esempio dell'utente: UniBas LM-9 DIS0253 «Biochimica dei processi metabolici e
   della nutrizione» aveva l'11/12 ore 9, che nella bacheca è solo di SMF0236 «Biochimica»
   (L-2, stesso docente); DIS0253 ha il 17/12. Regola `appelli_ancora_nella_fonte`: via un
   appello futuro che la stessa pagina della fonte, riletta, non elenca più sotto i codici
   dell'insegnamento (la pagina elenca ancora quel codice con altre date e arriva fino a quella
   data) e che a quella data e ora ha sotto un altro codice, con un altro nome e almeno un
   docente in comune. **1.760 appelli tolti.** Una data che manca e basta resta: alcune pagine
   rilette a dicembre sono parziali (bacheca UniSa: 2 date future contro 517 nel database;
   Campania 859 contro 2.270; Perugia, Insubria).
2. **Un codice con più titoli.** Alcuni codici d'attività hanno appelli con nomi diversi
   (UniTo «Iterazione (phil-01/a - Filosofia Teoretica)» con gli appelli di «Iterazione (M-FIL/02
   - Logica e filosofia della scienza)», «Iterazione (M-FIL/04 - Estetica)», ecc.; UniRoma2
   «Drug Analysis» con quelli di «Chimica organica III»; Polito, UniBs). Regola
   `appelli_col_nome`: se la fonte ha sotto quel codice anche appelli col nome
   dell'insegnamento, quelli con un altro nome vanno via, purché ne resti almeno uno col nome
   giusto. Restano i titoli di corso integrato o modulo («(C.I.)», «Mod. B»): stesso esame.
   **1.161 appelli tolti.** Confronto dei nomi (`nomi_simili`) tollerante ad abbreviazioni, CFU e
   refusi (UniTo «CHMICA ORGANICA II»).

Appelli 771.192 → 768.624: 2.913 tolti dalle due regole e 345 aggiunti, tutti presenti nella
fonte (la data vecchia tolta non nasconde più quella nuova dello stesso giorno). Nessun insegnamento perso; 5 insegnamenti restano senza
appelli futuri (UniTo «Iterazione (staa-01/b egittologia)»: la fonte ha sotto STS0654 solo appelli di
altre iterazioni; UniBs A003487 «Controlli automatici»: le date 2027 sono di «Azionamento e
controllo del moto»; UniRoma2 «Drug Analysis»; UniTo FAR0028; UniPr «Produzioni animali»: date di
un'altra docente).

### Casi rimasti (e perché)

- **Stesso codice, un solo titolo diverso (14.174):** modulo con l'esame del corso integrato
  (UniBs 11.954: «Biologia applicata» con «Scienze biomediche della vita»; UniBo «(C.I.)»), traduzioni
  (Bocconi, UniSalento), nomi abbreviati (UniGe, Cattolica). È lo stesso esame: restano.
- **Titolo generico (6.448, UniRoma2):** «Appello II - sessione invernale», non è un nome.
- **Nome diverso rimasti (6.002):** soprattutto codici che la fonte di dicembre non elenca più
  (date di letture precedenti, non verificabili), pagine non rilette o che non elencano più il
  codice, appelli già passati (non si rileggono).
- **Senza titolo confrontabile:** 41.123 appelli passati, 37.945 futuri che la fonte non ha più
  (pagine parziali), 18.337 di fonti senza titoli (Polimi, LUM, UniCt).

### La regola dei docenti del 06/12 e i nomi

La regola `appelli_dei_docenti` (giro del 06/12) ha tolto 50.449 appelli fuori da Sapienza,
Bologna e Catania: per 45.238 il titolo nella fonte è il nome dell'insegnamento (38.865 futuri).
Sono gli appelli di un altro canale o di un altro corso con lo stesso codice e un altro docente
(es. UniBa 002127 «Diritto penale»: in ogni corso il suo docente); restano all'insegnamento con
quel docente. 1.068 insegnamenti sono rimasti senza appelli per questo. Tenuta: decisione
dell'utente del 14/12/2026.

### Per ateneo

| Ateneo | Nome diverso prima | Tolti: data di un altro insegnamento | Tolti: titolo di un altro insegnamento | Nome diverso rimasti | Stesso codice, un solo titolo diverso: restano |
|---|---|---|---|---|---|
| unibs | 451 | 331 | 115 | 89 | 11954 |
| unibo | 2531 | 289 | 161 | 2175 | 1557 |
| unito | 2035 | 279 | 691 | 1145 | 41 |
| uniba | 581 | 75 | 0 | 532 | 0 |
| unipd | 201 | 98 | 5 | 147 | 153 |
| unifi | 341 | 18 | 0 | 324 | 0 |
| unipr | 263 | 11 | 14 | 238 | 0 |
| uniroma1 | 250 | 253 | 0 | 67 | 0 |
| unimi | 202 | 18 | 0 | 184 | 0 |
| unibocconi | 0 | 0 | 0 | 0 | 198 |
| unicampania | 125 | 2 | 0 | 123 | 49 |
| unige | 152 | 59 | 16 | 84 | 18 |
| unitelma | 167 | 0 | 0 | 167 | 0 |
| unicatt | 100 | 0 | 0 | 100 | 63 |
| polito | 17 | 0 | 142 | 11 | 93 |
| unipv | 105 | 25 | 0 | 87 | 0 |
| unisalento | 64 | 0 | 0 | 64 | 25 |
| uniupo | 65 | 6 | 0 | 59 | 0 |
| unich | 57 | 30 | 0 | 32 | 0 |
| unica | 42 | 23 | 0 | 28 | 13 |
| uniss | 49 | 34 | 0 | 20 | 0 |
| unical | 42 | 0 | 0 | 42 | 0 |
| unibg | 37 | 29 | 0 | 14 | 0 |
| unimib | 33 | 36 | 2 | 33 | 0 |
| unipi | 32 | 26 | 1 | 5 | 0 |
| unina | 31 | 0 | 0 | 31 | 0 |
| uniparthenope | 29 | 7 | 0 | 22 | 0 |
| unisa | 29 | 12 | 0 | 22 | 0 |
| unisi | 27 | 12 | 0 | 22 | 0 |
| unimc | 26 | 21 | 0 | 6 | 0 |
| units | 25 | 23 | 0 | 2 | 0 |
| unibas | 24 | 2 | 0 | 23 | 0 |
| unifg | 18 | 1 | 0 | 17 | 0 |
| uniroma2 | 9 | 0 | 6 | 3 | 8 |
| unicas | 13 | 9 | 0 | 4 | 0 |
| unimore | 13 | 6 | 0 | 11 | 0 |
| unive | 12 | 0 | 0 | 12 | 0 |
| unipg | 11 | 12 | 0 | 8 | 0 |
| unime | 9 | 0 | 0 | 9 | 0 |
| unisob | 8 | 0 | 0 | 8 | 0 |
| unitn | 8 | 0 | 8 | 0 | 0 |
| univpm | 8 | 0 | 0 | 8 | 0 |
| unimarconi | 4 | 0 | 0 | 4 | 0 |
| unirc | 4 | 4 | 0 | 0 | 0 |
| uniurb | 4 | 0 | 0 | 4 | 0 |
| lum | 3 | 0 | 0 | 3 | 0 |
| unife | 3 | 2 | 0 | 1 | 0 |
| unicam | 2 | 0 | 0 | 2 | 0 |
| unistrapg | 0 | 0 | 0 | 0 | 2 |
| unistrasi | 2 | 0 | 0 | 2 | 0 |
| unite | 2 | 0 | 0 | 2 | 0 |
| univda | 2 | 0 | 0 | 2 | 0 |
| univr | 2 | 2 | 0 | 2 | 0 |
| unilink | 1 | 0 | 0 | 1 | 0 |
| uniud | 1 | 0 | 0 | 1 | 0 |
| unisr | 0 | 5 | 0 | 0 | 0 |
