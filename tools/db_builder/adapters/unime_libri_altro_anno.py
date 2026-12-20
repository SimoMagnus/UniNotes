"""Messina: libri degli insegnamenti senza testi nella scheda 2026/27, presi da un'altra coorte o da un altro a.a.

L'adattatore `unime` rilegge già le schede dello stesso insegnamento (`adCod`) negli altri anni, ma solo tra le
attività del percorso scelto per quell'anno. Qui si cercano in tutte le coorti 2021-2026 del catalogo
(`https://unime.coursecatalogue.cineca.it`, API pubblica):

- la stessa attività (`adCod`) in qualsiasi corso e percorso (es. «Neuroestetica delle Arti e dei Media» nella
  scheda 2022/23 e nel piano 2026 con un altro percorso);
- l'attività con lo stesso nome nello stesso corso (stesso `cdsCod` senza il suffisso di riordino) quando il
  codice è cambiato.

La scheda più recente con libri vince; ogni libro porta nelle note l'a.a. e l'url della scheda da cui viene.
Per leggere i libri si usano gli stessi estrattori di `unime` (`testi` del syllabus, testo libero, Leganto): niente
estrazione nuova. Non tocca `database/contrib/auto/unime.json` né gli adattatori comuni.

Legge `database/corsi/unime.json` (insegnamenti con `stato_libri` «da_aggiungere») e scrive
`database/contrib/auto/unime_libri_altro_anno.json` nello stesso formato degli altri `*_libri_altro_anno.json`.
Con UN_HTTP_CACHE (una cartella) le risposte restano su disco (sottocartella `unime`). Al massimo 4 richieste al secondo.

    python tools/db_builder/adapters/unime_libri_altro_anno.py
"""
from __future__ import annotations

import collections
import json
import pathlib
import re
import sys
import time

if __package__ in (None, ""):  # esecuzione diretta
    sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
    __package__ = "adapters"

from . import cineca_catalogue as cc  # noqa: E402
from . import unime  # noqa: E402
from .uniba import _norm, libri_testo_libero  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[3]
OUT = ROOT / "database" / "contrib" / "auto" / "unime_libri_altro_anno.json"
RATE = 4.0
COORTI = range(2021, 2027)
# crediti senza un testo (tirocini, tesi, idoneità, attività a scelta o trasversali): non si cercano
_NON_INSEGNAMENTO = re.compile(
    r"(?i)tirocin|prova finale|idoneit|laborator|stage|\btesi\b|thesis|dissertation|traineeship|ulteriori|"
    r"altre attiv|a scelta|conoscenz|abilit|crediti|attivit|attestazione|\bcfu\b|competenze trasversali|debito|\bofa\b")


# righe di prosa che l'estrazione del testo libero lascia passare («Il docente mette a disposizione…»)
_PROSA = re.compile(r"(?i)^\W*(si segnala|il docente|la docente|durante|il materiale)\b|mette a disposizione degli studenti")


def _att(x, out: list) -> None:
    if isinstance(x, dict):
        if "adCod" in x:
            out.append(x)
        for v in x.values():
            _att(v, out)
    elif isinstance(x, list):
        for v in x:
            _att(v, out)


def _base(cds) -> str:
    """Codice del corso senza il suffisso del riordino («4035R» → «4035»)."""
    return re.sub(r"[A-Za-z]+$", "", str(cds or ""))


def raccogli(log=print) -> dict:
    c = unime.ClientCache(unime.BASE, RATE)
    db = json.loads((ROOT / "database" / "corsi" / "unime.json").read_text(encoding="utf-8"))
    # insegnamenti da cercare, raggruppati per (codice, corso di base): stessa attività, stessi candidati
    gruppi: dict[tuple, list[tuple[dict, dict]]] = collections.defaultdict(list)
    for co in db["corsi"]:
        for i in co["insegnamenti"]:
            if i.get("stato_libri") == "da_aggiungere" and i.get("id") and not i.get("libri") \
                    and not _NON_INSEGNAMENTO.search(i["nome"]):
                gruppi[(i["codice"], _base(co.get("codice_ateneo")))].append((co, i))
    log(f"[unime] attività senza libri da cercare: {len(gruppi)} ({sum(len(v) for v in gruppi.values())} insegnamenti)")

    # tutte le attività di tutte le coorti
    per_ad: dict[str, list] = collections.defaultdict(list)
    per_nome: dict[tuple, list] = collections.defaultdict(list)
    visti: set = set()
    for y in COORTI:
        righe: list = []
        cc._walk_cds(c.get("/corsi", {"anno": y, "minimal": "true"}) or [], righe)
        righe = [x for x in righe if str(x.get("aa")) == str(y) and x.get("tipo_corso_cod") in unime.TIPI]
        for x in righe:
            det = c.get(f"/corso/{y}/{x['cod']}")
            atts: list = []
            _att(det, atts)
            for a in atts:
                if not a.get("aa") or not a.get("cod"):
                    continue
                chiave = (y, a["aa"], a["cod"], a.get("ordinamento_aa"), a.get("corso_percorso_id"))
                if chiave in visti:
                    continue
                visti.add(chiave)
                per_ad[a["adCod"]].append((y, a))
                per_nome[(_base(x.get("cdsCod")), _norm(a.get("des_it")))].append((y, a))
    log(f"[unime] attività lette nelle coorti {COORTI.start}-{COORTI.stop - 1}: {len(visti)}")

    cache_sy: dict[tuple, tuple] = {}

    def scheda(y: int, a: dict) -> tuple[list, str]:
        k = (y, a["aa"], a["cod"], a.get("ordinamento_aa"), a.get("corso_percorso_id"))
        if k not in cache_sy:
            sy = c.get("/insegnamento", {n: v for n, v in {
                "anno": a["aa"], "insegnamento": a["cod"], "ordinamento_aa": a.get("ordinamento_aa"),
                "af_percorso": a.get("corso_percorso_id"), "corso_cod": a.get("corso_cod"), "corso_aa": y,
                "schema_id": a.get("schemaId")}.items() if v not in (None, "")})
            libri: list = []
            if isinstance(sy, dict):
                libri, _, legati = cc._testi_syllabus(sy)
                libri = libri or libri_testo_libero(sy)
                if not libri:
                    for u in legati:
                        libri += cc.leganto.libri(u)
                libri = [b for b in libri if not _PROSA.search(b.get("citazione") or b.get("titolo") or "")]
            aa = int(a["aa"])
            url = (f"{unime.BASE}/insegnamenti/{a['aa']}/{a['cod']}/{a.get('ordinamento_aa')}"
                   f"/{a.get('corso_percorso_id')}?coorte={y}")
            cache_sy[k] = (libri, f"{aa}/{(aa + 1) % 100:02d}", url)
        return cache_sy[k][0], cache_sy[k][1] + "|" + cache_sy[k][2]

    oggi = time.strftime("%Y-%m-%d")
    per_corso: dict[str, list] = collections.defaultdict(list)
    trovati = 0
    for (ad, base), voci in sorted(gruppi.items(), key=lambda kv: str(kv[0])):
        nome = _norm(voci[0][1]["nome"])
        cand: dict = {}
        for y, a in per_ad.get(ad, []):
            cand[(y, a["aa"], a["cod"], a.get("ordinamento_aa"), a.get("corso_percorso_id"))] = (y, a, "stesso")
        for y, a in per_nome.get((base, nome), []):
            cand.setdefault((y, a["aa"], a["cod"], a.get("ordinamento_aa"), a.get("corso_percorso_id")), (y, a, "omonimo"))
        # già lette dall'adattatore e vuote: la scheda indicata dall'url dell'insegnamento
        proprie = set()
        for _, i in voci:
            m = re.search(r"/insegnamenti/(\d+)/([^/]+)/(\d+)/(\w+)\?coorte=", i.get("url") or "")
            if m:
                proprie.add(m.groups())
        ordinate = sorted(cand.values(), key=lambda t: (t[1]["aa"], t[0], t[2] == "stesso"), reverse=True)
        for y, a, come in ordinate:
            if (str(a["aa"]), str(a["cod"]), str(a.get("ordinamento_aa")), str(a.get("corso_percorso_id"))) in proprie:
                continue
            libri, info = scheda(y, a)
            if not libri:
                continue
            aa_txt, url = info.split("|", 1)
            if come == "stesso":
                nota = f"Dal programma dell'a.a. {aa_txt} dello stesso insegnamento ({url})"
            else:
                nota = f"Dal programma dell'a.a. {aa_txt} dell'insegnamento omonimo dello stesso corso ({url})"
            for co, i in voci:
                lib = [{**b, "note": ((b.get("note") + " | ") if b.get("note") else "") + nota} for b in libri]
                per_corso[co["id"]].append({"id": i["id"], "libri": lib, "stato_libri": "completo", "verificato_il": oggi})
            trovati += len(voci)
            break
    log(f"[unime] insegnamenti con libri recuperati: {trovati}; richieste: {c.requests}")
    return {"universita_id": "unime", "verificato_il": oggi,
            "descrizione": "Libri dalle schede di altre coorti o altri a.a. dello stesso insegnamento del Course Catalogue "
                           f"({unime.BASE}); la scheda 2026/27 non riporta testi.",
            "corsi": [{"id": k, "insegnamenti": v} for k, v in sorted(per_corso.items())]}


def main() -> None:
    doc = raccogli()
    OUT.write_text(json.dumps(doc, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"scritto {OUT} ({sum(len(c['insegnamenti']) for c in doc['corsi'])} insegnamenti)")


if __name__ == "__main__":
    main()
