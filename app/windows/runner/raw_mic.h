#ifndef RUNNER_RAW_MIC_H_
#define RUNNER_RAW_MIC_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>

#include "raw_mic_capture.h"

// Registrazione delle lezioni senza gli effetti audio del driver (canale
// "io.github.simomagnus.universitynotes/microfono_grezzo", vedi
// lib/features/notes/recorder/raw_mic.dart; dettagli in raw_mic_capture.h):
// - "start" {session}: risponde quando arriva il primo pacchetto di audio, o
//   quando è chiaro che non arriva ({ok, hr, rawSupported, rate, channels,
//   bits, float, effects});
// - "pause", "resume" {session}: rispondono a flusso fermo o ripartito,
//   dopo l'audio rimasto;
// - "stop" {session}: risponde subito, poi l'audio rimasto e "ended".
// Verso Flutter (con "session"): "pcm" {data}, "ended" {hr, frames,
// samples, silentFrames, gapFrames, discontinuities, restarts, stuckAllSeconds,
// stuckAnySeconds, channels, channelRms,
// channelCorrelation, strongestChannel, strongestSeconds, channelSwitches}.
//
// Sul thread della piattaforma non si aspetta mai il thread di cattura: con il
// motore di Flutter 3.47 è lo stesso thread di Dart, e InvokeMethod esegue
// subito il gestore in Dart, mentre le risposte alle chiamate arrivano dopo
// (quindi "pcm" e "ended" possono precedere la risposta a "start" o "resume").
//
// Il thread di cattura mette gli eventi in coda e sveglia la finestra con
// kRawMicMessage: tutto ciò che va a Flutter parte dal thread della
// piattaforma, nell'ordine in cui è successo.
constexpr UINT kRawMicMessage = WM_APP + 0x43;

class RawMicChannel {
 public:
  RawMicChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~RawMicChannel();

  // Da chiamare dal gestore dei messaggi della finestra: true se il messaggio
  // era del microfono grezzo.
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  using Result = flutter::MethodResult<flutter::EncodableValue>;

  void HandleMethodCall(const flutter::MethodCall<flutter::EncodableValue>& call,
                        std::unique_ptr<Result> result);
  void HandleEvent(rawmic::CaptureEvent& event);
  void Send(const char* method, flutter::EncodableMap args);
  void FinishPending();
  void DropCapture();

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HWND window_;
  int session_ = 0;
  std::unique_ptr<rawmic::Capture> capture_;
  std::unique_ptr<Result> pending_start_;
  std::unique_ptr<Result> pending_pause_;
  std::unique_ptr<Result> pending_resume_;
};

#endif  // RUNNER_RAW_MIC_H_
