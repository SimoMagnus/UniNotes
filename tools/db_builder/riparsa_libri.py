"""Riapplica il parser dei libri (adapters/testi._libero) ai libri già nel database, senza rileggere gli atenei.

    python tools/db_builder/riparsa_libri.py --prova [ateneo ...]      # conta e mostra esempi, non scrive
    python tools/db_builder/riparsa_libri.py [ateneo ...]              # corregge
    python tools/db_builder/riparsa_libri.py --da <rev> [ateneo ...]   # parser «vecchio» di un altro commit

Ogni libro conserva la citazione originale: quando titolo, autori, editore e anno sono esattamente quelli
che il parser di `--da` (predefinito: il commit prima di «testi._libero: editore senza la virgoletta del
titolo») ricava dalla citazione, con le stesse pulizie della build (`pulizia.libri` sul solo libro), si
sostituiscono con quelli del parser attuale (stesse pulizie). Libri scritti a mano, scomposti dall'ateneo,
di un altro parser o già cambiati dopo restano come sono. Così una correzione del parser arriva a tutti gli
atenei senza rifare la raccolta (ore di richieste, siti cambiati, CFU del catalogo da ricontrollare) né la
build (la pulizia dei libri di una build nuova cambia anche altre citazioni).

Tocca solo titolo, autori, editore e anno dei libri in `corsi/` e `moduli/`; aggiorna le impronte e la
versione in `meta.json` e rigenera i file per corso degli atenei toccati (dividi_per_corso.py). Dopo serve
`python tools/db_builder/sync_assets.py`.
"""
from __future__ import annotations

import collections
import datetime as dt
import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

QUI = Path(__file__).resolve().parent
sys.path.insert(0, str(QUI))

import pulizia  # noqa: E402
from adapters import testi as nuovo  # noqa: E402
from togli_email import _dump, _formato  # noqa: E402

ROOT = QUI.parents[1]
DB = ROOT / "database"
CAMPI = ("titolo", "autori", "editore", "anno")
DA = "4fceb04a8~1"  # parser prima della correzione dell'editore tra virgolette (06/12/2026)
ANNO_MAX = dt.date.today().year + 1


def parser_vecchio(rev: str):
    src = subprocess.run(["git", "show", f"{rev}:tools/db_builder/adapters/testi.py"], cwd=ROOT,
                         capture_output=True, check=True).stdout
    tmp = Path(tempfile.mkdtemp()) / "testi_vecchio.py"
    tmp.write_bytes(src)
    spec = importlib.util.spec_from_file_location("testi_vecchio", tmp)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _pulito(lb: dict) -> dict | None:
    """Il libro come lo lascia la build (pulizia.libri sul solo libro); None se lo spezza o lo toglie."""
    out = pulizia.libri([lb], ANNO_MAX)
    return out[0] if len(out) == 1 else None


def nuova_versione(lb: dict, vecchio) -> dict | None:
    """I campi nuovi del libro se il libro è proprio il risultato del parser vecchio, altrimenti None."""
    cit = lb.get("citazione")
    if not isinstance(cit, str) or not cit or nuovo._strutturato(cit):
        return None
    a, b = vecchio._libero(cit), nuovo._libero(cit)
    if all(a[k] == b[k] for k in CAMPI):
        return None
    va = _pulito({**lb, **{k: a[k] for k in CAMPI}})
    if va is None or any(va.get(k) != lb.get(k) for k in CAMPI):
        return None  # il libro non viene (o non viene più) da questo parser
    vb = _pulito({**lb, **{k: b[k] for k in CAMPI}})
    if vb is None or vb.get("citazione") != lb.get("citazione"):
        return None
    nuovi = {k: vb.get(k) for k in CAMPI}
    return nuovi if any(nuovi[k] != lb.get(k) for k in CAMPI) else None


def _riparsa(x, vecchio, esempi: list) -> tuple[object, int]:
    if isinstance(x, list):
        out, n = [], 0
        for v in x:
            v2, k = _riparsa(v, vecchio, esempi)
            out.append(v2)
            n += k
        return out, n
    if isinstance(x, dict):
        out, n = {}, 0
        for k, v in x.items():
            if k == "libri" and isinstance(v, list):
                lst = []
                for lb in v:
                    nv = nuova_versione(lb, vecchio) if isinstance(lb, dict) else None
                    if nv:
                        esempi.append(({c: lb.get(c) for c in CAMPI}, nv, lb.get("citazione")))
                        lb = {**lb, **nv}
                        n += 1
                    lst.append(lb)
                out[k] = lst
            else:
                out[k], m = _riparsa(v, vecchio, esempi)
                n += m
        return out, n
    return x, 0


def main(argv: list[str]) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")
    prova = "--prova" in argv
    rev = DA
    if "--da" in argv:
        rev = argv[argv.index("--da") + 1]
    solo = {a for i, a in enumerate(argv) if not a.startswith("--") and (i == 0 or argv[i - 1] != "--da")}
    vecchio = parser_vecchio(rev)
    file = [(c, f) for c in ("corsi", "moduli") for f in sorted((DB / c).glob("*.json")) if not solo or f.stem in solo]
    totale = collections.Counter()
    fd = None
    if not prova:
        from ricostruisci import LOCK, _blocca, versione_nuova  # lo stesso lucchetto delle ricostruzioni
        fd = _blocca()
    toccati: set[str] = set()
    try:
        meta_path = DB / "meta.json"
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        for cartella, f in file:
            testo = f.read_text(encoding="utf-8")
            dati = json.loads(testo)
            esempi: list = []
            nuovi, n = _riparsa(dati, vecchio, esempi)
            if not n:
                continue
            totale[f.stem] += n
            print(f"{cartella}/{f.name}: {n} libri riletti")
            if prova:
                for prima, dopo, cit in esempi[:3]:
                    print(f"    {cit[:110]!r}")
                    for k in CAMPI:
                        if prima.get(k) != dopo.get(k):
                            print(f"      {k}: {str(prima.get(k))[:70]!r} -> {str(dopo.get(k))[:70]!r}")
                continue
            formato = _formato(testo, dati)
            if formato is None:
                print(f"! {cartella}/{f.name}: formato diverso da quello della build, non toccato")
                continue
            f.write_text(_dump(nuovi, formato), encoding="utf-8", newline="\n")
            toccati.add(f.stem)
            m = meta.get("atenei", {}).get(f.stem)
            if cartella == "corsi" and m is not None and m.get("file") == f"corsi/{f.stem}.json":
                m["sha256"] = hashlib.sha256(f.read_bytes()).hexdigest()
        print(f"libri riletti: {sum(totale.values())} in {len(totale)} atenei")
        if toccati:
            now = datetime.now(timezone.utc)
            meta["versione"] = versione_nuova(meta.get("versione"), now.strftime("%Y.%m.%d"))
            meta["generato_il"] = now.strftime("%Y-%m-%dT%H:%M:%SZ")
            meta_path.write_text(json.dumps(meta, ensure_ascii=False, indent=1) + "\n", encoding="utf-8",
                                 newline="\n")
            r = subprocess.run([sys.executable, "-X", "utf8", str(QUI / "dividi_per_corso.py"),
                                "--solo", ",".join(sorted(toccati))], cwd=ROOT)
            if r.returncode:
                return r.returncode
    finally:
        if fd is not None:
            os.close(fd)
            LOCK.unlink(missing_ok=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
