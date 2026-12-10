# Flagger

| | |
|---|---|
| **Tier** | 3 |
| **Version here** | chart `flagger` 1.45.0 in `flagger-system`; load tester chart `flagger-loadtester` 0.39.0 in `demo` |
| **Managed by** | ArgoCD: `argocd/flagger.yaml` (wave -1), `argocd/flagger-loadtester.yaml` (wave 0), `argocd/podinfo.yaml` (wave 1) |

## What it does

Flagger is a progressive-delivery controller. You point it at a Deployment with a
`Canary` resource; from then on, every change to that pod template is a release. Flagger
creates a canary Deployment and the `-canary` / `-primary` Services itself, shifts a
weight of traffic to the canary (10 → 20 → 30 → 50), checks the metrics you define, and
either promotes the new version to primary or rolls back by scaling the canary to zero.

The load tester is what makes the check real: a webhook tells it to generate traffic
against the canary pods, because without traffic there are no metrics and the canary
stalls.

## Why I used it

**A release should be judged by traffic, not by whether the pod starts.** Podinfo coming
up `2/2` only proves it can run. The canary proves it can serve: success rate and latency
under real requests, with an automatic rollback when they degrade. Those are two
different claims, and only the second one is worth automating.

**It forced the discipline the whole GitOps story depends on.** Once Flagger owns the
Services, a hand-made Service conflicts; once ArgoCD `selfHeal`s the Deployment, a
`kubectl set image` is reverted before Flagger can act on it. The result is that a
release is a commit — which is exactly the story Tier 3 §3.12 ends the manual demo with:
the broken `does-not-exist` tag was corrected by self-heal, and that correction *became*
a canary release, promoted without a single `kubectl set image`.

## How it is set up here

| Item | Value |
|---|---|
| Target | `podinfo` 6.0.0 → 6.0.1 in `demo`, chart values in `Demos/podinfo/` |
| Analysis | `interval: 30s`, `threshold: 5`, success ≥ 99%, p50 latency ≤ 500 ms |
| Load test | `hey -z 2m -q 10 -c 2 http://podinfo-canary.demo:9898/` |
| Metrics source | Prometheus in `linkerd-viz` (`metricsServer=http://prometheus.linkerd-viz:9090`) |
| ArgoCD contract | `ignoreDifferences` on `/spec/replicas` + `RespectIgnoreDifferences=true`; **no podinfo Service in Git** |

That last row is the one that breaks people, so it is worth saying twice: Flagger creates
`podinfo`, `podinfo-primary` and `podinfo-canary` and rewrites their selectors on every
rollout. A Service hand-written in a manifest either conflicts or gets overwritten.

## What it does not do

- **It cannot roll back a change it cannot see.** If the tag change never reaches the
  Deployment — because ArgoCD held it, because someone edited the primary directly — there
  is no release. That is by design, and it is why Phase 10's "canary the front end" is
  the only Flagger idea Tier 4 has: one GPU cannot run two Ollama pods, so two canaries
  would fight over one card.
- **No alerting.** A rollback is visible only to whoever is watching `kubectl get canary`.
- **Traffic is synthetic.** The load test is `hey` from a pod in the same namespace; it
  proves the canary serves, not that real users are happy.
- **It is tied to the mesh's routing story.** With the Linkerd provider, weight shifting
  goes through the SMI `TrafficSplit` and the `linkerd-smi` adaptor — an archived API
  doing load-bearing work.
- **Adoption left a stale Helm record.** ArgoCD applied the rendered chart without
  adopting the release, so `helm list -A` still showed `flagger` revision 1 until the
  release was uninstalled and selfHeal reinstalled it.

## Where to see it

- Guide: [Tier 3](../Setup/tier3-service-mesh.md)
- Files: `Demos/podinfo/canary.yaml`, `argocd/{flagger,flagger-loadtester,podinfo}.yaml`
- Log: [Tier 3 §3.6–3.9, §3.12](../Docs/tier3/tier3-build-log.md) — successful canary, both failure modes, and the Git-triggered release
