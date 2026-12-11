# Build próprio: ingress-nginx 1.15.1 + nginx 1.30.9

Build de uso interno do `kubernetes/ingress-nginx` (tag `controller-v1.15.1`, a última antes da aposentadoria do projeto),
com o **nginx atualizado de 1.27.1 para 1.30.9**, multi-arch (**amd64 + arm64**).

## Estrutura
| Caminho | Conteúdo |
|---|---|
| `preparar-fonte.sh` | Clona o upstream na tag `controller-v1.15.1` e aplica `patches/` → cria `ingress-nginx/` (não versionado) |
| `patches/` | As nossas mudanças sobre o upstream (`git format-patch`) |
| `build.sh` | Orquestra o build (imagem base nginx, controller, chart, verificação, export, push multi-arch) |
| `tests/smoke.sh` | 13 testes de runtime da imagem (módulos, HTTP/2, TLS, Lua, njs, brotli, ModSecurity, proxy-protocol…) |
| `dist/` | Saída: chart `.tgz` (versionado), imagens `.tar.gz` e `SHA256SUMS` (não versionados) |
| `build-logs/` | Logs de cada etapa (não versionados) |

## O que mudou em relação ao upstream (`patches/`)
1. `images/nginx/rootfs/build.sh`: `NGINX_VERSION` 1.27.1 → **1.30.9**.
2. **Removido o patch 19** do OpenResty (`log_escape_non_ascii`): não aplica na série 1.30 (a API interna do módulo de log mudou)
   e a diretiva não é usada pelo controller.
3. **Removido o patch 28** (CVE-2025-23419): obsoleto, o nginx corrigiu isso na 1.27.4.
4. Os outros **33 patches do OpenResty aplicam sem alteração** no 1.30.9.
5. Build mais resistente a rede instável: retry em `git clone` e `curl`.
6. Chart `4.15.1-nginx1.30.9.1`: o nome continua `ingress-nginx` (preserva os nomes dos recursos) e `controller.image`
   aponta por padrão para `docker.io/fandrade/ingress-nginx-controller:v1.15.1-nginx1.30.9-r1@sha256:d10bd0c2…`.

## Como construir
Pré-requisitos: Docker (buildx, containerd image store), Go (>= 1.26), Helm, git, jq. Em Mac Apple Silicon o amd64 roda emulado
(lento) e o arm64 é nativo.
```bash
cd src
./preparar-fonte.sh                    # cria ingress-nginx/ a partir do upstream + patches
for p in linux/arm64 linux/amd64; do
  PLATFORM=$p ./build.sh nginx-base   # imagem base: arm64 nativo ~15 min; amd64 emulado 30 min - 2 h
  PLATFORM=$p ./build.sh controller   # compila o Go e monta a imagem do controller
  PLATFORM=$p ./build.sh verify       # nginx -V == 1.30.9, controller --version, nginx -t
  PLATFORM=$p ./tests/smoke.sh local/ingress-nginx-controller:v1.15.1-nginx1.30.9-r1-${p#linux/}
  PLATFORM=$p ./build.sh save         # dist/ingress-nginx-images-*-<arch>.tar.gz + SHA256SUMS
done
./build.sh chart                       # lint + helm package -> dist/ingress-nginx-4.15.1-nginx1.30.9.1.tgz
```
Publicar (após `docker login`): o `push` envia `<tag>-amd64`, `<tag>-arm64` e o manifest multi-arch `<tag>`, e grava o digest em
`dist/controller.digest`.
```bash
REGISTRY=docker.io/fandrade CTRL_REPO=ingress-nginx-controller BASE_REPO=ingress-nginx-nginx-base ./build.sh push
REGISTRY=harbor.fandrade.com.br/devops/ingress-nginx ./build.sh push   # ou ../scripts/publicar-harbor.sh
```

## Publicado
| Imagem | Tag | Digest (manifest multi-arch) |
|---|---|---|
| `docker.io/fandrade/ingress-nginx-controller` | `v1.15.1-nginx1.30.9-r1` | `sha256:d10bd0c21eae89d6147d7bf9b7209f99ac90daaabea7b52fd13dc70ffe5bf399` |
| `docker.io/fandrade/ingress-nginx-nginx-base` | `v2.2.9-n1.30.9` | — |

A versão anterior (nginx 1.30.7) continua publicada: `v1.15.1-nginx1.30.7-r1@sha256:b322a13c…`.

## Riscos conhecidos (leia antes de usar)
- **Combinação não suportada pelo upstream.** nginx 1.30.9 com os módulos fixados para 1.27.1 (lua-nginx-module 0.10.28,
  njs 0.9.0, ModSecurity-nginx 1.0.4, opentelemetry, geoip2). Coberto pelos 13 testes de runtime e pelo teste em cluster,
  mas não por homologação longa em produção.
- **Suporte é seu.** Cada nova CVE do nginx exige novo bump, build e teste (ver abaixo).
- A imagem **não é assinada**; scanners podem apontar CVEs em pacotes Alpine (`alpine:3.23.3`) e libs embutidas.
- O controller 1.15.1 é a última versão do upstream e **não receberá correções**; vulnerabilidades do próprio controller
  (Go, annotations) não são cobertas.
- O tarball do nginx é baixado de nginx.org sem verificação de assinatura (o `sha256sum -c` está comentado no
  `build.sh` do upstream).

## Atualizar o nginx no futuro
1. Testar os patches: baixar `nginx-<versão>.tar.gz` e aplicar `ingress-nginx/images/nginx/rootfs/patches/*` em ordem
   (`patch -p1`, ou `-p0` para `.txt`); remover/adaptar os que falharem.
2. Em `ingress-nginx/`: `NGINX_VERSION` em `images/nginx/rootfs/build.sh`; `version` em `charts/ingress-nginx/Chart.yaml`;
   `tag`/`digest` em `charts/ingress-nginx/values.yaml`. Commit e `git format-patch controller-v1.15.1 -o ../patches`.
3. Build + testes (acima), push, digest no chart e em `../scripts/config.env`, teste em cluster isolado (`../tests-docker-desktop/`).
