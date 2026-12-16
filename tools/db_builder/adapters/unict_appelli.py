"""Appelli d'esame dell'Università di Catania dai siti dei dipartimenti.

La pagina "Calendario esami" di ogni corso (`www.<dip>.unict.it/corsi/<classe>/esami`) ha il
menu dell'anno accademico (`?aa=<id>`) e le sessioni (`?sessione=<n>&aa=<id>`); la tabella
elenca per anno di corso: [codice,] insegnamento, docente e le date ("22/01/2027 10:00",
a volte con l'aula). Non tutti i dipartimenti aggiornano il menu, per cui si leggono l'a.a.
corrente e il precedente e si tengono solo le date future. Senza codice l'insegnamento si
riconosce dal nome, solo se unico nel corso.
"""
from __future__ import annotations

import concurrent.futures as cf
import html
import json
import pathlib
import re
import time
import unicodedata

from .unibo import Client, _testo

ROOT = pathlib.Path(__file__).resolve().parents[3]
DATA = re.compile(r"(\d{2})/(\d{2})/(\d{4})(?:\s+(\d{1,2})[:.](\d{2}))?\s*([^\d][^\n]*?)?(?=\s*\d{2}/\d{2}/\d{4}|$)")


def _norm(s: str) -> str:
    s = unicodedata.normalize("NFKD", (s or "").replace("’", "'")).encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


def _nome_corso(s: str) -> str:
    """Nome del corso confrontabile tra il titolo della pagina («Corso di laurea in Ingegneria
    industriale (elettrica, gestionale, meccanica)», «… in Laurea Magistrale in Giurisprudenza»)
    e il database: senza «Corso di laurea … in», senza parentesi."""
    s = re.sub(r"\([^)]*\)", " ", s or "")
    for _ in range(2):
        s = re.sub(r"(?i)^\s*(?:corso di\s+)?laurea(?:\s+magistrale)?(?:\s+a\s+ciclo\s+unico)?\s+in\s+", "", s)
        s = re.sub(r"(?i)^\s*(?:master'?s?\s+)?degree\s+(?:course|programme|program)\s+in\s+", "", s)
    return _norm(s)


def leggi_tabella(s: str, fonte: str) -> list[tuple[str | None, str, str | None, list[dict]]]:
    """[(codice, nome, docente, [esame, …])] di una pagina di sessione.

    Le pagine dei corsi in inglese (es. interdip lm-data: «Course unit», «Teaching Staff») hanno le
    date mese/giorno («12/16/2026»): l'ordine si ricava dalla pagina (un numero oltre 12 nel primo o
    nel secondo posto); in inglese, se la pagina non lo dice, le date non si leggono."""
    out = []
    coppie = [(int(a), int(b)) for a, b in re.findall(r"\b(\d{2})/(\d{2})/20\d\d\b", s)]
    if any(a > 12 for a, _ in coppie):
        ordine = "gm"
    elif any(b > 12 for _, b in coppie):
        ordine = "mg"
    else:
        ordine = None
    for tab in re.findall(r"<table.*?</table>", s, re.S):
        righe = re.findall(r"<tr.*?</tr>", tab, re.S)
        if not righe:
            continue
        testa = [_testo(c).lower() for c in re.findall(r"<t[hd][^>]*>(.*?)</t[hd]>", righe[0], re.S)]
        ing = not any("insegnamento" in h for h in testa)
        if ing and not any(h.startswith("course") for h in testa):
            continue
        ordine_tab = ordine or (None if ing else "gm")
        if ordine_tab is None:
            continue
        cod_col = testa[0].startswith("cod")
        i_ins = next(i for i, h in enumerate(testa) if ("insegnamento" in h if not ing else h.startswith("course")))
        i_doc = next((i for i, h in enumerate(testa) if "docent" in h or "teaching staff" in h or "teacher" in h), None)
        n_meta = max(i_ins, i_doc if i_doc is not None else -1) + 1
        for tr in righe[1:]:
            c = re.findall(r"<td[^>]*>(.*?)</td>", tr, re.S)
            if len(c) <= n_meta:
                continue
            docente = _testo(c[i_doc]) or None if i_doc is not None else None
            esami = []
            for cella in c[n_meta:]:
                t = _testo(re.sub(r"<br\s*/?>", " ", cella))
                for g, m, a, hh, mm, resto in DATA.findall(t):
                    if ordine_tab == "mg":
                        g, m = m, g
                    if not (1 <= int(m) <= 12 and 1 <= int(g) <= 31):
                        continue
                    resto = (resto or "").strip(" -,;") or None
                    nota = resto if resto and re.search(r"(?i)riservat|fuori corso|studenti|solo |esonero|prova", resto) else None
                    esami.append({"tipo": "prova_in_itinere" if nota and re.search(r"(?i)itinere|esonero", nota) else "appello",
                                  "titolo": None, "data": f"{a}-{m}-{g}",
                                  "ora": f"{int(hh):02d}:{mm}" if hh else None,
                                  "luogo": None if nota else resto, "modalita": None,
                                  "iscrizioni_dal": None, "iscrizioni_al": None,
                                  "docenti": docente, "note": nota, "fonte": fonte})
            if esami:
                out.append((_testo(c[0]) if cod_col else None, _testo(c[i_ins]), docente, esami))
    return out


def fetch_appelli(uid: str = "unict", corsi: list[dict] | None = None, anno: int | None = None,
                  log=print) -> dict[str, list[dict]]:
    """{codice insegnamento: [esame, …]} con le date future dei calendari dei corsi."""
    anno = anno or (time.localtime().tm_year if time.localtime().tm_mon >= 9 else time.localtime().tm_year - 1)
    oggi = time.strftime("%Y-%m-%d")
    if corsi is None:
        corsi = json.loads((ROOT / "database" / "corsi" / f"{uid}.json").read_text(encoding="utf-8"))["corsi"]
    c = Client(rate=3.0)

    # Pagina «Calendario esami» di ogni corso (sito/corsi/<corso>): dall'indirizzo del corso
    # (www.<dip> o web.<dip>, anche con /it/); per i corsi con solo l'indirizzo del dipartimento
    # o del catalogo (smartedu) si cercano i corsi linkati nelle home dei dipartimenti e si tiene
    # la pagina il cui titolo è il nome del corso, se è una sola (la classe nell'indirizzo a
    # volte è di un altro corso: di3a /corsi/l-26 è Scienze e tecnologie alimentari).
    sito_di: dict[str, str] = {}
    for x in corsi:
        for u in (x.get("url_catalogo"), x.get("url")):
            m = re.match(r"https?://((?:www|web)\.[\w-]+\.unict\.it)/(?:it/)?corsi/([\w-]+)", u or "")
            if m:
                sito_di[x["id"]] = f"{m.group(1)}/corsi/{m.group(2)}"
                break
    senza = [x for x in corsi if x["id"] not in sito_di and x.get("insegnamenti")]
    if senza:
        usati = {s.lower() for s in sito_di.values()}
        host = {m.group(1) for x in corsi for u in (x.get("url"), x.get("url_catalogo"))
                if (m := re.match(r"https?://((?:www|web)\.[\w-]+\.unict\.it)(?:/|$)", u or ""))}
        # anche i siti dei dipartimenti nel database (il contributo può avere solo il catalogo smartedu)
        f = ROOT / "database" / "corsi" / f"{uid}.json"
        for y in (json.loads(f.read_text(encoding="utf-8"))["corsi"] if f.exists() else []):
            for u in (y.get("url"), y.get("url_catalogo")):
                if m := re.match(r"https?://((?:www|web)\.[\w-]+\.unict\.it)(?:/|$)", u or ""):
                    host.add(m.group(1))
        host.add("www.interdip.unict.it")
        candidati = set()
        for h in sorted(host):
            r = c.get(f"https://{h}/")
            for hh, slug in re.findall(r'href="(?:https?://((?:www|web)\.[\w-]+\.unict\.it))?/corsi/([\w-]+)/?"',
                                       r.text if r else ""):
                s = f"{hh or h}/corsi/{slug}"
                if s.lower() not in usati:
                    candidati.add(s)
        per_titolo: dict[str, set[str]] = {}
        livello: dict[str, str | None] = {}
        for s in sorted(candidati):
            r = c.get(f"https://{s}/esami")
            t = re.search(r"<title>[^|<]*\|\s*([^<]+)</title>", r.text if r else "")
            # stessa pagina da due siti (dei/corsi/lm-data rimanda a interdip): l'indirizzo finale
            m = re.match(r"https://((?:www|web)\.[\w-]+\.unict\.it/corsi/[\w-]+)/esami/?$", r.url if r else "")
            if t and m:
                per_titolo.setdefault(_nome_corso(html.unescape(t.group(1))), set()).add(m.group(1))
                tit = html.unescape(t.group(1)).lower()
                livello[m.group(1)] = ("lmcu" if "ciclo unico" in tit else "lm" if re.search(r"magistrale|master", tit)
                                       else "l" if re.search(r"corso di laurea|bachelor", tit) else None)
        for x in senza:
            trovati = per_titolo.get(_nome_corso(x.get("nome") or ""), set())
            # lo stesso corso su due siti dello stesso dipartimento (dipbiogeo e dsbga): uno solo
            if len({t.split("/", 1)[1].lower() for t in trovati}) == 1:
                trovati = {sorted(trovati)[0]}
            if len(trovati) > 1:  # stesso nome per triennale e magistrale: il livello nel titolo e la classe
                cl = (x.get("classe") or "").upper()
                liv = "lmcu" if x.get("durata_anni") in (5, 6) else "lm" if cl.startswith("LM") else "l" if cl.startswith("L") else None
                trovati = {t for t in trovati if livello.get(t) and livello[t] == liv}
            if len(trovati) == 1:
                sito_di[x["id"]] = next(iter(trovati))
        log(f"[{uid}] pagine degli esami trovate dalle home dei dipartimenti: "
            f"{sum(1 for x in senza if x['id'] in sito_di)} su {len(senza)} corsi")

    def corso(x: dict) -> dict[str, list[dict]]:
        ins = x.get("insegnamenti") or []
        sito = sito_di.get(x["id"])
        if not ins or not sito:
            return {}
        base = "https://" + sito + "/esami"
        r = c.get(base)
        if not r:
            return {}
        # la build dà gli appelli di questa pagina solo a questo corso (build_db.PagineCorsi)
        x["url_esami"] = base
        opz = dict((_testo(t), v) for v, t in re.findall(r'<option value="(\d+)"[^>]*>(.*?)</option>', r.text))
        aa = [opz[k] for k in (f"{anno}/{anno + 1}", f"{anno - 1}/{anno}") if k in opz]
        pagine = set()
        for a in aa:
            pagine.add(f"{base}?sessione=1&aa={a}")
            r1 = c.get(f"{base}?sessione=1&aa={a}")
            for h in re.findall(r'href="([^"]*/esami\?sessione=\d+&(?:amp;)?aa=' + a + r')"', r1.text if r1 else ""):
                pagine.add("https://" + sito.split("/")[0] + html.unescape(h) if h.startswith("/") else html.unescape(h))
        per_cod = {i["codice"]: i["codice"] for i in ins if i.get("codice")}
        per_nome: dict[str, set[str]] = {}
        for i in ins:
            if i.get("codice"):
                per_nome.setdefault(_norm(i["nome"]), set()).add(i["codice"])
        out: dict[str, dict[tuple, dict]] = {}
        for p in sorted(pagine):
            rp = c.get(p)
            for cod, nome, _doc, esami in leggi_tabella(rp.text if rp else "", p):
                k = per_cod.get(cod) if cod else None
                if not k and len(per_nome.get(_norm(nome), ())) == 1:
                    k = next(iter(per_nome[_norm(nome)]))
                if not k:
                    continue
                for e in esami:
                    if e["data"] >= oggi:
                        out.setdefault(k, {}).setdefault((e["data"], e["ora"], e["docenti"]), e)
        return {k: list(v.values()) for k, v in out.items()}

    res: dict[str, dict[tuple, dict]] = {}
    with cf.ThreadPoolExecutor(3) as ex:
        for d in ex.map(corso, corsi):
            for k, lst in d.items():
                for e in lst:  # stessa data per più canali/docenti: un appello con tutti i docenti
                    # `pagine`: i calendari dei corsi che elencano l'appello; la build lo dà solo a quei corsi
                    v = res.setdefault(k, {}).setdefault((e["data"], e["ora"]), dict(e, pagine=[]))
                    if e["fonte"] not in v["pagine"]:
                        v["pagine"].append(e["fonte"])
                    if e["docenti"] and e["docenti"] not in (v["docenti"] or "").split(", "):
                        v["docenti"] = ", ".join(x for x in (v["docenti"], e["docenti"]) if x)
    fin = {k: sorted(v.values(), key=lambda e: (e["data"], e["ora"] or "")) for k, v in res.items()}
    log(f"[{uid}] appelli: {sum(len(v) for v in fin.values())} date future per {len(fin)} insegnamenti; "
        f"richieste: {c.requests}")
    return fin
