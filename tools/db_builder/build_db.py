"""Costruisce database/corsi/<ateneo>.json, indice_corsi.json e meta.json.

Input:
- database/universita.json                (da parse_mur.py)
- data/raw/universitaly/corsi.json.gz     (da fetch_universitaly.py)
- database/contrib/*.json                 (insegnamenti, libri ed esami
                                           raccolti a mano, dagli adattatori per
                                           ateneo o dalle segnalazioni degli utenti)
- database/corsi/*.json esistenti         (si conservano insegnamenti e dati già
                                           raccolti per i corsi che restano attivi)

Regole: un dato mancante resta null / "da_aggiungere"; non si inventa nulla.

Uso:
    python tools/db_builder/build_db.py                # tutti gli atenei
    python tools/db_builder/build_db.py --solo unibo   # solo questi: gli altri file, le
        # loro voci in meta.json e in indice_corsi.json restano come sono (utile in locale,
        # dove mancano i contributi automatici database/contrib/auto degli altri atenei)
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import pathlib
import html
import re
import sys
import unicodedata
from collections import Counter, defaultdict
from difflib import SequenceMatcher
from datetime import date, datetime, timezone

import periodi_dedotti
import pulizia

ROOT = pathlib.Path(__file__).resolve().parents[2]
DB = ROOT / "database"
RAW = ROOT / "data" / "raw" / "universitaly" / "corsi.json.gz"
REPORT = ROOT / "data" / "raw" / "universitaly" / "non_associati.json"

STOP = {"universita", "degli", "studi", "di", "del", "della", "dell", "dei", "delle", "e", "the", "of",
        "telematica", "statale", "libera", "internazionale", "s", "l", "a", "per", "in", "ateneo", "alma",
        "mater", "studiorum", "university", "universitas", "istituto", "scuola", "superiore", "sede"}

# codeUn Universitaly (codice MUR dell'ateneo) -> id del database, quando il nome
# non basta a riconoscerlo. Si completa leggendo non_associati.json.
CODE_OVERRIDES: dict[str, str] = {}

NAME_OVERRIDES = {
    "alma mater studiorum universita di bologna": "unibo",
    "universita degli studi di milano bicocca": "unimib",
    "universita degli studi di milano": "unimi",
    "politecnico di milano": "polimi",
    "politecnico di torino": "polito",
    "politecnico di bari": "poliba",
    "universita degli studi di torino": "unito",
    "universita degli studi di roma la sapienza": "uniroma1",
    "universita degli studi di roma tor vergata": "uniroma2",
    "universita degli studi roma tre": "uniroma3",
    "universita degli studi di roma foro italico": "uniroma4",
    "universita degli studi di napoli federico ii": "unina",
    "universita degli studi di napoli l orientale": "unior",
    "universita degli studi di napoli parthenope": "uniparthenope",
    "universita degli studi della campania luigi vanvitelli": "unicampania",
    "universita telematica san raffaele roma": "uniroma5",
    "universita vita salute san raffaele": "unisr",
    "universita per stranieri di siena": "unistrasi",
    "universita per stranieri di perugia": "unistrapg",
    "universita degli studi di siena": "unisi",
    "universita degli studi di perugia": "unipg",
    "universita degli studi dell aquila": "univaq",
    "universita degli studi di roma unitelmasapienza": "unitelma",
}


def norm(s: str) -> str:
    s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


def slug(s: str, maxlen: int = 60) -> str:
    return norm(s).replace(" ", "-")[:maxlen].strip("-")


def tokens(s: str) -> set[str]:
    return {t for t in norm(s).split() if t not in STOP and len(t) > 1}


class Matcher:
    def __init__(self, unis: list[dict]):
        self.unis = unis
        self.index = []
        for u in unis:
            names = {u["nome"], u["sigla"]} | {s.get("nome_mur") or "" for s in u["sedi"]}
            for n in names:
                if n:
                    self.index.append((tokens(n), u["id"]))
        self.cache: dict[tuple[str, str], str | None] = {}

    def match(self, nome: str, code: str) -> str | None:
        key = (nome, code)
        if key in self.cache:
            return self.cache[key]
        res = CODE_OVERRIDES.get(code) or NAME_OVERRIDES.get(norm(nome))
        if not res:
            t = tokens(nome)
            best, score = None, 0.0
            for toks, uid in self.index:
                if not toks:
                    continue
                j = len(t & toks) / len(t | toks)
                if j > score:
                    best, score = uid, j
            res = best if score >= 0.5 else None
        self.cache[key] = res
        return res


def tipo_corso(c: dict) -> str:
    d = norm((c.get("tipoLaurea") or {}).get("descrizione") or "")
    classe = ((c.get("classe") or {}).get("codice") or "").strip()
    if classe.startswith("L-P"):
        return "LP"
    if "ciclo unico" in d or "unico" in d:
        return "LMCU"
    if "magistrale" in d:
        return "LM"
    if "triennale" in d or d == "laurea":
        return "L"
    return "altro"


LINGUA = {"IT": "it", "EN": "en", "MU": "it/en"}


def corso_da_universitaly(c: dict, uid: str) -> dict:
    classe = ((c.get("classe") or {}).get("codice") or "").strip() or None
    inter = ((c.get("classeInterclasse") or {}) or {}).get("codice")
    sede = c.get("sede")
    if isinstance(sede, dict):
        sede = sede.get("comuneDescrizione") or None
    return {
        "id": None,  # assegnato dopo, gestendo i doppioni
        "id_universitaly": str(c["id"]),
        # Universitaly a volte lascia entità HTML e caratteri invisibili nel nome («nutraceutici&#8203;»)
        "nome": re.sub(r"\s+", " ", re.sub(r"[\u200b-\u200d\ufeff]", "", html.unescape(c.get("nomeCorso") or ""))).strip(),
        "nome_en": (c.get("nomeCorsoEn") or "").strip() or None,
        "tipo": tipo_corso(c),
        "classe": classe + (f" / {inter.strip()}" if inter else "") if classe else None,
        "durata_anni": int(c["durataAnni"]) if str(c.get("durataAnni") or "").isdigit() else None,
        "sede": sede,
        "lingua": LINGUA.get(str(c.get("lingua") or "").upper()),
        "accesso": {"Libero": "libero"}.get(((c.get("programmazione") or {}).get("descrizione") or ""), "programmato")
        if c.get("programmazione") else None,
        "erogazione": ((c.get("modalitaErogazione") or {}).get("descrizione")),
        "interateneo": bool(c.get("interateneo")),
        "url": (c.get("url") or "").strip() or None,
        "stato": "da_aggiungere",
        "fonte": "https://www.universitaly.it/cerca-corsi",
        "verificato_il": date.today().isoformat(),
        "insegnamenti": [],
    }


def classe_base(c: str | None) -> set[str]:
    """'LM-77 / LM-16' -> {'LM-77','LM-16'}; 'L-25 R' -> {'L-25'}; 'L/SNT1' -> {'L/SNT1'}."""
    out = set()
    for part in re.split(r"\s*/\s*(?=L)|,|&", c or ""):
        part = re.sub(r"\s+R$", "", part.strip().upper().replace(" ", ""))
        part = part.replace("C.U.", "").replace("CU", "")
        if part:
            out.add(part)
    return out


def tipo_da_classe(classe: str | None, tipo_catalogo: str | None = None) -> str:
    c = (classe or "").upper()
    t = (tipo_catalogo or "").upper()
    if c.startswith("L-P"):
        return "LP"
    if t in ("LM5", "LM6", "LMCU", "CU") or c in {"LMG/01", "LM-41", "LM-42", "LM-46", "LM-13", "LM-85BIS", "LM-4C.U."}:
        return "LMCU"
    if c.startswith("LM") or t == "LM":
        return "LM"
    if c.startswith("L") or t == "L":
        return "L"
    return "altro"


def trova_corso(corsi: list[dict], cc: dict) -> dict | None:
    """Associa un corso dei contributi a quello di Universitaly: id, id Universitaly,
    poi nome + classe, poi solo nome o sola classe se univoci."""
    for c in corsi:
        if cc.get("id") and c["id"] == cc["id"]:
            return c
        if cc.get("id_universitaly") and c.get("id_universitaly") == str(cc["id_universitaly"]):
            return c
    def norm_nome(s: str) -> str:
        # l'apostrofo tipografico (’) si perde in norm(): "l’interculturalità" -> "linterculturalita"
        s = re.sub(r"[’‘`´]", "'", s or "")
        # nei cataloghi: "Corso di Laurea Magistrale (a ciclo unico) in Psicologia" -> "Psicologia"
        s = re.sub(r"(?i)^\s*corso di laurea(?: magistrale)?(?: a ciclo unico)?\s+in\s+", "", s)
        return norm(s)

    nome = norm_nome(cc.get("nome"))
    cl = classe_base(cc.get("classe"))
    same_name = [c for c in corsi if nome in (norm_nome(c["nome"]), norm_nome(c.get("nome_en")))]
    both = [c for c in same_name if not cl or classe_base(c.get("classe")) & cl]
    if cc.get("sede") and len(both) > 1:
        sede = norm(cc["sede"]).split()[0] if norm(cc["sede"]) else ""
        both = [c for c in both if sede and sede in norm(c.get("sede") or "")] or both
    if both:
        return both[0]
    if len(same_name) == 1:
        return same_name[0]
    if cl:
        same_cl = [c for c in corsi if classe_base(c.get("classe")) & cl and
                   (cc.get("durata_anni") in (None, c.get("durata_anni")))]
        toks = set(nome.split())
        same_cl = [c for c in same_cl if len(toks & set(norm(c["nome"]).split())) >= max(1, len(toks) // 2)]
        if len(same_cl) == 1:
            return same_cl[0]
    return None


def load_json(p: pathlib.Path, default):
    return json.loads(p.read_text(encoding="utf-8")) if p.exists() else default


def write_json(p: pathlib.Path, data) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(data, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")


def persone(d) -> set[tuple[str, str]]:
    """Docenti come coppie di parole consecutive («ostuni angela»): un nome proprio in comune
    (Giuseppe, Maria) non dice che è lo stesso docente. Negli appelli i docenti sono un testo
    («COGNOME NOME COGNOME NOME» o «COGNOME NOME, COGNOME NOME»), negli insegnamenti una lista
    di «Cognome Nome» o «Nome Cognome» (si prendono entrambi gli ordini)."""
    out: set[tuple[str, str]] = set()
    for x in (d if isinstance(d, list) else [d]):
        w = [t for t in norm(str(x or "")).split() if len(t) >= 2]
        out |= {(w[k], w[k + 1]) for k in range(len(w) - 1)}
        if isinstance(d, list) and len(w) >= 2:
            out |= {(w[-1], w[0]), (w[1], w[0])}
    return out


def _docenti_in_comune(docenti: list[str], esami: list[dict]) -> bool:
    """Almeno un docente dell'insegnamento negli appelli (nome e cognome, non solo una parola:
    prima bastava un nome proprio in comune)."""
    p = persone(docenti)
    return any(p & persone(e.get("docenti")) for e in esami)


def _chiave_url(u: str | None) -> str:
    u = (u or "").strip().lower().split("://", 1)[-1]
    return (u[4:] if u.startswith("www.") else u).rstrip("/")


class PagineCorsi:
    """Pagine dei corsi (url e url_catalogo) -> corsi. Alcune fonti di appelli sono la pagina
    degli esami di un corso (Sapienza `.../course/<id>/attendance/exams`, Bologna
    `corsi.unibo.it/laurea/<Nome>/appelli`): un appello letto lì è di quel corso, anche se il
    codice dell'attività è lo stesso in altri corsi (es. Sapienza AAF1433 «ADE» in 97 corsi,
    ognuno con i suoi appelli). Prima l'appello andava a tutti i corsi con quel codice."""

    def __init__(self, corsi: list[dict]):
        pref: dict[str, set[str]] = defaultdict(set)
        for c in corsi:
            for k in ("url", "url_catalogo", "url_esami"):  # url_esami: pagina degli appelli (unict)
                p = _chiave_url(c.get(k))
                if "/" in p:  # (solo il dominio non basta: è il sito di tutto l'ateneo o del dipartimento)
                    pref[p].add(c["id"])
        # una pagina che è l'inizio di quella di un altro corso è troppo generica (es. «corsi.unibo.it/laurea»)
        self.pref = {p: ids for p, ids in pref.items()
                     if not any(q != p and q.startswith(p + "/") for q in pref)}

    def corsi(self, e: dict) -> dict[str, str]:
        """{id corso: pagina} delle pagine che elencano l'appello (`pagine`, altrimenti `fonte`)."""
        out: dict[str, str] = {}
        for pag in e.get("pagine") or [e.get("fonte")]:
            f = _chiave_url(pag)
            migliore = max((p for p in self.pref if f == p or (f.startswith(p) and f[len(p)] in "/?#&")),
                           key=len, default=None)
            for cid in self.pref.get(migliore, ()):
                out.setdefault(cid, pag)
        return out


def appelli_del_corso(c: dict, esami: list[dict], pagine: PagineCorsi, conta: Counter) -> list[dict]:
    """Via gli appelli letti dalla pagina degli esami di altri corsi (e non di questo); a quelli
    del corso la pagina del corso come fonte."""
    out = []
    for e in esami:
        cc = pagine.corsi(e)
        if cc and c["id"] not in cc:
            conta["pagina_altro_corso"] += 1
            continue
        e = dict(e, fonte=cc[c["id"]]) if cc else dict(e)
        e.pop("pagine", None)
        out.append(e)
    return out


def appelli_dei_docenti(i: dict, out: list[dict], altri_corsi: list[set], stesso_corso: list[set],
                        conta: Counter) -> list[dict]:
    """Via gli appelli con docenti che non sono quelli dell'insegnamento ma quelli di un altro
    insegnamento con lo stesso codice (stesso codice d'attività in più corsi o canali, ognuno con
    i suoi appelli; es. UniBa 011280 «Inglese»: in ogni corso il suo docente): l'appello resta
    all'altro, che ha quei docenti. Per un altro insegnamento dello stesso corso (canali, che poi
    si uniscono) solo se a questo resta almeno un appello dei suoi docenti."""
    pi = persone(i.get("docenti"))
    if not pi or not (altri_corsi or stesso_corso):
        return out
    pe = [persone(e.get("docenti")) for e in out]
    propri = any(p & pi for p in pe)
    tenuti = []
    for e, p in zip(out, pe):
        if p and not (p & pi) and (any(p & a for a in altri_corsi) or (propri and any(p & a for a in stesso_corso))):
            conta["docente_altro_insegnamento"] += 1
            continue
        tenuti.append(e)
    return tenuti


def _ora(o) -> str:
    m = re.match(r"(\d{1,2})[:.](\d{2})", str(o or ""))
    return f"{int(m.group(1)):02d}:{m.group(2)}" if m else ""


def _pagina(u: str | None) -> str:
    return re.split(r"[?#]", _chiave_url(u), maxsplit=1)[0]


_PAROLE_VUOTE = {"di", "e", "ed", "del", "della", "delle", "dei", "degli", "dello", "il", "la", "le", "lo", "gli",
                 "in", "per", "con", "al", "alla", "alle", "da", "su", "the", "of", "and", "to", "for", "mod",
                 "modulo", "corso", "integrato", "canale", "parte", "elementi", "lab", "laboratorio", "insegnamento",
                 "esame", "prova", "scritto", "orale", "cfu"}
# titolo dell'appello di un corso integrato o di un suo modulo: nome diverso, stesso esame
_CORSO_INTEGRATO = re.compile(r"\b(c i|i c|corso integrato|integrated course|modulo|mod|module)\b")


def _parole_nome(s: str) -> set[str]:
    return {w for w in norm(s or "").split() if w not in _PAROLE_VUOTE and len(w) > 2 and not w.isdigit()}


def nomi_simili(a: str, b: str) -> bool:
    """Stesso insegnamento a meno di abbreviazioni, CFU, numeri, parole vuote e refusi
    (UniTo «CHMICA ORGANICA II»)."""
    na, nb = norm(a or ""), norm(b or "")
    if na == nb or (len(na) > 4 and na in nb) or (len(nb) > 4 and nb in na):
        return True
    if SequenceMatcher(None, na, nb).ratio() >= 0.85:
        return True
    pa, pb = _parole_nome(a), _parole_nome(b)
    return bool(pa and pb) and len(pa & pb) / min(len(pa), len(pb)) >= 0.6


class FontiAppelli:
    """Gli appelli della fonte appena riletta, per controllare quelli già nel database (la build li
    fonde con i nuovi: senza controllo resta anche una data spostata o tolta dalla fonte, che a
    volte è quella di un altro insegnamento; es. UniBas DIS0253 «Biochimica dei processi
    metabolici» con l'11/12, che nella bacheca è solo di SMF0236 «Biochimica»)."""

    def __init__(self, app: dict[str, list]):
        self.slot: dict[str, set] = defaultdict(set)  # codice -> {(data, ora)}
        self.giorni: dict[str, set] = defaultdict(set)  # codice -> {data}
        self.titoli: dict[tuple, set] = defaultdict(set)  # (codice, data, ora) -> titoli
        self.varianti: dict[str, set] = defaultdict(set)  # codice -> titoli
        self.orizzonte: dict[str, str] = {}  # pagina della fonte -> ultima data che elenca
        self.codici_pagina: dict[str, set] = defaultdict(set)  # pagina della fonte -> codici che elenca
        self.per_ora: dict[tuple, list] = defaultdict(list)  # (data, ora) -> [(codice, titolo, docenti)]
        for cod, lst in app.items():
            for e in lst:
                d, o = e.get("data") or "", _ora(e.get("ora"))
                self.slot[cod].add((d, o))
                self.per_ora[(d, o)].append((cod, e.get("titolo") or "", persone(e.get("docenti"))))
                self.giorni[cod].add(d)
                if e.get("titolo"):
                    self.titoli[(cod, d, o)].add(e["titolo"])
                    self.varianti[cod].add(e["titolo"])
                for pag in list(e.get("pagine") or []) + [e.get("fonte")]:
                    p = _pagina(pag)
                    if p and d > self.orizzonte.get(p, ""):
                        self.orizzonte[p] = d
                    if p:
                        self.codici_pagina[p].add(cod)

    def elenca(self, codici: set[str], e: dict) -> bool:
        d, o = e.get("data") or "", _ora(e.get("ora"))
        return any((d, o) in self.slot.get(x, ()) or (not o and d in self.giorni.get(x, ()))
                   or (o and (d, "") in self.slot.get(x, ())) for x in codici)

    def titoli_di(self, codici: set[str], e: dict) -> set[str]:
        d, o = e.get("data") or "", _ora(e.get("ora"))
        return set().union(*(self.titoli.get((x, d, o), set()) for x in codici)) if codici else set()


def appelli_ancora_nella_fonte(nome: str, codici: set[str], esami: list[dict], fonte: FontiAppelli, oggi: str,
                               conta: Counter) -> list[dict]:
    """Via gli appelli futuri già nel database che la fonte, riletta, non elenca più sotto i codici
    dell'insegnamento e che a quella data e ora ha sotto un altro codice, con il nome di un altro
    insegnamento e almeno un docente in comune: la data di un altro insegnamento. Solo se la
    stessa pagina (bacheca Esse3, pagina degli esami del corso) elenca ancora quel codice con altre
    date e arriva almeno fino a quella data. Una data che manca e basta resta: alcune pagine
    rilette a dicembre 2026 sono parziali (UniSa, Campania, Perugia)."""
    codici = {x for x in codici if x in fonte.slot}
    if not codici:
        return esami
    out = []
    for e in esami:
        d, p = e.get("data") or "", _pagina(e.get("fonte"))
        fino = fonte.orizzonte.get(p)
        if fino and oggi <= d <= fino and codici & fonte.codici_pagina[p] and not fonte.elenca(codici, e):
            pe = persone(e.get("docenti"))
            if any(x[0] not in codici and x[1] and not nomi_simili(x[1], nome) and pe & x[2]
                   for x in fonte.per_ora.get((d, _ora(e.get("ora"))), ())):
                conta["data_di_altro_insegnamento"] += 1
                continue
        out.append(e)
    return out


def appelli_col_nome(i: dict, codici: set[str], esami: list[dict], fonte: FontiAppelli,
                     conta: Counter) -> list[dict]:
    """Via gli appelli che nella fonte hanno il nome di un altro insegnamento con lo stesso codice
    (un codice con più titoli: es. UniTo «Iterazione (phil-01/a - Filosofia Teoretica)» con gli
    appelli di «Iterazione (M-FIL/02 - Logica e filosofia della scienza)»), solo se la fonte ha
    sotto quel codice anche appelli col nome di questo insegnamento e a questo ne resta almeno
    uno. Restano i titoli di un corso integrato o di un modulo («(C.I.)», «Mod. B»): stesso esame."""
    nome = i.get("nome") or ""
    if not esami or not any(nomi_simili(t, nome) for x in codici for t in fonte.varianti.get(x, ())):
        return esami
    tenuti, tolti = [], 0
    for e in esami:
        tt = fonte.titoli_di(codici, e)
        if tt and not any(nomi_simili(t, nome) or _CORSO_INTEGRATO.search(norm(t)) for t in tt):
            tolti += 1
            continue
        tenuti.append(e)
    if not tolti or not any(any(nomi_simili(t, nome) for t in fonte.titoli_di(codici, e)) for e in tenuti):
        return esami
    conta["titolo_altro_insegnamento"] += tolti
    return tenuti


def stato_corso(c: dict) -> str:
    ins = c.get("insegnamenti") or []
    if not ins:
        return "da_aggiungere"
    anni = {i.get("anno") for i in ins}
    completo = c.get("durata_anni") and len(anni) >= c["durata_anni"] and all(
        i.get("stato_libri") in ("completo", "nessun_libro") for i in ins)
    return "completo" if completo else "parziale"


def _unisci_stesso_anno(base: dict, altro: dict) -> None:
    """Stesso codice due volte nello stesso anno del piano (una riga per percorso):
    un solo insegnamento, con i percorsi, i docenti, i libri e gli appelli di entrambe."""
    base["curriculum"] = pulizia._unisci_percorsi(base.get("curriculum"), altro.get("curriculum"))
    if base.get("obbligatorio") is False and altro.get("obbligatorio"):
        base["obbligatorio"] = True
    for k in ("docenti", "libri", "esami"):
        for x in altro.get(k) or []:
            if x not in (base.get(k) or []):
                base.setdefault(k, []).append(x)
    for k, v in altro.items():
        if base.get(k) in (None, "", []) and v not in (None, "", []):
            base[k] = v


def _a_scelta(i: dict) -> bool:
    return i.get("obbligatorio") is False  # (come controllo_cfu e l'app: senza indicazione è obbligatorio)


def _stessa_riga(a: dict, b: dict) -> bool:
    """Due righe con lo stesso codice nello stesso anno sono un solo insegnamento, salvo
    quando è obbligatorio in un percorso e a scelta in un altro (percorsi indicati e
    disgiunti, es. UniCAS «Complementi di costruzione di strade» obbligatorio in LM-23 e a
    scelta in LM-35): un solo `obbligatorio` non vale per entrambi, quindi una riga per
    ciascuno con i suoi percorsi (l'app filtra le righe per percorso)."""
    if _a_scelta(a) == _a_scelta(b):
        return True
    pa, pb = set(pulizia.percorsi(a.get("curriculum"))), set(pulizia.percorsi(b.get("curriculum")))
    return not pa or not pb or bool(pa & pb)


def assegna_id(corso_id: str, items: list[dict]) -> list[dict]:
    """id degli insegnamenti di un contributo: `<corso>-<slug del codice o del nome>`.
    Lo stesso codice ripetuto nel piano è un solo insegnamento se è nello stesso anno
    (righe di percorsi diversi: i percorsi si uniscono) e insegnamenti diversi se è in
    anni diversi (es. PoliTO, «Fondamenti di biologia, anatomia e fisiologia» al 1° anno
    a Torino e al 2° per chi fa il primo anno a Mondovì): l'anno più basso tiene l'id,
    gli altri hanno `-a<anno>`. Prima l'ultima riga sovrascriveva le altre.
    Vale anche per gli insegnamenti a scelta offerti in più anni (es. «Diritto tributario»
    a scelta al 1°, 2° e 3° anno): prima restavano solo nel primo anno e gli anni successivi
    sembravano più poveri; ora compaiono in ogni anno in cui la fonte li elenca.
    Nello stesso anno, obbligatorio in un percorso e a scelta in un altro (vedi
    `_stessa_riga`): la prima riga della fonte tiene l'id, l'altra ha `-obbl` o `-scelta`."""
    out: list[dict] = []
    gruppi: dict[str, dict] = {}
    for i in items:
        i = dict(i)
        if "id" in i:  # (i contributi dei periodi hanno già l'id e non il nome)
            out.append(i)
            continue
        base = f"{corso_id}-{slug(i.get('codice') or i['nome'], 40)}"
        righe = gruppi.setdefault(base, {}).setdefault(i.get("anno"), [])
        prima = next((r for r in righe if _a_scelta(r) == _a_scelta(i)), None) or \
            next((r for r in righe if _stessa_riga(r, i)), None)
        if prima:
            _unisci_stesso_anno(prima, i)
        else:
            righe.append(i)
    for base, per_anno in gruppi.items():
        anni = sorted(per_anno, key=lambda a: (not isinstance(a, int), a if isinstance(a, int) else 0))
        tenuti: list[dict] = []
        for a in anni:
            if not isinstance(a, int) and tenuti:
                # anno non indicato: è lo stesso insegnamento di un anno del piano
                for i in per_anno[a]:
                    _unisci_stesso_anno(tenuti[0], i)
                continue
            id_anno = base if not tenuti else f"{base}-a{a if isinstance(a, int) else 'x'}"
            for k, i in enumerate(per_anno[a]):
                i["id"] = id_anno if not k else f"{id_anno}-{'scelta' if _a_scelta(i) else 'obbl'}"
                tenuti.append(i)
        out.extend(tenuti)
    return out


_COPIA = re.compile(r"(-a(\d+|x))?(-(scelta|obbl))?$")


def libri_delle_copie(c: dict) -> int:
    """Le righe che `assegna_id` crea per lo stesso codice (stessa scelta in un altro anno,
    `-a<anno>`, o riga per i percorsi con l'altro `obbligatorio`, `-obbl`/`-scelta`) sono lo
    stesso insegnamento della fonte: senza libri propri prendono quelli della riga del
    codice (i programmi raccolti per id arrivano solo su quella). Non per gli obbligatori
    in anni diversi (es. PoliTO a Mondovì), che restano insegnamenti distinti.
    Restituisce il numero di righe completate."""
    per_id = {i["id"]: i for i in c.get("insegnamenti") or []}
    n = 0
    for i in per_id.values():
        if i.get("libri") or i.get("stato_libri") == "nessun_libro" or not i.get("codice"):
            continue
        m = _COPIA.search(i["id"])
        cand = [i["id"][:m.start(3)] if m.group(3) and m.group(1) else None, i["id"][:m.start()]]
        for b in (per_id.get(x) for x in cand if x and x != i["id"]):
            if not b or b.get("codice") != i.get("codice") or not b.get("libri"):
                continue
            if b.get("anno") != i.get("anno") and not (_a_scelta(b) and _a_scelta(i)):
                continue
            i["libri"] = json.loads(json.dumps(b["libri"]))
            i["stato_libri"] = b.get("stato_libri") or "completo"
            n += 1
            break
    return n


# Dove stanno nel piano: li decide il contributo (anche quando li toglie, es. un
# percorso che diventa comune a tutti), non la copia precedente del database.
_STRUTTURA = ("anno", "periodo", "curriculum", "obbligatorio")


def merge_insegnamenti(old: list[dict], new: list[dict], contributo: bool = False) -> list[dict]:
    """Unisce per id: i campi non nulli del nuovo vincono, libri ed esami si uniscono.
    Per un insegnamento completo del contributo (con il nome) anno, periodo, percorso e
    obbligatorietà sono sempre quelli del contributo.
    `contributo`: `new` viene da un contributo e i suoi libri sono le righe della fonte. Non si
    uniscono subito a quelli già ripuliti: si mettono da parte in `_libri_contributi`, una lista
    per contributo, e `unisci_libri_contributi` li unisce quando ci sono tutti."""
    by_id = {i["id"]: dict(i) for i in old}
    for n in new:
        grezzi = None
        if contributo and "libri" in n:
            n = dict(n)
            grezzi = n.pop("libri") or None
        cur = by_id.get(n["id"])
        if not cur:
            by_id[n["id"]] = n
            if grezzi:
                n["_libri_contributi"] = [grezzi]
            continue
        if grezzi:
            cur.setdefault("_libri_contributi", []).append(grezzi)
        if n.get("nome"):
            for k in _STRUTTURA:
                if k in n:
                    cur[k] = n[k]
        for k, v in n.items():
            if k in ("libri", "esami"):
                seen = {json.dumps(x, sort_keys=True) for x in cur.get(k) or []}
                cur[k] = (cur.get(k) or []) + [x for x in v or [] if json.dumps(x, sort_keys=True) not in seen]
            elif v not in (None, "", []):
                cur[k] = v
    out = list(by_id.values())
    for i in out:
        i.setdefault("libri", [])
        i.setdefault("esami", [])
        i.setdefault("stato_libri", "completo" if i["libri"] or i.get("_libri_contributi") else "da_aggiungere")
        i.setdefault("stato_esami", "completo" if i["esami"] else "da_aggiungere")
    return sorted(out, key=lambda i: (i.get("anno") or 99, str(i.get("periodo") or ""), i.get("nome") or ""))


def unisci_libri_contributi(c: dict) -> int:
    """Dopo tutti i contributi: i libri messi da parte da `merge_insegnamenti` si uniscono a
    quelli già nel database, ogni contributo ripulito nel suo ordine (`pulizia.unisci_libri`).
    Restituisce il numero di insegnamenti toccati."""
    n = 0
    for i in c.get("insegnamenti") or []:
        liste = i.pop("_libri_contributi", None)
        if liste:
            i["libri"] = pulizia.unisci_libri(i.get("libri") or [], liste)
            n += 1
    return n


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--solo", help="id atenei separati da virgola: ricostruisce solo questi")
    solo = set((ap.parse_args().solo or "").split(",")) - {""}
    unis = load_json(DB / "universita.json", None)
    if not unis:
        raise SystemExit("Manca database/universita.json: eseguire parse_mur.py")
    if not RAW.exists():
        raise SystemExit(f"Manca {RAW}: eseguire fetch_universitaly.py")
    with gzip.open(RAW, "rt", encoding="utf-8") as f:
        raw = json.load(f)
    matcher = Matcher(unis["universita"])
    anno_acc = None
    per_uni: dict[str, list[dict]] = defaultdict(list)
    unmatched: dict[str, dict] = {}
    for c in raw["corsi"]:
        anno_acc = anno_acc or ((c.get("anno") or {}).get("descrizione") or "").replace("/20", "/")
        uid = matcher.match(c.get("nomeStruttura") or "", str(c.get("codeUn") or ""))
        if not uid:
            u = unmatched.setdefault(c.get("nomeStruttura") or "?", {"codeUn": c.get("codeUn"), "corsi": 0})
            u["corsi"] += 1
            continue
        per_uni[uid].append(corso_da_universitaly(c, uid))
    if not anno_acc:
        anno_acc = f"{date.today().year}/{(date.today().year + 1) % 100:02d}" if date.today().month >= 9 else \
            f"{date.today().year - 1}/{date.today().year % 100:02d}"

    contrib = defaultdict(list)  # (uid, corso_id|id_universitaly) -> insegnamenti
    contrib_corsi = defaultdict(list)
    appelli: dict[str, dict[str, list]] = defaultdict(lambda: defaultdict(list))
    # gli overlay dei periodi (`<uid>_periodi.json`) per ultimi: un contributo completo che viene dopo
    # in ordine alfabetico (`<uid>_piani.json`) riscrive il periodo anche quando non lo conosce
    for p in sorted((DB / "contrib").rglob("*.json"), key=lambda p: (p.stem.endswith("_periodi"), str(p))):
        data = load_json(p, {})
        for corso in data.get("corsi", []):
            contrib_corsi[data["universita_id"]].append(corso)
        for cod, lst in (data.get("appelli") or {}).items():
            appelli[data["universita_id"]][cod].extend(lst)

    indice, meta_atenei = [], {}
    old_meta = load_json(DB / "meta.json", {}).get("atenei", {})
    old_indice = load_json(DB / "indice_corsi.json", {}).get("corsi", [])
    for u in unis["universita"]:
        uid = u["id"]
        if solo and uid not in solo:
            indice.extend(r for r in old_indice if r[0] == uid)
            if uid in old_meta:
                meta_atenei[uid] = old_meta[uid]
            continue
        old = load_json(DB / "corsi" / f"{uid}.json", {"corsi": []})
        # i semestri dedotti nella build precedente si tolgono: ogni build riparte dai dati ufficiali e
        # periodi_dedotti.applica li ricalcola (mai un dedotto preso per noto)
        periodi_dedotti.togli_dedotti(old["corsi"])
        old_by_ul = {c.get("id_universitaly"): c for c in old["corsi"] if c.get("id_universitaly")}
        old_by_id = {c["id"]: c for c in old["corsi"]}
        corsi = per_uni.get(uid, [])
        used = set()
        for c in corsi:
            base = f"{uid}-{slug(c['classe'] or c['tipo'], 20)}-{slug(c['nome'])}"
            prev = old_by_ul.get(c["id_universitaly"])
            cid = prev["id"] if prev else base
            if cid in used:
                cid = f"{base}-{slug(c['sede'] or '', 20) or c['id_universitaly']}"
            if cid in used:
                cid = f"{base}-{c['id_universitaly']}"
            used.add(cid)
            c["id"] = cid
            prev = prev or old_by_id.get(cid)
            if prev:
                c["insegnamenti"] = prev.get("insegnamenti") or []
                for k in ("curricula", "ammissione"):
                    if prev.get(k):
                        c[k] = prev[k]
        if solo:
            # In locale mancano i contributi automatici (contrib/auto) degli atenei con catalogo:
            # i corsi creati da quei contributi (senza id Universitaly) si conservano come sono, e
            # prima dei contributi, perché un contributo che li indica per id (es. i requisiti di
            # accesso) li trovi invece di crearne una copia vuota.
            for oc in old["corsi"]:
                if not oc.get("id_universitaly") and oc["id"] not in used:
                    used.add(oc["id"])
                    corsi.append(oc)
        # contributi: per id del corso, per id Universitaly o per nome+classe
        for cc in contrib_corsi.get(uid, []):
            target = trova_corso(corsi, cc)
            if not target and not cc.get("classe"):
                # senza classe di laurea non è un corso di studio (master, percorsi
                # abilitanti, corsi singoli): non si aggiunge
                continue
            if not target:
                target = {k: cc.get(k) for k in ("id", "nome", "tipo", "classe", "durata_anni", "sede", "lingua",
                                                   "accesso", "url")}
                target["tipo"] = target.get("tipo") or tipo_da_classe(cc.get("classe"), cc.get("tipo_catalogo"))
                target["id"] = target.get("id") or f"{uid}-{slug(cc.get('classe') or target['tipo'], 20)}-{slug(cc['nome'])}"
                if target["id"] in used:
                    target["id"] = f"{target['id']}-{slug(cc.get('codice_ateneo') or '', 20)}"
                used.add(target["id"])
                target.update(id_universitaly=None, stato="da_aggiungere", fonte=cc.get("fonte"),
                              verificato_il=cc.get("verificato_il"), insegnamenti=[])
                corsi.append(target)
            # sede: Universitaly a volte non la dà e due corsi omonimi (es. Pisa e Livorno) sembrerebbero doppioni
            for k in ("curricula", "url", "codice_ateneo", "sede"):
                if cc.get(k) and not target.get(k):
                    target[k] = cc[k]
            if cc.get("url"):
                target["url_catalogo"] = cc["url"]
            if cc.get("url_esami"):  # pagina degli appelli del corso (unict_appelli)
                target["url_esami"] = cc["url_esami"]
            if cc.get("ammissione"):  # requisiti di accesso (OFA, test, inglese): il più recente vale
                target["ammissione"] = cc["ammissione"]
            ins = assegna_id(target["id"], cc.get("insegnamenti", []))
            target["insegnamenti"] = merge_insegnamenti(target.get("insegnamenti") or [], ins, contributo=True)
        for c in corsi:
            unisci_libri_contributi(c)  # libri dei contributi: ognuno nel suo ordine, poi con quelli di prima
        for c in corsi:
            libri_delle_copie(c)  # stessa scelta in più anni: i libri della riga del codice
        app = appelli.get(uid, {})
        oggi = date.today().isoformat()
        # insegnamenti senza codice Esse3 (siti che non lo pubblicano): appelli per nome, solo se
        # il nome corrisponde a un unico codice dell'ateneo
        per_nome: dict[str, set[str]] = defaultdict(set)
        for cod, lst in app.items():
            for e in lst:
                if e.get("titolo"):
                    per_nome[norm(e["titolo"])].add(cod)
        def _copia(c: dict) -> bool:
            return bool(c.get("piano_da") or (re.search(r"(?i)\breplica\b", c.get("nome") or "") and not any(
                i.get("docenti") for i in c.get("insegnamenti") or [])))

        pagine = PagineCorsi(corsi)
        fonte_app = FontiAppelli(app)
        docenti_per_codice: dict[str, list[tuple[int, str, set]]] = defaultdict(list)
        for c in corsi:
            for i in ([] if _copia(c) else c.get("insegnamenti") or []):
                p = persone(i.get("docenti"))
                for x in ({i.get("codice")} | set(i.get("codici_alternativi") or [])) - {None, ""}:
                    if p:
                        docenti_per_codice[x].append((id(i), c["id"], p))
        tolti: Counter = Counter()
        for c in corsi:
            copia = _copia(c)
            for i in ([] if copia else c.get("insegnamenti") or []):  # gli appelli cambiano da sede a sede
                if i.get("esami"):
                    i["esami"] = appelli_del_corso(c, i["esami"], pagine, tolti)
                cod = i.get("codice") or ""
                stesso_nome = per_nome.get(norm(i.get("nome") or ""), ())
                if cod not in app and stesso_nome:
                    # codice del catalogo diverso da quello della bacheca (es. eCampus) o assente: lo
                    # stesso nome non basta (corsi diversi hanno insegnamenti omonimi), servono anche i
                    # docenti, se l'insegnamento li ha; tra più codici omonimi quello dei suoi docenti
                    cand = sorted(stesso_nome)
                    if i.get("docenti"):
                        cand = [x for x in cand if _docenti_in_comune(i["docenti"], app[x])]
                    elif cod:
                        cand = []
                    if len(cand) == 1:
                        cod = cand[0]
                codici_f = ({cod, i.get("codice")} | set(i.get("codici_alternativi") or [])) - {None, ""}
                if i.get("esami"):
                    i["esami"] = appelli_ancora_nella_fonte(i.get("nome") or "", codici_f, i["esami"], fonte_app, oggi,
                                                            tolti)
                nuovi = [e for e in app.get(cod, []) if (e.get("data") or "") >= oggi[:4]]
                if cod and cod != (i.get("codice") or "") and i.get("docenti"):
                    # preso per nome: solo gli appelli dei suoi docenti (lo stesso codice della bacheca
                    # può avere gli appelli di altri corsi omonimi, con altri docenti)
                    pi = persone(i["docenti"])
                    nuovi = [e for e in nuovi if persone(e.get("docenti")) & pi]
                nuovi = appelli_del_corso(c, nuovi, pagine, tolti)
                if nuovi:
                    viste = {(e.get("data"), e.get("ora"), e.get("tipo")) for e in i.get("esami") or []}
                    aggiunti = []
                    for e in sorted(nuovi, key=lambda e: e.get("ora") is None):  # prima gli appelli con l'ora
                        k = (e.get("data"), e.get("ora"), e.get("tipo"))
                        # stessa data da fonti diverse (es. bacheca Esse3 e Agenda Web): una sola volta
                        if k in viste or (e.get("ora") is None and any(v[0] == k[0] and v[2] == k[2] for v in viste)):
                            continue
                        viste.add(k)
                        aggiunti.append({k2: v for k2, v in e.items() if k2 != "titolo"})
                    i["esami"] = sorted((i.get("esami") or []) + aggiunti, key=lambda e: e.get("data") or "")
                    i["stato_esami"] = "completo"
                if i.get("esami"):
                    codici_i = ({i.get("codice")} | set(i.get("codici_alternativi") or [])) - {None, ""}
                    altri = [(cid, p) for x in codici_i for (k, cid, p) in docenti_per_codice.get(x, []) if k != id(i)]
                    i["esami"] = appelli_dei_docenti(i, i["esami"], [p for cid, p in altri if cid != c["id"]],
                                                     [p for cid, p in altri if cid == c["id"]], tolti)
                    i["esami"] = appelli_col_nome(i, codici_f, i["esami"], fonte_app, tolti)
                if not i.get("esami") and i.get("stato_esami") == "completo":
                    i["stato_esami"] = "da_aggiungere"
            c["insegnamenti"] = merge_insegnamenti([], c.get("insegnamenti") or [])
            c["stato"] = stato_corso(c)
        if tolti:
            print(f"[{uid}] appelli non di questo insegnamento tolti: {dict(tolti)}")
        pulizia.durata_per_tipo(corsi)  # durata coerente con il tipo (LM 2 anni, ciclo unico 5 o 6)
        pulizia.pulisci_corsi(corsi)  # normalizzazioni sicure (periodi, testi, docenti, libri, esami)
        pulizia.rivedi_varianti(corsi)  # varianti già nel file che non sono una traduzione: di nuovo insegnamenti
        pulizia.varianti_lingua(corsi)  # versioni in inglese degli insegnamenti: varianti della versione italiana
        pulizia.varianti_lingua_gemelli(corsi)  # stesso insegnamento in italiano e inglese nello stesso piano
        pulizia.varianti_lingua_scelta(corsi)  # italiano e inglese nello stesso gruppo di scelta (lingua e gruppo dalla fonte)
        esistenti = {i.get("id") for oc in old["corsi"] for i in oc.get("insegnamenti") or []}
        pulizia.unisci_omonimi(corsi, esistenti)  # stesso insegnamento per più canali/sedi: uno solo (id già esistenti prima)
        pulizia.segna_a_scelta(corsi)  # segnaposto «a scelta» (es. «Esame a scelta 1»): a scelta
        pulizia.repliche(corsi)  # repliche di sede vuote: struttura del piano del corso principale
        # nomi degli insegnamenti senza CFU e codici («Analisi I (10 CFU) (16ACFYO)» → «Analisi I»):
        # per ultimo, dopo gli id e le unioni (che usano i nomi della fonte); omonimi distinti
        pulizia.nomi_insegnamenti(corsi)
        # semestre dedotto solo dove manca e solo con le regole esatte per questo ateneo (periodi_dedotti.py)
        periodi_dedotti.applica(corsi, telematica=u.get("tipo") == "telematica")
        for c in corsi:
            # stato coerente con i dati: un insegnamento con libri (o appelli) è «completo» anche se un
            # contributo o la copia di prima diceva «da_aggiungere» (es. libri presi da un'altra coorte)
            for i in c.get("insegnamenti") or []:
                if i.get("libri") and i.get("stato_libri") == "da_aggiungere":
                    i["stato_libri"] = "completo"
                if i.get("esami") and i.get("stato_esami") == "da_aggiungere":
                    i["stato_esami"] = "completo"
            c["stato"] = stato_corso(c)
        corsi.sort(key=lambda c: (c["tipo"], norm(c["nome"])))
        doc = {"schema": 1, "universita_id": uid, "anno_accademico": anno_acc,
               "aggiornato_il": date.today().isoformat(), "fonte": raw.get("fonte"), "corsi": corsi}
        path = DB / "corsi" / f"{uid}.json"
        # niente link a file del computer di chi ha scritto la pagina né token e sessioni
        # dentro i collegamenti (copiati dai programmi)
        doc = pulizia.senza_percorsi_locali(doc)
        doc = pulizia.senza_parametri_di_accesso(doc)
        # niente indirizzi email personali dei docenti (copiati dai programmi)
        doc = pulizia.senza_email_personali(doc)
        write_json(path, doc)
        for c in corsi:
            indice.append([uid, c["id"], c["nome"], c["tipo"], c["classe"], c["durata_anni"], c["sede"], c["lingua"]])
        ins_all = [i for c in corsi for i in c["insegnamenti"]]
        meta_atenei[uid] = {
            "corsi": len(corsi), "insegnamenti": len(ins_all),
            "libri": sum(len(i["libri"]) for i in ins_all), "esami": sum(len(i["esami"]) for i in ins_all),
            "file": f"corsi/{uid}.json",
            "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        }
    write_json(DB / "indice_corsi.json", {"schema": 1, "anno_accademico": anno_acc, "corsi": indice})
    now = datetime.now(timezone.utc)
    from ricostruisci import versione_nuova  # stessa data già pubblicata: «AAAA.MM.GG.2»

    versione = versione_nuova(load_json(DB / "meta.json", {}).get("versione"), now.strftime("%Y.%m.%d"))
    write_json(DB / "meta.json", {"schema": 1, "anno_accademico": anno_acc, "versione": versione,
                                  "generato_il": now.strftime("%Y-%m-%dT%H:%M:%SZ"), "atenei": meta_atenei})
    write_json(REPORT, unmatched)
    tot = sum(m["corsi"] for m in meta_atenei.values())
    print(f"{tot} corsi associati a {sum(1 for m in meta_atenei.values() if m['corsi'])} atenei; "
          f"{sum(u['corsi'] for u in unmatched.values())} corsi non associati ({len(unmatched)} nomi) -> {REPORT.name}")
    for n, u in sorted(unmatched.items(), key=lambda x: -x[1]["corsi"])[:40]:
        print(f"  NON ASSOCIATO: {n} (codeUn {u['codeUn']}, {u['corsi']} corsi)", file=sys.stderr)


if __name__ == "__main__":
    main()
