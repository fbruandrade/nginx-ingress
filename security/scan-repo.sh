#!/usr/bin/env bash
# Scans do repositório: segredos (gitleaks), scripts (shellcheck), chart (Trivy config + kube-linter), Dockerfiles (hadolint).
# Todas as ferramentas rodam via imagens Docker oficiais; nada é instalado no host.
# Uso: security/scan-repo.sh        Saída: security/reports/
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; R="$ROOT/security/reports"; mkdir -p "$R/render"
CHART="$(ls "$ROOT"/src/dist/ingress-nginx-*.tgz | sort | tail -1)"
rc=0

echo "== gitleaks: histórico git (o que está publicado)"
docker run --rm -v "$ROOT":/repo zricethezav/gitleaks:latest git /repo --no-banner --redact \
  -r /repo/security/reports/gitleaks-historico.json || rc=1

echo "== shellcheck (severidade warning ou maior)"
( cd "$ROOT" && docker run --rm -v "$ROOT":/mnt -w /mnt koalaman/shellcheck-alpine:stable \
    shellcheck -S warning scripts/*.sh src/*.sh src/tests/*.sh security/*.sh tests-docker-desktop/*.sh ) \
  && echo "sem achados" || rc=1

echo "== chart $(basename "$CHART"): Trivy config e kube-linter (valores padrão)"
helm template ingress-nginx "$CHART" -n ingress-nginx > "$R/render/padrao.yaml"
docker volume create trivy-cache >/dev/null
docker run --rm -v trivy-cache:/root/.cache -v "$R":/out aquasec/trivy:latest config -q --format json \
  -o /out/trivy-config-chart.json /out/render/padrao.yaml
jq -r '.Results[]?.Misconfigurations[]? | select(.Status=="FAIL") | "\(.Severity) \(.ID) \(.Title)"' "$R/trivy-config-chart.json" | sort | uniq -c
docker run --rm -v "$R/render":/r stackrox/kube-linter:latest lint /r/padrao.yaml --format plain > "$R/kube-linter-chart.txt" 2>&1 || true
grep -oE '\(check: [a-z-]+' "$R/kube-linter-chart.txt" | sort | uniq -c || true

if [[ -d "$ROOT/src/ingress-nginx" ]]; then
  echo "== hadolint (Dockerfiles do upstream)"
  for d in rootfs/Dockerfile images/nginx/rootfs/Dockerfile; do
    echo "-- $d"; docker run --rm -i hadolint/hadolint:latest-alpine hadolint --no-fail - < "$ROOT/src/ingress-nginx/$d"
  done | tee "$R/hadolint.txt"
fi
exit $rc
