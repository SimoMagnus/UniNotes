"""Controlla che build_db.py dia sempre lo stesso risultato.

Due controlli sugli stessi atenei (`--solo`, mai tutti):
1. stessi file di partenza, PYTHONHASHSEED diversi (l'ordine dei `set` e dei `dict` con
   chiavi stringa cambia da un processo all'altro): file identici;
2. idempotenza: la build legge database/corsi/<ateneo>.json come punto di partenza, quindi
   una seconda build sopra il risultato della prima non deve cambiare più niente. Prima
   alcune citazioni dei libri cambiavano a ogni build (un doppione che compariva e spariva,
   un ISBN che passava da un libro all'altro). `--senza-idempotenza` lo salta.

`--partenza DIR`: parte da DIR/<ateneo>.json invece che dai file attuali (es. da una copia
salvata dopo una build, per vedere che si arriva allo stesso risultato).

Alla fine i file del database tornano com'erano (database/corsi/<ateneo>.json, meta.json,
indice_corsi.json, non_associati.json), salvo `--tieni` (resta l'ultima build).

Servono i contributi automatici in database/contrib/auto (non sono nella repo): senza, la
build non ha righe dei libri da unire e il controllo non prova niente (avviso).

Uso:
    python tools/db_builder/prova_determinismo.py --solo unica,unicz,unige,unime,unimi
    python tools/db_builder/prova_determinismo.py --solo unige --semi 1,2,3

Esce con 1 se i risultati sono diversi, con l'elenco delle differenze.
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
DB = ROOT / "database"
BUILD = pathlib.Path(__file__).resolve().parent / "build_db.py"
COMUNI = [DB / "meta.json", DB / "indice_corsi.json", ROOT / "data" / "raw" / "universitaly" / "non_associati.json"]


def _file(uids: list[str]) -> list[pathlib.Path]:
    return [DB / "corsi" / f"{u}.json" for u in uids] + COMUNI


def _salva(files: list[pathlib.Path], dove: pathlib.Path) -> None:
    for k, p in enumerate(files):
        if p.exists():
            shutil.copy2(p, dove / f"{k}_{p.name}")


def _ripristina(files: list[pathlib.Path], dove: pathlib.Path) -> None:
    for k, p in enumerate(files):
        b = dove / f"{k}_{p.name}"
        if b.exists():
            shutil.copy2(b, p)
        elif p.exists():
            p.unlink()


def _parti_da(uids: list[str], partenza: pathlib.Path | None) -> None:
    if partenza:
        for u in uids:
            shutil.copy2(partenza / f"{u}.json", DB / "corsi" / f"{u}.json")


def _build(uids: list[str], seme: str) -> None:
    env = dict(os.environ, PYTHONHASHSEED=seme, PYTHONIOENCODING="utf-8")
    r = subprocess.run([sys.executable, str(BUILD), "--solo", ",".join(uids)], env=env,
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    if r.returncode:
        sys.stderr.write(r.stdout + r.stderr)
        raise SystemExit(f"build_db.py fallita (PYTHONHASHSEED={seme})")


def _risultato(uids: list[str]) -> dict[str, bytes]:
    return {u: (DB / "corsi" / f"{u}.json").read_bytes() for u in uids}


def _cit(lb: dict) -> str:
    return lb.get("citazione") or lb.get("titolo") or ""


def differenze(a: bytes, b: bytes, massimo: int = 40) -> list[str]:
    """Differenze leggibili tra due file di un ateneo: insegnamenti in più o in meno e,
    per ogni insegnamento, i libri e gli altri campi diversi."""
    da, db = json.loads(a), json.loads(b)
    out = []
    ia = {i["id"]: (c["id"], i) for c in da["corsi"] for i in c.get("insegnamenti") or []}
    ib = {i["id"]: (c["id"], i) for c in db["corsi"] for i in c.get("insegnamenti") or []}
    for k in sorted(ia.keys() - ib.keys()):
        out.append(f"solo nella prima: {ia[k][0]} / {k}")
    for k in sorted(ib.keys() - ia.keys()):
        out.append(f"solo nella seconda: {ib[k][0]} / {k}")
    for k in sorted(ia.keys() & ib.keys()):
        (corso, x), (_, y) = ia[k], ib[k]
        if x == y:
            continue
        la, lb = [_cit(z) for z in x.get("libri") or []], [_cit(z) for z in y.get("libri") or []]
        if la != lb:
            out.append(f"{corso} / {k}: libri {len(la)} -> {len(lb)}")
            out += [f"    - {t[:160]}" for t in la if t not in lb]
            out += [f"    + {t[:160]}" for t in lb if t not in la]
            if sorted(la) == sorted(lb):
                out.append("    (stessi libri in un altro ordine)")
        elif x.get("libri") != y.get("libri"):
            out.append(f"{corso} / {k}: stesse citazioni, campi dei libri diversi")
        campi = sorted(c for c in x.keys() | y.keys() if c != "libri" and x.get(c) != y.get(c))
        if campi:
            out.append(f"{corso} / {k}: campi diversi {', '.join(campi)}")
        if len(out) >= massimo:
            out.append("…")
            break
    if not out and a != b:
        out.append("stessi insegnamenti, differenze fuori dagli insegnamenti (corsi o testata)")
    return out


def _confronta(uids, prima: dict, seconda: dict, titolo: str) -> bool:
    ok = True
    for u in uids:
        if prima[u] != seconda[u]:
            ok = False
            print(f"\n{u}: {titolo}")
            print("\n".join(differenze(prima[u], seconda[u])))
    return ok


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser()
    ap.add_argument("--solo", required=True, help="id atenei separati da virgola")
    ap.add_argument("--semi", default="1,2", help="valori di PYTHONHASHSEED separati da virgola (almeno 2)")
    ap.add_argument("--senza-idempotenza", action="store_true", help="salta la seconda build sopra la prima")
    ap.add_argument("--partenza", type=pathlib.Path, help="cartella con i file <ateneo>.json da cui partire")
    ap.add_argument("--tieni", action="store_true", help="lascia nel database il risultato dell'ultima build")
    args = ap.parse_args()
    uids = [u for u in args.solo.split(",") if u]
    semi = [s for s in args.semi.split(",") if s]
    if len(semi) < 2 or not all(s.isdigit() for s in semi):
        raise SystemExit("servono almeno due semi numerici")
    auto = DB / "contrib" / "auto"
    for u in uids:
        if not any(auto.glob(f"{u}.json")) and not any(auto.glob(f"{u}_*.json")):
            print(f"ATTENZIONE: nessun contributo automatico per {u} in {auto}: il controllo non prova le unioni dei libri")
    files = _file(uids)
    ok = True
    with tempfile.TemporaryDirectory() as tmp:
        copia = pathlib.Path(tmp)
        _salva(files, copia)
        try:
            risultati = {}
            for s in semi:
                _ripristina(files, copia)
                _parti_da(uids, args.partenza)
                _build(uids, s)
                risultati[s] = _risultato(uids)
                print(f"build con PYTHONHASHSEED={s}: fatta")
            for s in semi[1:]:
                ok &= _confronta(uids, risultati[semi[0]], risultati[s], f"diverso tra PYTHONHASHSEED={semi[0]} e {s}")
            if not args.senza_idempotenza:
                # seconda build sopra il risultato dell'ultima (già nel database), con un altro seme
                _build(uids, str(int(semi[-1]) + 1))
                print("seconda build sopra la prima: fatta")
                ok &= _confronta(uids, risultati[semi[-1]], _risultato(uids), "la seconda build cambia il risultato della prima")
        finally:
            if not args.tieni:
                _ripristina(files, copia)
    print("\nrisultati identici" if ok else "\nrisultati diversi")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
