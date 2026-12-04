import 'dart:math' as math;
import 'dart:typed_data';

import '../../../core/i18n/lang.dart';

/// Guadagno lento sulla copia dell'audio data a Nemotron (PC e Mac): la
/// registrazione salvata non cambia.
///
/// Nemotron regge bene il volume, ma sotto circa -55 dBFS di RMS scrive sempre
/// meno e a -68 dBFS non scrive più niente. Misure del 08/11/2026 sulla
/// lezione di 33 minuti (primi 1336 s), parole sbagliate senza e con questo
/// guadagno: -30 dB 46,4% / 33%, -40 dB 97,9% / 36%.
///
/// - Il livello del parlato è l'80esimo percentile dei blocchi di 20 ms ben
///   sopra il rumore di fondo, negli ultimi 10 s di parlato: le code deboli
///   delle parole non lo tirano giù. Finché resta normale il guadagno non parte
///   e l'audio passa **identico, byte per byte** (si parte sotto [kGainOnDb],
///   si smette sopra [kGainOffDb]): al volume normale non cambia niente. Sulle
///   lezioni di prova il livello non scende mai sotto -33 dBFS (nell'1% del
///   tempo più basso sta a -27).
/// - Il guadagno porta il parlato verso [kGainTargetDb], al massimo
///   [kGainMaxDb], e non alza mai il rumore di fondo oltre [kGainNoiseCeilDb]:
///   il silenzio non si amplifica in parole inventate.
/// - Limitatore: un blocco non supera mai -1 dBFS. Se il blocco è più forte,
///   il guadagno scende subito, senza rampa.
/// - Cresce piano (3 dB/s), con un avvio rapido quando parte, così anche un
///   tratto breve recuperato dopo il salvataggio lo raggiunge.
///
/// Le ore di audio non pesano: solo qualche operazione per campione, sullo
/// stesso thread che già converte l'audio.
const kGainTargetDb = -23.0;
const kGainOnDb = -34.0;
const kGainOffDb = -31.0;
const kGainMaxDb = 30.0;
const kGainNoiseCeilDb = -45.0;

/// Cosa dire se arriva audio ma non compaiono parole ([LiveInputGain.hint]).
enum LiveInputHint {
  /// L'audio arriva a tratti, con molti campioni esattamente a zero: gli
  /// effetti audio del microfono lo stanno tagliando (provato il 08/11/2026 su
  /// un PC con «Effetti predefiniti del dispositivo»: con «Miglioramenti audio»
  /// disattivati il problema sparisce, anche nel Registratore di Windows).
  filtered,

  /// L'audio c'è, a un buon livello, ma non si riconoscono parole.
  unclear,

  /// La voce è troppo bassa anche con il guadagno al massimo.
  quiet,
}

/// Testo del suggerimento nella scheda della trascrizione. La registrazione
/// non ne risente: serve a capire perché il testo non compare.
String liveInputHintText(
  LiveInputHint h, {
  required bool windows,
}) => switch (h) {
  LiveInputHint.filtered when windows => tr(
    'Arriva audio ma tagliato, e non riconosco parole. Può dipendere dagli '
        'effetti audio del microfono: prova a disattivare «Miglioramenti '
        'audio» in Impostazioni → Sistema → Audio → il tuo microfono.',
    'Audio is coming in but it is clipped, and I cannot recognize any words. '
        'It may be caused by the microphone audio effects: try turning off '
        '"Audio enhancements" in Settings → System → Sound → your microphone.',
  ),
  LiveInputHint.filtered => tr(
    'Arriva audio ma tagliato, e non riconosco parole: avvicina il '
        'microfono a chi parla.',
    'Audio is coming in but it is clipped, and I cannot recognize any words: '
        'move the microphone closer to the speaker.',
  ),
  LiveInputHint.unclear => tr(
    'Arriva audio ma non riconosco parole: avvicina il microfono a chi '
        'parla.',
    'Audio is coming in but I cannot recognize any words: move the '
        'microphone closer to the speaker.',
  ),
  LiveInputHint.quiet => tr(
    'La voce arriva molto bassa: avvicina il microfono a chi parla.',
    'The voice is very quiet: move the microphone closer to the speaker.',
  ),
};

class LiveInputGain {
  static const _block = 320;
  static const _rate = 16000;

  /// Parlato (in blocchi) prima di decidere qualcosa: 5 s. Le prime sillabe
  /// sono spesso più basse del resto: con 1 s il guadagno partiva per mezzo
  /// secondo anche su una lezione a volume normale, e bastava a cambiare il
  /// testo fino al flusso nuovo successivo.
  static const _minSpeech = 250.0;

  double? _level;
  double? _floor;
  double _speech = 0;
  bool _on = false;
  bool _reached = false;
  double _g = 0;
  double _applied = 1;

  /// Livello stimato del parlato all'ingresso (dBFS), null se non ce n'è.
  double? get levelDb => _level;

  /// Guadagno attuale (dB).
  double get gainDb => _g;

  // ultimi [_window] secondi, a secondi: per [hint]
  static const _window = 30;
  final _active = Float64List(_window);
  final _speechS = Float64List(_window);
  final _zeros = Float64List(_window);
  final _total = Float64List(_window);
  int _bucket = 0;
  int _inBucket = 0;

  /// [input] (mono, 16 kHz) con il guadagno. Non modifica mai [input]: se il
  /// guadagno è spento restituisce lo stesso oggetto.
  Int16List process(Int16List input) {
    Int16List? out;
    for (var i = 0; i < input.length; i += _block) {
      final end = math.min(i + _block, input.length);
      final len = end - i;
      final frac = len / _block;
      var sum = 0.0;
      var peak = 0;
      var zeros = 0;
      for (var k = i; k < end; k++) {
        final x = input[k];
        sum += x * x;
        final a = x < 0 ? -x : x;
        if (a > peak) peak = a;
        if (x == 0) zeros++;
      }
      var limited = false;
      var r = -120.0;
      var speech = false;
      if (peak > 0) {
        r = _db(math.sqrt(sum / len) / 32768);
        final f = _floor ?? r;
        final fl = _floor = r < f ? f + (r - f) * 0.2 * frac : f + 0.02 * frac;
        speech = r > math.max(fl + 10, -70);
        if (speech) {
          _speech += frac;
          _addSpeech(r);
        }
        final l = _level;
        if (l != null && _speech >= _minSpeech) {
          if (!_on && l < kGainOnDb) {
            _on = true;
            _reached = false;
          } else if (_on && l > kGainOffDb) {
            _on = false;
          }
          var want = _on ? (kGainTargetDb - l).clamp(0.0, kGainMaxDb) : 0.0;
          final room = kGainNoiseCeilDb - fl;
          if (want > room) want = math.max(0.0, room);
          final dt = len / _rate;
          if (want > _g) {
            _g = math.min(want, _g + (_reached ? 3 : 30) * dt);
            if (_g >= want) _reached = true;
          } else {
            _reached = true;
            _g = math.max(want, _g - 30 * dt);
          }
        }
        final top = _db(0.89 * 32768 / peak);
        if (_g > top) {
          _g = math.max(0.0, top);
          limited = true;
        }
      }
      _count(len, r, speech, zeros);
      final next = _g == 0 ? 1.0 : _lin(_g);
      final start = limited ? next : _applied;
      if (start != 1.0 || next != 1.0) {
        final o = out ??= Int16List.fromList(input);
        for (var k = 0; k < len; k++) {
          final gain = start + (next - start) * (k + 1) / len;
          // il limitatore tiene già sotto il massimo
          o[i + k] = (input[i + k] * gain).round().clamp(-32768, 32767);
        }
      }
      _applied = next;
    }
    return out ?? input;
  }

  // ultimi 10 s di parlato: i blocchi in un istogramma a passi di 1 dB
  static const _levelBlocks = 500;
  final _recent = Uint8List(_levelBlocks);
  final _hist = Int32List(121);
  int _recentAt = 0;
  int _recentN = 0;
  int _sinceLevel = 0;

  void _addSpeech(double r) {
    final bin = (-r).round().clamp(0, 120);
    if (_recentN == _levelBlocks) {
      _hist[_recent[_recentAt]]--;
    } else {
      _recentN++;
    }
    _recent[_recentAt] = bin;
    _hist[bin]++;
    _recentAt = (_recentAt + 1) % _levelBlocks;
    if (_level == null || ++_sinceLevel >= 10) {
      _sinceLevel = 0;
      // 80esimo percentile: il 20% dei blocchi più forti è sopra di qui
      var left = (_recentN * 0.2).ceil();
      for (var b = 0; b < _hist.length; b++) {
        left -= _hist[b];
        if (left <= 0) {
          _level = -b.toDouble();
          break;
        }
      }
    }
  }

  void _count(int len, double r, bool speech, int zeros) {
    if (_inBucket + len > _rate) {
      _bucket = (_bucket + 1) % _window;
      _active[_bucket] = 0;
      _speechS[_bucket] = 0;
      _zeros[_bucket] = 0;
      _total[_bucket] = 0;
      _inBucket = 0;
    }
    _inBucket += len;
    final s = len / _rate;
    _total[_bucket] += len;
    _zeros[_bucket] += zeros;
    if (r > -50) _active[_bucket] += s;
    if (speech) _speechS[_bucket] += s;
  }

  static double _sum(Float64List a) => a.fold(0.0, (x, y) => x + y);

  /// Secondi con un segnale ben udibile negli ultimi 30 s.
  double get activeSeconds => _sum(_active);

  /// Secondi di parlato (blocchi ben sopra il rumore di fondo) negli ultimi
  /// 30 s.
  double get speechSeconds => _sum(_speechS);

  /// Quota di campioni esattamente a zero negli ultimi 30 s.
  double get zeroFraction {
    final t = _sum(_total);
    return t == 0 ? 0 : _sum(_zeros) / t;
  }

  /// Perché non compaiono parole da [sinceWords]; null se è tutto normale. Se
  /// non si sente nessuno parlare (pausa, stanza silenziosa, un ventilatore)
  /// non si dice niente.
  ///
  /// Una voce sotto il rumore di fondo qui non si distingue da una pausa: non
  /// conta come parlato e non dà suggerimenti. Una voce riconosciuta come
  /// parlato è almeno 10 dB sopra il fondo, e con il guadagno (che il tetto del
  /// rumore ferma solo sopra -45 dBFS di fondo) arriva ad almeno -35 dBFS: non
  /// resta troppo bassa.
  LiveInputHint? hint(Duration sinceWords) {
    if (sinceWords < const Duration(seconds: 30)) return null;
    final active = activeSeconds;
    final speech = speechSeconds;
    // un filtro forte lascia passare pochi secondi su 30 (registrazione del
    // 08/11/2026 con il telefono davanti al PC: da 3,5 a 7 s udibili, da 5 a
    // 11 s di parlato, il 30-75% dei campioni esattamente a zero). Un microfono
    // che dà zeri nel silenzio, con qualche colpo di tosse, non ci arriva
    if (zeroFraction >= 0.15 && active >= 3 && speech >= 5) {
      return LiveInputHint.filtered;
    }
    if (active >= 10 && speech >= 8) return LiveInputHint.unclear;
    final l = _level;
    if (l != null && l < -66 && speech >= 8) return LiveInputHint.quiet;
    return null;
  }
}

double _db(double x) => x > 0 ? 20 * math.log(x) / math.ln10 : -120;

double _lin(double d) => math.pow(10, d / 20).toDouble();
