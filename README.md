# llama-swap for Strix Halo

Unified local inference for **AMD Strix Halo (`gfx1151`)**, using
[llama-swap](https://github.com/mostlygeek/llama-swap) as a single front end for two engines:

- **llama.cpp** — Lemonade ROCm builds (`llama-server` + bundled ROCm libraries)
- **Gufo** — Podman-based Gufo runtime with Loom packages and extensions

Both engines share one OpenAI-compatible endpoint on `:1234`, one API-key list, one model catalog
(`models.d/*.yaml`), and load **one model at a time**. A menu-driven TUI covers model setup, keys,
Gufo extensions and updates.

- **Repo**: <https://github.com/ztobs/strix-halo-llm-stack>
- **Current stack**: llama-swap v280 · llama.cpp Lemonade b1401 (build 13069) · Gufo 0.40.0

## Contents

- [Hardware](#hardware)
- [Architecture](#architecture)
- [Layout](#layout)
- [Quick start](#quick-start)
- [Configuration](#configuration)
- [Model catalog](#model-catalog)
- [Config TUI](#config-tui)
- [Gufo models and extensions](#gufo-models-and-extensions)
- [Updating](#updating)
- [Security](#security)
- [Credits](#credits)

## Hardware

| | |
|---|---|
| APU | AMD Ryzen AI Max+ 395 |
| GPU | Radeon 8060S (`gfx1151`) |
| Memory | 128 GB unified LPDDR5X (GTT up to ~124 GiB) |
| NPU | XDNA (`amdxdna`, `/dev/accel/accel0`) |
| OS | Fedora Linux, btrfs |
| Runtime | Podman (rootless), bundled ROCm in the Lemonade build |

## Architecture

```
client ──HTTPS──▶ reverse proxy ──▶ llama-swap :1234
                                      │  API keys, one model, TTL, hot reload
                                      ├── llama-server (Lemonade ROCm)
                                      │     models.d/*.yaml
                                      └── podman run gufo serve
                                            ~/.lmstudio/models mounted as /models
```

- llama-swap owns `:1234` and starts a child process/container per request.
- Gufo entries use the `${gufo}` Podman macro and `checkEndpoint: /ready`.
- llama.cpp entries run `engines/llamacpp/bin/llama-server` with a ROCm `env:` block.
- `ttl: 900` unloads idle models; only one model is resident across both engines.

## Layout

```
.
├── bin/llama-swap          # router binary (gitignored)
├── README.md
├── config.example.yaml      # copy to config.yaml (never committed)
├── models.d/                # one YAML per model (Gufo + llama.cpp)
├── models-preset.ini        # derived mirror of models.d
├── swap_config_tui.sh       # llm_config TUI
├── swap_config.sh           # non-interactive backend
├── first-api-key.sh         # reads the first key from config.yaml
├── status.sh, unload.sh, test_gufo.sh
├── gufo_extensions.sh
├── update-llama-swap.sh, update-gufo.sh, update-llamacpp.sh, update-check.py
├── install-llama-server.sh
├── systemd/llama-swap.service
├── shell/aliases.sh
└── engines/README.md        # binary directory (gitignored)
```

Binaries, model weights, `config.yaml` and runtime backups are intentionally ignored.

## Quick start

```bash
# 1. Clone directly as the active stack
git clone https://github.com/ztobs/strix-halo-llm-stack.git ~/AI/llama-swap

# 2. Install the llama-swap router binary (not committed)
mkdir -p ~/AI/llama-swap/bin
# download the linux_amd64 tarball from
# https://github.com/mostlygeek/llama-swap/releases
tar -xzf llama-swap_<ver>_linux_amd64.tar.gz -C /tmp
install -m755 /tmp/llama-swap ~/AI/llama-swap/bin/llama-swap

# 3. Install the llama.cpp engine (downloads ~700 MB + ROCm libs)
~/AI/llama-swap/install-llama-server.sh

# 4. Configure
cp ~/AI/llama-swap/config.example.yaml ~/AI/llama-swap/config.yaml
chmod 600 ~/AI/llama-swap/config.yaml
$EDITOR ~/AI/llama-swap/config.yaml     # API keys, paths

# 5. Install the user service
mkdir -p ~/.config/systemd/user
cp ~/AI/llama-swap/systemd/llama-swap.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now llama-swap.service

# 6. Models
#    Place GGUFs under ~/.lmstudio/models (Gufo mounts it as /models).
podman pull ghcr.io/gufo-org/toolboxes/gufo-runtime:latest

# 7. Optional shell aliases
echo 'source ~/AI/llama-swap/shell/aliases.sh' >> ~/.bashrc

API: `http://127.0.0.1:1234/v1` with `Authorization: Bearer <key>`.

## Configuration

- `config.yaml` — llama-swap globals, inline `apiKeys`, `${gufo}` Podman macro.
- `models.d/*.yaml` — authoritative model definitions; hot-reloaded by `-watch-config`.
- `config.yaml` is the **only** API-key source. `first-api-key.sh` extracts the first key for
  helper scripts; there is no `api-keys` mirror.
- `models-preset.ini` is rebuilt from `models.d`; edit YAML, not the preset.

> **Absolute paths:** llama-swap launches commands without a shell and does not expand
> `~`/`$HOME` in `cmd`, `--model`, `env:` or the `${gufo}` macro. Model YAML and
> `config.example.yaml` therefore use absolute `/home/donztobs/...` paths; adjust them if your
> home directory differs. The helper scripts, systemd unit and aliases use `$HOME`/`%h`
> wherever possible.

## Model catalog

| ID | Engine | Spec | Ctx | Quant / source | Notes |
|---|---|---|---|---|---|
| `gpt-oss-120b` | llama.cpp | ngram-simple | 100k | MXFP4 | OpenAI gpt-oss |
| `Qwen3.8-27B-UD-Q8_K_XL` | llama.cpp | draft-mtp | 256k | UD-Q8_K_XL | vision (F16 mmproj) |
| `Qwen3.8-Flash-Next-GSQ-RCO-abliterated` | llama.cpp | draft-mtp | 64k | IQ3_S | vision, MTP drafter |
| `OpenJev-Q8_0` | llama.cpp | none | 64k | Q8_0 | **decision model** (`/v1/systemone`) |
| `voxtral-realtime` | llama.cpp | none | 8k | Q4_K_M | **realtime ASR** (audio) |
| `LFM3-Audio-2B` | llama.cpp | none | 32k | Q8_0 | audio/vision |
| `LFM3-Omni-2B` | llama.cpp | none | 32k | Q8_0 | omni |
| `inkling-2-mini` | Gufo | dflash2 | 128k | UD-Q4_K_XL | BF16 vision projector |
| `qwen-flash-next` | Gufo | dflash2 | 32k | UD-Q4_K_XL | ~104 GB |
| `qwen38-27b-q4` | Gufo | dflash2 | 128k | UD-Q4_K_XL | |
| `qwen38-27b-q8` | Gufo | dflash2 | 128k | UD-Q8_K_XL | |
| `qwen4-35b-a3b` | Gufo | mtp | 32k | UD-Q4_K_XL | built-in MTP head |

GGUFs live under `~/.lmstudio/models`; Gufo mounts that directory as `/models`.
`models-audio/` holds the voxtral text model + projector.

### Engine rules

- **Gufo** accepts its documented quants (`UD-Q4_K_XL`, `UD-Q8_K_XL`, …). `Q4_0` and `IQ*` are
  rejected — use those on llama.cpp entries. Vision requires a **BF16** `mmproj`.
- **llama.cpp** entries use the Lemonade ROCm build in `engines/llamacpp/bin` and set
  `LD_LIBRARY_PATH` to that directory.
- Spec policy used here:
  - Qwen4 35B-A3B → built-in **MTP**
  - Qwen3.8 27B / Flash-Next / Inkling → **DFlash2** with the matching drafter
  - gpt-oss → `ngram-simple`
  - decision/audio models → `none`

### Endpoints

- Chat: `POST /v1/chat/completions` with `"model": "<id>"`.
- OpenJev: `POST /v1/systemone` with `state` + `questions` (choice/score/noul). It has no chat/text
  generation head and returns 501 for chat.
- Voxtral: realtime-only. HTTP `/v1/audio/transcriptions` returns 501 on an API-key server; use
  `/v1/realtime` or `llama-mtmd-cli` for offline transcription.

### Indicative performance

Measured on this host, one model loaded:

| Model | Throughput |
|---|---|
| Qwen3.8 Flash-Next (Gufo) | ~110 t/s |
| Qwen4 35B-A3B (Gufo, MTP) | ~91 t/s |
| Inkling 2 Mini (Gufo) | ~97–101 t/s |
| Qwen3.8 27B Q4 (Gufo, DFlash2) | ~60 t/s |
| Qwen3.8 27B Q8 (Gufo, DFlash2) | ~36 t/s |

Numbers vary with context, sampling and co-resident load.

## Config TUI

```
[1]  List models                 [9]  Rebuild preset from YAML
[2]  Add model                   [10] Status
[3]  Edit / rename / model path  [11] Loom packages
[4]  Duplicate                   [12] Gufo extension registry
[5]  Enable / disable            [13] Installed Gufo models
[6]  Delete                      [14] Import preset -> YAML
[7]  Manage API keys             [15] Installed Gufo extensions
[8]  Validate config             [16] Updates (llama-swap / llama.cpp / Gufo)
```

Adding models:

- **Gufo**: `[m]` GGUF, `[l]` browse/install a `loom-fun/*` package, `[r]` installed model ID /
  Loom repo / extension model ID.
- **llama.cpp**: pick a GGUF, then choose spec, draft, mmproj and tuning.

CLI:

```bash
llm_swap_config_cli add <id> --engine gufo --model <gguf|loom-repo> \
  [--ctx N] [--sessions N] [--spec dflash2|mtp|dspark] [--draft PATH] [--mmproj PATH]

llm_swap_config_cli add <id> --engine llamacpp --model <path> \
  [--ctx N] [--threads N] [--cache-reuse N] [--cache-ram N] \
  [--spec ngram-simple|draft-mtp|draft-dflash|...] [--draft PATH] [--mmproj PATH]
```

Every write is validated; llama.cpp entries rebuild `models-preset.ini` automatically.

## Gufo models and extensions

Gufo extensions are modules built against the installed Gufo extension API. They can contribute
**models** and/or **engine capabilities** (drafting, vision, tools, image providers).

| | Loom package | Gufo extension |
|---|---|---|
| Source | `loom-fun/*` on Hugging Face | reviewed Gufo extension registry |
| Install | `gufo model install loom-fun/<name>` | `gufo extension install <name>` |
| Adds | a model (package defines decoding/vision) | models and/or providers |
| TUI | Add → Gufo → `[l]`, or `[11]` | `[12]`, manage in `[15]` |

Loom packages define their own decoding/vision, so the TUI adds them with `spec=none` and no
external `mmproj`. Extensions that install models expose them in `gufo model list`; add one with
Add → Gufo → `[r]`.

### Registry tags (menu [12])

- `linux vX.Y.Z` — installable on this host
- `installed vX.Y.Z` — already installed
- `NO LINUX` — no reviewed release matches this Linux host / extension API; a local source build
  may still work

Installation compiles the module in the Gufo runtime image and persists it in
`~/gufo-data/extensions`.

### Managing installed extensions

```bash
llm_extensions list
llm_extensions remove <name>      # uninstall (deletes the built module)
llm_extensions disable <name>     # keep files, stop Gufo loading it
llm_extensions enable <name>
llm_extensions update [name...]
```

TUI **[15]** provides the same actions.

Disable = remove the entry from `~/gufo-data/extensions/installed.json` (backup written), move
`extensions/<name>` to `extensions.disabled/<name>`, and save `<name>.entry.json`. Enable reverses
both. Built-ins cannot be disabled/removed. Changes take effect on the next model load
(`llm_unload`).

Gufo updates rebuild installed registry extensions automatically. Disabled extensions are not
registered, so enable them and run `llm_extensions update <name>`. `gufo model update` refreshes
pinned model files after a Gufo upgrade.

## Updating

Three independent components, three helpers. All are also available under TUI **[16] Updates**.

```bash
llm_swap_update --check      # compare installed vs latest GitHub release
llm_swap_update --dry-run    # download, verify sha256, validate config with the new binary
llm_swap_update              # update (backup, validate, health-check, auto-rollback)
llm_swap_update --to v280    # specific release
llm_swap_update --rollback   # restore newest bin/llama-swap.bak-* and restart
```

```bash
llamacpp_update --check      # installed Lemonade tag vs latest
llamacpp_update --dry-run    # download + checksum + GPU smoke test, no install
llamacpp_update              # update (smoke-test, install, health-check, rollback on failure)
llamacpp_update --to b1401   # specific release
llamacpp_update --rollback   # reinstall .last-good-release
```

```bash
gufo_update --check          # local image digest vs registry :latest
gufo_update                  # pull, rebuild installed extensions, refresh model pins
gufo_update --rollback       # retag the previously recorded image
```

Behavior:

- **llama-swap**: verifies sha256, validates the current config with the new binary, backs up
  `bin/llama-swap`, restarts, polls `:1234/health`, rolls back on failure, keeps three backups.
- **llama.cpp**: downloads the Lemonade zip + checksums, extracts to a disk-backed temp dir, stops
  llama-swap, runs the new `llama-server` on the GPU against a small model, then installs. It bumps
  `RELEASE_TAG` in `install-llama-server.sh` and writes `.installed-release`. Rollback re-downloads
  the previous release (~700 MB).
- **Gufo**: records the old image ID/digest, backs up installed JSON metadata, pulls `:latest`,
  unloads models, rebuilds installed extensions, runs `gufo model update` and a diagnose check.
  Do not `podman image prune` until validated.

Check all three at once:

```bash
llm_updates
```

Shows installed vs latest, one aggregated changelog per engine (all pending releases merged and
deduplicated), exact pending counts, and a total. TUI **[16] → [4]** is the same. Counts are
release-level: several Lemonade builds can sit between the installed tag and the latest, even
though the update is one action.
A Gufo digest change without a version bump counts as an image rebuild.

Pinning:

- llama-swap: `llm_swap_update --to vNNN`
- llama.cpp: `llamacpp_update --to bNNNN`, or edit `RELEASE_TAG` in `install-llama-server.sh`
- Gufo: change the `${gufo}` macro in `config.yaml` to a version tag such as
  `ghcr.io/gufo-org/toolboxes/gufo-runtime:0.40.0`

## Security

- `config.yaml` contains API keys: mode 600, never committed (`.gitignore`).
- The llama-swap admin UI and `/api/models/*` are not protected by API keys.
- Bind `:1234` to localhost or terminate auth/TLS at a reverse proxy before exposing it.

## Credits

- [llama-swap](https://github.com/mostlygeek/llama-swap) — unified model router
- [Lemonade SDK / llamacpp-rocm](https://github.com/lemonade-sdk/llamacpp-rocm) — ROCm llama.cpp builds
- [Gufo](https://github.com/gufo-org/gufo) — containerized inference engine and Loom packages
- Model authors and quantizers (OpenAI/gpt-oss, Qwen, Unsloth, LiquidAI, Mistral, ggml-org, SC117, …)
