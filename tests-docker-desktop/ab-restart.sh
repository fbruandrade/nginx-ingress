#!/usr/bin/env bash
# A/B: rollout restart do controller medindo falhas do cliente de carga (app-teste/carga)
set -u
k() { kubectl --context docker-desktop "$@"; }
D=deploy/ingress-ingress-nginx-controller
label="$1"; t0=$(date +%s)
k -n ingress rollout restart $D >/dev/null
k -n ingress rollout status $D --timeout=300s >/dev/null
until [ -z "$(k -n ingress get pods -o jsonpath='{.items[?(@.metadata.deletionTimestamp)].metadata.name}')" ]; do sleep 2; done
sleep 5; s=$(( $(date +%s)-t0+3 ))
echo "== $label (${s}s) imagem: $(k -n ingress get pods -o jsonpath='{.items[0].spec.containers[0].image}' | cut -d@ -f1)"
k -n app-teste logs deploy/carga --since=${s}s | awk '{print $2" "$3}' | sort | uniq -c
k -n app-teste logs deploy/carga --since=${s}s | grep -v ' 200 ' | head -3
