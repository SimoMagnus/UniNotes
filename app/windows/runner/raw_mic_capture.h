#ifndef RUNNER_RAW_MIC_CAPTURE_H_
#define RUNNER_RAW_MIC_CAPTURE_H_

#include <windows.h>

#include <cstdint>
#include <functional>
#include <memory>
#include <thread>
#include <vector>

#include "raw_mic_convert.h"

// Cattura del microfono con WASAPI in modalità condivisa e stream RAW
// (AUDCLNT_STREAMOPTIONS_RAW), senza gli effetti audio del driver. Niente di
// Flutter: gli eventi si raccolgono con TakeEvents (raw_mic.cpp li porta al
// thread della piattaforma). Fonti e scelte in docs/registratore.md,
// «Microfono grezzo su Windows».
//
// Tutta la parte WASAPI vive su un thread suo, con COM inizializzato lì: le
// interfacce nascono, si usano e si rilasciano solo su quel thread. Il thread
// non aspetta mai il thread della piattaforma (nessun blocco allo stop).
namespace rawmic {

struct CaptureInfo {
  // PKEY_Devices_AudioDevice_RawProcessingSupported letta da
  // IMMDevice::OpenPropertyStore: 1 vero, 0 falso, -1 assente.
  int raw_supported = -1;
  int rate = 0;
  int channels = 0;
  int bits = 0;
  bool is_float = false;
  // Effetti attivi sullo stream secondo IAudioEffectsManager (Windows 11);
  // -1 se Windows non lo dice. Zero non prova nulla da solo: l'elenco contiene
  // solo gli effetti che il driver dichiara così.
  int effects_on = -1;
};

struct CaptureStats {
  uint64_t packets = 0;          // pacchetti letti, anche silenziosi
  uint64_t frames = 0;           // frame letti dal dispositivo
  uint64_t samples_out = 0;      // campioni consegnati (16 kHz)
  uint64_t silent_frames = 0;    // pacchetti AUDCLNT_BUFFERFLAGS_SILENT
  uint64_t gap_frames = 0;       // buchi riempiti di silenzio
  uint32_t discontinuities = 0;  // AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY
  uint32_t restarts = 0;         // riavvii del flusso che non consegnava
};

struct CaptureEvent {
  enum class Kind {
    kStarted,  // hr: esito dell'avvio, dopo il primo pacchetto; info
    kChunk,    // pcm: PCM 16 bit, mono, 16 kHz
    kPaused,   // hr
    kResumed,  // hr
    kEnded,    // ultimo evento, interfacce già rilasciate; hr, stats, channels
  };
  Kind kind = Kind::kChunk;
  HRESULT hr = S_OK;
  std::vector<uint8_t> pcm;
  CaptureInfo info;
  CaptureStats stats;
  ChannelReport channels;
};

// Il valore della proprietà sul microfono che userebbe la cattura. Legge solo le
// proprietà dell'endpoint: non apre nessun flusso audio. COM già inizializzato.
int ReadDefaultEndpointRawSupport();

class Capture {
 public:
  // [wake] avvisa (dal thread di cattura, senza bloccarsi) che ci sono eventi:
  // false se l'avviso non è partito (si riprova all'evento successivo).
  using Wake = std::function<bool()>;

  // Avvia il thread: l'esito arriva con kStarted.
  explicit Capture(Wake wake);
  // Chiede lo stop e aspetta il thread al massimo qualche secondo: un driver
  // bloccato non blocca la chiusura dell'app. Senza attesa dopo Abandon.
  ~Capture();

  Capture(const Capture&) = delete;
  Capture& operator=(const Capture&) = delete;

  void RequestPause();
  void RequestResume();
  // Ferma il flusso, consegna tutto l'audio rimasto, poi kEnded.
  void RequestStop();

  // Chiede lo stop e lascia andare il thread, senza aspettarlo: sul thread della
  // piattaforma, che su Windows è anche quello di Dart, non si aspetta. Lo stato
  // condiviso resta vivo finché il thread non esce, e il thread non conosce
  // nessun altro.
  void Abandon();

  std::vector<CaptureEvent> TakeEvents();

  struct Shared;

 private:
  std::shared_ptr<Shared> shared_;
  std::thread thread_;
};

}  // namespace rawmic

#endif  // RUNNER_RAW_MIC_CAPTURE_H_
