"""Via dal database le date d'esame future spostate o tolte nelle fonti per corso (oggi: unict).

Le pagine «Calendario esami» dei corsi di Catania si rileggono per intero (tutte le sessioni
dell'anno accademico corrente e del precedente, adapters/unict_appelli.py). La build tiene le date
già nel database che la fonte non elenca più (build_db.appelli_ancora_nella_fonte: alcune bacheche
rilette sono parziali); qui invece una data futura si toglie quando:
- la pagina degli esami del corso (`url_esami` nel contributo) è stata letta in questo giro;
- quella pagina elenca ancora il codice dell'insegnamento con date future;
- la data con la stessa ora non c'è più (es. Chimica L-27 «Fisica I» 26/01/2027 → 25/01/2027).
Un codice che non compare più nella pagina tiene le sue date (non si sa perché manca).

Lavora sul file della build (database/corsi/<uid>.json) prima di confronto_esami.py --trapianta;
cambia solo `esami` e, se un insegnamento resta senza appelli, `stato_esami`.

    python tools/db_builder/togli_date_spostate.py unict [--oggi AAAA-MM-GG] [--prova]
"""
from __future__ import annotations

import argparse
import collections
import datetime as dt
import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]


def _chiave(u: str | None) -> str:
    u = (u or "").strip().lower().split("://", 1)[-1]
    return (u[4:] if u.startswith("www.") else u).split("?", 1)[0].rstrip("/")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("uid")
    ap.add_argument("--oggi", default=dt.date.today().isoformat())
    ap.add_argument("--prova", action="store_true")
    a = ap.parse_args()
    db_f = ROOT / "database" / "corsi" / f"{a.uid}.json"
    db = json.loads(db_f.read_text(encoding="utf-8"))
    con = json.loads((ROOT / "database" / "contrib" / "auto" / f"{a.uid}.json").read_text(encoding="utf-8"))
    pagina = {c["id"]: _chiave(c["url_esami"]) for c in con["corsi"] if c.get("url_esami")}
    # (pagina, codice) -> {(data, ora)} delle date future lette in questo giro
    fresche: dict[tuple[str, str], set] = collections.defaultdict(set)
    for cod, lst in con["appelli"].items():
        for e in lst:
            if (e.get("data") or "") >= a.oggi:
                for p in e.get("pagine") or [e.get("fonte")]:
                    fresche[(_chiave(p), cod)].add((e["data"], e.get("ora")))
    pagine_lette = {p for p, _ in fresche}
    conta, esempi = collections.Counter(), []
    for c in db["corsi"]:
        p = pagina.get(c["id"])
        if not p or p not in pagine_lette:
            continue
        for i in c.get("insegnamenti") or []:
            ora_fonte = fresche.get((p, i.get("codice")))
            if not ora_fonte or not i.get("esami"):
                continue
            tieni = []
            for e in i["esami"]:
                if (e.get("data") or "") >= a.oggi and (e["data"], e.get("ora")) not in ora_fonte:
                    stessa_data = any(d == e["data"] for d, _ in ora_fonte)
                    conta["ora_cambiata" if stessa_data else "data_spostata_o_tolta"] += 1
                    if len(esempi) < 8:
                        esempi.append(f"{c['id']}: {i.get('nome')} {e['data']} {e.get('ora')}")
                    continue
                tieni.append(e)
            if len(tieni) != len(i["esami"]):
                i["esami"] = tieni
                if not tieni:
                    i["stato_esami"] = "da_aggiungere"
    print(json.dumps({"ateneo": a.uid, **conta}, ensure_ascii=False))
    for x in esempi:
        print("  ·", x)
    if not a.prova:
        db_f.write_text(json.dumps(db, ensure_ascii=False, indent=1) + "\n", encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
