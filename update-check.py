#!/usr/bin/env python3
"""Check installed vs latest versions of llama-swap, llama.cpp (Lemonade) and
Gufo, aggregate every pending release's notes, and count pending updates."""
import json
import os
import re
import shutil
import subprocess
import sys
import textwrap
import urllib.request

HOME = os.path.expanduser("~")
LSWAP_BIN = f"{HOME}/AI/llama-swap/bin/llama-swap"
LLAMA_DIR = f"{HOME}/AI/llama-swap/engines/llamacpp"
LLAMA_BIN = f"{LLAMA_DIR}/bin/llama-server"
LLAMA_STATE = f"{LLAMA_DIR}/.installed-release"
LLAMA_INSTALLER = f"{HOME}/AI/llama-swap/install-llama-server.sh"
GUFO_REF = "ghcr.io/gufo-org/toolboxes/gufo-runtime:latest"
GUFO_REPO = "gufo-org/toolboxes/gufo-runtime"
BOILERPLATE = {
    "every archive passed the release checks.",
    "each archive bundles its rocm runtime, so nothing else needs to be installed.",
    "if your gpu's gfx target isn't listed here, these builds don't support it.",
}

BOLD = "\033[1m"; CYAN = "\033[0;36m"; YEL = "\033[1;33m"
GRN = "\033[0;32m"; RED = "\033[0;31m"; DIM = "\033[2m"; OFF = "\033[0m"
if not sys.stdout.isatty():
    BOLD = CYAN = YEL = GRN = RED = DIM = OFF = ""


def run(cmd, timeout=20, env=None):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env)
        return (p.stdout or "") + (p.stderr or "")
    except Exception:
        return ""


def api(url):
    req = urllib.request.Request(url, headers={"User-Agent": "llm-server-update-check"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def ghcr_headers():
    req = urllib.request.Request(
        f"https://ghcr.io/token?scope=repository:{GUFO_REPO}:pull",
        headers={"User-Agent": "llm-server-update-check"})
    with urllib.request.urlopen(req, timeout=20) as r:
        tok = json.load(r).get("token", "")
    return {"Authorization": f"Bearer {tok}",
            "Accept": ("application/vnd.oci.image.index.v1+json, "
                       "application/vnd.docker.distribution.manifest.list.v2+json, "
                       "application/vnd.oci.image.manifest.v1+json")}


def ghcr_digest(tag, headers):
    req = urllib.request.Request(
        f"https://ghcr.io/v2/{GUFO_REPO}/manifests/{tag}", headers=headers, method="HEAD")
    with urllib.request.urlopen(req, timeout=20) as r:
        return r.headers.get("Docker-Content-Digest", "")


def ghcr_tags(headers):
    req = urllib.request.Request(
        f"https://ghcr.io/v2/{GUFO_REPO}/tags/list?n=1000",
        headers={"Authorization": headers["Authorization"],
                 "User-Agent": "llm-server-update-check"})
    with urllib.request.urlopen(req, timeout=25) as r:
        return json.load(r).get("tags", [])


def semver_max(tags):
    best = None
    for t in tags:
        m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", t)
        if m:
            key = tuple(int(x) for x in m.groups())
            if best is None or key > best[0]:
                best = (key, t)
    return best[1] if best else ""


# tag parsers
def key_v(tag):
    m = re.fullmatch(r"v(\d+)", tag or "")
    return (int(m.group(1)),) if m else None


def key_b(tag):
    m = re.fullmatch(r"b(\d+)", tag or "")
    return (int(m.group(1)),) if m else None


def key_sem(tag):
    m = re.fullmatch(r"v?(\d+)\.(\d+)\.(\d+)", tag or "")
    return tuple(int(x) for x in m.groups()) if m else None


def pending_releases(repo, installed_key, keyfn, max_pages=8):
    """All non-draft releases newer than installed_key, newest first."""
    out = []
    page = 1
    while page <= max_pages:
        data = api(f"https://api.github.com/repos/{repo}/releases?per_page=100&page={page}")
        if not data:
            break
        stop = False
        for rel in data:
            if rel.get("draft"):
                continue
            k = keyfn(rel.get("tag_name"))
            if k is None:
                continue
            if installed_key is not None and k <= installed_key:
                stop = True
                break
            out.append(rel)
        if stop or len(data) < 100:
            break
        page += 1
    out.sort(key=lambda r: keyfn(r.get("tag_name")) or (0,) * 4, reverse=True)
    return out


def logical_lines(body):
    """Clean markdown into logical, unwrapped lines (no per-release blocks)."""
    body = re.sub(r"<!--.*?-->", "", body or "", flags=re.S)
    out = []
    in_details = False
    for raw in body.splitlines():
        line = raw.strip()
        low = line.lower()
        if low.startswith("<details"):
            in_details = True
            continue
        if low.startswith("</details"):
            in_details = False
            continue
        if in_details:
            continue
        if not line:
            continue
        if line.startswith("|") or re.fullmatch(r"[-_*]{3,}", line):
            continue
        line = re.sub(r"<[^>]+>", "", line)
        line = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", line)
        line = re.sub(r"^#+\s*", "", line)
        line = re.sub(r"^[-*]\s+", "• ", line)
        line = line.replace("**", "").replace("`", "")
        line = re.sub(r"\s+", " ", line).strip()
        core = line[2:].strip().lower() if line.startswith("• ") else line.lower()
        if not core or core in BOILERPLATE:
            continue
        out.append(line)
    return out


def wrap_lines(lines, width, max_lines=None):
    out = []
    for line in lines:
        for w in textwrap.wrap(line, width=width):
            out.append(w)
            if max_lines and len(out) >= max_lines:
                return out
    return out


# lines that identify a build rather than describe a change
META_RE = re.compile(
    r"^(build number|build date|rocm version|llama\.cpp commit|commit|revision|source)\b",
    re.I)


def aggregate_notes(releases, width, max_total=18):
    """One aggregated changelog across every pending release.
    Build identity lines are not repeated per build: if there are real change
    notes they are merged/deduped; otherwise the newest build's metadata is
    shown once (the previous single-release style)."""
    changes, meta = [], []
    seen = set()
    for idx, rel in enumerate(releases):
        for line in logical_lines(rel.get("body", "")):
            core = line[2:].strip() if line.startswith("• ") else line
            if META_RE.match(core):
                if idx == 0:
                    meta.append(line)
                continue
            key = core.lower()
            if key in seen:
                continue
            seen.add(key)
            changes.append(line)
    chosen = changes if changes else meta
    if not chosen and releases:
        chosen = logical_lines(releases[0].get("body", ""))
    wrapped = wrap_lines(chosen, width)
    if len(wrapped) > max_total:
        return wrapped[:max_total] + ["… (more in the release notes)"]
    return wrapped


def excerpt(body, width, max_lines=8):
    return wrap_lines(logical_lines(body), width, max_lines)


def show(title, installed, latest, status, notes, url, width):
    color = GRN if status == "up to date" else (YEL if "UPDATE" in status.upper() else RED)
    print(f"{BOLD}{CYAN}{title}{OFF}")
    print(f"  installed : {installed}")
    print(f"  latest    : {latest}")
    print(f"  status    : {color}{status}{OFF}")
    if notes:
        print(f"  {BOLD}what's new{OFF}:")
        for line in notes:
            print("    " + line if line else "")
    if url:
        print(f"  {DIM}{url}{OFF}")
    print()


def check_llama_swap(width):
    installed_raw = ""
    try:
        installed_raw = run([LSWAP_BIN, "-version"], timeout=10)
    except Exception:
        pass
    m = re.search(r"version:\s*(v\d+)\s*\(([0-9a-f]+)\),\s*built at (\S+)", installed_raw)
    cur_tag = m.group(1) if m else ""
    installed = f"{cur_tag or 'unknown'}  (built {m.group(3)[:10]})" if m else (installed_raw.splitlines() or ["unknown"])[0]
    latest = "unknown"; status = "could not check"; notes = []; url = ""; count = 0
    try:
        rel = api("https://api.github.com/repos/mostlygeek/llama-swap/releases/latest")
        latest = f"{rel.get('tag_name','?')}  (published {(rel.get('published_at') or '')[:10]})"
        url = rel.get("html_url", "")
        if cur_tag and rel.get("tag_name") == cur_tag:
            status = "up to date"
        else:
            pending = pending_releases("mostlygeek/llama-swap", key_v(cur_tag) if cur_tag else None, key_v)
            count = len(pending)
            if count:
                status = f"UPDATE AVAILABLE ({count} release{'s' if count != 1 else ''})"
                notes = aggregate_notes(pending, width)
            else:
                status = "UPDATE AVAILABLE"
                notes = excerpt(rel.get("body", ""), width, 8)
    except Exception as e:
        latest = f"unknown ({e})"
    show("llama-swap", installed, latest, status, notes, url, width)
    return count


def check_llamacpp(width):
    tag = ""
    if os.path.exists(LLAMA_STATE):
        tag = open(LLAMA_STATE).read().strip()
    if not tag and os.path.exists(LLAMA_INSTALLER):
        m = re.search(r'^RELEASE_TAG="([^"]+)"', open(LLAMA_INSTALLER).read(), re.M)
        tag = m.group(1) if m else ""
    env = dict(os.environ)
    env.update({"LD_LIBRARY_PATH": f"{LLAMA_DIR}/bin",
                "HSA_OVERRIDE_GFX_VERSION": "11.5.1",
                "ROCBLAS_USE_HIPBLASLT": "1"})
    ver = ""
    for line in run([LLAMA_BIN, "--version"], timeout=15, env=env).splitlines():
        if "version:" in line:
            ver = line.strip()
            break
    installed = f"{tag or 'unknown'}  ({ver or 'version unknown'})"
    latest = "unknown"; status = "could not check"; notes = []; url = ""; count = 0
    try:
        rel = api("https://api.github.com/repos/lemonade-sdk/llamacpp-rocm/releases/latest")
        latest = f"{rel.get('tag_name','?')}  (published {(rel.get('published_at') or '')[:10]})"
        url = rel.get("html_url", "")
        if tag and rel.get("tag_name") == tag:
            status = "up to date"
        else:
            pending = pending_releases("lemonade-sdk/llamacpp-rocm", key_b(tag) if tag else None, key_b)
            count = len(pending)
            if count:
                status = f"UPDATE AVAILABLE ({count} release{'s' if count != 1 else ''})"
                notes = aggregate_notes(pending, width, max_total=10)
            else:
                status = "UPDATE AVAILABLE"
                notes = excerpt(rel.get("body", ""), width, 8)
    except Exception as e:
        latest = f"unknown ({e})"
    show("llama.cpp (Lemonade ROCm)", installed, latest, status, notes, url, width)
    return count


def check_gufo(width):
    local_dig = local_ver = ""
    try:
        local_dig = run(["podman", "image", "inspect", GUFO_REF, "--format", "{{.Digest}}"], timeout=15).strip()
        local_ver = run(["podman", "image", "inspect", GUFO_REF, "--format",
                         '{{index .Labels "org.opencontainers.image.version"}}'], timeout=15).strip()
    except Exception:
        pass
    installed = f"{local_ver or 'unknown'}  ({local_dig[:19]}…)" if local_dig else (local_ver or "not installed")
    latest = "unknown"; status = "could not check"; notes = []; url = ""; count = 0
    try:
        h = ghcr_headers()
        remote_dig = ghcr_digest("latest", h)
        tags = ghcr_tags(h)
        top = semver_max(tags)
        top_dig = ""
        if top:
            try:
                top_dig = ghcr_digest(top, h)
            except Exception:
                top_dig = ""
        remote_ver = top if (top and top_dig == remote_dig) else "latest"
        latest = f"{remote_ver}  ({remote_dig[:19]}…)" if remote_dig else "unknown"
        if local_dig and remote_dig:
            if local_dig == remote_dig:
                status = "up to date"
            else:
                inst_key = key_sem(local_ver)
                target_key = key_sem(remote_ver)
                try:
                    pending = pending_releases("gufo-org/gufo", inst_key, key_sem)
                    if target_key:
                        pending = [r for r in pending if (key_sem(r.get("tag_name")) or (0,) * 3) <= target_key]
                except Exception:
                    pending = []
                count = len(pending)
                if count:
                    status = f"UPDATE AVAILABLE ({count} release{'s' if count != 1 else ''})"
                    notes = aggregate_notes(pending, width, max_total=18)
                else:
                    count = 1
                    status = "UPDATE AVAILABLE (image rebuild)"
                    notes = [f"same version ({local_ver or '?'}), new image digest; no newer release notes"]
                try:
                    rel = api("https://api.github.com/repos/gufo-org/gufo/releases/latest")
                    url = rel.get("html_url", "")
                except Exception:
                    pass
    except Exception as e:
        latest = f"unknown ({e})"
    show("Gufo", installed, latest, status, notes, url, width)
    return count


def main():
    cols = shutil.get_terminal_size((100, 20)).columns
    width = max(60, min(96, cols - 4))
    print(f"{BOLD}Update check — installed vs latest{OFF}")
    print("─" * min(width + 2, cols) + "\n")
    counts = {}
    for name, fn in (("llama-swap", check_llama_swap),
                     ("llama.cpp", check_llamacpp),
                     ("Gufo", check_gufo)):
        try:
            counts[name] = fn(width)
        except Exception as e:
            print(f"{RED}{name}: check failed: {e}{OFF}\n")
            counts[name] = 0
    total = sum(counts.values())
    if total:
        parts = ", ".join(f"{n} {c}" for n, c in counts.items())
        print(f"{YEL}Summary:{OFF} {total} pending update{'s' if total != 1 else ''} ({parts})")
    else:
        print(f"{GRN}Summary:{OFF} all three are up to date (or no compatible update found)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
