#ifndef RUNNER_MEDIA_CONTROLS_H_
#define RUNNER_MEDIA_CONTROLS_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <shobjidl.h>
#include <windows.h>
#include <windows.media.h>
#include <wrl/client.h>

#include <map>
#include <memory>
#include <string>

// Controlli multimediali di Windows per le registrazioni riascoltate (canale
// "io.github.simomagnus.universitynotes/riproduzione", vedi
// lib/core/services/system_media.dart):
// - pannello multimediale del sistema (System Media Transport Controls: il
//   riquadro sopra il volume e nelle Impostazioni rapide, i tasti
//   multimediali della tastiera e delle cuffie) con titolo, corso, posizione
//   e play/pausa; −15 e +15 secondi al posto di brano precedente e
//   successivo (il pannello non ha altri pulsanti);
// - cinque pulsanti nell'anteprima dell'icona sulla barra delle
//   applicazioni (ITaskbarList3): −30, −15, play/pausa, +15, +30, con le
//   icone chiare o scure secondo il tema della barra.
// Metodi: "update" {title, subtitle, durationMs, positionMs, playing, rate,
// labels} e "clear"; verso Flutter "command" {action, seconds?,
// positionMs?}. Interfacce ABI di Windows.Media (niente eccezioni
// C++/WinRT); i pulsanti del pannello arrivano su un altro thread e si
// passano alla finestra con un messaggio (HandleMessage).
class MediaControlsChannel {
 public:
  MediaControlsChannel(flutter::BinaryMessenger* messenger, HWND hwnd);
  ~MediaControlsChannel();

  // Messaggi della finestra principale: pulsanti dell'anteprima
  // (WM_COMMAND), pulsanti del pannello, barra delle applicazioni ricreata,
  // cambio di tema. true se il messaggio è stato consumato.
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void Update(const flutter::EncodableMap& args);
  void Clear();
  void Send(const char* action, int seconds = 0, int64_t position_ms = -1);

  bool EnsureSmtc();
  void UpdateSmtc();
  void UpdateThumbButtons();
  void LoadIcons();
  void FreeIcons();
  std::wstring Label(const char* key) const;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HWND hwnd_;

  // stato mandato dall'app
  bool active_ = false;
  std::wstring title_;
  std::wstring subtitle_;
  int64_t duration_ms_ = 0;
  int64_t position_ms_ = 0;
  bool playing_ = false;
  double rate_ = 1;
  std::map<std::string, std::wstring> labels_;

  Microsoft::WRL::ComPtr<ABI::Windows::Media::ISystemMediaTransportControls>
      smtc_;
  EventRegistrationToken button_token_{};
  EventRegistrationToken position_token_{};
  bool smtc_failed_ = false;

  Microsoft::WRL::ComPtr<ITaskbarList3> taskbar_;
  bool thumbs_added_ = false;
  // icone di −30, −15, play, pausa, +15, +30
  HICON icons_[6] = {};
  bool icons_light_ = false;
};

#endif  // RUNNER_MEDIA_CONTROLS_H_
