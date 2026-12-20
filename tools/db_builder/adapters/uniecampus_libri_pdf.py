"""Libri di eCampus dalla «Scheda Corso» PDF pubblica del portale dell'ateneo.

Il syllabus del Course Catalogue Cineca di eCampus ha `testi_it` vuoto e rimanda alla «Scheda Corso»:
`https://servizieca.uniecampus.it/portale/ErogaPDFSchedaCorso.aspx?fn=<COD>&aa=2026` (pubblico, senza login).
`<COD>` è il codice dell'insegnamento (es. SCOM010), lo stesso del database: il nome nell'intestazione del PDF
(«INSEGNAMENTO: …») si confronta con quello del database e una scheda con un nome troppo diverso non si usa.

Per ogni codice si scarica il PDF (una richiesta alla volta, pausa di 1,5 secondi, cache in
`F:/UniNotes_backup_db/cache_uniecampus/<COD>.pdf`; chi non ha PDF lascia `<COD>.none`), si estrae il testo con
`pdftotext`, si prende la sezione «MATERIALE DIDATTICO» fino al titolo successivo e le righe bibliografiche passano
dal parser dei testi liberi (`testi.estrai_libri`). Il PDF contiene anche l'email e il ricevimento del docente: non
si leggono mai (si usa solo la sezione dei testi) e `pulizia.senza_email_personali` toglie ogni indirizzo rimasto.

Scrive `database/contrib/auto/uniecampus_libri_pdf.json` (stesso schema dei `*_libri_altro_anno.json`: corso per id,
insegnamenti per id, con i soli `libri`/`stato_libri`); build_db lo legge da solo (`contrib/**/*.json`) e lo applica
dopo `uniecampus.json`. Una sezione che dice solo «materiale in piattaforma, slide, dispense» dà `stato_libri:
"nessun_libro"`; un caso dubbio resta senza libri.

    python tools/db_builder/adapters/uniecampus_libri_pdf.py [--solo-cache] [--max N] [--anno-prec]

`--anno-prec`: per i codici senza scheda 2026/27 (circa metà) legge quella del 2025 (`aa=2025`) e scrive il file a parte
`uniecampus_libri_pdf_anno_prec.json` (libri con nota «Dal programma dell'a.a. 2025/26…»; mai `nessun_libro`).
`--solo-cache`: niente richieste, usa solo i PDF già in cache. Si può interrompere e rilanciare: riparte dalla cache.
"""
from __future__ import annotations

import datetime as dt
import difflib
import json
import pathlib
import re
import subprocess
import sys
import time
import unicodedata

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools" / "db_builder"))

import requests  # noqa: E402

import pulizia  # noqa: E402
from adapters.testi import estrai_libri  # noqa: E402

UID = "uniecampus"
CACHE = pathlib.Path("F:/UniNotes_backup_db/cache_uniecampus")
URL = "https://servizieca.uniecampus.it/portale/ErogaPDFSchedaCorso.aspx?fn={cod}&aa={aa}"
AA = 2026
AA_PREC = 2025  # `--anno-prec`: per i codici senza scheda 2026/27, la scheda dell'a.a. precedente (file a parte)
PAUSA = 1.5
OUT = ROOT / "database" / "contrib" / "auto" / "uniecampus_libri_pdf.json"
OUT_PREC = ROOT / "database" / "contrib" / "auto" / "uniecampus_libri_pdf_anno_prec.json"
SOGLIA_NOME = 0.5

_TITOLO = re.compile(r"^[A-ZÀ-Ý][A-ZÀ-Ý'’ ,.\-/()]{7,}:?$")  # titolo di sezione: tutto maiuscolo, senza cifre
_SPLIT = re.compile(
    r"\s\+\s|\n\+\n|\s+oppure\s+|(?<=[.;])\s+[-–•]\s+|\s[•−●○▪✓]\s+|(?:(?<=\s)|^)\d{1,2}[a-z]?\)\s|(?<![\w.])[a-z]\)\s|(?:(?<=\s)|^)\d{1,2}\.\s+(?=[A-ZÀ-Ý“\"«])|[•·]")
# etichette che introducono l'elenco («Testi consigliati:», «seguenti manuali:»): non fanno parte della citazione
_ETICHETTA = re.compile(r"(?i)\b(?:seguenti\s+(?:test\w+|libr\w+|manual\w+|volum\w+|material\w+|opere)|test\w+\s+"
                        r"(?:consigliat\w+|obbligatori\w*|di\s+riferimento|adottat\w+)|libri?\s+di\s+testo|bibliografia|"
                        r"manuali?|volumi?|slide in piattaforma|(?:è\s+)?(?:inoltre\s+)?consigliat\w+[^:\n]{0,80}|consultazione\s+di)\s*:\s*")
# due citazioni sulla stessa riga: dopo l'anno comincia un autore («… Cedam 2014 G. Clemente “Il controllo…»)
_AUTORE_NUOVO = r"(?=(?:[A-ZÀ-Ý]\.\s?){1,3}[A-ZÀ-Ý][a-zà-ÿ']+|[A-ZÀ-Ý][a-zà-ÿ']+,\s?(?:[A-ZÀ-Ý]\.\s?){1,3})"
_CONTATTI = re.compile(r"(?i)\(?[^()\n]*(?:\+\s?39|whatsapp|\btel(?:efono)?\b|\bcell(?:ulare)?\b|\b3\d{2}[ .]?\d{3}[ .]?\d{4}\b)[^()\n]*\)?")
_FINE = re.compile(r"ATTIVIT[ÀA]['’]? DIDATTICHE|CONSIGLI DEL DOCENTE|MODALIT[ÀA] DI VERIFICA")
_ANNO_AUTORE = re.compile(r"((?:19|20)\d\d\)?[.;]?)\s+" + _AUTORE_NUOVO)
_PROSA = re.compile(r"(?i)^(?:per|lo studente|gli studenti|si (?:consiglia|raccomanda|suggerisce)|attenzione|nb\b|n\.b\.|"
                    r"tenete presente|nota\b|sono (?:disponibili|presenti)|il materiale|i materiali|le slide|le dispense)\b|"
                    r"\b(?:lo studente|gli studenti|si consiglia|\u00e8 (?:necessario|obbligatorio)|bisogna|occorre)\b")
_SOLO_MATERIALE = re.compile(r"(?i)\b(dispens\w*|slide|piattaforma|videolezion\w*|audiolezion\w*|lucidi|appunti|"
                             r"materiale|materiali)\b")
_BIBLIO = re.compile(r"(?i)\b(test[oi]\b|libr[oi]\b|volum\w*|manual\w*|bibliograf\w*|autor\w*|isbn|edizione|"
                     r"editore|capitol\w*|saggi\w*|articol\w*|\d{4})")


def log(msg: str) -> None:
    print(f"{time.strftime('%H:%M:%S')} {msg}", flush=True)


def norm(s: str) -> str:
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


# ---------------------------------------------------------------- download

def stem(cod: str, aa: int) -> str:
    return cod if aa == AA else f"{cod}_{aa}"


def scarica(cod: str, sess: requests.Session, aa: int = AA) -> str:
    """'cache' | 'ok' | 'nessuno' (nessun PDF) | 'errore'. Una richiesta, poi la pausa."""
    pdf, none = CACHE / f"{stem(cod, aa)}.pdf", CACHE / f"{stem(cod, aa)}.none"
    if pdf.exists():
        return "cache"
    if none.exists():
        return "cache"
    for tentativo in range(3):
        try:
            r = sess.get(URL.format(cod=cod, aa=aa), timeout=60)
        except requests.RequestException as e:  # noqa: PERF203
            log(f"{cod}: errore di rete ({e.__class__.__name__}), riprovo")
            time.sleep(PAUSA * (tentativo + 2))
            continue
        time.sleep(PAUSA)
        if r.status_code in (403, 429):  # un blocco non si aggira: si ferma
            log(f"{cod}: HTTP {r.status_code}, mi fermo")
            raise SystemExit(2)
        if r.status_code == 200 and r.content[:5] == b"%PDF-":
            pdf.write_bytes(r.content)
            return "ok"
        if r.status_code in (200, 404, 400):
            none.write_text(f"HTTP {r.status_code} {r.headers.get('content-type')}\n", encoding="utf-8")
            return "nessuno"
        time.sleep(PAUSA * (tentativo + 2))
    return "errore"


# ---------------------------------------------------------------- estrazione

def testo_pdf(cod: str, aa: int = AA) -> str:
    out = subprocess.run(["pdftotext", "-enc", "UTF-8", str(CACHE / f"{stem(cod, aa)}.pdf"), "-"], capture_output=True,
                         timeout=120)
    return out.stdout.decode("utf-8", "replace")


def nome_insegnamento(t: str) -> str | None:
    m = re.search(r"INSEGNAMENTO:\s*(.+)", t)
    if not m:
        return None
    return re.split(r"\s+(?:PARTIZIONAMENTO|CREDITI|EVENTUALE|ANNO DI CORSO|ANNO ACCADEMICO|NOME DOCENTE)\b", m.group(1))[0].strip()


def sezione(t: str) -> str | None:
    """Testo di ogni «MATERIALE DIDATTICO» (il PDF può ripeterlo, uno per modulo) fino al titolo successivo,
    senza numeri di pagina."""
    righe = t.replace("\f", "\n").splitlines()
    out: list[str] = []
    dentro = False
    trovato = False
    for r in righe:
        r = r.strip()
        if re.fullmatch(r"MATERIALE DIDATTICO\s*:?", r):
            dentro = trovato = True
            continue
        if not dentro:
            continue
        if _TITOLO.match(r) and not re.search(r"\d", r):
            dentro = False
            continue
        r = re.sub(r"[\u200b\u200c\u200d\ufeff\u00ad\uf0b7\uf0a7\uf0d8]", "", r).strip(" \t●○▪■□◦►")
        if not r or re.fullmatch(r"\d{1,3}", r):
            continue
        if _FINE.search(r):  # titolo successivo dentro la riga (PDF con tutto su una riga)
            r = _FINE.split(r)[0].strip()
            dentro = False
            if not r:
                continue
        if out and r[0].islower() and not re.match(r"[a-z]\)", r):  # riga a capo nel mezzo di una citazione
            out[-1] += " " + r
        elif out and re.match(r"(?i)(?:autori?|editore|anno|edizione|isbn)\s*:", r) and re.search(r"(?i)\btitolo\s*:", out[-1]):
            out[-1] += ", " + r  # «Titolo: …» / «Autore: …» / «Editore: …» su righe separate: una sola citazione strutturata
        else:
            out.append(r)
    return ("\n".join(out).strip() or None) if trovato else None


def libri_da_sezione(sez: str) -> list[dict]:
    sez = re.sub(r"\S+@\S+", " ", sez)  # mai un indirizzo email nel parser
    sez = _CONTATTI.sub(" ", sez)  # telefoni e simili non entrano mai
    sez = _ETICHETTA.sub("\n", sez)
    sez = _ANNO_AUTORE.sub(r"\1\n", sez)
    frammenti = [f.strip() for f in _SPLIT.split(sez) if f and f.strip()]
    libri, viste = [], set()
    for f in frammenti:
        for lb in estrai_libri(f):
            if _PROSA.search(lb["citazione"]) or "@" in lb["citazione"] or \
                    re.match(r"(?i)(?:editore|isbn|link|anno|edizione)\s*:", lb["citazione"]):
                continue
            k = re.sub(r"\W+", "", lb["citazione"].lower())[:120]
            if k not in viste:
                viste.add(k)
                libri.append(lb)
    return libri


def _stesso_nome(a: str, b: str) -> bool:
    a, b = norm(a), norm(b)
    return bool(a and b) and (a in b or b in a or difflib.SequenceMatcher(None, a, b).ratio() >= SOGLIA_NOME)


def per_codice(cod: str, nome_db: str, aa: int = AA) -> dict:
    """{'stato': …, 'libri': […], 'nome_pdf': …} per un codice con il PDF in cache."""
    if not (CACHE / f"{stem(cod, aa)}.pdf").exists():
        return {"stato": "senza_pdf"}
    t = testo_pdf(cod, aa)
    nome = nome_insegnamento(t)
    if not nome or not _stesso_nome(nome, nome_db):
        return {"stato": "nome_diverso", "nome_pdf": nome}
    sez = sezione(t)
    if not sez:
        return {"stato": "senza_sezione", "nome_pdf": nome}
    libri = libri_da_sezione(sez)
    if libri:
        return {"stato": "libri", "libri": libri, "nome_pdf": nome}
    if _SOLO_MATERIALE.search(sez) and not _BIBLIO.search(sez):
        return {"stato": "nessun_libro", "nome_pdf": nome, "sezione": sez}
    return {"stato": "dubbio", "nome_pdf": nome, "sezione": sez}


# ---------------------------------------------------------------- main

def main(argv: list[str]) -> None:
    solo_cache = "--solo-cache" in argv
    prec = "--anno-prec" in argv
    aa = AA_PREC if prec else AA
    massimo = int(argv[argv.index("--max") + 1]) if "--max" in argv else None
    oggi = dt.date.today().isoformat()
    CACHE.mkdir(parents=True, exist_ok=True)
    db = json.loads((ROOT / "database" / "corsi" / f"{UID}.json").read_text(encoding="utf-8"))
    nomi: dict[str, str] = {}
    for c in db["corsi"]:
        for i in c["insegnamenti"]:
            if i.get("codice"):
                nomi.setdefault(i["codice"], i["nome"])
    codici = sorted(nomi)
    if prec:  # solo i codici di cui la scheda 2026/27 non esiste
        codici = [c for c in codici if not (CACHE / f"{c}.pdf").exists()]
    log(f"{len(codici)} codici da leggere per l'a.a. {aa} (in cache: "
        f"{sum(1 for c in codici if (CACHE / (stem(c, aa) + '.pdf')).exists() or (CACHE / (stem(c, aa) + '.none')).exists())})")

    if not solo_cache:
        sess = requests.Session()
        sess.headers["User-Agent"] = "Mozilla/5.0 (compatible; UniNotes-db-builder)"
        nuovi = errori = di_fila = 0
        for n, cod in enumerate(codici, 1):
            if massimo is not None and nuovi >= massimo:
                break
            esito = scarica(cod, sess, aa)
            if esito == "cache":
                continue
            nuovi += 1
            di_fila = di_fila + 1 if esito == "errore" else 0
            errori += esito == "errore"
            if esito != "ok":
                log(f"{cod}: {esito}")
            if nuovi % 50 == 0:
                log(f"scaricati {nuovi} (posizione {n}/{len(codici)}, errori {errori})")
            if di_fila >= 10:
                log("10 errori di fila: mi fermo")
                raise SystemExit(3)
        log(f"download finito: {nuovi} richieste, {errori} errori")

    esiti: dict[str, dict] = {}
    for cod in codici:
        esiti[cod] = per_codice(cod, nomi[cod], aa)
    conta: dict[str, int] = {}
    for cod, e in esiti.items():
        conta[e["stato"]] = conta.get(e["stato"], 0) + 1
        if e["stato"] in ("nome_diverso", "dubbio"):
            log(f"{e['stato']} {cod}: db={nomi[cod]!r} pdf={e.get('nome_pdf')!r} {(e.get('sezione') or '')[:160]!r}")
    log(f"esiti per codice (a.a. {aa}): {conta}")

    nota = (f"Dal programma dell'a.a. {aa}/{(aa + 1) % 100:02d}: la scheda {AA}/{(AA + 1) % 100:02d} non è pubblicata.") if prec else None
    corsi, ins_con_libri, ins_nessuno, n_libri = [], 0, 0, 0
    for c in db["corsi"]:
        voci = []
        for i in c["insegnamenti"]:
            e = esiti.get(i.get("codice") or "")
            if not e or e["stato"] not in ("libri", "nessun_libro"):
                continue
            fonte = URL.format(cod=i["codice"], aa=aa)
            if e["stato"] == "libri":
                libri = []
                for lb in pulizia.senza_email_personali(e["libri"]):
                    libri.append({**lb, "note": nota or lb.get("note"), "fonte": fonte, "verificato_il": oggi})
                voci.append({"id": i["id"], "libri": libri, "stato_libri": "completo",
                             "verificato_il": oggi})
                ins_con_libri += 1
                n_libri += len(libri)
            elif not prec:  # «nessun libro» in una scheda di un anno prima non dice nulla sull'anno di adesso
                voci.append({"id": i["id"], "libri": [], "stato_libri": "nessun_libro",
                             "verificato_il": oggi})
                ins_nessuno += 1
        if voci:
            corsi.append({"id": c["id"], "insegnamenti": voci})
    doc = {"universita_id": UID, "verificato_il": oggi, "corsi": corsi}
    assert not pulizia.ha_email_personali(doc), "email rimasta nel contributo"
    assert "@" not in json.dumps(doc, ensure_ascii=False), "chiocciola nel contributo"
    out = OUT_PREC if prec else OUT
    out.write_text(json.dumps(doc, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    tot = sum(len(c["insegnamenti"]) for c in db["corsi"])
    log(f"scritto {out.name}: {ins_con_libri} insegnamenti con libri, {ins_nessuno} nessun_libro, {n_libri} libri "
        f"(insegnamenti nel database: {tot})")


if __name__ == "__main__":
    main(sys.argv[1:])
