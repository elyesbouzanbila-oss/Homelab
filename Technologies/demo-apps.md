# Demo applications: FastAPI test-app and podinfo

| | |
|---|---|
| **Tier** | 1 (test-app), 3 (podinfo, split) |
| **Version here** | test-app: two FastAPI services on Python 3.12, images built by GitHub Actions to `ghcr.io` · podinfo 6.0.0 → 6.0.1 |
| **Managed by** | ArgoCD: `argocd/test-app-dev.yaml`, `argocd/test-app-prod.yaml`, `argocd/podinfo.yaml`, `argocd/split.yaml` |

## What they do

Two small applications, written to be measured rather than used:

- **test-app** (`Demos/test-app/`) is two FastAPI services. `web` (8080, published as
  **8082** by Compose, because Oracle XE owns 8081 on the laptop) calls `api`, which reads
  its database credentials from the environment. It logs one JSON line per request and
  never returns `DB_PASSWORD` — only a `/config` fingerprint.
- **podinfo** is the standard canary target: a tiny HTTP service, deployed at `6.0.0` and
  released to `6.0.1` as a Deployment-only change, which Flagger then promotes or rolls
  back (§3.7–3.9 of the Tier 3 log).

Neither application knows anything about ArgoCD, Vault or the mesh. That is the point:
everything interesting happens around them.

## Why I used them

**Every tier needs a workload that can fail in an interesting way, and these two were
chosen for different tiers.** test-app exists to prove GitOps end to end (Tier 1), then to
make secrets visible (Tier 2: dev and prod read different Vault paths through the same
manifest), then to be meshed and compared against its unmeshed twin (Tier 3). One app,
three different observations.

podinfo exists because Flagger needs a target that can be released by changing one image
tag and nothing else. A real application would have made every canary result ambiguous —
was it the code, the config, the data? With podinfo the only variable is the tag, so a
rollback means what it says.

## How they are set up here

| Item | test-app | podinfo |
|---|---|---|
| Layout | Kustomize `base/` + `overlays/{dev,prod}` | plain manifests in `Demos/podinfo/` |
| Namespaces | `development`, `production` | `demo` (meshed), `split` (A/B bonus) |
| Secrets | from Vault via ESO, per environment | none |
| Services | written in Git, owned by ArgoCD | **owned by Flagger** — `podinfo`, `-primary`, `-canary`; none in Git |
| Hosts | `dev.test-app.local`, `prod.test-app.local` | no ingress |

The last row is the contract that makes Tier 3 work: Flagger creates and rewrites the
Services, so a Service in the manifest would conflict.

## What they do not do

- **No real data.** test-app's database is a fixture (`demo-password` in Compose is a
  documented demo value, not a secret); podinfo stores nothing. Neither proves anything
  about persistence.
- **No real traffic.** The mesh and canary results come from a loadgen pod and Flagger's
  `hey` webhook inside the cluster, not from users.
- **The split demo is hand-built routing.** `echo-v1`/`echo-v2` prove Gateway API works;
  they are not a production traffic strategy, and only one `HTTPRoute` may govern the
  parent Service at a time.
- **`test-app.yaml` is stale.** It is excluded from the root Application for a reason
  (see [ArgoCD](argocd.md)); the dev/prod overlays are the living copies.

## Where to see it

- Files: `Demos/test-app/`, `Demos/podinfo/`, `Demos/split/`
- Log: [Tier 1](../Docs/tier1/tier1-build-log.md), [Tier 2 §3.8](../Docs/tier2/tier2-build-log.md#38-rotation-demo), [Tier 3 §3.7–3.9, §3.11–3.13](../Docs/tier3/tier3-build-log.md)
