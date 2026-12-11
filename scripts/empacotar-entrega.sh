#!/usr/bin/env bash
# Monta entrega/ingress-nginx-entrega.tgz para a operação (scripts + chart + guia). Sem backups/segredos.
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$HERE/.."
OUT="$ROOT/entrega"; PKG="$OUT/pacote"
# o chart é o indicado em config.env (LOCAL_CHART), procurado em src/dist
CHART_NAME="$(sed -n 's/^LOCAL_CHART="\{0,1\}\([^"]*\)"\{0,1\}.*/\1/p' "$ROOT/scripts/config.env" | xargs basename)"
CHART="$ROOT/src/dist/$CHART_NAME"
[[ -f "$CHART" ]] || { echo "chart $CHART_NAME não encontrado em src/dist (rode src/build.sh chart)"; exit 1; }
grep -q '^FORK_DIGEST="sha256:' "$HERE/config.env" || echo "AVISO: FORK_DIGEST vazio (rode publicar-harbor.sh antes); a imagem será puxada só pela tag."
rm -rf "$OUT"; mkdir -p "$PKG/scripts" "$PKG/chart"
cp "$HERE/ingress-fork-upgrade.sh" "$HERE/atualizar-ingress.sh" "$HERE/config.env" "$PKG/scripts/"
cp "$CHART" "$PKG/chart/"; cp "$ROOT/docs/OPERACAO.md" "$PKG/LEIA-ME.md"
sed -i.bak "s|^LOCAL_CHART=.*|LOCAL_CHART=\"../chart/$(basename "$CHART")\"|" "$PKG/scripts/config.env"; rm -f "$PKG/scripts/config.env.bak"
chmod +x "$PKG/scripts/"*.sh
tar -C "$PKG" -czf "$OUT/ingress-nginx-entrega.tgz" .
( cd "$OUT" && shasum -a 256 ingress-nginx-entrega.tgz > ingress-nginx-entrega.tgz.sha256 )
rm -rf "$PKG"; ls -la "$OUT"; cat "$OUT/ingress-nginx-entrega.tgz.sha256"
