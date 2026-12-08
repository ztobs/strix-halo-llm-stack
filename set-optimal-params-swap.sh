#!/bin/bash
# Set optimal inference parameters for llama-swap llama.cpp models.
# Edits the authoritative models.d/*.yaml entry, then re-syncs
# models-preset.ini. Mirrors the old llm_params workflow, but on the new stack.
set -euo pipefail
BASE="$HOME/AI/llama-swap"; MDIR="$BASE/models.d"; BACKEND="$BASE/swap_config.sh"
MIRROR="$BASE/gen_preset_from_yaml.py"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'
log_info(){ echo -e "${BLUE}[INFO]${NC} $*"; }
log_success(){ echo -e "${GREEN}[SUCCESS]${NC} $*"; }
log_error(){ echo -e "${RED}[ERROR]${NC} $*"; }
log_header(){ echo -e "${CYAN}═══════════════════════════════════════════════════════════${NC}"; }

ids=(); labels=()
for f in "$MDIR"/*.yaml; do
  [ -e "$f" ] || continue
  grep -qF '${gufo}' "$f" && continue
  ids+=("$(basename "$f" .yaml)")
  labels+=("$(grep -m1 -E '^ +--model ' "$f" | sed -E 's/^ +--model +//' | xargs -r basename)")
done
if [ ${#ids[@]} -eq 0 ]; then log_error "No llama.cpp models in $MDIR"; exit 1; fi

log_header
echo "  Optimal Inference Parameter Presets"
log_header
echo
echo "  CODING (Precise, Deterministic):"
echo "    Temperature: 0.1  |  Top-K: 40  |  Top-P: 0.95  |  Repeat Penalty: 1.05"
echo
echo "  GENERAL CHAT (Creative, Conversational):"
echo "    Temperature: 0.7  |  Top-K: 40  |  Top-P: 0.95  |  Repeat Penalty: 1.05"
echo
log_info "Select llama.cpp model to configure:"
for i in "${!ids[@]}"; do
  printf '  [%2d] %-28s %s\n' "$((i+1))" "${ids[$i]}" "${labels[$i]}"
done
read -r -p "Select model (1-${#ids[@]}): " choice
if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt ${#ids[@]} ]; then
  log_error "Invalid selection"; exit 1
fi
id="${ids[$((choice-1))]}"; file="$MDIR/$id.yaml"

echo
echo "Select use case:"
echo "  [1] Coding (precise, deterministic)"
echo "  [2] General Chat (creative, conversational)"
echo "  [3] Custom (enter your own values)"
read -r -p "Choice: " use_case
case "$use_case" in
  1) temp=0.1; top_k=40; top_p=0.95; repeat_penalty=1.05; preset_name=Coding;;
  2) temp=0.7; top_k=40; top_p=0.95; repeat_penalty=1.05; preset_name="General Chat";;
  3) read -r -p "Temperature (0.0-2.0): " temp
     read -r -p "Top-K (0-100): " top_k
     read -r -p "Top-P (0.0-1.0): " top_p
     read -r -p "Repeat Penalty (1.0-2.0): " repeat_penalty
     preset_name=Custom;;
  *) log_error "Invalid choice"; exit 1;;
esac

python3 - "$file" "$temp" "$top_k" "$top_p" "$repeat_penalty" <<'PY'
import re, sys
p = sys.argv[1]
vals = dict(zip(["--temperature", "--top-k", "--top-p", "--repeat-penalty"],
                sys.argv[2:6]))
lines = open(p).read().splitlines()
# Replace in place, or insert just before the shared tail flag line.
for flag, v in vals.items():
    pat = re.compile(rf"^\s+{re.escape(flag)}\s")
    hit = next((i for i, l in enumerate(lines) if pat.match(l)), None)
    if hit is not None:
        lines[hit] = f"      {flag} {v}"
    else:
        ins = next((i for i, l in enumerate(lines) if "--jinja" in l), len(lines))
        lines.insert(ins, f"      {flag} {v}")
open(p, "w").write("\n".join(lines) + "\n")
PY

"$BACKEND" validate >/dev/null
if [ -f "$MIRROR" ]; then python3 "$MIRROR" >/dev/null; fi
log_success "Applied $preset_name to '$id' (models.d + models-preset.ini)"
echo "  Temperature:    $temp"
echo "  Top-K:          $top_k"
echo "  Top-P:          $top_p"
echo "  Repeat Penalty: $repeat_penalty"
echo
log_info "Reload the model (llm_unload, then next request) for changes to take effect"
