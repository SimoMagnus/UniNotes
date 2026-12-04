// Prova del codice nativo del microfono grezzo, compilata ed eseguita da
// test/raw_mic_native_test.dart (o a mano: vedi lì).
//
// Di norma prova solo la conversione: il microfono NON si apre. La cattura
// vera parte solo con la variabile d'ambiente UNINOTES_TEST_MIC=1.

#include <windows.h>

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <random>
#include <vector>

#include "raw_mic_capture.h"
#include "raw_mic_convert.h"
#include "raw_mic_packets.h"

using rawmic::ChannelMixer;
using rawmic::ChannelReport;
using rawmic::InputFormat;
using rawmic::Mono16kConverter;
using rawmic::PacketPlan;
using rawmic::PacketTimeline;
using rawmic::PollWatch;
using rawmic::SampleKind;

// La dichiarazione locale deve coincidere con quella dell'SDK, dove c'è.
#ifdef __IAudioEffectsManager_INTERFACE_DEFINED__
static_assert(sizeof(AUDIO_EFFECT) == sizeof(rawmic::AudioEffectEntry));
static_assert(AUDIO_EFFECT_STATE_ON == rawmic::kAudioEffectStateOn);
#endif

namespace {

constexpr double kPi = 3.14159265358979323846;
int failures = 0;

void Check(bool ok, const char* what) {
  std::printf("%s %s\n", ok ? "ok  " : "FAIL", what);
  if (!ok) failures++;
}

std::vector<uint8_t> FloatStereoTone(int rate, double hz, double amp,
                                     size_t frames) {
  std::vector<uint8_t> out(frames * 8);
  for (size_t i = 0; i < frames; i++) {
    const float v = static_cast<float>(
        amp * std::sin(2 * kPi * hz * static_cast<double>(i) / rate));
    std::memcpy(&out[i * 8], &v, 4);
    std::memcpy(&out[i * 8 + 4], &v, 4);
  }
  return out;
}

InputFormat FloatStereo(int rate) {
  InputFormat f;
  f.kind = SampleKind::kFloat32;
  f.channels = 2;
  f.rate = rate;
  f.bytes_per_frame = 8;
  return f;
}

double RmsDb(const std::vector<int16_t>& s, size_t from, size_t to) {
  double sum = 0;
  for (size_t i = from; i < to; i++) {
    sum += static_cast<double>(s[i]) * s[i];
  }
  const double rms = std::sqrt(sum / static_cast<double>(to - from)) / 32768.0;
  return rms > 0 ? 20 * std::log10(rms) : -200;
}

std::vector<int16_t> Convert(const InputFormat& f,
                             const std::vector<uint8_t>& data) {
  Mono16kConverter c(f);
  std::vector<int16_t> out;
  c.AddFrames(data.data(), data.size() / f.bytes_per_frame, &out);
  c.Finish(&out);
  return out;
}

void TestChunking() {
  for (const int rate : {48000, 44100, 96000, 192000, 22050, 11025, 8000}) {
    const auto f = FloatStereo(rate);
    const auto data = FloatStereoTone(rate, 440, 0.3, rate * 3 + 17);
    const auto whole = Convert(f, data);
    std::mt19937 rng(static_cast<unsigned>(rate));
    Mono16kConverter c(f);
    std::vector<int16_t> pieces;
    size_t at = 0;
    const size_t frames = data.size() / 8;
    while (at < frames) {
      const size_t n =
          std::min<size_t>(1 + rng() % 2000, frames - at);
      c.AddFrames(&data[at * 8], n, &pieces);
      at += n;
    }
    c.Finish(&pieces);
    Check(pieces == whole, "stesso risultato con qualunque divisione in pacchetti");
  }
}

void TestExactCount() {
  struct Case {
    int rate;
    int64_t l;
    int64_t m;
  };
  for (const Case k : {Case{48000, 1, 3}, Case{44100, 160, 441},
                       Case{96000, 1, 6}, Case{192000, 1, 12},
                       Case{32000, 1, 2}, Case{11025, 640, 441},
                       Case{8000, 2, 1}, Case{16000, 1, 1}}) {
    bool ok = true;
    for (const int64_t n : {int64_t{0}, int64_t{1}, int64_t{2}, int64_t{441},
                            int64_t{1000}, int64_t{48001}, int64_t{123457}}) {
      Mono16kConverter c(FloatStereo(k.rate));
      std::vector<int16_t> out;
      c.AddSilence(static_cast<uint64_t>(n), &out);
      c.Finish(&out);
      const int64_t want = (n * k.l + k.m - 1) / k.m;
      ok = ok && static_cast<int64_t>(out.size()) == want;
    }
    Check(ok, "N frame danno esattamente ceil(N * L / M) campioni");
  }
  // due ore: nessuna deriva né memoria che cresce
  Mono16kConverter c(FloatStereo(44100));
  std::vector<int16_t> out;
  int64_t produced = 0;
  const int64_t blocks = 2 * 3600 * 100;
  for (int64_t i = 0; i < blocks; i++) {
    c.AddSilence(441, &out);
    produced += static_cast<int64_t>(out.size());
    out.clear();
  }
  c.Finish(&out);
  produced += static_cast<int64_t>(out.size());
  Check(produced == 2LL * 3600 * 16000, "due ore a 44,1 kHz: durata esatta");
}

void TestLowRates() {
  // sotto i 16 kHz: niente perdite né immagini sopra la frequenza d'ingresso
  for (const int rate : {11025, 8000}) {
    const auto f = FloatStereo(rate);
    const auto out = Convert(f, FloatStereoTone(rate, 1000, 0.5, rate * 2));
    const double db = RmsDb(out, 2000, out.size() - 2000);
    Check(std::abs(db + 9.03) < 0.1, "frequenza bassa, 1 kHz: livello invariato");
  }
  const auto out =
      Convert(FloatStereo(11025), FloatStereoTone(11025, 3000, 0.5, 11025 * 2));
  const double db = RmsDb(out, 2000, out.size() - 2000);
  Check(std::abs(db + 9.03) < 0.5, "11,025 kHz, 3 kHz: livello invariato");
}

void TestTones() {
  for (const int rate : {48000, 44100, 96000, 192000}) {
    const auto f = FloatStereo(rate);
    {
      const auto out = Convert(f, FloatStereoTone(rate, 1000, 0.5, rate * 2));
      // 0,5 di ampiezza = -9,03 dBFS di valore efficace
      const double db = RmsDb(out, 2000, out.size() - 2000);
      Check(std::abs(db + 9.03) < 0.1, "1 kHz nella banda: livello invariato");
    }
    {
      const auto out = Convert(f, FloatStereoTone(rate, 6000, 0.5, rate * 2));
      const double db = RmsDb(out, 2000, out.size() - 2000);
      Check(std::abs(db + 9.03) < 0.5, "6 kHz nella banda: livello invariato");
    }
    for (const double hz : {9000.0, 12000.0, 15000.0}) {
      const auto out = Convert(f, FloatStereoTone(rate, hz, 0.5, rate * 2));
      const double db = RmsDb(out, 2000, out.size() - 2000);
      Check(db < -60, "sopra gli 8 kHz: non ripiega sul parlato (sotto -60 dBFS)");
    }
  }
}

void TestAlignment() {
  // un clic resta allo stesso istante: il filtro non ritarda il tempo
  const int rate = 48000;
  std::vector<uint8_t> data(static_cast<size_t>(rate) * 8);
  const size_t at = 30000;
  const float one = 0.9f;
  std::memcpy(&data[at * 8], &one, 4);
  std::memcpy(&data[at * 8 + 4], &one, 4);
  const auto out = Convert(FloatStereo(rate), data);
  size_t peak = 0;
  for (size_t i = 0; i < out.size(); i++) {
    if (std::abs(out[i]) > std::abs(out[peak])) peak = i;
  }
  Check(peak == at / 3, "un clic resta al suo istante (nessun ritardo del filtro)");
}

void TestFormats() {
  {
    // 16 kHz mono a 16 bit: byte per byte
    InputFormat f;
    f.kind = SampleKind::kPcm16;
    f.channels = 1;
    f.rate = 16000;
    f.bytes_per_frame = 2;
    std::vector<int16_t> in = {0, 1, -1, 32767, -32768, 1234, -4321};
    std::vector<uint8_t> bytes(in.size() * 2);
    std::memcpy(bytes.data(), in.data(), bytes.size());
    Check(Convert(f, bytes) == in, "16 kHz mono a 16 bit: passa identico");
  }
  {
    // 24 bit a 16 kHz, due canali: media e segno
    InputFormat f;
    f.kind = SampleKind::kPcm24;
    f.channels = 2;
    f.rate = 16000;
    f.bytes_per_frame = 6;
    const std::vector<uint8_t> bytes = {
        0x00, 0x00, 0x40, /* +0,5 */ 0x00, 0x00, 0x40, /* +0,5 */
        0x00, 0x00, 0xC0, /* -0,5 */ 0x00, 0x00, 0xC0, /* -0,5 */
        0x00, 0x00, 0x40, /* +0,5 */ 0x00, 0x00, 0xC0, /* -0,5 */
    };
    const std::vector<int16_t> want = {16384, -16384, 0};
    Check(Convert(f, bytes) == want, "24 bit, due canali: media e segno giusti");
  }
  {
    // 32 bit in un contenitore da 32
    InputFormat f;
    f.kind = SampleKind::kPcm32;
    f.channels = 1;
    f.rate = 16000;
    f.bytes_per_frame = 4;
    const std::vector<int32_t> in = {0x40000000, -0x40000000};
    std::vector<uint8_t> bytes(8);
    std::memcpy(bytes.data(), in.data(), 8);
    const std::vector<int16_t> want = {16384, -16384};
    Check(Convert(f, bytes) == want, "32 bit interi");
  }
  {
    // float oltre i limiti e NaN: mai fuori scala né rumore
    InputFormat f;
    f.kind = SampleKind::kFloat32;
    f.channels = 1;
    f.rate = 16000;
    f.bytes_per_frame = 4;
    const float nan = std::nanf("");
    const float inf = HUGE_VALF;
    const std::vector<float> in = {2.0f, -2.0f, nan, inf, 0.25f};
    std::vector<uint8_t> bytes(in.size() * 4);
    std::memcpy(bytes.data(), in.data(), bytes.size());
    const std::vector<int16_t> want = {32767, -32768, 0, 0, 8192};
    Check(Convert(f, bytes) == want, "float oltre i limiti e NaN");
  }
  {
    // quattro canali
    InputFormat f;
    f.kind = SampleKind::kFloat32;
    f.channels = 4;
    f.rate = 16000;
    f.bytes_per_frame = 16;
    const std::vector<float> in = {0.5f, 0.5f, 0.0f, 0.0f};
    std::vector<uint8_t> bytes(16);
    std::memcpy(bytes.data(), in.data(), 16);
    const std::vector<int16_t> want = {8192};
    Check(Convert(f, bytes) == want, "quattro canali: media");
  }
  {
    InputFormat f;
    f.kind = SampleKind::kPcm16;
    f.channels = 0;
    f.rate = 48000;
    f.bytes_per_frame = 2;
    Check(!Mono16kConverter(f).valid(), "formato non valido riconosciuto");
    f.channels = 2;
    f.bytes_per_frame = 2;
    Check(!Mono16kConverter(f).valid(), "nBlockAlign troppo piccolo riconosciuto");
    f.bytes_per_frame = 6;
    Check(!Mono16kConverter(f).valid(), "nBlockAlign con riempimento riconosciuto");
  }
  {
    // pacchetto non SILENT senza dati: il tempo non si sposta
    Mono16kConverter c(FloatStereo(48000));
    std::vector<int16_t> out;
    c.AddFrames(nullptr, 4800, &out);
    c.Finish(&out);
    bool zero = true;
    for (const int16_t v : out) zero = zero && v == 0;
    Check(out.size() == 1600 && zero, "pacchetto senza dati: silenzio, durata giusta");
  }
}

WAVEFORMATEX Plain(WORD tag, WORD channels, DWORD rate, WORD bits) {
  WAVEFORMATEX wf = {};
  wf.wFormatTag = tag;
  wf.nChannels = channels;
  wf.nSamplesPerSec = rate;
  wf.wBitsPerSample = bits;
  wf.nBlockAlign = static_cast<WORD>(channels * bits / 8);
  wf.nAvgBytesPerSec = rate * wf.nBlockAlign;
  return wf;
}

WAVEFORMATEXTENSIBLE Extensible(GUID sub, WORD channels, DWORD rate, WORD bits,
                                WORD valid) {
  WAVEFORMATEXTENSIBLE e = {};
  e.Format = Plain(WAVE_FORMAT_EXTENSIBLE, channels, rate, bits);
  e.Format.cbSize = sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX);
  e.Samples.wValidBitsPerSample = valid;
  e.SubFormat = sub;
  return e;
}

void TestParseFormat() {
  InputFormat f;
  int bits = 0;
  bool is_float = false;
  auto ext = Extensible(KSDATAFORMAT_SUBTYPE_IEEE_FLOAT, 2, 48000, 32, 32);
  Check(rawmic::ParseWaveFormat(&ext.Format, &f, &bits, &is_float) &&
            f.kind == SampleKind::kFloat32 && f.channels == 2 &&
            f.rate == 48000 && f.bytes_per_frame == 8 && is_float,
        "formato tipico: float 32 esteso");
  ext = Extensible(KSDATAFORMAT_SUBTYPE_PCM, 4, 16000, 32, 24);
  Check(rawmic::ParseWaveFormat(&ext.Format, &f, &bits, &is_float) &&
            f.kind == SampleKind::kPcm32 && !is_float && f.channels == 4,
        "24 bit validi in un contenitore da 32");
  ext = Extensible(KSDATAFORMAT_SUBTYPE_PCM, 2, 44100, 24, 24);
  Check(rawmic::ParseWaveFormat(&ext.Format, &f, &bits, &is_float) &&
            f.kind == SampleKind::kPcm24 && f.bytes_per_frame == 6,
        "24 bit compatti");
  auto plain = Plain(WAVE_FORMAT_PCM, 1, 16000, 16);
  Check(rawmic::ParseWaveFormat(&plain, &f, &bits, &is_float) &&
            f.kind == SampleKind::kPcm16,
        "PCM 16 semplice");
  plain = Plain(WAVE_FORMAT_IEEE_FLOAT, 1, 48000, 32);
  Check(rawmic::ParseWaveFormat(&plain, &f, &bits, &is_float) &&
            f.kind == SampleKind::kFloat32,
        "float 32 semplice");
  plain = Plain(WAVE_FORMAT_PCM, 2, 48000, 8);
  Check(!rawmic::ParseWaveFormat(&plain, &f, &bits, &is_float), "8 bit rifiutati");
  plain = Plain(WAVE_FORMAT_IEEE_FLOAT, 2, 48000, 64);
  Check(!rawmic::ParseWaveFormat(&plain, &f, &bits, &is_float), "float 64 rifiutati");
  plain = Plain(WAVE_FORMAT_PCM, 2, 48000, 16);
  plain.nBlockAlign = 8;
  Check(!rawmic::ParseWaveFormat(&plain, &f, &bits, &is_float),
        "nBlockAlign con riempimento rifiutato: si usa record");
  plain = Plain(WAVE_FORMAT_PCM, 0, 48000, 16);
  Check(!rawmic::ParseWaveFormat(&plain, &f, &bits, &is_float), "zero canali rifiutati");
  ext = Extensible(KSDATAFORMAT_SUBTYPE_ALAW, 2, 48000, 16, 16);
  Check(!rawmic::ParseWaveFormat(&ext.Format, &f, &bits, &is_float),
        "sottotipo sconosciuto rifiutato");
}

void TestTimeline() {
  const DWORD kGlitch = AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY;
  {
    PacketTimeline t(48000);
    // il primo pacchetto dopo Start ha spesso il flag: non è una perdita
    PacketPlan p = t.OnPacket(480, kGlitch, 5000, true);
    Check(!p.discontinuity && p.gap_frames == 0, "primo pacchetto: nessun buco");
    p = t.OnPacket(480, 0, 5480, true);
    Check(!p.discontinuity && p.gap_frames == 0, "pacchetti di fila: nessun buco");
    p = t.OnPacket(480, kGlitch, 6960, true);
    Check(p.discontinuity && p.gap_frames == 1000, "buco: frame persi esatti");
    p = t.OnPacket(480, 0, 7440, true);
    Check(p.gap_frames == 0, "dopo il buco si riparte dalla posizione vera");
    p = t.OnPacket(480, 0, 9000, true);
    Check(p.gap_frames == 0, "salto senza il flag: nessun silenzio inventato");
  }
  {
    PacketTimeline t(48000);
    t.OnPacket(480, 0, 0, true);
    const PacketPlan p = t.OnPacket(480, kGlitch, 480 + 10 * 48000 + 1, true);
    Check(p.discontinuity && p.gap_frames == 0, "oltre 10 s: posizione non affidabile");
    PacketTimeline u(48000);
    u.OnPacket(480, 0, 0, true);
    const PacketPlan q = u.OnPacket(480, kGlitch, 480 + 10 * 48000, true);
    Check(q.gap_frames == 10 * 48000, "fino a 10 s: si riempie");
  }
  {
    PacketTimeline t(48000);
    t.OnPacket(480, 0, 0, true);
    PacketPlan p =
        t.OnPacket(480, kGlitch | AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR, 90000, true);
    Check(p.discontinuity && p.gap_frames == 0, "posizione non valida: nessun silenzio");
    p = t.OnPacket(480, kGlitch, 960, true);
    Check(p.gap_frames == 0, "la posizione va avanti anche senza timestamp");
    PacketTimeline u(48000);
    u.OnPacket(480, 0, 5000, true);
    p = u.OnPacket(480, kGlitch, 100, true);
    Check(p.discontinuity && p.gap_frames == 0, "posizione indietro: nessun silenzio");
  }
  {
    PacketTimeline t(48000);
    t.OnPacket(480, 0, 0, true);
    t.Restart();
    const PacketPlan p = t.OnPacket(480, kGlitch, 480000, true);
    Check(!p.discontinuity && p.gap_frames == 0, "la pausa non è un buco");
  }
  {
    PacketTimeline t(48000);
    Check(t.OnPacket(480, AUDCLNT_BUFFERFLAGS_SILENT, 0, true).silent, "SILENT");
    Check(t.OnPacket(480, 0, 480, false).silent, "senza dati: silenzio");
    Check(!t.OnPacket(480, 0, 960, true).silent, "con dati: audio");
  }
}

void TestPollWatch() {
  // lo stream che non consegna niente si riconosce; un pacchetto silenzioso
  // conta come pacchetto (Reset), quindi non è un guasto
  PollWatch gate(rawmic::kFirstPacketPolls);
  int polls = 1;
  while (!gate.Empty()) polls++;
  Check(polls == rawmic::kFirstPacketPolls, "primo pacchetto: limite esatto");
  Check(polls * static_cast<int>(rawmic::kPollMs) == 2000, "primo pacchetto: 2 s");
  PollWatch stall(rawmic::kStallPolls);
  bool fired = false;
  for (int i = 0; i < 10 * rawmic::kStallPolls; i++) {
    if (i % (rawmic::kStallPolls - 1) == 0) stall.Reset();
    fired = fired || stall.Empty();
  }
  Check(!fired, "pacchetti che arrivano, anche radi: nessun allarme");
  stall.Reset();
  polls = 1;
  while (!stall.Empty()) polls++;
  Check(polls * static_cast<int>(rawmic::kPollMs) == 6000, "stallo: 6 s senza pacchetti");

  using Action = rawmic::StallWatch::Action;
  rawmic::StallWatch watch(3);
  Check(watch.Empty() == Action::kWait && watch.Empty() == Action::kWait,
        "stream muto: prima si aspetta");
  Check(watch.Empty() == Action::kRestart, "stream muto: un riavvio");
  Check(watch.Empty() == Action::kWait && watch.Empty() == Action::kWait,
        "dopo il riavvio si aspetta ancora");
  Check(watch.Empty() == Action::kGiveUp, "ancora niente: si rinuncia");
  rawmic::StallWatch back(3);
  back.Empty();
  back.Empty();
  Check(back.Empty() == Action::kRestart, "riavvio");
  back.Packet();
  back.Empty();
  back.Empty();
  Check(back.Empty() == Action::kRestart,
        "il riavvio ha funzionato: al prossimo stallo si riavvia di nuovo");
}

// --- canali ---

using Signal = double (*)(double t);

double Voice(double t) {
  return 0.6 * std::sin(2 * kPi * 220 * t) + 0.3 * std::sin(2 * kPi * 700 * t) +
         0.1 * std::sin(2 * kPi * 1900 * t);
}

std::vector<uint8_t> Frames(const std::vector<std::vector<float>>& channels) {
  const size_t n = channels.size();
  const size_t frames = channels[0].size();
  std::vector<uint8_t> out(frames * n * 4);
  for (size_t f = 0; f < frames; f++) {
    for (size_t c = 0; c < n; c++) {
      std::memcpy(&out[(f * n + c) * 4], &channels[c][f], 4);
    }
  }
  return out;
}

struct Mixed {
  std::vector<int16_t> out;
  ChannelReport report;
};

Mixed MixAt16k(const std::vector<std::vector<float>>& channels) {
  InputFormat f;
  f.kind = SampleKind::kFloat32;
  f.channels = static_cast<int>(channels.size());
  f.rate = 16000;
  f.bytes_per_frame = f.channels * 4;
  Mono16kConverter c(f);
  const auto bytes = Frames(channels);
  Mixed m;
  c.AddFrames(bytes.data(), channels[0].size(), &m.out);
  c.Finish(&m.out);
  m.report = c.channel_report();
  return m;
}

std::vector<float> Scaled(double seconds, double amp) {
  std::vector<float> s(static_cast<size_t>(seconds * 16000));
  for (size_t i = 0; i < s.size(); i++) {
    s[i] = static_cast<float>(amp * Voice(static_cast<double>(i) / 16000));
  }
  return s;
}

std::vector<float> Inverted(std::vector<float> s) {
  for (float& v : s) v = -v;
  return s;
}

std::vector<float> Noise(size_t n, double amp, unsigned seed) {
  std::mt19937 rng(seed);
  std::uniform_real_distribution<float> d(-1.0f, 1.0f);
  std::vector<float> s(n);
  for (float& v : s) v = static_cast<float>(amp) * d(rng);
  return s;
}

// Uguale alla semplice media, campione per campione.
bool IsPlainAverage(const Mixed& m, const std::vector<std::vector<float>>& ch) {
  if (m.out.size() != ch[0].size()) return false;
  for (size_t i = 0; i < m.out.size(); i++) {
    float sum = 0;
    for (const auto& c : ch) sum += c[i];
    if (m.out[i] != rawmic::ToPcm16(sum / static_cast<float>(ch.size()))) {
      return false;
    }
  }
  return true;
}

void TestChannels() {
  const size_t s1 = 16000;
  const auto voice = Scaled(4, 0.25);
  const double level = RmsDb(MixAt16k({voice}).out, s1, voice.size());
  {
    const auto m = MixAt16k({voice, Inverted(voice)});
    // finestre da 250 ms, 3 per decidere: 750 ms, più la rampa
    Check(RmsDb(m.out, 0, 11000) < -80, "canale invertito: la media cancellerebbe");
    Check(std::abs(RmsDb(m.out, s1, m.out.size()) - level) < 0.1,
          "canale invertito: si recupera la voce");
    Check(m.report.switches == 1 && m.report.strongest_seconds > 3,
          "canale invertito: un solo cambio");
    Check(m.report.correlation[1] < -0.99, "canale invertito: correlazione -1 nel rapporto");
  }
  {
    const auto m = MixAt16k({voice, std::vector<float>(voice.size(), 0.0f)});
    Check(std::abs(RmsDb(m.out, 0, 11000) - (level - 6.02)) < 0.2,
          "canale muto: la media perde 6 dB");
    Check(std::abs(RmsDb(m.out, s1, m.out.size()) - level) < 0.1,
          "canale muto: si torna al livello pieno");
    Check(m.report.strongest == 0 && m.report.rms_db[1] <= -120,
          "canale muto: si vede nel rapporto");
  }
  {
    const auto m = MixAt16k({std::vector<float>(voice.size(), 0.0f), voice});
    Check(m.report.strongest == 1 &&
              std::abs(RmsDb(m.out, s1, m.out.size()) - level) < 0.1,
          "primo canale muto: si usa il secondo");
  }
  {
    // stereo normale: identico alla media, sempre
    const std::vector<std::vector<float>> same = {voice, voice};
    auto m = MixAt16k(same);
    Check(IsPlainAverage(m, same) && m.report.switches == 0, "canali uguali: la media");
    Check(m.report.correlation[1] > 0.999, "canali uguali: correlazione 1");
    auto delayed = voice;
    std::rotate(delayed.begin(), delayed.begin() + 3, delayed.end());
    const std::vector<std::vector<float>> spaced = {voice, delayed};
    m = MixAt16k(spaced);
    Check(IsPlainAverage(m, spaced) && m.report.switches == 0, "piccolo ritardo: la media");
    const auto lower = Scaled(4, 0.08);
    const std::vector<std::vector<float>> uneven = {voice, lower};
    m = MixAt16k(uneven);
    Check(IsPlainAverage(m, uneven) && m.report.switches == 0, "10 dB di differenza: la media");
    const std::vector<std::vector<float>> noisy = {
        Noise(voice.size(), 0.2, 1), Noise(voice.size(), 0.2, 2)};
    m = MixAt16k(noisy);
    Check(IsPlainAverage(m, noisy) && m.report.switches == 0,
          "rumore senza niente in comune: la media");
  }
  {
    // componente continua di segno opposto: non è un canale invertito
    auto a = Noise(voice.size(), 0.05, 3);
    auto b = Noise(voice.size(), 0.05, 4);
    for (float& v : a) v += 0.2f;
    for (float& v : b) v -= 0.2f;
    const std::vector<std::vector<float>> dc = {a, b};
    const auto m = MixAt16k(dc);
    Check(IsPlainAverage(m, dc) && m.report.switches == 0, "offset opposti: la media");
    Check(std::abs(m.report.rms_db[0] - m.report.rms_db[1]) < 1 && m.report.rms_db[0] < -30,
          "il rapporto non conta la componente continua");
  }
  {
    // sotto -60 dBFS il rumore di una stanza non decide niente
    const auto quiet = Scaled(4, 0.0005);
    const std::vector<std::vector<float>> room = {quiet, Inverted(quiet)};
    const auto m = MixAt16k(room);
    Check(IsPlainAverage(m, room) && m.report.switches == 0, "stanza silenziosa: la media");
  }
  {
    // un'inversione breve (un colpo, una parola) non basta
    auto a = voice;
    auto b = voice;
    for (size_t i = 16000; i < 16000 + 7000; i++) b[i] = -b[i];
    const std::vector<std::vector<float>> brief = {a, b};
    const auto m = MixAt16k(brief);
    Check(IsPlainAverage(m, brief) && m.report.switches == 0, "inversione breve: la media");
  }
  {
    // nessun clic al cambio: 201 Hz a 0,5, pendenza massima ~1290 per campione.
    // Il cambio cade a 750 ms, su un picco del tono (a 200 Hz sarebbe uno zero e
    // non si vedrebbe niente): uno scatto senza rampa vale 16384
    std::vector<float> tone(32000);
    for (size_t i = 0; i < tone.size(); i++) {
      tone[i] = static_cast<float>(0.5 * std::sin(2 * kPi * 201 * static_cast<double>(i) / 16000));
    }
    const auto m = MixAt16k({tone, Inverted(tone)});
    int biggest = 0;
    for (size_t i = 1; i < m.out.size(); i++) {
      biggest = std::max(biggest, std::abs(m.out[i] - m.out[i - 1]));
    }
    Check(m.report.switches == 1 && biggest < 1400, "cambio senza clic");
  }
  {
    // tornano normali: si torna alla media; tacciono: resta la scelta fatta
    auto a = Scaled(6, 0.25);
    auto b = a;
    for (size_t i = 0; i < 2 * s1; i++) b[i] = -b[i];
    const std::vector<std::vector<float>> back = {a, b};
    auto m = MixAt16k(back);
    Check(m.report.switches == 2, "canali di nuovo normali: si torna alla media");
    const size_t end = m.out.size();
    Check(std::abs(RmsDb(m.out, end - s1, end) - RmsDb(MixAt16k({a}).out, end - s1, end)) < 0.1,
          "dopo il ritorno, il livello della media");
    auto c = Scaled(6, 0.25);
    auto d = Inverted(c);
    for (size_t i = 2 * s1; i < 5 * s1; i++) c[i] = d[i] = 0.0f;
    m = MixAt16k({c, d});
    Check(m.report.switches == 1, "una pausa nel parlato non cambia la scelta");
  }
  {
    // la stessa pausa con il rumore vero di una stanza (-50 dBFS, sopra la soglia
    // di -60, niente in comune fra i canali): il canale resta invertito, la frase
    // dopo non si deve cancellare
    auto a = Scaled(8, 0.25);
    auto b = Inverted(a);
    const auto na = Noise(a.size(), 0.0055, 11);
    const auto nb = Noise(a.size(), 0.0055, 12);
    for (size_t i = 2 * s1; i < 6 * s1; i++) {
      a[i] = na[i];
      b[i] = nb[i];
    }
    const auto m = MixAt16k({a, b});
    Check(m.report.switches == 1, "pausa rumorosa su un canale invertito: un solo cambio");
    const double before_pause = RmsDb(m.out, s1, 2 * s1);
    const double after_pause = RmsDb(m.out, 6 * s1, 7 * s1);
    Check(std::abs(after_pause - before_pause) < 0.2,
          "la frase dopo la pausa non si cancella");
  }
  {
    // rumore nella pausa e poi canali davvero normali: si torna alla media
    auto a = Scaled(12, 0.25);
    auto b = Inverted(a);
    const auto na = Noise(a.size(), 0.0055, 13);
    const auto nb = Noise(a.size(), 0.0055, 14);
    for (size_t i = 2 * s1; i < 4 * s1; i++) {
      a[i] = na[i];
      b[i] = nb[i];
    }
    for (size_t i = 4 * s1; i < a.size(); i++) b[i] = a[i];
    const auto m = MixAt16k({a, b});
    Check(m.report.switches == 2, "correlazione positiva: la prova per tornare alla media");
  }
  {
    // scelto solo per il livello: torna alla media appena l'altro canale c'è
    auto a = Scaled(6, 0.25);
    auto b = a;
    for (size_t i = 0; i < 2 * s1; i++) b[i] = 0;
    const auto n1 = Noise(a.size(), 0.2, 15);
    const auto n2 = Noise(a.size(), 0.2, 16);
    for (size_t i = 2 * s1; i < a.size(); i++) {
      a[i] = n1[i];
      b[i] = n2[i];
    }
    const auto m = MixAt16k({a, b});
    Check(m.report.switches == 2, "canale muto che torna: la media, anche senza correlazione");
  }
  {
    // canale muto e rumore solo sull'altro: resta il canale buono
    auto a = Scaled(6, 0.25);
    std::vector<float> b(a.size(), 0.0f);
    const auto na = Noise(a.size(), 0.0055, 17);
    for (size_t i = 2 * s1; i < 5 * s1; i++) a[i] = na[i];
    const auto m = MixAt16k({a, b});
    Check(m.report.switches == 1, "canale muto, rumore nella pausa: nessun ritorno");
  }
  {
    // quattro capsule, una invertita
    const auto m = MixAt16k({voice, voice, Inverted(voice), voice});
    Check(m.report.switches == 1 && std::abs(RmsDb(m.out, s1, m.out.size()) - level) < 0.1,
          "quattro canali, uno invertito");
    const std::vector<std::vector<float>> four = {voice, voice, voice, voice};
    const auto n = MixAt16k(four);
    Check(IsPlainAverage(n, four) && n.report.switches == 0, "quattro canali uguali: la media");
    Check(n.report.channels == 4, "il rapporto conta i canali");
  }
  {
    const auto m = MixAt16k({voice});
    Check(!m.report.analyzed && m.report.channels == 1, "un canale: nessuna analisi");
    const float x = 0.125f;
    ChannelMixer mono(1, 48000);
    Check(mono.Mix(&x) == x, "un canale: passa com'è");
  }
  {
    // con il filtro e pacchetti qualunque: stesso risultato, livello pieno
    InputFormat f = FloatStereo(48000);
    std::vector<float> l(48000 * 3);
    for (size_t i = 0; i < l.size(); i++) {
      l[i] = static_cast<float>(0.25 * Voice(static_cast<double>(i) / 48000));
    }
    const auto bytes = Frames({l, Inverted(l)});
    const auto whole = Convert(f, bytes);
    std::mt19937 rng(7);
    Mono16kConverter c(f);
    std::vector<int16_t> pieces;
    size_t at = 0;
    while (at < l.size()) {
      const size_t n = std::min<size_t>(1 + rng() % 3000, l.size() - at);
      c.AddFrames(&bytes[at * 8], n, &pieces);
      at += n;
    }
    c.Finish(&pieces);
    Check(pieces == whole, "scelta del canale indipendente dai pacchetti");
    Check(std::abs(RmsDb(whole, 16000, whole.size() - 2000) - level) < 0.2,
          "48 kHz, canale invertito: livello pieno");
  }
}

// --- ingresso bloccato ---

// Tono, poi un valore fermo per [held] secondi, poi di nuovo il tono.
std::vector<float> WithHeld(float value, double held, double seconds = 2) {
  auto s = Scaled(seconds, 0.25);
  auto after = Scaled(seconds, 0.25);
  s.insert(s.end(), static_cast<size_t>(held * 16000), value);
  s.insert(s.end(), after.begin(), after.end());
  return s;
}

int LargestStep(const std::vector<int16_t>& s, size_t from, size_t to) {
  int biggest = 0;
  for (size_t i = from + 1; i < to; i++) {
    biggest = std::max(biggest, std::abs(s[i] - s[i - 1]));
  }
  return biggest;
}

bool AllZero(const std::vector<int16_t>& s, size_t from, size_t to) {
  for (size_t i = from; i < to; i++) {
    if (s[i] != 0) return false;
  }
  return true;
}

void TestStuckInput() {
  const size_t s1 = 16000;
  // massimo passo della voce finta a 0,25: ~1500 per campione a 16 kHz. Un
  // gradino vero, da e per il fondo scala, vale ~16000-32000
  const int gentle = 2500;
  for (const float value : {1.0f, -1.0f, 0.5f, -0.2f, 1.75f}) {
    const auto ch = WithHeld(value, 3);
    const auto m = MixAt16k({ch, ch});
    Check(m.out.size() == ch.size(), "bloccato: stessi frame");
    // tutto il tratto a zero, compreso il silenzio dopo (60 ms)
    Check(AllZero(m.out, 2 * s1, 5 * s1 + 960), "bloccato: silenzio per tutto il tratto");
    Check(LargestStep(m.out, 0, m.out.size()) < gentle, "bloccato: nessun gradino ai bordi");
    Check(std::abs(m.report.stuck_all_seconds - 3) < 0.01 &&
              std::abs(m.report.stuck_any_seconds - 3) < 0.01,
          "bloccato: i secondi nel rapporto");
    Check(m.report.switches == 0, "bloccato: non è un motivo per cambiare canale");
    // il resto identico alla media, a parte l'uscita da 10 ms e il rientro
    bool same = true;
    for (size_t i = 0; i + 160 < 2 * s1; i++) {
      same = same && m.out[i] == rawmic::ToPcm16(ch[i]);
    }
    const size_t back = 5 * s1 + 960 + 1920;
    for (size_t i = back; i < ch.size(); i++) {
      same = same && m.out[i] == rawmic::ToPcm16(ch[i]);
    }
    Check(same, "bloccato: il tono prima e dopo non cambia");
  }
  {
    // il tratto comincia e finisce in un punto qualunque della voce: a t = 2 s
    // la voce finta passa per zero e un taglio netto non si vedrebbe
    int biggest = 0;
    for (const double held_at : {0.5, 0.5011, 0.5023, 0.5037, 0.5049, 0.5061}) {
      auto ch = Scaled(held_at, 0.25);
      const size_t start = ch.size();
      ch.insert(ch.end(), static_cast<size_t>(16000), 1.0f);
      for (size_t i = 0; i < 16000; i++) {
        ch.push_back(static_cast<float>(
            0.25 * Voice(held_at + static_cast<double>(i) / 16000)));
      }
      const auto m = MixAt16k({ch, ch});
      biggest = std::max(biggest, LargestStep(m.out, start - 400, start + 400));
      biggest = std::max(biggest, LargestStep(m.out, start + 16000, m.out.size()));
    }
    Check(biggest < gentle, "bordi in un punto qualunque della voce: nessun gradino");
  }
  {
    // quasi fermo: ±1 LSB, e vicino al fondo scala con un po' di movimento
    std::mt19937 rng(21);
    auto ch = WithHeld(0.5f, 2);
    for (size_t i = 2 * s1; i < 4 * s1; i++) {
      ch[i] = 0.5f + static_cast<float>(static_cast<int>(rng() % 3) - 1) / 32768.0f;
    }
    auto m = MixAt16k({ch, ch});
    Check(AllZero(m.out, 2 * s1, 4 * s1 + 960), "±1 LSB: bloccato");
    auto rail = WithHeld(0.99f, 2);
    for (size_t i = 2 * s1; i < 4 * s1; i++) {
      rail[i] = 0.985f + 0.3f * static_cast<float>(rng() % 100) / 100.0f;
    }
    m = MixAt16k({rail, rail});
    Check(AllZero(m.out, 2 * s1, 4 * s1 + 960), "oltre 0,98 senza scendere: bloccato");
  }
  {
    // i bordi veri di questo portatile: gradino a +1, poi 20 ms a -1 e una
    // componente continua che si dimezza ogni 30 ms
    auto ch = Scaled(2, 0.05);
    ch.insert(ch.end(), static_cast<size_t>(3 * 16000), 1.0f);
    for (int i = 0; i < 320; i++) ch.push_back(-1.0f);
    const auto tail = Scaled(3, 0.05);
    for (size_t i = 0; i < tail.size(); i++) {
      const double t = static_cast<double>(i) / 16000;
      ch.push_back(tail[i] + static_cast<float>(-0.1 * std::pow(0.5, t / 0.03)));
    }
    const auto m = MixAt16k({ch, ch});
    Check(m.out.size() == ch.size(), "bordi veri: stessi frame");
    int peak = 0;
    for (size_t i = 2 * s1 - 160; i < 5 * s1 + 8000; i++) {
      peak = std::max(peak, std::abs(static_cast<int>(m.out[i])));
    }
    // la voce è a 0,05 (~1640): lo scoppio non arriva nel file
    Check(peak < 2000, "bordi veri: niente scoppio a -1 né coda continua forte");
    Check(LargestStep(m.out, 0, m.out.size()) < gentle, "bordi veri: nessun gradino");
  }
  {
    // un canale solo: quello buono continua, a livello pieno; i secondi lo dicono
    const auto good = Scaled(6, 0.25);
    auto bad = good;
    for (size_t i = s1; i < 5 * s1; i++) bad[i] = 1.0f;
    const auto m = MixAt16k({good, bad});
    Check(m.report.stuck_all_seconds < 0.01, "un canale: non è un microfono muto");
    Check(std::abs(m.report.stuck_any_seconds - 4) < 0.01, "un canale: i secondi");
    const double level = RmsDb(MixAt16k({good}).out, 2 * s1, 4 * s1);
    Check(std::abs(RmsDb(m.out, 2 * s1, 4 * s1) - level) < 0.1,
          "un canale: si sente l'altro, a livello pieno");
    Check(LargestStep(m.out, 0, m.out.size()) < gentle, "un canale: nessun gradino");
    const auto both = MixAt16k({bad, good});
    Check(std::abs(RmsDb(both.out, 2 * s1, 4 * s1) - level) < 0.1,
          "il primo canale bloccato: lo stesso");
  }
  {
    // frame esatti con qualunque divisione in pacchetti, a ogni frequenza
    for (const int rate : {48000, 44100, 16000}) {
      InputFormat f = FloatStereo(rate);
      std::vector<float> l(static_cast<size_t>(rate) * 3);
      for (size_t i = 0; i < l.size(); i++) {
        const double t = static_cast<double>(i) / rate;
        l[i] = t > 1 && t < 2 ? 1.0f : static_cast<float>(0.25 * Voice(t));
      }
      const auto bytes = Frames({l, l});
      const auto whole = Convert(f, bytes);
      std::mt19937 rng(static_cast<unsigned>(rate));
      Mono16kConverter c(f);
      std::vector<int16_t> pieces;
      size_t at = 0;
      while (at < l.size()) {
        const size_t n = std::min<size_t>(1 + rng() % 3000, l.size() - at);
        c.AddFrames(&bytes[at * 8], n, &pieces);
        at += n;
      }
      c.Finish(&pieces);
      Check(pieces == whole, "bloccato: stesso risultato con ogni divisione");
      Check(whole.size() == 3 * s1, "bloccato: durata esatta");
    }
  }
  {
    // all'inizio e alla fine del flusso: frame esatti, nessun fondo scala
    std::vector<float> at_start(static_cast<size_t>(s1), 1.0f);
    auto v = Scaled(1, 0.25);
    at_start.insert(at_start.end(), v.begin(), v.end());
    auto m = MixAt16k({at_start, at_start});
    Check(m.out.size() == 2 * s1 && AllZero(m.out, 0, s1 + 960), "bloccato dal primo frame");
    auto at_end = Scaled(1, 0.25);
    at_end.insert(at_end.end(), s1, 1.0f);
    m = MixAt16k({at_end, at_end});
    Check(m.out.size() == 2 * s1 && AllZero(m.out, s1, 2 * s1), "bloccato fino alla fine");
    // più breve della soglia e fine del flusso: niente perdite
    auto brief = Scaled(1, 0.25);
    brief.insert(brief.end(), 160, 0.5f);
    m = MixAt16k({brief, brief});
    Check(m.out.size() == brief.size(), "fine del flusso a metà di una soglia: frame esatti");
  }
  {
    // pausa: l'audio tenuto esce subito, e il conto resta esatto
    InputFormat f;
    f.kind = SampleKind::kFloat32;
    f.channels = 1;
    f.rate = 16000;
    f.bytes_per_frame = 4;
    const auto voice = Scaled(1, 0.25);
    const auto bytes = Frames({voice});
    Mono16kConverter c(f);
    std::vector<int16_t> out;
    c.AddFrames(bytes.data(), voice.size(), &out);
    Check(out.size() < voice.size(), "qualche frame resta dentro");
    c.FlushHeld(&out);
    Check(out.size() == voice.size(), "in pausa non resta niente dentro");
    c.AddFrames(bytes.data(), voice.size(), &out);
    c.Finish(&out);
    Check(out.size() == 2 * voice.size(), "dopo la pausa i frame tornano");
    bool same = true;
    for (size_t i = 0; i < out.size(); i++) {
      same = same && out[i] == rawmic::ToPcm16(voice[i % voice.size()]);
    }
    Check(same, "la pausa non cambia l'audio");
  }
}

void TestNormalAudioUntouched() {
  const size_t n = 16000 * 6;
  const auto voice = Scaled(6, 0.25);
  // tono, voce finta e rumore
  std::vector<float> tone(n);
  for (size_t i = 0; i < n; i++) {
    tone[i] = static_cast<float>(0.7 * std::sin(2 * kPi * 440 * static_cast<double>(i) / 16000));
  }
  const auto noise = Noise(n, 0.3, 31);
  // voce saturata forte, anche su frequenze basse: mai ferma per 60 ms
  std::vector<float> clipped(n);
  for (size_t i = 0; i < n; i++) {
    const double t = static_cast<double>(i) / 16000;
    const double v = 3.0 * (0.8 * std::sin(2 * kPi * 90 * t) + 0.2 * std::sin(2 * kPi * 310 * t));
    clipped[i] = static_cast<float>(std::clamp(v, -1.0, 1.0));
  }
  // un colpo forte: fondo scala fermo ~47 ms, poco sotto la soglia di 60 ms
  std::vector<float> thump(n);
  for (size_t i = 0; i < n; i++) {
    const double t = static_cast<double>(i) / 16000;
    thump[i] = static_cast<float>(std::clamp(8.0 * std::sin(2 * kPi * 10 * t), -1.0, 1.0));
  }
  // zeri digitali lunghi fra un tratto e l'altro, e un livello fermo sotto gli 8 LSB
  auto gated = voice;
  for (size_t i = 2 * 16000; i < 4 * 16000; i++) gated[i] = 0.0f;
  auto faint = voice;
  for (size_t i = 2 * 16000; i < 4 * 16000; i++) faint[i] = 5.0f / 32768.0f;
  // silenzio assoluto per tutta la durata
  const std::vector<float> nothing(n, 0.0f);
  const struct {
    const std::vector<float>* signal;
    const char* name;
  } cases[] = {
      {&voice, "voce finta intatta"},       {&tone, "tono intatto"},
      {&noise, "rumore intatto"},           {&clipped, "voce saturata intatta"},
      {&gated, "zeri digitali intatti"},    {&faint, "livello fermo minimo intatto"},
      {&nothing, "silenzio assoluto intatto"},
      {&thump, "colpo sotto la soglia intatto"},
  };
  for (const auto& c : cases) {
    const std::vector<std::vector<float>> mono = {*c.signal};
    auto m = MixAt16k(mono);
    bool same = m.out.size() == c.signal->size();
    for (size_t i = 0; same && i < c.signal->size(); i++) {
      same = m.out[i] == rawmic::ToPcm16((*c.signal)[i]);
    }
    Check(same && m.report.stuck_any_seconds == 0, c.name);
    const std::vector<std::vector<float>> stereo = {*c.signal, *c.signal};
    m = MixAt16k(stereo);
    Check(IsPlainAverage(m, stereo) && m.report.stuck_any_seconds == 0, c.name);
  }
}

void TestLocalEffectsInterface() {
#ifdef __IAudioEffectsManager_INTERFACE_DEFINED__
  Check(IsEqualGUID(__uuidof(IAudioEffectsManager), __uuidof(rawmic::AudioEffectsList)) != 0,
        "stesso IID dell'SDK");
  Check(offsetof(AUDIO_EFFECT, state) == offsetof(rawmic::AudioEffectEntry, state),
        "stessa struttura dell'SDK");
#else
  std::printf("SDK senza IAudioEffectsManager: confronto saltato\n");
#endif
}

void TestSilence() {
  const auto f = FloatStereo(48000);
  Mono16kConverter a(f);
  Mono16kConverter b(f);
  std::vector<int16_t> oa, ob;
  const auto tone = FloatStereoTone(48000, 500, 0.5, 4800);
  const std::vector<uint8_t> zeros(9600 * 8, 0);
  a.AddFrames(tone.data(), 4800, &oa);
  a.AddSilence(9600, &oa);
  a.AddFrames(tone.data(), 4800, &oa);
  a.Finish(&oa);
  b.AddFrames(tone.data(), 4800, &ob);
  b.AddFrames(zeros.data(), 9600, &ob);
  b.AddFrames(tone.data(), 4800, &ob);
  b.Finish(&ob);
  Check(oa == ob, "un pacchetto SILENT vale quanto gli zeri della stessa durata");
  Check(oa.size() == 6400, "silenzio della lunghezza giusta");
}

// Solo con UNINOTES_TEST_MIC=1: apre il microfono vero per pochi secondi.
int RunMicTest() {
  std::atomic<int> wakes{0};
  rawmic::Capture capture([&wakes]() {
    wakes++;
    return true;
  });
  uint64_t bytes = 0;
  uint64_t zeros = 0;
  double sum = 0;
  bool started = false;
  bool ended = false;
  HRESULT end_hr = S_OK;
  rawmic::CaptureStats stats;
  ChannelReport channels;
  const auto poll = [&](DWORD ms) {
    const ULONGLONG until = GetTickCount64() + ms;
    while (GetTickCount64() < until && !ended) {
      for (auto& e : capture.TakeEvents()) {
        using Kind = rawmic::CaptureEvent::Kind;
        if (e.kind == Kind::kStarted) {
          std::printf(
              "avvio hr=0x%08lX RawProcessingSupported=%d %d Hz %d canali %d "
              "bit float=%d effetti=%d\n",
              static_cast<unsigned long>(e.hr), e.info.raw_supported,
              e.info.rate, e.info.channels, e.info.bits,
              e.info.is_float ? 1 : 0, e.info.effects_on);
          started = SUCCEEDED(e.hr);
        } else if (e.kind == Kind::kChunk) {
          bytes += e.pcm.size();
          for (size_t i = 0; i + 1 < e.pcm.size(); i += 2) {
            int16_t v;
            std::memcpy(&v, &e.pcm[i], 2);
            if (v == 0) zeros++;
            sum += static_cast<double>(v) * v;
          }
        } else if (e.kind == Kind::kEnded) {
          ended = true;
          end_hr = e.hr;
          stats = e.stats;
          channels = e.channels;
        }
      }
      Sleep(10);
    }
  };
  poll(5000);
  capture.RequestPause();
  poll(300);
  const uint64_t at_pause = bytes;
  poll(1000);
  Check(bytes == at_pause, "in pausa non arriva audio");
  capture.RequestResume();
  poll(2000);
  capture.RequestStop();
  poll(3000);
  Check(started, "microfono partito");
  Check(ended, "fine consegnata dopo lo stop");
  const uint64_t samples = bytes / 2;
  std::printf("audio %.2f s, zeri %.2f%%, RMS %.1f dBFS, fine hr=0x%08lX\n",
              static_cast<double>(samples) / 16000.0,
              samples ? 100.0 * static_cast<double>(zeros) / samples : 0.0,
              samples && sum > 0
                  ? 20 * std::log10(std::sqrt(sum / samples) / 32768.0)
                  : -200.0,
              static_cast<unsigned long>(end_hr));
  std::printf("discontinuità %u, frame persi %llu, frame silenziosi %llu\n",
              stats.discontinuities,
              static_cast<unsigned long long>(stats.gap_frames),
              static_cast<unsigned long long>(stats.silent_frames));
  if (channels.analyzed) {
    for (int c = 0; c < channels.channels; c++) {
      std::printf("canale %d: RMS %.1f dBFS, correlazione col primo %.2f\n", c + 1,
                  channels.rms_db[c], channels.correlation[c]);
    }
    std::printf("canale singolo per %.1f s (ultimo %d), cambi %u\n",
                channels.strongest_seconds, channels.strongest + 1,
                channels.switches);
  }
  // ~7,3 s attesi (5 s, parte della pausa esclusa, 2 s)
  Check(samples == stats.samples_out, "tutti i campioni consegnati");
  Check(samples > 6 * 16000 && samples < 8 * 16000, "durata vicina a quella vera");
  return failures ? 1 : 0;
}

}  // namespace

int main() {
  // niente traduzioni della console: UTF-8 come il sorgente
  SetConsoleOutputCP(CP_UTF8);
  char mic[8] = {};
  const DWORD n = GetEnvironmentVariableA("UNINOTES_TEST_MIC", mic, sizeof(mic));
  if (n == 1 && mic[0] == '1') {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const int code = RunMicTest();
    CoUninitialize();
    return code;
  }
  TestChunking();
  TestExactCount();
  TestLowRates();
  TestTones();
  TestAlignment();
  TestFormats();
  TestSilence();
  TestParseFormat();
  TestTimeline();
  TestPollWatch();
  TestChannels();
  TestStuckInput();
  TestNormalAudioUntouched();
  TestLocalEffectsInterface();
  // solo le proprietà dell'endpoint: nessun flusso audio, il microfono resta
  // chiuso. Dice se la proprietà si legge davvero da IMMDevice.
  if (SUCCEEDED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) {
    std::printf("RawProcessingSupported da IMMDevice::OpenPropertyStore: %d\n",
                rawmic::ReadDefaultEndpointRawSupport());
    CoUninitialize();
  }
  std::printf("microfono non aperto (UNINOTES_TEST_MIC non attivo)\n");
  if (failures) {
    std::printf("%d PROVE FALLITE\n", failures);
    return 1;
  }
  std::printf("tutto ok\n");
  return 0;
}
