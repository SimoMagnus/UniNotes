"""Apple ID numerico dell'app su App Store Connect, cercato per bundle ID con la chiave API.

    python3 asc_app_id.py <file .p8> <key id> <issuer id> <bundle id>

Stampa solo il numero (niente se l'app non c'è). Serve a app_store_connect.sh quando il secret
APPSTORE_ID è vuoto: altool di Xcode 26 a volte non ricava l'app dal bundle ID («Cannot determine
the Apple ID from Bundle ID», errore 19). Firma il JWT (ES256) con openssl, senza librerie esterne.
Non stampa mai la chiave né il token.
"""
import base64
import json
import subprocess
import sys
import time
import urllib.parse
import urllib.request


def b64url(dati: bytes) -> str:
    return base64.urlsafe_b64encode(dati).rstrip(b"=").decode()


def der_in_raw(firma: bytes) -> bytes:
    """Firma ECDSA DER (SEQUENCE di due INTEGER) → r||s di 32 byte ciascuno, come vuole il JWT."""
    if firma[0] != 0x30:
        raise ValueError("firma DER inattesa")
    i = 2 if firma[1] < 0x80 else 2 + (firma[1] & 0x7F)
    parti = []
    for _ in range(2):
        if firma[i] != 0x02:
            raise ValueError("INTEGER atteso nella firma")
        lunghezza = firma[i + 1]
        valore = firma[i + 2:i + 2 + lunghezza].lstrip(b"\x00")
        parti.append(valore.rjust(32, b"\x00"))
        i += 2 + lunghezza
    return parti[0] + parti[1]


def token(chiave: str, key_id: str, issuer: str) -> str:
    adesso = int(time.time())
    testa = b64url(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}).encode())
    corpo = b64url(json.dumps({"iss": issuer, "iat": adesso, "exp": adesso + 600,
                               "aud": "appstoreconnect-v1"}).encode())
    da_firmare = f"{testa}.{corpo}".encode()
    firma = subprocess.run(["openssl", "dgst", "-sha256", "-sign", chiave], input=da_firmare,
                           capture_output=True, check=True).stdout
    return f"{testa}.{corpo}.{b64url(der_in_raw(firma))}"


def main() -> None:
    chiave, key_id, issuer, bundle = sys.argv[1:5]
    query = urllib.parse.urlencode({"filter[bundleId]": bundle, "fields[apps]": "bundleId", "limit": "5"})
    req = urllib.request.Request(f"https://api.appstoreconnect.apple.com/v1/apps?{query}",
                                 headers={"Authorization": f"Bearer {token(chiave, key_id, issuer)}"})
    with urllib.request.urlopen(req, timeout=30) as risposta:
        dati = json.load(risposta).get("data", [])
    # il filtro di Apple può restituire anche bundle ID che iniziano allo stesso modo
    for app in dati:
        if app.get("attributes", {}).get("bundleId") == bundle:
            print(app["id"])
            return


if __name__ == "__main__":
    main()
