# Status do projeto — 2026-12-11 (r2)

## Resumo
Build própria do ingress-nginx (controller 1.15.1, último upstream) com **nginx 1.30.9** (última estável, 09/12/2026),
em **amd64 e arm64**, publicada no **Docker Hub** e testada ponta a ponta num Kubernetes isolado (Docker Desktop) com o
mesmo script que vai para a operação. **Harbor e microk8s continuam pendentes** (aguardando autorização).

| Etapa | Status |
|---|---|
| Fonte: upstream `controller-v1.15.1` + `src/patches/` (reproduzível com `src/preparar-fonte.sh`) | Concluído |
| Patches do OpenResty no nginx 1.30.9 | 33/33 aplicam (2 removidos desde a 1.30.7, ver `src/README.md`) |
| Imagens base + controller **linux/amd64** e **linux/arm64** | Concluído (`nginx -V` = 1.30.9 nas duas) |
| Testes de runtime da imagem | **13/13 em amd64 e em arm64** (`src/build-logs/smoke-test-*-1309.log`) |
| Chart `4.15.1-nginx1.30.9.2` (padrão: imagem `-r2` do Docker Hub com digest) | Concluído |
| Docker Hub (multi-arch) | **Publicado** — `docker.io/fandrade/ingress-nginx-controller:v1.15.1-nginx1.30.9-r2` |
| Teste no Docker Desktop: upgrade 1.30.7 → 1.30.9 baixando do Docker Hub | **Ok** — ver `docs/TESTE-DOCKER-DESKTOP.md` |
| Teste no Docker Desktop: instalação nova de um segundo controller | **Ok** |
| Scans de segurança (Trivy, Grype, gitleaks, ShellCheck, kube-linter, hadolint, PGP) | **Feitos** — `docs/SEGURANCA.md` |
| Release `-r2` (dependências Go corrigidas, Go 1.27.5, sha256 do nginx verificado no build) | **Publicada** — Trivy 0 vulnerabilidades; testada no Docker Desktop |
| Pacote da operação | Pronto: `entrega/ingress-nginx-entrega.tgz` (gerado por `scripts/empacotar-entrega.sh`) |
| Push no Harbor (`devops/ingress-nginx/*`) | **Pendente** |
| Canary e upgrade no microk8s | **Pendente** |

Digest do manifest multi-arch (amd64+arm64) da `-r2`, o mesmo em qualquer registry:
`sha256:822fbee341dd848375b3374632853472d0695c25d257c29daa4db648bb7b5db0` (a `-r1`, `sha256:d10bd0c2…`, continua publicada).

CVEs corrigidas em relação ao nginx 1.25.5 em produção incluem: CVE-2026-123007 (RCE HTTP/2), CVE-2026-123633,
CVE-2026-118899, CVE-2026-125283, CVE-2026-121810 (1.30.7); CVE-2026-132779 (1.30.8); CVE-2026-137663, CVE-2026-141128
(TLS 1.3 + keepalive), CVE-2026-141132, CVE-2026-141133, CVE-2026-141135, CVE-2026-141138 (1.30.9).

## O que foi encontrado e resolvido
1. Patches do OpenResty (escritos para nginx 1.27.1): 33 de 35 aplicam no 1.30.7; removidos o 19 (diretiva não usada) e o 28 (CVE já corrigida no nginx).
2. Todos os módulos (lua, njs, ModSecurity, geoip2, brotli, otel, auth-digest) compilam e carregam no 1.30.7, nas duas arquiteturas.
3. Falhas de build por rede instável (VPN): `git clone` e `curl` agora têm retry.
4. Comparação de chart (instalado 4.11.2 vs novo 4.15.1, com os values reais): nenhum recurso removido/renomeado; único delta `runAsGroup: 82`.
5. **Bugs do script da operação, achados no teste em cluster e corrigidos:**
   - `config.env` sobrescrevia `ASSUME_YES` e o motor pedia uma segunda confirmação; sem terminal, abortava (antes de alterar algo).
   - **Helm 4** (testado 4.3.2): `--atomic --wait` ficou preso em `pending-upgrade` muito além do `--timeout` (30+ min).
     Agora: Helm 4 usa `--rollback-on-failure --wait=legacy`; Helm 3 continua com `--atomic --wait`; e há um **watchdog**
     (timeout + 2 min) que interrompe o Helm e reverte para a revisão salva no backup. Testado: imagem inexistente com
     timeout de 1 min → abortou em 72 s, reverteu sozinho, pods antigos intactos.
   - `verify` checava um pod antigo ainda em encerramento; agora espera o rollout terminar. A busca de erros nos logs foi refinada.
6. **Achado na configuração de produção (NÃO alterado):** `proxy-protocol: "true"` não é uma chave válida (a correta é
   `use-proxy-protocol`), então o PROXY protocol **não está ativo hoje**; `real-ip-header: proxy_protocol` também fica sem efeito.
   O upgrade preserva esse comportamento. Ativar exigiria que o LB envie o cabeçalho PROXY — decisão à parte.

## Observação sobre rollouts (igual na imagem oficial)
A cada troca de pod do controller, 1–2 requisições de um cliente interno recebem `connection refused` (curl 7) no Docker Desktop
(1 nó). Medido em A/B com `rollout restart`: oficial 6 e 2 falhas; build própria 4 e 2. É comportamento do rollout/kube-proxy,
não da build. No upgrade real pelo script, a primeira execução teve 0 falhas em 3951 requisições.
Clientes com retry não percebem; se for preciso zerar, avaliar `minReadySeconds`/preStop no chart (fora do escopo deste upgrade).

## O que ainda NÃO foi validado
- O cluster real (microk8s, amd64, 3 nós, LB 192.168.68.201) com os 7 Ingress reais, gRPC e carga. No Docker Desktop foram
  validados: HTTP/2, TLS 1.3/1.2 (1.1 recusado), rewrite, redirect 308, HSTS, Referrer-Policy, X-Forwarded-Ssl, 404 padrão.
- A imagem amd64 só rodou em teste de runtime (13/13), não em cluster (o Docker Desktop é arm64); o microk8s é amd64.
- Salto de versão 1.11.2 → 1.15.1 em produção: ler `Changelog.md`/docs 1.12–1.15 (annotations/flags alterados).
- Scan de vulnerabilidades (Trivy não instalado) e assinatura (cosign) — a imagem não é assinada.

## Próximos passos
1. `ROBOT_HARBOR=... scripts/publicar-harbor.sh` (multi-arch; sem imagens locais, copia do Docker Hub com o mesmo digest)
   — ou usar direto o Docker Hub (`FORK_REGISTRY=docker.io`, `FORK_IMAGE=fandrade/ingress-nginx-controller`), o que evita a
   dependência circular (o Harbor é servido por este ingress).
2. `scripts/empacotar-entrega.sh`
3. Canary no microk8s (release separado, classe própria) → `atualizar-ingress.sh` no release `ingress` em janela de mudança.
