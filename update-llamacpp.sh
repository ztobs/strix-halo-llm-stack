#!/bin/bash
# Update the Lemonade ROCm llama.cpp build safely: check, download+verify,
# smoke-test the new server on the GPU, install, health-check, rollback.
set -euo pipefail
BASE="$HOME/AI/llama-swap/engines/llamacpp"
BIN="$BASE/bin"
INSTALLER="$HOME/AI/llama-swap/install-llama-server.sh"
STATE="$BASE/.installed-release"
LAST="$BASE/.last-good-release"
SERVICE="llama-swap.service"
PORT=1234
TEST_PORT=5847
REPO="lemonade-sdk/llamacpp-rocm"
MODEL="$HOME/.lmstudio/models/LiquidAI/LFM3-Audio-2B-GGUF/LFM3-Audio-2B-Q8_0.gguf"
die(){ echo "error: $*" >&2; exit 1; }
latest_tag(){
  curl -fsSL --max-time 25 "https://api.github.com/repos/$REPO/releases/latest" \
    | python3 -c 'import sys,json; print(json.load(sys.stdin)["tag_name"])'
}
norm_tag(){ case "$1" in b*) echo "$1";; [0-9]*) echo "b$1";; *) echo "$1";; esac; }
installed_tag(){
  if [ -f "$STATE" ]; then cat "$STATE"; return; fi
  sed -n 's/^RELEASE_TAG="\([^"]*\)".*/\1/p' "$INSTALLER" | head -1
}
current_version(){
  LD_LIBRARY_PATH="$BIN" HSA_OVERRIDE_GFX_VERSION=11.5.1 ROCBLAS_USE_HIPBLASLT=1 \
    "$BIN/llama-server" --version 2>&1 | head -1 || true
}
wait_health(){
  local i
  for i in $(seq 1 40); do
    curl -sf "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}
download_release(){ # TAG -> temp dir path
  local tag="$1" ver="${1#b}" dir url sums expected actual srv
  dir=$(mktemp -d "$BASE/.tmp-update.XXXXXX")
  url="https://github.com/$REPO/releases/download/$tag/llama-$tag-ubuntu-rocm-gfx1151-x64.zip"
  sums="$dir/checksums.txt"
  echo "downloading $tag (this is ~700 MB) ..." >&2
  curl -fL --max-time 900 -o "$dir/llama.zip" "$url" || { rm -rf "$dir"; return 1; }
  curl -fsSL --max-time 60 -o "$sums" "https://github.com/$REPO/releases/download/$tag/checksums.txt" \
    || { rm -rf "$dir"; return 1; }
  expected=$(awk -v f="llama-$tag-ubuntu-rocm-gfx1151-x64.zip" '$2==f{print $1}' "$sums" | head -1)
  [ -n "$expected" ] || { echo "checksum entry not found" >&2; rm -rf "$dir"; return 1; }
  actual=$(sha256sum "$dir/llama.zip" | awk '{print $1}')
  [ "$actual" = "$expected" ] || { echo "checksum mismatch" >&2; rm -rf "$dir"; return 1; }
  unzip -q "$dir/llama.zip" -d "$dir/extracted" || { rm -rf "$dir"; return 1; }
  srv="$dir/extracted/llama-server"
  [ -x "$srv" ] || srv=$(find "$dir/extracted" -type f -name llama-server | head -1)
  [ -n "$srv" ] || { echo "llama-server not found in archive" >&2; rm -rf "$dir"; return 1; }
  chmod +x "$srv"
  echo "$dir"
}
smoke_test(){ # DIR LOG -> 0 if the new server loads a model and answers /health
  local dir="$1" log="$2" pid i srv
  srv="$dir/llama-server"
  [ -x "$srv" ] || srv=$(find "$dir" -maxdepth 3 -type f -name llama-server | head -1)
  [ -n "$srv" ] || return 1
  ( export LD_LIBRARY_PATH="$(dirname "$srv")"
    export HSA_OVERRIDE_GFX_VERSION=11.5.1 ROCBLAS_USE_HIPBLASLT=1
    exec "$srv" --host 127.0.0.1 --port "$TEST_PORT" --model "$MODEL" \
      --ctx-size 2048 --n-gpu-layers 999 --parallel 1 ) >"$log" 2>&1 &
  pid=$!
  for i in $(seq 1 120); do
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    if curl -sf "http://127.0.0.1:$TEST_PORT/health" >/dev/null 2>&1; then
      kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
      return 0
    fi
    sleep 1
  done
  kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
  return 1
}
bump_pin(){ # TAG
  local tag="$1" ts
  ts=$(date +%Y%m%d-%H%M%S)
  cp -p "$INSTALLER" "$INSTALLER.bak-$ts"
  python3 - "$INSTALLER" "$tag" <<'PY'
import re, sys
p, tag = sys.argv[1:3]
s = open(p).read()
s = re.sub(r'^RELEASE_TAG="[^"]*"', f'RELEASE_TAG="{tag}"', s, count=1, flags=re.M)
open(p, "w").write(s)
PY
}
install_tag(){ # TAG -> 0 on success (service must be stopped by caller)
  local tag="$1" dir srv
  dir=$(download_release "$tag") || return 1
  srv="$dir/extracted/llama-server"
  [ -x "$srv" ] || srv=$(find "$dir/extracted" -type f -name llama-server | head -1)
  echo "smoke-testing $tag on the GPU ..."
  if ! smoke_test "$dir/extracted" "$dir/smoke.log"; then
    echo "smoke test failed; last log lines:" >&2
    tail -25 "$dir/smoke.log" >&2 || true
    rm -rf "$dir"
    return 1
  fi
  echo "installing into $BIN ..."
  cp -r "$dir/extracted/." "$BIN/"
  find "$BIN" -maxdepth 1 -type f \( -name "llama-*" -o -name "*.so*" \) -exec chmod +x {} \; 2>/dev/null || true
  chmod +x "$BIN/llama-server"
  echo "$tag" > "$STATE"
  bump_pin "$tag"
  rm -rf "$dir"
  return 0
}
check(){
  local it lt
  it=$(installed_tag); lt=$(latest_tag)
  echo "installed: ${it:-unknown}  ($(current_version))"
  echo "latest:    $lt"
  if [ "$it" = "$lt" ]; then echo "up to date"; else echo "update available: $it -> $lt"; fi
}
dry_run(){
  local tag dir srv ok=0
  tag=$(latest_tag)
  echo "dry run: $tag (installed $(installed_tag))"
  systemctl --user stop "$SERVICE" || true
  if dir=$(download_release "$tag"); then
    if smoke_test "$dir/extracted" "$dir/smoke.log"; then
      echo "smoke test OK: $tag loads a model and answers /health"
    else
      echo "smoke test FAILED:"; tail -25 "$dir/smoke.log" || true; ok=1
    fi
    rm -rf "$dir"
  else ok=1; fi
  systemctl --user start "$SERVICE"
  wait_health || echo "warning: llama-swap did not come back healthy" >&2
  return $ok
}
update(){
  local new="$1" old
  old=$(installed_tag)
  [ -n "$new" ] || new=$(latest_tag)
  [ -n "$new" ] || die "could not determine latest release tag"
  new=$(norm_tag "$new")
  [ "$new" != "$old" ] || { echo "already on $new"; return 0; }
  echo "updating llama.cpp: ${old:-?} -> $new"
  echo "$old" > "$LAST"
  systemctl --user stop "$SERVICE" || true
  if ! install_tag "$new"; then
    systemctl --user start "$SERVICE"
    wait_health || true
    die "update aborted; nothing installed (service restored at $old)"
  fi
  systemctl --user start "$SERVICE"
  if ! wait_health; then
    echo "llama-swap unhealthy after install; rolling back to $old" >&2
    systemctl --user stop "$SERVICE" || true
    install_tag "$old" || die "rollback install failed"
    systemctl --user start "$SERVICE"
    wait_health || true
    die "rolled back to $old"
  fi
  echo "updated: $old -> $new"
  echo "  binary: $(current_version)"
}
rollback(){
  local tag
  [ -f "$LAST" ] || die "no rollback tag recorded ($LAST)"
  tag=$(cat "$LAST"); [ -n "$tag" ] || die "empty rollback tag"
  echo "rolling back to $tag"
  systemctl --user stop "$SERVICE" || true
  if ! install_tag "$tag"; then
    systemctl --user start "$SERVICE"; wait_health || true
    die "rollback failed"
  fi
  systemctl --user start "$SERVICE"
  wait_health || die "rolled back but llama-swap is unhealthy"
  echo "rolled back: $(current_version)"
}
case "${1:-}" in
  --check|check) check;;
  --dry-run|dry-run) dry_run;;
  --rollback|rollback) rollback;;
  --to) shift; update "${1:-}";;
  ""|--update|update) update "";;
  -h|--help|help) cat <<'EOF'
update-llamacpp.sh [--check | --dry-run | --to bNNNN | --rollback]
  (no args)   update to the newest lemonade-sdk/llamacpp-rocm release
  --check     installed tag/version vs latest release
  --dry-run   download+verify and GPU smoke-test, do not install
  --to bNNNN  install a specific release
  --rollback  reinstall the tag recorded in ~/AI/llama-swap/engines/llamacpp/.last-good-release
notes:
  - the new build is tested on gfx1151 (loads a model, answers /health) before install.
  - install bumps RELEASE_TAG in install-llama-server.sh so llm_install stays current.
  - rollback re-downloads the previous release (~700 MB).
EOF
  ;;
  *) die "unknown option $1 (try --help)";;
esac
