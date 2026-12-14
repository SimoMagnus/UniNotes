"""Nome dell'appello nella fonte (titolo) contro nome dell'insegnamento a cui è attaccato (sola lettura).

    python tools/db_builder/controllo_nomi_appelli.py <file con gli id separati da virgola> <uscita.json> [cartella dei corsi]

La fonte grezza è database/contrib (contrib/auto completo solo nel checkout principale).

Per ogni appello del database cerca nella fonte grezza gli appelli con la stessa data e ora
(e docenti in comune se ci sono), sotto qualunque codice. Classi:
  ok              titolo sotto un codice dell'insegnamento e nome uguale (o simile senza un
                  altro insegnamento che ha esattamente quel nome)
  generico        titolo che non è un nome («Appello II - sessione invernale»)
  altro_codice    la fonte ha quell'appello solo sotto altri codici, con un altro titolo e
                  almeno un docente in comune
  ok_altro_codice come sopra, ma con il nome di questo insegnamento (codice del piano diverso
                  da quello della bacheca)
  stesso_codice_altra_variante  il codice ha più titoli diversi, e questo non è il suo
  stesso_codice_diverso         il codice ha un solo titolo ed è diverso (corso integrato, nome cambiato, traduzione)
  omonimo_esatto  il titolo è esattamente il nome di un altro insegnamento dell'ateneo, non di questo
  passato / futuro_assente / fonte_senza_titoli
"""
import collections
import json
import pathlib
import re
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from controllo_esami import carica_grezzi, codici, norm, ora, parole_doc  # noqa: E402

LETTURA = "2026-12-05"  # le fonti sono state lette tra il 5 e il 7/12: prima di qui gli appelli non ci sono più
GENERICO = re.compile(r"^(appello|sessione|esame|prova|i+ appello|[0-9]+ appello)\b|\bsessione\b")


def uguale(t, n):
    return norm(t) == norm(n)


from build_db import nomi_simili as simile  # noqa: E402


uids = open(sys.argv[1]).read().strip().split(",")
out = sys.argv[2]
tot = collections.Counter()
per = {}
campioni = collections.defaultdict(lambda: collections.defaultdict(list))
for uid in uids:
    p = pathlib.Path(sys.argv[3] if len(sys.argv) > 3 else "database/corsi") / f"{uid}.json"
    if not p.exists():
        continue
    doc = json.loads(p.read_text(encoding="utf-8"))
    g = carica_grezzi(uid, [pathlib.Path("database/contrib")])
    titoli_fonte = sum(1 for lst in g.values() for e in lst if e.get("titolo"))
    per_dt = collections.defaultdict(list)
    tit_cod = collections.defaultdict(set)
    for cod, lst in g.items():
        for e in lst:
            per_dt[(e.get("data"), ora(e.get("ora")))].append((cod, e.get("titolo") or "", parole_doc(e.get("docenti"))))
            if e.get("titolo"):
                tit_cod[cod].add(norm(e["titolo"]))
    nomi = collections.Counter(norm(i["nome"]) for c in doc["corsi"] for i in c["insegnamenti"])
    r = collections.Counter()
    for c in doc["corsi"]:
        for i in c["insegnamenti"]:
            cs = codici(i)
            n = i["nome"]
            for e in i.get("esami") or []:
                r["appelli"] += 1
                pe = parole_doc(e.get("docenti"))
                cand = per_dt.get((e.get("data"), ora(e.get("ora"))), [])
                cand = [x for x in cand if not pe or not x[2] or (x[2] & pe)]
                propri = [x for x in cand if x[0] in cs and x[1]]
                altri = [x for x in cand if x[0] not in cs and x[1] and pe and x[2] and (x[2] & pe)]
                if not propri and not altri:
                    k = ("fonte_senza_titoli" if not titoli_fonte else
                         "passato" if e["data"] < LETTURA else "futuro_assente")
                elif propri:
                    tt = {x[1] for x in propri}
                    if any(uguale(t, n) for t in tt):
                        k = "ok"
                    elif all(GENERICO.search(norm(t)) for t in tt):
                        k = "generico"
                    elif any(simile(t, n) for t in tt):
                        k = "omonimo_esatto" if all(nomi.get(norm(t)) for t in tt) else "ok"
                    else:
                        varianti = set().union(*(tit_cod[x[0]] for x in propri))
                        k = "stesso_codice_altra_variante" if any(simile(v, n) for v in varianti) else "stesso_codice_diverso"
                else:
                    tt = {x[1] for x in altri}
                    if any(uguale(t, n) for t in tt) or all(GENERICO.search(norm(t)) for t in tt):
                        k = "ok_altro_codice"
                    elif any(simile(t, n) for t in tt) and not all(nomi.get(norm(t)) for t in tt):
                        k = "ok_altro_codice"
                    else:
                        k = "altro_codice"
                r[k] += 1
                lst = campioni[uid][k]
                if k not in ("ok", "passato", "fonte_senza_titoli", "ok_altro_codice") and len(lst) < 300:
                    lst.append((c["id"][:55], i.get("codice"), n, sorted({x[1] for x in (propri or altri)})[:3],
                                sorted({x[0] for x in (propri or altri)})[:3], e["data"], e.get("ora")))
    per[uid] = dict(r)
    for k, v in r.items():
        tot[k] += v
print(dict(tot))
CL = ["altro_codice", "stesso_codice_altra_variante", "omonimo_esatto", "stesso_codice_diverso", "generico", "futuro_assente"]
for uid, r in sorted(per.items(), key=lambda x: -(x[1].get("altro_codice", 0) + x[1].get("stesso_codice_altra_variante", 0) + x[1].get("omonimo_esatto", 0)))[:40]:
    print(uid, {k: r.get(k, 0) for k in CL}, "su", r.get("appelli"))
json.dump({"per": per, "campioni": campioni}, open(out, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
