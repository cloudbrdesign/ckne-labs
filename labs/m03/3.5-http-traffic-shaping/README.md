# Lab 3.5: HTTP traffic shaping: canary weights, header matches, redirects and rewrites

Lab for the classroom lesson **3.5 HTTP traffic shaping**: one Gateway API HTTPRoute grows step by step (a weighted canary, a header match for testers, a path rewrite with an added header), and a second route redirects an old hostname to HTTPS. It creates a fresh 3-node kind cluster named `ckne` (Cilium as the network plugin, replacing kube-proxy), runs the steps below, and then checks the result the way an exam task is graded.

## Run it

```bash
cd labs/m03/3.5-http-traffic-shaping
bash lab.sh run       # fresh cluster, every step, then the check
bash lab.sh steps     # list the steps
bash lab.sh step 3    # run one step and look
bash lab.sh check     # grade your cluster
bash lab.sh down      # delete the cluster
```

## Steps

1. A Gateway, and two versions of one app behind it
2. Weighted canary: 90% of requests to v1, 10% to the new v2
3. v2 looks healthy: shift the weights to 50/50
4. Header match: testers who send x-canary: always get v2, every time
5. Redirect: the old hostname sends clients to https://shop.ckne.test with a 301
6. Rewrite: /store/... reaches the app as /..., with a header added on the way

## What the check looks for

- Gateway web is Programmed
- HTTPRoutes shop and old are Accepted
- requests without a header reach both echo-v1 and echo-v2
- x-canary: always reaches echo-v2 every time (10 of 10)
- old.ckne.test answers 301 to https://shop.ckne.test/cart?id=7
- /store/hostname reaches echo-v1 with the header X-Route: store

<!-- files:start -->
## Files

Every manifest and config this lab applies, as a file you can open, copy or paste (`lab.sh` applies these same files). A `${NAME}` is a value only known at run time, such as an IP address; `lab.sh` fills it in and prints the result, so copy from its output, or replace it by hand.

| Step | File | Filled in at run time |
|---|---|---|
| Setup | [`manifests/01-lab-pool.yaml`](manifests/01-lab-pool.yaml) | `${PRE}` |
| 1. A Gateway, and two versions of one app behind it | [`manifests/02-gateway.yaml`](manifests/02-gateway.yaml) |  |
| 2. Weighted canary: 90% of requests to v1, 10% to the new v2 | [`manifests/03-shop.yaml`](manifests/03-shop.yaml) |  |
| 3. v2 looks healthy: shift the weights to 50/50 | [`manifests/04-shop.yaml`](manifests/04-shop.yaml) |  |
| 4. Header match: testers who send x-canary: always get v2, every time | [`manifests/05-shop.yaml`](manifests/05-shop.yaml) |  |
| 5. Redirect: the old hostname sends clients to https://shop.ckne.test with a 301 | [`manifests/06-old-redirect.yaml`](manifests/06-old-redirect.yaml) |  |
| 6. Rewrite: /store/... reaches the app as /..., with a header added on the way | [`manifests/07-shop.yaml`](manifests/07-shop.yaml) |  |
<!-- files:end -->

## Tested

11 December 2026, versions from `lib/versions.env`: all checks passed on Ubuntu 24.04 (job 166). Not run on a Mac for this release.

## Walkthrough: copy, paste, compare

The fourth way to do this lab: run each command yourself, compare with our output, and read what to look for. Outputs are from our real run (job 166, Ubuntu 24.04, 11 Dec 2026); names, IPs and ages will differ on your machine, and so will the exact counts of a weighted split. Run the commands from this lab's folder (`labs/m03/3.5-http-traffic-shaping`).

### 0. Create the cluster

A fresh 3-node kind cluster called `ckne` (one control plane, two workers). It has no kube-proxy and no default network plugin; Cilium is installed as the network plugin and replaces kube-proxy.

```bash
kind delete cluster --name ckne 2>/dev/null
cat <<'EOF' | kind create cluster --name ckne --config -
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
networking: {disableDefaultCNI: true, kubeProxyMode: none}
nodes: [{role: control-plane}, {role: worker}, {role: worker}]
EOF
kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/standard-install.yaml
helm repo add cilium https://helm.cilium.io && helm repo update cilium
helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system \
  --set kubeProxyReplacement=true --set k8sServiceHost=ckne-control-plane --set k8sServicePort=6443 \
  --set cni.exclusive=false --set socketLB.hostNamespaceOnly=true --set hubble.relay.enabled=true \
  --set gatewayAPI.enabled=true --wait --timeout 8m
kubectl wait --for=condition=Ready nodes --all --timeout=5m
kubectl -n kube-system rollout status deploy/coredns --timeout=5m
kubectl get nodes -o wide
```

`bash lab.sh up` does exactly this. Versions are pinned in [lib/versions.env](../../../lib/versions.env). (`cni.exclusive=false` leaves room for Multus in lab 1.6.)

### Set up the lab

Two versions of one app (echo-v1 and echo-v2: Kubernetes' test web server, whose `/hostname` answers with the pod name), a curl client, and a small pool of LoadBalancer addresses from kind's Docker network for the Gateway ([`manifests/01-lab-pool.yaml`](manifests/01-lab-pool.yaml); lab 3.1 explains LB IPAM). Then a shell function, `hits`, that sends N requests to `shop.ckne.test` through the Gateway and counts the answers by version.

```bash
for v in v1 v2; do
  kubectl create deployment echo-$v --image=registry.k8s.io/e2e-test-images/agnhost:2.52 -- /agnhost netexec --http-port=8080
  kubectl expose deployment echo-$v --port=80 --target-port=8080
done
PRE=$(docker network inspect kind -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' | tr ' ' '\n' | grep -m1 '\.' | cut -d. -f1-2)
sed "s/\${PRE}/$PRE/" manifests/01-lab-pool.yaml | kubectl apply -f -
kubectl run client --image=curlimages/curl:8.11.1 -- sleep 36000
kubectl rollout status deploy/echo-v1 --timeout=120s; kubectl rollout status deploy/echo-v2 --timeout=120s
kubectl wait --for=condition=Ready pod/client --timeout=120s
hits(){ n=$1; shift; gw=$(kubectl get gateway web -o jsonpath='{.status.addresses[0].value}')
  for i in $(seq 1 $n); do kubectl exec client -- curl -s -m 3 -H 'Host: shop.ckne.test' "$@" http://$gw/hostname; echo; done |
    grep . | sed 's/-[a-z0-9]*-[a-z0-9]*$//' | sort | uniq -c; }
```

(The lab runs the loop inside the client pod, which is much faster than one `kubectl exec` per request. The counts mean the same.)

### 1. A Gateway, and two versions of one app behind it

[`manifests/02-gateway.yaml`](manifests/02-gateway.yaml): a Gateway named web, class `cilium`, with one HTTP listener on port 80.

```bash
kubectl apply -f manifests/02-gateway.yaml
kubectl wait --for=condition=Programmed gateway/web --timeout=180s
kubectl get gateway web
kubectl get pods -l 'app in (echo-v1,echo-v2)' -o wide
```

Our output:

```text
$ kubectl apply -f manifests/02-gateway.yaml
    apiVersion: gateway.networking.k8s.io/v1
    kind: Gateway
    metadata: {name: web}
    spec:
      gatewayClassName: cilium
      listeners: [{name: http, protocol: HTTP, port: 80, allowedRoutes: {namespaces: {from: Same}}}]
$ kubectl wait --for=condition=Programmed gateway/web --timeout=180s
gateway.gateway.networking.k8s.io/web condition met
$ kubectl get gateway web
NAME   CLASS    ADDRESS          PROGRAMMED   AGE
web    cilium   172.18.255.200   True         1s
$ kubectl get pods -l app in (echo-v1,echo-v2) -o wide
NAME                       READY   STATUS    RESTARTS   AGE   IP           NODE          NOMINATED NODE   READINESS GATES
echo-v1-5d64668b66-5lzbf   1/1     Running   0          6s    10.0.2.13    ckne-worker   <none>           <none>
echo-v2-74988d969c-xhgqr   1/1     Running   0          6s    10.0.2.159   ckne-worker   <none>           <none>
```

**What to look for:** `PROGRAMMED True` and an address from the lab pool (`.255.200`). Every request in this lab goes to that address, with the hostname in the `Host` header.

### 2. Weighted canary: 90% of requests to v1, 10% to the new v2

[`manifests/03-shop.yaml`](manifests/03-shop.yaml): an HTTPRoute named shop for `shop.ckne.test`, with one rule and two backends weighted 90 and 10.

```bash
kubectl apply -f manifests/03-shop.yaml
hits 100
```

Our output:

```text
$ kubectl apply -f manifests/03-shop.yaml
    apiVersion: gateway.networking.k8s.io/v1
    kind: HTTPRoute
    metadata: {name: shop}
    spec:
      parentRefs: [{name: web}]
      hostnames: [shop.ckne.test]
      rules:
      - backendRefs: [{name: echo-v1, port: 80, weight: 90}, {name: echo-v2, port: 80, weight: 10}]
$ kubectl exec client -- curl -s -H "Host: shop.ckne.test" http://172.18.255.200/hostname   # x100
     89 echo-v1
     11 echo-v2
Weights are relative: 90 and 10 out of 100. Each request picks a backend at random by weight, so the counts are close to 90/10, not exact.
```

**What to look for:** about 90 answers from echo-v1 and 10 from echo-v2. Each request picks a backend at random by weight, so the counts are close to 90/10, not exact.

### 3. v2 looks healthy: shift the weights to 50/50

[`manifests/04-shop.yaml`](manifests/04-shop.yaml): the same route, with the weights changed to 50 and 50.

```bash
kubectl apply -f manifests/04-shop.yaml
sleep 4; hits 100
```

Our output:

```text
$ kubectl apply -f manifests/04-shop.yaml
    apiVersion: gateway.networking.k8s.io/v1
    kind: HTTPRoute
    metadata: {name: shop}
    spec:
      parentRefs: [{name: web}]
      hostnames: [shop.ckne.test]
      rules:
      - backendRefs: [{name: echo-v1, port: 80, weight: 50}, {name: echo-v2, port: 80, weight: 50}]
$ kubectl exec client -- curl -s -H "Host: shop.ckne.test" http://172.18.255.200/hostname   # x100
     44 echo-v1
     56 echo-v2
A rollout is a series of edits to one number. Weight 0 sends nothing to a backend but keeps it in the route, ready to roll back.
```

**What to look for:** roughly half and half. A rollout is a series of edits to one number. Weight 0 sends nothing to a backend but keeps it in the route, ready for a rollback.

### 4. Header match: testers who send x-canary: always get v2, every time

[`manifests/05-shop.yaml`](manifests/05-shop.yaml) adds a rule before the weighted one: requests with the header `x-canary: always` go to echo-v2 only.

```bash
kubectl apply -f manifests/05-shop.yaml
hits 20 -H 'x-canary: always'
hits 20
```

Our output:

```text
$ kubectl apply -f manifests/05-shop.yaml
    apiVersion: gateway.networking.k8s.io/v1
    kind: HTTPRoute
    metadata: {name: shop}
    spec:
      parentRefs: [{name: web}]
      hostnames: [shop.ckne.test]
      rules:
      - matches: [{headers: [{name: x-canary, value: always}]}]
        backendRefs: [{name: echo-v2, port: 80}]
      - backendRefs: [{name: echo-v1, port: 80, weight: 50}, {name: echo-v2, port: 80, weight: 50}]
$ kubectl exec client -- curl -s -H "Host: shop.ckne.test" -H "x-canary: always" http://172.18.255.200/hostname   # x20
     20 echo-v2
$ kubectl exec client -- curl -s -H "Host: shop.ckne.test" http://172.18.255.200/hostname   # x20, no header
     10 echo-v1
     10 echo-v2
A rule with a match is more specific than the catch-all rule, so it wins for requests that carry the header; everyone else still gets the 50/50 split.
```

**What to look for:** 20 of 20 from echo-v2 with the header, and still a split without it. A rule with a match is more specific than the catch-all rule, so it wins for the requests it matches.

### 5. Redirect: the old hostname sends clients to https://shop.ckne.test with a 301

[`manifests/06-old-redirect.yaml`](manifests/06-old-redirect.yaml): a second HTTPRoute, for `old.ckne.test`, whose only rule is a `RequestRedirect` filter (scheme https, hostname shop.ckne.test, status 301). It has no backend at all.

```bash
kubectl apply -f manifests/06-old-redirect.yaml
GW=$(kubectl get gateway web -o jsonpath='{.status.addresses[0].value}')
kubectl exec client -- curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' -H 'Host: old.ckne.test' "http://$GW/cart?id=7"
```

Our output:

```text
$ kubectl apply -f manifests/06-old-redirect.yaml
    apiVersion: gateway.networking.k8s.io/v1
    kind: HTTPRoute
    metadata: {name: old}
    spec:
      parentRefs: [{name: web}]
      hostnames: [old.ckne.test]
      rules:
      - filters: [{type: RequestRedirect, requestRedirect: {scheme: https, hostname: shop.ckne.test, statusCode: 301}}]
$ kubectl exec client -- curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' -H 'Host: old.ckne.test' http://172.18.255.200/cart?id=7
301 https://shop.ckne.test:443/cart?id=7
The Gateway answers by itself, without calling any backend: status 301 and a Location header. Path and query are kept; scheme and hostname are replaced.
Cilium's Envoy writes the port into the Location header (https://shop.ckne.test:443/...). Port 443 is the default for https, so browsers treat it as the same URL as https://shop.ckne.test/...; other gateways may leave the :443 out.
```

**What to look for:** `301` and a new URL with **https** and **shop.ckne.test**, and the same path and query (`/cart?id=7`). Cilium writes the `:443` into the URL; other gateways may leave it out, and both forms are the same URL.

### 6. Rewrite: /store/... reaches the app as /..., with a header added on the way

[`manifests/07-shop.yaml`](manifests/07-shop.yaml) adds a rule for the path prefix `/store`. A `URLRewrite` filter replaces `/store` with `/`, a `RequestHeaderModifier` filter sets `X-Route: store`, and the backend is echo-v1. The app's `/header?key=X-Route` answers with the value of that request header.

```bash
kubectl apply -f manifests/07-shop.yaml
kubectl exec client -- curl -s -H 'Host: shop.ckne.test' http://$GW/store/hostname; echo
kubectl exec client -- curl -s -H 'Host: shop.ckne.test' "http://$GW/store/header?key=X-Route"; echo
kubectl get httproute shop -o jsonpath='{range .status.parents[0].conditions[*]}{.type}={.status} {end}{"\n"}'
```

Our output:

```text
$ kubectl apply -f manifests/07-shop.yaml
    apiVersion: gateway.networking.k8s.io/v1
    kind: HTTPRoute
    metadata: {name: shop}
    spec:
      parentRefs: [{name: web}]
      hostnames: [shop.ckne.test]
      rules:
      - matches: [{headers: [{name: x-canary, value: always}]}]
        backendRefs: [{name: echo-v2, port: 80}]
      - matches: [{path: {type: PathPrefix, value: /store}}]
        filters:
        - {type: URLRewrite, urlRewrite: {path: {type: ReplacePrefixMatch, replacePrefixMatch: /}}}
        - {type: RequestHeaderModifier, requestHeaderModifier: {set: [{name: X-Route, value: store}]}}
        backendRefs: [{name: echo-v1, port: 80}]
      - backendRefs: [{name: echo-v1, port: 80, weight: 50}, {name: echo-v2, port: 80, weight: 50}]
$ kubectl exec client -- curl -s -H 'Host: shop.ckne.test' http://172.18.255.200/store/hostname; echo
echo-v1-5d64668b66-5lzbf
$ kubectl exec client -- curl -s -H 'Host: shop.ckne.test' 'http://172.18.255.200/store/header?key=X-Route'; echo
store
$ kubectl get httproute shop -o jsonpath='{range .status.parents[0].conditions[*]}{.type}={.status} {end}{"\n"}'
Accepted=True ResolvedRefs=True
The app only knows /hostname and /header: URLRewrite swapped the /store prefix for /, and RequestHeaderModifier set X-Route: store before the request left the Gateway.
```

**What to look for:** an echo-v1 pod name for `/store/hostname`, and `store` for the header. The app has no `/store` path: the Gateway rewrote the path and added the header before the request left it. `Accepted=True ResolvedRefs=True` means the route is valid and its backends exist.

### 7. Check your work

Grade the cluster the way an exam task is graded. The check sends requests through the Gateway the same way.

```bash
bash lab.sh check
```

Our output:

```text
PASS  Gateway web is Programmed
PASS  HTTPRoutes shop and old are Accepted
PASS  requests without a header reach both echo-v1 and echo-v2
PASS  x-canary: always reaches echo-v2 every time (10 of 10)
PASS  old.ckne.test answers 301 to https://shop.ckne.test/cart?id=7
PASS  /store/hostname reaches echo-v1 with the header X-Route: store
6 passed, 0 failed
```

When you're done: `kind delete cluster --name ckne`.
