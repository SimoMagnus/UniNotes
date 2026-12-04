"""Semestre dedotto per gli insegnamenti che non lo hanno, solo quando è quasi certo.

Applicato da build_db.py come ultimo passo, dopo pulizia.py: tocca soltanto gli insegnamenti con
`periodo` vuoto, quindi non sostituisce mai un semestre dichiarato dall'ateneo. Ogni valore dedotto ha
`periodo_fonte` che dice da dove viene («Dedotto: …»).

Due regole, misurate il 12/11/2026 sui 229.487 insegnamenti con il semestre noto (script di analisi
nello scratchpad della sessione; rapporto approvato dall'utente il 13/11/2026):

- **A, date del periodo didattico** (`periodo_inizio`/`periodo_fine`, anche nella forma con l'ora
  «30/06/2027 00:00:00» che pulizia.periodo non legge): inizio tra settembre e novembre e fine entro
  5 mesi → "1"; inizio a febbraio o marzo e durata fino a 7 mesi → "2". Esatta nel 99,9 % dei casi noti
  (83.151 su 83.218); gli errori erano soprattutto insegnamenti annuali di UniSa (ottobre–aprile), esclusi
  dal limite dei 5 mesi.
- **C, stesso codice d'insegnamento in un altro corso dello stesso ateneo** (insegnamento mutuato o
  replica di sede) con il semestre noto e uguale in tutte le occorrenze. Esatta nel 93,8 % dei casi in
  media, ma molto diversa da ateneo ad ateneo: si applica solo dove è esatta.

Ogni regola vale in un ateneo soltanto se, sugli insegnamenti di quell'ateneo con il semestre noto, dà
il semestre giusto in almeno il 98 % di almeno 30 casi (la misura si rifà a ogni build). Mai «annuale»;
atenei telematici esclusi (spesso senza semestri). Le regole provate e scartate, perché sotto la soglia:
le date degli appelli (≥ 98 % solo alla Bocconi) e il confronto con lo stesso insegnamento in altri atenei
(al massimo 89 %).
"""
from __future__ import annotations

import datetime as dt
import re
from collections import defaultdict

SOGLIA = 0.98
MIN_CASI = 30


def _data(s) -> dt.date | None:
    m = re.match(r"(\d{2})/(\d{2})/(\d{4})(?:[ T]\d{1,2}:\d{2}(?::\d{2})?)?$", str(s or "").strip())
    if not m:
        return None
    try:
        return dt.date(int(m.group(3)), int(m.group(2)), int(m.group(1)))
    except ValueError:
        return None


def semestre_da_date(inizio, fine) -> str | None:
    """Regola A: "1", "2" o None (date mancanti, annuali o fuori dai due semestri)."""
    a, b = _data(inizio), _data(fine)
    if not a or not b or b <= a:
        return None
    mesi = (b.year - a.year) * 12 + b.month - a.month
    if a.month in (9, 10, 11) and mesi <= 5:
        return "1"
    if a.month in (2, 3) and mesi <= 7:
        return "2"
    return None


PREFISSO = "Dedotto"


def _dedotto(i) -> bool:
    return str(i.get("periodo_fonte") or "").startswith(PREFISSO)


def togli_dedotti(corsi: list[dict]) -> int:
    """Toglie i semestri dedotti in una build precedente (build_db, alla lettura del file vecchio)."""
    n = 0
    for c in corsi:
        for i in c.get("insegnamenti") or []:
            if _dedotto(i):
                i["periodo"] = None
                i.pop("periodo_fonte", None)
                n += 1
    return n


def _noto(i) -> str | None:
    """Semestre noto da una fonte dell'ateneo; un semestre dedotto non conta mai come noto."""
    p = i.get("periodo")
    return p if p in ("1", "2", "annuale") and not _dedotto(i) else None


def _precisione(coppie) -> bool:
    """coppie: lista di booleani (previsione giusta). Vale con ≥ MIN_CASI casi e ≥ SOGLIA."""
    return len(coppie) >= MIN_CASI and sum(coppie) / len(coppie) >= SOGLIA


def applica(corsi: list[dict], telematica: bool = False) -> int:
    """Riempie `periodo` (e `periodo_fonte`) dove manca e una regola valida per l'ateneo lo dice.
    Restituisce il numero di insegnamenti riempiti."""
    if telematica:
        return 0
    insegnamenti = [(c, i) for c in corsi for i in c.get("insegnamenti") or []]

    # --- misura delle regole sugli insegnamenti noti di questo ateneo (prima di riempire nulla)
    visti, prova_a = set(), []
    for _, i in insegnamenti:
        p = _noto(i)
        if not p:
            continue
        k = (i.get("codice") or i.get("nome"), i.get("periodo_inizio"), i.get("periodo_fine"))
        if k in visti:
            continue  # stesso insegnamento in più corsi o curricula: una volta sola
        visti.add(k)
        s = semestre_da_date(i.get("periodo_inizio"), i.get("periodo_fine"))
        if s:
            prova_a.append(s == p)
    regola_a = _precisione(prova_a)

    per_codice: dict[str, list[tuple[dict, dict]]] = defaultdict(list)
    for c, i in insegnamenti:
        cod = str(i.get("codice") or "").strip().upper()
        if cod:
            per_codice[cod].append((c, i))
    prova_c = []
    for occ in per_codice.values():
        noti_per_corso = {}
        for c, i in occ:
            if _noto(i):
                noti_per_corso.setdefault(c.get("id"), _noto(i))
        if len(noti_per_corso) < 2:
            continue
        for corso, p in noti_per_corso.items():
            altri = {q for c2, q in noti_per_corso.items() if c2 != corso}
            if len(altri) == 1 and next(iter(altri)) in ("1", "2"):
                prova_c.append(next(iter(altri)) == p)
    regola_c = _precisione(prova_c)

    # --- riempimento: prima A, poi C solo dove A non dice nulla; si guardano solo i semestri originali
    noti_codice = {}
    for cod, occ in per_codice.items():
        valori = {_noto(i) for _, i in occ if _noto(i)}
        if len(valori) == 1:
            v = next(iter(valori))
            if v in ("1", "2"):
                corsi_noti = sorted({c.get("id") for c, i in occ if _noto(i)})
                noti_codice[cod] = (v, corsi_noti)
    n = 0
    for c, i in insegnamenti:
        if i.get("periodo") not in (None, ""):
            continue
        if regola_a:
            s = semestre_da_date(i.get("periodo_inizio"), i.get("periodo_fine"))
            if s:
                i["periodo"] = s
                i["periodo_fonte"] = (f"Dedotto dalle date del periodo didattico ({str(i.get('periodo_inizio'))[:10]}–"
                                      f"{str(i.get('periodo_fine'))[:10]})")
                n += 1
                continue
        if regola_c:
            cod = str(i.get("codice") or "").strip().upper()
            if cod in noti_codice:
                v, corsi_noti = noti_codice[cod]
                altri = [x for x in corsi_noti if x != c.get("id")]
                if altri:
                    i["periodo"] = v
                    i["periodo_fonte"] = (f"Dedotto: stesso insegnamento (codice {i.get('codice')}) nel corso "
                                          f"{altri[0]}" + (f" e in altri {len(altri) - 1}" if len(altri) > 1 else ""))
                    n += 1
    return n
