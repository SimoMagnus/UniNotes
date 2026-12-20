"""Controlla, ateneo per ateneo, i contributi riletti (database/contrib/auto/<uid>.json) prima della build.

Confronta ogni contributo nuovo con:
- la copia di sicurezza dei contributi di prima (cartella passata con --copia): data della lettura,
  corsi, insegnamenti, libri, appelli, corsi rimasti senza insegnamenti;
- il database dell'ultimo commit (HEAD:database/corsi/<uid>.json): CFU dello stesso insegnamento
  (stesso corso, curriculum, anno e codice, o nome se manca il codice). Un CFU nuovo multiplo intero
  (x2, x3…) di quello di prima è il difetto già visto nel Course Catalogue Cineca a dicembre 2026.

Esito per ateneo:
- RIPRISTINA: lettura non di oggi (fetch fallito), corsi o insegnamenti calati oltre la soglia,
  o nessun corso: si rimette il file della copia;
- CFU: molti CFU moltiplicati (oltre --soglia-cfu degli insegnamenti confrontati): da correggere;
- AVVISO: cali più piccoli, libri o appelli calati molto, alcuni CFU moltiplicati;
- OK.

Sola lettura. Uso:
    python -X utf8 tools/db_builder/controllo_rilettura.py --copia F:/UniNotes_backup_db/auto_2026-12-04
        [--solo uid1,uid2] [--oggi 2026-12-20] [--json esito.json] [--esempi 5]
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import subprocess
from datetime import date

ROOT = pathlib.Path(__file__).resolve().parents[2]
AUTO = ROOT / "database" / "contrib" / "auto"
PRINCIPALE = re.compile(r"^[a-z0-9]+\.json$")


def carica(p: pathlib.Path) -> dict | None:
    try:
        return json.loads(p.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def da_head(uid: str) -> dict | None:
    try:
        out = subprocess.run(["git", "show", f"HEAD:database/corsi/{uid}.json"], cwd=ROOT,
                             capture_output=True, check=True).stdout
        return json.loads(out.decode("utf-8"))
    except (subprocess.CalledProcessError, ValueError):
        return None


def conta(doc: dict | None) -> dict:
    s = {"corsi": 0, "insegnamenti": 0, "libri": 0, "esami": 0, "corsi_vuoti": 0, "appelli_codici": 0}
    if not doc:
        return s
    for c in doc.get("corsi") or []:
        s["corsi"] += 1
        ins = c.get("insegnamenti") or []
        if not ins:
            s["corsi_vuoti"] += 1
        s["insegnamenti"] += len(ins)
        for i in ins:
            s["libri"] += len(i.get("libri") or [])
            s["esami"] += len(i.get("esami") or [])
    app = doc.get("appelli") or {}
    if isinstance(app, dict):
        s["appelli_codici"] = len(app)
        s["esami"] += sum(len(v) for v in app.values() if isinstance(v, list))
    return s


def norm(t) -> str:
    return re.sub(r"\s+", " ", str(t or "")).strip().lower()


def chiavi(doc: dict | None) -> dict:
    """(corso, curriculum, anno, codice o nome) -> cfu; None se la chiave è ambigua."""
    m: dict = {}
    for c in (doc or {}).get("corsi") or []:
        for i in c.get("insegnamenti") or []:
            cfu = i.get("cfu")
            if not isinstance(cfu, (int, float)) or cfu <= 0:
                continue
            k = (c.get("id"), norm(i.get("curriculum")), i.get("anno"), norm(i.get("codice")) or "n:" + norm(i.get("nome")))
            if k in m and m[k] != cfu:
                m[k] = None
            else:
                m.setdefault(k, cfu)
    return m


def confronto_cfu(nuovo: dict, vecchio: dict | None, esempi: int):
    a, b = chiavi(nuovo), chiavi(vecchio)
    confrontati = cambiati = multipli = 0
    es = []
    for k, cfu in a.items():
        old = b.get(k)
        if cfu is None or old is None:
            continue
        confrontati += 1
        if cfu == old:
            continue
        cambiati += 1
        r = cfu / old
        if r >= 2 and abs(r - round(r)) < 1e-9:
            multipli += 1
            if len(es) < esempi:
                es.append(f"{k[0]} a{k[2]} {k[3][:40]}: {old:g} -> {cfu:g}")
    return confrontati, cambiati, multipli, es


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--copia", required=True, help="cartella con i contributi di prima")
    ap.add_argument("--solo")
    ap.add_argument("--oggi", default=date.today().isoformat())
    ap.add_argument("--soglia", type=float, default=0.05, help="calo di corsi/insegnamenti che fa ripristinare")
    ap.add_argument("--soglia-cfu", type=float, default=0.02, help="quota di CFU moltiplicati che chiede correzione")
    ap.add_argument("--esempi", type=int, default=3)
    ap.add_argument("--json")
    a = ap.parse_args()
    copia = pathlib.Path(a.copia)
    uids = sorted(p.stem for p in AUTO.iterdir() if PRINCIPALE.match(p.name))
    if a.solo:
        uids = [u for u in a.solo.split(",") if u]
    risultati = {}
    for uid in uids:
        nuovo, prima = carica(AUTO / f"{uid}.json"), carica(copia / f"{uid}.json")
        sn, sp = conta(nuovo), conta(prima)
        if not sp["corsi"] and not sn["corsi"]:
            continue  # scuole senza corsi raccolti
        motivi, avvisi = [], []
        gen = (nuovo or {}).get("generato_il") or ""
        if not gen.startswith(a.oggi):
            motivi.append(f"letto il {gen or '?'} (non oggi)")
        if not sn["corsi"]:
            motivi.append("nessun corso")
        for k in ("corsi", "insegnamenti"):
            if sp[k] and sn[k] < sp[k] * (1 - a.soglia):
                motivi.append(f"{k} {sp[k]} -> {sn[k]}")
            elif sp[k] and sn[k] < sp[k]:
                avvisi.append(f"{k} {sp[k]} -> {sn[k]}")
        for k in ("libri", "esami"):
            if sp[k] and sn[k] < sp[k] * 0.8:
                avvisi.append(f"{k} {sp[k]} -> {sn[k]}")
        if sn["corsi_vuoti"] > sp["corsi_vuoti"]:
            avvisi.append(f"corsi senza insegnamenti {sp['corsi_vuoti']} -> {sn['corsi_vuoti']}")
        conf, camb, mult, es = confronto_cfu(nuovo or {}, da_head(uid), a.esempi)
        if motivi:
            esito = "RIPRISTINA"
        elif conf and mult / conf > a.soglia_cfu:
            esito = "CFU"
        elif avvisi or mult:
            esito = "AVVISO"
        else:
            esito = "OK"
        if mult and esito != "CFU":
            avvisi.append(f"CFU moltiplicati {mult}")
        risultati[uid] = {"esito": esito, "motivi": motivi, "avvisi": avvisi, "prima": sp, "ora": sn,
                          "cfu": {"confrontati": conf, "cambiati": camb, "moltiplicati": mult, "esempi": es}}
        print(f"{esito:10} {uid:18} corsi {sp['corsi']}->{sn['corsi']}  ins {sp['insegnamenti']}->{sn['insegnamenti']}"
              f"  libri {sp['libri']}->{sn['libri']}  esami {sp['esami']}->{sn['esami']}"
              f"  CFU cambiati {camb}/{conf}, moltiplicati {mult}"
              + (f"  | {'; '.join(motivi + avvisi)}" if motivi or avvisi else ""))
        for e in es if mult else []:
            print(f"{'':12}{e}")
    tot = {}
    for r in risultati.values():
        tot[r["esito"]] = tot.get(r["esito"], 0) + 1
    print("Totale:", ", ".join(f"{k} {v}" for k, v in sorted(tot.items())))
    if a.json:
        pathlib.Path(a.json).write_text(json.dumps(risultati, ensure_ascii=False, indent=1), encoding="utf-8")


if __name__ == "__main__":
    main()
