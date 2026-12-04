#include "raw_mic.h"

#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <utility>
#include <variant>
#include <vector>

namespace {

constexpr char kChannelName[] =
    "io.github.simomagnus.universitynotes/microfono_grezzo";

using flutter::EncodableMap;
using flutter::EncodableValue;

int ReadSession(const EncodableValue* arguments, int fallback) {
  const auto* args = std::get_if<EncodableMap>(arguments);
  if (!args) return fallback;
  const auto it = args->find(EncodableValue("session"));
  if (it == args->end()) return fallback;
  if (const auto* v = std::get_if<int32_t>(&it->second)) return *v;
  if (const auto* v = std::get_if<int64_t>(&it->second)) {
    return static_cast<int>(*v);
  }
  return fallback;
}

EncodableValue Count(uint64_t v) {
  return EncodableValue(static_cast<int64_t>(v));
}

}  // namespace

RawMicChannel::RawMicChannel(flutter::BinaryMessenger* messenger, HWND window)
    : window_(window) {
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleMethodCall(call, std::move(result));
  });
}

RawMicChannel::~RawMicChannel() {
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  FinishPending();
  // app che si chiude con la registrazione in corso: niente thread né
  // microfono aperti dopo il motore (qui e solo qui si aspetta, con un limite)
  capture_.reset();
}

// Il thread sul thread della piattaforma non si aspetta: è anche quello di
// Dart, e un driver bloccato fermerebbe l'interfaccia.
void RawMicChannel::DropCapture() {
  if (!capture_) return;
  capture_->Abandon();
  capture_.reset();
}

void RawMicChannel::HandleMethodCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<Result> result) {
  const std::string& method = call.method_name();
  if (method == "start") {
    // una cattura rimasta (Dart riavviato, driver bloccato)
    DropCapture();
    FinishPending();
    session_ = ReadSession(call.arguments(), session_ + 1);
    pending_start_ = std::move(result);
    const HWND window = window_;
    capture_ = std::make_unique<rawmic::Capture>([window]() {
      return PostMessage(window, kRawMicMessage, 0, 0) != FALSE;
    });
  } else if (method == "pause") {
    if (!capture_ || pending_pause_) {
      result->Success();
      return;
    }
    pending_pause_ = std::move(result);
    capture_->RequestPause();
  } else if (method == "resume") {
    if (!capture_) {
      result->Error("microfono", "Il microfono si è fermato");
      return;
    }
    if (pending_resume_) {
      result->Success();
      return;
    }
    pending_resume_ = std::move(result);
    capture_->RequestResume();
  } else if (method == "stop") {
    result->Success();
    if (capture_) {
      capture_->RequestStop();
    } else {
      Send("ended", {});
    }
  } else {
    result->NotImplemented();
  }
}

void RawMicChannel::Send(const char* method, EncodableMap args) {
  if (!channel_) return;
  args[EncodableValue("session")] = EncodableValue(session_);
  channel_->InvokeMethod(method,
                         std::make_unique<EncodableValue>(std::move(args)));
}

// Niente richieste senza risposta: il Future in Dart resterebbe appeso.
void RawMicChannel::FinishPending() {
  if (pending_start_) {
    EncodableMap out;
    out[EncodableValue("ok")] = EncodableValue(false);
    pending_start_->Success(EncodableValue(out));
    pending_start_.reset();
  }
  if (pending_pause_) {
    pending_pause_->Success();
    pending_pause_.reset();
  }
  if (pending_resume_) {
    pending_resume_->Error("microfono", "Il microfono si è fermato");
    pending_resume_.reset();
  }
}

void RawMicChannel::HandleEvent(rawmic::CaptureEvent& event) {
  using Kind = rawmic::CaptureEvent::Kind;
  switch (event.kind) {
    case Kind::kStarted:
      if (pending_start_) {
        EncodableMap out;
        out[EncodableValue("ok")] = EncodableValue(SUCCEEDED(event.hr));
        out[EncodableValue("hr")] = EncodableValue(static_cast<int32_t>(event.hr));
        out[EncodableValue("rawSupported")] =
            EncodableValue(event.info.raw_supported);
        out[EncodableValue("rate")] = EncodableValue(event.info.rate);
        out[EncodableValue("channels")] = EncodableValue(event.info.channels);
        out[EncodableValue("bits")] = EncodableValue(event.info.bits);
        out[EncodableValue("float")] = EncodableValue(event.info.is_float);
        out[EncodableValue("effects")] = EncodableValue(event.info.effects_on);
        pending_start_->Success(EncodableValue(out));
        pending_start_.reset();
      }
      break;
    case Kind::kChunk: {
      EncodableMap args;
      args[EncodableValue("data")] = EncodableValue(std::move(event.pcm));
      Send("pcm", std::move(args));
      break;
    }
    case Kind::kPaused:
      if (pending_pause_) {
        pending_pause_->Success();
        pending_pause_.reset();
      }
      break;
    case Kind::kResumed:
      if (pending_resume_) {
        if (SUCCEEDED(event.hr)) {
          pending_resume_->Success();
        } else {
          pending_resume_->Error("microfono", "Il microfono non è ripartito");
        }
        pending_resume_.reset();
      }
      break;
    case Kind::kEnded: {
      FinishPending();
      EncodableMap args;
      args[EncodableValue("hr")] = EncodableValue(static_cast<int32_t>(event.hr));
      args[EncodableValue("frames")] = Count(event.stats.frames);
      args[EncodableValue("samples")] = Count(event.stats.samples_out);
      args[EncodableValue("silentFrames")] = Count(event.stats.silent_frames);
      args[EncodableValue("gapFrames")] = Count(event.stats.gap_frames);
      args[EncodableValue("discontinuities")] =
          EncodableValue(static_cast<int64_t>(event.stats.discontinuities));
      args[EncodableValue("restarts")] =
          EncodableValue(static_cast<int64_t>(event.stats.restarts));
      const rawmic::ChannelReport& channels = event.channels;
      args[EncodableValue("channels")] = EncodableValue(channels.channels);
      args[EncodableValue("stuckAllSeconds")] =
          EncodableValue(channels.stuck_all_seconds);
      args[EncodableValue("stuckAnySeconds")] =
          EncodableValue(channels.stuck_any_seconds);
      if (channels.analyzed) {
        flutter::EncodableList rms;
        flutter::EncodableList correlation;
        for (int c = 0; c < channels.channels; c++) {
          rms.push_back(EncodableValue(channels.rms_db[c]));
          correlation.push_back(EncodableValue(channels.correlation[c]));
        }
        args[EncodableValue("channelRms")] = EncodableValue(std::move(rms));
        args[EncodableValue("channelCorrelation")] =
            EncodableValue(std::move(correlation));
        args[EncodableValue("strongestChannel")] =
            EncodableValue(channels.strongest);
        args[EncodableValue("strongestSeconds")] =
            EncodableValue(channels.strongest_seconds);
        args[EncodableValue("channelSwitches")] =
            EncodableValue(static_cast<int64_t>(channels.switches));
      }
      Send("ended", std::move(args));
      break;
    }
  }
}

bool RawMicChannel::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  if (message != kRawMicMessage) return false;
  if (!capture_) return true;
  bool ended = false;
  std::vector<rawmic::CaptureEvent> events = capture_->TakeEvents();
  for (auto& event : events) {
    ended = ended || event.kind == rawmic::CaptureEvent::Kind::kEnded;
    HandleEvent(event);
  }
  if (ended) DropCapture();
  return true;
}
