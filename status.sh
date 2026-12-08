#!/bin/bash
BASE=http://127.0.0.1:1234
KEY=$("$HOME/AI/llama-swap/first-api-key.sh")
echo "== health =="
curl -s "$BASE/health"; echo
echo "== configured models =="
curl -s -H "Authorization: Bearer $KEY" "$BASE/v1/models" \
 | python3 -c "import sys,json; d=json.load(sys.stdin); [print(' ',m['id']) for m in d.get('data',[])]" 2>/dev/null || echo "  (no response)"
echo "== running / loaded =="
curl -s -H "Authorization: Bearer $KEY" "$BASE/running" 2>/dev/null | python3 -m json.tool 2>/dev/null || echo "  (none / endpoint not available)"
