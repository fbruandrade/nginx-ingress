#!/usr/bin/env bash
# Testes funcionais do controller no Docker Desktop: webhook de admissão (Go), health (Go) e tráfego (nginx).
# Pré-requisito: app.yaml aplicado e o secret app-tls criado (ver docs/TESTE-DOCKER-DESKTOP.md).
set -uo pipefail
k() { kubectl --context "${CTX:-docker-desktop}" "$@"; }
NS="${NS:-ingress}"; CLASS="${CLASS:-prod}"
SVC="ingress-ingress-nginx-controller.$NS.svc.cluster.local"

echo "== webhook: Ingress com annotation inválida deve ser REJEITADO"
if cat <<EOF | k apply -f - 2>/tmp/webhook.err; then echo "  [FALHA] foi aceito"; k -n app-teste delete ingress invalido >/dev/null; else echo "  [OK] rejeitado: $(grep -o 'admission webhook[^:]*' /tmp/webhook.err | head -1)"; fi
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: invalido
  namespace: app-teste
  annotations:
    nginx.ingress.kubernetes.io/server-snippet: "diretiva_que_nao_existe on;"
spec:
  ingressClassName: $CLASS
  rules: [{host: invalido.teste.local, http: {paths: [{path: /, pathType: Prefix, backend: {service: {name: whoami, port: {number: 80}}}}]}}]
EOF

echo "== webhook: Ingress válido deve ser ACEITO e servido"
cat <<EOF | k apply -f - >/dev/null && echo "  [OK] aceito" || echo "  [FALHA] rejeitado"
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: valido-teste, namespace: app-teste}
spec:
  ingressClassName: $CLASS
  rules: [{host: valido.teste.local, http: {paths: [{path: /, pathType: Prefix, backend: {service: {name: whoami, port: {number: 80}}}}]}}]
EOF
sleep 5

k -n app-teste exec deploy/carga -- sh -c "
IP=\$(getent hosts $SVC | awk '{print \$1}'); R=\"--resolve app.teste.local:443:\$IP --resolve app.teste.local:80:\$IP\"
echo \"== tráfego\"
echo \"  novo Ingress servido: \$(curl -s --resolve valido.teste.local:80:\$IP -o /dev/null -w %{http_code} http://valido.teste.local/)\"
echo \"  HTTP/2 + TLS 1.3:     \$(curl -sk \$R --http2 --tlsv1.3 -o /dev/null -w '%{http_code} h%{http_version}' https://app.teste.local/app/)\"
echo \"  TLS 1.2:              \$(curl -sk \$R --tlsv1.2 --tls-max 1.2 -o /dev/null -w %{http_code} https://app.teste.local/app/)\"
echo \"  TLS 1.1 (recusado):   \$(curl -sk \$R --tlsv1.1 --tls-max 1.1 -o /dev/null -w %{http_code} https://app.teste.local/app/ 2>/dev/null || echo recusado)\"
echo \"  rewrite /app/foo:     \$(curl -sk \$R https://app.teste.local/app/foo | grep -E '^GET')\"
echo \"  http -> https:        \$(curl -s \$R -o /dev/null -w %{http_code} http://app.teste.local/app/)\"
echo \"  HSTS:                 \$(curl -sk -D- -o /dev/null \$R https://app.teste.local/app/ | grep -i strict-transport | tr -d '\r')\"
echo \"  host desconhecido:    \$(curl -sk --resolve x.local:443:\$IP -o /dev/null -w %{http_code} https://x.local/)\"
"
P="$(k -n "$NS" get pod -l app.kubernetes.io/component=controller -o jsonpath='{.items[0].metadata.name}')"
echo "== controller ($P)"
k -n "$NS" exec "$P" -- sh -c 'echo "  healthz: $(curl -s -o /dev/null -w %{http_code} http://127.0.0.1:10254/healthz)"; echo "  $(nginx -v 2>&1)"; /nginx-ingress-controller --version | grep Release'
echo "  erros nos logs (5 min): $(k -n "$NS" logs -l app.kubernetes.io/component=controller --since=5m --tail=-1 | grep -E '^[EF][0-9]{4} |\[(emerg|alert|crit)\]' | grep -vc 'invalid ingress configuration') (rejeições do webhook não contam)"
k -n app-teste delete ingress valido-teste >/dev/null 2>&1
