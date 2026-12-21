"""Check and prepare independent release notes in a disposable release checkout."""
import argparse
import datetime
import json
from pathlib import Path
import re
import subprocess
import sys
import unicodedata

ROOT = Path(__file__).resolve().parents[2]
LABELS = {"ios": "", "development": "开发 ", "server": "服务端 "}
PLATFORMS = (*LABELS, "web")
VERSION = re.compile(r"[0-9]+(?:\.[0-9]+){2}(?:-[A-Za-z0-9]+(?:[.-][A-Za-z0-9]+)*)?")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_web(raw):
    def unique(pairs):
        require(len(dict(pairs)) == len(pairs), "重复的网页字段")
        return dict(pairs)

    data = json.loads(raw, object_pairs_hook=unique)
    require(isinstance(data, dict) and set(data) == {"title", "body"}, "需要 title 和 body")
    for row in data.values():
        require(isinstance(row, list) and len(row) == 3 and all(
            isinstance(x, str) and x.strip() == x and x and len(x.encode("utf-16-le")) <= 8192
            and all(ord(c) >= 32 or c == "\n" for c in x) for x in row), "需要三语文案，每段最多 4096 个 UTF-16 单元")
    return data


def read_entry(path, platform):
    suffix = "json" if platform == "web" else "md"
    require(re.fullmatch(r"[0-9a-f]{32}\." + suffix, path.name)
            and path.is_file() and not path.is_symlink() and path.stat().st_size <= 131072,
            f"无效文件 {path}")
    raw = path.read_bytes().decode("utf-8")
    if platform == "web":
        return read_web(raw)
    line = raw.strip()
    require(line and raw == line + "\n" and len(line.splitlines()) == 1 and not line.startswith(("#", "- ", "* "))
            and all(c.isprintable() for c in line), f"请只写一行正文并以换行结束 {path}")
    return line


def inventory(root):
    changes = root / "changes"
    require(changes.is_dir() and not changes.is_symlink(), "缺少 changes 目录")
    pending = {key: {} for key in PLATFORMS}
    seen, texts, archived = {}, {}, {}
    for path in sorted(changes.rglob("*")):
        parts = path.relative_to(changes).parts
        platform = parts[0]
        require(platform in PLATFORMS and not path.is_symlink(), f"未知平台或符号链接 {path}")
        if path.is_dir():
            require(len(parts) == 1 or (len(parts) == 2 and VERSION.fullmatch(parts[1])), f"无效版本目录 {path}")
            continue
        entry = read_entry(path, platform)
        require(path.stem not in seen, f"重复标识 {path} 和 {seen.get(path.stem)}")
        seen[path.stem] = path
        if len(parts) == 2:
            content = entry["body"][0] if platform == "web" else entry
            key = (platform, unicodedata.normalize("NFKC", " ".join(content.split())).casefold())
            require(key not in texts, f"重复内容 {path} 和 {texts.get(key)}")
            texts[key] = path
            pending[platform][path] = entry
        else:
            archived.setdefault((platform, parts[1]), {})[path] = entry
    for (platform, version), entries in archived.items():
        if platform == "web":
            continue  # The original journal generator validates translated stable IDs.
        log = root / ("ios/CHANGELOG.md" if platform == "ios" else "CHANGELOG.md")
        title = "## " + LABELS[platform] + version + " · "
        _, marker, rest = log.read_text().partition(title)
        lines = set(rest.split("\n## ", 1)[0].splitlines())
        require(marker and all(f"- {line}" in lines for line in entries.values()),
                f"{log} 缺少 {version} 的归档内容")
    return pending


def markdown(root, platform, version, day, entries):
    path = root / ("ios/CHANGELOG.md" if platform == "ios" else "CHANGELOG.md")
    text = path.read_text(encoding="utf-8")
    before, separator, rest = text.partition("## 未发布\n")
    require(separator and not before.endswith("#"), f"未找到待发布段 {path}")
    pending, marker, history = rest.partition("\n## ")
    label = LABELS[platform]
    title = f"## {label}{version}"
    if re.search("^" + re.escape(title) + r"(?:\s|$)", text, re.M):
        require(not entries and not pending.strip(), "版本已存在，不能追加新条目")
        return
    # The legacy root section belongs to development, never to a server-only release.
    current = "" if platform == "server" else pending.strip()
    remaining = pending.strip() if platform == "server" else ""
    lines = [f"- {line}" for line in entries.values()]
    if current:
        lines.append(current)
    require(lines, "没有可发布的条目")
    section = f"{title} · {day}\n" + "\n".join(lines)
    if remaining:
        section = remaining + "\n\n" + section
    path.write_text(before + separator + "\n" + section + "\n" + marker + history, encoding="utf-8")


def web(root, day, entries):
    """Append in source order. The journal itself reverses that order and computes coordinates."""
    releases = root / "shared/releases.ts"
    translations = root / "src/locales/journal.ts"
    bundle = root / "ios/MilesWrite/JournalReleases.json"
    old = json.loads(bundle.read_text())["items"]
    rows, messages = [], []
    for path, entry in entries.items():
        key = f"{day}-{path.stem}"
        rows.append("  " + json.dumps([key, entry["title"][0], entry["body"][0]], ensure_ascii=False) + ",\n")
        for field in ("title", "body"):
            values = json.dumps(entry[field][1:], ensure_ascii=False)
            messages.append(f'  "{key}-{field}":{values},\n')

    text, locale = releases.read_text(), translations.read_text()
    end, start = "\n] as const;", ">={\n"
    require(text.count(end) == locale.count(start) == 1, "网页日志格式已变更")
    date = f"{day.year} 年 {day.month} 月 {day.day} 日"
    english = f"{day:%B} {day.day}, {day.year}"
    text, a = re.subn(r"(block\('date',legacy\?'[^']*':)'[^']*'", rf"\g<1>'{date}'", text)
    locale, b = re.subn(r'  "date": \[\s*"[^"]*",\s*"[^"]*"\s*\]',
                        f'  "date": [\n    "{date}",\n    "{english}"\n  ]', locale)
    require(a == b == 1, "无法更新日志日期")
    releases.write_text(text.replace(end, "\n" + "".join(rows) + end[1:]))
    translations.write_text(locale.replace(start, start + "".join(messages)))
    subprocess.run(["node", "ios/ci/journal.mjs"], cwd=root, check=True)
    subprocess.run(["node", "ios/ci/journal.mjs", "--check"], cwd=root, check=True)
    new = json.loads(bundle.read_text())["items"]
    require(len(new) == len(old) + 2 * len(entries) and len(new) <= 2048
            and bundle.stat().st_size <= 2 * 1024 * 1024 and new[-1]["y"] < 250000
            and [x["id"] for x in new[2 + 2 * len(entries):]] == [x["id"] for x in old[2:]],
            "网页日志超出原生限制或旧条目标识发生变化")


def prepare(root, platform, version, day):
    require(VERSION.fullmatch(version), "需要三段版本号，可带预发布后缀")
    date = datetime.date.fromisoformat(day)
    require(str(date) == day, "日期格式为 YYYY-MM-DD")
    entries = inventory(root)[platform]
    archive = root / "changes" / platform / version
    if archive.exists():
        require(not entries, "版本已归档，请使用新版本")
        return
    if platform == "web":
        require(entries, "没有网页条目")
        web(root, date, entries)
    else:
        markdown(root, platform, version, date, entries)
    for path in entries:
        archive.mkdir(exist_ok=True)
        path.rename(archive / path.name)
    require(not inventory(root)[platform], "仍有待发布条目")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    commands = cli.add_subparsers(dest="command", required=True)
    commands.add_parser("check")
    for action in ("preview", "released", "prepare"):
        command = commands.add_parser(action)
        command.add_argument("platform", choices=PLATFORMS)
        if action == "prepare":
            command.add_argument("version")
            command.add_argument("day")
    args = cli.parse_args()
    if args.command == "prepare":
        prepare(ROOT, args.platform, args.version, args.day)
        return
    pending = inventory(ROOT)
    if args.command == "check":
        print("待汇总条目", {key: len(value) for key, value in pending.items()})
    elif args.command == "released":
        require(not pending[args.platform], "请在打标签前先准备更新日志并合入归档补丁")
    else:
        for item in pending[args.platform].values():
            print("- " + (item if isinstance(item, str) else item["title"][0] + "。 " + item["body"][0]))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(str(error))
