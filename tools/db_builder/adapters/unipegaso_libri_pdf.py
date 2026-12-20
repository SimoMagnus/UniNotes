"""Libri di Pegaso (`unipegaso`) dai PDF pubblici del programma.

Gli insegnamenti hanno già l'url `https://www.unipegaso.it/pdf/programma/<codice>`: è un PDF aperto, senza
login, con la sezione «TESTI CONSIGLIATI» (l'ateneo li dichiara di approfondimento facoltativo: nell'app sono
«consigliati»). La sezione va fino al titolo in maiuscolo successivo.

Scrive `database/contrib/auto/unipegaso_libri_pdf.json` nello stesso formato dei `*_libri_altro_anno.json`
(corso per id, insegnamento per id, solo `libri`/`stato_libri`/`verificato_il`): build_db.py legge ogni
`database/contrib/**/*.json`, quindi basta il file. Non scrive altro e non cambia gli adattatori comuni.

Una richiesta alla volta, almeno 1,5 s tra due richieste reali; i PDF si salvano in
`F:/UniNotes_backup_db/cache_unipegaso/` e una raccolta interrotta riparte da lì.

Uso (dalla radice della repo): `python tools/db_builder/adapters/unipegaso_libri_pdf.py [--max N] [--solo-cache]`
"""
from __future__ import annotations

import argparse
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

UID = "unipegaso"
OGGI = date.today().isoformat()
PAUSA = 1.6
BACKUP = pathlib.Path("F:/UniNotes_backup_db")
CACHE = BACKUP / f"cache_{UID}"
LOG = BACKUP / "log_2026-12-20" / f"{UID}_libri_pdf.txt"
USCITA = ROOT / "database" / "contrib" / "auto" / f"{UID}_libri_pdf.json"
HEADERS = {"User-Agent": "Mozilla/5.0 (UniversityNotes database builder; +https://github.com/SimoMagnus/UniNotes)"}
URL_PDF = re.compile(r"^https://www\.unipegaso\.it/pdf/programma/([A-Za-z0-9_\-]+)$")

# titolo della sezione: «TESTI CONSIGLIATI», «TESTO CONSIGLIATO», «RISORSE (TESTO CONSIGLIATO)»; con il testo di
# seguito sulla stessa riga («TESTI CONSIGLIATI /**/ Rossi M., …») nei PDF letti con pdftotext
TITOLO_SEZIONE = re.compile(r"^(?:RISORSE\s*)?\(?TEST[IO](?:\s+(?:CONSIGLIAT[IO]|DI RIFERIMENTO|DI APPROFONDIMENTO|"
                            r"ADOTTAT[IO]))?\)?\s*(?:/\*\*/)?\s*:?\s*(.*)$")
INTRO = re.compile(r"(?i)^.*?(?:seguenti testi|testi consigliati)[^:]{0,80}:\s*")
AUTORE_INIZIO = re.compile(r"^(?:[A-ZÀ-Ý][\w'’\-]+,? (?:[A-Z]\.\s?){1,3}|(?:[A-Z]\.\s?){1,3}\s?[A-ZÀ-Ý][\w'’\-]+,)")
RISORSE_INLINE = re.compile(r"^RISORSE\s*(?:/\*\*/)?\s*(.*(?:seguenti testi|testi consigliat|testo consigliat).*)$", re.I)
TITOLO_MAIUSCOLO = re.compile(r"^[A-ZÀ-ÖØ-Þ][A-ZÀ-ÖØ-Þ '’()/\-–:&.]{4,}(?:\s*/\*\*/.*)?$")
SOTTOTITOLO = re.compile(r"^MATERIAL[EI]\b")
INIZIO_RIGA = re.compile(r"^(?:[•\-–*·●]\s*|\(?\d{1,2}[.)]\s+)?[A-ZÀ-Ý0-9]")
CONTINUA = re.compile(r"^(?:ISBN|EAN|ed\.|Ed\.|Vol|vol|pp\.|p\.)\b")
SPEZZA = re.compile(r"(?<=[.)\d]) (?=(?:[A-ZÀ-Ý][\w'’\-]+,? (?:[A-Z]\.\s?){1,3}\s?\(\d{4}\)|(?:[A-Z]\.\s?){1,3}\s?[A-ZÀ-Ý][a-zà-ÿ'’\-]+,))")
INIZIO_AUTORE = re.compile(r"^(?:[•\-–*·]\s*|\(?\d{1,2}[.)]\s+)?[A-ZÀ-Ý][\w'’\-]+(?:\s(?:[A-ZÀ-Ý]|de|di|da|del|van|von)[\w'’\-]*){0,2},?\s+"
                           r"(?:[A-Z]\.|\(|AA\.?\s?VV)")
NON_LIBRO = re.compile(r"(?i)\b(dispens\w*|slide\w*|lucidi|piattaforma|videolezion\w*|materiale didattico|appunti|"
                       r"materiale (?:fornito|del docente|disponibile)|nessun testo)\b")


def log(msg: str) -> None:
    LOG.parent.mkdir(parents=True, exist_ok=True)
    with LOG.open("a", encoding="utf-8") as f:
        f.write(f"{time.strftime('%H:%M:%S')} {msg}\n")


class Scaricatore:
    """GET di PDF con pausa minima tra le richieste reali e cache su disco (byte del PDF; `.nd` = non disponibile)."""

    def __init__(self, solo_cache: bool = False):
        import requests
        self.s = requests.Session()
        self.s.headers.update(HEADERS)
        self.ultima = 0.0
        self.richieste = 0
        self.solo_cache = solo_cache
        CACHE.mkdir(parents=True, exist_ok=True)

    def pdf(self, codice: str, url: str) -> bytes | None:
        f, nd = CACHE / f"{codice}.pdf", CACHE / f"{codice}.nd"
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
            log(f"ERRORE rete {codice}: {type(e).__name__} (si riprova alla prossima esecuzione)")
            return None
        if r.status_code == 200 and r.content[:5] == b"%PDF-":
            f.write_bytes(r.content)
            return r.content
        log(f"NON DISPONIBILE {codice}: HTTP {r.status_code}")
        if r.status_code in (404, 410) or r.status_code == 200:
            nd.write_text(str(r.status_code), encoding="utf-8")
        return None


def testo_pdf(dati: bytes) -> tuple[str, bool]:
    """Testo del PDF con pypdf e se qualche pagina non si è potuta leggere (alcuni PDF hanno stringhe
    che pypdf non decodifica: in quel caso si ripiega su `pdftotext`, vedi `testo_pdftotext`)."""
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


def sezione_testi_cache(cod: str, dati: bytes) -> list[str]:
    """Sezione dei testi del PDF; il testo estratto si salva in cache (`<codice>.txt`: il testo di pypdf e, se
    qualche pagina non si legge con pypdf, quello di `pdftotext` dopo `=====`), così le riletture sono rapide."""
    f = CACHE / f"{cod}.txt"
    if f.exists():
        testo = f.read_text(encoding="utf-8")
    else:
        testo, errori = testo_pdf(dati)
        if errori:
            testo += "\n=====\n" + testo_pdftotext(dati)
        f.write_text(testo, encoding="utf-8")
    for parte in testo.split("\n=====\n"):
        righe = sezione_testi(parte)
        if righe:
            return righe
    return []


def sezione_testi(testo: str) -> list[str]:
    """Righe della sezione dei testi consigliati: dal titolo al titolo in maiuscolo successivo."""
    righe = [re.sub(r"\s+", " ", r.replace("\xa0", " ")).strip() for r in testo.splitlines()]
    out: list[str] | None = None
    for r in righe:
        if out is None:
            m = TITOLO_SEZIONE.match(r)
            if m and re.match(r"^(?:RISORSE\s*)?\(?TEST[IO]", r):
                resto = m.group(1).replace("/**/", "").strip()
                out = [INTRO.sub("", resto)] if resto else []
            elif re.match(r"^(?:RISORSE|BIBLIOGRAFIA)\b\s*(?:/\*\*/)?", r):
                # «RISORSE» (testi e materiali): le righe senza dati bibliografici si scartano più avanti
                resto = re.sub(r"^(?:RISORSE|BIBLIOGRAFIA)\s*(?:/\*\*/)?\s*", "", r)
                out = [INTRO.sub("", resto)] if resto else []
            continue
        if r in ("/**/", ""):
            continue
        if TITOLO_MAIUSCOLO.match(r) and not YEAR.search(r) and not SOTTOTITOLO.match(r) and not r.startswith("TEST"):
            break
        # un titolo con il testo di seguito («VERIFICA /**/ L'esame …»): fine sezione
        if re.match(r"^[A-ZÀ-ÖØ-Þ][A-ZÀ-ÖØ-Þ '’()/\-–:&.]{4,} /\*\*/", r):
            break
        out.append(INTRO.sub("", r))
    return [x for x in (out or []) if x]


def voci(righe: list[str]) -> list[str]:
    """Una voce per riferimento: le righe che vanno a capo si riuniscono; una riga con più riferimenti
    di seguito si divide dove comincia un nuovo «Cognome N. (anno)» o «N. Cognome,»."""
    out: list[str] = []
    cur = ""
    for r in righe:
        if not cur:
            cur = r
            continue
        ha_dati = bool(YEAR.search(cur) or _isbn(cur))
        if cur.endswith(":") and not ha_dati:
            cur = r  # introduzione («si consiglia la lettura dei seguenti testi:»)
        elif (re.search(r"[.;)\]\d]$", cur) and ha_dati and INIZIO_RIGA.match(r) and not CONTINUA.match(r)) or \
                (ha_dati and re.match(r"[•●·]\s", r)):
            out.append(cur)
            cur = r
        else:
            cur += " " + r
    if cur:
        out.append(cur)
    res: list[str] = []
    for v in out:
        pezzi = [x.strip() for b in re.split(r"\s[●•]\s", v) for x in SPEZZA.split(b) if x.strip()]
        for x in pezzi:
            # «Cipolla C.M., Titolo, Il Mulino, 2009; Parker C.H., Titolo, Il Mulino, 2012»: due riferimenti
            dopo = [y.strip() for y in re.split(r";\s+(?=[A-ZÀ-Ý])", x)]
            if len(dopo) > 1 and all(len(y) >= 25 and (YEAR.search(y) or _isbn(y)) for y in dopo):
                res.extend(dopo)
            else:
                res.append(x)
    return res


PROSA = re.compile(r"(?i)\b(si specifica|si consiglia|si consigliano|non sar[àa]|non saranno|sono destinat\w+|"
                   r"esclusivamente|oggetto (?:specifico )?d[ie]|ai fini della|materiale didattico fornito|"
                   r"sar[àa] sufficiente|testi elencati|sono riportati in calce|per arricchire|per ulteriori approfondimenti)\b")
SCARTI_WORD = re.compile(r"@font-face|MsoNormal|mso-[a-z]+:|<[a-z]+[ >]")


def ripulisci_voce(v: str) -> str:
    """Toglie il codice di stile di Word rimasto nel PDF e la prosa che segue il riferimento
    («I testi elencati costituiscono testi di approfondimento volontario …»)."""
    m = SCARTI_WORD.search(v)
    if m:
        v = v[:m.start()]
    v = re.sub(r"^(?:Video ?lezioni\s*[-–]\s*)?Dispense a cura del docente\s*", "", v)
    m = PROSA.search(v)
    if m:
        v = v[:m.start()] if m.start() > 25 else ""
    if (NON_LIBRO.search(v[:120]) and not AUTORE_INIZIO.match(v)) or re.match(r"(?i)^(?:per |ogni |il corso|fermo restando|il seguente|eventuali|sono a disposizione|il materiale|le attivit)", v):
        # una frase sul materiale prima del riferimento («Ogni videolezione è corredata da una dispensa …
        # Sorzio P., Bembich C. (2022) …»): il riferimento comincia al primo autore dopo il punto
        k = re.search(r"(?<=[.:] )(?=[A-ZÀ-Ý][\w'’\-]+,? (?:[A-Z]\.\s?){1,3}|(?:[A-Z]\.\s?){1,3}\s?[A-ZÀ-Ý][\w'’\-]+,)", v)
        if k and not NON_LIBRO.search(v[k.start():k.start() + 60]):
            v = v[k.start():]
        elif re.match(r"(?i)^(?:per |ogni |il corso|fermo restando|il seguente|eventuali|sono a disposizione|il materiale|le attivit)", v) and not _strutturato(v):
            v = ""
    return v.strip(" ,;:-–")


def libri_da_sezione(righe: list[str], nota: str) -> list[dict]:
    libri, viste = [], set()
    for v in voci(righe):
        v = ripulisci_voce(re.sub(r"^(?:[•\-–*·]\s*|\(?\d{1,2}[.)]\s+)", "", v).strip())
        if len(v) < 40 and not _isbn(v) or not re.search(r"[A-Za-zÀ-ÿ]{3}.*[A-Za-zÀ-ÿ]{3}", v):
            continue
        reale = bool(_isbn(v) or _EDITORI_RE.search(v.lower()) or (YEAR.search(v) and AUTORE_INIZIO.match(v)))
        if NON_LIBRO.search(v) and not reale:
            continue
        if not reale:  # senza anno, ISBN o editore è prosa («si consiglia di integrare con …»), non un libro
            continue
        item = _strutturato(v) or _libero(v)
        item["tipo"] = item.get("tipo") or _tipo(v) or "consigliato"
        item["note"] = nota
        chiave = re.sub(r"\W+", "", item["citazione"].lower())[:120]
        if chiave not in viste:
            viste.add(chiave)
            libri.append(item)
    return libri


def insegnamenti_con_pdf() -> dict[str, list[tuple[str, str, str]]]:
    """codice del PDF -> [(id corso, id insegnamento, url)] dagli insegnamenti già nel database."""
    d = json.loads((ROOT / "database" / "corsi" / f"{UID}.json").read_text(encoding="utf-8"))
    per_codice: dict[str, list] = {}
    for c in d["corsi"]:
        for i in c.get("insegnamenti", []):
            m = URL_PDF.match(i.get("url") or "")
            if m:
                per_codice.setdefault(m.group(1), []).append((c["id"], i["id"], i["url"]))
    return per_codice


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--max", type=int, default=0, help="solo i primi N PDF (prova)")
    ap.add_argument("--solo-cache", action="store_true", help="non scaricare: usa solo i PDF già in cache")
    a = ap.parse_args()
    per_codice = insegnamenti_con_pdf()
    codici = sorted(per_codice)[: a.max or None]
    log(f"inizio: {len(codici)} PDF unici, {sum(len(v) for v in per_codice.values())} insegnamenti con url PDF")
    sc = Scaricatore(a.solo_cache)
    libri_per_codice: dict[str, list[dict]] = {}
    senza_sezione = senza_libri = non_scaricati = 0
    for n, cod in enumerate(codici, 1):
        url = per_codice[cod][0][2]
        dati = sc.pdf(cod, url)
        if dati is None:
            non_scaricati += 1
            continue
        try:
            righe = sezione_testi_cache(cod, dati)
        except Exception as e:  # noqa: BLE001
            log(f"ERRORE lettura {cod}: {type(e).__name__}")
            continue
        if not righe:
            senza_sezione += 1
            log(f"senza sezione testi: {cod}")
            continue
        libri = libri_da_sezione(righe, f"Dal programma del corso pubblicato dall'ateneo (testi consigliati, di "
                                        f"approfondimento facoltativo): {url}")
        if not libri:
            senza_libri += 1
            log(f"sezione senza libri: {cod}")
            continue
        libri_per_codice[cod] = libri
        if n % 50 == 0:
            log(f"{n}/{len(codici)} PDF letti; {len(libri_per_codice)} con libri")
    corsi: dict[str, list[dict]] = {}
    for cod, libri in libri_per_codice.items():
        for cid, iid, _ in per_codice[cod]:
            corsi.setdefault(cid, []).append({"id": iid, "libri": [dict(lb) for lb in libri],
                                              "stato_libri": "completo", "verificato_il": OGGI})
    out = {"universita_id": UID, "verificato_il": OGGI,
           "corsi": [{"id": cid, "insegnamenti": ins} for cid, ins in sorted(corsi.items())]}
    out = pulizia.senza_email_personali(out)
    USCITA.write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    n_ins = sum(len(c["insegnamenti"]) for c in out["corsi"])
    n_libri = sum(len(i["libri"]) for c in out["corsi"] for i in c["insegnamenti"])
    msg = (f"fine: PDF letti con libri {len(libri_per_codice)}/{len(codici)}; senza sezione {senza_sezione}; "
           f"sezione senza libri {senza_libri}; non scaricati {non_scaricati}; richieste {sc.richieste}; "
           f"insegnamenti con libri {n_ins}; libri {n_libri}")
    log(msg)
    print(msg)


if __name__ == "__main__":
    main()
