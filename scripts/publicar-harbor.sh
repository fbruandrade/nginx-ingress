#!/usr/bin/env bash
# publicar-harbor.sh — publica as imagens e o chart no Harbor e grava o digest em config.env.
# Uso:  ROBOT_HARBOR='<token>' ./publicar-harbor.sh        (o token NUNCA vai para argumentos nem para o log)
# Requer rede até o Harbor (VPN/LAN). Usa as imagens locais (amd64+arm64) se existirem; senão copia do Docker Hub
# (docker.io/fandrade/...), mantendo o mesmo digest do manifest multi-arch.
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/../src"; DIST="$SRC/dist"
HARBOR="${HARBOR:-harbor.fandrade.com.br}"
PROJECT="${PROJECT:-devops}"
ROBOT_USER="${ROBOT_USER:-robot\$harbor}"
: "${ROBOT_HARBOR:?defina ROBOT_HARBOR no ambiente (token do robot)}"

CTRL_TAG="${CTRL_TAG:-v1.15.1-nginx1.30.9-r2}"
BASE_TAG="${BASE_TAG:-v2.2.9-n1.30.9}"
CHART_VERSION="${CHART_VERSION:-4.15.1-nginx1.30.9.2}"
ARCHS="${ARCHS:-amd64 arm64}"
# Origem alternativa (sem imagens locais): cópia registry->registry do manifest multi-arch, digest idêntico
SOURCE_CTRL="${SOURCE_CTRL:-docker.io/fandrade/ingress-nginx-controller:$CTRL_TAG}"
SOURCE_BASE="${SOURCE_BASE:-docker.io/fandrade/ingress-nginx-nginx-base:$BASE_TAG}"
REMOTE_REPO="$HARBOR/$PROJECT/ingress-nginx"
REMOTE_CTRL="$REMOTE_REPO/controller:$CTRL_TAG"
REMOTE_BASE="$REMOTE_REPO/nginx-base:$BASE_TAG"
CHART_TGZ="$DIST/ingress-nginx-$CHART_VERSION.tgz"
log() { printf '\e[32m[%s]\e[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { printf '\e[31m[ERRO]\e[0m %s\n' "$*" >&2; exit 1; }

curl -sS -o /dev/null --max-time 10 "https://$HARBOR/api/v2.0/systeminfo" || die "Harbor inacessível (VPN/LAN?)"

log "Login no Harbor como $ROBOT_USER"
printf '%s' "$ROBOT_HARBOR" | docker login "$HARBOR" -u "$ROBOT_USER" --password-stdin >/dev/null

have_local=1
for a in $ARCHS; do docker image inspect "local/ingress-nginx-controller:$CTRL_TAG-$a" >/dev/null 2>&1 || have_local=0; done
if [[ "$have_local" == 1 ]]; then
  log "Push multi-arch ($ARCHS) a partir das imagens locais"
  REGISTRY="$REMOTE_REPO" ARCHS="$ARCHS" CTRL_TAG="$CTRL_TAG" BASE_TAG="$BASE_TAG" "$SRC/build.sh" push
else
  log "Imagens locais ausentes: copiando o manifest multi-arch de $SOURCE_CTRL"
  docker buildx imagetools create -t "$REMOTE_CTRL" "$SOURCE_CTRL"
  docker buildx imagetools create -t "$REMOTE_BASE" "$SOURCE_BASE"
fi
docker buildx imagetools inspect "$REMOTE_CTRL" | grep -E 'Platform: +linux/' | sed 's/^/    /'

# Digest real, lido do registry (fonte de verdade)
DIGEST="$(docker buildx imagetools inspect "$REMOTE_CTRL" --format '{{json .Manifest.Digest}}' 2>/dev/null | tr -d '"')"
[[ "$DIGEST" == sha256:* ]] || die "não consegui obter o digest"
log "Digest do controller: $DIGEST"
echo "$HARBOR/$PROJECT/ingress-nginx/controller:$CTRL_TAG@$DIGEST" > "$DIST/controller.ref"

log "Push do chart (OCI)"
[[ -f "$CHART_TGZ" ]] || die "chart não encontrado: $CHART_TGZ (rode src/build.sh chart)"
printf '%s' "$ROBOT_HARBOR" | helm registry login "$HARBOR" -u "$ROBOT_USER" --password-stdin >/dev/null
helm push "$CHART_TGZ" "oci://$HARBOR/$PROJECT/charts"

# Grava o digest no config.env (se existir)
for f in "$HERE/config.env" "$HERE/../entrega/scripts/config.env"; do
  [[ -f "$f" ]] && sed -i.bak -E "s|^FORK_DIGEST=.*|FORK_DIGEST=\"$DIGEST\"|" "$f" && rm -f "$f.bak" && log "FORK_DIGEST gravado em $f"
done
docker logout "$HARBOR" >/dev/null 2>&1 || true
log "Publicado. Referência final: $(cat "$DIST/controller.ref")"
