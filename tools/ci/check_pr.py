"""检查合并请求的简体中文标题和六项说明。"""

import json
import re
import subprocess
import sys
from pathlib import Path

HEADINGS = [
    "1. 修改范围", "2. 为什么修改", "3. 修改内容与效果",
    "4. 测试与验证", "5. 风险与兼容性", "6. 其他说明",
]
HAN = re.compile(r"[\u3400-\u9fff]")
PLACEHOLDER = re.compile(r"待填写|待补充|请填写|此处填写|\b(?:TODO|TBD|FIXME)\b", re.I)


def visible(text):
    """示例代码、注释、图片和地址不能代替说明。"""
    text = re.sub(r"<!--.*?(?:-->|\Z)", "", text, flags=re.S)
    text = re.sub(r"^ {0,3}(```|~~~).*?^ {0,3}\1[ \t]*$", "", text, flags=re.M | re.S)
    text = re.sub(r"`[^`\n]*`|!\[[^\]\n]*\]\([^)]*\)|https?://\S+", "", text)
    return re.sub(r"<[^<>\n]+>", "", text)


def language_errors(label, text, *, allow_none=False):
    errors = []
    chars = HAN.findall(text)
    # 允许技术名称和简短的命令，但不能只在一段英文前加一个中文标签。
    words = re.findall(r"[A-Za-z]+", text)
    if not chars or len(words) > max(4, len(chars)):
        errors.append(f"{label}请用简体中文说明。")
    if not allow_none and "".join(chars) in {"无", "暂无", "略", "同上"}:
        errors.append(f"{label}请说明具体情况。")
    if PLACEHOLDER.search(text):
        errors.append(f"{label}仍含占位符，请填写实际内容。")
    return errors


def check(title, body):
    title = visible(title)
    body = visible(body.replace("\r\n", "\n"))
    errors = language_errors("标题", re.sub(r"【[^】\n]*】", "", title))
    parts = re.split(r"^##[ \t]+([^\n]*)$", body, flags=re.M)
    if [name.strip() for name in parts[1::2]] != HEADINGS:
        return errors + ["请按模板保留六个二级标题及其顺序，依次为" + "、".join(HEADINGS) + "。"]

    if parts[0].strip():
        errors.append("请把正文写在六个栏目内。")
    for name, section in zip(HEADINGS, parts[2::2]):
        if name == HEADINGS[2]:
            items = re.split(r"^[ \t]*-[ \t]*\*\*(改动|实际效果|预期效果)\*\*", section, flags=re.M)
            if items[0].strip() or items[1::2] not in (["改动", "实际效果"], ["改动", "预期效果"]):
                errors.append("第三项请按模板分行填写“改动”和“实际效果”或“预期效果”。")
                continue
            for label, value in zip(items[1::2], items[2::2]):
                errors.extend(language_errors(label, value))
        else:
            errors.extend(language_errors(name, section, allow_none=name == HEADINGS[-1]))

    # 只比较汉字，忽略标点和简体中文也使用的多义字。
    chars = "".join(HAN.findall(title + body))
    try:
        simplified = subprocess.check_output(
            ["uconv", "-x", "Hant-Hans"], input=chars, encoding="utf-8"
        )
    except FileNotFoundError:
        sys.exit("缺少 ICU 的 uconv 命令，请安装 ICU 工具后再试。")
    changed = {a for a, b in zip(chars, simplified) if a != b} - set("著乾藉徵於")
    if changed:
        errors.append("请检查繁体字并改用简体中文，涉及的字有" + "、".join(sorted(changed)[:10]) + "。")
    return errors


def main():
    if len(sys.argv) != 3:
        sys.exit("用法为 python3 tools/ci/check_pr.py '标题' 正文.md 或传入 --json 和请求文件路径。")
    arg, path = sys.argv[1:]
    content = Path(path).read_text(encoding="utf-8")
    if arg == "--json":
        pr = json.loads(content)
        errors = check(pr["title"], pr["body"] or "")
    else:
        errors = check(arg, content)
    if errors:
        sys.exit("\n".join(errors))
    print("标题和六项说明的格式检查通过。")


if __name__ == "__main__":
    main()
