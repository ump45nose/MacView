#!/usr/bin/env python3
"""核对 Core 文案与 Localizable.xcstrings 全量英文翻译完整度。

1. Core 的界面文案用 String(localized:bundle: .main) 或 String.LocalizationValue 参数，
   运行时由 App 的字符串目录翻译。编译器加 -emit-localized-strings 会为每个源文件写一份
   .stringsdata（JSON，含源文件路径与键）；本脚本核对 Packages/MacViewKit/Sources 下
   仍存在的源文件中的每个键都在目录里有英文翻译。
2. 静态全量核对 App/Resources/Localizable.xcstrings 中所有键都有非空且不含未翻译中文的
   英文翻译（刻意留空或保留中文原文的键经白名单放行）。

用法：check-core-strings.py <stringsdata 目录> <Localizable.xcstrings>
"""
import json
import pathlib
import re
import sys

CJK_RE = re.compile(r"[\u4e00-\u9fff]")

# 刻意留空或无需英文翻译的键白名单。
INTENTIONALLY_EMPTY_KEYS: set[str] = set()

# 英文翻译允许保留中文字符的键白名单（例如语言名称）。
ALLOW_CJK_IN_EN_KEYS: set[str] = set()


def iter_english_values(unit: dict) -> list[str]:
    """提取英文翻译条目中的所有 stringUnit.value（含复数/设备 variations）。"""
    values: list[str] = []
    if not isinstance(unit, dict):
        return values
    su = unit.get("stringUnit")
    if isinstance(su, dict) and isinstance(su.get("value"), str):
        values.append(su["value"])
    variations = unit.get("variations")
    if isinstance(variations, dict):
        for group in variations.values():
            if isinstance(group, dict):
                for sub in group.values():
                    values.extend(iter_english_values(sub))
    return values


def check_catalog(catalog: dict) -> tuple[list[str], list[str]]:
    missing: list[str] = []
    cjk_leaks: list[str] = []
    for key, entry in sorted(catalog.items()):
        if key in INTENTIONALLY_EMPTY_KEYS:
            continue
        if entry.get("shouldTranslate") is False:
            continue
        en_unit = entry.get("localizations", {}).get("en", {})
        values = iter_english_values(en_unit)
        if not values or all(not v.strip() for v in values):
            missing.append(key)
            continue
        if key not in ALLOW_CJK_IN_EN_KEYS:
            for val in values:
                if CJK_RE.search(val):
                    cjk_leaks.append(f"{key} -> {val}")
                    break
    return missing, cjk_leaks


def main() -> int:
    data_dir, catalog_path = map(pathlib.Path, sys.argv[1:3])
    sources = pathlib.Path(__file__).resolve().parent.parent / "Packages/MacViewKit/Sources"
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))["strings"]
    missing_core = []
    seen_files = 0
    for path in sorted(data_dir.glob("*.stringsdata")):
        data = json.loads(path.read_text(encoding="utf-8"))
        source = pathlib.Path(data["source"])
        # 只核对 Core 源码；删掉或改名的源文件留下的旧记录跳过
        if sources not in source.parents or not source.exists():
            continue
        seen_files += 1
        for entry in data["tables"].get("Localizable", []):
            key = entry["key"]
            if key in INTENTIONALLY_EMPTY_KEYS:
                continue
            unit = catalog.get(key, {}).get("localizations", {}).get("en", {})
            values = iter_english_values(unit)
            if not values or all(not v.strip() for v in values):
                line = entry["location"]["startingLine"]
                missing_core.append(f"{source.relative_to(sources)}:{line}: {key}")
    if seen_files == 0:
        print(f"{data_dir} 里没有 Core 源文件的 .stringsdata", file=sys.stderr)
        return 1

    missing_catalog, cjk_leaks = check_catalog(catalog)
    failed = False
    if missing_core:
        print("Localizable.xcstrings 缺少以下 Core 文案的英文翻译：", file=sys.stderr)
        print("\n".join(sorted(set(missing_core))), file=sys.stderr)
        failed = True
    if missing_catalog:
        print("Localizable.xcstrings 以下键缺少英文翻译：", file=sys.stderr)
        print("\n".join(missing_catalog), file=sys.stderr)
        failed = True
    if cjk_leaks:
        print("Localizable.xcstrings 以下键的英文翻译残留中文字符：", file=sys.stderr)
        print("\n".join(cjk_leaks), file=sys.stderr)
        failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
