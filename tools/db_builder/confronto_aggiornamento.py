"""Confronta, ateneo per ateneo, il database ricostruito (database/per_corso nella cartella di lavoro)
con quello dell'ultimo commit (HEAD), per decidere se un aggiornamento si può accettare.

Per ogni ateneo: corsi, anni, curricula, insegnamenti, insegnamenti con periodo, libri, appelli.
Segnala (BLOCCO) i corsi spariti senza voce in corsi_sostituiti.json, i cali di insegnamenti o libri
oltre la soglia, gli appelli scesi a zero e gli anni di corso persi; (AVVISO) gli id di insegnamento
cambiati oltre il 5% (i dati degli studenti sono legati agli id).

Uso: python -X utf8 tools/db_builder/confronto_aggiornamento.py [uid1,uid2] [--soglia 0.03] [--json out.json]
Esce con codice 1 se c'è almeno un BLOCCO.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
PC = ROOT / "database" / "per_corso"


def statistiche(file_corsi: dict[str, dict]) -> dict:
    corsi, anni, curr, ins, per, libri, esami, ids = {}, set(), 0, 0, 0, 0, 0, set()
    for doc in file_corsi.values():
        for c in doc.get("corsi", []):
            corsi[c["id"]] = c.get("nome", "")
            curr += len(c.get("curricula") or [])
            for i in c.get("insegnamenti", []):
                ins += 1
                ids.add(i.get("id"))
                anni.add((c["id"], i.get("anno")))
                per += 1 if i.get("periodo") else 0
                libri += len(i.get("libri") or [])
                esami += len(i.get("esami") or [])
    return dict(corsi=corsi, anni=anni, curricula=curr, insegnamenti=ins, con_periodo=per, libri=libri,
                esami=esami, ids=ids)


def leggi_lavoro(uid: str) -> dict[str, dict]:
    out = {}
    for f in (PC / uid).glob("*.json"):
        if f.name != "indice.json":
            out[f.name] = json.loads(f.read_text(encoding="utf-8"))
    return out


def leggi_head(uid: str) -> dict[str, dict]:
    ls = subprocess.run(["git", "ls-tree", "-r", "--name-only", "HEAD", f"database/per_corso/{uid}/"],
                        cwd=ROOT, capture_output=True, text=True, encoding="utf-8").stdout.split()
    nomi = [p for p in ls if p.endswith(".json") and not p.endswith("/indice.json")]
    if not nomi:
        return {}
    inp = "".join(f"HEAD:{p}\n" for p in nomi).encode("utf-8")
    r = subprocess.run(["git", "cat-file", "--batch"], cwd=ROOT, input=inp, capture_output=True).stdout
    out, pos = {}, 0
    for p in nomi:
        nl = r.index(b"\n", pos)
        testa = r[pos:nl].split()
        size = int(testa[2])
        corpo = r[nl + 1: nl + 1 + size]
        pos = nl + 1 + size + 1
        out[p.rsplit("/", 1)[1]] = json.loads(corpo.decode("utf-8"))
    return out


def sostituiti() -> set[str]:
    p = ROOT / "database" / "corsi_sostituiti.json"
    if not p.exists():
        return set()
    d = json.loads(p.read_text(encoding="utf-8"))
    voci = d.get("corsi", d) if isinstance(d, dict) else d
    out = set()
    if isinstance(voci, dict):
        out |= set(voci)
    elif isinstance(voci, list):
        for v in voci:
            if isinstance(v, dict):
                out |= {v.get("da"), v.get("id"), v.get("vecchio")} - {None}
    return out


def confronta(uid: str, soglia: float, sost: set[str]) -> dict:
    a, b = statistiche(leggi_head(uid)), statistiche(leggi_lavoro(uid))
    blocchi, avvisi = [], []
    spariti = [c for c in a["corsi"] if c not in b["corsi"] and c not in sost]
    if spariti:
        blocchi.append(f"{len(spariti)} corsi spariti: {', '.join(spariti[:4])}")
    for k in ("insegnamenti", "libri"):
        if a[k] and b[k] < a[k] * (1 - soglia):
            blocchi.append(f"{k} {a[k]} → {b[k]}")
    if a["esami"] and not b["esami"]:
        blocchi.append(f"appelli {a['esami']} → 0")
    # l'anno «None» (insegnamenti senza anno) che sparisce è un miglioramento, non una perdita
    anni_persi = {x for x in a["anni"] if x[0] in b["corsi"] and x[1] is not None} - b["anni"]
    if anni_persi:
        blocchi.append(f"{len(anni_persi)} anni di corso persi (es. {sorted(anni_persi, key=str)[0]})")
    if a["ids"]:
        cambiati = len(a["ids"] - b["ids"]) / len(a["ids"])
        if cambiati > 0.05:
            avvisi.append(f"id di insegnamento cambiati: {cambiati:.0%}")
    if a["con_periodo"] and b["con_periodo"] < a["con_periodo"] * (1 - soglia):
        avvisi.append(f"periodi {a['con_periodo']} → {b['con_periodo']}")
    riga = {k: (len(a[k]), len(b[k])) if isinstance(a[k], (dict, set)) else (a[k], b[k])
            for k in ("corsi", "anni", "curricula", "insegnamenti", "con_periodo", "libri", "esami")}
    return dict(uid=uid, valori=riga, blocchi=blocchi, avvisi=avvisi)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("atenei", nargs="?")
    ap.add_argument("--soglia", type=float, default=0.03)
    ap.add_argument("--json")
    a = ap.parse_args()
    uids = a.atenei.split(",") if a.atenei else sorted(p.name for p in PC.iterdir() if p.is_dir())
    sost = sostituiti()
    esiti = [confronta(u, a.soglia, sost) for u in uids]
    for e in esiti:
        v = e["valori"]
        cifre = " ".join(f"{k}={x}→{y}" for k, (x, y) in v.items() if x != y) or "invariato"
        stato = "BLOCCO" if e["blocchi"] else ("AVVISO" if e["avvisi"] else "ok")
        print(f"{e['uid']:<18} {stato:<7} {cifre}")
        for m in e["blocchi"] + e["avvisi"]:
            print(f"{'':<27}- {m}")
    if a.json:
        pathlib.Path(a.json).write_text(json.dumps(esiti, ensure_ascii=False, indent=1), encoding="utf-8")
    sys.exit(1 if any(e["blocchi"] for e in esiti) else 0)


if __name__ == "__main__":
    main()
