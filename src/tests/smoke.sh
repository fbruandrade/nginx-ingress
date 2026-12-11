#!/usr/bin/env bash
# Smoke test em runtime da imagem do controller (sem cluster). Uso: tests/smoke.sh [imagem]
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMG="${1:-local/ingress-nginx-controller:v1.15.1-nginx1.30.9-r1}"
PLAT="${PLATFORM:-linux/amd64}"
TMP="$(mktemp -d)"; NAME="smoke-$$"
trap 'docker rm -f "$NAME" >/dev/null 2>&1; rm -rf "$TMP"' EXIT
cp "$HERE/smoke/nginx-smoke.conf" "$HERE/smoke/test.js" "$TMP/"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=smoke.local" -keyout "$TMP/tls.key" -out "$TMP/tls.crt" 2>/dev/null
chmod 644 "$TMP"/*
pass=0; fail=0
ok()  { echo "  [OK]    $1"; pass=$((pass+1)); }
bad() { echo "  [FALHA] $1  -> $2"; fail=$((fail+1)); }

echo "== nginx -t com todos os módulos"
out="$(docker run --rm --platform "$PLAT" --entrypoint nginx -v "$TMP":/smoke:ro "$IMG" -t -c /smoke/nginx-smoke.conf 2>&1)"
if grep -q "test is successful" <<<"$out"; then ok "config válida e módulos carregam (ABI ok)"; else bad "nginx -t" "$out"; echo "$out" | tail -15; exit 1; fi

docker run -d --name "$NAME" --platform "$PLAT" --entrypoint nginx -v "$TMP":/smoke:ro \
  -p 18080:8080 -p 18443:8443 -p 18444:8444 "$IMG" -c /smoke/nginx-smoke.conf >/dev/null
for _ in $(seq 1 20); do curl -s -o /dev/null http://127.0.0.1:18080/health && break; sleep 1; done

echo "== runtime"
[[ "$(curl -s http://127.0.0.1:18080/health)" == "ok" ]] && ok "HTTP/1.1" || bad "HTTP/1.1" "sem resposta"
v="$(curl -sk --http2 -o /dev/null -w '%{http_version}' https://127.0.0.1:18443/health)"
[[ "$v" == "2" ]] && ok "HTTP/2 sobre TLS (versão=$v)" || bad "HTTP/2" "versão=$v"
for t in tls1_3 tls1_2; do
  r="$(docker exec "$NAME" sh -c "echo | openssl s_client -connect 127.0.0.1:8443 -$t 2>&1" | grep -E 'Protocol *:|New, ' | head -1)"
  [[ "$r" == *"TLSv1"* ]] && ok "$t ($r)" || bad "$t" "handshake falhou"
done
lua="$(curl -s http://127.0.0.1:18080/lua)"
if [[ -n "$lua" ]] && ! grep -qv '=ok$' <<<"$lua"; then ok "Lua do controller (util, lua_ingress, configuration, balancer, monitor)"; else bad "Lua" "$lua"; fi
[[ "$(curl -s http://127.0.0.1:18080/njs)" == "njs-ok" ]] && ok "njs" || bad "njs" "sem resposta"
grep -qi '^content-encoding: br' <<<"$(curl -s -D- -o /dev/null -H 'Accept-Encoding: br' http://127.0.0.1:18080/br)" && ok "brotli" || bad "brotli" "sem content-encoding: br"
grep -qi '^x-smoke: headers-more' <<<"$(curl -s -D- -o /dev/null http://127.0.0.1:18080/health)" && ok "headers-more" || bad "headers-more" "header ausente"
[[ "$(curl -s -o /dev/null -w '%{http_code}' 'http://127.0.0.1:18080/waf?attack=evil')" == "403" ]] && ok "ModSecurity bloqueia (403)" || bad "ModSecurity" "não bloqueou"
[[ "$(curl -s -o /dev/null -w '%{http_code}' 'http://127.0.0.1:18080/waf?attack=ok')" == "200" ]] && ok "ModSecurity permite tráfego legítimo" || bad "ModSecurity" "falso positivo"
pp="$(curl -s --haproxy-protocol http://127.0.0.1:18444/)"
[[ -n "$pp" && "$pp" != *"<html"* ]] && ok "proxy-protocol (resposta: $pp)" || bad "proxy-protocol" "$pp"

echo "== estabilidade"
sleep 2
st="$(docker inspect -f '{{.State.Status}}' "$NAME")"
[[ "$st" == "running" ]] && ok "processo estável (status=$st)" || bad "estabilidade" "status=$st"
docker logs "$NAME" 2>&1 | grep -E "emerg|alert|crit|segfault|signal" | head -5 | sed 's/^/    log: /'
echo; echo "Resultado: $pass ok, $fail falha(s)"
[[ $fail -eq 0 ]]
