# Traefik

| | |
|---|---|
| **Tier** | 1 (every tier after it routes through it) |
| **Version here** | v3.7.19, bundled with k3s |
| **Managed by** | k3s itself. There is no Traefik Application in `argocd/`; Ingress objects are the only thing I write |

## What it does

Traefik is the ingress controller: the single door into the cluster from the LAN. An
`Ingress` resource says "requests for host `dev.test-app.local` go to Service `web` on
port 80", and Traefik turns that into a route. Three names in this lab go through it:
`dev.test-app.local`, `prod.test-app.local` and `ai.local`.

## Why I used it

**It came with k3s.** No chart to pin, no values file to maintain, no second install to
break. On a three-node homelab the best component is the one that is already running,
and Traefik is the ingress k3s ships by default.

**It is annotation-simple.** One annotation (`traefik.ingress.kubernetes.io/router.entrypoints: web`)
is enough to say "HTTP only", which is the honest description of this lab. There is no
TLS certificate to provision because there is no TLS.

## How it is set up here

| Item | Value |
|---|---|
| Hosts | `dev.test-app.local`, `prod.test-app.local` → `.101`, `ai.local` → `.101` |
| Ports | container 8080 → Service 80 → Ingress host → `http://<name>` with no port |
| Names | resolved by the Windows hosts file, not by DNS |

The hosts file is the part worth stating plainly, because it looks like a bug and is not:
`.local` names are not in any DNS zone I run, so the laptop maps them itself, next to the
test-app names. Forget one and the browser says `Server Not Found` while the cluster is
perfectly healthy — cluster-side ingress and client-side name resolution are two different
systems, and only one of them is in Kubernetes.

## What it does not do

- **No TLS.** Everything is plain HTTP. That is a deliberate Tier 1 shortcut and the
  documented gap, not an oversight: there is no certificate authority in this lab.
- **It is not in the mesh.** Traefik carries no Linkerd sidecar, so browser traffic enters
  unencrypted and uncounted; the mesh can only see pod-to-pod traffic inside it.
- **No rate limiting, no auth, no WAF.** One annotation would change that; nothing here
  needs it yet, but nothing here stops a LAN client from asking either.
- **One entrypoint, one node.** The ingress lives with `vm-control`; if that node is down,
  nothing is reachable even though workers are up.

## Where to see it

- Guide: [Tier 1](../Setup/tier1-kubernetes-gitops.md) · [Tier 4](../Setup/tier4-local-ai-gpu.md)
- Files: `Demos/test-app/base/ingress.yaml`, `stacks/ai/open-webui.yaml`
- Log: [Tier 1](../Docs/tier1/tier1-build-log.md), [Tier 4 §5.4](../Docs/tier4/tier4-build-log.md#54-server-not-found-on-ailocal)
