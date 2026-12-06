#ifndef RUNNER_ASSOC_HANDLERS_H_
#define RUNNER_ASSOC_HANDLERS_H_

#include <string>
#include <vector>

// Programmi che Windows indica per un tipo di file (SHAssocEnumHandlers), per
// la scheda «Con cosa vuoi aprirlo?» di UniNotes. Senza dipendenze da Flutter:
// si può provare da sola.
//
// L'identificativo non è il percorso del programma ma una sua impronta: l'app
// lo salva nelle impostazioni, e da lì nessuno può indicare un programma da
// avviare. All'apertura si rifà l'elenco e si avvia solo il programma con
// quell'impronta.

struct AssocHandlerInfo {
  std::wstring id;
  std::wstring name;
  bool recommended = false;
};

// Elenco per l'estensione di `path`: prima i programmi consigliati da Windows,
// poi gli altri, senza doppioni e senza UniNotes. Non avvia niente. Vuoto se il
// file non ha estensione o Windows non ne indica. Serve COM già inizializzato.
std::vector<AssocHandlerInfo> ListAssocHandlers(const std::wstring& path);

struct AssocHandlerIcon {
  std::wstring id;
  std::vector<unsigned char> png;
};

// Icone (PNG di circa `size` pixel) dei programmi di ListAssocHandlers per
// l'estensione di `path`, con lo stesso identificativo. I programmi senza
// un'icona leggibile non ci sono (la scheda usa quella generica). Solo
// lettura; serve COM già inizializzato.
std::vector<AssocHandlerIcon> ListAssocHandlerIcons(const std::wstring& path,
                                                    int size);

enum class AssocOpenResult { kOk, kUnknownHandler, kError };

// Apre `path` con il programma `id`, se è ancora nell'elenco di
// ListAssocHandlers per quell'estensione.
AssocOpenResult OpenWithAssocHandler(const std::wstring& path,
                                     const std::wstring& id);

#endif  // RUNNER_ASSOC_HANDLERS_H_
