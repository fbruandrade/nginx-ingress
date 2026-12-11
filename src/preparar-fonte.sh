#!/usr/bin/env bash
# preparar-fonte.sh — recria src/ingress-nginx: clona o upstream na tag base e aplica os patches de src/patches.
# O código do upstream não é versionado neste repositório; só as nossas mudanças (patches).
#
#   ./preparar-fonte.sh          # cria src/ingress-nginx na branch custom/1.15.1-nginx-1.30.9
#   FORCE=1 ./preparar-fonte.sh  # apaga e recria se já existir
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="$HERE/ingress-nginx"
UPSTREAM="${UPSTREAM:-https://github.com/kubernetes/ingress-nginx.git}"
BASE_TAG="${BASE_TAG:-controller-v1.15.1}"
BRANCH="${BRANCH:-custom/1.15.1-nginx-1.30.9}"

if [[ -e "$DEST" ]]; then
  [[ "${FORCE:-0}" == "1" ]] || { echo "$DEST já existe (use FORCE=1 para recriar)"; exit 1; }
  rm -rf "$DEST"
fi

git clone --quiet --branch "$BASE_TAG" --depth 1 "$UPSTREAM" "$DEST"
git -C "$DEST" checkout --quiet -b "$BRANCH"
# git am precisa de uma identidade; usa a do usuário se existir
git -C "$DEST" -c user.name="${GIT_AUTHOR_NAME:-$(git config user.name || echo build)}" \
               -c user.email="${GIT_AUTHOR_EMAIL:-$(git config user.email || echo build@localhost)}" \
               am --quiet "$HERE"/patches/*.patch
echo "Fonte pronto em $DEST (base $BASE_TAG + $(ls "$HERE"/patches/*.patch | wc -l | tr -d ' ') patches):"
git -C "$DEST" log --oneline "$BASE_TAG"..HEAD 2>/dev/null || git -C "$DEST" log --oneline -n "$(ls "$HERE"/patches/*.patch | wc -l)"
grep -n '^export NGINX_VERSION=' "$DEST/images/nginx/rootfs/build.sh"
