#!/bin/bash
# Update the Gufo container image safely: record rollback state, pull, rebuild
# installed extensions, refresh pinned model files, verify.
set -euo pipefail
BASE="$HOME/AI/llama-swap"
GUFO_DATA="$HOME/gufo-data"
IMAGE="ghcr.io/gufo-org/toolboxes/gufo-runtime"
IMAGE_REPO="gufo-org/toolboxes/gufo-runtime"
TAG="latest"
REF="$IMAGE:$TAG"
STATE="$GUFO_DATA/.last-good-image"
die(){ echo "error: $*" >&2; exit 1; }
podman_gufo(){ podman run --rm --network host --userns=keep-id:uid=1000,gid=1000 --group-add keep-groups \
  --device /dev/kfd --device /dev/dri --device /dev/accel/accel0 --ulimit memlock=-1 \
  --security-opt seccomp=unconfined --security-opt label=disable \
  -v "$HOME/.lmstudio/models:/models:ro" -v "$GUFO_DATA:/home/gufo/.local/share/gufo" \
  -v "$HOME/.cache/gufo-swap:/cache" "$REF" "$@"; }
local_digest(){ podman image inspect "$REF" --format '{{.Digest}}' 2>/dev/null || true; }
local_id(){ podman image inspect "$REF" --format '{{.Id}}' 2>/dev/null || true; }
remote_digest(){
  local tok
  tok=$(curl -fsSL --max-time 25 "https://ghcr.io/token?scope=repository:${IMAGE_REPO}:pull" \
        | python3 -c 'import sys,json;print(json.load(sys.stdin).get("token",""))') || true
  [ -n "$tok" ] || return 1
  curl -fsSI --max-time 25 -H "Authorization: Bearer $tok" \
    -H "Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json" \
    "https://ghcr.io/v2/${IMAGE_REPO}/manifests/${TAG}" \
    | awk -F': ' 'tolower($1)=="docker-content-digest"{gsub("\r","",$2);print $2}' | head -1
}
check(){
  local ld rd
  ld=$(local_digest); rd=$(remote_digest || true)
  echo "installed: $(podman_gufo gufo --version 2>/dev/null | head -1 || true)"
  echo "local:     ${ld:-none}"
  echo "remote:    ${rd:-unknown}"
  if [ -n "$ld" ] && [ "$ld" = "$rd" ]; then echo "up to date"; else echo "update available"; fi
}
save_state(){
  printf '%s\n%s\n%s\n' "$1" "$2" "$(date -Is)" > "$STATE"
}
backup_meta(){
  local f
  for f in "$GUFO_DATA/models/installed.json" "$GUFO_DATA/extensions/installed.json"; do
    [ -f "$f" ] && cp -p "$f" "$f.bak-update"
  done
}
extensions_installed(){
  podman_gufo gufo extension list --json 2>/dev/null | grep -q '"installed":true'
}
post_update(){
  "$BASE/unload.sh" >/dev/null 2>&1 || true
  echo "new image: $(podman_gufo gufo --version 2>/dev/null | head -1 || true)"
  if extensions_installed; then
    echo "rebuilding installed extensions against the new API ..."
    podman_gufo gufo extension update || echo "warning: extension update failed; use llm_extensions (menu 15)"
  fi
  echo "refreshing pinned model files ..."
  podman_gufo gufo model update || echo "warning: model update failed; run 'gufo model update' later"
  podman_gufo gufo diagnose --section extensions >/dev/null 2>&1 || echo "warning: extension diagnose failed"
}
update(){
  local old_id old_dig rem new_dig
  old_id=$(local_id); old_dig=$(local_digest)
  rem=$(remote_digest || true)
  [ -n "$old_id" ] || die "no local $REF (pull it first)"
  [ -n "$rem" ] || die "could not query the registry"
  if [ "$old_dig" = "$rem" ]; then echo "already up to date (${old_dig})"; return 0; fi
  echo "update available: ${old_dig} -> ${rem}"
  echo "saving rollback state ..."
  save_state "$old_id" "$old_dig"
  backup_meta
  echo "pulling $REF ..."
  podman pull "$REF"
  new_dig=$(local_digest)
  post_update
  echo "updated: ${old_dig} -> ${new_dig}"
  echo "rollback: gufo_update --rollback (while the old image is still present; do not prune yet)"
}
rollback(){
  [ -f "$STATE" ] || die "no rollback state ($STATE)"
  local id dig ts
  { read -r id; read -r dig; read -r ts; } < "$STATE"
  [ -n "$id" ] || die "rollback state is incomplete"
  podman image exists "$id" || die "old image $id is gone (it was pruned); cannot roll back"
  echo "retagging $id ($dig) as $REF"
  podman tag "$id" "$REF"
  "$BASE/unload.sh" >/dev/null 2>&1 || true
  echo "rolled back: $(podman_gufo gufo --version 2>/dev/null | head -1 || true)"
}
case "${1:-}" in
  --check|check) check;;
  --rollback|rollback) rollback;;
  ""|--update|update) update;;
  -h|--help|help) cat <<'EOF'
update-gufo.sh [--check | --rollback]
  (no args)   pull latest, rebuild installed extensions, refresh model pins
  --check     compare local image digest with registry :latest
  --rollback  retag the previously recorded image as :latest
notes:
  - old images stay available until `podman image prune`; do not prune until validated.
  - extensions are rebuilt against the new extension API; models may be re-pinned.
  - to pin a version instead of tracking :latest, edit the ${gufo} macro in
    ~/AI/llama-swap/config.yaml to ghcr.io/gufo-org/toolboxes/gufo-runtime:0.40.0
EOF
  ;;
  *) die "unknown option $1 (try --help)";;
esac
