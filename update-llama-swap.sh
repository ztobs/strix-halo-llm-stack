#!/bin/bash
# Update the llama-swap binary safely: backup, checksum, config validation,
# health check, automatic rollback.
set -euo pipefail
BASE="$HOME/AI/llama-swap"
BIN="$BASE/bin/llama-swap"
CFG="$BASE/config.yaml"
DIR="$BASE/models.d"
SERVICE="llama-swap.service"
PORT=1234
REPO="mostlygeek/llama-swap"
die(){ echo "error: $*" >&2; exit 1; }
current_tag(){ "$BIN" -version 2>/dev/null | sed -n 's/^version: \(v[0-9][0-9]*\).*/\1/p' | head -1; }
latest_tag(){
  curl -fsSL --max-time 25 "https://api.github.com/repos/$REPO/releases/latest" \
    | python3 -c 'import sys,json; print(json.load(sys.stdin)["tag_name"])'
}
norm_tag(){ case "$1" in v*) echo "$1";; *) echo "v$1";; esac; }
wait_health(){
  local i
  for i in $(seq 1 30); do
    if curl -sf "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  return 1
}
fetch_release(){ # TAG -> prints extracted binary path
  local tag="$1" ver="${1#v}" tmp tar sums expected actual
  tmp=$(mktemp -d)
  tar="$tmp/llama-swap_${ver}_linux_amd64.tar.gz"
  sums="$tmp/sums.txt"
  curl -fsSL --max-time 180 -o "$tar" \
    "https://github.com/$REPO/releases/download/$tag/llama-swap_${ver}_linux_amd64.tar.gz" \
    || { rm -rf "$tmp"; die "download failed for $tag"; }
  curl -fsSL --max-time 60 -o "$sums" \
    "https://github.com/$REPO/releases/download/$tag/llama-swap_${ver}_checksums.txt" \
    || { rm -rf "$tmp"; die "checksums download failed"; }
  expected=$(awk -v f="llama-swap_${ver}_linux_amd64.tar.gz" '$2==f{print $1}' "$sums" | head -1)
  [ -n "$expected" ] || { rm -rf "$tmp"; die "checksum for asset not found"; }
  actual=$(sha256sum "$tar" | awk '{print $1}')
  [ "$actual" = "$expected" ] || { rm -rf "$tmp"; die "checksum mismatch"; }
  tar -xzf "$tar" -C "$tmp" llama-swap || { rm -rf "$tmp"; die "extract failed"; }
  chmod 0755 "$tmp/llama-swap"
  echo "$tmp/llama-swap"
}
check(){
  local c l
  c=$(current_tag); l=$(latest_tag)
  echo "installed: ${c:-unknown}"
  echo "latest:    $l"
  if [ "$c" = "$l" ]; then echo "up to date"; else echo "update available: $c -> $l"; fi
}
rollback(){
  local bak ver
  bak=$(ls -1t "$BASE"/bin/llama-swap.bak-* 2>/dev/null | head -1 || true)
  [ -n "$bak" ] || die "no backup found in $BASE/bin"
  echo "rolling back to $(basename "$bak")"
  systemctl --user stop "$SERVICE" || true
  cp -p "$bak" "$BIN"
  systemctl --user start "$SERVICE"
  wait_health || die "health check failed after rollback"
  ver=$("$BIN" -version | sed -n 's/^version: \([^,]*\).*/\1/p')
  echo "rolled back to $ver"
}
update(){
  local tag="${1:-$(latest_tag)}" ver bin old bak
  tag=$(norm_tag "$tag")
  [ "$tag" != "$(current_tag)" ] || { echo "already on $tag"; return 0; }
  echo "fetching $tag ..."
  bin=$(fetch_release "$tag")
  echo "validating config with $tag ..."
  "$bin" -config "$CFG" -config-dir "$DIR" -validate \
    || { rm -rf "$(dirname "$bin")"; die "$tag rejects the current config; not installing"; }
  old=$(current_tag)
  systemctl --user stop "$SERVICE" || true
  bak="$BASE/bin/llama-swap.bak-${old}-$(date +%Y%m%d-%H%M%S)"
  cp -p "$BIN" "$bak"
  install -m 0755 "$bin" "$BIN"
  rm -rf "$(dirname "$bin")"
  systemctl --user start "$SERVICE"
  if ! wait_health; then
    echo "new binary did not become healthy; rolling back" >&2
    systemctl --user stop "$SERVICE" || true
    cp -p "$bak" "$BIN"
    systemctl --user start "$SERVICE"
    wait_health || true
    die "rolled back to $old"
  fi
  echo "updated: $old -> $("$BIN" -version | sed -n 's/^version: \([^,]*\).*/\1/p')"
  ls -1t "$BASE"/bin/llama-swap.bak-* 2>/dev/null | tail -n +4 | xargs -r rm -f
}
case "${1:-}" in
  --check|check) check;;
  --rollback|rollback) rollback;;
  --dry-run|dry-run)
    t=$(latest_tag); b=$(fetch_release "$t")
    "$b" -config "$CFG" -config-dir "$DIR" -validate
    echo "dry run OK: $t validates; not installed"
    rm -rf "$(dirname "$b")";;
  --to) shift; update "${1:-}";;
  ""|--update|update) update;;
  -h|--help|help) cat <<'EOF'
update-llama-swap.sh [--check | --dry-run | --to vNNN | --rollback]
  (no args)   update to the latest GitHub release
  --check     compare installed vs latest
  --dry-run   download+verify+validate, do not install
  --to vNNN   install a specific release
  --rollback  restore the newest bin/llama-swap.bak-* and restart
config is validated by the NEW binary before swapping; health failure rolls back.
EOF
  ;;
  *) die "unknown option $1 (try --help)";;
esac
