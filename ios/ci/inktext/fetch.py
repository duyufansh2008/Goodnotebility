"""Fetch only public data into the explicitly selected scratch directory."""
import concurrent.futures
import hashlib
import sys
import urllib.request
from pathlib import Path

root = Path(sys.argv[1])
root.mkdir(parents=True, exist_ok=True)
(root / "timed").mkdir(exist_ok=True)

mmah = "https://raw.githubusercontent.com/skishore/makemeahanzi/bddc96d41bef78427ed0e034e9f7e31d71fd1b92/"
uci = "https://archive.ics.uci.edu/static/public/"
tegaki = "https://raw.githubusercontent.com/tegaki/tegaki/7a74e442c4130cccc226a7e7c2b683ac94c0cccb/"
sources = {
    "graphics.txt": mmah + "graphics.txt",
    "ARPHICPL.TXT": mmah + "APL/english/ARPHICPL.TXT",
    "pendigits.zip": uci + "81/pen+based+recognition+of+handwritten+digits.zip",
    "mw-trajectory-data.zip": uci + "175/character+trajectories.zip",
    "simplified.xml": tegaki + "tegaki-models/data/train/simplified-chinese/handwriting-zh_CN.xml",
}


def fetch(entry):
    name, url = entry
    target = root / name
    if not target.exists():
        with urllib.request.urlopen(url, timeout=60) as stream:
            data = stream.read()
        target.write_bytes(data)
    return target.read_bytes()


def timed(line):
    oid, path = line.split("\t")
    filename = "timed/" + Path(path).name
    data = fetch((filename, tegaki + path))
    blob = b"blob " + str(len(data)).encode() + b"\0" + data
    if hashlib.sha1(blob).hexdigest() != oid or b"timestamp=" not in data:
        raise ValueError(path)


if __name__ == "__main__":
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(fetch, sources.items()))
        list(pool.map(timed, Path(__file__).with_name("tegaki.tsv").read_text().splitlines()))
    print("Fetched the public inputs. train.py verifies the training archives before use.")
