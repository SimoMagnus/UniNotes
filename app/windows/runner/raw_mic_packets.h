#ifndef RUNNER_RAW_MIC_PACKETS_H_
#define RUNNER_RAW_MIC_PACKETS_H_

#include <windows.h>

#include <audioclient.h>
#include <ksmedia.h>
#include <mmreg.h>

#include <cstdint>

#include "raw_mic_convert.h"

// Le decisioni della cattura che non toccano il dispositivo: formato, tempo dei
// pacchetti, attesa dell'audio. Si provano senza microfono
// (test/native/raw_mic_native_test.cpp).
namespace rawmic {

// Lo stream RAW è partito ma non consegna audio (ERROR_TIMEOUT).
constexpr HRESULT kNoAudioFromStream = static_cast<HRESULT>(0x800705B4L);

// Cadenza di lettura del buffer (raw_mic_capture.cpp).
constexpr unsigned long kPollMs = 40;
// Primo pacchetto: entro 2 s, o il microfono grezzo non si usa.
constexpr int kFirstPacketPolls = 2000 / 40;
// A registrazione in corso: dopo 6 s senza pacchetti (nemmeno silenziosi) si
// ferma e si riavvia il flusso, una volta; dopo altri 6 s conta come microfono
// perso. A letture, non a orologio: la sospensione del PC non conta.
constexpr int kStallPolls = 6000 / 40;

// IAudioEffectsManager (Windows 11, audioclient.h solo degli SDK recenti):
// dichiarata qui, così la build non dipende dalla versione dell'SDK. Su Windows
// 10 GetService risponde E_NOINTERFACE e l'informazione risulta non disponibile.
struct AudioEffectEntry {
  GUID id;
  BOOL can_set_state;
  int state;  // AUDIO_EFFECT_STATE
};
constexpr int kAudioEffectStateOn = 1;

struct __declspec(uuid("4460B3AE-4B44-4527-8676-7548A8ACD260")) AudioEffectsList
    : public IUnknown {
  virtual HRESULT STDMETHODCALLTYPE RegisterCallback(IUnknown* client) = 0;
  virtual HRESULT STDMETHODCALLTYPE UnregisterCallback(IUnknown* client) = 0;
  virtual HRESULT STDMETHODCALLTYPE GetAudioEffects(AudioEffectEntry** effects,
                                                    UINT32* count) = 0;
  virtual HRESULT STDMETHODCALLTYPE SetAudioEffectState(GUID id, int state) = 0;
};

// Formato del dispositivo; false se non è uno che sappiamo leggere senza
// indovinare (allora si usa `record`).
inline bool ParseWaveFormat(const WAVEFORMATEX* wf, InputFormat* out, int* bits,
                            bool* is_float) {
  bool as_float = wf->wFormatTag == WAVE_FORMAT_IEEE_FLOAT;
  bool as_pcm = wf->wFormatTag == WAVE_FORMAT_PCM;
  if (wf->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
      wf->cbSize >= sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX)) {
    const auto* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(wf);
    as_float = IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT) != 0;
    as_pcm = IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_PCM) != 0;
  }
  out->channels = wf->nChannels;
  out->rate = static_cast<int>(wf->nSamplesPerSec);
  out->bytes_per_frame = wf->nBlockAlign;
  *bits = wf->wBitsPerSample;
  *is_float = as_float;
  if (as_float && wf->wBitsPerSample == 32) {
    out->kind = SampleKind::kFloat32;
  } else if (as_pcm && wf->wBitsPerSample == 16) {
    out->kind = SampleKind::kPcm16;
  } else if (as_pcm && wf->wBitsPerSample == 24) {
    out->kind = SampleKind::kPcm24;
  } else if (as_pcm && wf->wBitsPerSample == 32) {
    // anche 24 bit validi in un contenitore da 32: allineati ai bit alti
    out->kind = SampleKind::kPcm32;
  } else {
    return false;
  }
  // nBlockAlign con riempimento: non si sa dove stanno i campioni
  return out->channels > 0 && out->rate > 0 &&
         out->bytes_per_frame == out->channels * BytesPerSample(out->kind);
}

// Cosa fare di un pacchetto.
struct PacketPlan {
  uint64_t gap_frames = 0;  // silenzio da mettere prima: frame persi
  bool discontinuity = false;
  bool silent = false;  // ignorare i dati: silenzio della stessa durata
};

// Tempo del flusso. Il tempo del file è la quantità di audio scritta, quindi i
// frame persi diventano silenzio della stessa durata (segnalibri e testo restano
// allineati), mentre la pausa non è un buco.
class PacketTimeline {
 public:
  // Oltre questo un «buco» non è audio perso: posizione del dispositivo non
  // affidabile (per esempio dopo la sospensione del PC). Niente silenzio
  // inventato.
  static constexpr uint64_t kMaxGapSeconds = 10;

  explicit PacketTimeline(uint64_t rate) : rate_(rate) {}

  // Dopo Start: il primo pacchetto non si confronta con quelli prima.
  void Restart() { have_position_ = false; }

  PacketPlan OnPacket(uint32_t frames, DWORD flags, uint64_t position,
                      bool has_data) {
    PacketPlan plan;
    const bool position_ok = (flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR) == 0;
    // il primo pacchetto dopo Start la può avere: lì non si è perso niente
    if ((flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY) && have_position_) {
      plan.discontinuity = true;
      if (position_ok && position > next_position_) {
        const uint64_t gap = position - next_position_;
        if (gap <= kMaxGapSeconds * rate_) plan.gap_frames = gap;
      }
    }
    if (position_ok) {
      next_position_ = position + frames;
      have_position_ = true;
    } else {
      next_position_ += frames;
    }
    plan.silent = (flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0 || !has_data;
    return plan;
  }

 private:
  uint64_t rate_;
  uint64_t next_position_ = 0;
  bool have_position_ = false;
};

// Letture di fila senza pacchetti: true quando sono troppe.
class PollWatch {
 public:
  explicit PollWatch(int limit) : limit_(limit) {}
  void Reset() { empty_ = 0; }
  bool Empty() { return ++empty_ >= limit_; }

 private:
  int limit_;
  int empty_ = 0;
};

// Stream che smette di consegnare a registrazione in corso: prima un riavvio,
// poi si rinuncia. Il riavvio torna disponibile appena arriva un pacchetto.
class StallWatch {
 public:
  enum class Action { kWait, kRestart, kGiveUp };

  explicit StallWatch(int limit) : watch_(limit) {}

  void Packet() {
    watch_.Reset();
    restarted_ = false;
  }

  Action Empty() {
    if (!watch_.Empty()) return Action::kWait;
    watch_.Reset();
    if (restarted_) return Action::kGiveUp;
    restarted_ = true;
    return Action::kRestart;
  }

 private:
  PollWatch watch_;
  bool restarted_ = false;
};

}  // namespace rawmic

#endif  // RUNNER_RAW_MIC_PACKETS_H_
