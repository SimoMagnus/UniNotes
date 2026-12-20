#include "media_controls.h"

#include <flutter/standard_method_codec.h>
#include <roapi.h>
#include <systemmediatransportcontrolsinterop.h>
#include <windows.foundation.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>

#include <variant>

#include "resource.h"

using ABI::Windows::Foundation::ITypedEventHandler;
using ABI::Windows::Foundation::TimeSpan;
using ABI::Windows::Media::IMusicDisplayProperties;
using ABI::Windows::Media::IPlaybackPositionChangeRequestedEventArgs;
using ABI::Windows::Media::ISystemMediaTransportControls;
using ABI::Windows::Media::ISystemMediaTransportControls2;
using ABI::Windows::Media::ISystemMediaTransportControlsButtonPressedEventArgs;
using ABI::Windows::Media::ISystemMediaTransportControlsDisplayUpdater;
using ABI::Windows::Media::ISystemMediaTransportControlsTimelineProperties;
using ABI::Windows::Media::MediaPlaybackStatus;
using ABI::Windows::Media::MediaPlaybackType;
using ABI::Windows::Media::PlaybackPositionChangeRequestedEventArgs;
using ABI::Windows::Media::SystemMediaTransportControls;
using ABI::Windows::Media::SystemMediaTransportControlsButton;
using ABI::Windows::Media::SystemMediaTransportControlsButtonPressedEventArgs;
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HStringReference;

namespace {

constexpr char kChannelName[] =
    "io.github.simomagnus.universitynotes/riproduzione";

// Pulsante del pannello premuto (wparam: SystemMediaTransportControlsButton).
constexpr UINT kSmtcButtonMessage = WM_APP + 0x61;
// Posizione scelta nel pannello (lparam: millisecondi).
constexpr UINT kSmtcSeekMessage = WM_APP + 0x62;

// Id dei pulsanti dell'anteprima: −30, −15, play/pausa, +15, +30.
constexpr UINT kThumbBase = 0x5100;
constexpr int kThumbCount = 5;
constexpr int kThumbSeconds[kThumbCount] = {-30, -15, 0, 15, 30};

// Salto dei pulsanti «precedente» e «successivo» del pannello.
constexpr int kPanelJump = 15;

// Icone: indice in icons_ → risorsa (tema scuro della barra: glifo chiaro).
constexpr int kIconBack30 = 0;
constexpr int kIconBack15 = 1;
constexpr int kIconPlay = 2;
constexpr int kIconPause = 3;
constexpr int kIconForward15 = 4;
constexpr int kIconForward30 = 5;
constexpr int kIconsLight[6] = {
    IDI_MEDIA_INDIETRO30_CHIARO, IDI_MEDIA_INDIETRO15_CHIARO,
    IDI_MEDIA_PLAY_CHIARO,       IDI_MEDIA_PAUSA_CHIARO,
    IDI_MEDIA_AVANTI15_CHIARO,   IDI_MEDIA_AVANTI30_CHIARO};
constexpr int kIconsDark[6] = {
    IDI_MEDIA_INDIETRO30_SCURO, IDI_MEDIA_INDIETRO15_SCURO,
    IDI_MEDIA_PLAY_SCURO,       IDI_MEDIA_PAUSA_SCURO,
    IDI_MEDIA_AVANTI15_SCURO,   IDI_MEDIA_AVANTI30_SCURO};

UINT TaskbarCreatedMessage() {
  static const UINT message = ::RegisterWindowMessageW(L"TaskbarButtonCreated");
  return message;
}

std::wstring Wide(const std::string& s) {
  if (s.empty()) return std::wstring();
  const int n = ::MultiByteToWideChar(CP_UTF8, 0, s.data(),
                                      static_cast<int>(s.size()), nullptr, 0);
  std::wstring out(n, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                        out.data(), n);
  return out;
}

const flutter::EncodableValue* Find(const flutter::EncodableMap& args,
                                    const char* key) {
  const auto it = args.find(flutter::EncodableValue(key));
  return it == args.end() ? nullptr : &it->second;
}

std::string ReadString(const flutter::EncodableMap& args, const char* key) {
  const auto* v = Find(args, key);
  if (v == nullptr) return std::string();
  if (const auto* s = std::get_if<std::string>(v)) return *s;
  return std::string();
}

int64_t ReadInt(const flutter::EncodableMap& args, const char* key) {
  const auto* v = Find(args, key);
  if (v == nullptr) return 0;
  if (const auto* i = std::get_if<int64_t>(v)) return *i;
  if (const auto* i = std::get_if<int32_t>(v)) return *i;
  if (const auto* d = std::get_if<double>(v)) return static_cast<int64_t>(*d);
  return 0;
}

double ReadDouble(const flutter::EncodableMap& args, const char* key,
                  double fallback) {
  const auto* v = Find(args, key);
  if (v == nullptr) return fallback;
  if (const auto* d = std::get_if<double>(v)) return *d;
  if (const auto* i = std::get_if<int64_t>(v)) return static_cast<double>(*i);
  if (const auto* i = std::get_if<int32_t>(v)) return static_cast<double>(*i);
  return fallback;
}

bool ReadBool(const flutter::EncodableMap& args, const char* key) {
  const auto* v = Find(args, key);
  if (v == nullptr) return false;
  if (const auto* b = std::get_if<bool>(v)) return *b;
  return false;
}

// Barra delle applicazioni chiara (tema chiaro del sistema).
bool TaskbarIsLight() {
  DWORD value = 0;
  DWORD size = sizeof(value);
  if (::RegGetValueW(
          HKEY_CURRENT_USER,
          L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
          L"SystemUsesLightTheme", RRF_RT_REG_DWORD, nullptr, &value,
          &size) != ERROR_SUCCESS) {
    return false;
  }
  return value != 0;
}

TimeSpan Span(int64_t ms) {
  TimeSpan t;
  t.Duration = ms * 10000;  // passi da 100 ns
  return t;
}

}  // namespace

MediaControlsChannel::MediaControlsChannel(flutter::BinaryMessenger* messenger,
                                           HWND hwnd)
    : hwnd_(hwnd) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });
  TaskbarCreatedMessage();
}

MediaControlsChannel::~MediaControlsChannel() {
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  if (smtc_) {
    smtc_->remove_ButtonPressed(button_token_);
    ComPtr<ISystemMediaTransportControls2> smtc2;
    if (SUCCEEDED(smtc_.As(&smtc2))) {
      smtc2->remove_PlaybackPositionChangeRequested(position_token_);
    }
    smtc_->put_IsEnabled(false);
  }
  FreeIcons();
}

void MediaControlsChannel::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "update") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (args == nullptr) {
      result->Success(flutter::EncodableValue(false));
      return;
    }
    Update(*args);
    result->Success(flutter::EncodableValue(true));
  } else if (call.method_name() == "clear") {
    Clear();
    result->Success(flutter::EncodableValue(true));
  } else {
    result->NotImplemented();
  }
}

void MediaControlsChannel::Update(const flutter::EncodableMap& args) {
  active_ = true;
  title_ = Wide(ReadString(args, "title"));
  subtitle_ = Wide(ReadString(args, "subtitle"));
  duration_ms_ = ReadInt(args, "durationMs");
  position_ms_ = ReadInt(args, "positionMs");
  playing_ = ReadBool(args, "playing");
  rate_ = ReadDouble(args, "rate", 1);
  if (const auto* v = Find(args, "labels")) {
    if (const auto* m = std::get_if<flutter::EncodableMap>(v)) {
      labels_.clear();
      for (const auto& [k, value] : *m) {
        const auto* key = std::get_if<std::string>(&k);
        const auto* text = std::get_if<std::string>(&value);
        if (key != nullptr && text != nullptr) labels_[*key] = Wide(*text);
      }
    }
  }
  UpdateSmtc();
  UpdateThumbButtons();
}

void MediaControlsChannel::Clear() {
  active_ = false;
  if (smtc_) {
    smtc_->put_PlaybackStatus(MediaPlaybackStatus::MediaPlaybackStatus_Closed);
    ComPtr<ISystemMediaTransportControlsDisplayUpdater> updater;
    if (SUCCEEDED(smtc_->get_DisplayUpdater(&updater))) {
      updater->ClearAll();
      updater->Update();
    }
    smtc_->put_IsEnabled(false);
  }
  UpdateThumbButtons();
}

void MediaControlsChannel::Send(const char* action, int seconds,
                                int64_t position_ms) {
  if (!channel_) return;
  flutter::EncodableMap args{
      {flutter::EncodableValue("action"), flutter::EncodableValue(action)}};
  if (seconds != 0) {
    args[flutter::EncodableValue("seconds")] = flutter::EncodableValue(seconds);
  }
  if (position_ms >= 0) {
    args[flutter::EncodableValue("positionMs")] =
        flutter::EncodableValue(position_ms);
  }
  channel_->InvokeMethod("command",
                         std::make_unique<flutter::EncodableValue>(args));
}

std::wstring MediaControlsChannel::Label(const char* key) const {
  const auto it = labels_.find(key);
  return it == labels_.end() ? std::wstring() : it->second;
}

bool MediaControlsChannel::EnsureSmtc() {
  if (smtc_) return true;
  if (smtc_failed_) return false;
  smtc_failed_ = true;  // un solo tentativo
  ComPtr<ISystemMediaTransportControlsInterop> interop;
  HRESULT hr = ::RoGetActivationFactory(
      HStringReference(RuntimeClass_Windows_Media_SystemMediaTransportControls)
          .Get(),
      IID_PPV_ARGS(&interop));
  if (FAILED(hr)) return false;
  ComPtr<ISystemMediaTransportControls> smtc;
  hr = interop->GetForWindow(hwnd_, IID_PPV_ARGS(&smtc));
  if (FAILED(hr) || !smtc) return false;
  HWND hwnd = hwnd_;
  // pulsanti premuti: arrivano su un altro thread, si passano alla finestra
  smtc->add_ButtonPressed(
      Callback<ITypedEventHandler<
          SystemMediaTransportControls*,
          SystemMediaTransportControlsButtonPressedEventArgs*>>(
          [hwnd](ISystemMediaTransportControls*,
                 ISystemMediaTransportControlsButtonPressedEventArgs* args)
              -> HRESULT {
            SystemMediaTransportControlsButton button{};
            if (args != nullptr && SUCCEEDED(args->get_Button(&button))) {
              ::PostMessageW(hwnd, kSmtcButtonMessage,
                             static_cast<WPARAM>(button), 0);
            }
            return S_OK;
          })
          .Get(),
      &button_token_);
  ComPtr<ISystemMediaTransportControls2> smtc2;
  if (SUCCEEDED(smtc.As(&smtc2))) {
    smtc2->add_PlaybackPositionChangeRequested(
        Callback<ITypedEventHandler<SystemMediaTransportControls*,
                                    PlaybackPositionChangeRequestedEventArgs*>>(
            [hwnd](ISystemMediaTransportControls*,
                   IPlaybackPositionChangeRequestedEventArgs* args) -> HRESULT {
              TimeSpan t{};
              if (args != nullptr &&
                  SUCCEEDED(args->get_RequestedPlaybackPosition(&t))) {
                ::PostMessageW(hwnd, kSmtcSeekMessage, 0,
                               static_cast<LPARAM>(t.Duration / 10000));
              }
              return S_OK;
            })
            .Get(),
        &position_token_);
  }
  smtc->put_IsPlayEnabled(true);
  smtc->put_IsPauseEnabled(true);
  smtc->put_IsPreviousEnabled(true);
  smtc->put_IsNextEnabled(true);
  smtc->put_IsStopEnabled(true);
  smtc->put_IsFastForwardEnabled(true);
  smtc->put_IsRewindEnabled(true);
  smtc_ = smtc;
  smtc_failed_ = false;
  return true;
}

void MediaControlsChannel::UpdateSmtc() {
  if (!EnsureSmtc()) return;
  smtc_->put_IsEnabled(true);
  smtc_->put_PlaybackStatus(
      playing_ ? MediaPlaybackStatus::MediaPlaybackStatus_Playing
               : MediaPlaybackStatus::MediaPlaybackStatus_Paused);
  ComPtr<ISystemMediaTransportControlsDisplayUpdater> updater;
  if (SUCCEEDED(smtc_->get_DisplayUpdater(&updater))) {
    updater->put_Type(MediaPlaybackType::MediaPlaybackType_Music);
    ComPtr<IMusicDisplayProperties> music;
    if (SUCCEEDED(updater->get_MusicProperties(&music))) {
      music->put_Title(HStringReference(title_.c_str(),
                                        static_cast<UINT32>(title_.size()))
                           .Get());
      music->put_Artist(HStringReference(subtitle_.c_str(),
                                         static_cast<UINT32>(subtitle_.size()))
                            .Get());
    }
    updater->Update();
  }
  ComPtr<ISystemMediaTransportControls2> smtc2;
  if (SUCCEEDED(smtc_.As(&smtc2))) {
    smtc2->put_PlaybackRate(rate_);
    ComPtr<IInspectable> inspectable;
    if (SUCCEEDED(::RoActivateInstance(
            HStringReference(
                RuntimeClass_Windows_Media_SystemMediaTransportControlsTimelineProperties)
                .Get(),
            &inspectable))) {
      ComPtr<ISystemMediaTransportControlsTimelineProperties> timeline;
      if (SUCCEEDED(inspectable.As(&timeline))) {
        timeline->put_StartTime(Span(0));
        timeline->put_EndTime(Span(duration_ms_));
        timeline->put_MinSeekTime(Span(0));
        timeline->put_MaxSeekTime(Span(duration_ms_));
        timeline->put_Position(Span(position_ms_));
        smtc2->UpdateTimelineProperties(timeline.Get());
      }
    }
  }
}

void MediaControlsChannel::LoadIcons() {
  const bool light = TaskbarIsLight();
  if (icons_[0] != nullptr && light == icons_light_) return;
  FreeIcons();
  icons_light_ = light;
  const UINT dpi = ::GetDpiForWindow(hwnd_);
  const int size = ::GetSystemMetricsForDpi(SM_CXSMICON, dpi > 0 ? dpi : 96);
  const int* ids = light ? kIconsDark : kIconsLight;
  for (int i = 0; i < 6; i++) {
    icons_[i] = static_cast<HICON>(::LoadImageW(
        ::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(ids[i]), IMAGE_ICON,
        size, size, LR_DEFAULTCOLOR));
  }
}

void MediaControlsChannel::FreeIcons() {
  for (auto& icon : icons_) {
    if (icon != nullptr) ::DestroyIcon(icon);
    icon = nullptr;
  }
}

void MediaControlsChannel::UpdateThumbButtons() {
  // mai aggiunti e niente da mostrare: nulla da fare
  if (!active_ && !thumbs_added_) return;
  if (!taskbar_) {
    if (FAILED(::CoCreateInstance(CLSID_TaskbarList, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&taskbar_))) ||
        FAILED(taskbar_->HrInit())) {
      taskbar_ = nullptr;
      return;
    }
  }
  LoadIcons();
  const int icon_of[kThumbCount] = {kIconBack30, kIconBack15,
                                    playing_ ? kIconPause : kIconPlay,
                                    kIconForward15, kIconForward30};
  const char* label_of[kThumbCount] = {"back30", "back15",
                                       playing_ ? "pause" : "play",
                                       "forward15", "forward30"};
  THUMBBUTTON buttons[kThumbCount] = {};
  for (int i = 0; i < kThumbCount; i++) {
    THUMBBUTTON& b = buttons[i];
    b.dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
    b.iId = kThumbBase + i;
    b.hIcon = icons_[icon_of[i]];
    const std::wstring tip = Label(label_of[i]);
    wcsncpy_s(b.szTip, tip.c_str(), _TRUNCATE);
    // tolti i controlli: i pulsanti non si possono rimuovere, si nascondono
    b.dwFlags = active_ ? THBF_ENABLED : THBF_HIDDEN;
  }
  if (!thumbs_added_) {
    if (SUCCEEDED(taskbar_->ThumbBarAddButtons(hwnd_, kThumbCount, buttons))) {
      thumbs_added_ = true;
    }
  } else {
    taskbar_->ThumbBarUpdateButtons(hwnd_, kThumbCount, buttons);
  }
}

bool MediaControlsChannel::HandleMessage(UINT message, WPARAM wparam,
                                         LPARAM lparam) {
  if (message == kSmtcButtonMessage) {
    switch (static_cast<SystemMediaTransportControlsButton>(wparam)) {
      case SystemMediaTransportControlsButton::
          SystemMediaTransportControlsButton_Play:
        Send("play");
        break;
      case SystemMediaTransportControlsButton::
          SystemMediaTransportControlsButton_Pause:
      case SystemMediaTransportControlsButton::
          SystemMediaTransportControlsButton_Stop:
        Send("pause");
        break;
      case SystemMediaTransportControlsButton::
          SystemMediaTransportControlsButton_Previous:
      case SystemMediaTransportControlsButton::
          SystemMediaTransportControlsButton_Rewind:
        Send("seekBy", -kPanelJump);
        break;
      case SystemMediaTransportControlsButton::
          SystemMediaTransportControlsButton_Next:
      case SystemMediaTransportControlsButton::
          SystemMediaTransportControlsButton_FastForward:
        Send("seekBy", kPanelJump);
        break;
      default:
        break;
    }
    return true;
  }
  if (message == kSmtcSeekMessage) {
    Send("seekTo", 0, static_cast<int64_t>(lparam));
    return true;
  }
  if (message == WM_COMMAND && HIWORD(wparam) == THBN_CLICKED) {
    const UINT id = LOWORD(wparam);
    if (id < kThumbBase || id >= kThumbBase + kThumbCount) return false;
    const int seconds = kThumbSeconds[id - kThumbBase];
    if (seconds == 0) {
      Send("toggle");
    } else {
      Send("seekBy", seconds);
    }
    return true;
  }
  if (message == TaskbarCreatedMessage()) {
    // Esplora risorse riavviato: barra nuova, pulsanti da rimettere
    thumbs_added_ = false;
    taskbar_ = nullptr;
    if (active_) UpdateThumbButtons();
    return false;
  }
  if (message == WM_SETTINGCHANGE && thumbs_added_) {
    // tema chiaro o scuro cambiato: icone del colore giusto
    if (TaskbarIsLight() != icons_light_) UpdateThumbButtons();
    return false;
  }
  return false;
}
