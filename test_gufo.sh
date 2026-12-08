#!/bin/bash
# End-to-end test of the separate llama-swap+Gufo stack on :1234.
# Safe only when llama-server (:1234) has no model loaded.
set -u
BASE=http://127.0.0.1:1234
KEY=$("$HOME/AI/llama-swap/first-api-key.sh")
MODEL="${1:-qwen38-27b-q8}"

echo "== llama-swap :1234 loaded models (should be empty) =="
curl -s -H "Authorization: Bearer $KEY" http://127.0.0.1:1234/v1/models 2>/dev/null \
 | python3 -c "import sys,json;d=json.load(sys.stdin);print([m['id'] for m in d.get('data',[]) if isinstance(m.get('status'),dict) and m['status'].get('value')=='loaded'])" 2>/dev/null || true

echo "== triggering $MODEL via llama-swap (cold load; wait) =="
time curl --max-time 900 -s -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  "$BASE/v1/chat/completions" \
  -d "{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with the single word: ready\"}],\"max_tokens\":16}" \
 | python3 -c "import sys,json
try:
 d=json.load(sys.stdin)
 print('content:', d['choices'][0]['message'].get('content'))
 print('timings:', d.get('timings'))
except Exception as e:
 print('parse error:', e)"

echo "== running =="; curl -s -H "Authorization: Bearer $KEY" "$BASE/running"; echo
echo "== podman containers =="; podman ps --format '{{.Names}}  {{.Status}}'
