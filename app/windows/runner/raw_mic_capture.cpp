#include "raw_mic_capture.h"

#include <audioclient.h>
#include <mmdeviceapi.h>
#include <propidl.h>
#include <wrl/client.h>

#include <atomic>
#include <cstring>
#include <deque>
#include <mutex>
#include <utility>

#include "raw_mic_packets.h"

using Microsoft::WRL::ComPtr;

namespace rawmic {

namespace {

// Buffer condiviso con il motore audio: 1 s, letto ogni kPollMs. Con la
// trascrizione che occupa tutti i core un thread in ritardo di qualche decina
// di millisecondi non perde audio (con lo stream a eventi il buffer è quello
// minimo del motore).
constexpr REFERENCE_TIME kBufferDuration = 10000000;

// Almeno 50 ms in ogni messaggio a Flutter.
constexpr size_t kChunkSamples = 800;

// System.Devices.AudioDevice.RawProcessingSupported (propkey.h richiederebbe
// propsys.lib).
const PROPERTYKEY kRawProcessingSupported = {
    {0x8943B373, 0x388C, 0x4395, {0xB5, 0x57, 0xBC, 0x6D, 0xBA, 0xFF, 0xAF, 0xDB}},
    2};

enum class Command { kPause, kResume, kStop };

int ReadRawSupport(IMMDevice* device) {
  ComPtr<IPropertyStore> store;
  if (FAILED(device->OpenPropertyStore(STGM_READ, &store))) return -1;
  PROPVARIANT value;
  PropVariantInit(&value);
  int out = -1;
  if (SUCCEEDED(store->GetValue(kRawProcessingSupported, &value)) &&
      value.vt == VT_BOOL) {
    out = value.boolVal != VARIANT_FALSE ? 1 : 0;
  }
  PropVariantClear(&value);
  return out;
}

// Lo stesso microfono del pacchetto record: MFCreateDeviceSource senza
// attributi usa il predefinito del ruolo eCommunications.
HRESULT DefaultEndpoint(ComPtr<IMMDevice>* device) {
  ComPtr<IMMDeviceEnumerator> enumerator;
  const HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                      CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
  if (FAILED(hr)) return hr;
  return enumerator->GetDefaultAudioEndpoint(eCapture, eCommunications,
                                             device->ReleaseAndGetAddressOf());
}

}  // namespace

int ReadDefaultEndpointRawSupport() {
  ComPtr<IMMDevice> device;
  if (FAILED(DefaultEndpoint(&device))) return -1;
  return ReadRawSupport(device.Get());
}

struct Capture::Shared {
  explicit Shared(Wake w)
      : wake(std::move(w)),
        command_event(CreateEventW(nullptr, FALSE, FALSE, nullptr)),
        done_event(CreateEventW(nullptr, TRUE, FALSE, nullptr)) {}
  ~Shared() {
    if (command_event) CloseHandle(command_event);
    if (done_event) CloseHandle(done_event);
  }

  void Send(CaptureEvent event) {
    {
      std::lock_guard<std::mutex> lock(mutex);
      events.push_back(std::move(event));
    }
    if (!wake_pending.exchange(true) && !wake()) wake_pending = false;
  }

  void Ask(Command command) {
    {
      std::lock_guard<std::mutex> lock(mutex);
      commands.push_back(command);
    }
    SetEvent(command_event);
  }

  bool NextCommand(Command* out) {
    std::lock_guard<std::mutex> lock(mutex);
    if (commands.empty()) return false;
    *out = commands.front();
    commands.pop_front();
    return true;
  }

  Wake wake;
  HANDLE command_event;
  HANDLE done_event;
  std::mutex mutex;
  std::deque<CaptureEvent> events;
  std::deque<Command> commands;
  std::atomic<bool> wake_pending{false};
};

namespace {

// Una registrazione: vive tutta sul thread di cattura.
class Session {
 public:
  explicit Session(Capture::Shared* shared) : shared_(shared) {}

  const CaptureInfo& info() const { return info_; }
  const CaptureStats& stats() const { return stats_; }
  ChannelReport channel_report() const {
    return converter_ ? converter_->channel_report() : ChannelReport();
  }

  HRESULT Open() {
    ComPtr<IMMDevice> device;
    HRESULT hr = DefaultEndpoint(&device);
    if (FAILED(hr)) return hr;
    info_.raw_supported = ReadRawSupport(device.Get());
    // «se è falso le app non possono chiedere RAW» (Audio Signal Processing
    // Modes). Assente non dice niente: si prova, e se non va si usa record.
    if (info_.raw_supported == 0) return E_NOTIMPL;

    hr = device->Activate(__uuidof(IAudioClient2), CLSCTX_ALL, nullptr,
                          reinterpret_cast<void**>(client_.GetAddressOf()));
    if (FAILED(hr)) return hr;
    // prima di Initialize
    AudioClientProperties props = {};
    props.cbSize = sizeof(props);
    props.bIsOffload = FALSE;
    props.eCategory = AudioCategory_Other;
    props.Options = AUDCLNT_STREAMOPTIONS_RAW;
    hr = client_->SetClientProperties(&props);
    if (FAILED(hr)) return hr;

    WAVEFORMATEX* mix = nullptr;
    hr = client_->GetMixFormat(&mix);
    if (FAILED(hr)) return hr;
    InputFormat format;
    const bool known =
        ParseWaveFormat(mix, &format, &info_.bits, &info_.is_float);
    info_.rate = format.rate;
    info_.channels = format.channels;
    if (known) converter_ = std::make_unique<Mono16kConverter>(format);
    // AUTOCONVERTPCM non si usa: la documentazione non dice se funziona con
    // RAW. Si cattura nel formato del dispositivo e si converte qui.
    hr = known && converter_->valid()
             ? client_->Initialize(AUDCLNT_SHAREMODE_SHARED, 0, kBufferDuration,
                                   0, mix, nullptr)
             : AUDCLNT_E_UNSUPPORTED_FORMAT;
    CoTaskMemFree(mix);
    if (FAILED(hr)) return hr;
    timeline_ = PacketTimeline(static_cast<uint64_t>(format.rate));

    hr = client_->GetService(IID_PPV_ARGS(&capture_));
    if (FAILED(hr)) return hr;
    info_.effects_on = CountActiveEffects();
    timeline_.Restart();
    return client_->Start();
  }

  // Un driver può dichiarare RAW, far partire lo stream e poi non consegnare
  // niente: la registrazione risulta avviata solo al primo pacchetto. Finché
  // non arriva si può ancora tornare a record senza perdere nulla. Un pacchetto
  // silenzioso o pieno di zeri è un pacchetto: non è un guasto.
  HRESULT WaitFirstPacket() {
    PollWatch gate(kFirstPacketPolls);
    for (;;) {
      WaitForSingleObject(shared_->command_event, kPollMs);
      Command command;
      while (shared_->NextCommand(&command)) {
        // Dart aspetta la risposta all'avvio: chiede solo di fermarsi
        if (command == Command::kStop) return E_ABORT;
      }
      const HRESULT hr = Drain();
      // l'audio già letto resta da consegnare, anche se poi la lettura fallisce
      if (stats_.packets > 0) return S_OK;
      if (FAILED(hr)) return hr;
      if (gate.Empty()) return kNoAudioFromStream;
    }
  }

  // Fino allo stop o a un errore del dispositivo (scollegato, servizio audio
  // fermo, nessun pacchetto anche dopo un riavvio): l'esito è quello che finisce
  // in kEnded.
  HRESULT Loop() {
    bool running = true;
    StallWatch stall(kStallPolls);
    for (;;) {
      WaitForSingleObject(shared_->command_event, running ? kPollMs : INFINITE);
      Command command;
      while (shared_->NextCommand(&command)) {
        switch (command) {
          case Command::kPause: {
            HRESULT hr = S_OK;
            if (running) {
              client_->Stop();
              hr = Drain();
              running = false;
              converter_->FlushHeld(&pending_);
            }
            Emit(1);
            SendResult(CaptureEvent::Kind::kPaused, hr);
            if (FAILED(hr)) return hr;
            break;
          }
          case Command::kResume: {
            HRESULT hr = S_OK;
            if (!running) {
              hr = client_->Start();
              // la pausa non è un buco: niente silenzio per la sua durata
              timeline_.Restart();
              stall.Packet();
              running = SUCCEEDED(hr);
            }
            SendResult(CaptureEvent::Kind::kResumed, hr);
            if (FAILED(hr)) return hr;
            break;
          }
          case Command::kStop:
            client_->Stop();
            return Drain();
        }
      }
      if (running) {
        const uint64_t before = stats_.packets;
        const HRESULT hr = Drain();
        if (FAILED(hr)) return hr;
        Emit(kChunkSamples);
        if (stats_.packets != before) {
          stall.Packet();
          continue;
        }
        switch (stall.Empty()) {
          case StallWatch::Action::kWait:
            break;
          case StallWatch::Action::kRestart: {
            // come una pausa: il tempo fermo non entra nel file
            client_->Stop();
            HRESULT restart = Drain();
            if (SUCCEEDED(restart)) restart = client_->Start();
            if (FAILED(restart)) return restart;
            timeline_.Restart();
            stats_.restarts++;
            break;
          }
          case StallWatch::Action::kGiveUp:
            return kNoAudioFromStream;
        }
      }
    }
  }

  // Coda del filtro e ultimo audio, in ogni caso (anche dopo un errore).
  void Finish() {
    if (converter_) converter_->Finish(&pending_);
    Emit(1);
  }

  // Avvio non riuscito: si torna a record.
  void Abort() {
    if (client_) client_->Stop();
    Release();
  }

  // Prima di kEnded: chi riceve l'evento sa che il microfono è già libero.
  void Release() {
    capture_.Reset();
    client_.Reset();
  }

 private:
  int CountActiveEffects() {
    ComPtr<AudioEffectsList> manager;
    if (FAILED(client_->GetService(IID_PPV_ARGS(&manager)))) return -1;
    AudioEffectEntry* effects = nullptr;
    UINT32 count = 0;
    if (FAILED(manager->GetAudioEffects(&effects, &count))) return -1;
    int on = 0;
    for (UINT32 i = 0; i < count; i++) {
      if (effects[i].state == kAudioEffectStateOn) on++;
    }
    CoTaskMemFree(effects);
    return on;
  }

  void SendResult(CaptureEvent::Kind kind, HRESULT hr) {
    CaptureEvent event;
    event.kind = kind;
    event.hr = hr;
    shared_->Send(std::move(event));
  }

  // Legge tutti i pacchetti pronti. Fra GetBuffer e ReleaseBuffer solo la
  // conversione in memoria: pochi microsecondi per un pacchetto.
  HRESULT Drain() {
    for (;;) {
      BYTE* data = nullptr;
      UINT32 frames = 0;
      DWORD flags = 0;
      UINT64 position = 0;
      HRESULT hr =
          capture_->GetBuffer(&data, &frames, &flags, &position, nullptr);
      if (hr == AUDCLNT_S_BUFFER_EMPTY) return S_OK;
      if (FAILED(hr)) return hr;
      if (frames == 0) return S_OK;
      OnPacket(data, frames, flags, position);
      hr = capture_->ReleaseBuffer(frames);
      if (FAILED(hr)) return hr;
    }
  }

  void OnPacket(const BYTE* data, UINT32 frames, DWORD flags, UINT64 position) {
    const PacketPlan plan =
        timeline_.OnPacket(frames, flags, position, data != nullptr);
    if (plan.discontinuity) stats_.discontinuities++;
    if (plan.gap_frames > 0) {
      stats_.gap_frames += plan.gap_frames;
      converter_->AddSilence(plan.gap_frames, &pending_);
    }
    stats_.packets++;
    stats_.frames += frames;
    if (plan.silent) {
      // i dati del pacchetto vanno ignorati
      stats_.silent_frames += frames;
      converter_->AddSilence(frames, &pending_);
    } else {
      converter_->AddFrames(data, frames, &pending_);
    }
  }

  void Emit(size_t at_least) {
    if (pending_.size() < at_least) return;
    CaptureEvent event;
    event.kind = CaptureEvent::Kind::kChunk;
    event.pcm.resize(pending_.size() * sizeof(int16_t));
    std::memcpy(event.pcm.data(), pending_.data(), event.pcm.size());
    stats_.samples_out += pending_.size();
    pending_.clear();
    shared_->Send(std::move(event));
  }

  Capture::Shared* shared_;
  ComPtr<IAudioClient2> client_;
  ComPtr<IAudioCaptureClient> capture_;
  std::unique_ptr<Mono16kConverter> converter_;
  std::vector<int16_t> pending_;
  CaptureInfo info_;
  CaptureStats stats_;
  PacketTimeline timeline_{0};
};

void CaptureThread(std::shared_ptr<Capture::Shared> shared) {
  SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_ABOVE_NORMAL);
  const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  CaptureEvent ended;
  ended.kind = CaptureEvent::Kind::kEnded;
  {
    Session session(shared.get());
    HRESULT opened = FAILED(com) ? com : session.Open();
    if (SUCCEEDED(opened)) opened = session.WaitFirstPacket();
    if (FAILED(opened)) session.Abort();
    CaptureEvent started;
    started.kind = CaptureEvent::Kind::kStarted;
    started.hr = opened;
    started.info = session.info();
    shared->Send(std::move(started));
    ended.hr = opened;
    if (SUCCEEDED(opened)) {
      ended.hr = session.Loop();
      session.Finish();
    }
    session.Release();
    ended.stats = session.stats();
    ended.channels = session.channel_report();
  }
  shared->Send(std::move(ended));
  if (SUCCEEDED(com)) CoUninitialize();
  SetEvent(shared->done_event);
}

}  // namespace

Capture::Capture(Wake wake)
    : shared_(std::make_shared<Shared>(std::move(wake))),
      thread_(CaptureThread, shared_) {}

Capture::~Capture() {
  if (!thread_.joinable()) return;
  shared_->Ask(Command::kStop);
  if (WaitForSingleObject(shared_->done_event, 3000) == WAIT_OBJECT_0) {
    thread_.join();
  } else {
    // driver bloccato: lo stato condiviso resta vivo finché il thread non esce
    thread_.detach();
  }
}

void Capture::RequestPause() { shared_->Ask(Command::kPause); }

void Capture::RequestResume() { shared_->Ask(Command::kResume); }

void Capture::RequestStop() { shared_->Ask(Command::kStop); }

void Capture::Abandon() {
  if (!thread_.joinable()) return;
  shared_->Ask(Command::kStop);
  thread_.detach();
}

std::vector<CaptureEvent> Capture::TakeEvents() {
  // prima di leggere: un evento che arriva adesso sveglia di nuovo
  shared_->wake_pending = false;
  std::lock_guard<std::mutex> lock(shared_->mutex);
  std::vector<CaptureEvent> out(
      std::make_move_iterator(shared_->events.begin()),
      std::make_move_iterator(shared_->events.end()));
  shared_->events.clear();
  return out;
}

}  // namespace rawmic
