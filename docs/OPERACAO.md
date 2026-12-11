# Atualização do ingress-nginx (nginx 1.30.9) — guia da operação

Objetivo: trocar o controller do ingress-nginx pela build própria com **nginx 1.30.9**
(corrige, entre outras, CVE-2026-123007 — RCE em HTTP/2 —, CVE-2026-123633, CVE-2026-118899 (1.30.7),
CVE-2026-132779 (1.30.8) e CVE-2026-141128 — segfault em TLS 1.3 com keepalive — e mais 5 da 1.30.9).

## Antes de começar (2 min)
1. Estar na rede/VPN que alcança o cluster e o Harbor (`harbor.fandrade.com.br`).
2. Ter `kubectl`, `helm` (>= 3.8), `yq` e `jq` instalados.
3. Conferir o cluster: `kubectl config current-context` (deve ser `microk8s`).
4. Fazer em **janela de mudança**. O ingress atende Harbor, Keycloak, Grafana, n8n e Kroki.

## Executar (um comando)
```bash
cd scripts
./atualizar-ingress.sh --simular   # opcional: backup + diff, sem alterar nada
./atualizar-ingress.sh             # aplica (pede para digitar o nome do cluster)
```
O script faz, em ordem: backup dos values atuais → gera os values novos → mostra o diff →
`helm upgrade` com reversão automática (Helm 3: `--atomic`; Helm 4: `--rollback-on-failure --wait=legacy`). Se em 10 min + 2 min
não concluir, o script interrompe e volta sozinho para a versão anterior, com a mensagem "Upgrade NÃO aplicado; ambiente revertido" → verifica nginx e logs.

## Conferir o resultado
```bash
./atualizar-ingress.sh --status    # imagem e versão do nginx em cada pod
```
Esperado: 3 pods `Running` e `nginx/1.30.9`. Teste os sites: harbor, sso, grafana, n8n-internal, kroki.

## Se algo der errado
```bash
./atualizar-ingress.sh --rollback  # volta para a revisão anterior (nginx 1.25.5 / controller 1.11.2)
```
Os backups ficam em `scripts/backup/<data-hora>/` (podem conter dados sensíveis; não versionar).

## Observações
- Imagem: `config.env` aponta para o Harbor; a mesma imagem (mesmo digest) está pública no Docker Hub
  (`FORK_REGISTRY=docker.io`, `FORK_IMAGE=fandrade/ingress-nginx-controller`), o que evita depender do Harbor.
- Com o Harbor, o pull da imagem passa pelo próprio ingress (o Harbor é servido por ele). O rolling update mantém pods antigos no ar
  enquanto os novos puxam a imagem; se o pull falhar, o script reverte (testado: 72 s com timeout de 1 min, sem impacto no tráfego).
- Os values atuais são preservados; só a imagem muda. O chart é o do ingress-nginx 4.15.1 (antes 4.11.2): nomes de recursos e
  selectors idênticos (validado com `helm template`).
- Versão 1.15.1 do controller é a última do upstream (projeto aposentado). Novas CVEs exigem novo build (ver `src/README.md`).
