# External Secrets Operator

| | |
|---|---|
| **Tier** | 2 |
| **Managed by** | ArgoCD (`argocd/external-secrets.yaml`, Helm chart from `https://charts.external-secrets.io`) |

## What it does

ESO is the bridge between Vault and Kubernetes. It watches `ExternalSecret` and
`SecretStore` resources and copies values from Vault into ordinary Kubernetes `Secret`
objects, refreshed on an interval (1 minute here).

An application then just reads a Kubernetes Secret like any other — it never talks to
Vault, and it never knows Vault exists. The only things in Git are the path and the
role; the value stays in Vault.

## Why I used it

**Kubernetes Secrets are what pods consume, Vault is what I trust.** I needed both: the
operational convenience of `envFrom`/`secretKeyRef` and a proper store behind it. ESO is
that adapter, and it is provider-agnostic, so the pattern survives leaving Vault later.

**It turned secret rotation into a non-event.** In Tier 1 the database password lived in
a ConfigMap-adjacent file in the repo. After Tier 2 it lived in Vault, and the rotation
demo proved the point end to end: `vault kv put`, about a minute, the new value is in the
Secret, `kubectl rollout restart` picks it up. No commit, no build, no image push.

## How it is set up here

| Item | Value |
|---|---|
| Chart | `argocd/external-secrets.yaml`, namespace `external-secrets`, `ServerSideApply=true` |
| Per environment | a `SecretStore` named `vault`, a service account `eso-vault`, and an `ExternalSecret` named `test-app-db` in each of `development` and `production`; the same triple in `ai` since Tier 4 Phase 10 (`ExternalSecret/open-webui-secret` ← `secret/ai/webui`) |
| Auth | Kubernetes auth, role per namespace (`test-app-dev`, `test-app-prod`), bound to `eso-vault` in that namespace only |
| Refresh | `refreshInterval: 1m`, so a `vault kv put` lands in about a minute |

The per-namespace split is the whole design. The SecretStore names the role, the role
names the policy, and the policy names exactly one path. A pod in `development` cannot
ask for a prod secret even if it is handed the exact path, because its token was never
granted that path.

## What it does not do

- **It copies; it does not encrypt.** The Kubernetes Secret in etcd is still base64.
  Anyone with `kubectl get secret -o yaml` in a namespace can read the value. ESO moves
  the trust boundary to Vault; it does not remove the one inside the cluster.
- **It does not restart your app.** A rotated value updates the Secret; the running pod
  keeps its startup environment until something restarts it. Documented lab shortcut.
  (Also why AGENTS.md rule 2 forbids printing secret values even when `kubectl get secret`
  is permitted to inspect structure.)
- **A sealed Vault looks like a misconfiguration.** `InvalidProviderConfig: unable to
  create client` is what ESO reports for *any* client setup failure, including the 503
  Vault returns while sealed. The real error is in the operator log.
- **Each namespace needs its own wiring.** Open WebUI's key needed the full triple again
  in `ai` — service account `eso-vault`, SecretStore `vault`, role `ai-webui` (Tier 4
  Phase 10, `Scripts/vault-ai-setup.sh`). Three roles for three namespaces, and the `ai`
  one reads exactly one path: `secret/data/ai/webui`.

## Where to see it

- Guide: [Tier 2](../Setup/tier2-vault-secrets.md)
- Files: `Demos/test-app/base/{secretstore,externalsecret,eso-serviceaccount}.yaml`, `argocd/external-secrets.yaml`
- Log: [Tier 2 §3.6–3.8](../Docs/tier2/tier2-build-log.md)
