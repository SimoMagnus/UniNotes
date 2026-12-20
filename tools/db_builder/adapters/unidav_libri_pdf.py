"""Libri di Leonardo da Vinci (`unidav`) dai syllabus PDF pubblici.

47 insegnamenti su 78 hanno come `url` un syllabus PDF (`https://www.unidav.it/wp-content/uploads/...Syllabus-24-25.pdf`,
a.a. 2024/25) con la voce «10. Testi di Riferimento»: si legge dal titolo alla voce numerata successiva (la
seconda metà del PDF, in inglese, ripete la voce come «Reference Books and Texts»: si prende solo la prima).
Quando l'a.a. del syllabus non è quello 2026/27 lo dice la nota del libro (regola del progetto: programmi e libri
di un anno precedente vanno bene, con la fonte vera).

Scrive `database/contrib/auto/unidav_libri_pdf.json` nello stesso formato dei `*_libri_altro_anno.json`
(corso per id, insegnamento per id, solo `libri`/`stato_libri`/`verificato_il`): build_db.py legge ogni
`database/contrib/**/*.json`, quindi basta il file. Non cambia gli adattatori comuni.

Una richiesta alla volta, almeno 1,5 s tra due richieste reali; i PDF si salvano in
`F:\\UniNotes_backup_db\\cache_unidav\\`.

Uso (dalla radice della repo): `python tools/db_builder/adapters/unidav_libri_pdf.py [--max N] [--solo-cache]`
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import pathlib
import re
import sys
import time
from datetime import date

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools" / "db_builder"))

import pulizia  # noqa: E402
from adapters.testi import YEAR, _EDITORI_RE, _isbn, _libero, _strutturato, _tipo  # noqa: E402

UID = "unidav"
OGGI = date.today().isoformat()
PAUSA = 1.6
BACKUP = pathlib.Path("F:/UniNotes_backup_db")
CACHE = BACKUP / f"cache_{UID}"
LOG = BACKUP / "log_2026-12-20" / f"{UID}_libri_pdf.txt"
USCITA = ROOT / "database" / "contrib" / "auto" / f"{UID}_libri_pdf.json"
HEADERS = {"User-Agent": "Mozilla/5.0 (UniversityNotes database builder; +https://github.com/SimoMagnus/UniNotes)"}
URL_PDF = re.compile(r"^https://www\.unidav\.it/wp-content/uploads/\S+\.pdf$", re.I)

INIZIO = re.compile(r"(?:\b(\d{1,2})\.\s*)?(?:Testi\s+di\s+Riferimento|Reference\s+Books\s+and\s+Texts)\b[:\s]*", re.I)
MARCATORE = re.compile(r"^(?:[•\-–*·]\s*|\(?\d{1,2}[.)]\s+)")
INIZIO_AUTORE = re.compile(r"^(?:[•\-–*·]\s*|\(?\d{1,2}[.)]\s+)?[A-ZÀ-Ý][\w'’\-]+(?:\s(?:[A-ZÀ-Ý]|de|di|da|del|van|von)[\w'’\-]*){0,2},?\s+"
                           r"(?:[A-Z]\.|\(|AA\.?\s?VV)")
SPEZZA = re.compile(r"(?<=[.)\d]) (?=Parte [a-z]+:|Materials\b|Materiale\b)|"
                   r"(?<=\b(?:19|20)\d\d[.,]) (?:\d{1,2} )?(?=[A-ZÀ-Ý][\w'’\-]*\.? [A-ZÀ-Ý][\w'’\-]*[ ,.])")
NON_LIBRO = re.compile(r"(?i)\b(materials?|dispens\w*|slide\w*|lucidi|piattaforma|videolezion\w*|materiale didattico|appunti|"
                       r"materiale (?:fornito|del docente|disponibile)|nessun testo)\b")


def log(msg: str) -> None:
    LOG.parent.mkdir(parents=True, exist_ok=True)
    with LOG.open("a", encoding="utf-8") as f:
        f.write(f"{time.strftime('%H:%M:%S')} {msg}\n")


class Scaricatore:
    """GET di PDF con pausa minima tra le richieste reali e cache su disco (`.nd` = non disponibile)."""

    def __init__(self, solo_cache: bool = False):
        import requests
        self.s = requests.Session()
        self.s.headers.update(HEADERS)
        self.ultima = 0.0
        self.richieste = 0
        self.solo_cache = solo_cache
        CACHE.mkdir(parents=True, exist_ok=True)

    def pdf(self, chiave: str, url: str) -> bytes | None:
        f, nd = CACHE / f"{chiave}.pdf", CACHE / f"{chiave}.nd"
        if f.exists():
            return f.read_bytes()
        if nd.exists() or self.solo_cache:
            return None
        attesa = self.ultima + PAUSA - time.monotonic()
        if attesa > 0:
            time.sleep(attesa)
        self.ultima = time.monotonic()
        self.richieste += 1
        try:
            r = self.s.get(url, timeout=60)
        except Exception as e:  # noqa: BLE001
            log(f"ERRORE rete {url}: {type(e).__name__} (si riprova alla prossima esecuzione)")
            return None
        if r.status_code == 200 and r.content[:5] == b"%PDF-":
            f.write_bytes(r.content)
            return r.content
        log(f"NON DISPONIBILE {url}: HTTP {r.status_code}")
        if r.status_code in (404, 410, 200):
            nd.write_text(str(r.status_code), encoding="utf-8")
        return None


def testo_pdf(dati: bytes) -> tuple[str, bool]:
    """Testo con pypdf e se qualche pagina non si è potuta leggere (allora si ripiega su `pdftotext`)."""
    from pypdf import PdfReader
    pagine, errori = [], False
    for p in PdfReader(io.BytesIO(dati)).pages:
        try:
            pagine.append(p.extract_text() or "")
        except Exception:  # noqa: BLE001
            errori = True
    return "\n".join(pagine), errori


def testo_pdftotext(dati: bytes) -> str:
    import subprocess
    r = subprocess.run(["pdftotext", "-enc", "UTF-8", "-", "-"], input=dati, capture_output=True, timeout=120)
    return r.stdout.decode("utf-8", "replace")


def sezione_testi(testo: str) -> list[str]:
    """Righe della voce «Testi di Riferimento» (la prima: quella in italiano; solo se manca, «Reference Books and
    Texts») fino alla voce numerata successiva («11. Obiettivi Formativi»): gli elenchi numerati dei libri
    («1. Barbuti …», «2. Ricciardi …») sono dentro la voce."""
    ms = list(INIZIO.finditer(testo))
    m = next((x for x in ms if "riferimento" in x.group(0).lower()), None) or (ms[0] if ms else None)
    if not m:
        return []
    n = int(m.group(1)) if m.group(1) else None
    fine = re.compile(rf"^\s*{n + 1}\.\s+[A-Za-zÀ-ÿ]") if n else re.compile(r"^\s*1[1-9]\.\s+[A-Za-zÀ-ÿ]")
    righe = [re.sub(r"\s+", " ", r.replace("\xa0", " ")).strip() for r in testo[m.end():].splitlines()]
    out = []
    for k, r in enumerate(righe):
        if k > 0 and fine.match(r):
            break
        if r:
            out.append(r)
    return out


def voci(righe: list[str]) -> list[str]:
    """Una voce per riferimento: le righe che vanno a capo si riuniscono (nuova voce se la riga inizia con un
    numero d'elenco o un punto elenco, o con un autore quando la voce precedente è già completa)."""
    out: list[str] = []
    cur = ""
    for r in righe:
        if not cur:
            cur = r
            continue
        if MARCATORE.match(r) and not re.match(r"^\d{1,2}[.)]\s+\d", r) or \
                (re.search(r"[.;)\]\d]$", cur) and (YEAR.search(cur) or _isbn(cur)) and INIZIO_AUTORE.match(r)):
            out.append(cur)
            cur = r
        else:
            cur += " " + r
    if cur:
        out.append(cur)
    res: list[str] = []
    for v in out:
        v = re.sub(r"([a-zà-ÿ])- ([a-zà-ÿ])", r"\1\2", v)  # «rela- zionale»: trattino di fine riga
        for pezzo in re.split(r"\s[●•]\s", v):
            for x in SPEZZA.split(pezzo):
                x = re.sub(r"(?<=[.,\d])\s\d{1,2}$", "", x.strip())  # numero di pagina rimasto in fondo
                if x:
                    res.append(x)
    return res


def anno_dal_testo(testo: str) -> str | None:
    """«7. Anno Corso 2024» del syllabus: l'a.a. d'inizio, es. 2024 -> 2024/25."""
    m = re.search(r"Anno\s+Corso\s+(20\d\d)\b", testo)
    return f"{m.group(1)}/{(int(m.group(1)) + 1) % 100:02d}" if m else None


def anno_accademico(url: str) -> str | None:
    m = re.search(r"Syllabus[-_ ]?(\d{2})[-_](\d{2})", url, re.I)
    return f"20{m.group(1)}/{m.group(2)}" if m else None


def libri_da_sezione(righe: list[str], nota: str) -> list[dict]:
    libri, viste = [], set()
    for v in voci(righe):
        v = re.sub(r"^(?:[•\-–*·]\s*|\(?\d{1,2}[.)]\s+)", "", v).strip()
        if len(v) < 12 or not re.search(r"[A-Za-zÀ-ÿ]{3}.*[A-Za-zÀ-ÿ]{3}", v):
            continue
        reale = bool(YEAR.search(v) or _isbn(v) or _EDITORI_RE.search(v.lower()))
        if NON_LIBRO.search(v) and not reale:
            continue
        if not reale and len(v.split()) < 3:
            continue
        item = _strutturato(v) or _libero(v)
        item["tipo"] = item.get("tipo") or _tipo(v)
        item["note"] = nota
        chiave = re.sub(r"\W+", "", item["citazione"].lower())[:120]
        if chiave not in viste:
            viste.add(chiave)
            libri.append(item)
    return libri


def insegnamenti_con_pdf() -> dict[str, list[tuple[str, str]]]:
    """url del PDF -> [(id corso, id insegnamento)] dagli insegnamenti già nel database."""
    d = json.loads((ROOT / "database" / "corsi" / f"{UID}.json").read_text(encoding="utf-8"))
    per_url: dict[str, list] = {}
    for c in d["corsi"]:
        for i in c.get("insegnamenti", []):
            if URL_PDF.match(i.get("url") or ""):
                per_url.setdefault(i["url"], []).append((c["id"], i["id"]))
    return per_url


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--max", type=int, default=0, help="solo i primi N PDF (prova)")
    ap.add_argument("--solo-cache", action="store_true", help="non scaricare: usa solo i PDF già in cache")
    a = ap.parse_args()
    per_url = insegnamenti_con_pdf()
    urls = sorted(per_url)[: a.max or None]
    log(f"inizio: {len(urls)} PDF unici, {sum(len(v) for v in per_url.values())} insegnamenti con syllabus PDF")
    sc = Scaricatore(a.solo_cache)
    libri_per_url: dict[str, list[dict]] = {}
    senza_sezione = senza_libri = non_scaricati = 0
    for url in urls:
        chiave = hashlib.sha1(url.encode()).hexdigest()[:16]
        dati = sc.pdf(chiave, url)
        if dati is None:
            non_scaricati += 1
            continue
        try:
            testo, errori = testo_pdf(dati)
            righe = sezione_testi(testo)
            if not righe and errori:
                righe = sezione_testi(testo_pdftotext(dati))
        except Exception as e:  # noqa: BLE001
            log(f"ERRORE lettura {url}: {type(e).__name__}")
            continue
        if not righe:
            senza_sezione += 1
            log(f"senza voce testi: {url}")
            continue
        aa = anno_accademico(url) or anno_dal_testo(testo)
        nota = (f"Dal syllabus dell'a.a. {aa} (voce «Testi di Riferimento»)" if aa
                else "Dal syllabus di un anno accademico precedente (voce «Testi di Riferimento»)") + f": {url}"
        libri = libri_da_sezione(righe, nota)
        if not libri:
            senza_libri += 1
            log(f"voce senza libri: {url}")
            continue
        libri_per_url[url] = libri
    corsi: dict[str, list[dict]] = {}
    for url, libri in libri_per_url.items():
        for cid, iid in per_url[url]:
            corsi.setdefault(cid, []).append({"id": iid, "libri": [dict(lb) for lb in libri],
                                              "stato_libri": "completo", "verificato_il": OGGI})
    out = {"universita_id": UID, "verificato_il": OGGI,
           "corsi": [{"id": cid, "insegnamenti": ins} for cid, ins in sorted(corsi.items())]}
    out = pulizia.senza_email_personali(out)
    USCITA.write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    n_ins = sum(len(c["insegnamenti"]) for c in out["corsi"])
    n_libri = sum(len(i["libri"]) for c in out["corsi"] for i in c["insegnamenti"])
    msg = (f"fine: PDF con libri {len(libri_per_url)}/{len(urls)}; senza voce {senza_sezione}; voce senza libri "
           f"{senza_libri}; non scaricati {non_scaricati}; richieste {sc.richieste}; insegnamenti con libri {n_ins}; "
           f"libri {n_libri}")
    log(msg)
    print(msg)


if __name__ == "__main__":
    main()
