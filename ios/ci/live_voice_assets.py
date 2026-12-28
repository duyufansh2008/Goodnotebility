"""Prepare the separately downloadable, revision-pinned Live voices. No user input or audio."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import hashlib
import json
import re
import shutil
import struct
import subprocess
import sys
import tempfile


def fetch(root, item):
    dest = root / item["path"]
    dest.parent.mkdir(parents=True, exist_ok=True)
    print("Fetching", item["path"], flush=True)
    for suffix in ("", "?download=true"):
        result = subprocess.run(["curl", "-q", "--proto", "=https", "--proto-redir", "=https",
                                 "--retry", "3", "--max-time", "420", "--connect-timeout", "15",
                                 "-fsSL", item["url"] + suffix, "-o", str(dest)])
        if result.returncode:
            continue
        length = dest.stat().st_size
        if item.get("size", length) != length:
            continue
        with dest.open("rb") as f:
            if len(item["digest"]) == 64:
                digest = hashlib.file_digest(f, "sha256").hexdigest()
            else:
                digest = hashlib.sha1(f"blob {length}\0".encode() + f.read()).hexdigest()
        if digest == item["digest"]:
            return
    raise ValueError("Cannot verify " + item["path"])


def fields(data):
    # Read the known SentencePiece ModelProto without executing downloaded code.
    index = 0

    def varint():
        nonlocal index
        v = 0
        for shift in range(0, 70, 7):
            byte = data[index]
            index += 1
            v |= (byte & 127) << shift
            if byte < 128:
                return v
        raise ValueError("Malformed varint")

    while index < len(data):
        tag = varint()
        wire = tag & 7
        if wire == 0:
            value = varint()
        elif wire == 2:
            size = varint()
            value = data[index:index + size]
            index += size
        elif wire == 5:
            value = struct.unpack_from("<f", data, index)[0]
            index += 4
        else:
            raise ValueError("Unexpected wire type")
        yield tag >> 3, value


def vocabulary(root):
    pieces = {}
    count = 0
    for kind, value in fields((root / "tokenizer.model").read_bytes()):
        if kind == 1:
            piece = dict(fields(value))
            if piece.get(3, 1) in (1, 6):
                pieces[piece[1].decode()] = [count, int(piece[2])]
            count += 1
        if kind == 2 and dict(fields(value)).get(3) != 2:
            raise ValueError("A BPE vocabulary is required")
        if kind == 3 and not dict(fields(value)).get(3, True):
            raise ValueError("Expected a dummy prefix")
    if count != 16384:
        raise ValueError("Unexpected vocabulary size")
    return pieces


def voices(root):
    profiles = {}
    for folder in ("base", "yue"):
        meta = json.loads((root / (folder + ".json")).read_text())
        prompt = meta["prompt_templates"]
        available = meta["builtin_voices"] if folder == "base" else [meta["default_voice"]]
        for voice in available:
            key = {"Bella": "en", "Yuewen": "zh", "male_default": "yue"}.get(voice["voice"])
            if key:
                profiles[key] = dict(prefix=prompt["user_prompt_prefix_token_ids"] + [6],
                                     codes=voice["prompt_audio_codes"],
                                     after=[7] + prompt["user_prompt_after_reference_token_ids"],
                                     suffix=prompt["assistant_prompt_prefix_token_ids"] + [6])
    if set(profiles) != {"en", "zh", "yue"}:
        raise ValueError("Voice prompt missing")
    return profiles


def cantonese(root):
    tokens = json.loads((root / "added_tokens.json").read_text())

    def syllable(raw):
        if not re.fullmatch("[a-z]+[1-6]", raw):
            raise KeyError(raw)
        sound = raw[:-1]
        result = []
        if sound not in ("ng", "m"):
            for n in (2, 1):
                onset = "<o-" + sound[:n] + ">"
                if onset in tokens:
                    result.append(tokens[onset])
                    sound = sound[n:]
                    break
        return result + [tokens["<r-" + sound + ">"], tokens["<t" + raw[-1] + ">"]]

    terms = {}
    weights = {}
    for src in sorted(root.glob("rime-*.yaml")):
        for line in src.read_text().splitlines():
            cols = line.split("\t")
            if len(cols) < 2 or not 1 <= len(cols[0]) <= 6 or cols[0].startswith("#"):
                continue
            word, sound = cols[:2]
            if len(sound.split()) != len(word):
                continue
            try:
                weight = float(cols[2].strip("%")) if len(cols) > 2 and cols[2] else 100
                if weight <= weights.get(word, -1):
                    continue
                terms[word] = [i for part in sound.split() for i in syllable(part)]
                weights[word] = weight
            except (KeyError, ValueError):
                continue
    if len(terms) < 10000:
        raise ValueError("Incomplete pronunciation dictionary")
    return terms


def prepare(root, output):
    sources = json.loads(Path(__file__).with_name("live-voice-assets.json").read_text())
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(lambda item: fetch(root, item), sources))
    for name, value in [("codec/voices", voices(root)), ("codec/pieces", vocabulary(root)),
                        ("yue/jyut", cantonese(root))]:
        (root / (name + ".json")).write_text(json.dumps(value, separators=(",", ":"), ensure_ascii=False))
    output.mkdir(parents=True, exist_ok=True)
    manifest = []
    for group in ("base", "yue", "codec"):
        for path in sorted((root / group).iterdir(), key=lambda p: p.name):
            with path.open("rb") as f:
                sha = hashlib.file_digest(f, "sha256").hexdigest()
            manifest.append(dict(group=group, name=path.name, bytes=path.stat().st_size, digest=sha))
            shutil.copyfile(path, output / (group + "-" + path.name))
    for file in ("NOTICE", "LICENSE", "rime-LICENSE"):
        shutil.copyfile(root / file, output / (file + ".txt"))
    (output / "LiveVoiceAssets.json").write_text(json.dumps(manifest, indent=2) + "\n")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        prepare(Path(folder), Path(sys.argv[1]))
