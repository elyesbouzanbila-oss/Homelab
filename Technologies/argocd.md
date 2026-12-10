# ArgoCD

| | |
|---|---|
| **Tier** | 1 |
| **Version here** | installs from the upstream `stable` manifest URL; the root Application is applied by hand exactly once |
| **Managed by** | itself, after that one apply. `argocd/root.yaml` is applied manually and excludes itself |

## What it does

ArgoCD is a GitOps controller. It watches one Git repository (`master` on GitHub) and
makes the cluster match what is in it: it renders the manifests, compares them with what
is running, and applies the difference. Two flags turn it from a deployer into a
reconciler:

- `selfHeal: true` — if someone edits the cluster by hand, ArgoCD puts the Git version back.
- `prune: true` — if a manifest disappears from Git, the resource disappears from the cluster.

Sync waves order the Applications so that a dependency exists before its consumer starts:
the RuntimeClass in wave 0, then the device plugin and the `ai` stack in wave 1.

## Why I used it

**One source of truth, and it is a file I can read.** Before ArgoCD, "what is running" was
the sum of every `kubectl apply` and `helm upgrade -i` I had typed, in an order only I
remembered. With ArgoCD, the cluster is a function of a Git commit. If a node dies or a
pod is deleted, the recovery story is "sync again", not "remember what I did".

**It made the earlier tiers composable.** Tier 2 needed ESO installed before a Secret
could exist; Tier 3 needed Flagger's CRDs before a `Canary`; Tier 4 needed the
RuntimeClass before the device plugin could start. Waves are the declarative way to say
that, and they removed a whole class of "I applied in the wrong order" failures.

## How it is set up here

| Item | Value |
|---|---|
| Root app | `argocd/root.yaml`, `include: "*.yaml"`, excludes `{test-app,root}.yaml` |
| Child apps | one Application per file in `argocd/`, created by the root |
| Sources | `argocd/` (directory), `Demos/` and `stacks/` (directory), Helm charts by URL |
| Policy | `automated: {prune: true, selfHeal: true}` on the root; retries on the app-of-apps children |
| Secrets | none in Git: ESO syncs them from Vault (Tier 2) |

`test-app.yaml` is excluded on purpose: it is from Tier 1, superseded by the dev/prod
overlays, and applying it would create a third copy of the app. `root.yaml` excludes
itself because the App of Apps cannot manage the thing that manages it.

## What it does not do

- **ArgoCD changes nothing outside the manifests it owns.** It cannot build `vm-gpu`, it
  cannot unseal Vault, and it cannot create a node. The host and the nodes stay scripted.
- **Self-heal is indifferent to intent.** A deliberate manual fix in the cluster is drift
  by definition, and it will be reverted. This is a feature with a cost: every excellent
  idea has to go through a commit first.
- **Secrets are not in Git**, by Tier 2's design, so ArgoCD alone cannot recreate a
  working cluster from one repository. The Vault side lives on the host, outside Git.
- **Sync is allowed to be wrong for a while.** The first sync of the Tier 4 `ai` app
  reported `Degraded` for exactly as long as the 3.47 GB image took to pull, which is
  most of 22 minutes.

## Where to see it

- Guide: [Tier 1](../Setup/tier1-kubernetes-gitops.md)
- Files: `argocd/*.yaml`, root in `argocd/root.yaml`
- Log: [Tier 1](../Docs/tier1/tier1-build-log.md), [Tier 3 §3.10–3.12](../Docs/tier3/tier3-build-log.md#310-phase-7-put-the-mesh-and-the-canary-under-argocd), [Tier 4 §5.3](../Docs/tier4/tier4-build-log.md#53-stacksai-app-path-does-not-exist)
