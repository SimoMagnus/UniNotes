"""Libri dell'Università di Catania per gli insegnamenti che nel database non ne hanno (`stato_libri: da_aggiungere`).

Raccoglitore separato da `unict.py` (che resta com'è e non riscrive `database/contrib/auto/unict.json`).
Produce `database/contrib/auto/unict_libri_altro_anno.json` nello stesso formato degli altri
`*_libri_altro_anno.json`: per ogni insegnamento (id del database) i libri letti dalla scheda ufficiale del sito del
dipartimento (`www.<dip>.unict.it/corsi/<classe>/insegnamenti?aa=<anno>&ins=<codice>`), con la scheda usata nella `note`.

Perché serve: `unict.libri_syllabus` usa `testi.estrai_libri`, che accetta una riga solo se ha ISBN, un editore noto o
anno e virgole. Le schede di UniCT hanno quasi sempre una voce per riga («Perry's Chemical Engineers' handbook»,
«Della Croce, Cattaneo Vietti, Danovaro. Ecologia e protezione dell'ambiente marino costiero.») che quel filtro scarta.
Qui la sezione «Testi di riferimento» si legge riga per riga con un filtro più largo ma prudente (`libri_larghi`):
niente righe che parlano di materiale del docente, slide, appunti, piattaforme, link, email o frasi in prosa.

Ordine: prima la scheda dell'a.a. 2026/27 (aa=127), poi 2025/26 … 2021/22 (aa=126 … 122); si prende la più recente che ha
libri. Solo fonti ufficiali, richieste lente (`Client`, 1,5 al secondo, una alla volta).

Uso (dalla radice della repo): `python -m tools.db_builder.adapters.unict_libri_altro_anno [--prova] [--corso <id>]`
Con `UN_HTTP_CACHE=<cartella>` le pagine si salvano su disco.
"""
from __future__ import annotations

import json
import pathlib
import re
import sys
import time

from .testi import YEAR, _EDITORI_RE, _isbn, _libero, html_to_lines
from .unibo import Client
from .unict import AA_PRECEDENTI, _sito, leggi_programmi, libri_syllabus

ROOT = pathlib.Path(__file__).resolve().parents[3]
USCITA = ROOT / "database" / "contrib" / "auto" / "unict_libri_altro_anno.json"
ANNI = ((127, "2026/27"),) + AA_PRECEDENTI

# insegnamenti che per natura non hanno un libro
ESCLUSI = re.compile(r"tirocin|prova finale|idoneit|laborator|\bstage\b|\btesi\b|altre attivit|abilit|seminar|a scelta|"
                     r"scelta dello studente|ulteriori|conoscenze utili|professionalizz|\bucl\b|attivit[aà']? formativ|"
                     r"verifica conoscenza|lingua straniera|elaborato", re.I)

_SEZIONE = re.compile(r"<h2[^>]*>\s*(?:Testi di riferimento|Textbooks?(?: and reference)?[^<]*)\s*</h2>(.*?)<h2", re.S | re.I)

# righe che non sono un libro, anche se hanno un anno o un editore
_NON_RIGA = re.compile(
    r"docent|studium|piattaforma|fornit|disponibil|messo a disposizione|messi a disposizione|lezioni (del|svolte|in aula)|"
    r"dispens|appunti|"
    r"slide|lucidi|presentazion|https?:|www\.|@|\bppt\b|moodle|teams|\bonline\b|sito web|\bpagina\b|"
    r"\bnote (del|di)\b|lecture|handout|provided|available|instructor|teacher|professor|\bnotes\b|\bslides\b",
    re.I)
# inizi tipici di frasi o intestazioni
_INIZIO_PROSA = re.compile(
    r"^(qualsiasi|nessun|non\b|tutt|gli\b|lo studente|le\b|si\b|verr|sar|durante|inoltre|oppure|ulteriori|altri?\b|"
    r"eventual|bibliografia|testi?\b|libri?\b|reference|references|textbooks?|books?\b|none|n\.?a\.?|da definire|"
    r"to be|students|material|see\b|vedi|per\b|in\b|a\b|un\b|una\b|uno\b|con\b|come\b|che\b|se\b|e\b|ed\b|o\b|"
    r"articoli|articles?|papers?|capitol[oi]|chapters?|argomenti|programma|syllabus|esame|prova)", re.I)
# intestazioni e rimandi generici: scartati anche se la riga ha un anno o un editore
_INTESTAZIONE = re.compile(r"^(testi?\b|bibliografia|libri?\b|nessun|qualsiasi|materiale|articoli|reference|textbooks?\b)", re.I)
_VERBI = re.compile(
    r"\b(è|sono|sarà|saranno|verrà|verranno|potrà|potranno|viene|vengono|può|possono|deve|devono|consigliat[oi]|"
    r"indicat[oi]|suggerit[oi]|will|are|is|can|may|should|must|has|have)\b", re.I)
_QUOTE = re.compile(r"[“\"«][^”\"»]{4,200}[”\"»]")
_INIZIALE = re.compile(r"\b[A-Z]\.\s?[A-Z]|\b[A-Z][\w'’\-]+,\s?[A-Z]\.|\b[A-Z]\.\s?[A-Z][a-z]")
_AUTORI = re.compile(r"^[A-Z][\w'’\-]+(?: [A-Z][\w'’\-]+){0,2}(?:,| e | and | & |:|\.)\s?[A-Z]")
_EDIZ = re.compile(r"\b(ed\.|edizione|edition|vol\.?|voll\.?|volume|handbook|manual[ei]?|textbook|trattato)\b", re.I)


def _forte(riga: str) -> bool:
    """Segni che fanno pensare a una citazione: anno, ISBN, editore, virgolette, iniziali, «Ed.», «vol.»."""
    return bool(YEAR.search(riga) or _isbn(riga) or _EDITORI_RE.search(riga.lower()) or _QUOTE.search(riga)
                or _INIZIALE.search(riga) or _AUTORI.search(riga) or _EDIZ.search(riga))


def _titolo_maiuscole(riga: str) -> bool:
    """Titolo breve scritto con le iniziali maiuscole (o tutto maiuscolo): «Perry's Chemical Engineers' handbook»."""
    parole = re.findall(r"[A-Za-zÀ-ÿ][\w'’\-]*", riga)
    if not 2 <= len(parole) <= 14:
        return False
    cap = sum(1 for p in parole if p[0].isupper())
    return cap / len(parole) >= 0.6


def riga_libro(riga: str) -> bool:
    riga = riga.strip()
    if not 10 <= len(riga) <= 300 or len(riga.split()) > 40 or riga.endswith(":"):
        return False
    if _NON_RIGA.search(riga):
        return False
    forte = _forte(riga)
    if _INTESTAZIONE.match(riga) or (_INIZIO_PROSA.match(riga) and not forte):
        return False
    if _VERBI.search(riga) and not (YEAR.search(riga) or _isbn(riga)):
        return False
    return forte or _titolo_maiuscole(riga)


def libri_larghi(s: str) -> list[dict]:
    """Libri della sezione «Testi di riferimento» di una scheda, una voce per riga, con il filtro largo."""
    m = _SEZIONE.search(s)
    if not m:
        return []
    t = re.sub(r"<!--.*?-->", "", m.group(1), flags=re.S)
    t = re.sub(r"</t[dh]>\s*<t[dh][^>]*>", ", ", t)  # tabelle «Autore | Titolo | Editore»: una riga = un riferimento
    libri, viste = [], set()
    for riga in html_to_lines(t):
        riga = re.sub(r"\s*\((?:reference|recommended|suggested)[^)]*\)\s*$", "", riga, flags=re.I).strip()
        riga = re.sub(r"^\s*(?:\d{1,2}[.)]|[a-z]\)|[-•*])\s+", "", riga)
        if not riga_libro(riga):
            continue
        k = re.sub(r"\W+", "", riga.lower())[:120]
        if k in viste:
            continue
        viste.add(k)
        libri.append(_libero(riga))
    return libri


def _bersagli(corsi_dir: pathlib.Path) -> dict[str, dict]:
    """Per corso: sito del dipartimento e insegnamenti `da_aggiungere` (id, codice, nome, anno)."""
    out: dict[str, dict] = {}
    for f in sorted(corsi_dir.glob("unict-*.json")):
        for c in json.loads(f.read_text(encoding="utf-8")).get("corsi", []):
            sito = _sito(c.get("url_catalogo") or c.get("url"))
            ins = [i for i in c.get("insegnamenti", [])
                   if i.get("stato_libri") == "da_aggiungere" and not i.get("libri") and i.get("codice")
                   and not ESCLUSI.search(i.get("nome") or "")]
            if sito and ins:
                out[c["id"]] = {"sito": sito, "insegnamenti": ins}
    return out


def raccogli(solo_corso: str | None = None, log=print, prova: bool = False) -> dict:
    c = Client(rate=1.5)
    oggi = time.strftime("%Y-%m-%d")
    bersagli = _bersagli(ROOT / "database" / "per_corso" / "unict")
    if solo_corso:
        bersagli = {k: v for k, v in bersagli.items() if k == solo_corso}
    log(f"[unict-altro-anno] {len(bersagli)} corsi, {sum(len(v['insegnamenti']) for v in bersagli.values())} insegnamenti senza libri")
    corsi, trovati, tot = [], 0, 0
    for cid, b in bersagli.items():
        manca = {str(i["codice"]): i for i in b["insegnamenti"]}
        tot += len(manca)
        per_codice: dict[str, list[dict]] = {}
        for aa, etichetta in ANNI:
            if not manca:
                break
            r = c.get(f"{b['sito']}/programmi?aa={aa}")
            if not r:
                continue
            base = re.match(r"https?://[^/]+", r.url).group(0)
            urls: dict[str, list[str]] = {}
            for y in leggi_programmi(r.text):
                if y["codice"] in manca and y["url"]:
                    u = y["url"] if y["url"].startswith("http") else base + y["url"]
                    if u not in urls.setdefault(y["codice"], []):
                        urls[y["codice"]].append(u)
            for cod, lista in urls.items():
                libri, viste = [], set()
                for u in lista:
                    try:
                        rr = c.get(u)
                        if not rr:
                            continue
                        for lb in (libri_syllabus(rr.text) or libri_larghi(rr.text)):
                            k = re.sub(r"\W+", "", lb["citazione"].lower())[:120]
                            if k not in viste:
                                viste.add(k)
                                libri.append({**lb, "note": f"Dalla scheda dell'a.a. {etichetta} dello stesso "
                                                            f"insegnamento, stesso codice: {u}"})
                    except Exception:  # noqa: BLE001 - una scheda illeggibile non ferma le altre
                        continue
                if libri:
                    per_codice[cod] = libri
                    manca.pop(cod, None)
        ins_out = [{"id": i["id"], "libri": per_codice[str(i["codice"])], "stato_libri": "completo",
                    "verificato_il": oggi} for i in b["insegnamenti"] if str(i["codice"]) in per_codice]
        if ins_out:
            trovati += len(ins_out)
            corsi.append({"id": cid, "insegnamenti": ins_out})
        log(f"[unict-altro-anno] {cid}: {len(ins_out)}/{len(b['insegnamenti'])}")
        if prova and trovati >= 5:
            break
    log(f"[unict-altro-anno] insegnamenti con libri recuperati: {trovati}/{tot}; richieste {c.requests}")
    return {"universita_id": "unict", "verificato_il": oggi, "corsi": corsi}


def main(argv: list[str]) -> None:
    solo = argv[argv.index("--corso") + 1] if "--corso" in argv else None
    d = raccogli(solo, prova="--prova" in argv)
    USCITA.write_text(json.dumps(d, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"scritto {USCITA}")


if __name__ == "__main__":
    main(sys.argv[1:])
