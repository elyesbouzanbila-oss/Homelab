# NVIDIA device plugin and RuntimeClass

| | |
|---|---|
| **Tier** | 4 |
| **Version here** | chart `nvidia-device-plugin` `0.20.2`; RuntimeClass `nvidia`, handler `nvidia` |
| **Managed by** | ArgoCD: `argocd/gpu-runtimeclass.yaml` (wave 0), `argocd/nvidia-device-plugin.yaml` (wave 1) |

## What it does

Two Kubernetes objects, two jobs:

- The **device plugin** is a DaemonSet that runs on the GPU node, talks to the NVIDIA
  driver, and tells kubelet "this node has `nvidia.com/gpu: 1`". That is what makes the
  GPU a *schedulable resource* rather than a fact about a machine: a pod writes
  `limits: {nvidia.com/gpu: 1}` and the scheduler places it, and only there.
- The **RuntimeClass** names a container runtime variant (`handler: nvidia`). A pod
  asks for it with `runtimeClassName: nvidia`, and the runtime on that node hands the
  pod the device the plugin allocated.

## Why I used them

**Because the alternative is the fallback, and I did not want the fallback.** A GPU driver
on the host plus an Ollama systemd service plus an Endpoints object would work, and would
prove nothing about Kubernetes. With the plugin, "the model runs on the GPU" is a
scheduling fact I can read off `kubectl get node vm-gpu -o jsonpath='{.status.allocatable}'`
— `nvidia.com/gpu: "1"` — and it is enforced by the scheduler, not by my memory of where
I put things.

**The RuntimeClass got its own Application because ordering is the lesson.** The class
started life in `stacks/ai/` next to Ollama. But the device plugin itself runs with
`runtimeClassName: nvidia`, and the plugin is wave 1 alongside the `ai` app — so a class
living in a wave-1 Application cannot exist when wave 1 starts. It moved to
`stacks/gpu/` with a wave-0 Application of its own: the smallest possible version of
"a dependency is not a neighbour, it is an earlier wave".

## How it is set up here

| Item | Value |
|---|---|
| RuntimeClass | `stacks/gpu/runtimeclass.yaml`, `handler: nvidia`, wave 0 |
| Device plugin | wave 1, namespace `nvidia-device-plugin`, pod `Running` on `vm-gpu` |
| Chart | `0.20.2` pinned (the guide's `*` was not kept) |
| Selection | `nodeSelector: {gpu: nvidia}` + toleration for `nvidia.com/gpu` |
| Override | `affinity: null` — the chart default waits for NFD labels this cluster does not run |

That last row earned its place. The chart's default affinity expects
`feature.node.kubernetes.io/pci-10de.present`, a label the Node Feature Discovery
DaemonSet writes. There is no NFD here, so with the default the plugin pod stays
`Pending` forever while looking perfectly reasonable. Dropping the affinity and selecting
by the node's own label is the fix, and it lives in Git next to the chart version it
applies to.

## What it does not do

- **It advertises; it does not share.** One GPU, one pod, no time-slicing, no MIG, no
  queue. A second consumer waits.
- **It does not prove the runtime path.** The plugin can report a GPU that no container
  can actually open. That is why the Tier 4 log has a smoke-test pod
  (`nvidia-smi` from inside a pod under the `nvidia` class) before Ollama was deployed:
  the plugin answering is a different claim from a pod seeing the card.
- **It says nothing about memory.** VRAM is invisible to the scheduler; a pod that
  requests the GPU and then loads a model that does not fit fails at runtime, not at
  schedule time.
- **Node labels are my responsibility.** Nothing sets `gpu=nvidia` but a `kubectl label`
  and the taint; rebuild the node and they are gone, and with them the whole chain.

## Where to see it

- Files: `stacks/gpu/runtimeclass.yaml`, `argocd/{gpu-runtimeclass,nvidia-device-plugin}.yaml`, `stacks/ai/ollama.yaml`
- Log: [Tier 4 §4.4–4.5](../Docs/tier4/tier4-build-log.md)
- Check: `Scripts/verify-tier4.sh`
