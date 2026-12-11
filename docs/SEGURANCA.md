# Relatório de segurança — 2026-12-11

> **Atualização (r2):** as 27 CVEs das dependências Go da `-r1` foram corrigidas na imagem
> `v1.15.1-nginx1.30.9-r2@sha256:822fbee3…`. **Trivy: 0 vulnerabilidades** (amd64 e arm64); **Grype: 0 com correção disponível**.
> O tarball do nginx agora é verificado por sha256 no build. Detalhes na [seção 0](#0-release-r2-correções).
> As seções 1 a 4 descrevem a análise da `-r1`, que motivou a `-r2`.

Escopo original: a imagem publicada (`docker.io/fandrade/ingress-nginx-controller:v1.15.1-nginx1.30.9-r1@sha256:d10bd0c2…`, amd64 e arm64),
o chart `4.15.1-nginx1.30.9.1`, os scripts e o histórico git deste repositório. Como controle, a imagem e o chart **oficiais**
do ingress-nginx 1.15.1 (`registry.k8s.io/ingress-nginx/controller:v1.15.1`, chart `4.15.1`).

Ferramentas (imagens Docker oficiais, nada instalado no host): Trivy 0.77.0, Grype 0.122.1, gitleaks 8.30.1,
ShellCheck 0.12.0, hadolint 2.16.1, kube-linter 0.8.3, GnuPG (Alpine 3.23). Relatórios brutos em `security/reports/`.

## Resumo
| Verificação | Resultado |
|---|---|
| CVEs do **nginx** na imagem | **0** (a oficial, com nginx 1.27.1, tem 26: 7 críticas, incluindo CVE-2026-123007 e CVE-2026-123633) |
| CVEs em pacotes do **Alpine** (Trivy) | **0** (a oficial tem 295) |
| CVEs em **dependências Go** do controller | 27 (9 altas, 9 médias, 9 sem classificação), **todas com correção disponível** — ver ação recomendada |
| Achados "críticos" do Grype em gRPC | **Falsos positivos** (CVEs do gRPC-Go casadas com o pacote gRPC C++ do Alpine) |
| Assinatura PGP do tarball do nginx 1.30.9 | **Válida** (chave 4338 7825 DDB1 BB97 EC36 BA5D 007C 8D7C 15D8 7369, Roman Arutyunyan / nginx) |
| Segredos no histórico git (gitleaks) | **Nenhum** |
| Scripts (ShellCheck, warning+) | 7 avisos encontrados → **corrigidos**, 0 restantes |
| Configuração do chart (Trivy config, kube-linter) | Achados **idênticos aos do chart oficial** (inerentes ao ingress-nginx) |
| Dockerfiles (hadolint) | Só avisos de estilo nos Dockerfiles do upstream (`apk add` sem versão fixa) |
| SBOM | CycloneDX, 234 componentes por arquitetura (`security/reports/sbom-controller-*.cdx.json`) |

## 0. Release r2: correções
Imagem: `docker.io/fandrade/ingress-nginx-controller:v1.15.1-nginx1.30.9-r2@sha256:822fbee341dd848375b3374632853472d0695c25d257c29daa4db648bb7b5db0`
(chart `4.15.1-nginx1.30.9.2`). O nginx e a imagem base não mudaram; só o binário Go do controller foi recompilado.

| Mudança | Antes (r1) | Depois (r2) |
|---|---|---|
| Compilador Go | 1.27.4 | **1.27.5** (`GOTOOLCHAIN` fixado em `src/build.sh`) |
| `golang.org/x/net` | 0.52.0 | **0.64.0** |
| `golang.org/x/text` | 0.35.0 | **0.44.0** |
| `golang.org/x/sys` | 0.42.0 | **0.50.0** |
| `go.opentelemetry.io/otel` / `trace` | 1.42.0 | **1.47.0** |
| Arrastadas pelo `x/net` | — | `x/crypto` 0.60.0, `x/term` 0.48.0, `x/sync` 0.25.0, `x/mod` 0.42.0, `x/tools` 0.52.0 |
| Tarball do nginx | baixado sem verificação | **sha256 verificado no build** (falha se não bater) |

| Scan | r1 | **r2** |
|---|---|---|
| Trivy (amd64 / arm64) | 27 / 27 | **0 / 0** |
| Grype (amd64) | 66 (16 com correção) | **50 (0 com correção)**: 44 falsos positivos de gRPC (seção 1.2) + 6 médios do Alpine sem correção publicada (busybox CVE-2025-60876, patch CVE-2026-56288/56289, nghttp2 CVE-2026-58055) |

Validação da r2:
- **Testes unitários do controller** (Linux, Go 1.27.5): mesmo resultado antes e depois da atualização. As falhas existentes são de
  ambiente (`cmd/nginx`, `store`, `flags` precisam de `/etc/ingress-controller` e portas do pod real) e ocorrem igual no código original.
- O módulo `golang.org/x/crypto/openpgp` (deprecated), que o `go mod tidy` passou a listar, é usado só pelos `magefiles` (ferramenta
  de release do upstream). Conferido com `go version -m` que ele **não está** no binário do controller.
- Teste de runtime da imagem: 13/13 em amd64 e arm64.
- Cluster (Docker Desktop): upgrade `-r1` → `-r2` com `atualizar-ingress.sh`, imagem baixada do Docker Hub, sem erros; **webhook de
  admissão** (código Go) rejeitando um Ingress inválido e aceitando um válido; health 200; tráfego TLS 1.3/1.2, HTTP/2, rewrite,
  redirect, HSTS ok (`tests-docker-desktop/teste-funcional.sh`).

## 1. Vulnerabilidades da imagem (análise da r1)
Totais (achados únicos por CVE + pacote):

| Imagem | Trivy | Grype |
|---|---|---|
| **Build própria 1.30.9 (amd64)** | 27 — HIGH 9, MEDIUM 9, UNKNOWN 9 | 66 — Critical 12, High 29, Medium 18, Unknown 7 |
| Build própria 1.30.9 (arm64) | 27 — idêntico ao amd64 | — |
| Oficial 1.15.1 (amd64), controle | 365 — CRITICAL 4, HIGH 97, MEDIUM 124, LOW 129, UNKNOWN 11 | 461 — Critical 68, High 248, Medium 116, Low 21, Unknown 8 |

A diferença para a oficial vem de dois fatores: o nginx 1.30.9 (elimina as 26 CVEs do nginx 1.27.1) e o `apk upgrade` feito no
build (elimina as 295 CVEs de pacotes Alpine desatualizados da imagem oficial).

### 1.1 Dependências Go do controller (achados reais)
Todos estão nos binários Go (`/nginx-ingress-controller`, `/dbg`, `/wait-shutdown`), herdados do `go.mod` do controller 1.15.1
e do compilador usado no build:

| Componente | Versão na imagem | Corrigido em | CVEs |
|---|---|---|---|
| `golang.org/x/net` | 0.52.0 | 0.64.0 cobre todas | 17 (7 HIGH, 8 MEDIUM, 2 sem classificação; inclui a crítica GO-2026-6612 no Grype) |
| `golang.org/x/text` | 0.35.0 | 0.41.0 | 2 HIGH |
| `golang.org/x/sys` | 0.42.0 | 0.44.0 | 1 |
| `go.opentelemetry.io/otel/trace` | 1.42.0 | 1.47.0 | 1 MEDIUM |
| Go stdlib | 1.27.4 | 1.27.5 | 6 (sem classificação ainda) |

Exposição: o controller não atende o tráfego dos clientes (quem atende é o nginx). Os pontos de entrada HTTP do Go são internos ao
cluster: o webhook de admissão (chamado pela API do Kubernetes) e as portas de métricas e health (10254). O risco é menor que o
de uma CVE no nginx, mas é real.

**Ação tomada:** corrigido na release `-r2` (seção 0).

### 1.2 Falsos positivos: gRPC (Grype)
O Grype aponta CVE-2026-33186 (Critical), CVE-2026-84304 e CVE-2026-84445 (High) nos 11 subpacotes `grpc-cpp 1.76.0-r2` do Alpine,
o que gera 11 das 12 "críticas". As três descrições são do **gRPC-Go** (`internal/transport/...`, `xds.NewGRPCServer`). A imagem
tem a biblioteca **gRPC C++**, usada só pelo módulo OpenTelemetry (`otel_ngx_module.so`). O casamento foi feito pelo nome do pacote
e não se aplica. O Trivy, que usa a base de segurança do Alpine, não aponta nada. A `1.76.0-r2` é a versão mais nova do Alpine 3.23.

## 2. Cadeia de suprimentos
- **Tarball do nginx:** o build do upstream baixa `nginx-1.30.9.tar.gz` de nginx.org **sem verificar** (o `sha256sum -c` está
  comentado em `images/nginx/rootfs/build.sh`). Verificado à parte: assinatura PGP válida; sha256
  `ac9d2bdee6da1f98e12eedf25775048dab2ca2253a4979f54f0402eaaf414039`. **Feito na r2:** o build verifica esse sha256 e falha se não bater. Os demais downloads (tarballs gerados pelo GitHub) seguem sem verificação, como no upstream, porque o hash desses arquivos não é estável.
- **Imagem não assinada.** Recomendação: assinar com cosign e publicar o SBOM como atestação.
- **Digest fixo:** chart e scripts usam a imagem por digest (`@sha256:d10bd0c2…`), que não muda ao copiar para outro registry.
- **Módulos de terceiros** (lua-nginx-module, njs, ModSecurity, OpenTelemetry, geoip2…) são baixados no build por commit/tag
  fixos definidos pelo upstream.

## 3. Configuração do chart (Kubernetes)
Renderizado com os valores padrão. Trivy config e kube-linter dão **os mesmos achados no chart oficial 4.15.1**: o render só
difere na imagem e nos rótulos de versão. São características do ingress-nginx:

| Achado | Por que existe | Mitigação possível |
|---|---|---|
| KSV-0041 / KSV-0113: acesso a Secrets | O controller lê os certificados TLS dos Ingress em todos os namespaces | `controller.scope.enabled=true` para limitar a um namespace (se fizer sentido) |
| KSV-0114: gerencia webhook configurations | A job de admissão (`kube-webhook-certgen`) grava o caBundle | `controller.admissionWebhooks.enabled=false` (perde a validação de Ingress) |
| KSV-0014: root filesystem gravável | O nginx gera a própria configuração em disco | Não aplicável |
| KSV-0022 / KSV-0117: capability `NET_BIND_SERVICE` | Para escutar em 80/443 sem root | Não aplicável sem mudar as portas |
| KSV-0011/15/16/18: requests/limits | O chart só define requests de CPU e memória do controller | Definir `controller.resources` nos values |
| KSV-0125: registry confiável | Política genérica | Copiar a imagem para o registry interno (Harbor) |

O controller roda como **não root** (uid 101, gid 82), com `allowPrivilegeEscalation: false` e todas as capabilities removidas,
exceto `NET_BIND_SERVICE`.

## 4. Repositório
- **gitleaks no histórico git:** nenhum segredo. Nos arquivos locais **não versionados**, o gitleaks acha fixtures de teste do
  código do upstream (`src/ingress-nginx/`) e um Secret num render de teste (`tests-docker-desktop/entrega/`). Os dois estão no
  `.gitignore`, assim como `scripts/backup/`, `scripts/work/` e `scripts/values-new/`, que podem conter values do cluster.
- O token do robot do Harbor é lido só do ambiente (`ROBOT_HARBOR`) e passado por `--password-stdin`. Conferido que não está no repositório.
- **ShellCheck:** 7 avisos corrigidos. O mais relevante foi `cmd | grep -q` com `pipefail` (SC2337), que pode dar falso
  negativo intermitente quando o `grep` encerra antes e o comando recebe SIGPIPE. Afetava a detecção do plugin helm-diff, a
  checagem do binário ELF no build e dois testes de runtime. Também removidas variáveis sem uso e adicionada uma diretiva para o
  `source` dinâmico. Testes repetidos após a correção: smoke test 13/13 e `--simular`/`verify` no cluster de teste ok.
- **hadolint:** avisos DL3018 (versões do `apk add` não fixadas) e DL3066 nos Dockerfiles do upstream. Mantidos: o build roda
  `apk upgrade` justamente para pegar as correções mais recentes.

## Como repetir
```bash
security/scan-imagens.sh    # Trivy + Grype na imagem publicada e na oficial (controle)
security/scan-repo.sh       # gitleaks, ShellCheck, Trivy config + kube-linter no chart, hadolint
```
Para outra imagem: `security/scan-imagens.sh <registry>/<repo>:<tag>@<digest>`.
Rode de novo a cada build e periodicamente: novas CVEs aparecem sem que a imagem mude.

## Plano de ação
| Prioridade | Ação |
|---|---|
| ~~Alta~~ | ~~Release `-r2`: dependências Go e Go 1.27.5~~ — **feito** |
| ~~Média~~ | ~~Fixar o sha256 do tarball do nginx no build~~ — **feito** |
| Média | Assinar as imagens (cosign) e anexar o SBOM. Exige decidir onde fica a chave (par de chaves com senha, KMS ou keyless com OIDC) |
| Média | Definir `controller.resources` (requests/limits) nos values de produção |
| Baixa | Rodar `security/scan-*.sh` automaticamente (CI ou agendado) |
