#include "assoc_handlers.h"

#include <windows.h>

#include <objbase.h>
#include <shlguid.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <set>

using Microsoft::WRL::ComPtr;

namespace {

// Limite di sicurezza per un elenco che non finisce (registro rovinato).
constexpr int kMaxHandlers = 256;

std::wstring Lower(std::wstring s) {
  if (!s.empty()) {
    CharLowerBuffW(s.data(), static_cast<DWORD>(s.size()));
  }
  return s;
}

// Estensione con il punto, da `path`; vuota se manca o non è un'estensione
// semplice («a.txt:flusso», punti o spazi finali che Windows ignora).
std::wstring ExtensionOf(const std::wstring& path) {
  const size_t slash = path.find_last_of(L"\\/");
  const size_t dot = path.rfind(L'.');
  if (dot == std::wstring::npos) return std::wstring();
  if (slash != std::wstring::npos && dot < slash) return std::wstring();
  std::wstring ext = path.substr(dot);
  if (ext.size() < 2 || ext.find(L':') != std::wstring::npos ||
      ext.find(L' ') != std::wstring::npos) {
    return std::wstring();
  }
  return ext;
}

// Impronta (FNV-1a a 64 bit) del nome minuscolo del programma: non è una
// protezione crittografica, ma una stringa che non contiene il percorso. Due
// programmi con la stessa impronta sarebbero comunque entrambi nell'elenco di
// Windows per quel tipo di file.
std::wstring HandlerId(const std::wstring& program) {
  uint64_t hash = 0xcbf29ce484222325ULL;
  for (const wchar_t c : Lower(program)) {
    hash ^= static_cast<uint64_t>(static_cast<uint16_t>(c));
    hash *= 0x100000001b3ULL;
  }
  wchar_t text[24];
  swprintf(text, 24, L"w1:%016llx", static_cast<unsigned long long>(hash));
  return std::wstring(text);
}

std::wstring TakeCoString(LPWSTR value) {
  std::wstring out;
  if (value) {
    out = value;
    CoTaskMemFree(value);
  }
  return out;
}

std::wstring ThisProgram() {
  std::wstring buffer(32768, L'\0');
  const DWORD size = GetModuleFileNameW(nullptr, buffer.data(),
                                        static_cast<DWORD>(buffer.size()));
  buffer.resize(size);
  return Lower(buffer);
}

// Chiama `visit(handler, info)` per ogni programma di `extension`, senza
// UniNotes; `visit` risponde false per fermarsi.
template <typename Visit>
void ForEachHandler(const std::wstring& extension, Visit visit) {
  ComPtr<IEnumAssocHandlers> handlers;
  if (FAILED(SHAssocEnumHandlers(extension.c_str(), ASSOC_FILTER_NONE,
                                 handlers.GetAddressOf())) ||
      !handlers) {
    return;
  }
  const std::wstring self = ThisProgram();
  for (int i = 0; i < kMaxHandlers; ++i) {
    ComPtr<IAssocHandler> handler;
    ULONG fetched = 0;
    if (handlers->Next(1, handler.GetAddressOf(), &fetched) != S_OK ||
        fetched != 1 || !handler) {
      return;
    }
    LPWSTR raw_program = nullptr;
    LPWSTR raw_name = nullptr;
    const std::wstring program =
        SUCCEEDED(handler->GetName(&raw_program)) ? TakeCoString(raw_program)
                                                  : std::wstring();
    const std::wstring name =
        SUCCEEDED(handler->GetUIName(&raw_name)) ? TakeCoString(raw_name)
                                                 : std::wstring();
    if (name.empty() || program.empty() || Lower(program) == self) continue;
    AssocHandlerInfo info;
    info.id = HandlerId(program);
    info.name = name;
    info.recommended = handler->IsRecommended() == S_OK;
    if (!visit(handler.Get(), info)) return;
  }
}

}  // namespace

std::vector<AssocHandlerInfo> ListAssocHandlers(const std::wstring& path) {
  std::vector<AssocHandlerInfo> out;
  const std::wstring extension = ExtensionOf(path);
  if (extension.empty()) return out;
  std::set<std::wstring> seen;
  ForEachHandler(extension, [&](IAssocHandler*, const AssocHandlerInfo& info) {
    if (seen.insert(info.id).second) out.push_back(info);
    return true;
  });
  std::stable_partition(
      out.begin(), out.end(),
      [](const AssocHandlerInfo& h) { return h.recommended; });
  return out;
}

AssocOpenResult OpenWithAssocHandler(const std::wstring& path,
                                     const std::wstring& id) {
  const std::wstring extension = ExtensionOf(path);
  if (extension.empty() || id.empty()) return AssocOpenResult::kUnknownHandler;
  AssocOpenResult result = AssocOpenResult::kUnknownHandler;
  ForEachHandler(extension,
                 [&](IAssocHandler* handler, const AssocHandlerInfo& info) {
                   if (info.id != id) return true;
                   // Per un solo file Microsoft indica IAssocHandler::Invoke
                   // (CreateInvoker serve per le selezioni multiple).
                   ComPtr<IShellItem> item;
                   ComPtr<IDataObject> data;
                   const bool ok =
                       SUCCEEDED(SHCreateItemFromParsingName(
                           path.c_str(), nullptr, IID_PPV_ARGS(&item))) &&
                       SUCCEEDED(item->BindToHandler(nullptr, BHID_DataObject,
                                                     IID_PPV_ARGS(&data))) &&
                       SUCCEEDED(handler->Invoke(data.Get()));
                   result = ok ? AssocOpenResult::kOk : AssocOpenResult::kError;
                   return false;
                 });
  return result;
}
