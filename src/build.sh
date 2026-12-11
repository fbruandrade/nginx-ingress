#!/usr/bin/env bash
# build.sh — constrói a versão própria do ingress-nginx (controller 1.15.1 + nginx 1.30.9)
#
# Uso: ./build.sh <etapa>
#   nginx-base   Imagem base do nginx (lenta: compila nginx + módulos). linux/amd64
#   controller   Compila os binários Go e monta a imagem do controller
#   chart        Empacota o chart Helm (lint + package)
#   verify       Verificações da imagem (nginx -V, versão do controller, nginx -t)
#   save         Exporta as imagens para dist/*.tar.gz (para importar/escanear em outro lugar)
#   push         Envia imagens e chart para REGISTRY (exige login prévio)
#   all          nginx-base -> controller -> chart -> verify -> save   (NÃO faz push)
#
# Variáveis (ambiente):
#   PLATFORM   linux/amd64 (padrão) ou linux/arm64 — uma arquitetura por execução
#   REGISTRY   destino do push, ex.: harbor.exemplo.com/ingress  (só para a etapa push)
#   CTRL_REPO  nome do repositório do controller no registry (padrão: controller)
#   BASE_REPO  nome do repositório da imagem base (padrão: nginx-base)
#              Docker Hub: REGISTRY=docker.io/fandrade CTRL_REPO=ingress-nginx-controller BASE_REPO=ingress-nginx-nginx-base
#   REVISION   revisão da imagem do controller (padrão r2)
#   GOTOOLCHAIN versão do Go para o controller (padrão go1.27.5; baixada automaticamente)
#   ARCHS      arquiteturas do manifest multi-arch no push (padrão: "amd64 arm64")
#
# Multi-arch: rode as etapas uma vez por arquitetura e depois o push, que publica
#   <repo>:<tag>-amd64, <repo>:<tag>-arm64 e o manifest <repo>:<tag> (lista com as duas):
#   PLATFORM=linux/amd64 ./build.sh all && PLATFORM=linux/arm64 ./build.sh all && REGISTRY=... ./build.sh push
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/ingress-nginx"
DIST="$HERE/dist"
LOGS="$HERE/build-logs"
mkdir -p "$DIST" "$LOGS"

PLATFORM="${PLATFORM:-linux/amd64}"
ARCH="${PLATFORM#linux/}"
NGINX_VERSION="$(sed -n 's/^export NGINX_VERSION=//p' "$SRC/images/nginx/rootfs/build.sh")"
BASE_TAG="${BASE_TAG:-v2.2.9-n${NGINX_VERSION}}"
REVISION="${REVISION:-r2}"   # sobe a cada build novo do controller com o mesmo nginx (r1, r2...)
CTRL_TAG="${CTRL_TAG:-v1.15.1-nginx${NGINX_VERSION}-${REVISION}}"
export GOTOOLCHAIN="${GOTOOLCHAIN:-go1.27.5}"   # versão do Go usada para compilar o controller (CVEs da stdlib)
CHART_VERSION="$(sed -n 's/^version: //p' "$SRC/charts/ingress-nginx/Chart.yaml")"
BASE_IMAGE="local/nginx-base:${BASE_TAG}-${ARCH}"
CTRL_IMAGE="local/ingress-nginx-controller:${CTRL_TAG}-${ARCH}"
ARCHS="${ARCHS:-amd64 arm64}"
CTRL_REPO="${CTRL_REPO:-controller}"
BASE_REPO="${BASE_REPO:-nginx-base}"
REGISTRY="${REGISTRY:-}"

log() { printf '\e[32m[%s]\e[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { printf '\e[31m[ERRO]\e[0m %s\n' "$*" >&2; exit 1; }

nginx_base() {
  log "Construindo imagem base ($BASE_IMAGE, nginx $NGINX_VERSION, $PLATFORM) — pode levar de 30 min a 2 h em emulação"
  docker build --platform "$PLATFORM" --progress=plain -t "$BASE_IMAGE" "$SRC/images/nginx/rootfs" \
    2>&1 | tee "$LOGS/nginx-base-$ARCH.log"
}

controller() {
  command -v go >/dev/null || die "go não encontrado"
  log "Go: $(go version)"
  log "Compilando binários Go ($ARCH)"
  ( cd "$SRC" && rm -rf "rootfs/bin/$ARCH" \
    && GOOS=linux ARCH="$ARCH" PKG=k8s.io/ingress-nginx TAG="$CTRL_TAG" \
       COMMIT_SHA="git-$(git rev-parse --short HEAD)-custom" \
       REPO_INFO="$(git config --get remote.origin.url)" bash build/build.sh )
  grep -q 'ELF 64-bit' <<<"$(file "$SRC/rootfs/bin/$ARCH/nginx-ingress-controller")" || die "binário não é Linux ELF"
  log "Montando imagem do controller ($CTRL_IMAGE)"
  docker image inspect "$BASE_IMAGE" >/dev/null 2>&1 || die "imagem base $BASE_IMAGE não existe; rode 'nginx-base'"
  docker build --platform "$PLATFORM" \
    --build-arg BASE_IMAGE="$BASE_IMAGE" --build-arg VERSION="$CTRL_TAG" \
    --build-arg TARGETARCH="$ARCH" --build-arg COMMIT_SHA="git-$(cd "$SRC" && git rev-parse --short HEAD)-custom" \
    -t "$CTRL_IMAGE" "$SRC/rootfs" 2>&1 | tee "$LOGS/controller-$ARCH.log"
}

chart() {
  command -v helm >/dev/null || die "helm não encontrado"
  log "Lint e empacotamento do chart $CHART_VERSION"
  helm lint "$SRC/charts/ingress-nginx"
  helm package "$SRC/charts/ingress-nginx" -d "$DIST"
  ls -la "$DIST"/ingress-nginx-*.tgz
}

verify() {
  log "Verificando $CTRL_IMAGE"
  local run=(docker run --rm --platform "$PLATFORM" --entrypoint)
  echo "--- arquitetura";            "${run[@]}" uname "$CTRL_IMAGE" -m
  echo "--- nginx -V";               "${run[@]}" nginx "$CTRL_IMAGE" -V 2>&1 | head -2
  echo "--- controller --version";   "${run[@]}" /nginx-ingress-controller "$CTRL_IMAGE" --version 2>&1 | sed -n 1,8p
  echo "--- nginx -t (config padrão)"; "${run[@]}" nginx "$CTRL_IMAGE" -t 2>&1 | tail -3
  echo "--- módulos compilados";     "${run[@]}" nginx "$CTRL_IMAGE" -V 2>&1 | tr ' ' '\n' | grep -E 'lua|modsecurity|opentelemetry|geoip2|njs|http_v2|http_ssl' | sort -u | head -20
  local v; v="$("${run[@]}" nginx "$CTRL_IMAGE" -v 2>&1)"
  [[ "$v" == *"nginx/$NGINX_VERSION"* ]] || die "versão do nginx inesperada: $v"
  log "OK: nginx $NGINX_VERSION confirmado"
}

save() {
  log "Exportando imagens para $DIST"
  docker save "$BASE_IMAGE" "$CTRL_IMAGE" | gzip > "$DIST/ingress-nginx-images-$CTRL_TAG-$ARCH.tar.gz"
  ( cd "$DIST" && find . -maxdepth 1 -type f ! -name SHA256SUMS ! -name ".*" | sed "s|^./||" | sort | xargs shasum -a 256 > SHA256SUMS )
  cat "$DIST/SHA256SUMS"
}

push() {
  [[ -n "$REGISTRY" ]] || die "defina REGISTRY (ex.: REGISTRY=harbor.exemplo.com/ingress)"
  local a refs_c=() refs_b=()
  for a in $ARCHS; do
    docker image inspect "local/ingress-nginx-controller:${CTRL_TAG}-$a" >/dev/null 2>&1 || die "falta a imagem $a; rode PLATFORM=linux/$a ./build.sh all"
    log "Enviando $a para $REGISTRY"
    docker tag "local/ingress-nginx-controller:${CTRL_TAG}-$a" "$REGISTRY/$CTRL_REPO:${CTRL_TAG}-$a"
    docker tag "local/nginx-base:${BASE_TAG}-$a"               "$REGISTRY/$BASE_REPO:${BASE_TAG}-$a"
    docker push "$REGISTRY/$CTRL_REPO:${CTRL_TAG}-$a"
    docker push "$REGISTRY/$BASE_REPO:${BASE_TAG}-$a"
    refs_c+=("$REGISTRY/$CTRL_REPO:${CTRL_TAG}-$a"); refs_b+=("$REGISTRY/$BASE_REPO:${BASE_TAG}-$a")
  done
  log "Criando manifests multi-arch"
  docker buildx imagetools create -t "$REGISTRY/$CTRL_REPO:${CTRL_TAG}" "${refs_c[@]}"
  docker buildx imagetools create -t "$REGISTRY/$BASE_REPO:${BASE_TAG}" "${refs_b[@]}"
  docker buildx imagetools inspect "$REGISTRY/$CTRL_REPO:${CTRL_TAG}" --format '{{json .Manifest.Digest}}' | tr -d '"' | tee "$DIST/controller.digest"
  log "Anote o digest acima em scripts/config.env (FORK_DIGEST) — é o digest do manifest multi-arch"
}

case "${1:-}" in
  nginx-base) nginx_base ;;
  controller) controller ;;
  chart)      chart ;;
  verify)     verify ;;
  save)       save ;;
  push)       push ;;
  all)        nginx_base; controller; chart; verify; save ;;
  *) sed -n 2,14p "$0"; exit 1 ;;
esac
