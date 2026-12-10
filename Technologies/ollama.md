# Ollama

| | |
|---|---|
| **Tier** | 4 |
| **Version here** | `ollama/ollama:0.40.21` (pinned; `:latest` re-pulls on every start) |
| **Managed by** | ArgoCD: `argocd/ai.yaml` → `stacks/ai/ollama.yaml`, namespace `ai` created by `CreateNamespace=true` |
| **Listens on** | `11434`, Service `ollama.ai:11434` |

## What it does

Ollama is a local model server. It downloads a model, loads it onto the GPU, and serves
inference over a small HTTP API that Open WebUI (and `curl`) can talk to over the cluster
network. In this lab it is three resources: a 20 GiB PVC for the model files, one
Deployment, one Service.

## Why I used it

**It is the smallest thing that runs a model on a GPU and exposes an API.** I did not want
to learn a serving framework, write a Dockerfile, or manage CUDA libraries myself before
proving anything about Kubernetes. Ollama collapses "run llama3.2 on the 1660" into one
image and one `ollama pull`. The interesting questions in Tier 4 — can the scheduler see
the GPU, can a pod hold it, does the model survive a restart — are all Kubernetes
questions, and Ollama is deliberately not in the way of them.

**It fits the card.** A 3B model at 4-bit quantization is about 2 GB of VRAM; a 7B is
about 4.5 GB plus context. With 6 GB on a GTX 1660 that is the usable range, and Ollama's
model library makes the smaller one a single command (`ollama pull llama3.2:1b`).

## How it is set up here

| Item | Value |
|---|---|
| Image | `ollama/ollama:0.40.21`, 3.47 GB (22m31s to pull on this link) |
| GPU | `limits: {nvidia.com/gpu: 1}`, `runtimeClassName: nvidia`, `nodeSelector: {gpu: nvidia}` |
| Strategy | `Recreate` — one GPU, so two replicas must never overlap |
| Memory | requests 2 GiB, limit `2500Mi` (the guide's `4Gi` could never schedule on a 3 GiB node) |
| Readiness | `GET /` on port 11434, delay 5s |
| Models | files on the PVC at `/root/.ollama`; `ollama list` in the pod is the inventory |

The two values that matter most are the ones a reviewer would not look for first:
`Recreate`, because a rolling update would ask the scheduler for a second GPU that does
not exist, and the memory limit, because the node advertises 2957672Ki and a limit above
that is an OOM kill waiting for a model load.

## What it does not do

- **It does not queue, batch or share.** One model, one replica, one GPU. A second request
  waits; there is no inference queue depth to graph.
- **It gives no inference metrics.** Tokens per second and time to first token are not
  measured anywhere in this lab. Linkerd injection is on for `ai` since Phase 10, but the
  Ollama pod predates the annotation and runs without a proxy (1/1) until its next
  rollout, so even request latency is only partly visible.
- **Model loading is manual.** Models are files pulled by hand into a PVC: no registry, no
  digest pinning, no signed artifact. "The model is the deployment" is not true here.
- **VRAM is invisible to the scheduler.** The plugin advertises a GPU count, not 6144 MiB,
  so an oversized model fails at load time, in the logs, not at schedule time.
- **A pod on the wrong node runs on CPU without saying so.** If the selector or the
  toleration breaks, Ollama still answers — slowly. The check is placement
  (`kubectl get pods -o wide`), not the reply.

## Where to see it

- File: `stacks/ai/ollama.yaml`
- Log: [Tier 4 §4.5, §4.7, §5.1](../Docs/tier4/tier4-build-log.md) — the 22-minute pull and the `ContainerCreating`-looks-broken problem
- Screenshots: `Docs/pictures/tier4/ai setup/` (`pulling_ollama_model.png`, `verify_the_model_works.png`)
