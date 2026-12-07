"""Controllo appelli ↔ insegnamenti (sola lettura): gli appelli di ogni insegnamento sono
davvero suoi? Confronta database/corsi/<uid>.json con le fonti grezze (database/contrib,
compreso contrib/auto, che nel worktree può mancare: --contrib indica un'altra cartella).

I docenti si confrontano come persone (nome e cognome vicini), non per parole singole.
Casi contati per ateneo (i primi quattro danno l'ordine della tabella):
- DOC_altro: appello senza nessun docente dell'insegnamento ma con il docente di un altro
  insegnamento con lo stesso codice (di solito un altro corso: è il suo appello);
- PAG: appello letto dalla pagina degli esami di un altro corso (fonti per corso: Sapienza,
  Bologna, Catania), vedi build_db.PagineCorsi;
- A_cod: appello futuro che la fonte elenca (stessa data, ora e docenti) solo sotto altri
  codici con un altro nome, e con docenti diversi da quelli dell'insegnamento;
- C: insegnamento senza appelli, con appelli nella fonte sotto un altro codice con lo stesso
  nome (e almeno un docente in comune, se indicati);
- B: stesso appello (data, ora, docenti) in insegnamenti con codici e nomi diversi, che la
  fonte non elenca sotto entrambi i codici (spesso un docente che esamina più materie insieme);
- E: appelli fuori dall'anno accademico (prima del 01/09/2026 o dopo il 30/04/2028);
- DOC_ignoto: docente dell'appello diverso da quelli dell'insegnamento e da quelli di ogni altro
  insegnamento con lo stesso codice (commissione, docente di un'altra coorte o non indicato);
- D: codici della fonte con appelli futuri che non sono di nessun insegnamento (attività di
  altri ordinamenti, corsi singoli, ecc.).

    python tools/db_builder/controllo_esami.py [--solo unibas,unito] [--contrib DIR] [--out FILE]
"""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import re
import sys
import unicodedata
from concurrent.futures import ProcessPoolExecutor

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from build_db import PagineCorsi  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]
DB = ROOT / "database"
INIZIO_AA, FINE_AA = "2026-09-01", "2028-04-30"
DATA_FONTI = "2026-12-07"  # dal giorno dopo la lettura più recente delle fonti: lì gli appelli ci sono ancora
CATEGORIE = ("DOC_altro", "PAG", "A_cod", "C", "B", "E", "DOC_ignoto", "D")
STOP = {"di", "e", "ed", "del", "della", "delle", "dei", "degli", "dello", "il", "la", "le", "lo", "gli", "i",
        "in", "per", "con", "a", "al", "alla", "alle", "da", "su", "the", "of", "and", "to", "for", "c", "ci",
        "i", "ii", "iii", "iv", "mod", "modulo", "corso", "integrato", "canale", "parte", "elementi", "laboratorio",
        "lab", "insegnamento", "esame", "prova", "scritto", "orale", "cfu", "a", "b", "l", "m", "z"}


def norm(s) -> str:
    s = unicodedata.normalize("NFKD", str(s or "")).encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


def parole_doc(d) -> set[tuple]:
    """Persone di un elenco di docenti come coppie di parole consecutive («ostuni angela»):
    un nome proprio in comune (Giuseppe, Maria) non basta per dire che è lo stesso docente.
    L'elenco degli appelli è un testo unico «COGNOME NOME COGNOME NOME»; quello degli
    insegnamenti una lista di «Cognome Nome» (anche nell'altro ordine)."""
    out = set()
    for x in (d if isinstance(d, list) else [d]):
        w = [t for t in norm(x).split() if len(t) >= 2]
        out |= {(w[k], w[k + 1]) for k in range(len(w) - 1)}
        if isinstance(d, list) and len(w) >= 2:
            out |= {(w[-1], w[0]), (w[1], w[0])}
    return out


def parole_nome(s) -> set[str]:
    return {w for w in norm(s).split() if w not in STOP and len(w) > 2 and not w.isdigit()}


def simili(a, b) -> bool:
    pa, pb = parole_nome(a), parole_nome(b)
    if not pa or not pb:
        return norm(a) == norm(b)
    return len(pa & pb) / min(len(pa), len(pb)) >= 0.6


def ora(o) -> str:
    m = re.match(r"(\d{1,2})[:.](\d{2})", str(o or ""))
    return f"{int(m.group(1)):02d}:{m.group(2)}" if m else ""


def codici(i: dict) -> set[str]:
    s = {i.get("codice")} | set(i.get("codici_alternativi") or [])
    s |= {v.get("codice") for v in i.get("varianti") or [] if isinstance(v, dict)}
    return {x for x in s if x}


def carica_grezzi(uid: str, cartelle: list[pathlib.Path]):
    """appelli per codice (con titolo) da tutti i contributi dell'ateneo."""
    per_cod: dict[str, list] = collections.defaultdict(list)
    visti = set()
    for base in cartelle:
        for p in sorted(base.rglob("*.json")):
            rel = p.relative_to(base).as_posix()
            if rel in visti or not (p.stem == uid or p.stem.startswith(uid + "_")):
                continue
            try:
                d = json.loads(p.read_text(encoding="utf-8"))
            except Exception:
                continue
            if not isinstance(d, dict) or d.get("universita_id") != uid:
                continue
            visti.add(rel)
            for cod, lst in (d.get("appelli") or {}).items():
                for e in lst:
                    per_cod[cod].append(e)
            for c in d.get("corsi") or []:
                for i in c.get("insegnamenti") or []:
                    for e in i.get("esami") or []:
                        e = dict(e)
                        e.setdefault("titolo", i.get("nome"))
                        per_cod[i.get("codice") or "nome:" + norm(i.get("nome"))].append(e)
    return per_cod


def controlla(uid: str, cartelle: list[pathlib.Path]) -> dict:
    p = DB / "corsi" / f"{uid}.json"
    if not p.exists():
        return {"ateneo": uid}
    doc = json.loads(p.read_text(encoding="utf-8"))
    grezzi = carica_grezzi(uid, cartelle)
    per_dt = collections.defaultdict(list)  # (data, ora) -> [(codice, titolo, parole docenti)]
    per_titolo = collections.defaultdict(set)
    doc_cod = collections.defaultdict(set)  # codice -> docenti degli appelli della fonte (tutte le date)
    for cod, lst in grezzi.items():
        for e in lst:
            doc_cod[cod] |= parole_doc(e.get("docenti"))
            per_dt[(e.get("data"), ora(e.get("ora")))].append((cod, e.get("titolo") or "", parole_doc(e.get("docenti"))))
            if e.get("titolo"):
                per_titolo[norm(e["titolo"])].add(cod)
    casi = collections.defaultdict(list)
    tot = 0
    usati_cod = set()
    chiave_ins = collections.defaultdict(dict)  # (data, ora, docenti) -> {ident: (corso, ins)}
    ins_tutti = []
    pagine = PagineCorsi(doc.get("corsi") or [])
    doc_per_cod = collections.defaultdict(list)  # codice -> [(id ins, docenti)]
    for c in doc.get("corsi") or []:
        for i in c.get("insegnamenti") or []:
            pd = parole_doc(i.get("docenti"))
            if pd:
                for x in codici(i):
                    doc_per_cod[x].append((id(i), pd))
    for c in doc.get("corsi") or []:
        for i in c.get("insegnamenti") or []:
            ins_tutti.append((c, i))
            cods = codici(i)
            usati_cod |= cods
            pd = parole_doc(i.get("docenti"))
            altri = [q for x in cods for (k, q) in doc_per_cod.get(x, []) if k != id(i)]
            ident = (i.get("codice") or "", norm(i.get("nome")))
            for e in i.get("esami") or []:
                tot += 1
                d, o = e.get("data") or "", ora(e.get("ora"))
                dove = f"{c['id']} | {i.get('codice')} {i.get('nome')} | {d} {o} | {e.get('docenti')}"
                if not re.match(r"\d{4}-\d{2}-\d{2}$", d) or d < INIZIO_AA or d > FINE_AA:
                    casi["E"].append(dove)
                cc = pagine.corsi(e)
                if cc and c["id"] not in cc:
                    casi["PAG"].append(dove + f" | pagina di: {sorted(cc)[:2]}")
                pe = parole_doc(e.get("docenti"))
                if pd and pe and not (pd & pe):
                    if any(pe & q for q in altri):
                        casi["DOC_altro"].append(dove + f" | docenti ins: {i.get('docenti')}")
                    else:
                        casi["DOC_ignoto"].append(dove + f" | docenti ins: {i.get('docenti')}")
                if d >= DATA_FONTI:  # (le fonti di dicembre non hanno più gli appelli passati)
                    cand = [x for x in per_dt.get((d, o), []) if (pe and x[2] and pe & x[2]) or (not pe and not x[2])]
                    propri = [x for x in cand if x[0] in cods or simili(x[1], i.get("nome"))]
                    if cand and not propri and not (pd & pe):  # (stesso docente: stesso esame sotto un altro codice)
                        casi["A_cod"].append(dove + f" | fonte: {sorted({(x[0], x[1]) for x in cand})[:3]}")
                k = (d, o, norm(e.get("docenti")))
                chiave_ins[k].setdefault(ident, (c["id"], i))
    # B: stesso appello in insegnamenti diversi
    for k, dd in chiave_ins.items():
        if len(dd) < 2:
            continue
        ids = list(dd.items())
        for a in range(len(ids)):
            for b in range(a + 1, len(ids)):
                (ca, na), (cia, ia) = ids[a]
                (cb, nb), (cib, ib) = ids[b]
                if (ca and ca == cb) or simili(ia.get("nome"), ib.get("nome")) or (codici(ia) & codici(ib)):
                    continue
                fonte = {x[0] for x in per_dt.get((k[0], k[1]), [])}
                if (codici(ia) & fonte) and (codici(ib) & fonte):
                    continue
                casi["B"].append(f"{k[0]} {k[1]} {k[2]} | {cia}: {ca} {ia.get('nome')} | {cib}: {cb} {ib.get('nome')}")
    # C: insegnamenti senza appelli con appelli nella fonte sotto un altro codice, stesso nome
    for c, i in ins_tutti:
        if i.get("esami"):
            continue
        cods = codici(i)
        pd = parole_doc(i.get("docenti"))
        for cod in per_titolo.get(norm(i.get("nome")), ()):
            if cod in cods:
                continue
            futuri = [e for e in grezzi[cod] if (e.get("data") or "") >= INIZIO_AA]
            if not futuri:
                continue
            if pd and not any(pd & parole_doc(e.get("docenti")) for e in futuri):
                continue
            casi["C"].append(f"{c['id']} | {i.get('codice')} {i.get('nome')} | fonte {cod}: {len(futuri)} appelli")
    # D: appelli della fonte (futuri) di codici che non sono di nessun insegnamento
    for cod, lst in grezzi.items():
        if cod in usati_cod:
            continue
        futuri = [e for e in lst if (e.get("data") or "") >= DATA_FONTI]
        if futuri:
            casi["D"].append(f"{cod} {futuri[0].get('titolo')} | {len(futuri)} appelli | {futuri[0].get('docenti')}")
    out = {"ateneo": uid, "appelli": tot, "grezzi": sum(len(v) for v in grezzi.values())}
    for k in CATEGORIE:
        out[k] = len(casi[k])
        out["es_" + k] = casi[k][:60]
    out["D_appelli"] = sum(int(re.search(r"\| (\d+) appelli", x).group(1)) for x in casi["D"])
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--solo")
    ap.add_argument("--contrib", action="append", default=[])
    ap.add_argument("--out", default=str(ROOT / "data" / "controllo_esami.json"))
    ap.add_argument("-j", type=int, default=4)
    a = ap.parse_args()
    cartelle = [pathlib.Path(x) for x in a.contrib] + [DB / "contrib"]
    uids = sorted(a.solo.split(",")) if a.solo else sorted(p.stem for p in (DB / "corsi").glob("*.json"))
    with ProcessPoolExecutor(a.j) as ex:
        ris = list(ex.map(controlla, uids, [cartelle] * len(uids)))
    ris = [r for r in ris if "appelli" in r]
    ris.sort(key=lambda r: -(r["DOC_altro"] + r["PAG"] + r["A_cod"] + r["C"]))
    pathlib.Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(a.out).write_text(json.dumps(ris, ensure_ascii=False, indent=1), encoding="utf-8")
    col = ("appelli", *CATEGORIE[:-1], "D_appelli")
    print(f"{'ateneo':14} " + " ".join(f"{k:>10}" for k in col))
    for r in ris:
        print(f"{r['ateneo']:14} " + " ".join(f"{r[k]:10}" for k in col))
    print("TOTALE", {k: sum(r[k] for r in ris) for k in col})

if __name__ == "__main__":
    sys.exit(main())
