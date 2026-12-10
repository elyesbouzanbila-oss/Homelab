# Tier 3 Build Log: Linkerd mTLS + Flagger Canary

What I actually built for the service-mesh tier, in the order it happened, with
the mistakes left in. Same shape as the Tier 1 and Tier 2 logs: environment,
status, the work in order, then problems, operating notes, production gaps and
open items. Screenshots are in `Docs/pictures/tier3/`.

Companion to `Setup/tier3-service-mesh.md`, which is the spec.

Last updated: 2026-12-08

---

## 1. Environment

| Item | Value |
|---|---|
| Workstation | OMEN 16 laptop, Windows 11 Pro, Ryzen 9 8940HX, 16 GB RAM |
| Working shell | WSL2 Debian 13 (trixie), `fish` 4.0.2 |
| Cluster host | `homelab-host` (Debian 13), VMs on `br0` from Tier 0 |
| VMs | Ubuntu 24.04.5 LTS, 2 vCPU / 4 GB / 30 GB each (the two workers were later shrunk to 2.5 GB in Tier 4) |
| k3s | `v1.37.3+k3s1` on all three nodes |
| Linkerd | `edge-26.12.1` (edge channel, CLI and control plane matched) |
| Linkerd Viz | bundled `prometheus`, `web`, `tap`, `tap-injector`, `metrics-api` in `linkerd-viz` |
| Gateway API CRDs | chart `gateway-api-crd` 1.7.1 (`v1.7.0` CRDs), pre-installed in Tier 1 |
| Flagger | Helm release `flagger` 1.45.0 in `flagger-system` |
| SMI | Helm release `linkerd-smi` 1.0.4 (adaptor `v0.2.7`) in `linkerd-smi` |
| Load tester | Helm release `flagger-loadtester` 0.39.0 in `demo` |
| Demo app | `podinfo` 6.0.0 → 6.0.1 in namespace `demo` |
| Ingress | Traefik v3.7.19 (not meshed) |
| Vault | `2.2.2` on `homelab-host`, native systemd, TLS (certs re-issued 2026-12-07), Shamir 3-of-5 |

Meshed namespaces (`linkerd.io/inject: enabled`): `development`, `demo`, `split`.
`production` is deliberately left unmeshed, so the same app exists in both a
meshed and an unmeshed environment.

Resource headroom, measured after the control plane and viz were running:

| Node | CPU | Memory |
|---|---|---|
| `vm-control` (192.168.1.101) | 294m (14%) | 2772 MiB (70%) |
| `vm-worker-1` (192.168.1.102) | 255m (12%) | 1341 MiB (34%) |
| `vm-worker-2` (192.168.1.103) | 185m (9%) | 1208 MiB (30%) |

---

## 2. Status

- [x] Pre-flight: `linkerd check --pre` clean, resources checked on all three nodes
- [x] Gateway API CRDs and Linkerd CRDs installed
- [x] Linkerd control plane `edge-26.12.1` installed, `linkerd check` passes
- [x] `development` meshed: sidecars injected, `api` and `web` at 2/2
- [x] Traffic in the mesh confirmed (`linkerd viz stat`, dashboard)
- [x] Linkerd Viz installed and reached over port-forward
- [x] mTLS verified with `linkerd viz edges`, enforced on `development` with `default-inbound-policy`
- [x] mTLS enforcement removed again after it broke unmeshed Traefik (see 3.5)
- [x] `linkerd-smi` adaptor installed (Flagger's Linkerd provider needs `TrafficSplit`)
- [x] Flagger installed, pointing at the Prometheus in `linkerd-viz`
- [x] `demo` namespace, podinfo Deployment and load tester created (no podinfo Service — Flagger owns them)
- [x] `Canary` created, Flagger cloned `podinfo-primary`, original scaled to 0
- [x] Successful canary: weights 10 → 20 → 30 → 50, promoted
- [x] Failure demo: injected errors, success rate dropped under 99%, rolled back after 5 failed checks
- [x] Second failure demo: image tag that does not exist, rollout never became ready, rolled back
- [x] Phase 7 manifests committed (`0dcfe49`) — `Demos/podinfo/` and four Applications in `argocd/`
- [x] Phase 7 adoption done: the three Helm releases uninstalled in order, `argocd/root.yaml` applied, ArgoCD now installs `linkerd-smi` 1.0.4, `flagger` 1.45.0 and `flagger-loadtester` 0.39.0 — all Synced/Healthy
- [x] Chart versions pinned in the three infra Applications
- [x] Canary triggered from Git: ArgoCD's `selfHeal` reverted the broken demo tag, Flagger ran a full analysis and promoted (3.12)
- [x] Phase 8 bonus: `split` namespace, two podinfo versions behind one parent Service, 90/10 then 50/50 over `HTTPRoute`
- [x] Phase 8 A/B: the `x-version` header route verified 10/0 vs 0/10 (3.13)
- [x] Phase 7/8 follow-ups committed (`42adbcb`): `Demos/split/` (namespace + A/B route, weighted route kept as a commented reference), `argocd/split.yaml`, the version pins, and the dev-overlay namespace manifest
- [x] Pushed `master` past `42adbcb`; `homelab-root` created the `split` Application and it shows Synced/Healthy

---

## 3. What I did, in order

### 3.1 Phase 1: pre-flight (Phase 1)

`linkerd check --pre` against the k3s cluster, then the resource check the guide
asks for before anything is installed:

```bash
linkerd check --pre
kubectl top nodes
```

The CRDs check was the one that mattered, because k3s does not ship the Gateway
API CRDs. They were already there from Tier 1 (`gateway-api-crd` Helm release),
which is why `--pre` came back clean first try.

![cluster meets the Linkerd requirements](<../pictures/tier3/linkerd/laptop/verify_cluster_meets_requirements.png>)

![resource check on all three nodes](<../pictures/tier3/resource_check_on_all_nodes.png>)

### 3.2 Phase 2: install Linkerd (Phase 2)

CRDs first, then the control plane:

```bash
linkerd install --crds | kubectl apply -f -
linkerd install | kubectl apply -f -
linkerd check
```

I used the **edge** channel rather than stable, so the CLI and the control plane
versions have to match: the running controller is `cr.l5d.io/linkerd/controller:edge-26.12.1`.
Mixing an edge CLI with a stable control plane (or the reverse) is the usual
cause of `linkerd check` version mismatches.

![installing the Linkerd control plane](<../pictures/tier3/linkerd/laptop/installing_linkerd.png>)

![Linkerd CRDs applied](<../pictures/tier3/linkerd/control plane/install/install_linkerd_CRDs.png>)

![install verification](<../pictures/tier3/linkerd/laptop/verify_installation.png>)

![post-install check](<../pictures/tier3/linkerd/control plane/install/verify_post_installation.png>)

![edge channel confirmed](<../pictures/tier3/linkerd/control plane/mTLS/verify_edge.png>)

### 3.3 Phase 3: mesh the sample app (Phase 3)

Only `development` was meshed — that is the point of the tier: the same app runs
meshed in one environment and unmeshed in the other, so the difference is
visible rather than theoretical.

```bash
kubectl annotate namespace development linkerd.io/inject=enabled
kubectl -n development rollout restart deployment/api deployment/web
kubectl -n development get pods
# api-...   2/2   Running
# web-...   2/2   Running
```

Injection only happens at pod creation, so without the restart the annotation
sits there and nothing changes. Traffic came from a load generator pod inside
the namespace, because browser traffic through Traefik is not in the mesh
(Traefik is not meshed) and would show up as plain, unsecured connections.

![sidecar injection enabled for development](<../pictures/tier3/linkerd/control plane/mesh/development/enable_sidecar_injection_for_development.png>)

![pods restarted so injection applies](<../pictures/tier3/linkerd/control plane/mesh/development/restart_the_pods_to_inject.png>)

![verify the mesh](<../pictures/tier3/linkerd/control plane/mesh/development/verify_mesh.png>)

![generate traffic](<../pictures/tier3/linkerd/control plane/mesh/development/generate_traffic.png>)

![verify traffic in the mesh](<../pictures/tier3/linkerd/control plane/mesh/development/verify_traffic.png>)

![the same traffic in the dashboard](<../pictures/tier3/linkerd/control plane/mesh/development/verify_traffic_through_webUI.png>)

### 3.4 Observability: Linkerd Viz

```bash
linkerd viz install | kubectl apply -f -
linkerd viz check
linkerd viz dashboard &        # port-forwards to 127.0.0.1:50750
```

The dashboard is where the mesh stops being abstract: mTLS column, success rate
per route, live taps. It also matters later, because the Prometheus bundled with
viz is the metrics source Flagger reads.

![install viz](<../pictures/tier3/linkerd/control plane/observation/install_viz.png>)

![port-forward](<../pictures/tier3/linkerd/control plane/observation/portforwarding.png>)

![the viz dashboard](<../pictures/tier3/linkerd/control plane/observation/check_the_web_dashboard.png>)

### 3.5 Phase 4: verify and enforce mTLS (Phase 4)

First prove the traffic is already encrypted — Linkerd does mTLS by default
between meshed pods, there is nothing to switch on:

```bash
linkerd viz edges deploy -n development
linkerd viz tap deploy/web -n development
```

Then enforce it, so an unmeshed client is rejected instead of falling back to
plaintext:

```bash
kubectl annotate namespace development linkerd.io/default-inbound-policy=all-authenticated
```

That worked, and it also broke `dev.test-app.local` in the browser: Traefik is not
meshed, so its requests were rejected. The choice is mesh the ingress controller
or drop the policy for the demo, and for this tier I dropped it — `development`
currently has `linkerd.io/inject: enabled` and no `default-inbound-policy`:

```bash
kubectl annotate namespace development linkerd.io/default-inbound-policy-
```

![enforce mTLS for the development namespace](<../pictures/tier3/linkerd/control plane/mTLS/enforce_mTLS_for_the_entire_development_ns.png>)

![test the policy](<../pictures/tier3/linkerd/control plane/mTLS/test_the_policy.png>)

![tap to inspect live requests](<../pictures/tier3/linkerd/control plane/mTLS/using_tap_to_inspect_live_requests.png>)

### 3.6 Phase 5: Flagger, the load tester and the Canary (Phase 5)

Three pieces, in this order, because each depends on the previous one:

```bash
helm repo add flagger https://flagger.app
helm upgrade -i linkerd-smi flagger/linkerd-smi -n linkerd-smi --create-namespace
helm upgrade -i flagger flagger/flagger -n flagger-system --create-namespace \
  --set meshProvider=linkerd \
  --set metricsServer=http://prometheus.linkerd-viz:9090
helm upgrade -i flagger-loadtester flagger/loadtester -n demo --create-namespace
```

`linkerd-smi` is not optional with the Linkerd provider: Flagger shifts traffic
by creating a `TrafficSplit`, and the SMI adaptor is what turns that into
Linkerd service profiles. No adaptor, no weight changes, and the canary sits at
"Initializing".

Then the demo app:

```bash
kubectl create namespace demo
kubectl annotate namespace demo linkerd.io/inject=enabled
kubectl apply -f podinfo-deployment.yaml
```

**No Service for podinfo.** Flagger creates `podinfo`, `podinfo-primary` and
`podinfo-canary` itself and rewrites their selectors on every rollout; a
hand-made Service either conflicts or gets its selector overwritten.

The `Canary` used here, now in `Demos/podinfo/canary.yaml`:

```yaml
analysis:
  interval: 30s
  threshold: 5
  stepWeight: 10
  maxWeight: 50
  metrics:
    - name: request-success-rate
      thresholdRange: {min: 99}
      interval: 1m
    - name: request-duration
      thresholdRange: {max: 500}
      interval: 1m
  webhooks:
    - name: load-test
      type: rollout
      url: http://flagger-loadtester.demo/
      metadata:
        cmd: "hey -z 2m -q 10 -c 2 http://podinfo-canary.demo:9898/"
```

The load-test webhook is what makes the analysis meaningful: without traffic
hitting the canary pods, `request-success-rate` has no data and the canary
stalls. The load tester pod must itself be meshed (2/2) for that traffic to
count, which is why `demo` is annotated.

![install SMI and Flagger](<../pictures/tier3/linkerd/control plane/canary & flagger/install/install_SMI_extention_&_flagger.png>)

![Flagger's Prometheus](<../pictures/tier3/linkerd/control plane/canary & flagger/install/verify_prometheus.png>)

![create the demo namespace](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/create_namespace.png>)

![podinfo Deployment and load tester](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/create_app_and_load_tester.png>)

![create the Canary resource](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/canary/create_Canary_resource.png>)

![verify the resource](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/canary/verify_the_resource.png>)

`kubectl -n demo get deploy` is the checkpoint here: `podinfo` at `0/0`,
`podinfo-primary` at `2/2`, three Services owned by Flagger. If `podinfo` still
shows replicas, the `Canary` did not initialize.

### 3.7 The first canary release

A release is a change to the pod template — new image tag — and nothing else:

```bash
kubectl -n demo set image deployment/podinfo podinfod=ghcr.io/stefanprodan/podinfo:6.0.1
kubectl -n demo get canary podinfo -w
```

Flagger detected the new revision, turned `podinfo-canary` on with 10% of the
traffic, ran the load webhook, advanced 20 → 30 → 50 and promoted. `podinfo-primary`
ended on `6.0.1` and the original Deployment went back to zero.

![trigger a canary release](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/canary/trigger_a_canary_release.png>)

![monitor the canary's health](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/canary/monitor_the_new_canarys_health.png>)

### 3.8 Phase 6: failure demo with injected errors (Phase 6)

Two independent failure modes. The first injects HTTP errors into the canary so
that `request-success-rate` collapses:

```bash
kubectl -n demo set image deployment/podinfo podinfod=ghcr.io/stefanprodan/podinfo:6.0.1
# with the canary running, flip the canary pod into failing responses
```

The event stream from Flagger tells the whole story — advance to 10, 20, 30,
then halt because 91.7%, 83.8%, 83.0%, 68.2%, 73.1% are all under the 99%
threshold, roll back on the fifth failed check, and scale the canary down:

```
Advance podinfo.demo canary weight 10
Halt podinfo.demo advancement success rate 91.70% < 99%
Halt podinfo.demo advancement success rate 83.87% < 99%
Rolling back podinfo.demo failed checks threshold reached 5
Canary failed! Scaling down podinfo.demo
```

`podinfo-primary` kept serving the last good version throughout, which is the
whole point: users never saw the bad pods.

![inject errors into the canary](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/canary/inject_errors_into_it.png>)

![after a while the canary fails](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/canary/after_a_while_the_canary_fails.png>)

![verify the rollback](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/canary/verify_rollback.png>)

### 3.9 Phase 6, second test: an image tag that does not exist

The other failure mode is a rollout that never becomes ready at all:

```bash
kubectl -n demo set image deployment/podinfo podinfod=ghcr.io/stefanprodan/podinfo:does-not-exist
kubectl -n demo get pods -w
```

Image pull fails, `podinfo-canary` never reaches ready, Flagger times out and
rolls back. This is still the state of the demo cluster right now — `Canary`
`Failed`, `podinfo` Deployment pinned to `does-not-exist`, `podinfo-primary`
serving `6.0.1`:

```
NAME                    STATUS   WEIGHT
canary.flagger.app/podinfo   Failed   0

message: Canary analysis failed, Deployment scaled to zero.
```

That was the end state of the manual demo. It did not stay — the next time
ArgoCD reconciled, `selfHeal` corrected the tag and that correction *became* a
canary release; see 3.12.

![trigger a new canary for the second test](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/canary/trigger_a_new_canary.png>)

![push an image tag that does not exist](<../pictures/tier3/linkerd/control plane/canary & flagger/demo/canary/push_an_image_tag_hat_doesn't_exist_(second_failure_test).png>)

### 3.10 Phase 7: put the mesh and the canary under ArgoCD

The manual demo left the interesting parts outside Git. Commit `0dcfe49`
(`necessaray files for tier3 phase 7.`) added:

```
Demos/podinfo/namespace.yaml      demo namespace + linkerd.io/inject: enabled
Demos/podinfo/deployment.yaml     the one Deployment Flagger watches (6.0.0, 2 replicas)
Demos/podinfo/canary.yaml         the Canary above, unchanged values
argocd/linkerd-smi.yaml           Helm Application, sync wave -2
argocd/flagger.yaml               Helm Application, sync wave -1
argocd/flagger-loadtester.yaml    Helm Application, sync wave 0
argocd/podinfo.yaml               directory Application, sync wave 1
```

Four details that came out of this:

1. **Sync waves, not ordering by hand.** `Canary` is a CRD-backed resource that
   only exists after Flagger is installed, so the Applications are ordered
   `-2 linkerd-smi` → `-1 flagger` → `0 flagger-loadtester` → `1 podinfo`.
2. **`argocd/root.yaml` had to widen its `directory` block.** It used to include
   only `test-app-*.yaml`, so none of the new Applications would ever have been
   picked up:
   ```yaml
   directory:
     include: "*.yaml"
     exclude: "{test-app,root}.yaml"
   ```
   `test-app.yaml` stays excluded (it is stale, see the Tier 1 log) and `root.yaml`
   excludes itself because it is applied by hand.
3. **`ignoreDifferences` on `/spec/replicas`.** Flagger scales the watched
   Deployment to 0; without this ArgoCD sees drift and scales it back, and the
   two controllers fight:
   ```yaml
   ignoreDifferences:
     - group: apps
       kind: Deployment
       jsonPointers: ["/spec/replicas"]
   syncPolicy:
     syncOptions: [RespectIgnoreDifferences=true]
   ```
4. **No Service**, same as before — `Demos/podinfo/` has no `service.yaml`.

Adoption stayed open until the day after that commit; how it finished is 3.12.
The uninstall order is load tester → Flagger → SMI, because removing SMI first
deletes the `TrafficSplit` CRDs Flagger needs:

```bash
helm uninstall flagger-loadtester -n demo
helm uninstall flagger -n flagger-system
helm uninstall linkerd-smi -n linkerd-smi
```

One Kubernetes subtlety behind all of this: **committing a manifest is the
deploy step** once ArgoCD manages a resource. `kubectl set image` on a
GitOps-managed Deployment would be reverted by `selfHeal`; the tag has to change
in `Demos/podinfo/deployment.yaml`.

### 3.11 Phase 8 bonus: HTTPRoute splitting and A/B

Flagger drives `TrafficSplit` because the SMI project is archived, but Linkerd's
own routing API is the Gateway API `HTTPRoute`. The bonus builds the same idea by
hand in a separate namespace, so it cannot interfere with the Flagger-owned
Services.

`Demos/split/` holds three objects plus two versions of the app:

- `echo-v1` and `echo-v2` Deployments, podinfo 6.0.0 with
  `PODINFO_UI_MESSAGE=v1` / `v2` so the response identifies the backend
- `echo-v1` / `echo-v2` Services, and a parent Service `echo` whose selector
  matches nothing
- `HTTPRoute` objects with `parentRefs: {name: echo, kind: Service, group: core, port: 80}`

Weights are relative, not percentages — `90/10` and later `50/50`:

```bash
kubectl -n development exec loadgen -- sh -c \
  'for i in $(seq 50); do curl -s http://echo.split/api/info; echo; done' \
  | grep -o '"message": *"v[12]"' | sort | uniq -c
```

Observed: 46/4 at 90/10, then 29/21, 24/26, 32/18, 24/26 at the (mistyped)
58/50, then 25/25 at 50/50.

Routing is applied by the **client-side** proxy, so only meshed callers see it —
`loadgen` in `development` is 2/2 and therefore works, Traefik would not.

![create and annotate the split namespace](<../pictures/tier3/linkerd/control plane/advanced traffic splitting/random split/create_and_annotate_split_namespace.png>)

![apply the split setup](<../pictures/tier3/linkerd/control plane/advanced traffic splitting/random split/apply_the_split_setup.png>)

![verification](<../pictures/tier3/linkerd/control plane/advanced traffic splitting/random split/verification.png>)

![switch the weight to 50/50](<../pictures/tier3/linkerd/control plane/advanced traffic splitting/random split/switch_the_weight_to_be_50_50.png>)

![apply the changes](<../pictures/tier3/linkerd/control plane/advanced traffic splitting/random split/apply_changes.png>)

![a perfect 50/50 (this can vary run to run)](<../pictures/tier3/linkerd/control plane/advanced traffic splitting/random split/we_get_a_perfect_50_50(this_can_varie).png>)

### 3.12 Phase 7: the adoption, and a canary triggered by Git

Three Helm releases still owned the mesh add-ons, while ArgoCD sat on identical
manifests it had never been allowed to manage. Uninstall order: load tester →
flagger → SMI (SMI last — removing it first deletes the `TrafficSplit` CRDs
Flagger needs):

```bash
helm uninstall flagger-loadtester -n demo
helm uninstall flagger -n flagger-system
helm uninstall linkerd-smi -n linkerd-smi
kubectl apply -f argocd/root.yaml
```

After that, the whole set came up green — ArgoCD is now the thing that
installs and owns the mesh add-ons:

| Application | Sync | Health | Chart |
|---|---|---|---|
| `linkerd-smi` | Synced | Healthy | 1.0.4 |
| `flagger` | Synced | Healthy | 1.45.0 |
| `flagger-loadtester` | Synced | Healthy | 0.39.0 |
| `podinfo` | Synced | Healthy | (directory) |

![ArgoCD handled the Application updates](<../pictures/tier3/linkerd/control plane/gitops integration/verify_argocd_handeled_the_updates.png>)

![the pods inside ArgoCD](<../pictures/tier3/linkerd/control plane/gitops integration/verify_the_pods_inside_argocd.png>)

The canary came for free. The demo had been left on the broken `does-not-exist`
tag (3.9); ArgoCD's `selfHeal` reverted the image to the committed `6.0.0`,
Flagger saw the changed pod template as a release, ran the full 10 → 50
analysis and promoted:

```
Advance podinfo.demo canary weight 40
Advance podinfo.demo canary weight 50
Copying podinfo-primary.demo template spec to podinfo-primary.demo
Routing all traffic to primary
Promotion completed! Scaling down podinfo.demo
```

End state: `podinfo-primary` at 2/2 (meshed), the original Deployment scaled to
zero again, everything owned by the App of Apps. Worth noting: this release was
a 6.0.1 → 6.0.0 **downgrade** — Flagger does not care about semver, any change
to the pod template is a release. That is the GitOps story from section 7,
triggered without a single `kubectl set image`.

One adoption wrinkle worth keeping: after the first ArgoCD sync, `helm list -A`
still showed `flagger` at revision 1 with its original timestamp — ArgoCD had
applied the rendered chart without adopting the Helm release record. The
resources matched, so the app was Healthy despite the stale release entry.
Uninstalling the release let `selfHeal` reinstall it right away; `helm list -A`
afterwards shows only the infra charts (`gateway-api-crd`, `traefik`), i.e.
nothing the mesh depends on is outside ArgoCD anymore. Chart versions got
pinned to what the first sync resolved (`1.45.0` / `1.0.4` / `0.39.0`).

### 3.13 Phase 8.3: header-based A/B routing

The second half of the bonus routes on a request attribute instead of weights.
`Demos/split/httproute-ab.yaml` sends `x-version: v2` callers to `echo-v2` and
everything else to `echo-v1`:

```bash
# the A/B route is a replacement for the weighted one, not an addition
kubectl delete httproute echo-split -n split
kubectl apply -f Demos/split/httproute-ab.yaml
```

That replacement rule is not cosmetic: both routes attach to the same parent
Service and both match every request. When two equally specific routes compete,
Gateway API falls back to attachment order, so one would silently shadow the
other. Only one may exist at a time.

Verification from the meshed loadgen in `development`:

```bash
kubectl -n development exec loadgen -- sh -c \
  'for i in $(seq 10); do curl -s -H "x-version: v2" http://echo.split/api/info; echo; done' \
  | grep -o '"message": *"v[12]"' | sort | uniq -c
# 10 "v2" — deterministic, every request with the header hits v2
# (and 10 "v1" without the header)
```

Contrast with 3.11: the weighted split is probabilistic (25/25 at best), header
routing is deterministic (10/0). Same client-side caveat as before — Traefik,
unmeshed, would not see either route.

![create the namespace for the deterministic split](<../pictures/tier3/linkerd/control plane/advanced traffic splitting/deterministic split/create_the_name_space.png>)

![traffic splitting based on the header, verified](<../pictures/tier3/linkerd/control plane/advanced traffic splitting/deterministic split/verify_traffix_splitting_based_on_header.png>)

As with the rest of the tier, the manifests and the `argocd/split.yaml`
Application were sitting in the working tree first — until they land on
GitHub, `homelab-root` (which reads `argocd/` from Git) cannot create the
Application, and the cluster runs the hand-applied state.

### 3.14 The Vault incident that came with the upgrade (2026-12-08)

Unrelated to the mesh but logged for completeness, because it ate a chunk of
the session and taught a real diagnostic lesson. The host rebooted at 13:18
CET; Vault came back sealed, and ESO in the cluster began failing — which shows
up in ArgoCD as `test-app-dev`/`test-app-prod` **Degraded while every pod is
Running**.

The interesting part: the SecretStore status said `InvalidProviderConfig` with
the message `unable to create client`, which reads like a TLS problem — and the
host *did* just get TLS (certs re-issued 2026-12-07, the guide still describes
the HTTP-only setup). It was a dead end. The operator log told the truth:

```
URL: PUT https://192.168.1.124:8200/v1/auth/kubernetes/login
Code: 503. Errors:

* Vault is sealed
```

The TLS handshake had succeeded all along — ESO wraps *any* client-setup
failure, a sealed 503 included, as `InvalidProviderConfig`. Unsealing fixed
both namespaces within one refresh interval (1m), no ArgoCD sync needed.

Getting the unseal through also caught two smaller ones worth remembering:

- the Vault cert is valid for `192.168.1.124`, not `127.0.0.1`, and its CA is
  not in the system store, so the CLI needs
  `VAULT_ADDR=https://192.168.1.124:8200` plus a trusted CA (`VAULT_CACERT`, or
  install the CA into `/usr/local/share/ca-certificates` +
  `update-ca-certificates`);
- a TLS-enabled Vault answers an HTTP probe with
  `Client sent an HTTP request to an HTTPS server` — probe with `https://` (and
  `-k` for one-offs).

---

## 4. Problems hit and what fixed them

| Problem | Cause | Fix |
|---|---|---|
| Sidecar annotation had no effect | Injection happens at pod creation only | `kubectl rollout restart deployment/api deployment/web` |
| `dev.test-app.local` stopped responding after enforcing mTLS | Traefik is not meshed, so `all-authenticated` rejected it | Remove the `default-inbound-policy` annotation (or mesh the ingress) |
| Flagger could not find `TrafficSplit` | The Linkerd provider needs the SMI adaptor | Install `linkerd-smi` before Flagger |
| Canary stuck at `Initializing` | No metrics: nothing was loading the canary, or Prometheus unreachable | Check the load-test webhook, the load tester's mesh status, and `http://prometheus.linkerd-viz:9090` |
| `request-success-rate` has no data | The load tester pod was not meshed | Annotate `demo`; the webhook pod must be 2/2 |
| ArgoCD would refuse the new Applications | `root.yaml` only included `test-app-*.yaml` | Widen to `include: "*.yaml"`, `exclude: "{test-app,root}.yaml"` |
| `kubectl apply -f Demos/split/` created only one object | No `---` separators: one document, duplicate keys, last one wins | Add `---` between documents (and the missing `echo-v2` Deployment) |
| Split came out 53.5/46.5 instead of 50/50 | Typo `weight: 58` — weights are relative (58:50 = 53.7%) | `50` / `50` |
| `deployments.apps "loadgen" not found` | `loadgen` is a bare Pod, not a Deployment | `kubectl exec loadgen -- ...` |
| `echo.split` returned an empty body and `grep` matched nothing | Only the parent Service existed, so the route had no backends | Apply the fixed `echo.yaml` first, then re-run |
| ArgoCD showed `test-app-dev`/`-prod` as `Degraded` while every pod was `Running` | Vault was sealed, so the `SecretStore` and `ExternalSecret` were unhealthy — ArgoCD scores those as degraded | Unseal Vault on the host (3-of-5 Shamir); health recovers without a sync |
| SecretStore `InvalidProviderConfig: unable to create client` looked like a TLS failure right after the Vault TLS move | ESO masks *any* client-creation failure, including Vault's 503 "sealed" at login, as this condition | Read the operator logs (`kubectl -n external-secrets logs deploy/external-secrets`); the real error was "Vault is sealed" |
| `curl http://…:8200/sys/health`: "Client sent an HTTP request to an HTTPS server" | Vault runs TLS (certs re-issued 2026-12-07); the guide still describes the HTTP-only lab | Probe with `https://` (`-k` for one-offs, or trust the CA properly) |
| `vault operator unseal`: cert valid for `192.168.1.124`, not `127.0.0.1`, then "signed by unknown authority" | Cert SAN only covers the host IP; the vault-local CA is not in the host's trust store; env unset | `export VAULT_ADDR=https://192.168.1.124:8200` + `VAULT_CACERT` (or install the CA system-wide); `VAULT_SKIP_VERIFY` only for one-offs |
| After ArgoCD's first sync, `helm list -A` still listed `flagger` at revision 1 | ArgoCD applies the rendered manifests but does not adopt the Helm release record | Uninstall the release; selfHeal re-installs it under ArgoCD; then pin chart versions |
| The new `split` Application never appeared after applying `argocd/root.yaml` | The root Application reads `argocd/` from GitHub master — uncommitted files are invisible to it | Commit them first; committing is the deploy step |

---

## 5. Operating notes

- **Vault re-seals after every reboot**, and the first symptom is ArgoCD showing
  `Degraded` for apps whose pods are fine (`Caused by external-secrets.io/SecretStore`).
  Unseal first, then believe the health status.
- `vm-control` measured 2772 MiB (70%) right after the control plane and viz were
  installed (measured later at 2428 MiB / 62%). That is the ceiling; another
  control plane or demo will push it over.
- The `demo` namespace is **not** left in the failed state: §3.12 ends with
  `podinfo-primary` promoted at 6.0.0 and the original Deployment scaled to zero.
  To replay the failure demo, change the image tag in `Demos/podinfo/deployment.yaml`
  and commit (a `kubectl set image` would be reverted by ArgoCD `selfHeal`).
- Never create `podinfo`, `podinfo-primary` or `podinfo-canary` Services by hand.
- `kubectl -n demo get canary podinfo -w` and `kubectl -n demo describe canary podinfo`
  (Events) are the two windows into a rollout.
- `linkerd viz dashboard` port-forwards to `127.0.0.1:50750`; the load tester and
  the dashboard are the things to check first when a canary misbehaves.
- Traffic from the browser (`dev.test-app.local` through Traefik) is not in the
  mesh. Use the in-cluster load generator for anything that must show up in the
  metrics.
- Chart versions in `argocd/{flagger,linkerd-smi,flagger-loadtester}.yaml` are
  pinned (`1.45.0` / `1.0.4` / `0.39.0`) to what the first ArgoCD sync resolved.
- After a host reboot: Vault returns sealed, and the first symptom is ArgoCD
  Degraded apps wrapped in ESO's `InvalidProviderConfig`. Unseal with
  `VAULT_ADDR=https://192.168.1.124:8200` and the CA trusted — then expect
  recovery within ESO's 1-minute refresh interval, no ArgoCD action.
- A sealed Vault answers health checks on :8200 over **HTTPS**; over plain HTTP
  you get "Client sent an HTTP request to an HTTPS server". Quick check:
  `curl -sk https://192.168.1.124:8200/v1/sys/health | grep sealed`.

---

## 6. Production gaps (what to say in an interview)

- **Flagger's Linkerd provider still uses SMI `TrafficSplit`**, and SMI is
  archived. The Gateway API `HTTPRoute` from Phase 8 is the forward path, but
  Flagger does not drive it yet.
- **Linkerd edge, not stable**, on both CLI and control plane. Fine for a lab;
  production tracks stable and pins.
- **The mesh control plane lives on the single control-plane node**, with no HA.
  `vm-control` already measured 70% (later 62%) of its memory.
- **No trust-anchor rotation** and no cert-manager wiring; Linkerd's own issuer
  certs are in cluster Secrets and rotate, the trust anchor does not.
- **mTLS enforcement is not on**: `development` injects but would accept
  plaintext from an unmeshed client. Enforcing it needs the ingress meshed too.
- **The ingress path is outside the mesh**, so external traffic gets no mTLS,
  retries or per-route metrics.
- **No alerting on canary failures.** A rollback is visible only to whoever is
  watching `kubectl get canary`.
- **Phase 7 adoption is complete** (§3.12): the three Helm releases were
  uninstalled, `argocd/root.yaml` was applied, and ArgoCD owns `linkerd-smi`,
  `flagger` and `flagger-loadtester`.
- Vault still needs manual unseal, which now also shows up as ArgoCD `Degraded`.

---

## 7. Open items

- [x] `split` Application first sync: created by `homelab-root` after the push and Synced/Healthy, adopting the hand-applied Deployments, Services and HTTPRoute
- [x] Session screenshots linked into `Docs/pictures/tier3/` and referenced from the sections above
- [ ] Delete or fix the stale `argocd/test-app.yaml` (carried over from the Tier 1 log)
- [ ] Decide whether to mesh Traefik (`linkerd.io/inject: ingress`), which would let mTLS enforcement stay on
- [ ] Doc mismatch with Tier 2: the guide still documents Vault as HTTP-only (`tls_disable = true`, `http://` server URLs), but the live Vault and both SecretStores run TLS with the `vault.homelab.local` CA. Update the guide or keep it as "the lab outgrew the spec".
- [ ] Vault op-hygiene on the host: install the TLS cert's CA into the system trust store so the CLI unseals without `VAULT_SKIP_VERIFY`, and make `VAULT_ADDR=https://192.168.1.124:8200` persistent (profile script) — the 127.0.0.1 default can never work again with this cert.
- [x] README: Tier 3 is marked done and this log is linked
