#ifndef RUNNER_OPEN_WITH_H_
#define RUNNER_OPEN_WITH_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>

// Esito di "handlerIcons", letto in un altro thread (lParam: IconsJob*).
constexpr UINT kOpenWithIconsMessage = WM_APP + 0x53;

// «Apri con…» dell'app (canale "io.github.simomagnus.universitynotes/apri_con",
// vedi lib/core/services/external_launcher.dart):
// - "openWith" {path}: la finestra di Windows «Come vuoi aprire questo
//   file?» (SHOpenWithDialog con OAIF_ALLOW_REGISTRATION | OAIF_EXEC):
//   l'utente sceglie l'app (e, se vuole, la rende predefinita) e il file
//   si apre con quella. Risponde "ok", "annullato" o "errore".
//   La finestra è modale rispetto a quella dell'app.
// - "listHandlers" {path}: i programmi che Windows indica per quel tipo di file
//   ({id, name, recommended}, vedi assoc_handlers.h). Non avvia niente.
// - "openWithHandler" {path, id}: apre il file con il programma `id`, se è
//   ancora in quell'elenco. Risponde "ok", "sconosciuto" o "errore".
// - "handlerIcons" {path, size}: icone dei programmi di listHandlers
//   ({id: PNG}). Si leggono in un thread a parte (estrarre e convertire le
//   icone di 10-30 programmi richiede tempo: sul thread della finestra la
//   bloccherebbe proprio mentre si apre la scheda); la risposta torna sul
//   thread della finestra con kOpenWithIconsMessage.
class OpenWithChannel {
 public:
  OpenWithChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~OpenWithChannel();

  // Messaggi della finestra: true se era la risposta di "handlerIcons".
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HWND window_;
};

#endif  // RUNNER_OPEN_WITH_H_
