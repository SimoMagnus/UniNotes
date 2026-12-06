"""Toglie dal database già costruito l'apostrofo o le virgolette isolati all'inizio dei libri.

    python tools/db_builder/togli_segni_libri.py [ateneo ...]      # corregge
    python tools/db_builder/togli_segni_libri.py --verifica         # controlla soltanto

Alcune pagine usano «' » come punto elenco («' P. Atkins, L. Jones, Principi di Chimica,
Zanichelli», PoliTO) e il parser lasciava la virgoletta che chiude un titolo «"Titolo," Wiley»
all'inizio dell'editore («" Wiley»). La build li toglie già (`pulizia.senza_segno_iniziale` in
`pulizia.libri`); questo script applica la stessa regola ai file `corsi/<ateneo>.json` e
`moduli/<ateneo>.json` esistenti senza rifare la raccolta né la build (la pulizia dei libri di
una build nuova cambia anche altre citazioni, vedi il commit dei semestri dedotti del 13/11/2026).
Tocca solo titolo, citazione, autori ed editore dei libri; aggiorna le impronte e la versione in
`meta.json` e rigenera i file per corso degli atenei toccati (dividi_per_corso.py). Dopo la
correzione serve `python tools/db_builder/sync_assets.py` (copia `meta.json` negli asset dell'app).

Con --verifica non scrive nulla ed esce con 1 se in `corsi/` o `moduli/` c'è ancora un libro con
il segno iniziale.
"""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

QUI = Path(__file__).resolve().parent
sys.path.insert(0, str(QUI))

from pulizia import CAMPI_SEGNO, segno_iniziale, senza_segno_iniziale  # noqa: E402
from togli_email import _dump, _formato  # noqa: E402  (stessa serializzazione dei file della build)

ROOT = QUI.parents[1]
DB = ROOT / "database"


def _pulisci(x) -> tuple[object, int]:
    """Copia di `x` con i libri senza segno iniziale, e il numero di libri cambiati."""
    if isinstance(x, list):
        out, n = [], 0
        for v in x:
            v2, k = _pulisci(v)
            out.append(v2)
            n += k
        return out, n
    if isinstance(x, dict):
        out, n = {}, 0
        for k, v in x.items():
            if k == "libri" and isinstance(v, list):
                nuovi = [senza_segno_iniziale(lb) if isinstance(lb, dict) else lb for lb in v]
                n += sum(a is not b for a, b in zip(v, nuovi))
                out[k] = nuovi
            else:
                out[k], m = _pulisci(v)
                n += m
        return out, n
    return x, 0


def _casi(x, dove: str, out: list[str]) -> None:
    if isinstance(x, list):
        for v in x:
            _casi(v, dove, out)
    elif isinstance(x, dict):
        for k, v in x.items():
            if k == "libri" and isinstance(v, list):
                for lb in v:
                    if isinstance(lb, dict):
                        for c in CAMPI_SEGNO:
                            if segno_iniziale(lb.get(c)):
                                out.append(f"  · {dove}: {c} «{lb[c][:50]}»")
            else:
                _casi(v, dove, out)


def _file(solo: set[str]):
    for cartella in ("corsi", "moduli"):
        for f in sorted((DB / cartella).glob("*.json")):
            if not solo or f.stem in solo:
                yield cartella, f


def verifica(solo: set[str] | None = None) -> int:
    casi: list[str] = []
    for cartella, f in _file(solo or set()):
        _casi(json.loads(f.read_text(encoding="utf-8")), f"{cartella}/{f.name}", casi)
    for r in casi[:50]:
        print(r)
    if casi:
        print(f"{len(casi)} libri con apostrofo o virgolette isolati all'inizio: "
              "python tools/db_builder/togli_segni_libri.py")
        return 1
    print("Nessun libro con apostrofo o virgolette isolati all'inizio.")
    return 0


def main(argv: list[str]) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")
    if "--verifica" in argv:
        return verifica({a for a in argv if a != "--verifica"})
    solo = set(argv)
    from ricostruisci import LOCK, _blocca, versione_nuova  # lo stesso lucchetto delle ricostruzioni

    fd = _blocca()
    toccati: set[str] = set()
    try:
        meta_path = DB / "meta.json"
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        for cartella, f in _file(solo):
            uid = f.stem
            testo = f.read_text(encoding="utf-8")
            dati = json.loads(testo)
            nuovi, n = _pulisci(dati)
            if not n:
                continue
            formato = _formato(testo, dati)
            if formato is None:
                print(f"! {cartella}/{f.name}: formato diverso da quello della build, non toccato")
                continue
            f.write_text(_dump(nuovi, formato), encoding="utf-8", newline="\n")
            toccati.add(uid)
            print(f"{cartella}/{f.name}: {n} libri senza apostrofo o virgolette isolati all'inizio")
            m = meta.get("atenei", {}).get(uid)
            if cartella == "corsi" and m is not None and m.get("file") == f"corsi/{uid}.json":
                m["sha256"] = hashlib.sha256(f.read_bytes()).hexdigest()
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
        os.close(fd)
        LOCK.unlink(missing_ok=True)
    print(f"atenei corretti: {', '.join(sorted(toccati)) or 'nessuno'}")
    return verifica(solo)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
