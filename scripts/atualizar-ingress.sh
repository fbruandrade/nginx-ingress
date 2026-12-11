#!/usr/bin/env bash
# atualizar-ingress.sh — ação ÚNICA para o time de operações.
# Atualiza o ingress-nginx para a build própria (nginx 1.30.9), com backup, diff, rollback automático e verificação.
#
#   ./atualizar-ingress.sh              # fluxo completo (pede confirmação digitando o nome do cluster)
#   ./atualizar-ingress.sh --simular    # só backup + diff; não altera o cluster
#   ./atualizar-ingress.sh --status     # mostra versão/imagem em execução
#   ./atualizar-ingress.sh --rollback   # volta para a revisão anterior ao último upgrade
#
# Pré-requisitos: kubectl e helm apontando para o cluster certo (kubectl config current-context), yq, jq.
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE="$HERE/ingress-fork-upgrade.sh"
[[ -f "$HERE/config.env" ]] || { echo "config.env não encontrado em $HERE"; exit 1; }
source "$HERE/config.env"

# O chart empacotado vem junto da entrega (pasta chart/ ao lado do script)
if [[ "${CHART_MODE:-}" == "local" && -n "${LOCAL_CHART:-}" && ! -e "$LOCAL_CHART" && -e "$HERE/$LOCAL_CHART" ]]; then
  export LOCAL_CHART="$HERE/$LOCAL_CHART"
fi

CTX="${KUBE_CONTEXT:-$(kubectl config current-context)}"
mode="${1:-}"

banner() {
  echo "=================================================================="
  echo " ingress-nginx -> build própria (nginx 1.30.9)"
  echo " Cluster/contexto : $CTX"
  echo " Release          : ${RELEASE:-?} (namespace ${NAMESPACE:-?})"
  echo " Imagem alvo      : ${FORK_REGISTRY}/${FORK_IMAGE}:${FORK_TAG}${FORK_DIGEST:+@$FORK_DIGEST}"
  echo "=================================================================="
}

case "$mode" in
  --status)
    kubectl -n "${NAMESPACE:-ingress}" get pods -l app.kubernetes.io/component=controller \
      -o custom-columns=POD:.metadata.name,READY:.status.containerStatuses[0].ready,RESTARTS:.status.containerStatuses[0].restartCount,IMAGE:.spec.containers[0].image
    POD="$(kubectl -n "${NAMESPACE:-ingress}" get pods -l app.kubernetes.io/component=controller -o jsonpath='{.items[0].metadata.name}')"
    kubectl -n "${NAMESPACE:-ingress}" exec "$POD" -- nginx -v 2>&1
    ;;
  --rollback)
    banner; "$ENGINE" rollback ;;
  --simular)
    banner
    "$ENGINE" backup; "$ENGINE" prepare; "$ENGINE" diff
    echo; echo "Simulação concluída. Nada foi alterado no cluster." ;;
  ""|--aplicar)
    banner
    read -r -p "Para continuar, digite o nome do contexto ('$CTX'): " typed
    [[ "$typed" == "$CTX" ]] || { echo "Contexto não confere. Abortado."; exit 1; }
    export ASSUME_YES=1   # a confirmação foi feita acima
    "$ENGINE" backup
    "$ENGINE" prepare
    "$ENGINE" diff
    "$ENGINE" apply
    "$ENGINE" verify
    echo; echo "CONCLUÍDO. Para desfazer: ./atualizar-ingress.sh --rollback" ;;
  *) sed -n 2,10p "$0"; exit 1 ;;
esac
