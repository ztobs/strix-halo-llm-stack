#!/usr/bin/env python3
"""Rebuild llama-server models-preset.ini from the llama.cpp entries in
~/AI/llama-swap/models.d/*.yaml.

models.d is the source of truth for the llama-swap stack. The preset is kept
as a derived mirror so that (a) `llm_params`-style tooling and (b) a rollback
to the old llama-server router both keep working.

Only llama.cpp entries are mirrored. Gufo entries are skipped. The [*] global
section of the existing preset is preserved verbatim.

Unknown/free-form flags (--extra) that do not map to a preset key stay in the
YAML only; they are reported so nothing changes silently.
"""
import configparser
import glob
import os
import re
import shlex
import shutil
import sys
import time

MDIR = os.path.expanduser("~/AI/llama-swap/models.d")
PRESET = os.path.expanduser("~/AI/llama-swap/models-preset.ini")

# flag -> ini key
FLAGMAP = {
    "--model": "model",
    "--ctx-size": "ctx-size",
    "--n-gpu-layers": "n-gpu-layers", "--ngl": "n-gpu-layers",
    "--parallel": "parallel",
    "--batch-size": "batch-size",
    "--ubatch-size": "ubatch-size",
    "--cache-type-k": "cache-type-k",
    "--cache-type-v": "cache-type-v",
    "--threads": "threads", "-t": "threads",
    "--cache-reuse": "cache-reuse",
    "--cache-ram": "cache-ram", "-cram": "cache-ram",
    "--lazy-mode": "lazy-mode", "-lzm": "lazy-mode",
    "--flash-attn": "flash-attn", "-fa": "flash-attn",
    "--temperature": "temperature",
    "--top-k": "top-k",
    "--top-p": "top-p",
    "--min-p": "min-p",
    "--presence-penalty": "presence-penalty",
    "--repeat-penalty": "repeat-penalty",
    "--reasoning": "reasoning", "-rea": "reasoning",
    "--reasoning-effort": "reasoning-effort",
    "--reasoning-budget": "reasoning-budget",
    "--chat-template-kwargs": "chat-template-kwargs",
    "--spec-type": "spec-type",
    "--spec-draft-n-max": "spec-draft-n-max",
    "--spec-draft-n-min": "spec-draft-n-min",
    "--draft-p-min": "draft-p-min", "--spec-draft-p-min": "draft-p-min",
    "--draft-p-split": "draft-p-split", "--spec-draft-p-split": "draft-p-split",
    "--spec-draft-sampling": "spec-draft-sampling",
    "--spec-draft-n-ubatch": "spec-draft-n-ubatch",
    "--model-draft": "model-draft", "-md": "model-draft",
    "--spec-draft-model": "model-draft",
    "--mmproj": "mmproj",
    "--alias": "alias",
}
INI_EXCLUDE = {"alias"}
BOOLFLAGS = {"--jinja", "--no-jinja", "--media-allow-private-urls",
             "--no-media-allow-private-urls"}
SKIP_PAIRS = {"--host", "--port", "--load-mode", "--chat-template",
              "--chat-template-file", "--log-file"}
SKIP_SINGLE = set()

DEFAULT_GLOBALS = {
    "sleep-idle-seconds": "900",
    "threads": "4",
    "batch-size": "512",
    "ubatch-size": "512",
    "cache-type-k": "q8_0",
    "cache-type-v": "q8_0",
    "cache-reuse": "256",
    "spec-type": "ngram-simple",
    "spec-draft-n-min": "2",
}


def cmd_tokens(path):
    text = open(path, encoding="utf-8", errors="replace").read()
    if "${gufo}" in text or "gufo serve" in text:
        return None
    lines = text.splitlines()
    start = None
    for i, line in enumerate(lines):
        if re.match(r"^\s*cmd:\s*\|\s*$", line):
            start = i + 1
            break
    if start is None:
        return None
    indent = 0
    for line in lines[start:]:
        if line.strip():
            indent = len(line) - len(line.lstrip())
            break
    raw = []
    for line in lines[start:]:
        if not line.strip():
            continue
        ind = len(line) - len(line.lstrip())
        if ind < indent:
            break
        raw.append(line.strip())
    tokens = []
    for chunk in raw:
        try:
            tokens.extend(shlex.split(chunk))
        except ValueError:
            tokens.extend(chunk.split())
    return tokens


def parse_entry(path):
    tokens = cmd_tokens(path)
    if not tokens:
        return None
    vals = {}
    unknown = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if tok in BOOLFLAGS:
            i += 1
            continue
        if tok in SKIP_PAIRS:
            i += 2
            continue
        key = FLAGMAP.get(tok)
        if key:
            if i + 1 < len(tokens):
                vals[key] = tokens[i + 1]
                i += 2
                continue
        if tok.startswith("-") and tok not in ("-", "--"):
            unknown.append(tok)
        i += 1
    return vals, unknown


def stem_of(model_path):
    base = os.path.basename(model_path)
    if base.lower().endswith(".gguf"):
        base = base[:-5]
    base = re.sub(r"-0000\d-of-\d+$", "", base)
    return base


def load_existing():
    c = configparser.ConfigParser()
    c.optionxform = str
    if os.path.exists(PRESET):
        c.read(PRESET)
    globals_ = dict(c["*"]) if c.has_section("*") else dict(DEFAULT_GLOBALS)
    by_path = {}
    for sec in c.sections():
        if sec == "*":
            continue
        model = c[sec].get("model", "").strip()
        if model:
            by_path.setdefault(model, []).append(sec)
    return globals_, by_path


def main():
    globals_, by_path = load_existing()
    entries = []
    unknown_report = []
    for path in sorted(glob.glob(os.path.join(MDIR, "*.yaml"))):
        parsed = parse_entry(path)
        if not parsed:
            continue
        vals, unknown = parsed
        if not vals.get("model"):
            continue
        entries.append((os.path.basename(path)[:-5], vals))
        if unknown:
            unknown_report.append((os.path.basename(path), sorted(set(unknown))))

    out = configparser.ConfigParser()
    out.optionxform = str
    out["*"] = globals_
    used = set()
    for entry_id, vals in entries:
        model = vals["model"]
        preferred = vals.get("alias") or stem_of(model)
        cands = by_path.get(model, [])
        if preferred in cands:
            sec = preferred
        elif any(s.split("__")[0] == preferred for s in cands):
            sec = preferred
        elif cands:
            sec = sorted(cands, key=lambda s: ("__" in s, len(s)))[0]
        else:
            sec = preferred
        if sec in used or sec == "*":
            sec = f"{sec}__{entry_id}"
        used.add(sec)
        keys = ["model"] + [k for k in vals if k != "model" and k not in INI_EXCLUDE]
        out[sec] = {k: vals[k] for k in keys}

    text = []
    for sec in out.sections():
        text.append(f"[{sec}]")
        for k, v in out[sec].items():
            text.append(f"{k} = {v}")
        text.append("")
    new_text = "\n".join(text).rstrip() + "\n"

    old_text = open(PRESET, encoding="utf-8").read() if os.path.exists(PRESET) else ""
    if new_text == old_text:
        print(f"preset already in sync ({len(entries)} llama.cpp entries)")
        return 0

    if os.path.exists(PRESET):
        shutil.copy2(PRESET, f"{PRESET}.bak.swap-mirror")
    tmp = PRESET + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(new_text)
    os.replace(tmp, PRESET)

    print(f"preset rebuilt from models.d: {len(entries)} llama.cpp entries")
    for entry_id, flags in unknown_report:
        print(f"  note: {entry_id}: YAML-only flags {', '.join(flags)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
