"""Prepara il modello Nemotron incluso nelle build desktop (Windows, macOS).

    python tool/prepara_modello_nemotron.py
    python tool/prepara_modello_nemotron.py --installa build/macos/Build/Products/Release/UniNotes.app/Contents/Resources/nemotron

1. Scarica (una volta) l'archivio ufficiale di NVIDIA Nemotron 3.5 ASR
   Streaming 0.6B nella conversione ONNX int8 di sherpa-onnx (blocchi da
   1,12 s, 475 MB) dalle release `asr-models` di sherpa-onnx nella cache
   `app/build/nemotron/`, controllandone lo SHA-256, e ne estrae i quattro
   file in `app/build/nemotron/<cartella del modello>/`, ognuno con il suo
   SHA-256 (gli stessi di lib/features/links/nemotron_model.dart). La cache
   non è nel repository (`build/` è in .gitignore); nella CI la conserva
   actions/cache. Un file già controllato ha accanto `<nome>.sha256`: non si
   rilegge ogni volta. Dopo l'estrazione l'archivio si toglie.
2. Con `--installa CARTELLA` copia nella cartella il modello e i testi delle
   licenze richiesti per la redistribuzione: LICENSE.txt (OpenMDW-1.1),
   NOTICE.txt (autore, provenienza, nessuna affiliazione, esclusione di
   garanzia) e la licenza MIT di ONNX Runtime. Serve su macOS
   (Resources/nemotron nel bundle, prima della firma); su Windows lo fa
   windows/CMakeLists.txt durante `flutter build windows` (data/nemotron
   accanto a uninotes.exe), che usa la stessa cache.

Esce con 1 se l'archivio o un file non si scarica o non corrisponde.
"""
from __future__ import annotations

import argparse
import hashlib
import pathlib
import shutil
import sys
import tarfile
import urllib.request

APP = pathlib.Path(__file__).resolve().parents[1]
DIR = "sherpa-onnx-nemotron-3.5-asr-streaming-0.6b-1120ms-int8-2026-06-11"
URL = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/" + DIR + ".tar.bz2"
ARCHIVE_SHA256 = "adbdd5e9fef87300c37cebfcfc4f1ebe56845c860c8a760af0a1dd65ce9beed3"
ROOT = APP / "build" / "nemotron"
CACHE = ROOT / DIR
FILES = {
    "tokens.txt": "729cc103155bafa785f9cd45746cd41cabe97eab7182fc04d594129587958f8a",
    "joiner.int8.onnx": "4101c7c679a0bc30483794b27a059e34e79232aa2068d78d51231a22c8b0d7ce",
    "decoder.int8.onnx": "19f9c98fc6d0a2c33a65a43b36fdb2e914c26c0aa9764be3aebc502a1e982fb0",
    "encoder.int8.onnx": "2fff2166acaa535bd969fb223c1f0783d71029f143cb298bc54c2afe85abf772",
}
LICENSES = APP / "assets" / "licenses"
EXTRA = {
    LICENSES / "OpenMDW-1.1.txt": "LICENSE.txt",
    LICENSES / "nemotron_NOTICE.txt": "NOTICE.txt",
    LICENSES / "onnxruntime_LICENSE.txt": "onnxruntime_LICENSE.txt",
}


def sha256(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def checked(path: pathlib.Path, want: str) -> bool:
    stamp = path.with_name(path.name + ".sha256")
    if path.exists() and stamp.exists() and stamp.read_text().strip() == want:
        return True
    if path.exists() and sha256(path) == want:
        stamp.write_text(want)
        return True
    return False


def download_archive() -> pathlib.Path | None:
    target = ROOT / (DIR + ".tar.bz2")
    if target.exists() and sha256(target) == ARCHIVE_SHA256:
        return target
    part = target.with_name(target.name + ".part")
    print(f"Scarico {URL}")
    req = urllib.request.Request(URL, headers={"User-Agent": "UniNotes-build"})
    with urllib.request.urlopen(req, timeout=300) as r, part.open("wb") as out:
        while True:
            block = r.read(1 << 20)
            if not block:
                break
            out.write(block)
    got = sha256(part)
    if got != ARCHIVE_SHA256:
        part.unlink()
        print(f"SHA-256 diverso per l'archivio ({got}): scartato", file=sys.stderr)
        return None
    part.replace(target)
    return target


def extract(archive: pathlib.Path) -> bool:
    with tarfile.open(archive, "r:bz2") as tar:
        for member in tar.getmembers():
            name = pathlib.PurePosixPath(member.name).name
            if name not in FILES or not member.isfile():
                continue
            src = tar.extractfile(member)
            if src is None:
                return False
            part = CACHE / (name + ".part")
            with part.open("wb") as out:
                shutil.copyfileobj(src, out, 1 << 20)
            got = sha256(part)
            if got != FILES[name]:
                part.unlink()
                print(f"SHA-256 diverso per {name} ({got}): scartato", file=sys.stderr)
                return False
            part.replace(CACHE / name)
            (CACHE / (name + ".sha256")).write_text(FILES[name])
            print(f"Estratto {name}")
    return all(checked(CACHE / n, s) for n, s in FILES.items())


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--installa", type=pathlib.Path, help="cartella di destinazione")
    args = ap.parse_args()
    CACHE.mkdir(parents=True, exist_ok=True)
    if all(checked(CACHE / n, s) for n, s in FILES.items()):
        print("Già presente: " + ", ".join(FILES))
    else:
        archive = download_archive()
        if archive is None or not extract(archive):
            return 1
        archive.unlink()
    if args.installa:
        dest = args.installa
        dest.mkdir(parents=True, exist_ok=True)
        for name in FILES:
            shutil.copyfile(CACHE / name, dest / name)
        for src, name in EXTRA.items():
            shutil.copyfile(src, dest / name)
        total = sum(f.stat().st_size for f in dest.iterdir())
        print(f"Installato in {dest} ({total / 2**20:.0f} MiB)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
