#!/bin/bash
# Manage installed Gufo extensions: list, remove, disable, enable, update.
# Disable is implemented as unregister (installed.json) + move the built module
# out of the discovery store, so Gufo no longer loads it. Enable reverses both.
set -euo pipefail
GUFO_DATA="$HOME/gufo-data"
STORE="$GUFO_DATA/extensions"
DIS="$GUFO_DATA/extensions.disabled"
GUFO_IMAGE="ghcr.io/gufo-org/toolboxes/gufo-runtime:latest"
die(){ echo "error: $*" >&2; exit 1; }
podman_gufo(){ podman run --rm --network host --userns=keep-id:uid=1000,gid=1000 --group-add keep-groups \
  --device /dev/kfd --device /dev/dri --device /dev/accel/accel0 --ulimit memlock=-1 \
  --security-opt seccomp=unconfined --security-opt label=disable \
  -v "$HOME/.lmstudio/models:/models:ro" -v "$GUFO_DATA:/home/gufo/.local/share/gufo" \
  -v "$HOME/.cache/gufo-swap:/cache" "$GUFO_IMAGE" "$@"; }
jget(){ podman_gufo gufo extension list --json 2>/dev/null; }

usage(){ cat <<'EOF'
gufo_extensions list
gufo_extensions remove <name>      # uninstall (deletes the built module)
gufo_extensions disable <name>     # keep files, stop Gufo loading it
gufo_extensions enable <name>
gufo_extensions update [name...]
notes: only installed extensions can be removed/disabled; built-ins are compiled in.
       changes affect the next model load (run llm_unload or reload the model).
EOF
}

cmd_list(){
  local j jt; j=$(jget) || die "could not query extensions"
  [ -n "$j" ] || die "could not query extensions"
  jt=$(mktemp); printf '%s' "$j" > "$jt"
  python3 - "$jt" "$DIS" <<'PY'
import sys, json, os, glob
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    raise SystemExit("could not parse extension list")
dis = sys.argv[2]
inst = [e for e in d.get("extensions", []) if e.get("installed")]
built = [e for e in d.get("extensions", []) if e.get("builtin")]
print("INSTALLED:")
if inst:
    for e in inst:
        print(f"  {e['name']:<26} {e.get('version',''):<10} {e.get('status','')}")
else:
    print("  (none)")
print("DISABLED:")
entries = sorted(glob.glob(os.path.join(dis, "*.entry.json")))
if entries:
    for p in entries:
        print("  " + os.path.basename(p)[:-len(".entry.json")])
else:
    print("  (none)")
print("BUILT-IN (cannot disable/remove):")
for e in built:
    print(f"  {e['name']:<26} {e.get('version','')}")
PY
  rm -f "$jt"
}

cmd_remove(){
  local name="${1:-}"; [ -n "$name" ] || die "name required"
  local j jt; j=$(jget) || die "could not query extensions"
  jt=$(mktemp); printf '%s' "$j" > "$jt"
  python3 - "$jt" "$name" <<'PY' || { rm -f "$jt"; exit 1; }
import sys, json
d = json.load(open(sys.argv[1]))
name = sys.argv[2]
e = next((x for x in d.get("extensions", []) if x["name"] == name), None)
if not e:
    print(f"unknown extension: {name}"); sys.exit(1)
if e.get("builtin"):
    print(f"{name} is built-in and cannot be removed"); sys.exit(1)
if not e.get("installed"):
    print(f"{name} is not installed"); sys.exit(1)
PY
  rm -f "$jt"
  podman_gufo gufo extension remove "$name"
}

cmd_disable(){
  local name="${1:-}"; [ -n "$name" ] || die "name required"
  [ -d "$STORE/$name" ] || die "not installed: $name"
  mkdir -p "$DIS"
  python3 - "$STORE/installed.json" "$DIS" "$name" <<'PY'
import sys, json, os, shutil
reg, dis, name = sys.argv[1:4]
d = json.load(open(reg))
e = next((x for x in d.get("extensions", []) if x["name"] == name), None)
if not e:
    print(f"not registered: {name}"); sys.exit(1)
shutil.copy2(reg, reg + ".bak")
open(os.path.join(dis, name + ".entry.json"), "w").write(json.dumps(e, separators=(",", ":")))
d["extensions"] = [x for x in d.get("extensions", []) if x["name"] != name]
open(reg, "w").write(json.dumps(d, separators=(",", ":")))
PY
  if ! mv "$STORE/$name" "$DIS/$name"; then
    cp "$STORE/installed.json.bak" "$STORE/installed.json"
    die "could not move $name; registration restored"
  fi
  echo "disabled '$name' (files kept in $DIS/$name)"
}

cmd_enable(){
  local name="${1:-}"; [ -n "$name" ] || die "name required"
  [ -d "$DIS/$name" ] || die "not disabled: $name"
  [ -f "$DIS/$name.entry.json" ] || die "missing registration snapshot: $DIS/$name.entry.json"
  if [ -e "$STORE/$name" ]; then die "$STORE/$name already exists"; fi
  mkdir -p "$STORE"
  mv "$DIS/$name" "$STORE/$name"
  if ! python3 - "$STORE/installed.json" "$DIS/$name.entry.json" <<'PY'
import sys, json, os, shutil
reg, snap = sys.argv[1:3]
e = json.load(open(snap))
if os.path.exists(reg):
    d = json.load(open(reg))
else:
    d = {"schema": 1, "extensions": []}
shutil.copy2(reg, reg + ".bak") if os.path.exists(reg) else None
d.setdefault("extensions", [])
d["extensions"] = [x for x in d["extensions"] if x.get("name") != e["name"]] + [e]
open(reg, "w").write(json.dumps(d, separators=(",", ":")))
PY
  then
    mv "$STORE/$name" "$DIS/$name"
    die "could not register $name; files moved back"
  fi
  rm -f "$DIS/$name.entry.json"
  echo "enabled '$name'"
}

cmd_update(){ podman_gufo gufo extension update "$@"; }

case "${1:-}" in
  list|ls) shift; cmd_list;;
  remove|rm) shift; cmd_remove "$@";;
  disable) shift; cmd_disable "$@";;
  enable) shift; cmd_enable "$@";;
  update) shift; cmd_update "$@";;
  *) usage;;
esac
