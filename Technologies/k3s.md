# k3s

| | |
|---|---|
| **Tier** | 1 (GPU agent added in 4) |
| **Version here** | `v1.37.3+k3s1` on all four nodes |
| **Managed by** | GitOps after install. ArgoCD does not install k3s: `Scripts/bootstrap-tier1.sh` does, then applies `argocd/root.yaml` |

## What it does

k3s is a full Kubernetes distribution in one small binary. It runs the control plane
(the API server, etcd or SQLite for state) and the node agent (containerd, kubelet),
and it bundles three things a bigger distribution would normally need installed
separately: Traefik ingress, metrics-server, and the local-path storage provisioner
that backs the PVCs in this lab.

Each node joins the cluster over HTTPS on `:6443` with a shared node token, so from
Kubernetes' point of view `vm-control`, `vm-worker-1`, `vm-worker-2` and `vm-gpu` are
four equal machines.

## Why I used it

**Size against my hardware.** These VMs are small: 2.5–4 GB each. A full kubeadm or
AKS-style control plane would eat a large part of that before a single workload ran, and
`vm-control` already sits at about 62% of its memory with the cluster itself. k3s is the
same API server with a much smaller footprint, which is the whole reason the three-node
layout fits on one host.

**One binary to reason about.** One install command per node, one token, one service to
restart. When the GPU toolkit was added later, the same property paid off again: k3s
detects `nvidia-container-toolkit` at agent startup and registers the `nvidia` containerd
runtime on its own, with no manual containerd config to keep in sync.

## How it is set up here

| Item | Value |
|---|---|
| Server | `vm-control` (192.168.1.101), the only control plane |
| Agents | `vm-worker-1`, `vm-worker-2`, `vm-gpu` |
| Bundled | Traefik v3.7.19 ingress, metrics-server, local-path provisioner |
| Install | `Scripts/bootstrap-tier1.sh` on the workstation, `curl -sfL https://get.k3s.io` per node |
| GPU node | label `gpu=nvidia`, taint `nvidia.com/gpu=present:NoSchedule` |

The taint is the part worth explaining: it keeps ordinary workloads off the GPU node,
because that node has 2.9 GiB of memory and one GPU, both reserved for Ollama. Only a pod
that tolerates the taint and requests `nvidia.com/gpu: 1` can land there.

## What it does not do

- **No HA control plane.** One server node means one API server; lose `vm-control` and
  every later tier stops with it.
- **No default-deny network policy.** Any pod can reach any other pod; the mesh in Tier 3
  encrypts the traffic but the cluster does not restrict who may talk to whom.
- **Local storage only.** The PVCs are `local-path`, so a model file lives on one node's
  disk and dies with that VM.
- **A single point of trust.** The kubeconfig pulled to the laptop points at one IP with
  one admin user; there are no per-user roles in this lab.

## Where to see it

- Guide: [Tier 1](../Setup/tier1-kubernetes-gitops.md)
- Script: `Scripts/bootstrap-tier1.sh`
- Log: [Tier 1 build log](../Docs/tier1/tier1-build-log.md), [Tier 4 pre-setup §3.4](../Docs/tier4/tier4-build-log.md#34-the-ram-budget-workers-from-4-gb-to-25-gb)
