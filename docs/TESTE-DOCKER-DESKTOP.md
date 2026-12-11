# Teste em Kubernetes isolado (Docker Desktop) — 2026-12-02 e 2026-12-11

Objetivo: instalar a **última versão oficial** do ingress-nginx e atualizá-la para a build própria (nginx 1.30.7) usando
**o pacote da operação** (`entrega/ingress-nginx-entrega.tgz`), com tráfego contínuo, antes de tocar no microk8s.

## Ambiente
- Docker Desktop Kubernetes v1.36.4 (kind, 1 nó, **arm64**), contexto `docker-desktop`.
- Arquivos do teste: `tests-docker-desktop/` (registry, app, logs, cópia do pacote em `entrega/`).

## Passos
1. Versão oficial: `helm upgrade --install ingress ingress-nginx/ingress-nginx --version 4.15.1 -n ingress -f <values de produção>`
   (mesmo release/namespace/IngressClass `prod` de produção). Controller `registry.k8s.io/ingress-nginx/controller:v1.15.1`.
2. Carga: `app.yaml` — backend `whoami` (2 réplicas), Ingress `prod` com TLS, rewrite e regex; cliente `carga` fazendo
   HTTPS + HTTP/2 a cada 0,2 s e registrando o status.
3. Imagem: push multi-arch (`src/build.sh push`) para um registry de ensaio; cópia para o registry do cluster.
   Obs.: o Docker Desktop redireciona os pulls do nó por um mirror próprio (`registry-mirror:1273`), por isso a imagem foi
   puxada direto no containerd do nó (mesmo digest). Isso é do ambiente de teste, não acontece com Harbor/Docker Hub.
4. `entrega/scripts/config.env` ajustado só em `KUBE_CONTEXT=docker-desktop` e `FORK_REGISTRY=localhost:5000`.
5. `./atualizar-ingress.sh --simular`, depois `./atualizar-ingress.sh` (fluxo completo), `--rollback` e novo upgrade.

## Resultados
| Teste | Resultado |
|---|---|
| `--simular` | Ok — só a imagem muda (com digest multi-arch) |
| Upgrade oficial → build própria (1ª execução) | Ok — **3951 requisições, 0 erros**; 3 pods com nginx 1.30.7 (aarch64) |
| Falha forçada (imagem inexistente, timeout 1 min) | Ok — abortou em 72 s, reverteu sozinho, pods antigos intactos, 0 erros de tráfego |
| `--rollback` e novo upgrade | Ok — idas e voltas entre oficial e própria |
| Funcional na build própria | Certificado do Ingress, HTTP/2 + TLS 1.3, TLS 1.2, TLS 1.1 recusado, rewrite `/app/foo`→`/foo`, 308 http→https, HSTS `max-age=63072000`, Referrer-Policy, X-Forwarded-Ssl, 404 para host desconhecido |
| Logs do controller | Sem erros (E/F, emerg/alert/crit) |
| A/B de `rollout restart` (falhas por troca de pod) | Oficial 6 e 2 · Própria 4 e 2 — equivalentes (ver STATUS.md) |

## Rodada 2 — nginx 1.30.9 (2026-12-11)
Ponto de partida: o cluster já com a build 1.30.7 (resultado da rodada 1) e a carga ativa.

| Teste | Resultado |
|---|---|
| Upgrade 1.30.7 → 1.30.9 com `atualizar-ingress.sh`, imagem **do Docker Hub** (`docker.io/fandrade/ingress-nginx-controller@sha256:d10bd0c2…`) | Ok em 57 s; 3 pods com nginx 1.30.9; sem erros nos logs |
| Download real do Docker Hub | Cache local removido do nó e do Docker; o kubelet resolveu e puxou do Docker Hub. Download anônimo e completo (230 MiB, amd64 + arm64) com todos os sha256 conferidos |
| Proteção contra imagem inacessível | Imagem num registry que o nó não alcança → watchdog reverteu sozinho para a 1.30.7; 2734 requisições, 0 erros |
| Funcional na 1.30.9 | Certificado, HTTP/2 + TLS 1.3, TLS 1.2, TLS 1.1 recusado, 20 requisições em 1 conexão TLS 1.3 keepalive (cenário da CVE-2026-141128), rewrite, 308, HSTS, Referrer-Policy, 404 |
| Instalação nova (segundo controller, `helm install` com o chart e valores padrão, IngressClass `novo`) | Ok — puxou do Docker Hub, nginx 1.30.9, serve a própria classe (200) sem interferir no controller existente (404) |
| Trocas de pod | Mesmo padrão da rodada 1 (2–5 `connection refused` por rollout, igual à imagem oficial) |

Observação: durante o teste de runtime do amd64 (emulado) a VM do Docker ficou sem CPU e as probes de pods existentes
estouraram o tempo, causando reinícios. Contenção de recursos do ambiente de teste, não da build.

## Rodada 3 — release r2 (dependências Go corrigidas, 2026-12-11)
| Teste | Resultado |
|---|---|
| Upgrade `-r1` → `-r2` com `atualizar-ingress.sh`, imagem do Docker Hub (cópias locais removidas antes) | Ok em 57 s; `Pulling` → `Successfully pulled`; 3 pods `-r2`; sem erros |
| Webhook de admissão (Go) | Rejeitou um Ingress inválido (snippet desabilitado) e aceitou um válido, que passou a ser servido (200) |
| Health do controller (Go, porta 10254) | 200 |
| Tráfego | HTTP/2 + TLS 1.3, TLS 1.2, TLS 1.1 recusado, rewrite, 308, HSTS, 404 — ok |
| Trocas de pod | 6 `connection refused` no rollout (mesmo padrão das rodadas anteriores e da imagem oficial) |

Script: `tests-docker-desktop/teste-funcional.sh` (webhook, health e tráfego).

## Bugs do script encontrados aqui (corrigidos no pacote)
Ver `docs/STATUS.md`, item 5: confirmação duplicada, Helm 4 preso em `pending-upgrade` (agora com `--wait=legacy` + watchdog
com rollback) e `verify` olhando pod antigo.

## Como reproduzir
```bash
cd tests-docker-desktop
# 1. versão oficial com os values de produção (ou os seus)
helm --kube-context docker-desktop upgrade --install ingress ingress-nginx/ingress-nginx --version 4.15.1 \
  -n ingress --create-namespace -f <values.yaml> --wait
# 2. app de teste + cliente de carga + certificado
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=app.teste.local" \
  -addext "subjectAltName=DNS:app.teste.local,DNS:novo.teste.local" -keyout tls.key -out tls.crt
kubectl --context docker-desktop apply -f app.yaml
kubectl --context docker-desktop -n app-teste create secret tls app-tls --cert=tls.crt --key=tls.key
# 3. pacote da operação apontando para o Docker Desktop
mkdir entrega && tar -xzf ../entrega/ingress-nginx-entrega.tgz -C entrega
sed -i '' -e 's/^KUBE_CONTEXT=.*/KUBE_CONTEXT="docker-desktop"/' -e 's/^FORK_REGISTRY=.*/FORK_REGISTRY="docker.io"/' \
  -e 's|^FORK_IMAGE=.*|FORK_IMAGE="fandrade/ingress-nginx-controller"|' entrega/scripts/config.env
cd entrega/scripts && ./atualizar-ingress.sh --simular && ./atualizar-ingress.sh
# 4. tráfego durante a troca e A/B de rollouts
kubectl --context docker-desktop -n app-teste logs deploy/carga --since=5m | awk '{print $2}' | sort | uniq -c
../../ab-restart.sh "rótulo"
../../teste-funcional.sh     # webhook, health e tráfego
```

## Limpeza do ambiente de teste
```bash
helm --kube-context docker-desktop -n ingress uninstall ingress
helm --kube-context docker-desktop -n ingress-novo uninstall novo
kubectl --context docker-desktop delete ns ingress ingress-novo app-teste registry-teste
docker rm -f registry-ensaio
```
