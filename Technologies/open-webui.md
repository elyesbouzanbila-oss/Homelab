# Open WebUI

| | |
|---|---|
| **Tier** | 4 |
| **Version here** | `ghcr.io/open-webui/open-webui:v0.14.0-slim` (pinned; the full image is ~1.6 GB, the slim build ~197 MB) |
| **Managed by** | ArgoCD: `stacks/ai/open-webui.yaml` in the `ai` Application |
| **Listens on** | `8080` in the container → Service `80` → Ingress `ai.local` |

## What it does

Open WebUI is the chat front end for Ollama: a browser UI with accounts, chat history and
a model picker, talking to the Ollama Service over the cluster network
(`OLLAMA_BASE_URL=http://ollama:11434`). The first account created becomes the admin.

It is the only user-facing part of the AI tier, which is also why it is the natural
canary target Flagger could actually roll (discussed in Phase 10, not built) — you cannot
have two Ollama pods on one GPU, but you can have two UIs.

## Why I used it

**A chat UI is what makes the tier demonstrable.** "The model answers `curl`" is a claim;
a person typing into a browser is evidence. Ollama alone would have left Tier 4 as a
scheduling exercise with nothing to show at the end of it.

**The slim image, deliberately.** The first draft used `v0.2.7` (2024) and the full build
in `main`. Both were wrong for this link: the full image is 1.6 GB against a connection
that took 22m31s for 3.47 GB. `v0.14.0-slim` is pinned and a tenth of the size, and the
bundled speech/embedding models it leaves out are exactly the parts this lab does not use.

## How it is set up here

| Item | Value |
|---|---|
| Persistent data | 2 GiB PVC at `/app/backend/data` (accounts and chats; the secret key is **not** in there any more) |
| Strategy | `Recreate` — one ReadWriteOnce volume, so no overlapping replicas |
| Placement | `nodeAffinity` excludes nodes labelled `gpu`, keeping it off `vm-gpu` |
| Resources | requests 512Mi, limit 1Gi |
| `WEBUI_SECRET_KEY` | from the ESO-synced Secret `open-webui-secret` (Vault path `secret/ai/webui`, key `secret_key`) — Tier 4 Phase 10. When set, the app does not write a key to the PVC |

The placement is the part worth defending. Ollama already requests 2 GiB of the GPU node's
2.9 GiB; a UI pod with no affinity landed there would sit `Pending` and the `ai` app would
report Degraded for reasons that have nothing to do with the UI. Keeping it on a worker is
a scheduling decision, written down in the manifest.

## What it does not do

- **The key is in Vault, but rotation still needs a restart.** ESO copies it into the
  Kubernetes Secret `open-webui-secret` in `ai` (third Vault role, `ai-webui`, after the
  two test-app roles); the running pod keeps its startup key until it restarts, the same
  documented shortcut as Tier 2. The PVC still holds accounts and chats, un-backed-up.
- **No TLS.** `ai.local` is plain HTTP through Traefik, and the name exists only in the
  laptop's hosts file. It is the Tier 1 shortcut, unchanged.
- **It reconciles nothing.** Open WebUI is a workload like any other; ArgoCD owns its
  manifest, not its data. Delete the PVC and the accounts and chats are gone, and Git
  cannot bring them back.
- **It does not prove inference.** A chat reply proves the whole path — browser, ingress,
  Service, Ollama, GPU — which is the point; but the UI itself measures none of it. There
  are no tokens-per-second numbers anywhere in this lab.

## Where to see it

- File: `stacks/ai/open-webui.yaml`
- Log: [Tier 4 §4.6, §5.2, §5.4](../Docs/tier4/tier4-build-log.md) — including the version of this manifest that did not parse at all
- Screenshots: `Docs/pictures/tier4/ai setup/` (`test_open-webui.png`)
