"""Confronto di database/corsi/<uid>.json con la versione di un commit (di solito HEAD), per le
correzioni degli appelli: insegnamenti persi o nuovi, campi cambiati oltre a esami e
stato_esami, appelli tolti e aggiunti (gli aggiunti devono essere tutti nelle fonti).

    python tools/db_builder/confronto_esami.py uniba,unibas [--rif HEAD] [--trapianta]

--trapianta: scrive il file del commit con i soli `esami` e `stato_esami` presi dalla build
(per non portarsi dietro altri cambiamenti della build, es. le citazioni dei libri), poi
rimette meta.json e indice_corsi.json del commit con impronte, numero di appelli e versione
nuovi degli atenei toccati e rigenera i loro file per corso (dividi_per_corso.py).
"""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import hashlib
import subprocess
import sys
from datetime import datetime, timezone

ROOT = pathlib.Path(__file__).resolve().parents[2]
CAMPI_ESAMI = ("esami", "stato_esami")


def chiave(e: dict) -> tuple:
    return (e.get("data"), e.get("ora"), e.get("tipo"), e.get("docenti") if isinstance(e.get("docenti"), str)
            else json.dumps(e.get("docenti")))


def per_id(doc: dict) -> dict:
    return {(c["id"], i.get("id")): i for c in doc.get("corsi") or [] for i in c.get("insegnamenti") or []}


def confronta(uid: str, rif: str, trapianta: bool) -> dict:
    p = ROOT / "database" / "corsi" / f"{uid}.json"
    vecchio = json.loads(subprocess.run(["git", "show", f"{rif}:database/corsi/{uid}.json"], cwd=ROOT,
                                        capture_output=True, check=True).stdout.decode("utf-8"))
    nuovo = json.loads(p.read_text(encoding="utf-8"))
    pv, pn = per_id(vecchio), per_id(nuovo)
    r = collections.Counter()
    altri_campi = collections.Counter()
    for k, iv in pv.items():
        inn = pn.get(k)
        if inn is None:
            r["insegnamenti_persi"] += 1
            continue
        for f in set(iv) | set(inn):
            if f not in CAMPI_ESAMI and iv.get(f) != inn.get(f):
                altri_campi[f] += 1
        kv = collections.Counter(chiave(e) for e in iv.get("esami") or [])
        kn = collections.Counter(chiave(e) for e in inn.get("esami") or [])
        r["appelli_tolti"] += sum((kv - kn).values())
        r["appelli_aggiunti"] += sum((kn - kv).values())
        r["appelli_prima"] += sum(kv.values())
        r["appelli_dopo"] += sum(kn.values())
    r["insegnamenti_nuovi"] = sum(1 for k in pn if k not in pv)
    out = {"ateneo": uid, **r, "altri_campi_cambiati": dict(altri_campi)}
    if trapianta:
        for c in vecchio.get("corsi") or []:
            for i in c.get("insegnamenti") or []:
                inn = pn.get((c["id"], i.get("id")))
                if inn is not None:
                    for f in CAMPI_ESAMI:
                        if f in inn:
                            i[f] = inn[f]
        # (a capo LF: l'impronta in meta.json è quella del file come sta nel repository)
        p.write_text(json.dumps(vecchio, ensure_ascii=False, indent=1) + "\n", encoding="utf-8", newline="\n")
        out["trapiantato"] = True
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("atenei")
    ap.add_argument("--rif", default="HEAD")
    ap.add_argument("--trapianta", action="store_true")
    a = ap.parse_args()
    uids = a.atenei.split(",")
    for uid in uids:
        print(json.dumps(confronta(uid, a.rif, a.trapianta), ensure_ascii=False), flush=True)
    if a.trapianta:
        from ricostruisci import versione_nuova

        def git_show(f: str) -> dict:
            return json.loads(subprocess.run(["git", "show", f"{a.rif}:database/{f}"], cwd=ROOT, capture_output=True,
                                             check=True).stdout.decode("utf-8"))

        meta = git_show("meta.json")
        for uid in uids:
            f = ROOT / "database" / "corsi" / f"{uid}.json"
            doc = json.loads(f.read_text(encoding="utf-8"))
            m = meta["atenei"][uid]
            m["sha256"] = hashlib.sha256(f.read_bytes()).hexdigest()
            m["esami"] = sum(len(i.get("esami") or []) for c in doc["corsi"] for i in c.get("insegnamenti") or [])
        now = datetime.now(timezone.utc)
        meta["versione"] = versione_nuova(meta.get("versione"), now.strftime("%Y.%m.%d"))
        meta["generato_il"] = now.strftime("%Y-%m-%dT%H:%M:%SZ")
        (ROOT / "database" / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=1) + "\n",
                                                     encoding="utf-8", newline="\n")
        (ROOT / "database" / "indice_corsi.json").write_text(
            json.dumps(git_show("indice_corsi.json"), ensure_ascii=False, indent=1) + "\n", encoding="utf-8",
            newline="\n")
        subprocess.run([sys.executable, "-X", "utf8", str(pathlib.Path(__file__).parent / "dividi_per_corso.py"),
                        "--solo", ",".join(uids)], cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
