import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'live_agreement.dart';
import 'recording_meta.dart';

/// Testo dal vivo di un riconoscitore in streaming (Nemotron su desktop):
/// logica pura, senza FFI (test in test/nemotron_live_test.dart con un
/// riconoscitore finto; quello vero di sherpa-onnx è in
/// core/services/nemotron_engine.dart).
///
/// 1. L'audio della registrazione (mono 16 kHz) entra in **un solo flusso**
///    del riconoscitore ([StreamingRecognizer]): ogni pezzo si elabora una
///    volta sola e le parole si aggiungono in fondo al risultato senza
///    cambiare quelle di prima (Nemotron, ricerca greedy).
/// 2. Le parole non ancora definitive sono il **testo provvisorio**
///    ([LiveStep.partial], con i tempi in [LiveStep.partialWords]).
/// 3. Diventano **definitive**, divise in frasi alla punteggiatura
///    ([splitSentences]) con i tempi della registrazione: le frasi già
///    chiuse da un punto appena inizia la parola dopo, tutto il resto dopo
///    una pausa ([commitGap] senza parole nuove), e dopo [maxPending] di
///    parlato senza pause nel punto con la pausa più lunga.
/// 4. Il flusso **non si azzera mai a una pausa**: azzerarlo faceva perdere
///    le prime parole della frase dopo e l'ultima di quella prima (misure
///    del 07/11/2026, in fondo all'aula 37% → 49% di parole sbagliate).
///    Solo dopo [restartAfter] di audio, a una pausa lunga ([restartGap])
///    e con tutto già definitivo, si chiude il flusso (silenzio in coda e
///    fine dell'audio) e se ne apre uno nuovo che riceve prima l'ultimo
///    [preroll] di audio (le sue parole lì si scartano): il risultato del
///    flusso non cresce per tutta la lezione.

/// Risultato del decodificatore: testo, pezzi (token) e istante d'inizio di
/// ogni pezzo in secondi dall'inizio dell'audio decodificato.
class DecodedText {
  const DecodedText(
    this.text, {
    this.tokens = const [],
    this.timestamps = const [],
  });
  final String text;
  final List<String> tokens;
  final List<double> timestamps;
}

/// Riconoscitore in streaming: un flusso alla volta, nella lingua fissata
/// all'apertura.
abstract class StreamingRecognizer {
  /// Flusso nuovo (il precedente si chiude con [close]).
  void open();

  /// Audio nuovo (mono 16 kHz, valori -1…1); decodifica quanto si può.
  /// true se il risultato può essere cambiato.
  bool accept(Float32List samples);

  /// Fine dell'audio del flusso: si decodifica anche l'ultimo pezzo.
  void finish();

  /// Risultato di tutto il flusso: tempi in secondi dal suo inizio.
  DecodedText result();

  /// Libera il flusso.
  void close();
}

/// Riconoscitore dal vivo (Nemotron su desktop, vedi
/// core/services/nemotron_service.dart; finto nei test).
abstract class StreamingLiveEngine {
  String get modelId;

  /// Audio della registrazione da [start] (campioni a 16 kHz). [resume]: il
  /// primo audio del flusso viene dopo un tratto che si recupera
  /// ([StreamingSegmenter.feed]).
  Future<LiveStep> feed(
    int start,
    Float32List samples, {
    bool partial = true,
    bool resume = false,
  });

  /// Fine della registrazione: il flusso decodifica anche l'ultimo audio e
  /// il testo provvisorio diventa definitivo, con tutto il contesto (un
  /// recupero a parte ripartirebbe a freddo proprio sulla prima parola
  /// provvisoria).
  Future<LiveStep> flush();

  /// Trascrive il tratto [start]–[end] di [wav] (tempi della
  /// registrazione): tratti saltati, recuperati dopo il salvataggio.
  Future<List<TranscriptSegment>> transcribeRange(
    File wav,
    Duration start,
    Duration end,
  );

  Future<void> close();
}

/// Esito di un passo: frasi confermate (tempi della registrazione), testo
/// provvisorio ([partial]: null = invariato, vuoto = nessuno), se si sta
/// parlando e fin dove l'audio è definitivo ([stableUntil]: prima di lì
/// tutto è confermato o silenzio).
class LiveStep {
  const LiveStep({
    this.committed = const [],
    this.partial,
    this.partialWords = const [],
    this.speaking = false,
    this.stableUntil = Duration.zero,
    this.took = Duration.zero,
  });
  final List<TranscriptSegment> committed;
  final String? partial;

  /// Parole di [partial] con i tempi della registrazione (dai pezzi del
  /// riconoscitore).
  final List<HypWord> partialWords;
  final bool speaking;
  final Duration stableUntil;

  /// Tempo di calcolo del passo.
  final Duration took;
}

const _rate = 16000;

Duration samplesToDuration(int n) =>
    Duration(microseconds: (n * 1000000 / _rate).round());

int durationToSamples(Duration d) => (d.inMicroseconds * _rate / 1e6).round();

/// Etichette della lingua che il modello può scrivere nel risultato
/// (`<it-IT>`): non sono parole.
final _languageTag = RegExp(r'^\s*<[a-z]{2,3}(-[A-Za-z]{2,4})?>\s*$');

/// Dopo un tratto saltato (PC indietro) o dopo il download del modello le
/// parole che iniziano entro questo tempo dalla ripresa sono del recupero,
/// che ha l'audio intorno, e non del flusso nuovo, che parte a freddo
/// (LiveTranscriber allunga il tratto da recuperare di altrettanto).
///
/// Un flusso a freddo perde o sbaglia le parole del suo primo secondo
/// circa. Misura del 07/11/2026 sulla lezione di 33 minuti, con 120 riprese:
/// - parole che il recupero ha e il flusso a freddo no, oltre quelle che
///   mancano anche a un flusso con 1 s di audio prima: ~41 nei primi 0,3 s,
///   ~40 fra 0,3 e 0,8 s, ~8 fra 0,8 e 1,2 s, ~7 fra 1,2 e 1,6 s, nessuna
///   dopo;
/// - parole doppie al confine (tempi diversi fra i due flussi): nessuna con
///   0,3 s, 8 con 0,8 s, 20 con 1,2 s. Una doppia la toglie l'unione del
///   tratto recuperato con il testo già scritto (LiveTranscriber, con
///   trimJoinRepeats in live_transcript.dart): l'ultima parola recuperata,
///   se inizia nella guardia ed è uguale alla prima del flusso nuovo, iniziata
///   entro 0,8 s da lei, anche se corta; una persa non torna.
const kStreamGapGuard = Duration(milliseconds: 800);

/// Audio letto dopo la fine di un tratto da recuperare: la parola che
/// attraversa la fine resta intera (le parole che iniziano dopo la fine si
/// scartano).
const kStreamRangeTail = Duration(milliseconds: 1500);

/// Audio letto prima di un tratto da recuperare (le sue parole si
/// scartano): un flusso nuovo, a metà del parlato, perde le prime parole.
/// Misura del 07/11/2026 su 120 punti della lezione di 33 minuti: parole fra
/// 0,2 e 3 s dopo l'inizio del tratto diverse da quelle di un flusso con 12 s
/// prima (614 in tutto), mancanti / in più: 157 / 168 con 2 s, 169 / 152 con
/// 3 s, 152 / 126 con 4 s, 155 / 135 con 6 s, 145 / 133 con 8 s. Con 2 s un
/// recupero nella prova con il PC indietro non dava niente per i primi 3,8 s
/// (con 5 s sì).
const kStreamRangeLead = Duration(seconds: 4);

/// Il tratto finale recuperato a fine registrazione (se il flusso non si è
/// potuto svuotare: PC indietro, errore) parte questo tempo prima della
/// prima parola provvisoria: il recupero, con i pezzi da 1,12 s allineati
/// diversamente, può darle un tempo di un passo (80 ms) prima, e la parola
/// si sarebbe scartata. Una parola già definitiva ripetuta lì (anche corta)
/// si toglie quando il tratto recuperato si unisce al testo già scritto
/// (LiveTranscriber, con trimJoinRepeats in live_transcript.dart): la prima
/// parola recuperata, se inizia prima della prima parola provvisoria (in
/// questo margine) ed è uguale all'ultima già definitiva, entro 200 ms dalla
/// fine del suo segmento. Dalla prima parola provvisoria in poi una
/// ripetizione resta.
const kStreamTailSlack = Duration(milliseconds: 120);

/// Un segmento definitivo senza parole dopo (fine del flusso, pausa) finisce
/// questo tempo dopo l'inizio della sua ultima parola (o alla fine
/// dell'audio, se prima).
const kStreamLastWordTail = Duration(milliseconds: 500);

/// Parola ripetuta alla fine della guardia, fra il recupero e il flusso
/// nuovo (LiveTranscriber, trimJoinRepeats): l'ultima parola recuperata è
/// candidata solo se inizia entro [kGuardJoinNear] prima della fine della
/// guardia, e la prima del flusso nuovo deve iniziare entro [kGuardJoinLate]
/// da lei. Misura del 07/11/2026 (120 riprese della lezione di 33 minuti):
/// le 8 doppie avevano la parola recuperata da 0 a 0,16 s prima della fine
/// della guardia e quella del flusso a freddo da 0,16 a 0,48 s dopo di lei.
/// Una ripetizione vera più distante («sì» a 0,3 s nella guardia, «sì» a
/// 0,9 s) resta.
const kGuardJoinNear = Duration(milliseconds: 200);
const kGuardJoinLate = Duration(milliseconds: 500);

/// Passo in più dopo la fine dell'audio del flusso chiuso a un buco: le
/// parole con un tempo prima di qui sono sue ([StreamingSegmenter.feed]),
/// un passo dell'encoder di Nemotron.
const kStreamGapFrame = Duration(milliseconds: 80);

/// Audio in attesa oltre il quale a fine registrazione il flusso non si
/// svuota (LiveTranscriber.flush): il tratto finale si recupera dopo il
/// salvataggio invece di far aspettare il salvataggio.
const kStreamFlushMaxBehind = Duration(seconds: 5);

class StreamingSegmenter {
  StreamingSegmenter(
    this.recognizer, {
    this.commitGap = 1.6,
    this.tailGuard = 2.0,
    this.maxPending = 20,
    this.restartAfter = 120,
    this.restartGap = 3.0,
    this.preroll = 1.0,
  }) : assert(restartGap > tailGuard);

  final StreamingRecognizer recognizer;

  /// Secondi senza parole nuove dopo i quali il testo provvisorio diventa
  /// definitivo. Le parole arrivano fino a ~1,3 s dopo essere dette (pezzi
  /// da 1,12 s di Nemotron): con meno, una frase si spezzerebbe a metà.
  final double commitGap;

  /// Audio in fondo (secondi) che il riconoscitore può non aver ancora
  /// trasformato in parole: le parole arrivano fino a ~1,4 s dopo essere
  /// dette (misurato il 07/11/2026 su una lezione di 33 minuti). Prima di qui
  /// tutto è decodificato: fin dove il testo è definitivo ([LiveStep.stableUntil])
  /// e punto di taglio quando si apre un flusso nuovo.
  final double tailGuard;

  /// Parlato senza pause oltre il quale (secondi) il testo provvisorio si
  /// chiude nel punto con la pausa più lunga.
  final double maxPending;

  /// Audio dello stesso flusso (secondi) dopo il quale, alla prima pausa
  /// lunga ([restartGap] senza parole, più di [tailGuard]), si apre un
  /// flusso nuovo. 0 = mai.
  final double restartAfter;
  final double restartGap;

  /// Audio dato al flusso nuovo prima del punto di taglio (secondi): le sue
  /// parole si scartano, serve solo a non partire «a freddo».
  final double preroll;

  /// Le parole dopo qui (campione della registrazione) si scartano: sono di
  /// chi trascrive l'audio dopo ([keepUntil], recupero di un tratto).
  int? _keepUntil;

  /// Limite di [_keepUntil] solo per la chiusura del flusso in corso.
  int? _keepClose;

  bool _open = false;

  /// Campione della registrazione corrispondente all'inizio del flusso.
  int _origin = 0;

  /// Fine dell'audio ricevuto (campione della registrazione).
  int _fed = 0;

  /// Pezzi del risultato già definitivi (o scartati).
  int _done = 0;

  /// Le parole prima di qui (secondi del flusso) si scartano.
  double _skipBefore = 0;

  /// Fine dell'ultima frase definitiva (campione della registrazione).
  int _lastEnd = 0;

  DecodedText _last = const DecodedText('');
  String _partial = '';

  /// Audio recente (per il [preroll] del flusso nuovo).
  final List<Float32List> _recent = [];
  int _recentLen = 0;

  /// Fine dell'audio ricevuto.
  Duration get fed => samplesToDuration(_fed);

  /// Campione della registrazione dove inizia il flusso in corso (con
  /// l'audio dato prima, [preroll]); già giusto quando il riconoscitore
  /// riceve il primo audio del flusso.
  int get origin => _origin;

  /// Le parole dell'audio prima di [sample] (campione della registrazione)
  /// si scartano: già trascritte altrove (recupero di un tratto con un po'
  /// di audio prima).
  void skipUntil(int sample) {
    _skipSample = sample;
    if (_open) {
      _skipBefore = math.max(_skipBefore, (sample - _origin) / _rate);
    }
  }

  int? _skipSample;

  /// Le parole che iniziano da [sample] in poi (campione della
  /// registrazione) si scartano: l'audio dopo serve solo a finire la parola
  /// che attraversa la fine del tratto.
  void keepUntil(int sample) => _keepUntil = sample;

  /// Audio da [start] (campione della registrazione): se non continua da
  /// dove si era arrivati (tratto saltato perché il PC era indietro) si
  /// chiude il flusso e se ne apre uno nuovo da lì, e le parole dei primi
  /// [kStreamGapGuard] sono del recupero. Con [resume] il primo flusso parte
  /// dopo un tratto che si recupera (modello scaricato a registrazione
  /// iniziata): stessa guardia. Con [partial] falso niente testo
  /// provvisorio (file dopo il salvataggio, recupero dei tratti). Un pezzo
  /// lungo (blocchi da 30 s di un file) si elabora a pezzi da 1 s.
  ///
  /// Ogni parola è di chi ha l'audio in cui inizia: il flusso chiuso al buco
  /// tiene, intere, solo le parole con un tempo prima della fine del suo
  /// audio più un passo (80 ms, [_frame]); quelle dopo (pezzi inventati sul
  /// silenzio aggiunto in coda) sono del recupero, che parte da lì. Il passo
  /// in più: il modello vero può dare a una parola iniziata prima del buco
  /// proprio il tempo della fine dell'audio, e il recupero, che ha l'audio
  /// intero, un tempo prima; senza, la parola si perdeva (120 tagli della
  /// lezione di 33 minuti, 07/11/2026: senza limite 6 parole doppie e
  /// nessuna persa; con il limite alla fine dell'audio 2 doppie e 2 perse;
  /// con il passo in più 3 doppie e nessuna persa).
  LiveStep feed(
    int start,
    Float32List samples, {
    bool partial = true,
    bool resume = false,
  }) {
    final sw = Stopwatch()..start();
    final committed = <TranscriptSegment>[];
    final guarded = start + durationToSamples(kStreamGapGuard);
    if (!_open) {
      _openAt(start, skipUntilAbs: resume ? guarded : null);
    } else if (start != _fed) {
      committed.addAll(_closeStream(keepBefore: _fed + _frame));
      _openAt(start, skipUntilAbs: guarded);
    }
    const slice = _rate;
    for (var i = 0; i < samples.length; i += slice) {
      final end = math.min(i + slice, samples.length);
      final s = i == 0 && end == samples.length
          ? samples
          : Float32List.sublistView(samples, i, end);
      final changed = recognizer.accept(s);
      _fed += s.length;
      _remember(s);
      if (changed) _last = _clean(recognizer.result());
      committed.addAll(_commit(all: false));
      if (_shouldRestart()) committed.addAll(_restart());
    }
    return _step(committed, partial, sw);
  }

  /// Fine dell'audio: il testo provvisorio diventa definitivo.
  LiveStep flush() {
    final sw = Stopwatch()..start();
    final committed = _open ? _closeStream() : <TranscriptSegment>[];
    _partial = '';
    return LiveStep(
      committed: committed,
      partial: '',
      stableUntil: samplesToDuration(_fed),
      took: sw.elapsed,
    );
  }

  /// Libera il flusso (fine della sessione).
  void close() {
    if (_open) recognizer.close();
    _open = false;
  }

  LiveStep _step(
    List<TranscriptSegment> committed,
    bool partial,
    Stopwatch sw,
  ) {
    final d = _last;
    final n = d.tokens.length;
    String? text;
    var words = const <HypWord>[];
    final pending = _done < n;
    if (partial) {
      final t = pending ? _textOf(d, _done, n) : '';
      if (t != _partial || committed.isNotEmpty) {
        text = t;
        _partial = t;
        if (t.isNotEmpty) words = _wordsOf(d, _done, n);
      }
    }
    final silence = _silence();
    return LiveStep(
      committed: committed,
      partial: text,
      partialWords: words,
      speaking: pending || silence < commitGap,
      stableUntil: samplesToDuration(_stable()),
      took: sw.elapsed,
    );
  }

  /// Fin dove l'audio è definitivo: l'inizio della prima parola provvisoria,
  /// altrimenti la fine dell'ultima frase o l'audio già decodificato senza
  /// parole (gli ultimi [tailGuard] secondi possono non esserlo ancora).
  int _stable() {
    final d = _last;
    if (_done < d.tokens.length) {
      return _origin + (_ts(d, _done) * _rate).round();
    }
    return math.max(_lastEnd, _fed - (tailGuard * _rate).round());
  }

  /// Secondi di audio dopo l'ultima parola (dall'inizio del flusso se non
  /// ce ne sono).
  double _silence() {
    final d = _last;
    final now = (_fed - _origin) / _rate;
    if (d.tokens.isEmpty) return now - _skipBefore;
    return now - _ts(d, d.tokens.length - 1);
  }

  /// Flusso nuovo da [start], con [warm] (l'audio subito prima) dato prima;
  /// le parole prima di [skipUntilAbs] (campione della registrazione; di
  /// norma la fine di [warm]) si scartano.
  void _openAt(int start, {Float32List? warm, int? skipUntilAbs}) {
    recognizer.open();
    _open = true;
    final w = warm?.length ?? 0;
    _origin = start - w;
    _fed = start;
    _done = 0;
    _skipBefore = math.max(0, ((skipUntilAbs ?? start) - _origin) / _rate);
    final skip = _skipSample;
    if (skip != null) {
      _skipBefore = math.max(_skipBefore, (skip - _origin) / _rate);
    }
    _last = const DecodedText('');
    if (w > 0) {
      recognizer.accept(warm!);
      _last = _clean(recognizer.result());
    }
  }

  /// Chiude il flusso: audio finito, tutto il testo diventa definitivo
  /// (fino a [keepBefore], campione della registrazione, se c'è).
  List<TranscriptSegment> _closeStream({int? keepBefore}) {
    recognizer.finish();
    _last = _clean(recognizer.result());
    _keepClose = keepBefore;
    final out = _commit(all: true);
    _keepClose = null;
    recognizer.close();
    _open = false;
    return out;
  }

  bool _shouldRestart() =>
      restartAfter > 0 &&
      _done >= _last.tokens.length &&
      (_fed - _origin) / _rate >= restartAfter &&
      _silence() >= restartGap;

  /// Flusso nuovo. Il taglio è [tailGuard] prima della fine dell'audio, in
  /// un tratto già decodificato senza parole ([restartGap] > [tailGuard]):
  /// una parola iniziata dopo il taglio, nell'audio che il vecchio flusso
  /// non aveva ancora trasformato in parole, è del flusso nuovo, che riceve
  /// l'audio da [preroll] prima del taglio e scarta solo le parole prima
  /// del taglio. Così una parola non resta mai divisa fra due flussi.
  List<TranscriptSegment> _restart() {
    final at = _fed;
    final cut = math.max(_lastEnd, _fed - (tailGuard * _rate).round());
    final from = math.max(_origin, cut - (preroll * _rate).round());
    final warm = _tail(at - from);
    final out = _closeStream(keepBefore: cut);
    _openAt(at, warm: warm, skipUntilAbs: cut);
    return out;
  }

  /// Pezzi di [d] da considerare: senza le parole che iniziano dopo i limiti
  /// ([_keepUntil], [_keepClose]). Una parola iniziata prima resta intera,
  /// anche con i pezzi dopo il limite (chi ha l'audio dopo la scarta: è
  /// iniziata nel suo preroll).
  int _limitOf(DecodedText d) {
    final a = _keepUntil, b = _keepClose;
    final keep = a == null ? b : (b == null ? a : math.min(a, b));
    final len = d.tokens.length;
    if (keep == null) return len;
    var n = len;
    while (n > 0 && _origin + _ts(d, n - 1) * _rate >= keep - _eps * _rate) {
      n--;
    }
    while (n > 0 && n < len && !_startsWord(d.tokens[n])) {
      n++;
    }
    return n;
  }

  /// Tolleranza dei confronti con i limiti (secondi): un limite viene da un
  /// tempo arrotondato al campione ([LiveStep.stableUntil]), e il pezzo che
  /// inizia lì deve stare sempre dalla stessa parte (dopo il limite).
  static const _eps = 0.001;

  /// Un passo dell'encoder di Nemotron ([kStreamGapFrame]), in campioni.
  static const _frame = _rate * 8 ~/ 100;

  bool _beforeSkip(double t) => t < _skipBefore - _eps;

  /// Le parole già decise: tutte con [all], altrimenti le frasi chiuse, il
  /// resto dopo una pausa o un tratto troppo lungo.
  List<TranscriptSegment> _commit({required bool all}) {
    final d = _last;
    final n = _limitOf(d);
    // parole nell'audio già trascritto altrove (preroll, recupero)
    while (_done < n &&
        (_beforeSkip(_ts(d, _done)) ||
            (!_startsWord(d.tokens[_done]) && _wasSkipped(d)))) {
      _done++;
    }
    if (_done >= n) return const [];
    var cut = _done;
    if (all || _silence() >= commitGap) {
      cut = n;
    } else {
      // l'ultima frase chiusa da un punto, con la parola dopo già iniziata
      for (var k = n - 1; k > _done; k--) {
        if (_startsWord(d.tokens[k]) && _endsSentence(d.tokens[k - 1])) {
          cut = k;
          break;
        }
      }
      // troppo parlato senza pause: nel punto con la pausa più lunga, lontano
      // dalla fine (le ultime parole possono ancora crescere)
      if (cut == _done && _ts(d, n - 1) - _ts(d, _done) > maxPending) {
        final limit = _ts(d, n - 1) - 2;
        var best = -1.0;
        for (var k = _done + 1; k < n; k++) {
          if (_ts(d, k) > limit) break;
          if (!_startsWord(d.tokens[k])) continue;
          final gap = _ts(d, k) - _ts(d, k - 1);
          if (gap >= best) {
            best = gap;
            cut = k;
          }
        }
      }
    }
    if (cut <= _done) return const [];
    final from = _done;
    _done = cut;
    final t0 = _ts(d, from);
    final start = _origin + (t0 * _rate).round();
    final lastWord = _ts(d, cut - 1) + kStreamLastWordTail.inMicroseconds / 1e6;
    final endSec = cut < n
        ? _ts(d, cut)
        : math.min(lastWord, (_fed - _origin) / _rate);
    final end = math.max(start + 1, _origin + (endSec * _rate).round());
    if (end > _lastEnd) _lastEnd = end;
    final sub = DecodedText(
      _textOf(d, from, cut),
      tokens: d.tokens.sublist(from, cut),
      timestamps: [for (var k = from; k < cut; k++) _ts(d, k) - t0],
    );
    return [
      for (final s in splitSentences(
        sub,
        samplesToDuration(start),
        samplesToDuration(end),
      ))
        if (collapseRepeats(s.text) case final t when t.isNotEmpty)
          // testo cambiato (ripetizioni tolte): l'inizio dell'ultima parola
          // non vale più
          t == s.text ? s : s.copyWith(text: t),
    ];
  }

  /// Il pezzo prima di [_done] è stato scartato (preroll): un pezzo che
  /// continua una parola scartata si scarta anche lui.
  bool _wasSkipped(DecodedText d) =>
      _done > 0 && _beforeSkip(_ts(d, _done - 1));

  String _textOf(DecodedText d, int from, int to) => d.tokens
      .sublist(from, to)
      .join()
      .replaceAll('▁', ' ')
      .replaceAll(_blank, ' ')
      .trim();

  List<HypWord> _wordsOf(DecodedText d, int from, int to) {
    final t0 = _ts(d, from);
    return collapseRepeatedWords(
      wordsOfDecoded(
        DecodedText(
          _textOf(d, from, to),
          tokens: d.tokens.sublist(from, to),
          timestamps: [for (var k = from; k < to; k++) _ts(d, k) - t0],
        ),
        samplesToDuration(_origin + (t0 * _rate).round()),
        samplesToDuration(_fed),
      ),
    );
  }

  /// Tempo (secondi del flusso) del pezzo [k]; i valori non validi valgono
  /// quello del pezzo prima.
  double _ts(DecodedText d, int k) {
    if (k < d.timestamps.length) {
      final t = d.timestamps[k];
      if (t.isFinite) return t;
    }
    return k > 0 ? _ts(d, k - 1) : 0;
  }

  /// Il risultato senza le etichette della lingua e con un tempo per pezzo.
  DecodedText _clean(DecodedText d) {
    if (d.tokens.length != d.timestamps.length) {
      // tempi mancanti: un pezzo per parola, tempi stimati
      final words = wordsOfText(
        d.text.trim(),
        from: Duration.zero,
        to: samplesToDuration(_fed - _origin),
      );
      return DecodedText(
        d.text,
        tokens: [for (final w in words) ' ${w.text}'],
        timestamps: [
          for (final w in words)
            (w.start ?? Duration.zero).inMicroseconds / 1e6,
        ],
      );
    }
    if (!d.tokens.any(_languageTag.hasMatch)) return d;
    final tokens = <String>[];
    final ts = <double>[];
    for (var i = 0; i < d.tokens.length; i++) {
      if (_languageTag.hasMatch(d.tokens[i])) continue;
      tokens.add(d.tokens[i]);
      ts.add(d.timestamps[i]);
    }
    return DecodedText(d.text, tokens: tokens, timestamps: ts);
  }

  void _remember(Float32List s) {
    if (s.isEmpty) return;
    _recent.add(s);
    _recentLen += s.length;
    // il flusso nuovo riceve l'audio da [preroll] prima del taglio, che è
    // [tailGuard] prima della fine
    final keep = ((tailGuard + preroll + 1) * _rate).round();
    while (_recent.length > 1 && _recentLen - _recent.first.length >= keep) {
      _recentLen -= _recent.removeAt(0).length;
    }
  }

  /// Gli ultimi [n] campioni ricevuti.
  Float32List _tail(int n) {
    final take = math.min(n, _recentLen);
    final out = Float32List(take);
    var o = take;
    for (var i = _recent.length - 1; i >= 0 && o > 0; i--) {
      final c = _recent[i];
      final k = math.min(o, c.length);
      out.setRange(o - k, o, c, c.length - k);
      o -= k;
    }
    return out;
  }
}

bool _startsWord(String token) =>
    token.startsWith('▁') || token.startsWith(' ');

bool _endsSentence(String token) => _sentenceEnd.hasMatch(token.trim());

final _sentenceEnd = RegExp(r'[.?!…]$');

/// Divide il testo di un tratto ([start]–[end]) in frasi alla punteggiatura,
/// con i tempi dei pezzi (token) del riconoscitore. Frasi di una o due
/// parole si uniscono alla precedente; senza pezzi si ha una frase sola.
List<TranscriptSegment> splitSentences(
  DecodedText d,
  Duration start,
  Duration end,
) {
  final text = d.text.trim();
  if (text.isEmpty) return const [];
  final tokens = d.tokens;
  final ts = d.timestamps;
  if (tokens.isEmpty || ts.length != tokens.length) {
    return [TranscriptSegment(start, end, text)];
  }
  final out = <TranscriptSegment>[];
  final b = StringBuffer();
  var first = 0;
  void close(int nextIndex) {
    final t = b.toString().replaceAll('▁', ' ').trim();
    b.clear();
    if (t.isEmpty) return;
    final s = start + _secs(ts[first]);
    final e = nextIndex < tokens.length ? start + _secs(ts[nextIndex]) : end;
    // inizio dell'ultima parola: il suo primo pezzo
    var k = nextIndex - 1;
    while (k > first && !_startsWord(tokens[k])) {
      k--;
    }
    final last = start + _secs(ts[k]);
    final words = t.split(RegExp(r'\s+')).length;
    if (out.isNotEmpty && words <= 2) {
      final prev = out.removeLast();
      out.add(
        TranscriptSegment(
          prev.start,
          e,
          '${prev.text} $t',
          lastWordStart: last,
        ),
      );
    } else {
      out.add(TranscriptSegment(s, e < s ? s : e, t, lastWordStart: last));
    }
  }

  for (var i = 0; i < tokens.length; i++) {
    if (b.isEmpty) first = i;
    b.write(tokens[i]);
    final next = i + 1 < tokens.length ? tokens[i + 1] : null;
    // fine frase: punteggiatura e la parola dopo è nuova (o non c'è)
    if (_sentenceEnd.hasMatch(tokens[i].trim()) &&
        (next == null || next.startsWith('▁') || next.startsWith(' '))) {
      close(i + 1);
    }
  }
  close(tokens.length);
  if (out.isEmpty) return [TranscriptSegment(start, end, text)];
  // il primo e l'ultimo pezzo coprono tutto il tratto
  out[0] = out[0].copyWith(start: start);
  return out;
}

/// Tempi del decodificatore (FFI): NaN o infiniti valgono 0 invece di far
/// fallire la frase.
Duration _secs(double s) =>
    s.isFinite ? Duration(microseconds: (s * 1e6).round()) : Duration.zero;

final _blank = RegExp(r'\s+');

/// Parole del testo decodificato [d] (audio da [origin] a [end] della
/// registrazione) con l'inizio di ognuna dai tempi dei pezzi (token): un
/// pezzo che inizia con «▁» (o uno spazio) apre una parola nuova, la
/// punteggiatura resta attaccata alla parola prima. Senza pezzi i tempi si
/// stimano in proporzione ai caratteri.
List<HypWord> wordsOfDecoded(DecodedText d, Duration origin, Duration end) {
  final tokens = d.tokens;
  final ts = d.timestamps;
  if (tokens.isEmpty || ts.length != tokens.length) {
    return wordsOfText(d.text.trim(), from: origin, to: end);
  }
  final texts = <String>[];
  final starts = <Duration>[];
  var space = true;
  for (var i = 0; i < tokens.length; i++) {
    final piece = tokens[i].replaceAll('▁', ' ');
    final clean = piece.trim();
    if (clean.isEmpty) {
      space = true;
      continue;
    }
    if (space || texts.isEmpty || piece.startsWith(' ')) {
      texts.add(clean);
      starts.add(origin + _secs(ts[i]));
    } else {
      texts[texts.length - 1] += clean;
    }
    space = piece.endsWith(' ');
  }
  final expect = d.text.trim().split(_blank).where((w) => w.isNotEmpty);
  if (texts.length != expect.length) {
    return wordsOfText(d.text.trim(), from: origin, to: end);
  }
  return [
    for (var i = 0; i < texts.length; i++)
      HypWord(
        texts[i],
        start: starts[i],
        end: i + 1 < texts.length ? starts[i + 1] : end,
      ),
  ];
}

final _edgePunct = RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true);

/// Parole [keys] da tenere senza le ripetizioni a ciclo del riconoscitore
/// sul rumore («stando stando stando stando stando»): una parola ripetuta di
/// fila 4 volte o più, o un gruppo di 2–6 parole ripetuto 3 volte o più,
/// resta una volta sola (l'ultima, con la sua punteggiatura). «piano
/// piano» e «bene, bene, bene» restano. Per ogni parola tenuta: il suo
/// indice e quello della parola corrispondente nella prima ripetizione
/// (per l'inizio).
List<(int, int)> _withoutLoops(List<String> keys) {
  final out = <(int, int)>[];
  bool same(int a, int b, int n) {
    if (b + n > keys.length) return false;
    for (var j = 0; j < n; j++) {
      if (keys[a + j].isEmpty || keys[a + j] != keys[b + j]) return false;
    }
    return true;
  }

  var i = 0;
  while (i < keys.length) {
    var done = false;
    for (var n = 6; n >= 1; n--) {
      if (i + n > keys.length) continue;
      var r = 1;
      while (same(i, i + r * n, n)) {
        r++;
      }
      if (r >= (n == 1 ? 4 : 3)) {
        for (var j = 0; j < n; j++) {
          out.add((i + (r - 1) * n + j, i + j));
        }
        i += r * n;
        done = true;
        break;
      }
    }
    if (!done) {
      out.add((i, i));
      i++;
    }
  }
  return out;
}

String _key(String w) => w.toLowerCase().replaceAll(_edgePunct, '');

/// [text] senza le parole ripetute a ciclo ([_withoutLoops]).
String collapseRepeats(String text) {
  final w = text.trim().split(_blank).where((x) => x.isNotEmpty).toList();
  final keep = _withoutLoops([for (final x in w) _key(x)]);
  if (keep.length == w.length) return text.trim();
  return [for (final (k, _) in keep) w[k]].join(' ');
}

/// Le parole [words] di un'ipotesi senza le ripetizioni a ciclo: con
/// l'inizio della prima ripetizione e il testo dell'ultima.
List<HypWord> collapseRepeatedWords(List<HypWord> words) {
  final keep = _withoutLoops([for (final w in words) _key(w.text)]);
  if (keep.length == words.length) return words;
  return [
    for (final (k, first) in keep)
      first == k
          ? words[k]
          : HypWord(
              words[k].text,
              start: words[first].start,
              end: words[k].end,
            ),
  ];
}

/// Audio arrivato dal microfono e non ancora passato al riconoscitore
/// (lato interfaccia): si manda tutto insieme quando il riconoscitore è
/// libero. Se resta troppo indietro (PC occupato) si tiene solo l'audio
/// più recente e il tratto saltato si recupera dopo il salvataggio.
class PcmBacklog {
  PcmBacklog({
    this.maxBehind = 30 * _rate,
    this.keepOnDrop = 8 * _rate,
    this.minBatch = _rate ~/ 5,
    this.maxBatch = 4 * _rate,
  });

  /// Audio massimo per passo: un passo del riconoscitore non si interrompe,
  /// e con il PC indietro un passo lungo farebbe aspettare la fine della
  /// registrazione (e il recupero) per tutto il suo calcolo.
  final int maxBatch;

  /// Oltre questo ritardo (campioni) si salta.
  final int maxBehind;

  /// Audio tenuto quando si salta.
  final int keepOnDrop;

  /// Audio minimo da mandare (~0,2 s).
  final int minBatch;

  final List<Float32List> _chunks = [];
  int _start = 0;
  int _length = 0;

  /// Campioni in attesa.
  int get length => _length;

  /// Fine dell'audio ricevuto (campione della registrazione).
  int get end => _start + _length;

  /// Audio dal campione [at]; un buco (pezzi persi) fa ripartire da [at].
  void add(int at, Float32List samples) {
    if (samples.isEmpty) return;
    if (_length == 0 || at != end) {
      if (_length > 0) clear();
      _start = at;
    }
    _chunks.add(samples);
    _length += samples.length;
  }

  void clear() {
    _chunks.clear();
    _start = end;
    _length = 0;
  }

  /// Oltre [maxBehind] di attesa si tolgono i pezzi più vecchi finché ne
  /// restano ~[keepOnDrop]: il tratto tolto (campioni della registrazione),
  /// null se non serviva.
  ({int from, int to})? trim() {
    if (_length <= maxBehind) return null;
    final from = _start;
    while (_chunks.isNotEmpty && _length - _chunks.first.length >= keepOnDrop) {
      final c = _chunks.removeAt(0);
      _length -= c.length;
      _start += c.length;
    }
    return _start > from ? (from: from, to: _start) : null;
  }

  /// Audio da mandare, al massimo [maxBatch] (null se è troppo poco; con
  /// [all] tutto, anche meno di [minBatch], a fine registrazione). [dropped]
  /// è il tratto saltato perché si era troppo indietro (campioni della
  /// registrazione).
  ({int start, Float32List samples, ({int from, int to})? dropped})? take({
    bool all = false,
  }) {
    final dropped = trim();
    if (_length == 0 || (!all && _length < minBatch)) return null;
    final n = all ? _length : math.min(_length, maxBatch);
    final out = Float32List(n);
    var o = 0;
    while (o < n) {
      final c = _chunks.first;
      final k = math.min(c.length, n - o);
      out.setRange(o, o + k, c);
      o += k;
      if (k == c.length) {
        _chunks.removeAt(0);
      } else {
        _chunks[0] = Float32List.sublistView(c, k);
      }
    }
    final start = _start;
    _start += n;
    _length -= n;
    return (start: start, samples: out, dropped: dropped);
  }
}

/// PCM 16 bit mono 16 kHz → valori -1…1 per sherpa-onnx.
Float32List int16ToFloat(Int16List s) {
  final out = Float32List(s.length);
  for (var i = 0; i < s.length; i++) {
    out[i] = s[i] / 32768.0;
  }
  return out;
}
