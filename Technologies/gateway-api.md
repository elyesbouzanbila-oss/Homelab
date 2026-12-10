# Gateway API and the SMI adaptor

| | |
|---|---|
| **Tier** | 3 |
| **Version here** | `gateway-api-crd` chart 1.7.1 (CRDs `v1.7.0`) installed in Tier 1; `linkerd-smi` adaptor chart 1.0.4, adaptor `v0.2.7` |
| **Managed by** | ArgoCD: `argocd/linkerd-smi.yaml` (sync wave -2, before Flagger at -1), though the CRDs landed earlier via the Tier 1 install |

## What it does

Two different mechanisms that both end at "route this much traffic where":

- **Gateway API** (the Kubernetes `HTTPRoute` resource) is the modern, service-mesh
  routing API: a route attaches to a parent Service and splits traffic by weight, or by
  request attributes such as headers.
- **The SMI adaptor** (`linkerd-smi`) translates the older **SMI `TrafficSplit`** resource
  into Linkerd service profiles. Flagger's Linkerd provider still drives traffic with
  `TrafficSplit`, and SMI is archived upstream, so the adaptor is the compatibility layer
  that makes a canary actually move traffic.

## Why I used them

**Flagger needed SMI, and Linkerd would not move without it.** With the Linkerd provider,
Flagger shifts traffic by creating a `TrafficSplit`. Without the adaptor there is no
`TrafficSplit` CRD, the canary sits at `Initializing`, and nothing in the cluster tells
you it is the adaptor you are missing. Installing it *before* Flagger is the ordering
that matters (wave -2 against -1).

**Gateway API is the forward path, so I proved it by hand.** The Tier 3 bonus built the
same splitting work with `HTTPRoute` directly: 90/10 then 50/50 by weight, then a
deterministic header-based A/B (`x-version: v2` → `echo-v2`, everything else → `echo-v1`).
That is the routing API everything now converges on, and a lab that only ever drives
`TrafficSplit` would be teaching a deprecated one.

## How it is set up here

| Item | Value |
|---|---|
| CRDs | `gateway-api-crd` 1.7.1, pre-installed in Tier 1 |
| Adaptor | Helm release `linkerd-smi` 1.0.4, namespace `linkerd-smi`, ArgoCD-managed |
| Routes | `Demos/split/` — `echo-v1`/`echo-v2` Deployments, one parent Service with an empty selector, `HTTPRoute` on port 80 |
| TrafficSplit | owned by Flagger during a canary; never written by hand |

The contrast between the two halves is worth stating. Weighted splits are probabilistic
(best observed 25/25); header routing is deterministic (10/0). And both only work for
callers inside the mesh: routing is applied by the client-side proxy, so an unmeshed
caller such as Traefik would see neither.

## What it does not do

- **Flagger does not drive Gateway API yet.** Its Linkerd provider still uses SMI
  `TrafficSplit`, so the archived SMI project and its adaptor remain load-bearing here.
- **Only one route may govern a parent Service at a time.** Both routes attach to the
  same parent and match everything; with two present, Gateway API falls back to attachment
  order and one silently shadows the other. The weighted route was deleted before the A/B
  route was applied, on purpose.
- **No TLS or auth at this layer.** An `HTTPRoute` describes where traffic goes, not how
  it is protected — which is why the mTLS story stays separate (§3.5 of the Tier 3 log).
- **The CRDs were installed before ArgoCD owned them.** Tier 1 put `gateway-api-crd`
  there by hand; ArgoCD's later adoption left `helm list` showing revision 1 because
  ArgoCD applies manifests without adopting the Helm release record.

## Where to see it

- Guide: [Tier 3](../Setup/tier3-service-mesh.md)
- Files: `Demos/split/`, `argocd/linkerd-smi.yaml`
- Log: [Tier 3 §3.6, §3.11–3.13](../Docs/tier3/tier3-build-log.md)
