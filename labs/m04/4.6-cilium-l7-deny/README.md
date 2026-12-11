# Lab 4.6: Cilium L7 and deny policies: HTTP rules and explicit deny

Lab for the classroom lesson **4.6 Cilium L7 and deny policies**: a CiliumNetworkPolicy that allows by identity and port, then by HTTP method, path and header (enforced by Cilium's Envoy), then an explicit ingressDeny that wins over every allow. It creates a fresh 3-node kind cluster named `ckne` (Cilium as the network plugin, replacing kube-proxy), runs the steps below, and then checks the result the way an exam task is graded.

## Run it

```bash
cd labs/m04/4.6-cilium-l7-deny
bash lab.sh run       # fresh cluster, every step, then the check
bash lab.sh steps     # list the steps
bash lab.sh step 3    # run one step and look
bash lab.sh check     # grade your cluster
bash lab.sh down      # delete the cluster
```

## Steps

1. No policy yet: every client may call api, any method, any path
2. L3/L4: allow only web and admin, on port 8080
3. L7: web may only GET /hostname and /echo; admin must send X-Team: platform
4. Explicit deny: quarantine one web pod; the deny wins over every allow

## What the check looks for

- attacker gets no answer from api (dropped at L3/L4)
- web-1: GET /hostname 200, GET /clientip 403, POST /echo 403
- admin: 403 without X-Team: platform, 200 with it
- web-2 (quarantine=true) is dropped despite the allow rule for app=web
- CiliumNetworkPolicy deny-quarantined has an ingressDeny rule

<!-- files:start -->
## Files

Every manifest and config this lab applies, as a file you can open, copy or paste (`lab.sh` applies these same files). A `${NAME}` is a value only known at run time, such as an IP address; `lab.sh` fills it in and prints the result, so copy from its output, or replace it by hand.

| Step | File | Filled in at run time |
|---|---|---|
| Setup | [`manifests/01-api.yaml`](manifests/01-api.yaml) |  |
| 2. L3/L4: allow only web and admin, on port 8080 | [`manifests/02-api-l4.yaml`](manifests/02-api-l4.yaml) |  |
| 3. L7: web may only GET /hostname and /echo; admin must send X-Team: platform | [`manifests/03-api-l7.yaml`](manifests/03-api-l7.yaml) |  |
| 4. Explicit deny: quarantine one web pod; the deny wins over every allow | [`manifests/04-deny-quarantined.yaml`](manifests/04-deny-quarantined.yaml) |  |
<!-- files:end -->

## Tested

11 December 2026, versions from `lib/versions.env`: all checks passed on Ubuntu 24.04 (207 s for `bash lab.sh run`, job 172). Not run on a Mac for this release.

## Walkthrough: copy, paste, compare

The fourth way to do this lab: run each command yourself, compare with our output, and read what to look for. Outputs are from our real run (job 172, Ubuntu 24.04, 11 Dec 2026); names, IPs, ages and identity numbers will differ on your machine. Run the commands from this lab's folder (`labs/m04/4.6-cilium-l7-deny`).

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

Namespace `shop` with api (Kubernetes' test web server, [`manifests/01-api.yaml`](manifests/01-api.yaml)) and four curl pods: web-1 and web-2 (label app=web), admin and attacker. Then two shell functions: `code` prints the HTTP status a pod gets from api (`000` means no answer at all), and `table` asks the same eight questions after every step.

```bash
kubectl create ns shop
kubectl apply -f manifests/01-api.yaml
for p in web-1:web web-2:web admin:admin attacker:attacker; do
  kubectl -n shop run ${p%:*} --image=curlimages/curl:8.11.1 --labels=app=${p#*:} -- sleep 36000
done
kubectl -n shop rollout status deploy/api --timeout=180s
kubectl -n shop wait --for=condition=Ready pod/web-1 pod/web-2 pod/admin pod/attacker --timeout=180s
code(){ pod=$1 method=$2 path=$3; shift 3
  kubectl -n shop exec $pod -- curl -s -o /dev/null -m 3 -w '%{http_code}' -X $method "$@" "http://api:8080$path" 2>/dev/null; }
table(){ printf '%-10s %-34s %s\n' FROM REQUEST STATUS
  printf '%-10s %-34s %s\n' web-1 "GET /hostname" "$(code web-1 GET /hostname)"
  printf '%-10s %-34s %s\n' web-1 "GET /echo?msg=hi" "$(code web-1 GET '/echo?msg=hi')"
  printf '%-10s %-34s %s\n' web-1 "GET /clientip" "$(code web-1 GET /clientip)"
  printf '%-10s %-34s %s\n' web-1 "POST /echo?msg=hi" "$(code web-1 POST '/echo?msg=hi')"
  printf '%-10s %-34s %s\n' web-2 "GET /hostname" "$(code web-2 GET /hostname)"
  printf '%-10s %-34s %s\n' admin "GET /clientip" "$(code admin GET /clientip)"
  printf '%-10s %-34s %s\n' admin "GET /clientip  X-Team: platform" "$(code admin GET /clientip -H 'X-Team: platform')"
  printf '%-10s %-34s %s\n' attacker "GET /hostname" "$(code attacker GET /hostname)"; }
```

### 1. No policy yet: every client may call api, any method, any path

```bash
kubectl -n shop get pods -o wide --show-labels
table
```

Our output:

```text
$ kubectl -n shop get pods -o wide --show-labels
NAME                   READY   STATUS    RESTARTS   AGE   IP           NODE           NOMINATED NODE   READINESS GATES   LABELS
admin                  1/1     Running   0          7s    10.0.1.6     ckne-worker2   <none>           <none>            app=admin
api-6999659d74-tcpd8   1/1     Running   0          8s    10.0.1.111   ckne-worker2   <none>           <none>            app=api,pod-template-hash=6999659d74
attacker               1/1     Running   0          7s    10.0.0.191   ckne-worker    <none>           <none>            app=attacker
web-1                  1/1     Running   0          8s    10.0.1.26    ckne-worker2   <none>           <none>            app=web
web-2                  1/1     Running   0          8s    10.0.1.24    ckne-worker2   <none>           <none>            app=web
FROM       REQUEST                            STATUS
web-1      GET /hostname                      200
web-1      GET /echo?msg=hi                   200
web-1      GET /clientip                      200
web-1      POST /echo?msg=hi                  200
web-2      GET /hostname                      200
admin      GET /clientip                      200
admin      GET /clientip  X-Team: platform    200
attacker   GET /hostname                      200
200 = answered. agnhost serves /hostname, /echo, /clientip and more: today anyone in the cluster can call all of them.
```

**What to look for:** `200` everywhere. With no policy, any pod in the cluster may call any path with any method.

### 2. L3/L4: allow only web and admin, on port 8080

[`manifests/02-api-l4.yaml`](manifests/02-api-l4.yaml) allows traffic into api from pods labelled app=web or app=admin, on TCP 8080. The first policy that selects api also turns on default deny for its ingress.

```bash
kubectl apply -f manifests/02-api-l4.yaml
table
```

Our output:

```text
$ kubectl apply -f manifests/02-api-l4.yaml
    apiVersion: cilium.io/v2
    kind: CiliumNetworkPolicy
    metadata: {name: api-ingress, namespace: shop}
    spec:
      endpointSelector: {matchLabels: {app: api}}
      ingress:
      - fromEndpoints: [{matchLabels: {app: web}}, {matchLabels: {app: admin}}]
        toPorts: [{ports: [{port: "8080", protocol: TCP}]}]
FROM       REQUEST                            STATUS
web-1      GET /hostname                      200
web-1      GET /echo?msg=hi                   200
web-1      GET /clientip                      200
web-1      POST /echo?msg=hi                  200
web-2      GET /hostname                      200
admin      GET /clientip                      200
admin      GET /clientip  X-Team: platform    200
attacker   GET /hostname                      000
attacker gets 000: its packets are dropped, there is no answer at all. web and admin still reach every path: L4 knows ports, not URLs.
```

**What to look for:** attacker gets `000`: its packets are dropped, so curl gives up after 3 s with no HTTP answer. web and admin still reach **every** path with any method, because an L3/L4 rule knows identities and ports, not URLs.

### 3. L7: web may only GET /hostname and /echo; admin must send X-Team: platform

[`manifests/03-api-l7.yaml`](manifests/03-api-l7.yaml) replaces the policy (same name, `api-ingress`) with HTTP rules. Traffic that matches a port with `rules.http` goes through Cilium's Envoy proxy, which checks the method, path and headers.

```bash
kubectl apply -f manifests/03-api-l7.yaml
table
RELAY=$(kubectl -n kube-system get svc hubble-relay -o jsonpath='{.spec.clusterIP}'):80
kubectl -n kube-system exec ds/cilium -c cilium-agent -- hubble observe --server $RELAY --namespace shop --http-status 403 --last 2
```

Our output:

```text
$ kubectl apply -f manifests/03-api-l7.yaml
    apiVersion: cilium.io/v2
    kind: CiliumNetworkPolicy
    metadata: {name: api-ingress, namespace: shop}
    spec:
      endpointSelector: {matchLabels: {app: api}}
      ingress:
      - fromEndpoints: [{matchLabels: {app: web}}]
        toPorts:
        - ports: [{port: "8080", protocol: TCP}]
          rules:
            http:
            - {method: GET, path: "/hostname"}
            - {method: GET, path: "/echo.*"}
      - fromEndpoints: [{matchLabels: {app: admin}}]
        toPorts:
        - ports: [{port: "8080", protocol: TCP}]
          rules:
            http:
            - {headers: ["X-Team: platform"]}
FROM       REQUEST                            STATUS
web-1      GET /hostname                      200
web-1      GET /echo?msg=hi                   200
web-1      GET /clientip                      403
web-1      POST /echo?msg=hi                  403
web-2      GET /hostname                      200
admin      GET /clientip                      403
admin      GET /clientip  X-Team: platform    200
attacker   GET /hostname                      000
403 = refused by Cilium's Envoy proxy, not by the app. Paths are regular expressions matched against the whole path (/echo.* also covers the query). attacker is still dropped at L3.
$ kubectl -n kube-system exec ds/cilium -c cilium-agent -- hubble observe --server 10.96.56.158:80 --namespace shop --http-status 403 --last 2
Dec 11 13:38:03.342: shop/web-1:47612 (ID:1699) <- shop/api-6999659d74-tcpd8:8080 (ID:47456) http-response FORWARDED (HTTP/1.1 403 0ms (POST http://api:8080/echo?msg=hi))
Dec 11 13:38:04.314: shop/admin:59280 (ID:1693) <- shop/api-6999659d74-tcpd8:8080 (ID:47456) http-response FORWARDED (HTTP/1.1 403 0ms (GET http://api:8080/clientip))
```

**What to look for:** `403` comes from Envoy, not from the app: web-1 may still `GET /hostname` and `/echo?msg=hi`, but not `GET /clientip` or `POST`. admin gets `403` without the header and `200` with `X-Team: platform`. `path` is a regular expression that must match the whole path, so `/echo.*` also covers the query string. Hubble shows the refused requests as `http-response ... 403`.

### 4. Explicit deny: quarantine one web pod; the deny wins over every allow

[`manifests/04-deny-quarantined.yaml`](manifests/04-deny-quarantined.yaml) adds a second policy for api with `ingressDeny` from any pod labelled quarantine=true. Then we label web-2.

```bash
kubectl apply -f manifests/04-deny-quarantined.yaml
kubectl -n shop label pod web-2 quarantine=true
table
kubectl -n kube-system exec ds/cilium -c cilium-agent -- hubble observe --server $RELAY --verdict DROPPED --from-pod shop/web-2 --last 2
kubectl -n shop get cnp
```

Our output:

```text
$ kubectl apply -f manifests/04-deny-quarantined.yaml
    apiVersion: cilium.io/v2
    kind: CiliumNetworkPolicy
    metadata: {name: deny-quarantined, namespace: shop}
    spec:
      endpointSelector: {matchLabels: {app: api}}
      ingressDeny:
      - fromEndpoints: [{matchLabels: {quarantine: "true"}}]
$ kubectl -n shop label pod web-2 quarantine=true
pod/web-2 labeled
FROM       REQUEST                            STATUS
web-1      GET /hostname                      200
web-1      GET /echo?msg=hi                   200
web-1      GET /clientip                      403
web-1      POST /echo?msg=hi                  403
web-2      GET /hostname                      000
admin      GET /clientip                      403
admin      GET /clientip  X-Team: platform    200
attacker   GET /hostname                      000
web-2 still matches the allow rule for app=web, but ingressDeny is checked first: deny beats allow, whatever order the policies were written in. Deny rules work at L3/L4 only (no HTTP rules).
$ kubectl -n kube-system exec ds/cilium -c cilium-agent -- hubble observe --server 10.96.56.158:80 --verdict DROPPED --from-pod shop/web-2 --last 2
Dec 11 13:38:40.176: shop/web-2:55060 (ID:19054) <> shop/api-6999659d74-tcpd8:8080 (ID:47456) policy-verdict:L3-Only INGRESS DENIED (TCP Flags: SYN)
Dec 11 13:38:40.176: shop/web-2:55060 (ID:19054) <> shop/api-6999659d74-tcpd8:8080 (ID:47456) Policy denied by denylist DROPPED (TCP Flags: SYN)
$ kubectl -n shop get cnp
NAME               AGE   VALID
api-ingress        56s   True
deny-quarantined   38s   True
```

**What to look for:** web-2 is still app=web, so the allow rule matches it, yet it now gets `000`. Cilium checks deny rules first, so a deny always wins over an allow, in whatever order the policies were applied. Hubble says `Policy denied by denylist`. Deny rules work at L3/L4 only: there are no HTTP deny rules.

### 5. Check your work

Grade the cluster the way an exam task is graded. The check asks api the same kind of questions as `table`, from each client.

```bash
bash lab.sh check
```

Our output:

```text
PASS  attacker gets no answer from api (dropped at L3/L4)
PASS  web-1: GET /hostname 200, GET /clientip 403, POST /echo 403
PASS  admin: 403 without X-Team: platform, 200 with it
PASS  web-2 (quarantine=true) is dropped despite the allow rule for app=web
PASS  CiliumNetworkPolicy deny-quarantined has an ingressDeny rule
5 passed, 0 failed
```

When you're done: `kind delete cluster --name ckne`.
