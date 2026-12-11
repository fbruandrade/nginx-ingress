#!/usr/bin/env bash
# Scan de vulnerabilidades das imagens publicadas (Trivy + Grype), com a imagem oficial do upstream como controle.
# Uso: security/scan-imagens.sh [ref-da-imagem]      Saída: security/reports/*.json
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; R="$HERE/reports"; mkdir -p "$R"
IMG="${1:-docker.io/fandrade/ingress-nginx-controller:v1.15.1-nginx1.30.9-r2@sha256:822fbee341dd848375b3374632853472d0695c25d257c29daa4db648bb7b5db0}"
CONTROLE="${CONTROLE:-registry.k8s.io/ingress-nginx/controller:v1.15.1}"
docker volume create trivy-cache >/dev/null; docker volume create grype-cache >/dev/null
trivy() { docker run --rm -v trivy-cache:/root/.cache -v "$R":/out aquasec/trivy:latest "$@"; }
grype() { docker run --rm -v grype-cache:/root/.cache -v "$R":/out anchore/grype:latest "$@"; }

trivy image --download-db-only -q
for a in amd64 arm64; do
  trivy image -q --platform "linux/$a" --scanners vuln --format json -o "/out/trivy-controller-$a.json" "$IMG"
done
trivy image -q --platform linux/amd64 --scanners vuln --format json -o /out/trivy-oficial-1.15.1-amd64.json "$CONTROLE"
grype -q --platform linux/amd64 -o json --file /out/grype-controller-amd64.json "registry:$IMG"
grype -q --platform linux/amd64 -o json --file /out/grype-oficial-1.15.1-amd64.json "registry:$CONTROLE"

echo "== Trivy"
for f in "$R"/trivy-*.json; do printf '%-34s ' "$(basename "$f" .json)"
  jq -r '[.Results[]?.Vulnerabilities[]?] | unique_by(.VulnerabilityID+.PkgName) | (group_by(.Severity) | map("\(.[0].Severity)=\(length)") | join(" ")) + " | total=\(length) | com correção=\([.[]|select((.FixedVersion//"")!="")]|length)"' "$f"; done
echo "== Grype"
for f in "$R"/grype-*.json; do printf '%-34s ' "$(basename "$f" .json)"
  jq -r '[.matches[]] | unique_by(.vulnerability.id+.artifact.name) | (group_by(.vulnerability.severity) | map("\(.[0].vulnerability.severity)=\(length)") | join(" ")) + " | total=\(length) | com correção=\([.[]|select(.vulnerability.fix.state=="fixed")]|length)"' "$f"; done
