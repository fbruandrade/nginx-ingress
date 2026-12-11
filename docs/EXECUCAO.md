# Registro de execução — ingress-nginx → fork com backport de CVEs

Data: 2026-12-02 | Cluster: contexto `microk8s` (admin)

## Status
| Etapa | Status |
|---|---|
| 1. Identificar cluster e release | Concluída |
| 2. Backup (somente leitura) | Concluída |
| 3. Levantamento do estado atual | Concluída |
| 4. Escolha/validação do fork (check) | **Pendente — depende de decisão** |
| 5. prepare / diff | Pendente (depende do passo 4) |
| 6. apply | **Não executado** |
| 7. verify | Pendente |

**Nenhuma alteração foi feita no cluster.** Só houve comandos de leitura.

## Passos executados

### 1. Contexto e release
```bash
kubectl config current-context        # microk8s
helm list -A                          # release: ingress | ns: ingress | chart ingress-nginx-4.11.2 | app 1.11.2
```

### 2. Backup
```bash
cd ~/nginx-ingress
RELEASE=ingress NAMESPACE=ingress ./ingress-fork-upgrade.sh backup
```
Saída em `work/01-backup.log`. Arquivos em `backup/20261202-101547/`:
`values-current.yaml`, `values-all.yaml`, `manifest.yaml`, `release-all.txt`, `history.json`, `release-info.json`,
`ingressclasses.yaml`, `ingresses.yaml`, `workloads.yaml`, `pods.txt`.
Revisão original salva em `work/state.env` (revisão **1**) para rollback.

### 3. Estado atual (`work/02-estado-atual.log`)
- Controller: **v1.11.2**, nginx **1.25.5**, imagem `registry.k8s.io/ingress-nginx/controller:v1.11.2@sha256:d5f8217f…`
- 3 réplicas (nós k8s-01 e k8s-03), todas Running. Reinícios: 49, 28 e 1.
- Service LoadBalancer `192.168.68.201` (80/443), `externalTrafficPolicy: Local`, `proxy-protocol: true`.
- IngressClasses: `nginx`, `prod` (gerenciada por este release, `k8s.io/prod-ingress-nginx`) e `public`.
- 7 recursos Ingress no cluster.
- **HTTP/2 habilitado** (`use-http2: "true"`, ocorrências em `nginx.conf`).

## Achados importantes
1. **O nginx 1.25.5 está muito atrás da 1.30.7.** A CVE-2026-123007 afeta as versões 1.9.5 a 1.31.8 com HTTP/2, então o ambiente está exposto. O controller 1.11.2 também está bem antes do último upstream (1.15.x), então o fork exigiria um salto de várias versões menores. Isso pede teste em homologação e leitura das release notes do 1.12 ao 1.15 (annotations, flags e defaults removidos).
2. **O release foi instalado com 1 revisão só.** O rollback manual volta para a revisão 1, que é a atual. Por isso o `--atomic` e o backup de `values-current.yaml` são a proteção real.
3. **Reinícios frequentes** nas réplicas t5q77 (49) e w7prd (28). Vale investigar a causa antes da troca (OOM, probes etc.), para não confundir com efeito do upgrade.
4. **Três IngressClasses, um só release.** Este release gerencia só a `prod`. As classes `nginx` e `public` (`k8s.io/ingress-nginx`) devem ser servidas por outro controller que não aparece no `helm list`. **Verificar se há outro controller vulnerável rodando** (kubectl get pods -A | grep -i ingress).
5. **Mitigação imediata possível sem trocar imagem:** `use-http2: "false"`. Impacto: clientes caem para HTTP/1.1 e gRPC pode quebrar. Não aplicada.

## Por que o apply não foi feito
- Falta a decisão do fork (registry, imagem, tag e digest) e a confirmação de que ele corrige a CVE-2026-123007. Sem isso o `apply` não tem o que aplicar.
- O release controla o tráfego de entrada de um cluster que hospeda gitlab, harbor, keycloak e pix-prod. Aplicar sem homologação e sem janela combinada é risco alto.

## Próximos passos
1. Definir o fork e preencher `config.env` (`FORK_REGISTRY`, `FORK_IMAGE`, `FORK_TAG`, `FORK_DIGEST`).
2. `./ingress-fork-upgrade.sh check` → `prepare` → `diff` e revisar.
3. Decidir se aplica a mitigação `DISABLE_HTTP2=yes` agora.
4. Janela de mudança, `apply`, depois `verify`.
5. Checar o outro controller das classes `nginx`/`public`.

## Rollback
```bash
cd ~/nginx-ingress && ./ingress-fork-upgrade.sh rollback
```
Alternativa completa: reaplicar `backup/20261202-101547/values-current.yaml` com o chart `ingress-nginx` 4.11.2.

---

## Avaliação do fork de comunidade (2026-12-02) — REPROVADO para produção

Candidato: `Kuzmenko-Pavel/ingress-nginx-neo` (o `Kuzmenko-Pavel/ingress-nginx` citado numa busca anterior retorna 404).
Evidências brutas: `work/03-comunidade-github.log`.

| Critério | Achado |
|---|---|
| Versão do nginx no HEAD | `images/nginx/rootfs/build.sh` define `NGINX_VERSION=1.27.1` → **vulnerável** às CVEs da 1.30.7 |
| Commits sobre CVEs/nginx | Nenhum nos últimos 100 commits (só testes, docs e bumps do dependabot) |
| Releases/tags | **Nenhum** (API retorna 0), apesar do README prometer imagens assinadas e chart por digest |
| Imagens no ghcr | Não verificável sem autenticação (HTTP 401); sem release, nada a puxar com segurança |
| Mantenedor | 1 pessoa, 1 estrela, 0 forks, repo criado em 2026-10-01; contribuições também de agente de IA |
| Compatibilidade | Chart `ingress-nginx-neo` com nomes de recurso diferentes (exige `nameOverride=ingress-nginx` para migrar) |
| Suporte/SLA | Nenhum |

Conclusão: o projeto não corrige as CVEs do nginx 1.30.7 e não tem release publicável. Não usar.
Nota: a mesma busca citou um PR "v1.15.2: nginx CVE backports" no repositório que hoje dá 404. Não há como auditá-lo.
