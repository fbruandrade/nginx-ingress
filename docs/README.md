> **Histórico:** documento da avaliação inicial (forks de terceiros). O caminho adotado foi a **build própria** (`src/`, hoje nginx 1.30.9) em vez de fork de terceiros. Resumo, status e
> guia da operação: `docs/STATUS.md` e `docs/OPERACAO.md`. Este arquivo documenta o script genérico (`scripts/ingress-fork-upgrade.sh`).

# Troca do ingress-nginx por fork com backport das CVEs do nginx 1.30.7

## Contexto
- O nginx **1.30.7** (18/11/2026) corrige 10 vulnerabilidades, entre elas **CVE-2026-123007** (RCE crítico em HTTP/2, com exploit público), **CVE-2026-123633** e **CVE-2026-118899**.
- O `kubernetes/ingress-nginx` foi **aposentado em março de 2026** (última versão 1.15.1). **Não haverá chart/imagem oficial** com essas correções.
- Solução de curto prazo: usar uma imagem de **fork mantido por terceiros** (HeroDevs NES, Chainguard, comunidade) e, em paralelo, planejar migração (Gateway API / F5 NGINX Ingress).

> As fontes sobre as CVEs são blogs de segurança e páginas de vendors. Confirme no advisory oficial do nginx e com o fornecedor do fork se o fix da CVE-2026-123007 está incluído **antes** de considerar o ambiente protegido.

## Arquivos
| Arquivo | Função |
|---|---|
| `ingress-fork-upgrade.sh` | Script principal (backup, check, prepare, diff, apply, verify, rollback) |
| `config.env.example` | Parâmetros; copie para `config.env` |
| `backup/<timestamp>/` | Gerado: values, manifest, histórico, ingresses |
| `values-new/` | Gerado: `values-current.yaml`, `values-override.yaml`, `values-final.yaml` |
| `work/state.env` | Gerado: revisão original usada no rollback |

## Pré-requisitos
`helm` (>=3.8), `kubectl`, `jq`, `yq` (mikefarah v4). Opcionais: `docker`, `trivy`, `cosign`, plugin `helm-diff`
(`helm plugin install https://github.com/databus23/helm-diff`).

## Passo a passo
```bash
cd ~/nginx-ingress/scripts
cp config.env.example config.env && $EDITOR config.env   # preencha FORK_* (e RELEASE/NAMESPACE se não autodetectar)
chmod +x ingress-fork-upgrade.sh

kubectl config current-context        # CONFIRA o cluster antes de qualquer coisa

scripts/ingress-fork-upgrade.sh backup      # 1. extrai values da instalação atual (somente leitura)
scripts/ingress-fork-upgrade.sh check       # 2. valida a imagem do fork (nginx -V, trivy, cosign)
scripts/ingress-fork-upgrade.sh prepare     # 3. gera values-new/ (values atuais + override da imagem)
scripts/ingress-fork-upgrade.sh diff        # 4. REVISE o diff
scripts/ingress-fork-upgrade.sh apply       # 5. helm upgrade --atomic (pede confirmação)
scripts/ingress-fork-upgrade.sh verify      # 6. valida pods, versão do nginx, HTTP/2, logs
```
`scripts/ingress-fork-upgrade.sh all` encadeia tudo. **Rode primeiro em homologação.**

## O que o script altera
Mantém integralmente os values extraídos da instalação atual e sobrepõe apenas:
- `controller.image.{registry,image,tag,digest,digestChroot}` → imagem do fork;
- opcional `controller.config.use-http2: "false"` (`DISABLE_HTTP2=yes`) como mitigação da CVE-2026-123007;
- opcional `imagePullSecrets` (`IMAGE_PULL_SECRETS`).

O chart permanece o **oficial na mesma versão instalada** (`CHART_MODE=upstream`), o que minimiza mudanças de manifest. Use `CHART_MODE=fork` só se o fork exigir o chart dele.

## Rollback
- Automático: `helm upgrade --atomic` reverte se o rollout não ficar saudável.
- Manual: `scripts/ingress-fork-upgrade.sh rollback` (volta à revisão salva no backup).
- Total: os manifests/ingresses originais estão em `backup/<timestamp>/`.

## Pontos de atenção
1. **Cluster correto:** o script usa o contexto atual (ou `KUBE_CONTEXT`). Confirme antes do `apply`.
2. **Registry:** espelhe a imagem do fork no registry interno após scan e fixe por **digest**.
3. **Variante chroot:** se `controller.image.chroot=true`, o fork precisa publicar essa variante.
4. **Imagem do webhook (`kube-webhook-certgen`):** não é trocada; continua a do chart.
5. **imagePullSecrets:** listas no Helm são substituídas, não mescladas.
6. **Snippets:** `allowSnippetAnnotations=true` amplia a superfície de ataque; o script apenas avisa.
7. **Sigilo:** `backup/` pode conter dados sensíveis; não versione.
8. **HTTP/2 desabilitado** reduz performance e pode afetar gRPC. Reabilite depois de validar o fix.
9. **Dependência de terceiro:** cada nova CVE do nginx dependerá do fornecedor do fork. Planeje a migração de longo prazo.

## Checklist pós-aplicação
- [ ] `verify` mostra imagem do fork e versão do nginx esperada
- [ ] Pods Ready, sem erros no log
- [ ] Rotas críticas respondendo (HTTP/1.1 e, se habilitado, HTTP/2), TLS ok
- [ ] Métricas/alertas normais
- [ ] Fornecedor confirmou CVE-2026-123007/123633/118899 corrigidas
- [ ] Mitigação HTTP/2 removida (se aplicável)
- [ ] ADR/plano de migração aberto
