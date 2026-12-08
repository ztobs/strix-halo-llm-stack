#!/bin/bash
KEY=$("$HOME/AI/llama-swap/first-api-key.sh")
BASE="${1:-http://127.0.0.1:1234}"
curl -s -X POST -H "Authorization: Bearer $KEY" "$BASE/api/models/unload"; echo
