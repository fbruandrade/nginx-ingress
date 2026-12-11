#!/usr/bin/env bash
# ingress-fork-upgrade.sh
# Troca a imagem do ingress-nginx por um fork mantido por terceiros (com backport de CVEs do nginx),
# extraindo os values da instalação atual, gerando o override e aplicando com rollback automático.
#
# Uso:  ./ingress-fork-upgrade.sh <comando>
#   backup    Extrai values, manifest, histórico e recursos (somente leitura no cluster)
#   check     Valida pré-requisitos e (se possível) a imagem do fork (nginx -V, trivy, cosign)
#   prepare   Gera values-new/ (values-current.yaml + values-override.yaml)
#   diff      Mostra o que mudaria (helm diff, ou helm template + dry-run)
#   apply     helm upgrade --atomic (pede confirmação)
#   verify    Valida rollout, versão do nginx e config de HTTP/2 nos pods
#   rollback  Volta para a revisão salva no backup
#   all       backup -> check -> prepare -> diff -> apply -> verify
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_env_assume_yes="${ASSUME_YES:-}"   # o ambiente (ex.: atualizar-ingress.sh após confirmar) prevalece sobre config.env
[[ -f "$SCRIPT_DIR/config.env" ]] && source "$SCRIPT_DIR/config.env"
[[ -n "$_env_assume_yes" ]] && ASSUME_YES="$_env_assume_yes"

: "${RELEASE:=}" "${NAMESPACE:=}" "${KUBE_CONTEXT:=}"
: "${FORK_REGISTRY:=}" "${FORK_IMAGE:=}" "${FORK_TAG:=}" "${FORK_DIGEST:=}"
: "${CHART_MODE:=upstream}" "${FORK_CHART_REPO_NAME:=ingress-fork}" "${FORK_CHART_REPO_URL:=}"
: "${FORK_CHART_NAME:=ingress-nginx}" "${FORK_CHART_VERSION:=}"
: "${UPSTREAM_CHART_REPO_URL:=https://kubernetes.github.io/ingress-nginx}" "${UPSTREAM_CHART_VERSION:=}"
: "${LOCAL_CHART:=}" "${DISABLE_HTTP2:=no}" "${IMAGE_PULL_SECRETS:=}" "${HELM_TIMEOUT:=10m}" "${ASSUME_YES:=0}"

WORK_DIR="$SCRIPT_DIR/work"          # estado desta execução (revisão original, caminhos)
STATE_FILE="$WORK_DIR/state.env"
mkdir -p "$WORK_DIR"

# ---------- utilidades ----------
c_red=$'\e[31m'; c_grn=$'\e[32m'; c_ylw=$'\e[33m'; c_off=$'\e[0m'
log()  { printf '%s[%s]%s %s\n' "$c_grn" "$(date +%H:%M:%S)" "$c_off" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$c_ylw" "$c_off" "$*" >&2; }
die()  { printf '%s[ERRO]%s %s\n' "$c_red" "$c_off" "$*" >&2; exit 1; }
trap 'die "falhou na linha $LINENO (comando: $BASH_COMMAND)"' ERR

K()  { kubectl ${KUBE_CONTEXT:+--context "$KUBE_CONTEXT"} "$@"; }
H()  { helm ${KUBE_CONTEXT:+--kube-context "$KUBE_CONTEXT"} "$@"; }

confirm() {
  [[ "$ASSUME_YES" == "1" ]] && return 0
  read -r -p "$1 [digite 'sim' para continuar] " ans
  [[ "$ans" == "sim" ]] || die "cancelado pelo usuário"
}

save_state() { # chave valor
  touch "$STATE_FILE"
  grep -v "^$1=" "$STATE_FILE" > "$STATE_FILE.tmp" || true
  printf '%s=%q\n' "$1" "$2" >> "$STATE_FILE.tmp"
  mv "$STATE_FILE.tmp" "$STATE_FILE"
}
# shellcheck source=/dev/null
load_state() { [[ -f "$STATE_FILE" ]] && source "$STATE_FILE" || true; }

need() { command -v "$1" >/dev/null 2>&1 || die "'$1' não encontrado no PATH"; }

detect_release() {
  if [[ -z "$RELEASE" || -z "$NAMESPACE" ]]; then
    log "Autodetectando release do ingress-nginx..."
    local out
    out="$(H list -A -o json | jq -r '.[] | select(.chart|startswith("ingress-nginx-")) | "\(.name) \(.namespace)"')"
    local n; n="$(grep -c . <<<"$out" || true)"
    [[ "$n" == "1" ]] || die "encontrei $n releases ingress-nginx; defina RELEASE e NAMESPACE em config.env.
$out"
    RELEASE="${out% *}"; NAMESPACE="${out#* }"
  fi
  log "Release: $RELEASE  Namespace: $NAMESPACE  Contexto: ${KUBE_CONTEXT:-$(kubectl config current-context)}"
}

require_fork_vars() {
  [[ -n "$FORK_REGISTRY" && -n "$FORK_IMAGE" && -n "$FORK_TAG" ]] \
    || die "defina FORK_REGISTRY, FORK_IMAGE e FORK_TAG em config.env"
  if [[ "$CHART_MODE" == "fork" ]]; then
    [[ -n "$FORK_CHART_REPO_URL" && -n "$FORK_CHART_VERSION" ]] \
      || die "CHART_MODE=fork exige FORK_CHART_REPO_URL e FORK_CHART_VERSION"
  fi
  if [[ "$CHART_MODE" == "local" ]]; then
    [[ -n "${LOCAL_CHART:-}" && -e "$LOCAL_CHART" ]] \
      || die "CHART_MODE=local exige LOCAL_CHART apontando para o .tgz ou diretório do chart (existente)"
  fi
}

fork_image_ref() {
  local ref="$FORK_REGISTRY/$FORK_IMAGE:$FORK_TAG"
  [[ -n "$FORK_DIGEST" ]] && ref="$ref@sha256:${FORK_DIGEST#sha256:}"
  echo "$ref"
}

# ---------- backup ----------
cmd_backup() {
  need helm; need kubectl; need jq
  detect_release
  local ts dir; ts="$(date +%Y%m%d-%H%M%S)"; dir="$SCRIPT_DIR/backup/$ts"
  mkdir -p "$dir"
  log "Backup em $dir"

  H -n "$NAMESPACE" get values "$RELEASE" -o yaml > "$dir/values-current.yaml"          # só o que foi customizado
  H -n "$NAMESPACE" get values "$RELEASE" --all -o yaml > "$dir/values-all.yaml"        # com defaults do chart
  H -n "$NAMESPACE" get manifest "$RELEASE" > "$dir/manifest.yaml"
  H -n "$NAMESPACE" get all "$RELEASE" > "$dir/release-all.txt"
  H -n "$NAMESPACE" history "$RELEASE" -o json > "$dir/history.json"
  H list -A -o json | jq --arg r "$RELEASE" --arg n "$NAMESPACE" '.[]|select(.name==$r and .namespace==$n)' > "$dir/release-info.json"

  K get ingressclass -o yaml > "$dir/ingressclasses.yaml"
  K get ingress -A -o yaml > "$dir/ingresses.yaml"
  K -n "$NAMESPACE" get deploy,ds,svc,cm,hpa,pdb -o yaml > "$dir/workloads.yaml" 2>/dev/null || true
  K -n "$NAMESPACE" get pods -o wide > "$dir/pods.txt"

  local rev chart img
  rev="$(jq -r 'max_by(.revision).revision' "$dir/history.json")"
  chart="$(jq -r '.chart' "$dir/release-info.json")"
  img="$(K -n "$NAMESPACE" get pods -l "app.kubernetes.io/instance=$RELEASE,app.kubernetes.io/component=controller" \
        -o jsonpath='{.items[0].spec.containers[0].image}' 2>/dev/null || true)"

  save_state BACKUP_DIR "$dir"
  save_state ORIGINAL_REVISION "$rev"
  save_state ORIGINAL_CHART "$chart"
  save_state ORIGINAL_IMAGE "$img"
  save_state RELEASE "$RELEASE"
  save_state NAMESPACE "$NAMESPACE"

  log "Revisão atual: $rev | Chart: $chart | Imagem: ${img:-?}"
  log "Values customizados extraídos:"; sed 's/^/    /' "$dir/values-current.yaml"
  warn "Os arquivos de backup podem conter dados sensíveis (values/manifest). Não versione sem revisar."
}

# ---------- check ----------
cmd_check() {
  need helm; need kubectl; need jq
  require_fork_vars
  load_state
  local ref; ref="$(fork_image_ref)"
  log "Imagem alvo: $ref"

  if command -v cosign >/dev/null; then
    log "cosign disponível: verifique a assinatura manualmente conforme o fornecedor:"
    echo "    cosign verify $ref --key <chave> | --certificate-identity <id> --certificate-oidc-issuer <issuer>"
  else warn "cosign não instalado: assinatura da imagem NÃO verificada"; fi

  if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
    log "Extraindo versão do nginx da imagem (docker)..."
    docker run --rm --entrypoint /usr/local/nginx/sbin/nginx "$ref" -V 2>&1 | head -3 || warn "não consegui rodar nginx -V"
  else warn "docker indisponível: a versão do nginx será conferida no passo 'verify' (dentro do pod)"; fi

  if command -v trivy >/dev/null; then
    log "Scan trivy das CVEs alvo..."
    trivy image --quiet --severity HIGH,CRITICAL "$ref" | grep -E 'CVE-2026-(123007|123633|118899)' \
      && warn "CVEs alvo AINDA presentes segundo o trivy (pode ser falso positivo de backport — confira com o fornecedor)" \
      || log "trivy não apontou as CVEs alvo"
  else warn "trivy não instalado: sem scan"; fi
  log "check concluído (avisos acima são informativos)"
}

# ---------- prepare ----------
cmd_prepare() {
  need helm; need yq; need jq
  require_fork_vars
  load_state
  [[ -n "${BACKUP_DIR:-}" && -f "$BACKUP_DIR/values-current.yaml" ]] || die "rode 'backup' antes"
  RELEASE="${RELEASE:-}"; NAMESPACE="${NAMESPACE:-}"

  local out="$SCRIPT_DIR/values-new"; mkdir -p "$out"
  cp "$BACKUP_DIR/values-current.yaml" "$out/values-current.yaml"

  # Override mínimo: só o que muda. O Helm mescla mapas; listas são substituídas.
  local digest=""; [[ -n "$FORK_DIGEST" ]] && digest="sha256:${FORK_DIGEST#sha256:}"
  cat > "$out/values-override.yaml" <<EOF
# Gerado por ingress-fork-upgrade.sh em $(date -Iseconds)
controller:
  image:
    registry: "$FORK_REGISTRY"
    image: "$FORK_IMAGE"
    tag: "$FORK_TAG"
    digest: "$digest"          # vazio se FORK_DIGEST não definido (limpa o digest do chart antigo)
    digestChroot: ""           # evita conflito com o digest do chart oficial
EOF
  if [[ "$DISABLE_HTTP2" == "yes" ]]; then
    cat >> "$out/values-override.yaml" <<'EOF'
  config:
    use-http2: "false"         # MITIGAÇÃO CVE-2026-123007 - remover após validar o fix no fork
EOF
  fi
  if [[ -n "$IMAGE_PULL_SECRETS" ]]; then
    echo "imagePullSecrets:" >> "$out/values-override.yaml"
    IFS=',' read -ra s <<<"$IMAGE_PULL_SECRETS"
    for n in "${s[@]}"; do echo "  - name: ${n// /}" >> "$out/values-override.yaml"; done
  fi

  # Valores finais mesclados (para auditoria/diff legível)
  yq eval-all '. as $item ireduce ({}; . * $item)' "$out/values-current.yaml" "$out/values-override.yaml" > "$out/values-final.yaml"

  # Alertas sobre configs que costumam quebrar após troca de imagem
  if yq -e '.controller.image.chroot == true' "$out/values-final.yaml" >/dev/null 2>&1; then
    warn "controller.image.chroot=true nos values atuais: confirme que o fork publica a variante chroot"
  fi
  if yq -e '.controller.allowSnippetAnnotations == true' "$out/values-final.yaml" >/dev/null 2>&1; then
    warn "allowSnippetAnnotations=true: risco conhecido (CVEs de snippet); avalie desabilitar"
  fi
  if [[ -n "$IMAGE_PULL_SECRETS" ]] && yq -e '.imagePullSecrets' "$BACKUP_DIR/values-current.yaml" >/dev/null 2>&1; then
    warn "values atuais já tinham imagePullSecrets; o override SUBSTITUI a lista. Confira values-final.yaml"
  fi

  log "Gerado em $out/:"; ls -1 "$out"
  log "Override:"; sed 's/^/    /' "$out/values-override.yaml"
}

chart_args() { # imprime argumentos de chart/versão e adiciona repo se preciso
  load_state
  local ver
  if [[ "$CHART_MODE" == "local" ]]; then
    echo "$LOCAL_CHART"
  elif [[ "$CHART_MODE" == "fork" ]]; then
    H repo add "$FORK_CHART_REPO_NAME" "$FORK_CHART_REPO_URL" --force-update >/dev/null
    H repo update >/dev/null
    echo "$FORK_CHART_REPO_NAME/$FORK_CHART_NAME --version $FORK_CHART_VERSION"
  else
    H repo add ingress-nginx-upstream "$UPSTREAM_CHART_REPO_URL" --force-update >/dev/null
    H repo update >/dev/null
    ver="${UPSTREAM_CHART_VERSION:-${ORIGINAL_CHART#ingress-nginx-}}"
    [[ -n "$ver" ]] || die "não consegui determinar a versão do chart; defina UPSTREAM_CHART_VERSION"
    echo "ingress-nginx-upstream/ingress-nginx --version $ver"
  fi
}

# ---------- diff ----------
cmd_diff() {
  need helm
  load_state
  local v="$SCRIPT_DIR/values-new"
  [[ -f "$v/values-override.yaml" ]] || die "rode 'prepare' antes"
  local chart; chart="$(chart_args)"
  log "Chart: $chart"
  if grep -q '^diff' <<<"$(H plugin list 2>/dev/null)"; then
    # shellcheck disable=SC2086
    H -n "$NAMESPACE" diff upgrade "$RELEASE" $chart -f "$v/values-current.yaml" -f "$v/values-override.yaml" --reset-values --context 3 || true
  else
    warn "plugin helm-diff ausente (helm plugin install https://github.com/databus23/helm-diff). Usando dry-run."
    # shellcheck disable=SC2086
    H -n "$NAMESPACE" upgrade "$RELEASE" $chart -f "$v/values-current.yaml" -f "$v/values-override.yaml" --reset-values --dry-run > "$WORK_DIR/dry-run.yaml"
    log "Dry-run OK. Linhas 'image:' do render:"; grep -n 'image:' "$WORK_DIR/dry-run.yaml" | head -20
  fi
}

# ---------- apply ----------
cmd_apply() {
  need helm; need kubectl
  load_state
  local v="$SCRIPT_DIR/values-new"
  [[ -f "$v/values-override.yaml" ]] || die "rode 'prepare' antes"
  [[ -n "${BACKUP_DIR:-}" ]] || die "rode 'backup' antes (necessário para rollback)"
  local chart; chart="$(chart_args)"
  log "Vai aplicar no release '$RELEASE' (ns '$NAMESPACE') com chart: $chart"
  log "Imagem: $(fork_image_ref)"
  confirm "Aplicar em PRODUÇÃO/ambiente do contexto atual?"

  # Reversão automática se o rollout não ficar saudável.
  #  Helm 3: --atomic --wait.  Helm 4: --rollback-on-failure --wait=legacy (o --atomic virou alias e, no teste com
  #  Helm 4.3.2, o modo 'watcher' ficou preso em pending-upgrade muito além do --timeout).
  local fail_flags
  if [[ "$(helm version --template '{{.Version}}' 2>/dev/null)" == v4* ]]; then
    fail_flags="--rollback-on-failure --wait=legacy"
  else
    fail_flags="--atomic --wait"
  fi
  # Watchdog: o operador nunca fica esperando além de HELM_TIMEOUT + 2 min. Se estourar, interrompe o Helm
  # e volta para a revisão original salva no backup.
  local secs limit pid rc=0 waited=0
  secs="$(to_seconds "$HELM_TIMEOUT")"; limit=$((secs + 120))
  log "Aplicando (timeout do Helm: $HELM_TIMEOUT; limite total: ${limit}s)"
  # shellcheck disable=SC2086
  ( trap - ERR
    H -n "$NAMESPACE" upgrade "$RELEASE" $chart \
      -f "$v/values-current.yaml" -f "$v/values-override.yaml" --reset-values \
      $fail_flags --timeout "$HELM_TIMEOUT" ) &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if (( waited >= limit )); then
      warn "helm não terminou em ${limit}s: interrompendo e revertendo para a revisão $ORIGINAL_REVISION"
      kill -TERM "$pid" 2>/dev/null || true
      for _ in $(seq 1 30); do kill -0 "$pid" 2>/dev/null || break; sleep 2; done
      kill -KILL "$pid" 2>/dev/null || true
      break
    fi
    sleep 5; waited=$((waited + 5))
  done
  wait "$pid" || rc=$?
  if (( rc != 0 )); then
    local st; st="$(H -n "$NAMESPACE" status "$RELEASE" -o json 2>/dev/null | jq -r '.info.status' || echo unknown)"
    warn "helm upgrade falhou (código $rc); estado do release: $st"
    log "Garantindo a revisão original ($ORIGINAL_REVISION)"
    H -n "$NAMESPACE" rollback "$RELEASE" "$ORIGINAL_REVISION" --wait --timeout "$HELM_TIMEOUT" \
      || die "ROLLBACK FALHOU: acione o responsável. Backup em $BACKUP_DIR"
    die "Upgrade NÃO aplicado; ambiente revertido para a revisão $ORIGINAL_REVISION. Verifique: kubectl -n $NAMESPACE get pods,events"
  fi
  log "helm upgrade concluído"
}

to_seconds() { # 10m | 600s | 1h | 600
  local t="$1"
  case "$t" in
    *h) echo $(( ${t%h} * 3600 )) ;;
    *m) echo $(( ${t%m} * 60 )) ;;
    *s) echo "${t%s}" ;;
    *)  echo "$t" ;;
  esac
}

# ---------- verify ----------
cmd_verify() {
  need kubectl; need jq
  load_state
  RELEASE="${RELEASE:?rode backup}"; NAMESPACE="${NAMESPACE:?rode backup}"
  local sel="app.kubernetes.io/instance=$RELEASE,app.kubernetes.io/component=controller"
  # espera o rollout terminar (pods antigos saírem) para não verificar um pod em encerramento
  local dep
  dep="$(K -n "$NAMESPACE" get deploy -l "$sel" -o jsonpath='{.items[0].metadata.name}')"
  [[ -n "$dep" ]] && K -n "$NAMESPACE" rollout status "deploy/$dep" --timeout=300s
  for _ in $(seq 1 60); do
    [[ -z "$(K -n "$NAMESPACE" get pods -l "$sel" -o jsonpath='{.items[?(@.metadata.deletionTimestamp)].metadata.name}')" ]] && break
    sleep 3
  done
  log "Rollout:"; K -n "$NAMESPACE" get pods -l "$sel" -o wide
  K -n "$NAMESPACE" wait --for=condition=Ready pod -l "$sel" --timeout=180s

  log "Imagens em execução:"
  K -n "$NAMESPACE" get pods -l "$sel" -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{.spec.containers[0].image}{"\n"}{end}'

  local pod; pod="$(K -n "$NAMESPACE" get pods -l "$sel" -o jsonpath='{.items[0].metadata.name}')"
  log "Versão do controller / nginx em $pod:"
  K -n "$NAMESPACE" exec "$pod" -- /nginx-ingress-controller --version 2>&1 | sed 's/^/    /' || warn "falha ao obter versão do controller"
  K -n "$NAMESPACE" exec "$pod" -- nginx -v 2>&1 | sed 's/^/    /' || true

  log "HTTP/2 no nginx.conf:"
  K -n "$NAMESPACE" exec "$pod" -- sh -c "grep -E 'http2' /etc/nginx/nginx.conf | head -5" 2>&1 | sed 's/^/    /' || true
  [[ "$DISABLE_HTTP2" == "yes" ]] && warn "HTTP/2 está desabilitado por mitigação; reabilite após confirmar o fix no fork"

  log "Erros recentes nos logs (últimos 5 min):"
  local errs; errs="$(K -n "$NAMESPACE" logs -l "$sel" --since=5m --tail=-1 2>&1 | grep -E '^[EF][0-9]{4} |\[(emerg|alert|crit)\]' | tail -10 || true)"
  if [[ -n "$errs" ]]; then warn "erros encontrados:"; sed 's/^/    /' <<<"$errs"; else log "    nenhum erro (E/F do controller, emerg/alert/crit do nginx)"; fi

  log "IngressClass e Ingress:"
  K get ingressclass
  K get ingress -A --no-headers | wc -l | xargs echo "    total de ingresses:"
  log "Teste manual recomendado: curl -vk --http2 https://<host> e rotas críticas."
}

# ---------- rollback ----------
cmd_rollback() {
  need helm
  load_state
  [[ -n "${ORIGINAL_REVISION:-}" ]] || die "sem revisão original salva (rode 'backup' antes de qualquer apply)"
  log "Rollback do '$RELEASE' ($NAMESPACE) para a revisão $ORIGINAL_REVISION (imagem original: ${ORIGINAL_IMAGE:-?})"
  confirm "Confirmar rollback?"
  H -n "$NAMESPACE" rollback "$RELEASE" "$ORIGINAL_REVISION" --wait --timeout "$HELM_TIMEOUT"
  log "Rollback concluído"
}

case "${1:-}" in
  backup)   cmd_backup ;;
  check)    cmd_check ;;
  prepare)  cmd_prepare ;;
  diff)     cmd_diff ;;
  apply)    cmd_apply ;;
  verify)   cmd_verify ;;
  rollback) cmd_rollback ;;
  all)      cmd_backup; cmd_check; cmd_prepare; cmd_diff; cmd_apply; cmd_verify ;;
  *) sed -n '2,15p' "$0"; exit 1 ;;
esac
