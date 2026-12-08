#!/bin/bash
# Interactive llama-swap model config (Gufo + llama.cpp). Menu-driven.
set -u
BASE="$HOME/AI/llama-swap"; MDIR="$BASE/models.d"; DDIR="$BASE/models.d.disabled"
BACKEND="$BASE/swap_config.sh"; LSWAP="$BASE/bin/llama-swap"
EXTMGR="$BASE/gufo_extensions.sh"
CONFIG="$BASE/config.yaml"; HOSTMODELS="$HOME/.lmstudio/models"
AUDIO="$HOME/AI/llama-swap/models-audio"; GUFO_DATA="$HOME/gufo-data"
GUFO_IMAGE="ghcr.io/gufo-org/toolboxes/gufo-runtime:latest"
PRESET="$HOME/AI/llama-swap/models-preset.ini"
MIRROR="$BASE/gen_preset_from_yaml.py"
LEGACYGEN="$BASE/gen_llamacpp_from_preset.py"
C_R="\033[0;31m"; C_G="\033[0;32m"; C_Y="\033[1;33m"; C_B="\033[0;34m"; C_M="\033[0;35m"; C_C="\033[0;36m"; C_0="\033[0m"
hline(){ printf '%s\n' "──────────────────────────────────────────────────────────"; }
pause(){ if [ -t 0 ]; then read -r -p "Press Enter to continue..." _; fi; }
ask(){ local label="$1" def="${2:-}" ans; read -r -p "  $label${def:+ [$def]}: " ans; printf '%s' "${ans:-$def}"; }
ask_int(){ local label="$1" def="${2:-}" v; while :; do v=$(ask "$label" "$def"); if [[ "$v" =~ ^[0-9]+$ ]]; then printf '%s' "$v"; return; fi; echo "  (enter a whole number)" >&2; done; }
gf(){ grep -m1 -E "^ +$2( |$)" "$1" 2>/dev/null | sed -E "s/^ +$2 +//"; }
gfa(){ local v; v=$(gf "$1" --flash-attn); [ -z "$v" ] && v=$(grep -m1 -E '^ +-fa ' "$1" 2>/dev/null | sed -E 's/^ +-fa +//'); printf '%s' "$v"; }
preset_global(){ python3 - "$PRESET" "$1" "${2:-}" <<'PY'
import sys, configparser
p, k, d = sys.argv[1], sys.argv[2], sys.argv[3]
c = configparser.ConfigParser(); c.optionxform = str
try:
    c.read(p)
except Exception:
    print(d); sys.exit()
print(c["*"].get(k, d) if c.has_section("*") else d)
PY
}
podman_gufo(){ podman run --rm --network host --userns=keep-id:uid=1000,gid=1000 --group-add keep-groups \
  --device /dev/kfd --device /dev/dri --device /dev/accel/accel0 --ulimit memlock=-1 \
  --security-opt seccomp=unconfined --security-opt label=disable \
  -v "$HOSTMODELS:/models:ro" -v "$GUFO_DATA:/home/gufo/.local/share/gufo" \
  -v "$HOME/.cache/gufo-swap:/cache" "$GUFO_IMAGE" "$@"; }
gufo_model_list(){ podman_gufo gufo model list 2>/dev/null; }

dl_to(){ # URL DESTDIR [NAME] -> DL_PATH
  local url="$1" dir="$2" name="${3:-}" out
  mkdir -p "$dir" || { echo "  cannot create $dir"; return 1; }
  [ -n "$name" ] || name=$(basename "${url%%\?*}")
  [ -n "$name" ] || name=download.gguf
  out="$dir/$name"
  if [ -e "$out" ]; then
    local ans; read -r -p "  $out exists; overwrite? (y/N): " ans
    [ "$ans" = y ] || [ "$ans" = Y ] || { DL_PATH="$out"; return 0; }
  fi
  echo "  downloading $url"
  if ! curl -fL --retry 3 --progress-bar -o "$out.part" "$url"; then
    rm -f "$out.part"; echo "  download failed"; return 1
  fi
  mv "$out.part" "$out"; DL_PATH="$out"; echo "  saved ${out#$HOME/}"
}

sibling_mmproj(){ # MODEL -> path (prefers BF16)
  local model="$1" dir sib
  dir=$(dirname "$model")
  sib=$(find "$dir" -maxdepth 1 -type f -iname '*mmproj*bf16*.gguf' 2>/dev/null | sort | head -1)
  [ -n "$sib" ] || sib=$(find "$dir" -maxdepth 1 -type f -iname '*mmproj*.gguf' 2>/dev/null | sort | head -1)
  printf '%s' "$sib"
}

yaml_extra(){ # FILE -> free-form flags not otherwise modelled
  python3 - "$1" <<'PY'
import sys, shlex, re
text = open(sys.argv[1]).read()
lines = text.splitlines()
start = next((i+1 for i, l in enumerate(lines) if re.match(r"^\s*cmd:\s*\|\s*$", l)), None)
if start is None:
    print(""); sys.exit()
indent = len(lines[start]) - len(lines[start].lstrip())
raw = []
for l in lines[start:]:
    if not l.strip():
        continue
    if len(l) - len(l.lstrip()) < indent:
        break
    raw.append(l.strip())
toks = []
for c in raw:
    try: toks += shlex.split(c)
    except ValueError: toks += c.split()
known = {"--model","--ctx-size","--n-gpu-layers","--ngl","--parallel","--batch-size",
 "--ubatch-size","--cache-type-k","--cache-type-v","--threads","-t","--cache-reuse",
 "--cache-ram","-cram","--lazy-mode","-lzm","--flash-attn","-fa","--temperature","--top-k",
 "--top-p","--min-p","--presence-penalty","--repeat-penalty","--reasoning","-rea",
 "--reasoning-effort","--reasoning-budget","--chat-template-kwargs","--spec-type",
 "--spec-draft-n-max","--spec-draft-n-min","--draft-p-min","--spec-draft-p-min",
 "--draft-p-split","--spec-draft-p-split","--spec-draft-sampling","--spec-draft-n-ubatch",
 "--model-draft","-md","--spec-draft-model","--mmproj",
 "--speculative","--dflash-model","--mtp-model","--dspark-model","--context",
 "--sessions","--cache-disk","--served-model-name"}
bools = {"--jinja","--no-jinja","--media-allow-private-urls","--no-media-allow-private-urls"}
skips = {"--host","--port","--alias","--load-mode","--chat-template","--chat-template-file","--log-file"}
extra = []
i = 0
while i < len(toks):
    t = toks[i]
    if t in bools or t in skips:
        pass
    elif t in known:
        i += 1
    elif t.startswith("-"):
        extra.append(t)
        if i + 1 < len(toks) and not toks[i+1].startswith("-"):
            extra.append(toks[i+1])
            i += 1
    i += 1
print(" ".join(extra))
PY
}

suggest_spec(){ # engine model -> none|dflash2|mtp|dspark
  local engine="$1" model="$2"
  if [ "$engine" != gufo ]; then echo "$(preset_global spec-type ngram-simple)"; return; fi
  case "$model" in
    loom-fun/*) echo none;;
    *[Qq]wen4*) echo mtp;;
    *[Ii]nkling*) echo dflash2;;
    *[Ff]lash-[Nn]ext*) echo dflash2;;
    *[Qq]wen3.8-27[Bb]*|*[Qq]wen3-[27][7Bb]*|*[Qq]wen3.8-27*) echo dflash2;;
    *[Dd]eep[Ss]eek*) echo dspark;;
    *) echo none;;
  esac
}
suggest_draft(){
  local model="$1" d=""
  case "$model" in
    *[Qq]wen3.8-27[Bb]*|*[Qq]wen3.8-27*) d="$HOSTMODELS/draft/Qwen3.8-27B-DFlash2-Q4_K_M.gguf";;
    *[Ff]lash-[Nn]ext*) d="$HOSTMODELS/draft/Qwen3.8-Flash-Next-DFlash2-Q4_K_M.gguf";;
    *[Ii]nkling*) d="$HOSTMODELS/draft/Inkling-2-Mini-DFlash2-Q4_K_M.gguf";;
  esac
  if [ -n "$d" ] && [ -f "$d" ]; then echo "$d"; else echo ""; fi
}

scan_models(){
  MODEL_PATH=(); MODEL_LABEL=(); MODEL_GB=()
  local dirs=("$HOSTMODELS")
  if [ "${SCAN_ONLY_HOST:-0}" != 1 ] && [ -d "$AUDIO" ]; then dirs+=("$AUDIO"); fi
  local f base total gb
  while IFS= read -r f; do
    base=$(basename "$f" .gguf | sed -E 's/-0000[0-9]-of-[0-9]+$//')
    total=$(find "$(dirname "$f")" -maxdepth 1 -type f -name "${base}*.gguf" -printf '%s\n' 2>/dev/null | awk '{s+=$1} END{printf "%d", s+0}')
    gb=$(awk -v b="${total:-0}" 'BEGIN{printf "%.1f", b/1073741824}')
    MODEL_PATH+=("$f"); MODEL_LABEL+=("${f#$HOME/}"); MODEL_GB+=("$gb")
  done < <(find -L "${dirs[@]}" -type f -name '*.gguf' \
      ! -path '*/.cache/*' ! -path '*/toolbox-models/*' ! -path '*/draft/*' \
      ! -name '*mmproj*' ! -name '*.part*' \
      ! -name '*-0000[2-9]-of-*' ! -name '*-000[1-9][0-9]-of-*' 2>/dev/null | sort)
}
show_models(){
  local i mark
  for i in "${!MODEL_PATH[@]}"; do
    mark=" "; if grep -rqF "${MODEL_PATH[$i]}" "$MDIR" 2>/dev/null; then mark="*"; fi
    printf '  [%2d]%s %5sG  %s\n' "$((i+1))" "$mark" "${MODEL_GB[$i]}" "${MODEL_LABEL[$i]}"
  done
}
pick_model(){
  scan_models
  if [ ${#MODEL_PATH[@]} -eq 0 ]; then echo "  no GGUF models found"; return 1; fi
  show_models
  local n
  while :; do
    read -r -p "  Select model number (0=cancel): " n
    [ "$n" = "0" ] && return 1
    if [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] && [ "$n" -le ${#MODEL_PATH[@]} ]; then
      PICK="${MODEL_PATH[$((n-1))]}"; return 0
    fi
    echo "  invalid"
  done
}

pick_extra(){ # desc kind cur mode allow_builtin
  local desc="$1" kind="$2" cur="${3:-}" mode="${4:-llamacpp}" allow_builtin="${5:-0}"
  local -a arr=()
  if [ "$kind" = mmproj ]; then
    if [ "$mode" = gufo ]; then
      while IFS= read -r f; do arr+=("$f"); done < <(find -L "$HOSTMODELS" "$AUDIO" "$GUFO_DATA" -type f -iname '*mmproj*bf16*.gguf' 2>/dev/null | sort -u)
      echo "  (Gufo requires BF16 projectors; showing *BF16* only)"
    else
      while IFS= read -r f; do arr+=("$f"); done < <(find -L "$HOSTMODELS" "$AUDIO" "$GUFO_DATA" -type f -iname '*mmproj*.gguf' 2>/dev/null | sort -u)
    fi
  else
    while IFS= read -r f; do arr+=("$f"); done < <( { find -L "$HOSTMODELS/draft" -type f -name '*.gguf' 2>/dev/null; find -L "$HOSTMODELS" "$GUFO_DATA" -type f -name '*.gguf' \( -iname '*mtp*' -o -iname '*dflash*' -o -iname '*dspark*' -o -iname '*draft*' -o -iname '*eagle*' -o -iname '*lilicorr*' -o -iname '*dfly*' \) ! -name '*mmproj*' 2>/dev/null; } | sort -u )
  fi
  echo "  $desc:"
  local i; for i in "${!arr[@]}"; do printf '    [%2d] %s\n' "$((i+1))" "${arr[$i]#$HOME/}"; done
  [ -n "$cur" ] && echo "    [C] keep current: ${cur#$HOME/}"
  local zero="0=none"; [ "$allow_builtin" = 1 ] && zero="0=built-in (in weights)"
  read -r -p "  number / ${zero} / U=path / D=download URL${cur:+ / C=keep}: " n
  case "$n" in
    ""|C|c) PICK2="$cur"; return 0;;
    0) PICK2=""; return 0;;
    U|u) read -r -p "  path: " p
      if [ "$mode" = gufo ] && [ "$kind" = mmproj ] && ! basename "$p" 2>/dev/null | grep -qi 'bf16'; then
        read -r -p "  warning: not BF16; Gufo may reject. Use anyway? (y/N): " ok
        if [ "$ok" != y ] && [ "$ok" != Y ]; then PICK2=""; return 0; fi
      fi
      PICK2="$p"; return 0;;
    D|d) local u ddir; read -r -p "  URL: " u
      [ -n "$u" ] || { PICK2=""; return 0; }
      if [ "$kind" = mmproj ]; then ddir="$HOSTMODELS/mmproj"; else ddir="$HOSTMODELS/draft"; fi
      if ! dl_to "$u" "$ddir"; then PICK2=""; return 0; fi
      if [ "$mode" = gufo ] && [ "$kind" = mmproj ] && ! basename "$DL_PATH" | grep -qi 'bf16'; then
        echo "  warning: downloaded projector is not BF16; Gufo may reject it"
      fi
      PICK2="$DL_PATH"; return 0;;
    *) if [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] && [ "$n" -le ${#arr[@]} ]; then PICK2="${arr[$((n-1))]}"; return 0; fi; PICK2=""; return 0;;
  esac
}

ask_reasoning(){ # cur_reason cur_eff cur_budget cur_kwargs
  local cur="$1" ce="$2" cb="$3" ck="$4"
  echo "  Current: reasoning=${cur:-(default)} effort=${ce:-(default)} budget=${cb:-(default)}"
  echo "     [1] off   [2] default (auto)   [3] minimal  [4] low"
  echo "     [5] medium [6] high   [7] xhigh  [8] max   [9] manual"
  read -r -p "  choice (Enter=keep): " rc
  case "${rc:-K}" in
    K|k) R_REASON="$cur"; R_REFF="$ce"; R_REBUDGET="$cb"; R_CTKW="$ck";;
    1) R_REASON=off; R_REFF=""; R_REBUDGET=""; R_CTKW="";;
    2) R_REASON=auto; R_REFF=""; R_REBUDGET=""; R_CTKW="";;
    3) R_REASON=on; R_REFF=minimal; R_REBUDGET=""; R_CTKW="";;
    4) R_REASON=on; R_REFF=low; R_REBUDGET=""; R_CTKW="";;
    5) R_REASON=on; R_REFF=medium; R_REBUDGET=""; R_CTKW="";;
    6) R_REASON=on; R_REFF=high; R_REBUDGET=""; R_CTKW="";;
    7) R_REASON=on; R_REFF=xhigh; R_REBUDGET=""; R_CTKW="";;
    8) R_REASON=on; R_REFF=max; R_REBUDGET=""; R_CTKW="";;
    9) R_REASON=$(ask "reasoning (on/off/auto)" "$cur")
       R_REFF=$(ask "reasoning-effort (default/minimal/low/medium/high/xhigh/max)" "$ce")
       R_REBUDGET=$(ask "reasoning-budget (-1=unlimited, 0=off)" "$cb")
       R_CTKW=$(ask "chat-template-kwargs JSON" "$ck");;
    *) R_REASON="$cur"; R_REFF="$ce"; R_REBUDGET="$cb"; R_CTKW="$ck";;
  esac
}

configure_and_write(){ # engine id model force
  local engine="$1" id="$2" model="$3" force="${4:-0}"
  local ctx sessions spec draft mmproj ngl batch ubatch ctk ctv temp topk topp minp pres rep
  local threads creuse cram fa lzm snmax snmin dpm dps sam snub extra
  local -a args=(add "$id" --engine "$engine" --model "$model")
  if [ "$engine" = gufo ]; then
    echo "  --- Gufo settings ---"
    ctx=$(ask_int "Context tokens" "${D_CTX:-32768}")
    sessions=$(ask_int "Sessions" "${D_SESS:-1}")
    if [[ "$model" == loom-fun/* ]]; then
      echo "  Loom package: decoding/vision are defined by the package; spec=none, no mmproj."
      extra=$(ask "Extra flags (blank=none)" "${D_EXTRA:-}")
      args+=(--ctx "$ctx" --sessions "$sessions")
      [ -n "$extra" ] && args+=(--extra "$extra")
      [ -n "${D_SERVED:-}" ] && args+=(--served-name "$D_SERVED")
      [ "$force" = 1 ] && args+=(--force)
      "$BACKEND" "${args[@]}"
      return
    fi
    local cur_spec="${D_SPEC:-}"
    echo "  Speculative: [0] none [1] dflash2 [2] mtp [3] dspark   (current/suggested: ${cur_spec:-none})"
    read -r -p "  choice (Enter=keep/accept suggested): " sc
    if [ -z "$sc" ]; then if [ -n "$cur_spec" ]; then sc=K; else sc=0; fi; fi
    spec=none; draft=""
    case "$sc" in
      K|k) spec="$cur_spec"; draft="${D_DRAFT:-}";;
      1) spec=dflash2;; 2) spec=mtp;; 3) spec=dspark;; *) spec=none;;
    esac
    if [ "$spec" = mtp ]; then
      pick_extra "MTP head" draft "$draft" gufo 1; draft="$PICK2"
    elif [ "$spec" != none ]; then
      pick_extra "draft model (required)" draft "$draft" gufo 0; draft="$PICK2"
      if [ -z "$draft" ]; then echo "  no draft selected -> spec=none"; spec=none; fi
    fi
    pick_extra "vision projector (BF16 required)" mmproj "${D_MMPROJ:-}" gufo 0; mmproj="$PICK2"
    extra=$(ask "Extra flags (blank=none)" "${D_EXTRA:-}")
    args+=(--ctx "$ctx" --sessions "$sessions")
    [ -n "$draft" ] && args+=(--draft "$draft")
    [ -n "$mmproj" ] && args+=(--mmproj "$mmproj")
    [ -n "$extra" ] && args+=(--extra "$extra")
  else
    echo "  --- llama.cpp settings ---"
    ctx=$(ask_int "Context tokens" "${D_CTX:-32768}")
    sessions=$(ask_int "Parallel slots" "${D_SESS:-1}")
    ngl=$(ask_int "GPU layers (999=all)" "${D_NGL:-999}")
    batch=$(ask_int "Batch size" "${D_BATCH:-512}")
    ubatch=$(ask_int "Ubatch size" "${D_UBATCH:-512}")
    ctk=$(ask "Cache type K" "${D_CTK:-q8_0}")
    ctv=$(ask "Cache type V" "${D_CTV:-q8_0}")
    threads=$(ask_int "Threads" "${D_THREADS:-$(preset_global threads 4)}")
    creuse=$(ask_int "Cache reuse (0=off)" "${D_CACHE_REUSE:-$(preset_global cache-reuse 256)}")
    cram=$(ask "Cache RAM MiB (0=off, -1=unlimited)" "${D_CACHE_RAM:-$(preset_global cache-ram 16384)}")
    fa=$(ask "Flash attention (on/off/auto)" "${D_FA:-$(preset_global flash-attn on)}")
    lzm=$(ask "Lazy mode (auto/on/off, blank=default)" "${D_LZM:-$(preset_global lazy-mode '')}")
    temp=$(ask "Temperature" "${D_TEMP:-1.0}")
    topk=$(ask_int "Top-k" "${D_TOPK:-20}")
    topp=$(ask "Top-p" "${D_TOPP:-0.95}")
    minp=$(ask "Min-p" "${D_MINP:-0.0}")
    pres=$(ask "Presence penalty" "${D_PRES:-1.5}")
    rep=$(ask "Repeat penalty" "${D_REP:-1.0}")
    echo "  --- thinking / reasoning ---"
    ask_reasoning "${D_REASON:-}" "${D_REFF:-}" "${D_REBUDGET:-}" "${D_CTKW:-}"
    echo "  Speculative: [0] none [1] ngram-simple [2] ngram-map-k [3] ngram-map-k4v [4] ngram-mod [5] ngram-cache"
    echo "               [6] draft-mtp [7] draft-simple [8] draft-eagle3 [9] draft-dflash"
    echo "               [10] draft-dspark [11] draft-dflash2 [12] draft-lilicorr"
    echo "               current/suggested: ${D_SPEC:-$(preset_global spec-type ngram-simple)}"
    read -r -p "  choice (Enter=keep current): " sc
    case "${sc:-K}" in
      K|k|"") spec="${D_SPEC:-$(preset_global spec-type ngram-simple)}";;
      0) spec=none;;
      1) spec=ngram-simple;; 2) spec=ngram-map-k;; 3) spec=ngram-map-k4v;;
      4) spec=ngram-mod;; 5) spec=ngram-cache;;
      6) spec=draft-mtp;; 7) spec=draft-simple;; 8) spec=draft-eagle3;;
      9) spec=draft-dflash;; 10) spec=draft-dspark;; 11) spec=draft-dflash2;;
      12) spec=draft-lilicorr;; *) spec=none;;
    esac
    draft=""; snmax=""; snmin=""; dpm=""; dps=""; sam=""; snub=""
    if [ "$spec" != none ]; then
      if [[ "$spec" == draft-* ]]; then
        snmax=$(ask "Draft tokens max" "${D_SNMAX:-16}")
        snmin=$(ask "Draft tokens min" "${D_SNMIN:-2}")
        dpm=$(ask "draft-p-min (blank=default)" "${D_DPM:-}")
        dps=$(ask "draft-p-split (blank=default)" "${D_DPS:-}")
        sam=$(ask "Draft sampling (greedy/probabilistic, blank=default)" "${D_SAM:-}")
        snub=$(ask "Draft ubatch (blank=same)" "${D_SNUB:-}")
        if [ "$spec" = draft-mtp ]; then
          pick_extra "MTP head (0=embedded)" draft "${D_DRAFT:-}" llamacpp 1; draft="$PICK2"
        else
          pick_extra "draft model (required)" draft "${D_DRAFT:-}" llamacpp 0; draft="$PICK2"
          if [ -z "$draft" ]; then echo "  no draft selected -> spec=none"; spec=none; fi
        fi
      else
        snmin=$(ask "Draft tokens min" "${D_SNMIN:-$(preset_global spec-draft-n-min 2)}")
      fi
    fi
    pick_extra "vision projector (optional)" mmproj "${D_MMPROJ:-}" llamacpp 0; mmproj="$PICK2"
    extra=$(ask "Extra flags (blank=none)" "${D_EXTRA:-}")
    args+=(--ctx "$ctx" --sessions "$sessions" --ngl "$ngl" --batch "$batch" --ubatch "$ubatch"
           --ctk "$ctk" --ctv "$ctv" --threads "$threads" --cache-reuse "$creuse" --cache-ram "$cram"
           --flash-attn "$fa" --temp "$temp" --top-k "$topk" --top-p "$topp" --min-p "$minp"
           --presence "$pres" --repeat "$rep")
    [ -n "$lzm" ] && args+=(--lazy-mode "$lzm")
    [ -n "$R_REASON" ] && args+=(--reasoning "$R_REASON")
    [ -n "$R_REFF" ] && args+=(--reasoning-effort "$R_REFF")
    [ -n "$R_REBUDGET" ] && args+=(--reasoning-budget "$R_REBUDGET")
    [ -n "$R_CTKW" ] && args+=(--chat-template-kwargs "$R_CTKW")
    [ -n "$draft" ] && args+=(--draft "$draft")
    [ -n "$mmproj" ] && args+=(--mmproj "$mmproj")
    [ -n "$snmax" ] && args+=(--spec-n-max "$snmax")
    [ -n "$snmin" ] && args+=(--spec-n-min "$snmin")
    [ -n "$dpm" ] && args+=(--draft-p-min "$dpm")
    [ -n "$dps" ] && args+=(--draft-p-split "$dps")
    [ -n "$sam" ] && args+=(--spec-sampling "$sam")
    [ -n "$snub" ] && args+=(--spec-n-ubatch "$snub")
    [ -n "$extra" ] && args+=(--extra "$extra")
  fi
  [ "$spec" != none ] && args+=(--spec "$spec")
  [ -n "${D_SERVED:-}" ] && args+=(--served-name "$D_SERVED")
  [ "$force" = 1 ] && args+=(--force)
  "$BACKEND" "${args[@]}"
}

reset_defs(){
  D_CTX=; D_SESS=; D_MMPROJ=; D_EXTRA=; D_NGL=; D_BATCH=; D_UBATCH=; D_CTK=; D_CTV=
  D_TEMP=; D_TOPK=; D_TOPP=; D_MINP=; D_PRES=; D_REP=; D_REASON=; D_REFF=
  D_REBUDGET=; D_CTKW=; D_SPEC=; D_DRAFT=; D_SNMAX=; D_SNMIN=; D_DPM=; D_DPS=
  D_SAM=; D_SNUB=; D_THREADS=; D_CACHE_REUSE=; D_CACHE_RAM=; D_FA=; D_LZM=; D_SERVED=
  R_REASON=; R_REFF=; R_REBUDGET=; R_CTKW=
}

loom_fetch(){
  curl -s --max-time 25 "https://huggingface.co/api/models?author=loom-fun&limit=200" \
   | python3 -c "import sys,json
try:
 d=json.load(sys.stdin)
 for m in d: 
  i=m.get('id','')
  if i.endswith('-loom'): print(i)
except Exception: pass" | sort
}
loom_install(){ echo "  installing $1 (downloads into ~/gufo-data)"; podman_gufo gufo model install "$1"; }
loom_caps(){
  local repo="$1" md tmp
  md=$(curl -s --max-time 20 "https://huggingface.co/${repo}/raw/main/README.md" 2>/dev/null)
  if [ -z "$md" ]; then echo "  capabilities: (could not fetch the package card)"; return; fi
  tmp=$(mktemp); printf '%s' "$md" > "$tmp"
  python3 - "$tmp" <<'PYCAPS'
import sys
text=open(sys.argv[1]).read()
rows=[]
for line in text.splitlines():
    s=line.strip()
    if s.startswith('|'):
        cells=[c.strip() for c in s.strip('|').split('|')]
        if cells: rows.append(cells)
def is_status(st):
    t=st.strip()
    if '✅' in t or '—' in t: return True
    return t.lower() in ('yes','no','n/a','none','not applicable','not supported','supported','partial')
def find(labels):
    for lab in labels:
        for cells in rows:
            if not cells: continue
            first=cells[0].lower().strip('` ')
            if first != lab: continue
            st=cells[1] if len(cells)>1 else ''
            if is_status(st):
                de=cells[2] if len(cells)>2 else ''
                return st,de
    for lab in labels:
        for cells in rows:
            for i,c in enumerate(cells[:-1]):
                if c.lower().strip('` ') == lab and is_status(cells[i+1]):
                    de=cells[i+2] if i+2<len(cells) else ''
                    return cells[i+1],de
    for lab in labels:
        for cells in rows:
            if cells and cells[0].lower().strip('` ') == lab:
                joined=' | '.join(cells[1:])
                if '✅' in joined: return 'yes (card evidence)',''
                if '—' in joined: return 'no',''
                return cells[1][:40],''
    return '?',''
def fmt(labels):
    st,de=find(labels)
    if st=='?': return '?'
    return (st + ('  —  '+de if de and de not in ('-','—') else '')).strip()
print('  capabilities (best-effort from the package card):')
print('    vision:      ', fmt(['vision','image input','images']))
print('    tools:       ', fmt(['tool calling','tools','function calling']))
print('    thinking:    ', fmt(['thinking','reasoning']))
print('    speculative: ', fmt(['speculative decoding','speculative']))
print('    context:     ', fmt(['context size','context length','context']))
PYCAPS
  rm -f "$tmp"
}
loom_flow(){
  echo; hline; echo " LOOM PACKAGES (loom-fun)"
  mapfile -t L < <(loom_fetch)
  if [ ${#L[@]} -eq 0 ]; then echo "  could not fetch loom-fun list (network?)"; return 1; fi
  local installed; installed=$(gufo_model_list)
  local i mark
  for i in "${!L[@]}"; do
    mark=""; grep -qF "${L[$i]}" <<<"$installed" && mark=" (installed)"
    printf '  [%2d] %s%s\n' "$((i+1))" "${L[$i]}" "$mark"
  done
  read -r -p "  number (0=cancel): " n; [ "${n:-0}" = "0" ] && return 1
  if ! [[ "$n" =~ ^[0-9]+$ ]] || [ "$n" -lt 1 ] || [ "$n" -gt ${#L[@]} ]; then echo "  invalid"; return 1; fi
  local repo="${L[$((n-1))]}"
  if grep -qF "$repo" <<<"$installed"; then
    echo "  already installed"
  else
    read -r -p "  install $repo now? (y/N): " ok
    if [ "$ok" = y ] || [ "$ok" = Y ]; then loom_install "$repo" || return 1; else return 1; fi
  fi
  loom_caps "$repo"
  LOOM_SELECTED="$repo"; return 0
}

ext_fetch(){
  podman_gufo gufo extension list --json 2>/dev/null | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit()
for e in d.get("extensions", []):
    if e.get("builtin"):
        continue
    if e.get("installed"):
        tag = "installed v" + e.get("version", "?")
    elif e.get("reason"):
        tag = "NO LINUX"
    elif e.get("newest"):
        tag = "linux v" + e["newest"]
    else:
        tag = "?"
    print(e["name"] + "\t" + tag + "\t" + (e.get("description") or "").replace("\t", " ")[:110])
'
}
extension_flow(){
  echo; hline; echo " GUFO EXTENSIONS (reviewed registry; tag = this host's compatibility)"
  mapfile -t E < <(ext_fetch)
  if [ ${#E[@]} -eq 0 ]; then echo "  could not fetch extension registry"; return 1; fi
  local i name rest tag desc
  for i in "${!E[@]}"; do
    name="${E[$i]%%$'\t'*}"; rest="${E[$i]#*$'\t'}"; tag="${rest%%$'\t'*}"; desc="${rest#*$'\t'}"
    printf '  [%2d] %-26s %-14s %s\n' "$((i+1))" "$name" "$tag" "$desc"
  done
  read -r -p "  number (0=cancel): " n; [ "${n:-0}" = "0" ] && return 1
  if ! [[ "$n" =~ ^[0-9]+$ ]] || [ "$n" -lt 1 ] || [ "$n" -gt ${#E[@]} ]; then echo "  invalid"; return 1; fi
  rest="${E[$((n-1))]#*$'\t'}"; name="${E[$((n-1))]%%$'\t'*}"; tag="${rest%%$'\t'*}"
  if [ "$tag" = "NO LINUX" ]; then
    echo "  note: no reviewed '$name' release matches this Linux host / extension API;"
    echo "        the registry install will most likely be rejected (a local source build may work)."
    read -r -p "  attempt registry install anyway? (y/N): " ok
    [ "$ok" = y ] || [ "$ok" = Y ] || return 1
  fi
  read -r -p "  install extension '$name' now? (y/N): " ok
  if [ "$ok" != y ] && [ "$ok" != Y ]; then return 1; fi
  podman_gufo gufo extension install "$name" || { echo "  install failed"; return 1; }
  echo "  installed. models provided:"; gufo_model_list
  read -r -p "  add a model now? enter model id (blank=skip): " mid
  if [ -n "$mid" ]; then
    local id; id=$(echo "$mid" | tr '/' '-')
    reset_defs
    D_SPEC=$(suggest_spec gufo "$mid"); case "$D_SPEC" in dflash2|dspark) D_DRAFT=$(suggest_draft "$mid");; esac
    configure_and_write gufo "$id" "$mid" 0
  fi
}

add_flow(){
  echo; hline; echo " ADD MODEL"
  echo "  [1] Gufo        [2] llama.cpp"; read -r -p "  engine: " e
  local engine model id repo SUG sib
  if [ "${e:-1}" = "1" ]; then engine=gufo; else engine=llamacpp; fi
  if [ "$engine" = gufo ]; then SCAN_ONLY_HOST=1; else SCAN_ONLY_HOST=0; fi
  if [ "$engine" = gufo ]; then
    echo "  [m] pick a GGUF file   [r] type a model id / loom repo   [l] browse/install Loom packages"
    read -r -p "  choice: " mr
    case "${mr:-m}" in
      r) read -r -p "  model id or loom repo (e.g. loom-fun/x): " repo; model="$repo"
         if [[ "$model" == loom-fun/* ]]; then
           if ! gufo_model_list | grep -qF "$model"; then
             read -r -p "  '$model' not installed; install now? (y/N): " ok
             if [ "$ok" = y ] || [ "$ok" = Y ]; then loom_install "$model" || return; fi
           fi
         fi;;
      l) loom_flow || return; model="$LOOM_SELECTED";;
      *) pick_model || return; model="$PICK";;
    esac
  else
    pick_model || return; model="$PICK"
  fi
  local defid; defid=$(basename "$model" .gguf | tr ' ' '-' | sed -E 's/[^A-Za-z0-9._-]//g')
  if [ "$engine" = gufo ] && [[ "$model" == "$HOSTMODELS"/* ]] && basename "$model" | grep -qiE '(^|-)IQ[0-9]|Q[0-9]_0'; then
    echo "  warning: Gufo accepts its documented quants (UD-Q4_K_XL, UD-Q8_K_XL); Q4_0/IQ* are rejected at load."
    read -r -p "  continue anyway? (y/N): " qok
    [ "$qok" = y ] || [ "$qok" = Y ] || return
  fi
  id=$(ask "Model id (client-facing)" "${defid}")
  reset_defs
  SUG=$(suggest_spec "$engine" "$model"); D_SPEC="$SUG"; D_DRAFT=""
  case "$SUG" in dflash2|dspark) D_DRAFT=$(suggest_draft "$model");; esac
  if [ "$SUG" != none ]; then echo "  suggested speculative mode: $SUG"; fi
  sib=$(sibling_mmproj "$model")
  if [ -n "$sib" ]; then
    if [ "$engine" = gufo ] && ! basename "$sib" | grep -qi 'bf16'; then sib=""; fi
    if [ -n "$sib" ]; then D_MMPROJ="$sib"; echo "  sibling projector detected: ${sib#$HOME/}"; fi
  fi
  if [[ "$model" == loom-fun/* ]]; then loom_caps "$model"; fi
  configure_and_write "$engine" "$id" "$model" 0
  pause
}

edit_flow(){
  echo; hline; echo " EDIT MODEL"
  local -a ids=(); local f id eng
  for f in "$MDIR"/*.yaml; do [ -e "$f" ] || continue; ids+=("$(basename "$f" .yaml)"); done
  if [ ${#ids[@]} -eq 0 ]; then echo "  (none active)"; pause; return; fi
  local i; for i in "${!ids[@]}"; do
    f="$MDIR/${ids[$i]}.yaml"; eng=llamacpp; grep -qF '${gufo}' "$f" && eng=gufo
    printf '  [%2d] %-40s %s\n' "$((i+1))" "${ids[$i]}" "$eng"; done
  read -r -p "  number (0=cancel): " n; [ "${n:-0}" = "0" ] && return
  if ! [[ "$n" =~ ^[0-9]+$ ]] || [ "$n" -lt 1 ] || [ "$n" -gt ${#ids[@]} ]; then echo "  invalid"; return; fi
  id="${ids[$((n-1))]}"; f="$MDIR/$id.yaml"; eng=llamacpp; grep -qF '${gufo}' "$f" && eng=gufo
  local newid; read -r -p "  New id / API alias (blank=keep '$id'): " newid
  if [ -n "$newid" ] && [ "$newid" != "$id" ]; then
    "$BACKEND" rename "$id" "$newid" || { pause; return; }
    id="$newid"; f="$MDIR/$id.yaml"
  fi
  reset_defs
  D_CTX=$(gf "$f" --context); [ -z "$D_CTX" ] && D_CTX=$(gf "$f" --ctx-size)
  D_SESS=$(gf "$f" --sessions); [ -z "$D_SESS" ] && D_SESS=$(gf "$f" --parallel)
  D_SPEC=$(gf "$f" --speculative); [ -z "$D_SPEC" ] && D_SPEC=$(gf "$f" --spec-type)
  D_DRAFT=$(gf "$f" --dflash-model); [ -z "$D_DRAFT" ] && D_DRAFT=$(gf "$f" --mtp-model)
  [ -z "$D_DRAFT" ] && D_DRAFT=$(gf "$f" --dspark-model); [ -z "$D_DRAFT" ] && D_DRAFT=$(gf "$f" --model-draft)
  D_MMPROJ=$(gf "$f" --mmproj)
  D_NGL=$(gf "$f" --n-gpu-layers); D_BATCH=$(gf "$f" --batch-size); D_UBATCH=$(gf "$f" --ubatch-size)
  D_CTK=$(gf "$f" --cache-type-k); D_CTV=$(gf "$f" --cache-type-v)
  D_THREADS=$(gf "$f" --threads); D_CACHE_REUSE=$(gf "$f" --cache-reuse); D_CACHE_RAM=$(gf "$f" --cache-ram)
  D_FA=$(gfa "$f"); D_LZM=$(gf "$f" --lazy-mode)
  D_TEMP=$(gf "$f" --temperature); D_TOPK=$(gf "$f" --top-k); D_TOPP=$(gf "$f" --top-p); D_MINP=$(gf "$f" --min-p)
  D_PRES=$(gf "$f" --presence-penalty); D_REP=$(gf "$f" --repeat-penalty)
  D_REASON=$(gf "$f" --reasoning); D_REFF=$(gf "$f" --reasoning-effort)
  D_REBUDGET=$(gf "$f" --reasoning-budget); D_CTKW=$(gf "$f" --chat-template-kwargs)
  D_CTKW=${D_CTKW#\'}; D_CTKW=${D_CTKW%\'}
  D_SNMAX=$(gf "$f" --spec-draft-n-max); D_SNMIN=$(gf "$f" --spec-draft-n-min)
  D_DPM=$(gf "$f" --draft-p-min); D_DPS=$(gf "$f" --draft-p-split)
  D_SAM=$(gf "$f" --spec-draft-sampling); D_SNUB=$(gf "$f" --spec-draft-n-ubatch)
  D_EXTRA=$(yaml_extra "$f"); D_SERVED=$(gf "$f" --served-model-name)
  [ -z "$D_SERVED" ] && D_SERVED=$(grep -m1 -E '^ +useModelName: ' "$f" | sed -E 's/^ +useModelName: +//')
  local cpath model; cpath=$(gf "$f" --model)
  read -r -p "  Model path (blank=keep) [${cpath}]: " model
  [ -n "$model" ] || model="$cpath"
  echo "  Editing '$id' ($eng). Blank keeps current."
  configure_and_write "$eng" "$id" "$model" 1
  pause
}

dup_flow(){
  echo; hline; echo " DUPLICATE MODEL"
  local -a ids=(); local f; for f in "$MDIR"/*.yaml; do [ -e "$f" ] || continue; ids+=("$(basename "$f" .yaml)"); done
  local i; for i in "${!ids[@]}"; do printf '  [%2d] %s\n' "$((i+1))" "${ids[$i]}"; done
  read -r -p "  source number (0=cancel): " n; [ "${n:-0}" = "0" ] && return
  local src="${ids[$((n-1))]}"; read -r -p "  new id: " new
  [ -n "$new" ] || { echo "  cancelled"; return; }
  python3 - "$MDIR/$src.yaml" "$src" "$new" "$MDIR/$new.yaml" <<'PY'
import sys
srcf,src,new,dst=sys.argv[1:5]
s=open(srcf).read()
s=s.replace(f"  {src}:", f"  {new}:",1)
s=s.replace(f"--served-model-name {src}", f"--served-model-name {new}")
s=s.replace(f"--alias {src}", f"--alias {new}")
s=s.replace(f"useModelName: {src}", f"useModelName: {new}")
open(dst,'w').write(s)
PY
  "$BACKEND" validate >/dev/null && python3 "$MIRROR" >/dev/null 2>&1
  echo "  duplicated -> $new"; pause
}
toggle_flow(){
  echo; hline; echo " ENABLE / DISABLE"
  local -a act=() dis=(); local f
  for f in "$MDIR"/*.yaml; do [ -e "$f" ] && act+=("$(basename "$f" .yaml)"); done
  for f in "$DDIR"/*.yaml; do [ -e "$f" ] && dis+=("$(basename "$f" .yaml)"); done
  echo "  ACTIVE:"; local i; for i in "${!act[@]}"; do printf '    [a%d] %s\n' "$((i+1))" "${act[$i]}"; done
  echo "  DISABLED:"; for i in "${!dis[@]}"; do printf '    [d%d] %s\n' "$((i+1))" "${dis[$i]}"; done
  read -r -p "  choose e.g. d1 to enable, a2 to disable (Enter=cancel): " c
  [ -z "$c" ] && return
  case "$c" in
    d*) "$BACKEND" enable "${dis[$((${c#d}-1))]}";;
    a*) "$BACKEND" disable "${act[$((${c#a}-1))]}";;
  esac
  pause
}
del_flow(){
  echo; hline; echo " DELETE MODEL"
  local -a ids=(); local f; for f in "$MDIR"/*.yaml "$DDIR"/*.yaml; do [ -e "$f" ] || continue; ids+=("$(basename "$f" .yaml)"); done
  local i; for i in "${!ids[@]}"; do printf '  [%2d] %s\n' "$((i+1))" "${ids[$i]}"; done
  read -r -p "  number (0=cancel): " n; [ "${n:-0}" = "0" ] && return
  local id="${ids[$((n-1))]}"; read -r -p "  delete '$id'? (yes/no): " ok
  [ "$ok" = yes ] && { "$BACKEND" remove "$id"; }
  pause
}
keys_flow(){
  echo; hline; echo " API KEYS (config.yaml — the only key store)"
  python3 - "$CONFIG" <<'PY'
import sys,re
p=sys.argv[1]; lines=open(p).read().splitlines()
try: i=next(i for i,l in enumerate(lines) if l.strip()=='apiKeys:')
except StopIteration: print('  (no apiKeys block)'); sys.exit()
ks=[l for l in lines[i+1:] if re.match(r'^\s+- ',l)]
for n,l in enumerate(ks,1):
    k=l.strip()[2:].strip().strip('"'); print(f"  [{n}] {k[:6]}…{k[-4:]}  (len {len(k)})")
PY
  echo "  [a] add   [g] generate   [d] delete   [Enter] back"
  read -r -p "  choice: " c
  case "$c" in
    a|A) read -r -p "  new key: " k; python3 - "$CONFIG" "$k" <<'PY'
import sys,re
p,k=sys.argv[1],sys.argv[2]
if not k.strip(): print("  empty key ignored"); sys.exit(0)
lines=open(p).read().splitlines()
i=next(i for i,l in enumerate(lines) if l.strip()=='apiKeys:')
j=i+1
while j<len(lines) and re.match(r'^\s+- ',lines[j]): j+=1
lines.insert(j, f'  - "{k}"'); open(p,'w').write('\n'.join(lines)+'\n')
PY
       "$BACKEND" validate;;
    g|G) k=$(python3 -c 'import secrets;print(secrets.token_hex(32))'); python3 - "$CONFIG" "$k" <<'PY'
import sys,re
p,k=sys.argv[1],sys.argv[2]
lines=open(p).read().splitlines()
i=next(i for i,l in enumerate(lines) if l.strip()=='apiKeys:')
j=i+1
while j<len(lines) and re.match(r'^\s+- ',lines[j]): j+=1
lines.insert(j, f'  - "{k}"'); open(p,'w').write('\n'.join(lines)+'\n')
PY
       echo "  generated: $k"; "$BACKEND" validate;;
    d|D) read -r -p "  number to delete: " n; python3 - "$CONFIG" "$n" <<'PY'
import sys,re
p,n=sys.argv[1],int(sys.argv[2]); lines=open(p).read().splitlines()
i=next(i for i,l in enumerate(lines) if l.strip()=='apiKeys:')
idxs=[k for k in range(i+1,len(lines)) if re.match(r'^\s+- ',lines[k])]
if 1<=n<=len(idxs): del lines[idxs[n-1]]; open(p,'w').write('\n'.join(lines)+'\n')
PY
       "$BACKEND" validate;;
  esac
  pause
}
regen_flow(){ echo; hline; echo " REBUILD models-preset.ini FROM models.d (YAML is authoritative)"; python3 "$MIRROR"; pause; }
legacy_import_flow(){
  echo; hline; echo " IMPORT preset -> YAML (legacy)"
  echo "  WARNING: this rewrites every llama.cpp entry from models-preset.ini and"
  echo "  discards YAML-only changes (extra flags, served name, ttl)."
  read -r -p "  continue? (yes/no): " ok
  [ "$ok" = yes ] || return
  python3 "$LEGACYGEN"; "$BACKEND" validate; pause
}
gufo_models_flow(){ echo; hline; echo " INSTALLED GUFO MODELS"; gufo_model_list; pause; }

updates_flow(){
  local LSWAPUPD="$BASE/update-llama-swap.sh" CPPUPD="$HOME/AI/llama-swap/update-llamacpp.sh"
  local GUPD="$BASE/update-gufo.sh" CHK="$BASE/update-check.py"
  while :; do
    [ -t 1 ] && clear
    echo; hline; printf "${C_C} updates${C_0}\n"; hline
    echo "  [1] llama-swap  — check, then update (binary, auto-rollback)"
    echo "  [2] llama.cpp   — check, then update (Lemonade; GPU smoke test)"
    echo "  [3] Gufo        — check, then update (image + extensions)"
    echo "  [4] Check all three — what's new"
    echo "  [q] Back"
    read -r -p "  choice: " c
    case "$c" in
      1) "$LSWAPUPD" --check
         read -r -p "  update llama-swap now? (y/N): " ok
         if [ "$ok" = y ] || [ "$ok" = Y ]; then "$LSWAPUPD"; fi
         pause;;
      2) "$CPPUPD" --check
         read -r -p "  update llama.cpp now? (y/N): " ok
         if [ "$ok" = y ] || [ "$ok" = Y ]; then "$CPPUPD"; fi
         pause;;
      3) "$GUPD" --check
         read -r -p "  update Gufo now? (y/N): " ok
         if [ "$ok" = y ] || [ "$ok" = Y ]; then "$GUPD"; fi
         pause;;
      4) python3 "$CHK"; pause;;
      q|Q|"") return;;
      *) ;;
    esac
  done
}

installed_ext_flow(){
  echo; hline; echo " INSTALLED GUFO EXTENSIONS"
  local rows jt; jt=$(mktemp)
  podman_gufo gufo extension list --json 2>/dev/null > "$jt"
  rows=$(python3 - "$jt" "$GUFO_DATA/extensions.disabled" <<'PY'
import sys, json, glob, os
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit()
dis = sys.argv[2]
for e in d.get("extensions", []):
    if e.get("installed"):
        print("I\t" + e["name"] + "\t" + e.get("version", "?") + "\t" + e.get("status", ""))
for p in sorted(glob.glob(os.path.join(dis, "*.entry.json"))):
    print("D\t" + os.path.basename(p)[:-len(".entry.json")] + "\t-\tdisabled")
for e in d.get("extensions", []):
    if e.get("builtin"):
        print("B\t" + e["name"] + "\t" + e.get("version", "?") + "\tbuilt-in")
PY
)
  rm -f "$jt"
  if [ -z "$rows" ]; then echo "  could not query extensions"; pause; return; fi
  local -a K N V S
  while IFS=$'\t' read -r k n v s; do K+=("$k"); N+=("$n"); V+=("$v"); S+=("$s"); done <<< "$rows"
  local i
  for i in "${!N[@]}"; do
    case "${K[$i]}" in
      I) printf '  [%2d] installed  %-26s %-8s %s\n' "$((i+1))" "${N[$i]}" "${V[$i]}" "${S[$i]}";;
      D) printf '  [%2d] disabled   %-26s %s\n' "$((i+1))" "${N[$i]}" "(files kept)";;
      B) printf '  [%2d] built-in   %-26s %-8s %s\n' "$((i+1))" "${N[$i]}" "${V[$i]}" "(cannot disable/remove)";;
    esac
  done
  echo "  [r] remove   [d] disable   [e] enable   [u] update   [Enter] back"
  read -r -p "  action: " a
  [ -z "$a" ] && return
  read -r -p "  number: " n
  if ! [[ "$n" =~ ^[0-9]+$ ]] || [ "$n" -lt 1 ] || [ "$n" -gt ${#N[@]} ]; then echo "  invalid"; return; fi
  local idx=$((n-1)) name="${N[$((n-1))]}" kind="${K[$((n-1))]}"
  case "$a" in
    r|R) if [ "$kind" != I ]; then echo "  only installed extensions can be removed"; return; fi
         read -r -p "  remove '$name' (deletes its built module)? (yes/no): " ok
         [ "$ok" = yes ] || return
         "$EXTMGR" remove "$name";;
    d|D) if [ "$kind" != I ]; then echo "  only installed extensions can be disabled"; return; fi
         "$EXTMGR" disable "$name";;
    e|E) if [ "$kind" != D ]; then echo "  only disabled extensions can be enabled"; return; fi
         "$EXTMGR" enable "$name";;
    u|U) if [ "$kind" != I ]; then echo "  only installed extensions can be updated"; return; fi
         "$EXTMGR" update "$name";;
    *) return;;
  esac
  echo "  note: a running Gufo model keeps the old module until it is reloaded (llm_unload)."
  pause
}

main_menu(){
  while :; do
    [ -t 1 ] && clear
    echo; hline; printf "${C_C} llama-swap config — unified (:1234)${C_0}\n"; hline
    echo "  [1] List models"
    echo "  [2] Add model"
    echo "  [3] Edit model (incl. rename / model path)"
    echo "  [4] Duplicate model"
    echo "  [5] Enable / disable model"
    echo "  [6] Delete model"
    echo "  [7] Manage API keys"
    echo "  [8] Validate config"
    echo "  [9] Rebuild preset from YAML (sync)"
    echo "  [10] Status (health / running)"
    echo "  [11] Loom packages (browse/install)"
    echo "  [12] Gufo extensions (browse/install)"
    echo "  [13] Installed Gufo models"
    echo "  [14] Import preset -> YAML (legacy)"
    echo "  [15] Installed Gufo extensions (list/remove/disable/enable)"
    echo "  [16] Updates (llama-swap / llama.cpp / Gufo)"
    echo "  [q] Quit"
    read -r -p "  choice: " c
    case "$c" in
      1) [ -t 1 ] && clear; "$BACKEND" list; pause;;
      2) add_flow;;
      3) edit_flow;;
      4) dup_flow;;
      5) toggle_flow;;
      6) del_flow;;
      7) keys_flow;;
      8) "$BACKEND" validate; pause;;
      9) regen_flow;;
      10) "$BASE/status.sh"; pause;;
      11) loom_flow; pause;;
      12) extension_flow; pause;;
      13) gufo_models_flow;;
      14) legacy_import_flow;;
      15) installed_ext_flow;;
      16) updates_flow;;
      q|Q) echo "  bye"; break;;
      *) ;;
    esac
  done
}
mkdir -p "$MDIR" "$DDIR"
main_menu
