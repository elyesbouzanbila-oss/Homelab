# HashiCorp Vault

| | |
|---|---|
| **Tier** | 2 |
| **Version here** | `2.2.2`, file storage, Shamir 3-of-5, KV v2 at `secret/` |
| **Managed by** | a native systemd service on the Debian host, installed by `Scripts/vault-install.sh`, seeded by `Scripts/vault-k8s-setup.sh` |

## What it does

Vault is a secrets manager: it stores credentials behind an API, with authentication,
per-path policies and an audit log. Vault does not give secrets to applications directly —
the External Secrets Operator asks Vault on their behalf and writes Kubernetes Secrets
(Tier 2's second half).

The KV v2 engine is what the lab uses: `secret/test-app/dev/db` and
`secret/test-app/prod/db`, each with a `username` and a `password`.

## Why I used it

**So the secret never has to be in Git, in an image, or in a manifest.** That is the
sentence that matters. A Kubernetes Secret is base64, not encryption, and anything
committed to a repo is committed forever. Vault moves the value out of the repository
entirely: Git holds a path and a role, Vault holds the value, and the two can be rotated
independently.

**Least privilege per environment.** The dev and prod policies are separate paths
(`secret/data/test-app/dev/*`, `secret/data/test-app/prod/*`) bound to separate
Kubernetes auth roles, each bound to the `eso-vault` service account in one namespace
only. Dev cannot read prod, and that is a property of Vault's policy, not of my
discipline.

**Rotation without a deploy.** `vault kv put secret/test-app/dev/db password=rotated-789`
reaches the cluster in about a minute, no commit, no image rebuild — the rotation demo
(Tier 2 build log, §3.8) is the proof of that sentence.

## How it is set up here

| Item | Value |
|---|---|
| Runs on | `homelab-host`, native systemd unit (never Docker on this host) |
| Address | `https://192.168.1.124:8200`, TLS, cert valid for the host IP |
| Storage | file backend, one node |
| Auth | Kubernetes auth method; reviewer token from the `vault-auth` service account |
| Policies | `test-app-dev`, `test-app-prod`, one path each |
| Unseal | Shamir 3-of-5, typed by hand after every reboot (`Scripts/vault-unseal.sh`) |

The Kubernetes auth method is what turns "who is asking" into Vault's language: the ESO
pod in a namespace presents a service-account token, Vault checks it against the API
server using the reviewer token, and only then issues a Vault token scoped to that
namespace's policy. No static credential is copied into the cluster.

## What it does not do

- **No HA.** Single node, file storage, one unseal procedure. A disk failure is a secrets
  outage for everything that depends on it.
- **No auto-unseal.** Every host reboot seals Vault, and the first symptom on the cluster
  side is ArgoCD showing `test-app-dev`/`test-app-prod` **Degraded** while every pod is
  `Running` — because the unhealthy `SecretStore` is what ArgoCD scores.
- **Sealed looks like a TLS failure.** ESO wraps any client-setup error, a 503 "sealed"
  included, as `InvalidProviderConfig: unable to create client`. The operator log is the
  only place the real error appears (Tier 3 log, §3.14).
- **Rotation does not restart the app.** A rotated password reaches the Kubernetes Secret
  in a minute; the running pod keeps the old environment value until it restarts. This is
  a documented shortcut, not a bug.
- **The UI key moved — with the usual caveat.** Since Tier 4 Phase 10, Open WebUI's
  `WEBUI_SECRET_KEY` is read from Vault (`secret/ai/webui`, role `ai-webui`, one path
  only) instead of being generated into its PVC. A rotated value still needs a pod
  restart to take effect.

## Where to see it

- Guide: [Tier 2](../Setup/tier2-vault-secrets.md)
- Scripts: `Scripts/vault-install.sh`, `Scripts/vault-unseal.sh`, `Scripts/vault-k8s-setup.sh`
- Log: [Tier 2](../Docs/tier2/tier2-build-log.md), [Tier 3 §3.14](../Docs/tier3/tier3-build-log.md#314-the-vault-incident-that-came-with-the-upgrade-2026-12-08)
