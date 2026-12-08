#!/bin/bash
# swap_config backend (non-interactive). For the menu, run swap_config_tui.sh
set -euo pipefail
BASE="$HOME/AI/llama-swap"; MDIR="$BASE/models.d"; DDIR="$BASE/models.d.disabled"
LSWAP="$BASE/bin/llama-swap"; HOSTMODELS="$HOME/.lmstudio/models"
LLAMA="$HOME/AI/llama-swap/engines/llamacpp/bin/llama-server"
GUFO_DATA="$HOME/gufo-data"
MIRROR="$BASE/gen_preset_from_yaml.py"
die(){ echo "error: $*" >&2; exit 1; }
usage(){ cat <<'EOF'
swap_config (backend)
  swap_config list
  swap_config add <id> --engine gufo|llamacpp --model <path|loom-repo|model-id> [options] [--force]
  swap_config rename <old-id> <new-id>
  swap_config remove|disable|enable <id>
  swap_config edit <id>
  swap_config validate
common:    --ctx N --sessions N --spec MODE --draft PATH --mmproj PATH
           --served-name NAME --ttl N --extra "FLAGS" --force
llama.cpp: --ngl N --batch N --ubatch N --ctk X --ctv X
           --threads N --cache-reuse N --cache-ram N
           --flash-attn on|off|auto --lazy-mode MODE
           --temp X --top-k N --top-p X --min-p X --presence X --repeat X
           --reasoning MODE --reasoning-effort E --reasoning-budget N
           --chat-template-kwargs JSON
           --spec-n-max N --spec-n-min N --draft-p-min X --draft-p-split X
           --spec-sampling greedy|probabilistic --spec-n-ubatch N
gufo:      --spec mtp with no --draft uses the model's built-in MTP head.
           gufo requires a BF16 mmproj (filename containing BF16) unless --allow-non-bf16.
notes:
  llama.cpp defaults: threads=4 cache-reuse=256 cache-ram=16384 flash-attn=on
  llama.cpp default spec: ngram-simple (matching the old [*] preset default).
  Every llama.cpp write also rebuilds models-preset.ini from models.d (--preset-sync 0 to skip).
EOF
}
tomodel(){ if [[ "$1" == "$HOSTMODELS"/* ]]; then echo "/models/${1#$HOSTMODELS/}"; else echo "$1"; fi; }
togufo(){ local p="$1"; if [[ "$p" == "$HOSTMODELS"/* ]]; then echo "/models/${p#$HOSTMODELS/}";
  elif [[ "$p" == "$GUFO_DATA"/* ]]; then echo "/home/gufo/.local/share/gufo/${p#$GUFO_DATA/}";
  else echo "$p"; fi; }
gufopath_guard(){ # label path
  local lbl="$1" p="$2"
  [ -n "$p" ] || return 0
  [[ "$p" == /* ]] || return 0
  if [[ "$p" == "$HOSTMODELS"/* || "$p" == "$GUFO_DATA"/* || "$p" == /models/* || "$p" == /home/gufo/* ]]; then return 0; fi
  die "Gufo cannot see $lbl '$p': the container mounts only $HOSTMODELS (as /models) and $GUFO_DATA. Move it under ~/.lmstudio/models."
}
shq(){ local v="$1"; if [[ "$v" == *[\"\'\ ]* ]]; then printf "'%s'" "${v//\'/\'\\\'\'}"; else printf '%s' "$v"; fi; }
validate(){ "$LSWAP" -config "$BASE/config.yaml" -config-dir "$MDIR" -validate; }
mirror(){ if [ -f "$MIRROR" ]; then python3 "$MIRROR" >/dev/null || echo "warning: preset mirror failed" >&2; fi; }

cmd_list(){
  echo "ACTIVE:"
  local any=0 f id eng m spec
  for f in "$MDIR"/*.yaml; do [ -e "$f" ] || continue; any=1
    id=$(basename "$f" .yaml)
    eng=llamacpp; if grep -qF '${gufo}' "$f"; then eng=gufo; fi
    m=$(grep -m1 -E '^ +--model ' "$f" | sed -E 's/^ +--model +//' || true)
    spec=$(grep -m1 -E '^ +--speculative |^ +--spec-type ' "$f" | sed -E 's/^ +--(speculative|spec-type) +//' || true)
    printf '  %-42s %-8s %-10s %s\n' "$id" "$eng" "${spec:-none}" "$m"
  done
  if [ "$any" -eq 0 ]; then echo "  (none)"; fi
  if compgen -G "$DDIR/*.yaml" >/dev/null; then
    echo "DISABLED:"
    for f in "$DDIR"/*.yaml; do [ -e "$f" ] || continue; echo "  $(basename "$f" .yaml)"; done
  fi
}

cmd_add(){
  local id="${1:-}"; [ -n "$id" ] || die "id required"; shift
  local engine=gufo model="" ctx=32768 sessions=1 spec="" draft="" mmproj=""
  local ngl=999 batch=512 ubatch=512 ctk=q8_0 ctv=q8_0
  local threads=4 cache_reuse=256 cache_ram=16384 fa=on lzm=""
  local temp=1.0 topk=20 topp=0.95 minp=0.0 presence=1.5 repeat=1.0
  local reasoning="" reff="" rebudget="" ctkw=""
  local snmax="" snmin="" dpm="" dps="" sam="" snub=""
  local served="" ttl=900 extra="" force=0 allow_non_bf16=0 preset_sync=1
  while [ $# -gt 0 ]; do case "$1" in
    --engine) engine="$2"; shift 2;;
    --model) model="$2"; shift 2;;
    --ctx|--context) ctx="$2"; shift 2;;
    --sessions|--parallel) sessions="$2"; shift 2;;
    --ngl) ngl="$2"; shift 2;; --batch) batch="$2"; shift 2;; --ubatch) ubatch="$2"; shift 2;;
    --ctk) ctk="$2"; shift 2;; --ctv) ctv="$2"; shift 2;;
    --threads) threads="$2"; shift 2;; --cache-reuse) cache_reuse="$2"; shift 2;;
    --cache-ram) cache_ram="$2"; shift 2;;
    --flash-attn) fa="$2"; shift 2;; --lazy-mode) lzm="$2"; shift 2;;
    --temp) temp="$2"; shift 2;; --top-k) topk="$2"; shift 2;; --top-p) topp="$2"; shift 2;;
    --min-p) minp="$2"; shift 2;; --presence) presence="$2"; shift 2;; --repeat) repeat="$2"; shift 2;;
    --reasoning) reasoning="$2"; shift 2;; --reasoning-effort) reff="$2"; shift 2;;
    --reasoning-budget) rebudget="$2"; shift 2;; --chat-template-kwargs) ctkw="$2"; shift 2;;
    --spec) spec="$2"; shift 2;; --draft) draft="$2"; shift 2;; --mmproj) mmproj="$2"; shift 2;;
    --spec-n-max|--spec-draft-n-max) snmax="$2"; shift 2;;
    --spec-n-min|--spec-draft-n-min) snmin="$2"; shift 2;;
    --draft-p-min) dpm="$2"; shift 2;; --draft-p-split) dps="$2"; shift 2;;
    --spec-sampling|--spec-draft-sampling) sam="$2"; shift 2;;
    --spec-n-ubatch|--spec-draft-n-ubatch) snub="$2"; shift 2;;
    --served-name) served="$2"; shift 2;; --ttl) ttl="$2"; shift 2;; --extra) extra="$2"; shift 2;;
    --preset-sync) preset_sync="$2"; shift 2;;
    --allow-non-bf16) allow_non_bf16=1; shift;;
    --force) force=1; shift;;
    *) die "unknown option $1";;
  esac; done
  [ -n "$model" ] || die "--model required"
  [ -n "$served" ] || served="$id"
  [[ "$id" =~ ^[A-Za-z0-9._-]+$ ]] || die "id may contain letters, digits, . _ -"
  if [ -z "$spec" ]; then
    if [ "$engine" = gufo ]; then spec=none; else spec=ngram-simple; fi
  fi

  # Gufo vision projectors must be BF16 (Gufo rejects F16).
  if [ "$engine" = gufo ] && [ -n "$mmproj" ]; then
    if ! basename "$mmproj" | grep -qi 'bf16'; then
      if [ "$allow_non_bf16" -ne 1 ]; then
        die "Gufo needs a BF16 mmproj (filename containing BF16). Use --allow-non-bf16 to override."
      fi
      echo "warning: non-BF16 mmproj selected; Gufo may reject it" >&2
    fi
  fi
  if [ "$engine" = gufo ]; then
    gufopath_guard "model" "$model"
    gufopath_guard "draft" "$draft"
    gufopath_guard "mmproj" "$mmproj"
    if [[ "$model" == "$HOSTMODELS"/* ]] && basename "$model" | grep -qiE '(^|-)IQ[0-9]|Q[0-9]_0'; then
      echo "warning: Gufo accepts its documented quants (e.g. UD-Q4_K_XL, UD-Q8_K_XL); $(basename "$model") may be rejected at load" >&2
    fi
  fi

  local out="$MDIR/$id.yaml"
  if [ -e "$out" ] && [ "$force" -ne 1 ]; then die "$out exists (use --force)"; fi
  local tmp="$out.tmp"
  CLEANUP_TMP="$tmp"
  trap 'rm -f "${CLEANUP_TMP:-}"' EXIT
  {
    echo "models:"; echo "  $id:"; echo "    cmd: |"
    if [ "$engine" = gufo ]; then
      echo '      ${gufo} llm'
      printf '      --model %s\n' "$(togufo "$model")"
      if [ "$spec" != none ]; then
        printf '      --speculative %s\n' "$spec"
        case "$spec" in
          dflash2) [ -n "$draft" ] || die "--draft required for spec dflash2"; printf '      --dflash-model %s\n' "$(togufo "$draft")";;
          mtp) if [ -n "$draft" ]; then printf '      --mtp-model %s\n' "$(togufo "$draft")"; fi;;
          dspark) [ -n "$draft" ] || die "--draft required for spec dspark"; printf '      --dspark-model %s\n' "$(togufo "$draft")";;
          *) die "gufo spec: dflash2|mtp|dspark|none";;
        esac
      fi
      if [ -n "$mmproj" ]; then printf '      --mmproj %s\n' "$(togufo "$mmproj")"; fi
      printf '      --context %s\n' "$ctx"
      printf '      --sessions %s\n' "$sessions"
      echo '      --cache-disk /cache'
      printf '      --served-model-name %s\n' "$served"
      if [ -n "$extra" ]; then printf '      %s\n' "$extra"; fi
      echo '    checkEndpoint: /ready'
      printf '    useModelName: %s\n' "$served"
      echo '    cmdStop: podman stop -t 30 ${MODEL_ID}'
      printf '    ttl: %s\n' "$ttl"
    elif [ "$engine" = llamacpp ]; then
      printf '      %s\n' "$LLAMA"
      echo '      --host 127.0.0.1 --port ${PORT}'
      printf '      --model %s\n' "$model"
      printf '      --ctx-size %s\n' "$ctx"
      printf '      --n-gpu-layers %s\n' "$ngl"
      printf '      --parallel %s\n' "$sessions"
      printf '      --batch-size %s\n' "$batch"
      printf '      --ubatch-size %s\n' "$ubatch"
      printf '      --cache-type-k %s\n' "$ctk"
      printf '      --cache-type-v %s\n' "$ctv"
      printf '      --threads %s\n' "$threads"
      printf '      --cache-reuse %s\n' "$cache_reuse"
      [ -n "$cache_ram" ] && printf '      --cache-ram %s\n' "$cache_ram"
      printf '      -fa %s\n' "$fa"
      [ -n "$lzm" ] && printf '      --lazy-mode %s\n' "$lzm"
      printf '      --temperature %s\n' "$temp"
      printf '      --top-k %s\n' "$topk"
      printf '      --top-p %s\n' "$topp"
      printf '      --min-p %s\n' "$minp"
      printf '      --presence-penalty %s\n' "$presence"
      printf '      --repeat-penalty %s\n' "$repeat"
      [ -n "$reasoning" ] && printf '      --reasoning %s\n' "$reasoning"
      [ -n "$reff" ] && printf '      --reasoning-effort %s\n' "$reff"
      [ -n "$rebudget" ] && printf '      --reasoning-budget %s\n' "$rebudget"
      [ -n "$ctkw" ] && printf '      --chat-template-kwargs %s\n' "$(shq "$ctkw")"
      if [ "$spec" != none ]; then
        printf '      --spec-type %s\n' "$spec"
        case "$spec" in
          ngram-*) ;;
          *)
            [ -n "$draft" ] || die "--draft required for spec $spec"
            printf '      --model-draft %s\n' "$draft";;
        esac
        [ -n "$snmax" ] && printf '      --spec-draft-n-max %s\n' "$snmax"
        [ -n "$snmin" ] && printf '      --spec-draft-n-min %s\n' "$snmin"
        [ -n "$dpm" ] && printf '      --draft-p-min %s\n' "$dpm"
        [ -n "$dps" ] && printf '      --draft-p-split %s\n' "$dps"
        [ -n "$sam" ] && printf '      --spec-draft-sampling %s\n' "$sam"
        [ -n "$snub" ] && printf '      --spec-draft-n-ubatch %s\n' "$snub"
      fi
      if [ -n "$mmproj" ]; then printf '      --mmproj %s\n' "$mmproj"; fi
      if [ -n "$extra" ]; then printf '      %s\n' "$extra"; fi
      echo '      --jinja --load-mode none --media-allow-private-urls'
      printf '      --alias %s\n' "$served"
      echo '    env:'
      echo '      - HSA_OVERRIDE_GFX_VERSION=11.5.1'
      echo '      - ROCBLAS_USE_HIPBLASLT=1'
      printf '      - LD_LIBRARY_PATH=%s\n' "$(dirname "$LLAMA")"
      echo '    checkEndpoint: /health'
      printf '    useModelName: %s\n' "$served"
      printf '    ttl: %s\n' "$ttl"
    else
      die "engine must be gufo|llamacpp"
    fi
  } > "$tmp"
  mv "$tmp" "$out"
  trap - EXIT
  validate
  if [ "$engine" = llamacpp ] && [ "$preset_sync" = 1 ]; then mirror; fi
  echo "added '$id' [$engine]"
}

cmd_remove(){ local id="${1:-}"; [ -n "$id" ] || die "id required"; rm -f "$MDIR/$id.yaml" "$DDIR/$id.yaml"; validate; mirror; echo "removed '$id'"; }
cmd_disable(){ local id="${1:-}"; [ -f "$MDIR/$id.yaml" ] || die "not active: $id"; mv "$MDIR/$id.yaml" "$DDIR/$id.yaml"; validate; mirror; echo "disabled '$id'"; }
cmd_enable(){ local id="${1:-}"; [ -f "$DDIR/$id.yaml" ] || die "not disabled: $id"; mv "$DDIR/$id.yaml" "$MDIR/$id.yaml"; validate; mirror; echo "enabled '$id'"; }

cmd_rename(){
  local old="${1:-}" new="${2:-}"
  [ -n "$old" ] && [ -n "$new" ] || die "usage: rename <old> <new>"
  [[ "$new" =~ ^[A-Za-z0-9._-]+$ ]] || die "id may contain letters, digits, . _ -"
  local src="" dir
  for dir in "$MDIR" "$DDIR"; do
    if [ -f "$dir/$old.yaml" ]; then src="$dir/$old.yaml"; break; fi
  done
  [ -n "$src" ] || die "not found: $old"
  if [ -e "$MDIR/$new.yaml" ] || [ -e "$DDIR/$new.yaml" ]; then die "already exists: $new"; fi
  local dst="${src%/*}/$new.yaml"
  python3 - "$src" "$old" "$new" <<'PY'
import sys
p,old,new=sys.argv[1:4]
s=open(p).read()
s=s.replace(f"  {old}:\n", f"  {new}:\n", 1)
s=s.replace(f"--served-model-name {old}", f"--served-model-name {new}")
s=s.replace(f"--alias {old}", f"--alias {new}")
s=s.replace(f"useModelName: {old}", f"useModelName: {new}")
open(p,'w').write(s)
PY
  mv "$src" "$dst"
  validate
  mirror
  echo "renamed '$old' -> '$new'"
}

cmd_edit(){ local id="${1:-}"; [ -f "$MDIR/$id.yaml" ] || die "not found: $id"; "${EDITOR:-vi}" "$MDIR/$id.yaml"; validate; mirror; }

mkdir -p "$MDIR" "$DDIR"
case "${1:-}" in
  list) shift; cmd_list;;
  add) shift; cmd_add "$@";;
  rename|mv) shift; cmd_rename "$@";;
  remove|rm) shift; cmd_remove "$@";;
  disable) shift; cmd_disable "$@";;
  enable) shift; cmd_enable "$@";;
  edit) shift; cmd_edit "$@";;
  validate|check) shift; validate;;
  *) usage;;
esac
