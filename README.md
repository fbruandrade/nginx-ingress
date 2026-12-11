# ingress-nginx com nginx 1.30.9

Build própria do **[ingress-nginx](https://github.com/kubernetes/ingress-nginx)** (controller `v1.15.1`, a última versão
do projeto, aposentado em março de 2026) com o **nginx atualizado de 1.27.1 para 1.30.9**, que corrige as CVEs publicadas
desde então, incluindo a **CVE-2026-123007** (RCE em HTTP/2) e a **CVE-2026-141128** (segfault em TLS 1.3 com keepalive).

Inclui: imagem multi-arch (**amd64 + arm64**) publicada no Docker Hub, chart Helm, scripts para **atualizar um ingress-nginx
existente** com backup, diff e reversão automática, e para **instalar um controller novo**.

| Componente | Versão |
|---|---|
| Controller ingress-nginx | `v1.15.1` (upstream) |
| nginx | **`1.30.9`** (upstream 1.15.1 usa 1.27.1) |
| Imagem | `docker.io/fandrade/ingress-nginx-controller:v1.15.1-nginx1.30.9-r2` |
| Digest (multi-arch) | `sha256:822fbee341dd848375b3374632853472d0695c25d257c29daa4db648bb7b5db0` |
| Chart Helm | `ingress-nginx` `4.15.1-nginx1.30.9.2` (`src/dist/`) |

> **Atenção:** esta combinação não é suportada pelo projeto original. Ela passou por testes de runtime e por testes em
> cluster (ver [Testes](#testes)), mas valide no seu ambiente antes de produção. Veja [Riscos](#riscos).

---

## Sumário
- [Pré-requisitos](#pré-requisitos)
- [Instalar um ingress controller novo](#instalar-um-ingress-controller-novo)
- [Atualizar um ingress-nginx existente](#atualizar-um-ingress-nginx-existente)
- [Voltar à versão anterior (rollback)](#voltar-à-versão-anterior-rollback)
- [Usar um registry interno (Harbor)](#usar-um-registry-interno-harbor)
- [Construir a partir do código](#construir-a-partir-do-código)
- [Testes](#testes)
- [Segurança](#segurança)
- [Estrutura do repositório](#estrutura-do-repositório)
- [Riscos](#riscos)

## Pré-requisitos
- Kubernetes com acesso ao Docker Hub (ou a um registry interno com a imagem copiada).
- `kubectl` e `helm` (3.8+ ou 4.x). Para os scripts de atualização: `jq` e `yq` também.
- Para construir as imagens: Docker com buildx, Go 1.26+ e git (ver [Construir](#construir-a-partir-do-código)).

```bash
git clone git@github.com:fbruandrade/nginx-ingress.git
cd nginx-ingress
```

## Instalar um ingress controller novo
O chart já aponta para a imagem publicada (com digest), então a instalação padrão não precisa de `--set`:

```bash
helm install ingress-nginx src/dist/ingress-nginx-4.15.1-nginx1.30.9.2.tgz \
  --namespace ingress-nginx --create-namespace --wait
```

Para ter **mais de um controller** no mesmo cluster (por exemplo, ao lado de um existente), use uma IngressClass própria:

```bash
helm install ingress-interno src/dist/ingress-nginx-4.15.1-nginx1.30.9.2.tgz \
  --namespace ingress-interno --create-namespace --wait \
  --set controller.ingressClassResource.name=interno \
  --set controller.ingressClassResource.controllerValue=k8s.io/ingress-interno \
  --set controller.ingressClass=interno
```

Os demais parâmetros são os do chart oficial (`helm show values src/dist/ingress-nginx-4.15.1-nginx1.30.9.2.tgz`). Por exemplo:
`--set controller.replicaCount=3`, `--set controller.service.type=ClusterIP`,
`--set controller.ingressClassResource.default=true`, ou um arquivo `-f meus-values.yaml`.

Conferir:
```bash
kubectl -n ingress-nginx get pods,svc
kubectl -n ingress-nginx exec deploy/ingress-nginx-controller -- nginx -v   # nginx version: nginx/1.30.9
```

## Atualizar um ingress-nginx existente
Para clusters que **já têm o ingress-nginx instalado via Helm** (qualquer versão do chart oficial). O script preserva os
values atuais e troca o chart e a imagem.

### 1. Configurar
```bash
cd scripts
cp config.env.example config.env     # se ainda não existir
```
Em `config.env`, ajuste ao menos:

| Variável | O que é |
|---|---|
| `KUBE_CONTEXT` | Contexto do kubectl do cluster alvo (evita aplicar no cluster errado) |
| `RELEASE`, `NAMESPACE` | Release e namespace do ingress-nginx (vazio = autodetecta se houver só um) |
| `FORK_REGISTRY`, `FORK_IMAGE`, `FORK_TAG`, `FORK_DIGEST` | Imagem. O padrão é a do Docker Hub; troque se usar um registry interno |
| `HELM_TIMEOUT` | Tempo máximo do upgrade (padrão 10m) antes da reversão automática |

### 2. Simular (não altera nada)
```bash
./atualizar-ingress.sh --simular
```
Faz o backup dos values e do manifest atuais (`scripts/backup/<data-hora>/`), gera os values novos (`scripts/values-new/`) e
mostra o que muda. Confira se só a imagem e o chart mudam.

### 3. Aplicar
```bash
./atualizar-ingress.sh
```
Pede que você digite o nome do contexto para confirmar e então faz:
backup → values novos → diff → `helm upgrade` com reversão automática → verificação (versão do nginx, logs, IngressClass).

- Se os pods novos não ficarem saudáveis dentro do `HELM_TIMEOUT`, o Helm reverte (`--atomic` no Helm 3;
  `--rollback-on-failure --wait=legacy` no Helm 4).
- Um watchdog garante que o script nunca espera mais que `HELM_TIMEOUT` + 2 min. Se estourar, ele interrompe o Helm e volta
  para a revisão salva no backup, com a mensagem `Upgrade NÃO aplicado; ambiente revertido`.
- O rolling update mantém os pods antigos atendendo enquanto os novos sobem.

### 4. Conferir
```bash
./atualizar-ingress.sh --status      # imagem e versão do nginx em cada pod
```

### Pacote para o time de operações
Para entregar a quem não vai clonar o repositório:
```bash
scripts/empacotar-entrega.sh         # gera entrega/ingress-nginx-entrega.tgz (+ .sha256)
```
O pacote contém `scripts/` (com o `config.env` atual), o chart e um `LEIA-ME.md` (o guia `docs/OPERACAO.md`). Quem recebe
só precisa extrair e rodar `scripts/atualizar-ingress.sh --simular` e depois `scripts/atualizar-ingress.sh`.

### Atualização manual (sem os scripts)
```bash
helm -n <ns> get values <release> > values-atuais.yaml
helm -n <ns> upgrade <release> src/dist/ingress-nginx-4.15.1-nginx1.30.9.2.tgz -f values-atuais.yaml --reset-values \
  --set controller.image.registry=docker.io \
  --set controller.image.image=fandrade/ingress-nginx-controller \
  --set controller.image.tag=v1.15.1-nginx1.30.9-r2 \
  --set controller.image.digest=sha256:822fbee341dd848375b3374632853472d0695c25d257c29daa4db648bb7b5db0 \
  --set controller.image.digestChroot="" \
  --atomic --wait --timeout 10m        # Helm 4: --rollback-on-failure --wait=legacy
```

## Voltar à versão anterior (rollback)
```bash
cd scripts
./atualizar-ingress.sh --rollback    # volta para a revisão registrada no último backup
```
Ou manualmente: `helm -n <ns> history <release>` e `helm -n <ns> rollback <release> <revisão>`.

## Usar um registry interno (Harbor)
A imagem é a mesma em qualquer registry: o digest do manifest multi-arch não muda ao copiar.
```bash
# copia do Docker Hub (ou envia as imagens locais, se existirem) + publica o chart como OCI + grava o digest em config.env
ROBOT_HARBOR='<token do robot>' scripts/publicar-harbor.sh
```
Variáveis: `HARBOR` (padrão `harbor.fandrade.com.br`), `PROJECT` (`devops`), `ROBOT_USER` (`robot$harbor`). O token é lido só do
ambiente e enviado por `--password-stdin`; não aparece em argumentos nem em logs. Depois, em `config.env`:
`FORK_REGISTRY=<seu harbor>` e `FORK_IMAGE=<projeto>/ingress-nginx/controller`.

Cópia manual para qualquer registry:
```bash
docker buildx imagetools create -t <registry>/<repo>:v1.15.1-nginx1.30.9-r2 \
  docker.io/fandrade/ingress-nginx-controller:v1.15.1-nginx1.30.9-r2
```

## Construir a partir do código
O código do upstream não é versionado aqui, só as mudanças (`src/patches/`). Detalhes em [`src/README.md`](src/README.md).
```bash
cd src
./preparar-fonte.sh                  # clona kubernetes/ingress-nginx@controller-v1.15.1 e aplica os patches
for p in linux/arm64 linux/amd64; do
  PLATFORM=$p ./build.sh nginx-base  # nginx 1.30.9 + módulos (lento; amd64 em Mac ARM roda emulado)
  PLATFORM=$p ./build.sh controller
  PLATFORM=$p ./build.sh verify
  PLATFORM=$p ./tests/smoke.sh local/ingress-nginx-controller:v1.15.1-nginx1.30.9-r2-${p#linux/}
done
./build.sh chart
REGISTRY=docker.io/<usuário> CTRL_REPO=ingress-nginx-controller BASE_REPO=ingress-nginx-nginx-base ./build.sh push
```
Para uma versão nova do nginx, veja "Atualizar o nginx no futuro" em `src/README.md`.

## Testes
- **Runtime da imagem** (`src/tests/smoke.sh`, 13 verificações): todos os módulos dinâmicos carregam; HTTP/1.1; HTTP/2 sobre
  TLS; TLS 1.3 e 1.2; o Lua do controller; njs; brotli; headers-more; ModSecurity (bloqueia e permite); proxy-protocol;
  estabilidade. **13/13 em amd64 e arm64**, iguais aos da imagem oficial usada como controle.
- **Cluster isolado** (Docker Desktop, `tests-docker-desktop/`, relatório em `docs/TESTE-DOCKER-DESKTOP.md`):
  instalação da versão oficial com values de produção, atualização com os scripts deste repositório sob carga contínua
  (0 erros na primeira troca), atualização 1.30.7 → 1.30.9 baixando do Docker Hub, falha forçada com reversão automática,
  rollback, instalação de um segundo controller e testes funcionais (TLS, HTTP/2, rewrite, redirect, HSTS).

## Segurança
Scans de 2026-12-11 (relatório completo em [`docs/SEGURANCA.md`](docs/SEGURANCA.md), dados brutos em `security/reports/`):

| Verificação | Build própria 1.30.9-r2 | Oficial 1.15.1 (controle) |
|---|---|---|
| CVEs do nginx | **0** | 26 (7 críticas, incl. CVE-2026-123007) |
| Vulnerabilidades (Trivy, amd64 e arm64) | **0** | 365 |
| Vulnerabilidades com correção disponível (Grype) | **0** | 364 |
| Assinatura PGP do tarball do nginx | Válida; sha256 verificado no build | — |
| Segredos no histórico git (gitleaks) | Nenhum | — |
| Chart (Trivy config, kube-linter) | Igual ao chart oficial | — |

- A `-r2` corrigiu as 27 CVEs das dependências Go da `-r1`, com Go 1.27.5 e `x/net`, `x/text`, `x/sys` e `otel` atualizados.
- O Grype ainda lista achados em gRPC, que são **falsos positivos** (CVEs do gRPC-Go; a imagem tem o gRPC C++ do Alpine), e
  6 médios do Alpine sem correção publicada.
- A imagem não é assinada. O SBOM (CycloneDX) das duas arquiteturas está em `security/reports/sbom-controller-*.cdx.json`.

Para repetir (as ferramentas rodam via Docker, nada é instalado):
```bash
security/scan-imagens.sh    # Trivy + Grype na imagem publicada e na oficial
security/scan-repo.sh       # gitleaks, ShellCheck, Trivy config + kube-linter no chart, hadolint
```

## Estrutura do repositório
| Caminho | Conteúdo |
|---|---|
| `scripts/atualizar-ingress.sh` | Ponto de entrada da operação: `--simular`, aplicar, `--status`, `--rollback` |
| `scripts/ingress-fork-upgrade.sh` | Motor: `backup`, `check`, `prepare`, `diff`, `apply`, `verify`, `rollback` |
| `scripts/config.env` / `config.env.example` | Configuração (cluster, release, imagem, chart) |
| `scripts/publicar-harbor.sh` | Publica imagens (multi-arch) e chart (OCI) num Harbor |
| `scripts/empacotar-entrega.sh` | Gera o pacote para o time de operações |
| `src/` | Build: `preparar-fonte.sh`, `patches/`, `build.sh`, `tests/`, `dist/` (chart) |
| `security/` | Scripts de scan (`scan-imagens.sh`, `scan-repo.sh`) e relatórios (`reports/`, inclui SBOM) |
| `tests-docker-desktop/` | Manifests e script dos testes em cluster isolado |
| `docs/` | `OPERACAO.md` (guia da operação), `SEGURANCA.md` (relatório de scans), `STATUS.md`, `TESTE-DOCKER-DESKTOP.md`, `EXECUCAO.md` e `README.md` (histórico da avaliação) |

Não versionados (ver `.gitignore`): backups e values gerados pelos scripts (podem conter dados sensíveis), o fonte do
upstream (`src/ingress-nginx/`), tarballs de imagens, logs e o pacote gerado.

## Riscos
- **Sem suporte do upstream.** O ingress-nginx foi aposentado. Novas CVEs do nginx exigem novo build; vulnerabilidades do
  próprio controller (Go, annotations) não são corrigidas aqui.
- **Módulos fixados para nginx 1.27.1** (lua-nginx-module, njs, ModSecurity, OpenTelemetry, geoip2) rodando no 1.30.9:
  cobertos pelos testes, mas sem homologação longa em produção.
- **Imagem não assinada.** Na data dos scans não havia vulnerabilidades com correção disponível (ver [Segurança](#segurança)),
  mas surgem novas com o tempo.
  Rode `security/scan-imagens.sh` periodicamente e, se possível, copie a imagem para um registry interno.
- **Salto de versão.** Se o seu cluster está num controller antigo (1.11, 1.12…), leia o changelog do upstream até a 1.15
  (annotations, defaults e flags mudaram) e teste em homologação.
- Em cada troca de pod do controller, conexões em andamento podem falhar pontualmente (mesmo comportamento da imagem oficial).
  Clientes com retry não percebem.

Projeto derivado do [kubernetes/ingress-nginx](https://github.com/kubernetes/ingress-nginx) (Apache License 2.0), com os
patches do [OpenResty](https://github.com/openresty/openresty).
