# Tier 3 Project: Service Mesh with Linkerd + Progressive Delivery

> **Goal:** Add Linkerd to your k3s cluster for automatic mTLS and observability, then implement canary releases with automatic rollback using Flagger.
> **What it proves:** Advanced Kubernetes networking, zero-trust/mTLS, traffic management, release safety, SRE mindset.
> **Time estimate:** 4–6 weeks for a beginner (Linkerd + Flagger + GitOps each have their own learning curve).
> **Prerequisite:** Tier 1 cluster running. Tier 2 (Vault) is recommended but not required.

> **Version note:** Linkerd, Flagger and the Gateway API all change quickly. The commands below were checked against the official docs in December 2026. If a command fails, open the matching official page (links in section 8) and follow that version instead. Read the error before retrying.

---

## 1. Overview

### What you're building

A Linkerd service mesh on your multi-node k3s cluster, providing automatic mTLS between meshed pods, golden-signal observability (latency, success rate, RPS), and canary releases via Flagger that automatically promote or roll back based on real metrics from Linkerd's Prometheus.

### Architecture

```
                         ArgoCD (GitOps)
                              │ syncs manifests from Git
                              ▼
 k3s cluster (all nodes run Linkerd proxies as sidecars)
 ┌───────────────────────────────────────────────────────────┐
 │ linkerd ns:        control plane (identity, destination)  │
 │ linkerd-viz ns:    Prometheus + dashboard                 │
 │ flagger-system ns: Flagger controller                     │
 │ demo ns:                                                  │
 │    podinfo-primary (stable) ◄── mTLS, weighted traffic ──┐│
 │    podinfo-canary  (new)    ◄───────────────────────────┘│
 │    flagger-loadtester (generates test traffic)            │
 └───────────────────────────────────────────────────────────┘
        Prometheus metrics → Flagger decides promote / rollback
```

Kubernetes decides which node each pod lands on, so primary and canary pods can be on any worker. Don't try to pin v1 and v2 to specific nodes.

### Why Linkerd over Istio?

| Factor | Linkerd | Istio |
|---|---|---|
| Resource usage | Lower (small Rust proxy, lean control plane) | Higher in classic sidecar mode; the newer ambient mode narrows the gap |
| Complexity | Simple, opinionated | Feature-rich, more moving parts |
| mTLS | On by default for meshed pods | Configurable, more knobs |
| Homelab fit | Very good | Workable, but more to learn |
| Releases | Open-source project ships **edge releases only** (stable builds come from vendors such as Buoyant) | Regular stable releases |

Linkerd is a good fit for a homelab and demonstrates the same core concepts (mTLS, traffic management, observability) that interviewers ask about. Know the edge-release point: if asked "would you run this in production?", the honest answer includes how you'd handle versioning.

### Check your resources first

Your VMs have 4 GB RAM each. Linkerd's control plane, the viz extension (which includes Prometheus) and Flagger together can use on the order of 1 GB or more. Before you start and after each install, run:

```bash
kubectl top nodes
```

If a node is above ~80% memory, raise the VM's RAM before continuing. Otherwise you'll get confusing `Pending` pods and OOM kills.

---

## 2. Prerequisites

- [ ] Tier 1 k3s cluster running (3+ nodes recommended), ArgoCD working
- [ ] `kubectl`, `helm` on laptop
- [ ] Linkerd CLI installed (below)
- [ ] Basic understanding of Kubernetes Services, Deployments, and Ingress

### Install Linkerd CLI

```bash
# Linux/macOS: installs the latest edge release of the CLI
curl --proto '=https' --tlsv1.2 -sSfL https://run.linkerd.io/install-edge | sh
export PATH=$PATH:$HOME/.linkerd2/bin

# Verify (Server version stays "unavailable" until the control plane is installed)
linkerd version
```

(The old `run.linkerd.io/install` URL still works but is deprecated and just installs the edge release anyway.)

### Flagger CLI

There isn't one. Flagger is installed with Helm and driven with `kubectl` through its `Canary` custom resource.

---

## 3. Step-by-Step Build

### Phase 1: Pre-flight Checks

**1.1 Verify cluster meets requirements**

```bash
linkerd check --pre
```

This checks the Kubernetes version, RBAC and cluster configuration. Fix any failures before proceeding. On a fresh cluster you may see a warning or failure about missing Gateway API CRDs; Phase 2 installs them.

Common issues:
- k3s version too old → upgrade k3s
- Missing `kubectl` permissions → check kubeconfig
- Node resources too low → increase VM RAM

**1.2 Verify all nodes are Ready**

```bash
kubectl get nodes -o wide
# All nodes should show Ready
```

---

### Phase 2: Install Linkerd

**2.1 Install the Gateway API CRDs**

Current Linkerd uses the Kubernetes Gateway API for traffic routing and policy, so the CRDs must exist first. Use the version the Linkerd getting-started page asks for; at the time of writing:

```bash
kubectl apply -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.2.1/standard-install.yaml
```

**2.2 Install Linkerd CRDs, then the control plane**

```bash
linkerd install --crds | kubectl apply -f -
linkerd install | kubectl apply -f -
```

If the CRD step complains about conflicting Gateway API resources, your cluster already has them; re-run with `linkerd install --crds --set enableHttpRoutes=false | kubectl apply -f -`.

**2.3 Wait for control plane**

```bash
linkerd check
```

All checks should pass. This may take 1–2 minutes.

**2.4 Install Viz extension (observability dashboard + Prometheus)**

```bash
linkerd viz install | kubectl apply -f -
linkerd check
```

**2.5 Access the dashboard**

```bash
linkerd viz dashboard &
```

This opens the dashboard in your browser. If the command isn't available in your version, port-forward instead:

```bash
kubectl -n linkerd-viz port-forward svc/web 8084:8084
# then open http://localhost:8084
```

You'll see the mesh overview, but no traffic yet.

---

### Phase 3: Mesh the Sample App

**3.1 Enable sidecar injection for the default namespace**

```bash
kubectl annotate namespace default linkerd.io/inject=enabled
```

**3.2 Restart existing pods to inject sidecars**

```bash
kubectl rollout restart deployment sample-app
```

(Injection only happens when a pod is created, so existing pods stay unmeshed until restarted.)

**3.3 Verify injection**

```bash
kubectl get pods
# READY should show 2/2 (app container + linkerd-proxy)

kubectl get pod -l app=sample-app -o jsonpath='{.items[0].spec.containers[*].name}'
# sample-app linkerd-proxy
```

**3.4 Generate traffic to see the mesh in action**

The namespace is annotated, so pods created now are meshed automatically.

```bash
# Simple load generator
kubectl run loadgen --image=busybox --restart=Never -- \
  sh -c 'while true; do wget -qO- http://sample-app > /dev/null; sleep 1; done'

# Or use fortio
kubectl run fortio --image=fortio/fortio --restart=Never -- \
  load -qps 10 -t 60s http://sample-app
```

**3.5 View mesh metrics**

```bash
linkerd viz stat deploy
linkerd viz top deploy/sample-app
linkerd viz edges deploy
```

Open the dashboard and navigate to the `sample-app` deployment to see:
- Success rate (should be ~100%)
- RPS (requests per second)
- Latency (p50, p95, p99)

> **Note:** traffic from your browser through Traefik (`sample-app.local`) will not show up in these numbers yet, because Traefik itself isn't meshed. The `loadgen` pod is what generates meshed traffic. See Phase 4.3 for how to bring Traefik into the mesh.

---

### Phase 4: Verify mTLS

**4.1 Check mTLS status**

```bash
linkerd viz edges deploy
# The SECURED column should show a tick (√) for connections between meshed workloads
```

**4.2 Use tap to inspect live traffic**

```bash
linkerd viz tap deploy/sample-app
# Each request line includes tls=true when the connection is mTLS-secured
```

**4.3 Enforce mTLS with policy (optional but impressive)**

By default Linkerd *uses* mTLS between meshed pods but still *accepts* plaintext from unmeshed clients. To require mTLS for a whole namespace, set the default inbound policy:

```bash
kubectl annotate namespace default config.linkerd.io/default-inbound-policy=all-authenticated --overwrite
kubectl rollout restart deployment sample-app   # proxies read the policy at startup
```

Prove it works with one meshed client and one unmeshed client:

```bash
# Meshed client (inside default): should still succeed
kubectl exec deploy/sample-app -c sample-app -- wget -qO- --timeout=5 http://sample-app > /dev/null && echo "meshed: OK"

# Unmeshed client (separate namespace with no injection): should be rejected
kubectl create namespace unmeshed
kubectl -n unmeshed run curl --image=curlimages/curl --restart=Never -- sleep 3600
kubectl -n unmeshed wait --for=condition=Ready pod/curl
kubectl -n unmeshed exec curl -- curl -sv --max-time 5 http://sample-app.default
# Expect a 403 or a connection error, not the nginx page
```

> **Warning:** Traefik (your ingress) is not meshed, so `http://sample-app.local` will start failing too. To keep ingress working, mesh Traefik in "ingress mode":
> ```bash
> kubectl -n kube-system patch deployment traefik --type merge \
>   -p '{"spec":{"template":{"metadata":{"annotations":{"linkerd.io/inject":"ingress"}}}}}'
> ```
> This restarts Traefik and is a good stretch exercise. If you'd rather not, undo the policy with
> `kubectl annotate namespace default config.linkerd.io/default-inbound-policy-` and restart `sample-app`.

For finer-grained control (per-port, per-service-account), read Linkerd's "Restricting access to services" task, which uses `Server`, `MeshTLSAuthentication` and `AuthorizationPolicy` resources. Note that a bare `Server` resource on its own **denies** all traffic to that port until an authorization is attached. It does not enforce mTLS by itself.

---

### Phase 5: Canary Releases with Flagger

For the canary demo we use **podinfo** (a small demo app Flagger's own docs use) in a dedicated `demo` namespace. Reason: plain nginx always returns 200, so you can't make it fail on demand. Podinfo has a `/status/500` endpoint, which makes the failure demo in Phase 6 reliable.

**5.1 Install the SMI extension and Flagger**

Flagger's Linkerd integration shifts traffic with an SMI `TrafficSplit`, so Linkerd needs the `linkerd-smi` extension:

```bash
helm repo add l5d-smi https://linkerd.github.io/linkerd-smi
helm repo add flagger https://flagger.app
helm repo update

helm install linkerd-smi l5d-smi/linkerd-smi -n linkerd-smi --create-namespace

helm upgrade -i flagger flagger/flagger \
  --namespace flagger-system --create-namespace \
  --set meshProvider=linkerd \
  --set metricsServer=http://prometheus.linkerd-viz:9090 \
  --set linkerdAuthPolicy.create=true
```

`linkerdAuthPolicy.create=true` lets Flagger query Linkerd's Prometheus (required on Linkerd 2.12+).

```bash
kubectl -n flagger-system rollout status deployment/flagger
```

> **Why SMI if Linkerd has moved to Gateway API?** Linkerd itself now routes with Gateway API `HTTPRoute` (see Phase 8), but Flagger's Linkerd provider still uses `TrafficSplit`. The SMI project is archived, so this is a known gap. Mention it in your "production gaps"; check Flagger's Linkerd tutorial for updates before you start.

**5.2 Check Prometheus**

Flagger reads metrics from the Prometheus bundled with Linkerd Viz:

```bash
kubectl get pods -n linkerd-viz
# Should include prometheus-xxx, Running
```

**5.3 Create the demo namespace, app and load tester**

```bash
kubectl create namespace demo
kubectl annotate namespace demo linkerd.io/inject=enabled
```

```yaml
# podinfo-deployment.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: podinfo
  namespace: demo
spec:
  replicas: 2
  minReadySeconds: 5
  progressDeadlineSeconds: 120
  selector:
    matchLabels:
      app: podinfo
  template:
    metadata:
      labels:
        app: podinfo
    spec:
      containers:
        - name: podinfod
          image: ghcr.io/stefanprodan/podinfo:6.0.0
          ports:
            - name: http
              containerPort: 9898
          readinessProbe:
            httpGet:
              path: /readyz
              port: 9898
            initialDelaySeconds: 5
          livenessProbe:
            httpGet:
              path: /healthz
              port: 9898
            initialDelaySeconds: 5
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 200m
              memory: 128Mi
```

```bash
kubectl apply -f podinfo-deployment.yaml

# Load tester (its pods get meshed because the namespace is annotated)
helm upgrade -i flagger-loadtester flagger/loadtester --namespace demo
```

**Do not create a Service for podinfo.** Flagger creates and owns the Services `podinfo`, `podinfo-primary` and `podinfo-canary` itself. Pre-creating one causes conflicts.

**5.4 Create the Canary resource**

You do **not** create a second "v2" Deployment. Flagger watches the one Deployment named in `targetRef`, clones it into `podinfo-primary` (the stable version that serves traffic), scales the original down, and spins up `podinfo-canary` pods from the original whenever you change its pod spec.

```yaml
# canary.yaml
apiVersion: flagger.app/v1beta1
kind: Canary
metadata:
  name: podinfo
  namespace: demo
spec:
  provider: linkerd
  targetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: podinfo
  progressDeadlineSeconds: 120
  service:
    port: 9898
  analysis:
    interval: 30s          # how often a step runs
    threshold: 5           # failed checks before rollback
    stepWeight: 10         # +10% traffic per step
    maxWeight: 50          # after reaching 50%, promote
    metrics:
      - name: request-success-rate
        thresholdRange:
          min: 99          # percent of non-5xx responses
        interval: 1m
      - name: request-duration
        thresholdRange:
          max: 500         # milliseconds
        interval: 1m
    webhooks:              # NOTE: webhooks live under spec.analysis
      - name: load-test
        type: rollout
        url: http://flagger-loadtester.demo/
        timeout: 5s
        metadata:
          cmd: "hey -z 2m -q 10 -c 2 http://podinfo-canary.demo:9898/"
```

```bash
kubectl apply -f canary.yaml
kubectl -n demo get canary podinfo -w
# Wait for STATUS: Initialized
kubectl -n demo get deploy,svc
# You should now see podinfo, podinfo-primary, and the three services
```

**5.5 Trigger a canary release**

Change the pod spec of the targeted Deployment, for example by bumping the image:

```bash
kubectl -n demo set image deployment/podinfo podinfod=ghcr.io/stefanprodan/podinfo:6.0.1
```

(Once this runs under ArgoCD you'll make this change in Git instead. See Phase 7.)

**5.6 Watch the canary progress**

```bash
kubectl -n demo get canary podinfo -w
```

You should see weight climb in 10% steps while status is `Progressing`, then `Promoting`, `Finalising`, and finally `Succeeded` with weight back at 0:

```
NAME      STATUS         WEIGHT   LASTTRANSITIONTIME
podinfo   Initialized    0        ...
podinfo   Progressing    10       ...
podinfo   Progressing    20       ...
podinfo   Progressing    30       ...
podinfo   Progressing    40       ...
podinfo   Progressing    50       ...
podinfo   Promoting      0        ...
podinfo   Finalising     0        ...
podinfo   Succeeded      0        ...
```

More detail:

```bash
kubectl -n demo describe canary podinfo       # events: each step and metric check
kubectl -n demo get trafficsplit podinfo -o yaml   # the weights Flagger is setting
```

**5.7 View in the Linkerd dashboard**

Open the dashboard → namespace `demo`. Watch `podinfo-primary` and `podinfo-canary` and how request rates shift between them as the weight changes.

---

### Phase 6: Failure Demo (Automatic Rollback)

The goal is to show a canary whose **metrics** go bad, so Flagger halts and rolls back on its own.

**6.1 Trigger a new canary**

```bash
kubectl -n demo set image deployment/podinfo podinfod=ghcr.io/stefanprodan/podinfo:6.0.2
kubectl -n demo get canary podinfo -w
```

**6.2 Inject errors into the canary**

As soon as the canary reaches weight 10 or higher, open a second terminal. Generate HTTP 500s against the canary service from inside the load tester pod:

```bash
kubectl -n demo exec -it deploy/flagger-loadtester -- sh
# inside the pod:
while true; do curl -s -o /dev/null http://podinfo-canary.demo:9898/status/500; sleep 0.2; done
```

Leave it running. The canary's success rate drops below 99%, Flagger counts failed checks, and after 5 failures:

```
podinfo   Progressing   10
podinfo   Progressing   10   (failed checks incrementing; see describe canary)
...
podinfo   Failed        0    (rolled back)
```

Stop the loop with Ctrl-C when the status turns `Failed`.

**6.3 Verify rollback**

```bash
kubectl -n demo describe canary podinfo
# Events show: "Halt podinfo.demo advancement request-success-rate ... < 99"
# then "Rolling back podinfo.demo failed checks threshold reached 5"

kubectl -n demo get pods
# Only podinfo-primary pods (still running 6.0.1) serve traffic; canary pods scaled to 0
kubectl -n demo get canary podinfo
# Status: Failed, 100% of traffic back on primary
```

**6.4 A second failure type (worth documenting too)**

Push an image tag that doesn't exist:

```bash
kubectl -n demo set image deployment/podinfo podinfod=ghcr.io/stefanprodan/podinfo:does-not-exist
```

The canary pods hit `ImagePullBackOff` and never become ready. Flagger doesn't roll back on a metrics spike here; it gives up when `progressDeadlineSeconds` expires. That's a legitimate rollback, just a different one: **deadline-based**, not **metric-based**. Being able to explain the difference is a good interview moment.

**6.5 Document the rollback**

Take screenshots of:
1. Canary progressing (traffic split in the dashboard)
2. Metrics showing the error-rate drop on `podinfo-canary`
3. `describe canary` events showing Flagger halting and rolling back
4. Final state: 100% traffic on the stable version

Record this as a 90-second terminal/screen capture too.

---

### Phase 7: GitOps Integration

Put all mesh config in your GitOps repo. Three things behave differently with Flagger **and** ArgoCD together, so plan for them:

1. **Trigger releases by committing to Git.** `kubectl set image` on an ArgoCD-managed Deployment is reverted by `selfHeal`. In the GitOps version of the demo you edit the image tag in `deployment.yaml`, push, and ArgoCD syncs it; Flagger then sees the changed pod spec and starts the canary.
2. **Let Flagger own the Services.** Don't commit `service.yaml` for canary-managed apps.
3. **Tell ArgoCD to ignore replicas.** Flagger scales the original Deployment to 0 after creating `podinfo-primary`. Without this, ArgoCD sees drift and scales it back, and the two fight each other:

```yaml
# in argocd/podinfo.yaml (Application spec)
spec:
  ignoreDifferences:
    - group: apps
      kind: Deployment
      name: podinfo
      jsonPointers:
        - /spec/replicas
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - RespectIgnoreDifferences=true
      - CreateNamespace=true
```

Install order matters: the `Canary` CRD only exists after Flagger is installed. Manage Flagger and linkerd-smi as their own ArgoCD Applications (Helm charts) and sync them before the Application that contains `canary.yaml`, or use ArgoCD sync waves.

Suggested layout:

```
homelab-gitops/
├── apps/
│   ├── sample-app/
│   │   ├── deployment.yaml
│   │   ├── service.yaml
│   │   ├── ingress.yaml
│   │   └── external-secret.yaml
│   └── podinfo/                  # canary demo app
│       ├── namespace.yaml        # includes linkerd.io/inject: enabled
│       ├── deployment.yaml
│       ├── canary.yaml
│       └── (no service.yaml: Flagger owns it)
├── infra/
│   ├── vault/ ...
│   └── linkerd/
│       ├── namespace-policy.yaml # default-inbound-policy annotations
│       └── loadtester.yaml       # or a Helm Application for flagger/loadtester
└── argocd/
    ├── sample-app.yaml
    ├── podinfo.yaml
    ├── flagger.yaml              # Helm Application (flagger chart)
    ├── linkerd-smi.yaml          # Helm Application
    └── vault-infra.yaml
```

> **Secrets warning:** Linkerd's trust anchor and issuer **private keys** must never be committed to Git. The simplest honest approach is to keep the Linkerd install itself out of ArgoCD (installed with the CLI or Helm from your laptop) and document that as a production gap. If you've done Tier 2, you can store the certs in Vault and sync them with ESO.

---

### Phase 8: Advanced: Traffic Splitting & A/B Testing (Bonus)

Flagger drives `TrafficSplit` today, but Linkerd's own recommended routing API is the Gateway API `HTTPRoute`. This bonus shows manual weighted routing with it. Use **separate demo services** (not the Flagger-managed ones, since Flagger would overwrite your routes).

**8.1 Set up two versions behind one parent Service**

Create namespace `split` (annotated `linkerd.io/inject=enabled`) with two Deployments and Services, `echo-v1` and `echo-v2` (any two different apps or image tags that identify themselves, for example podinfo with different `PODINFO_UI_MESSAGE` env values), plus a parent Service `echo` on port 80 that routes traffic to nobody by itself (its selector can match no pods).

**8.2 Weighted split with HTTPRoute**

```yaml
# http-route-split.yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: echo-split
  namespace: split
spec:
  parentRefs:
    - name: echo
      kind: Service
      group: core
      port: 80
  rules:
    - backendRefs:
        - name: echo-v1
          port: 80
          weight: 90
        - name: echo-v2
          port: 80
          weight: 10
```

Send traffic from a meshed client pod to `http://echo.split` and watch the 90/10 split in `linkerd viz stat` or the dashboard. Change the weights and re-apply to see it shift.

**8.3 Header-based routing (A/B)**

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: echo-ab
  namespace: split
spec:
  parentRefs:
    - name: echo
      kind: Service
      group: core
      port: 80
  rules:
    - matches:
        - headers:
            - name: x-version
              value: v2
      backendRefs:
        - name: echo-v2
          port: 80
    - backendRefs:
        - name: echo-v1
          port: 80
```

Remember: `parentRefs` must name `kind: Service` and `group: core`. Without them the route defaults to a `Gateway` parent and does nothing. Routing like this is applied by the client-side proxy, so it only affects **meshed** callers.

---

## 4. Troubleshooting

| Problem | Solution |
|---|---|
| `linkerd check --pre` or `check` fails | Read the specific failure and follow its link; common causes are missing Gateway API CRDs, RBAC, or an old Kubernetes version |
| Pods `Pending` / OOMKilled after installing | VMs are out of RAM; check `kubectl top nodes` and raise memory |
| Sidecar not injected | Verify the namespace annotation; restart the pods (injection only happens at pod creation); check pod events |
| No tick in the SECURED column | Both source and destination pods must be meshed |
| Browser traffic via `sample-app.local` isn't in the metrics | Traefik isn't meshed; use the loadgen pod, or mesh Traefik with `linkerd.io/inject: ingress` |
| `sample-app.local` broke after enforcing mTLS | Unmeshed Traefik is now rejected; mesh Traefik (Phase 4.3) or remove the `default-inbound-policy` annotation |
| Flagger canary stuck at `Initializing` | `kubectl logs -n flagger-system deploy/flagger`; usually can't reach Prometheus or lacks RBAC |
| Canary never progresses / "no values found for metric" | The canary got no meshed traffic; confirm the load-test webhook runs and the loadtester pod is meshed (2/2 containers) |
| Rollback doesn't happen | Check `threshold` and `interval`; verify the injected errors actually hit `podinfo-canary` (not `podinfo`) |
| ArgoCD keeps scaling the original Deployment back up | Add the `ignoreDifferences` for `/spec/replicas` from Phase 7 |
| `kubectl set image` change disappears | ArgoCD `selfHeal` reverted it; change Git instead |
| HTTPRoute has no effect | Check `parentRefs` has `kind: Service` + `group: core` + `port`; confirm the client is meshed |
| Latency jumped after meshing | The proxy normally adds little; check for CPU limits on the proxy or an overloaded VM |

### Debug commands

```bash
# Linkerd control plane status
linkerd check

# Proxy metrics for a pod
linkerd diagnostics proxy-metrics -n demo po/<pod-name>

# Flagger events and logs
kubectl -n demo describe canary podinfo
kubectl logs -n flagger-system deploy/flagger

# The traffic weights Flagger is setting
kubectl -n demo get trafficsplit podinfo -o yaml

# Prometheus query (via port-forward)
kubectl port-forward -n linkerd-viz svc/prometheus 9090:9090
# Then query: sum(rate(request_total{namespace="demo",deployment="podinfo-primary",direction="inbound"}[1m]))
```

---

## 5. CV Deliverables Checklist

- [ ] Linkerd control plane + Viz installed and healthy
- [ ] At least one namespace meshed with sidecar injection
- [ ] mTLS verified (edges show tick in SECURED, tap shows `tls=true`)
- [ ] mTLS *enforced* in one namespace, with a failing unmeshed client as proof (optional)
- [ ] Golden metrics visible in Linkerd Viz dashboard
- [ ] Flagger Canary resource created and working
- [ ] Successful canary rollout (10% → 50% → promoted) documented with screenshots
- [ ] Metric-driven auto-rollback documented with screenshots (and the deadline-based one if you did 6.4)
- [ ] Manifests in GitOps repo, managed by ArgoCD (with the Flagger/ArgoCD caveats handled)
- [ ] README with architecture diagram and "production gaps"

---

## 6. "Production Gaps" (what to say in interviews)

- **Single cluster:** Everything runs on one k3s cluster. Production would span multiple clusters/regions.
- **No multi-tenancy:** All apps share one mesh. Production needs namespace isolation and tenant policies.
- **Hand-tuned canary thresholds:** 99% success and 500 ms are guesses. Production would derive them from SLOs and error budgets.
- **SMI dependency:** Flagger's Linkerd provider uses `TrafficSplit` (SMI is archived) while Linkerd itself has moved to Gateway API. You'd track Flagger's Gateway API support.
- **Open-source Linkerd ships edge releases only:** Production needs a versioning and upgrade strategy, or a vendor-supported distribution.
- **No egress control:** All outbound traffic is allowed. Production needs egress policies.
- **Observability is basic:** Linkerd Viz + Prometheus. Production would add distributed tracing (Jaeger/Tempo), log aggregation (Loki), and alerting (Alertmanager).
- **No disaster recovery:** No backup of mesh config or cluster state. Production needs Velero + etcd snapshots.
- **Resource overhead:** A proxy on every pod. At scale this adds up; you need capacity planning.
- **Certificate management:** Linkerd's generated identity certificates are valid for a limited time and must be rotated. Production should automate this (for example with cert-manager) and keep the trust anchor in a proper PKI.

---

## 7. The Interview Story (how to talk about all three tiers together)

This is the most valuable part of doing all three projects. In an interview, you can walk through one change end-to-end:

> "I commit a code change to Git. ArgoCD detects it and syncs the new manifests to my k3s cluster. The deployment pulls its database credentials from HashiCorp Vault via External Secrets Operator, so there are no secrets in Git. Linkerd meshes the new pods automatically with mTLS. Flagger starts a canary rollout, shifting traffic to the new version in steps while monitoring success rate and latency in Prometheus. If metrics degrade, Flagger halts and rolls back automatically. If they pass, it promotes the new version. I can show you the whole flow in a 90-second demo."

That single narrative touches GitOps, secrets management, service mesh, progressive delivery, observability, and automated rollback. It's more breadth than most candidates demonstrate, but only claim what you've actually built and can explain.

---

## 8. Resources

- Linkerd getting started: https://linkerd.io/2-edge/getting-started
- Linkerd releases and versions: https://linkerd.io/releases/
- Linkerd + Flagger progressive delivery: https://linkerd.io/docs/tasks/flagger/
- Flagger docs (Linkerd tutorial): https://docs.flagger.app/tutorials/linkerd-progressive-delivery
- Linkerd HTTPRoute: https://linkerd.io/2-edge/features/httproute
- Gateway API: https://gateway-api.sigs.k8s.io
- Linkerd SMI extension: https://github.com/linkerd/linkerd-smi
- k3s docs: https://docs.k3s.io
