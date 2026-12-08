Downloaded engine binaries live here but are **not committed** (see `.gitignore`).

`~/AI/llama-swap/engines/llamacpp/bin` contains the Lemonade ROCm
`llama-server` executable and its bundled ROCm libraries. Create it with:

```bash
~/AI/llama-swap/install-llama-server.sh
# or update it with:
~/AI/llama-swap/update-llamacpp.sh
```

The `models.d/*.yaml` entries point at this directory and at
`~/AI/llama-swap/models-audio` for the voxtral weights.
