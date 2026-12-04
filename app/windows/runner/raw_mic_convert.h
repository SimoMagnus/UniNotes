#ifndef RUNNER_RAW_MIC_CONVERT_H_
#define RUNNER_RAW_MIC_CONVERT_H_

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <numeric>
#include <vector>

// Conversione dell'audio del microfono grezzo (raw_mic_capture.cpp) nel
// formato del registratore: PCM 16 bit, mono, 16 kHz. Nessuna dipendenza da
// Windows: si prova da sola (test/native/raw_mic_native_test.cpp).
//
// - canali: media dei canali, come toMono16k in recorder/wav.dart, salvo i
//   casi di ChannelMixer;
// - frequenza: filtro FIR con finestra di Kaiser (taglio a circa 7,3 kHz). La
//   sola interpolazione lineare di toMono16k ripiegherebbe sul parlato tutto
//   il rumore sopra gli 8 kHz, che con il microfono grezzo nessun effetto
//   toglie più prima;
// - tempo: l'uscita k corrisponde all'istante esatto k * M / L dell'ingresso,
//   calcolato con interi. Nessuna deriva, per quanto duri la registrazione, e
//   il risultato non dipende da come l'audio è diviso in pacchetti. N frame in
//   ingresso danno esattamente ceil(N * L / M) campioni in uscita.
namespace rawmic {

enum class SampleKind { kFloat32, kPcm16, kPcm24, kPcm32 };

struct InputFormat {
  SampleKind kind = SampleKind::kFloat32;
  int channels = 0;
  int rate = 0;
  int bytes_per_frame = 0;  // nBlockAlign
};

inline int BytesPerSample(SampleKind kind) {
  switch (kind) {
    case SampleKind::kPcm16:
      return 2;
    case SampleKind::kPcm24:
      return 3;
    case SampleKind::kFloat32:
    case SampleKind::kPcm32:
      return 4;
  }
  return 4;
}

// Campione da -1..1 a 16 bit (mai oltre i limiti, mai NaN).
inline int16_t ToPcm16(float v) {
  const float s = v * 32768.0f;
  if (s != s) return 0;
  if (s >= 32767.0f) return 32767;
  if (s <= -32768.0f) return -32768;
  return static_cast<int16_t>(std::lrintf(s));
}

// Cosa si è misurato sui canali in tutta la registrazione (per il registro).
constexpr int kMaxAnalyzedChannels = 8;

struct ChannelReport {
  int channels = 0;
  bool analyzed = false;
  // Valore efficace di ogni canale, senza la componente continua (dBFS).
  std::array<double, kMaxAnalyzedChannels> rms_db{};
  // Correlazione col canale 0 nei tratti con segnale: 1 = uguale, -1 = uguale
  // ma invertito, 0 = niente in comune (o nessun tratto con segnale).
  std::array<double, kMaxAnalyzedChannels> correlation{};
  int strongest = -1;            // ultimo canale usato da solo, -1 se mai
  double strongest_seconds = 0;  // secondi con un canale solo invece della media
  uint32_t switches = 0;
  // Ingresso bloccato su un valore costante (StuckInputFilter): tempo con tutti
  // i canali bloccati, e con almeno un canale bloccato.
  double stuck_all_seconds = 0;
  double stuck_any_seconds = 0;
};

// Ingresso bloccato. Con il tasto del microfono del portatile (Fn) lo stream RAW
// non dà silenzio ma un valore fermo al fondo scala, con i bordi rumorosi: misure
// del 08/11/2026 su una registrazione vera, dopo la compressione. All'inizio un
// gradino secco verso +1. Alla fine 10-30 ms a -1 e poi una componente continua
// che si dimezza ogni ~30 ms, ~180 ms in tutto. Il driver con gli effetti lo
// nascondeva; senza, nel file finirebbero fondo scala e scoppi, le barre al
// massimo e un ingresso senza senso per la trascrizione.
//
// Per ogni canale: almeno 60 ms fermi (±2 LSB a 16 bit, o sempre oltre 0,98 dello
// stesso segno) diventano silenzio digitale, con un'uscita in 10 ms prima e un
// silenzio di 60 ms più un rientro di 120 ms dopo, che coprono il bordo finale.
// Il numero di frame non cambia mai: il tempo resta allineato. Per poter
// togliere anche l'inizio, ogni frame esce 70 ms dopo.
//
// Tutto il resto passa identico, campione per campione: una voce saturata non
// resta ferma 60 ms, e sotto gli 8 LSB (-72 dBFS) un valore fermo non si sente e
// non si tocca (gli zeri digitali restano zeri, e l'audio dopo non ha il rientro).
class StuckInputFilter {
 public:
  static constexpr float kLsb = 1.0f / 32768.0f;
  static constexpr float kTolerance = 2 * kLsb;
  static constexpr float kMinLevel = 8 * kLsb;
  static constexpr float kRail = 0.98f;

  StuckInputFilter(int channels, int rate)
      : channels_(channels),
        enabled_(channels >= 1 && channels <= kMaxAnalyzedChannels && rate > 0),
        rate_(rate),
        run_frames_(std::max(rate * 60 / 1000, 1)),
        fade_out_(std::max(rate * 10 / 1000, 1)),
        hold_(std::max(rate * 60 / 1000, 1)),
        fade_in_(std::max(rate * 120 / 1000, 1)),
        capacity_(run_frames_ + fade_out_ + 1) {
    if (enabled_) {
      ring_.resize(static_cast<size_t>(capacity_) * channels_);
      channel_.resize(static_cast<size_t>(channels_));
    }
  }

  // Aggiunge un frame; true se ne esce uno, in [out].
  bool Push(const float* x, float* out) {
    if (!enabled_) {
      std::copy(x, x + channels_, out);
      return true;
    }
    Write(x);
    if (count_ < capacity_) return false;
    Pop(out);
    return true;
  }

  // Un frame ancora dentro, se c'è. Alla fine, o in pausa: quello che viene dopo
  // non è la continuazione di quello che c'era prima.
  bool Flush(float* out) {
    if (!enabled_ || count_ == 0) {
      for (Channel& c : channel_) {
        c.run = 0;
        if (c.active) c.release = hold_ + fade_in_;
        c.active = false;
      }
      return false;
    }
    Pop(out);
    return true;
  }

  double all_seconds() const {
    if (!enabled_) return 0;
    uint64_t least = channel_[0].stuck;
    for (const Channel& c : channel_) least = std::min(least, c.stuck);
    return static_cast<double>(least) / rate_;
  }

  double any_seconds() const {
    if (!enabled_) return 0;
    uint64_t most = 0;
    for (const Channel& c : channel_) most = std::max(most, c.stuck);
    return static_cast<double>(most) / rate_;
  }

 private:
  struct Channel {
    int64_t run = 0;  // frame fermi di fila, fino al più recente
    float low = 0;
    float high = 0;
    bool active = false;  // dentro un tratto bloccato
    int release = 0;      // frame che mancano alla fine del rientro
    uint64_t stuck = 0;
  };

  static bool SameHeld(const Channel& c, float v) {
    const float low = std::min(c.low, v);
    const float high = std::max(c.high, v);
    if (high - low <= kTolerance) return true;
    return low >= kRail || high <= -kRail;
  }

  float* At(int back_from_newest) {
    const int index = (head_ + count_ - 1 - back_from_newest + capacity_) % capacity_;
    return &ring_[static_cast<size_t>(index) * channels_];
  }

  void Write(const float* x) {
    float* slot = &ring_[static_cast<size_t>((head_ + count_) % capacity_) * channels_];
    count_++;
    for (int i = 0; i < channels_; i++) {
      Channel& c = channel_[static_cast<size_t>(i)];
      // oltre il fondo scala conta come fondo scala (a 16 bit è uguale)
      const float v = std::clamp(x[i], -1.0f, 1.0f);
      if (c.run > 0 && SameHeld(c, v)) {
        c.run++;
        c.low = std::min(c.low, v);
        c.high = std::max(c.high, v);
      } else {
        if (c.active) {
          c.active = false;
          c.release = hold_ + fade_in_;
        }
        c.run = 1;
        c.low = c.high = v;
      }
      float s = x[i];
      if (c.active) {
        s = 0;
        c.stuck++;
      } else if (c.release > 0) {
        s = c.release > fade_in_
                ? 0.0f
                : s * (static_cast<float>(fade_in_ - c.release) /
                       static_cast<float>(fade_in_));
        c.release--;
      }
      slot[i] = s;
      const bool heard = std::min(std::abs(c.low), std::abs(c.high)) >= kMinLevel &&
                         (c.low > 0) == (c.high > 0);
      if (!c.active && c.run == run_frames_ && heard) Mark(i, c);
    }
  }

  // Il tratto è confermato ora: i suoi primi frame sono ancora qui dentro.
  void Mark(int i, Channel& c) {
    c.active = true;
    c.release = 0;
    c.stuck += static_cast<uint64_t>(run_frames_);
    for (int back = 0; back < run_frames_; back++) At(back)[i] = 0;
    for (int d = 1; d <= fade_out_ && run_frames_ + d - 1 < count_; d++) {
      At(run_frames_ + d - 1)[i] *=
          static_cast<float>(d) / static_cast<float>(fade_out_ + 1);
    }
  }

  void Pop(float* out) {
    const float* slot = &ring_[static_cast<size_t>(head_) * channels_];
    std::copy(slot, slot + channels_, out);
    head_ = (head_ + 1) % capacity_;
    count_--;
  }

  int channels_;
  bool enabled_;
  int rate_;
  int run_frames_;
  int fade_out_;
  int hold_;
  int fade_in_;
  int capacity_;
  int head_ = 0;
  int count_ = 0;
  std::vector<float> ring_;
  std::vector<Channel> channel_;
};

// Da più canali a uno. Di norma la media. Con il microfono grezzo però gli APO
// del driver non girano più, e su alcuni microfoni interni (Realtek, il
// «inv_dmic» di Linux) un canale è invertito o muto: la media cancellerebbe la
// voce o la abbasserebbe di 6 dB. Se in tratti con segnale un canale è molto
// più basso del più forte, o in opposizione di fase col primo, si usa il
// canale più forte.
//
// - si decide a finestre da 250 ms, contate in frame: il risultato non dipende
//   da come arrivano i pacchetti;
// - solo con segnale (sopra -60 dBFS), senza la componente continua: il rumore
//   di una stanza silenziosa o due offset di segno opposto non decidono niente;
// - 3 finestre di seguito per passare al canale singolo, 8 per tornare alla
//   media: una parola non basta, e la scelta non oscilla;
// - un canale invertito resta invertito anche quando nessuno parla: per tornare
//   alla media serve la prova del contrario (correlazione sopra +0,3 su ogni
//   canale). Il rumore di una pausa, senza niente in comune fra i canali, non
//   conta né per né contro; altrimenti ogni pausa di 2 s riporterebbe alla media
//   e la frase dopo si cancellerebbe per 750 ms. Un canale scelto solo perché
//   l'altro era muto torna alla media appena l'altro ha un livello normale;
// - il cambio è una rampa di 20 ms, senza clic;
// - un canale solo, o canali correlati, restano identici alla semplice media,
//   campione per campione.
class ChannelMixer {
 public:
  static constexpr double kActiveRms = 0.001;       // -60 dBFS
  static constexpr double kFarBelowPower = 0.01;    // 20 dB sotto il più forte
  static constexpr double kInvertedBelow = -0.5;
  static constexpr double kCorrelatedAbove = 0.3;
  static constexpr double kLouderPower = 4.0;       // 6 dB
  static constexpr int kBadWindows = 3;
  static constexpr int kGoodWindows = 8;
  static constexpr int kLouderWindows = 3;

  ChannelMixer(int channels, int rate)
      : channels_(channels),
        rate_(rate),
        analyzed_(channels >= 2 && channels <= kMaxAnalyzedChannels),
        window_(std::max<int64_t>(rate / 4, 1)),
        ramp_(std::max(rate / 50, 1)) {}

  float Mix(const float* x) {
    if (channels_ == 1) return x[0];
    float y;
    if (ramp_left_ > 0) {
      y = 0;
      for (int c = 0; c < std::min(channels_, kMaxAnalyzedChannels); c++) {
        y += weight_[c] * x[c];
        weight_[c] += step_[c];
      }
      if (--ramp_left_ == 0) SetWeights(selected_);
    } else if (selected_ >= 0) {
      y = x[selected_];
    } else {
      float sum = 0;
      for (int c = 0; c < channels_; c++) sum += x[c];
      y = sum / static_cast<float>(channels_);
    }
    if (analyzed_) {
      if (selected_ >= 0) strongest_frames_++;
      const double first = x[0];
      for (int c = 0; c < channels_; c++) {
        const double v = x[c];
        sum_[c] += v;
        power_[c] += v * v;
        cross_[c] += v * first;
      }
      if (++frames_ >= window_) EndWindow();
    }
    return y;
  }

  ChannelReport report() const {
    ChannelReport out;
    out.channels = channels_;
    out.analyzed = analyzed_;
    out.strongest = last_selected_;
    out.switches = switches_;
    out.strongest_seconds =
        rate_ > 0 ? static_cast<double>(strongest_frames_) / rate_ : 0;
    if (!analyzed_) return out;
    for (int c = 0; c < channels_; c++) {
      const double mean_power =
          total_frames_ > 0 ? total_var_[c] / static_cast<double>(total_frames_)
                            : 0;
      out.rms_db[c] = mean_power > 0 ? 10 * std::log10(mean_power) : -120;
      const double d = std::sqrt(active_var_[0] * active_var_[c]);
      out.correlation[c] = d > 0 ? active_cov_[c] / d : 0;
    }
    return out;
  }

 private:
  void SetWeights(int selected) {
    for (int c = 0; c < kMaxAnalyzedChannels; c++) {
      weight_[c] = selected < 0 ? (c < channels_ ? 1.0f / channels_ : 0.0f)
                                : (c == selected ? 1.0f : 0.0f);
      step_[c] = 0;
    }
  }

  void SwitchTo(int selected) {
    // da dove si è adesso (anche a metà di una rampa)
    if (ramp_left_ == 0) SetWeights(selected_);
    std::array<float, kMaxAnalyzedChannels> from = weight_;
    SetWeights(selected);
    for (int c = 0; c < kMaxAnalyzedChannels; c++) {
      step_[c] = (weight_[c] - from[c]) / static_cast<float>(ramp_);
    }
    weight_ = from;
    ramp_left_ = ramp_;
    selected_ = selected;
    if (selected >= 0) last_selected_ = selected;
    switches_++;
    bad_run_ = good_run_ = louder_run_ = 0;
  }

  void EndWindow() {
    const double n = static_cast<double>(frames_);
    std::array<double, kMaxAnalyzedChannels> var{};
    std::array<double, kMaxAnalyzedChannels> cov{};
    int strongest = 0;
    for (int c = 0; c < channels_; c++) {
      var[c] = std::max(0.0, power_[c] - sum_[c] * sum_[c] / n);
      cov[c] = cross_[c] - sum_[c] * sum_[0] / n;
      if (var[c] > var[strongest]) strongest = c;
    }
    total_frames_ += frames_;
    for (int c = 0; c < channels_; c++) total_var_[c] += var[c];
    const bool active = std::sqrt(var[strongest] / n) >= kActiveRms;
    if (active) {
      for (int c = 0; c < channels_; c++) {
        active_var_[c] += var[c];
        active_cov_[c] += cov[c];
      }
      bool far_below = false;
      bool inverted = false;
      bool correlated = true;
      for (int c = 0; c < channels_; c++) {
        if (var[c] < var[strongest] * kFarBelowPower) far_below = true;
        if (c == 0) continue;
        const double d = std::sqrt(var[0] * var[c]);
        const double r = d > 0 ? cov[c] / d : 0;
        if (r < kInvertedBelow) inverted = true;
        if (r <= kCorrelatedAbove) correlated = false;
      }
      Decide(far_below, inverted, correlated, strongest, var);
    }
    frames_ = 0;
    sum_.fill(0);
    power_.fill(0);
    cross_.fill(0);
  }

  void Decide(bool far_below, bool inverted, bool correlated, int strongest,
              const std::array<double, kMaxAnalyzedChannels>& var) {
    const bool bad = far_below || inverted;
    if (selected_ < 0) {
      bad_run_ = bad ? bad_run_ + 1 : 0;
      inverted_seen_ = bad_run_ > 0 && (inverted_seen_ || inverted);
      if (bad_run_ >= kBadWindows) SwitchTo(strongest);
      return;
    }
    inverted_seen_ = inverted_seen_ || inverted;
    if (bad) {
      good_run_ = 0;
    } else if (!inverted_seen_ || correlated) {
      good_run_++;
    }  // altrimenti non dice niente: good_run_ resta dov'è
    if (good_run_ >= kGoodWindows) {
      inverted_seen_ = false;
      SwitchTo(-1);
      return;
    }
    const bool louder =
        strongest != selected_ && var[strongest] > var[selected_] * kLouderPower;
    louder_run_ = louder ? louder_run_ + 1 : 0;
    if (louder_run_ >= kLouderWindows) SwitchTo(strongest);
  }

  int channels_;
  int rate_;
  bool analyzed_;
  int64_t window_;
  int ramp_;
  int selected_ = -1;
  int last_selected_ = -1;
  int ramp_left_ = 0;
  int bad_run_ = 0;
  int good_run_ = 0;
  int louder_run_ = 0;
  bool inverted_seen_ = false;  // la scelta viene da un canale invertito
  uint32_t switches_ = 0;
  int64_t frames_ = 0;
  int64_t total_frames_ = 0;
  uint64_t strongest_frames_ = 0;
  std::array<float, kMaxAnalyzedChannels> weight_{};
  std::array<float, kMaxAnalyzedChannels> step_{};
  std::array<double, kMaxAnalyzedChannels> sum_{};
  std::array<double, kMaxAnalyzedChannels> power_{};
  std::array<double, kMaxAnalyzedChannels> cross_{};
  std::array<double, kMaxAnalyzedChannels> total_var_{};
  std::array<double, kMaxAnalyzedChannels> active_var_{};
  std::array<double, kMaxAnalyzedChannels> active_cov_{};
};

class Mono16kConverter {
 public:
  static constexpr int kOutRate = 16000;

  explicit Mono16kConverter(const InputFormat& format)
      : format_(format),
        stuck_(format.channels, format.rate),
        mixer_(format.channels, format.rate) {
    if (!valid()) return;
    frame_.resize(static_cast<size_t>(format_.channels));
    clean_.resize(static_cast<size_t>(format_.channels));
    const int g = std::gcd(format_.rate, kOutRate);
    l_ = kOutRate / g;
    m_ = format_.rate / g;
    direct_ = l_ == 1 && m_ == 1;
    if (!direct_) BuildTable();
  }

  // Frame compatti: nBlockAlign con riempimento non si indovina.
  bool valid() const {
    return format_.channels > 0 && format_.rate > 0 &&
           format_.bytes_per_frame ==
               format_.channels * BytesPerSample(format_.kind);
  }

  ChannelReport channel_report() const {
    ChannelReport report = mixer_.report();
    report.stuck_all_seconds = stuck_.all_seconds();
    report.stuck_any_seconds = stuck_.any_seconds();
    return report;
  }

  // Ritardo del filtro in frame d'ingresso: quanto resta dentro fino a Finish.
  int half_taps() const { return half_; }

  // Aggiunge [frames] frame del formato d'ingresso; i campioni pronti vanno
  // in fondo a [out]. Senza dati: silenzio della stessa durata.
  void AddFrames(const uint8_t* data, uint64_t frames,
                 std::vector<int16_t>* out) {
    if (!valid()) return;
    if (data == nullptr) {
      AddSilence(frames, out);
      return;
    }
    const int size = BytesPerSample(format_.kind);
    for (uint64_t f = 0; f < frames; f++) {
      const uint8_t* frame =
          data + f * static_cast<uint64_t>(format_.bytes_per_frame);
      for (int c = 0; c < format_.channels; c++) {
        frame_[static_cast<size_t>(c)] =
            ReadSample(frame + static_cast<size_t>(c) * size);
      }
      AddFrame(out);
    }
    Process(out);
  }

  // [frames] frame di silenzio: pacchetti SILENT e buchi nel flusso, per la
  // loro lunghezza esatta.
  void AddSilence(uint64_t frames, std::vector<int16_t>* out) {
    if (!valid()) return;
    constexpr uint64_t kBlock = 4096;
    std::fill(frame_.begin(), frame_.end(), 0.0f);
    while (frames > 0) {
      const uint64_t n = std::min(frames, kBlock);
      for (uint64_t i = 0; i < n; i++) AddFrame(out);
      Process(out);
      frames -= n;
    }
  }

  // Pausa: esce l'audio tenuto per riconoscere un ingresso bloccato, così le
  // ultime parole sono già nel file. Non è la fine: il filtro FIR continua.
  void FlushHeld(std::vector<int16_t>* out) {
    if (!valid()) return;
    while (stuck_.Flush(clean_.data())) Push(mixer_.Mix(clean_.data()), out);
    Process(out);
  }

  // Fine del flusso: esce anche la coda rimasta nei filtri.
  void Finish(std::vector<int16_t>* out) {
    if (!valid() || finished_) return;
    FlushHeld(out);
    finished_ = true;
    if (direct_) return;
    hist_.insert(hist_.end(), static_cast<size_t>(half_), 0.0f);
    Process(out);
  }

 private:
  void AddFrame(std::vector<int16_t>* out) {
    if (stuck_.Push(frame_.data(), clean_.data())) {
      Push(mixer_.Mix(clean_.data()), out);
    }
  }

  float ReadSample(const uint8_t* p) const {
    switch (format_.kind) {
      case SampleKind::kFloat32: {
        float v;
        std::memcpy(&v, p, sizeof(v));
        return std::isfinite(v) ? v : 0.0f;
      }
      case SampleKind::kPcm16: {
        int16_t v;
        std::memcpy(&v, p, sizeof(v));
        return static_cast<float>(v) / 32768.0f;
      }
      case SampleKind::kPcm24: {
        const int32_t v = static_cast<int32_t>(
            static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
            (static_cast<uint32_t>(p[2]) << 16) |
            (static_cast<uint32_t>(p[2] & 0x80 ? 0xFF : 0x00) << 24));
        return static_cast<float>(v) / 8388608.0f;
      }
      case SampleKind::kPcm32: {
        int32_t v;
        std::memcpy(&v, p, sizeof(v));
        return static_cast<float>(static_cast<double>(v) / 2147483648.0);
      }
    }
    return 0.0f;
  }

  void Push(float mono, std::vector<int16_t>* out) {
    if (direct_) {
      out->push_back(ToPcm16(mono));
    } else {
      hist_.push_back(mono);
    }
  }

  static double BesselI0(double x) {
    double sum = 1.0, term = 1.0;
    const double y = x * x / 4.0;
    for (int k = 1; k < 64; k++) {
      term *= y / (static_cast<double>(k) * k);
      sum += term;
      if (term < 1e-12 * sum) break;
    }
    return sum;
  }

  void BuildTable() {
    constexpr double kPi = 3.14159265358979323846;
    constexpr double kBeta = 7.0;
    constexpr int kSideTaps = 24;
    constexpr int64_t kMaxPhases = 1024;
    const double ratio = static_cast<double>(format_.rate) / kOutRate;
    half_ = static_cast<int>(std::ceil(kSideTaps * std::max(1.0, ratio)));
    phases_ = std::min(l_, kMaxPhases);
    const double fc = 0.45625 * std::min(format_.rate, kOutRate);
    const double norm = 2.0 * fc / format_.rate;
    const double i0_beta = BesselI0(kBeta);
    const size_t taps = static_cast<size_t>(half_) * 2;
    table_.resize(static_cast<size_t>(phases_) * taps);
    for (int64_t p = 0; p < phases_; p++) {
      const double frac = static_cast<double>(p) / static_cast<double>(phases_);
      float* row = &table_[static_cast<size_t>(p) * taps];
      double total = 0;
      std::vector<double> h(taps);
      for (size_t j = 0; j < taps; j++) {
        const double t = static_cast<double>(j) - (half_ - 1) - frac;
        const double a = norm * t;
        const double sinc = a == 0.0 ? 1.0 : std::sin(kPi * a) / (kPi * a);
        const double r = t / half_;
        const double w = std::abs(r) >= 1.0
                             ? 0.0
                             : BesselI0(kBeta * std::sqrt(1.0 - r * r)) / i0_beta;
        h[j] = norm * sinc * w;
        total += h[j];
      }
      for (size_t j = 0; j < taps; j++) {
        row[j] = static_cast<float>(h[j] / total);
      }
    }
    // prima del primo campione vero: silenzio
    hist_.assign(static_cast<size_t>(half_), 0.0f);
    base_ = -static_cast<int64_t>(half_);
  }

  void Process(std::vector<int16_t>* out) {
    if (direct_) return;
    const size_t taps = static_cast<size_t>(half_) * 2;
    for (;;) {
      const int64_t scaled = next_out_ * m_;
      const int64_t c = scaled / l_;
      if (c + half_ >= base_ + static_cast<int64_t>(hist_.size())) break;
      const int64_t rem = scaled % l_;
      const int64_t phase = phases_ == l_ ? rem : rem * phases_ / l_;
      const float* h = &table_[static_cast<size_t>(phase) * taps];
      const float* x = &hist_[static_cast<size_t>(c - half_ + 1 - base_)];
      float y = 0;
      for (size_t j = 0; j < taps; j++) y += h[j] * x[j];
      out->push_back(ToPcm16(y));
      next_out_++;
    }
    // il resto non serve più: la storia non cresce con la registrazione
    const int64_t keep = next_out_ * m_ / l_ - half_ + 1;
    if (keep - base_ >= 8192) {
      hist_.erase(hist_.begin(),
                  hist_.begin() + static_cast<std::ptrdiff_t>(keep - base_));
      base_ = keep;
    }
  }

  InputFormat format_;
  StuckInputFilter stuck_;
  ChannelMixer mixer_;
  std::vector<float> frame_;
  std::vector<float> clean_;
  int64_t l_ = 1;
  int64_t m_ = 1;
  int64_t phases_ = 1;
  int half_ = 0;
  bool direct_ = false;
  bool finished_ = false;
  std::vector<float> table_;
  std::vector<float> hist_;
  int64_t base_ = 0;  // indice assoluto di hist_[0]
  int64_t next_out_ = 0;
};

}  // namespace rawmic

#endif  // RUNNER_RAW_MIC_CONVERT_H_
