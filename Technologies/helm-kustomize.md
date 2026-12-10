# Helm and Kustomize

| | |
|---|---|
| **Tier** | 1, then 3 and 4 for the vendor charts |
| **Version here** | Helm releases are applied by ArgoCD; Kustomize is what ArgoCD renders for the app directories |
| **Managed by** | ArgoCD, from `argocd/*.yaml`. Helm is only the delivery format: nothing here is installed with `helm install` after Tier 1 |

## What it does

Two different jobs, one tool each:

- **Helm** packages a vendor's Kubernetes manifests as a chart with values. I consume
  charts I did not write — ArgoCD, the External Secrets Operator, Flagger, the NVIDIA
  device plugin — by pinning a version and overriding a handful of values.
- **Kustomize** takes my own manifests in `base/` and layers environment-specific patches
  on top in `overlays/{dev,prod}`. One definition of the app, two configurations, no copy
  of the YAML drifting between them.

## Why I used them

**I wanted to consume software, not maintain it.** A chart is a maintained, versioned,
reviewable bundle of someone else's manifests. The alternative — copying seven charts'
worth of YAML into this repo — would have made every upgrade a diffing exercise, and
every value a fork.

**One app, two environments, one file that says what differs.** The dev and prod
overlays are the whole point of Tier 2: the same Deployment, a different Vault role, a
different secret path, a different hostname. In those two overlay files a reviewer can see
the entire difference between the environments. That was the portfolio argument for
Kustomize, and it is also just how you keep two environments from silently diverging.

## How it is set up here

| Item | Value |
|---|---|
| Helm via ArgoCD | `external-secrets.yaml`, `flagger.yaml` (1.45.0), `flagger-loadtester.yaml` (0.39.0), `linkerd-smi.yaml` (1.0.4), `nvidia-device-plugin.yaml` (0.20.2) |
| Helm values | set in the Application (`helm.values`), e.g. `affinity: null` for the device plugin |
| Kustomize | `Demos/test-app/base/` + `overlays/{dev,prod}/kustomization.yaml`, JSON6902 patches for the Vault role and secret path |
| Version policy | pinned once a sync proves the version works; `*`/`latest` rejected |

The device plugin is the clearest example of why pinning matters. Its default affinity
expects Node Feature Discovery labels this cluster does not produce, so the Application
overrides it with `affinity: null` and selects the node by its own `gpu: nvidia` label.
That override lives in Git, next to the chart version it applies to — which is the only
place an upgrade diff can stay readable.

## What it does not do

- **A chart is not a patch I control.** If an upstream value changes meaning between
  versions, my override silently stops doing what I think it does.
- **Kustomize patches are the fragile part.** A JSON6902 patch names a path in a file I
  do not own; rename a field upstream and the patch fails to apply, loudly, at sync time,
  which is the failure mode I prefer but not a pleasant one.
- **Helm templating hides the result.** What actually reaches `kubectl` is the rendered
  output. When a chart misbehaves, the first step is always `helm template`, not reading
  the Application.
- **Neither tool manages nodes.** Helm and Kustomize both stop at the Kubernetes API; the
  VMs, Vault and the GPU stay outside them.

## Where to see it

- Files: `argocd/*.yaml`, `Demos/test-app/base/`, `Demos/test-app/overlays/`
- Log: [Tier 1](../Docs/tier1/tier1-build-log.md), [Tier 3 §3.10](../Docs/tier3/tier3-build-log.md#310-phase-7-put-the-mesh-and-the-canary-under-argocd)
