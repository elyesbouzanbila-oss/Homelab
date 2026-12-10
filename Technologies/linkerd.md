# Linkerd

| | |
|---|---|
| **Tier** | 3 |
| **Version here** | `edge-26.12.1`, CLI and control plane matched |
| **Managed by** | hand (`Scripts/bootstrap-tier3.sh`). Linkerd itself is not an ArgoCD Application; only its add-ons (`linkerd-smi`, Flagger's provider, and viz) are |

## What it does

Linkerd is a service mesh. For every pod it injects a small proxy (`linkerd-proxy`)
next to the application container. That proxy intercepts all of the pod's traffic and,
with no code change in the app:

- adds **mTLS** between meshed pods — encrypted and authenticated by default;
- collects **metrics** — request rate, latency percentiles, success rate per route;
- gives **Linkerd Viz** its data, and Flagger its `request-success-rate` signal;
- applies client-side **traffic splitting** (the Gateway API `HTTPRoute` in Tier 3 §3.11–3.13).

Meshed namespaces here: `development`, `demo`, `split`. `production` is deliberately
left unmeshed, so the same application exists in both a meshed and an unmeshed
environment and the difference is visible.

## Why I used it

**No SDK, no code change, and the app cannot tell.** The test-app is two FastAPI services
that know nothing about the mesh. The sidecar model is what made that acceptable: the
platform concern (encryption, telemetry) lives next to the workload, not inside it, and a
second meshed copy of the same app needed only a namespace annotation and a restart.

**Injection is opt-in per namespace, which I needed.** One app meshed, its sibling not —
both serving traffic, only one encrypted. That comparison is the teaching point of the
tier and it is one annotation (`linkerd.io/inject: enabled`) away.

**It is the metrics source Flagger already speaks.** Flagger's Linkerd provider reads
Prometheus from `linkerd-viz`. Choosing Linkerd was partly choosing the signal pipeline
that the next tier component consumes.

## How it is set up here

| Item | Value |
|---|---|
| Install | `linkerd install --crds`, then `linkerd install` |
| Channel | **edge**, not stable — the CLI and the control plane must match exactly |
| Viz | `linkerd viz install`; dashboard is a port-forward to `127.0.0.1:50750` |
| Meshed | `development`, `demo`, `split` |
| Not meshed | `production` (deliberate), Traefik (no sidecar) |

Two operational facts worth keeping. The dashboard and Prometheus are the biggest optional
memory consumers in the cluster (scaling viz down frees about a gigabyte), and
`vm-control` at roughly 62% memory is what limits how much more control plane fits.

## What it does not do

- **mTLS is not enforced.** Meshed pods encrypt by default, but an unmeshed client can
  still talk plaintext. Enforcing `all-authenticated` broke the browser path, because
  Traefik is not meshed and its requests got rejected, so enforcement was removed again
  (Tier 3 log, §3.5). Meshing the ingress is the open item that would let it stay on.
- **The ingress path is outside the mesh.** External traffic gets no mTLS, no retries and
  no per-route metrics.
- **No network policy.** The mesh encrypts pod-to-pod traffic but does not restrict who
  may talk to whom.
- **Edge, not stable.** Fine for a lab; production tracks stable and pins.
- **No trust-anchor rotation** and no cert-manager wiring. Linkerd's own issuer certs
  rotate; the trust anchor does not.
- **`ai` is meshed on new pods only.** The namespace carries `linkerd.io/inject: enabled`
  since Tier 4 Phase 10, so the new Open WebUI pod runs 2/2 with its proxy. The Ollama pod
  created before the annotation still runs 1/1 until its next rollout — injection happens
  at pod creation, not retroactively. Inference latency is visible on the meshed side;
  tokens per second are still not measured anywhere.

## Where to see it

- Guide: [Tier 3](../Setup/tier3-service-mesh.md)
- Scripts: `Scripts/bootstrap-tier3.sh`, `Scripts/verify-tier3.sh`
- Log: [Tier 3](../Docs/tier3/tier3-build-log.md) — §3.3 meshing, §3.4 viz, §3.5 enforcement and its removal
