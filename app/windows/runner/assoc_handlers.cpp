#include "assoc_handlers.h"

#include <windows.h>

#include <objbase.h>
#include <shlguid.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <shobjidl.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iterator>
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

// Limite per il file di un logo delle app dello Store (un PNG piccolo).
constexpr std::streamoff kMaxLogoBytes = 2 * 1024 * 1024;

// Byte di un file PNG (logo delle app dello Store); vuoto se non lo è.
std::vector<unsigned char> ReadPng(const std::wstring& file) {
  std::ifstream in(file, std::ios::binary);
  if (!in) return {};
  in.seekg(0, std::ios::end);
  const std::streamoff size = in.tellg();
  if (size <= 8 || size > kMaxLogoBytes) return {};
  in.seekg(0, std::ios::beg);
  std::vector<unsigned char> bytes(static_cast<size_t>(size));
  in.read(reinterpret_cast<char*>(bytes.data()), size);
  if (!in) return {};
  static const unsigned char kSignature[8] = {0x89, 'P', 'N', 'G',
                                              0x0D, 0x0A, 0x1A, 0x0A};
  if (!std::equal(std::begin(kSignature), std::end(kSignature), bytes.begin()))
    return {};
  return bytes;
}

// HICON → PNG con WIC (trasparenza compresa); vuoto se non riesce.
std::vector<unsigned char> IconToPng(IWICImagingFactory* factory, HICON icon) {
  if (!factory) return {};
  ComPtr<IWICBitmap> bitmap;
  ComPtr<IStream> stream;
  ComPtr<IWICBitmapEncoder> encoder;
  ComPtr<IWICBitmapFrameEncode> frame;
  UINT width = 0;
  UINT height = 0;
  WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
  if (FAILED(factory->CreateBitmapFromHICON(icon, &bitmap)) ||
      FAILED(bitmap->GetSize(&width, &height)) || width == 0 ||
      height == 0 ||
      FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) ||
      FAILED(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr,
                                    &encoder)) ||
      FAILED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache)) ||
      FAILED(encoder->CreateNewFrame(&frame, nullptr)) ||
      FAILED(frame->Initialize(nullptr)) ||
      FAILED(frame->SetSize(width, height)) ||
      FAILED(frame->SetPixelFormat(&format)) ||
      FAILED(frame->WriteSource(bitmap.Get(), nullptr)) ||
      FAILED(frame->Commit()) || FAILED(encoder->Commit())) {
    return {};
  }
  STATSTG stat = {};
  HGLOBAL memory = nullptr;
  if (FAILED(stream->Stat(&stat, STATFLAG_NONAME)) ||
      FAILED(GetHGlobalFromStream(stream.Get(), &memory)) || !memory) {
    return {};
  }
  const size_t size = static_cast<size_t>(stat.cbSize.QuadPart);
  std::vector<unsigned char> out;
  const void* data = GlobalLock(memory);
  if (data && size > 0 && size <= GlobalSize(memory)) {
    const auto* begin = static_cast<const unsigned char*>(data);
    out.assign(begin, begin + size);
  }
  GlobalUnlock(memory);
  return out;
}

// Icona di `file` (exe, dll o ico; `index` come nel registro: negativo =
// identificativo della risorsa) di `size` pixel, in PNG.
std::vector<unsigned char> FileIconPng(IWICImagingFactory* factory,
                                       const std::wstring& file, int index,
                                       int size) {
  if (file.empty()) return {};
  std::wstring expanded(MAX_PATH * 4, L'\0');
  const DWORD n = ExpandEnvironmentStringsW(
      file.c_str(), expanded.data(), static_cast<DWORD>(expanded.size()));
  if (n == 0 || n > expanded.size()) return {};
  expanded.resize(n - 1);
  // virgolette intorno al percorso (capita nel registro)
  if (expanded.size() >= 2 && expanded.front() == L'"' &&
      expanded.back() == L'"') {
    expanded = expanded.substr(1, expanded.size() - 2);
  }
  HICON icon = nullptr;
  const UINT got = PrivateExtractIconsW(expanded.c_str(), index, size, size,
                                        &icon, nullptr, 1, LR_DEFAULTCOLOR);
  if (got == 0 || got == 0xFFFFFFFF || !icon) return {};
  std::vector<unsigned char> png = IconToPng(factory, icon);
  DestroyIcon(icon);
  return png;
}

// Icona di un programma: quella che indica Windows (GetIconLocation: un exe,
// una dll o, per le app dello Store, «@{pacchetto?ms-resource://…}» che si
// risolve in un PNG del pacchetto), altrimenti la prima del programma stesso.
std::vector<unsigned char> HandlerIconPng(IWICImagingFactory* factory,
                                          IAssocHandler* handler, int size) {
  LPWSTR raw_location = nullptr;
  int index = 0;
  if (SUCCEEDED(handler->GetIconLocation(&raw_location, &index))) {
    const std::wstring location = TakeCoString(raw_location);
    if (!location.empty() && location.front() == L'@') {
      wchar_t resolved[MAX_PATH * 2] = {};
      if (SUCCEEDED(SHLoadIndirectString(location.c_str(), resolved,
                                         static_cast<UINT>(std::size(resolved)),
                                         nullptr))) {
        std::vector<unsigned char> png = ReadPng(resolved);
        if (!png.empty()) return png;
        // a volte è un exe o una dll con l'indice dopo la virgola
        std::wstring text(resolved);
        int at = 0;
        const size_t comma = text.rfind(L',');
        if (comma != std::wstring::npos) {
          at = _wtoi(text.c_str() + comma + 1);
          text.resize(comma);
        }
        png = FileIconPng(factory, text, at, size);
        if (!png.empty()) return png;
      }
    } else {
      std::vector<unsigned char> png =
          FileIconPng(factory, location, index, size);
      if (!png.empty()) return png;
    }
  }
  LPWSTR raw_program = nullptr;
  if (SUCCEEDED(handler->GetName(&raw_program))) {
    return FileIconPng(factory, TakeCoString(raw_program), 0, size);
  }
  return {};
}

}  // namespace

std::vector<AssocHandlerIcon> ListAssocHandlerIcons(const std::wstring& path,
                                                    int size) {
  std::vector<AssocHandlerIcon> out;
  const std::wstring extension = ExtensionOf(path);
  if (extension.empty()) return out;
  size = std::clamp(size, 16, 256);
  // una sola fabbrica WIC per tutte le icone
  ComPtr<IWICImagingFactory> factory;
  CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                   IID_PPV_ARGS(&factory));
  std::set<std::wstring> seen;
  // limite complessivo della risposta (i loghi delle app dello Store
  // arrivano com'erano nel pacchetto, fino a 2 MB ciascuno)
  constexpr size_t kMaxTotalBytes = 8 * 1024 * 1024;
  size_t total = 0;
  ForEachHandler(extension,
                 [&](IAssocHandler* handler, const AssocHandlerInfo& info) {
                   if (!seen.insert(info.id).second) return true;
                   std::vector<unsigned char> png =
                       HandlerIconPng(factory.Get(), handler, size);
                   if (png.empty()) return true;
                   if (total + png.size() > kMaxTotalBytes) return false;
                   total += png.size();
                   out.push_back({info.id, std::move(png)});
                   return true;
                 });
  return out;
}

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
