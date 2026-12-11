# Lab 3.3: Cross-cluster service discovery and load balancing (Cilium Cluster Mesh)

Lab for the course lesson **3.3 Cross-cluster service discovery and load balancing (Cilium Cluster Mesh)**. It creates two fresh kind clusters with 2 nodes each (`ckne` with pod range 10.1.0.0/16, `ckne2` with 10.2.0.0/16), each running Cilium; the lab joins them with Cluster Mesh, runs the steps below, and then checks the result the way an exam task is graded.

## Run it

```bash
cd labs/m03/3.3-clustermesh
bash lab.sh run       # fresh cluster, every step, then the check
bash lab.sh steps     # list the steps
bash lab.sh step 3    # run one step and look
bash lab.sh check     # grade your cluster
bash lab.sh down      # delete the cluster(s) and the lab's containers
```

Prefer to type it yourself? Jump to [the walkthrough](#walkthrough-copy-paste-compare): every command, our output, and what to look for.

## Steps

1. Two separate clusters: same app, same Service name, different pod ranges
2. Trust: both clusters must use the same certificate authority
3. Turn on Cluster Mesh in both clusters and list the members
4. A global Service: the same name in both clusters, marked global
5. Prefer local, fail over to remote
6. The standard API: MCS-API ServiceExport and ServiceImport, and the clusterset.local name

## What the check looks for

- cluster ckne sees 1/1 remote clusters ready
- Service echo is global in both clusters
- a client in ckne reaches echo pods in ckne2 through the global Service
- ckne has a ServiceImport for orders (exported from both clusters)
- orders.default.svc.clusterset.local reaches orders pods in both clusters

<!-- files:start -->
## Files

Every manifest and config this lab applies, as a file you can open, copy or paste (`lab.sh` applies these same files). A `${NAME}` is a value only known at run time, such as an IP address; `lab.sh` fills it in and prints the result, so copy from its output, or replace it by hand.

| Step | File | Filled in at run time |
|---|---|---|
| Setup | [`manifests/01-echo-ckne.yaml`](manifests/01-echo-ckne.yaml) |  |
| Setup | [`manifests/02-echo-ckne2.yaml`](manifests/02-echo-ckne2.yaml) |  |
| 3. Turn on Cluster Mesh in both clusters and list the members | [`files/clustermesh-values.yaml`](files/clustermesh-values.yaml) | `${APISERVER_IP}`, `${CKNE2_IP}`, `${CKNE_IP}`, `${MESH_NODEPORT}` |
| 3. Turn on Cluster Mesh in both clusters and list the members | [`files/clustermesh.yaml`](files/clustermesh.yaml) | `${CKNE2_IP}`, `${CKNE_IP}` |
| 6. The standard API: MCS-API ServiceExport and ServiceImport, and the clusterset.local name | [`manifests/03-orders-ckne.yaml`](manifests/03-orders-ckne.yaml) |  |
| 6. The standard API: MCS-API ServiceExport and ServiceImport, and the clusterset.local name | [`manifests/04-orders-ckne2.yaml`](manifests/04-orders-ckne2.yaml) |  |
<!-- files:end -->

## Tested

19 November 2026, versions from `lib/versions.env`: all checks passed on Ubuntu 24.04 (315 s for `bash lab.sh run`) and on an Apple silicon Mac with Colima (297 s). Step 6 (MCS-API) added for the classroom edition; on 11 December 2026 the whole lab passed again on Ubuntu 24.04 (454 s, job 172).

## Walkthrough: copy, paste, compare

The fourth way to do this lab: run each command yourself, compare with our output, and read what to look for. Outputs are from our real run (job 089, Ubuntu 24.04); names, IPs and ages will differ on your machine.

### 0. Create the cluster

A fresh 3-node kind cluster called `ckne` (one control plane, two workers). It has no kube-proxy and no default network plugin; Cilium is installed as the network plugin and replaces kube-proxy.

```bash
kind delete cluster --name ckne 2>/dev/null
cat <<'EOF' | kind create cluster --name ckne --config -
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
networking: {disableDefaultCNI: true, kubeProxyMode: none}
nodes: [{role: control-plane}, {role: worker}]
EOF
kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/standard-install.yaml
helm repo add cilium https://helm.cilium.io && helm repo update cilium
helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system \
  --set kubeProxyReplacement=true --set k8sServiceHost=ckne-control-plane --set k8sServicePort=6443 \
  --set cni.exclusive=false --set socketLB.hostNamespaceOnly=true --set hubble.relay.enabled=true \
  --set gatewayAPI.enabled=true \
  --set cluster.name=ckne --set cluster.id=1 --set 'ipam.operator.clusterPoolIPv4PodCIDRList={10.1.0.0/16}' --wait --timeout 8m
kubectl wait --for=condition=Ready nodes --all --timeout=5m
kubectl -n kube-system rollout status deploy/coredns --timeout=5m
kubectl get nodes -o wide
```

Two clusters on one machine, so 2 nodes each. Each cluster needs a unique name, id and pod range.

`bash lab.sh up` does exactly this. Versions are pinned in [lib/versions.env](../../../lib/versions.env). (`cni.exclusive=false` leaves room for Multus in lab 1.6.)

### Set up the lab

A second cluster `ckne2`, the echo app in both clusters (pods report their cluster in their hostname), and a client in ckne.

```bash
# the second cluster: same shape, its own name, id and pod range
cat <<'EOF' | kind create cluster --name ckne2 --config -
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
networking: {disableDefaultCNI: true, kubeProxyMode: none}
nodes: [{role: control-plane}, {role: worker}]
EOF
kubectl --context kind-ckne2 apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/standard-install.yaml
helm --kube-context kind-ckne2 upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system \
  --set kubeProxyReplacement=true --set k8sServiceHost=ckne2-control-plane --set k8sServicePort=6443 \
  --set cni.exclusive=false --set socketLB.hostNamespaceOnly=true --set hubble.relay.enabled=true --set gatewayAPI.enabled=true \
  --set cluster.name=ckne2 --set cluster.id=2 --set 'ipam.operator.clusterPoolIPv4PodCIDRList={10.2.0.0/16}' --wait --timeout 8m
kubectl --context kind-ckne2 wait --for=condition=Ready nodes --all --timeout=5m
for c in ckne ckne2; do cat <<EOF | kubectl --context kind-$c apply -f -
apiVersion: apps/v1
kind: Deployment
metadata: {name: echo}
spec:
  replicas: 2
  selector: {matchLabels: {app: echo}}
  template:
    metadata: {labels: {app: echo}}
    spec:
      hostname: $c-echo
      containers: [{name: echo, image: registry.k8s.io/e2e-test-images/agnhost:2.52, args: [netexec, --http-port=8080]}]
---
apiVersion: v1
kind: Service
metadata: {name: echo}
spec: {selector: {app: echo}, ports: [{port: 80, targetPort: 8080}]}
EOF
done
kubectl run client --image=busybox:1.36.1 -- sleep 36000
kubectl rollout status deploy/echo; kubectl --context kind-ckne2 rollout status deploy/echo; kubectl wait --for=condition=Ready pod/client
```

### 1. Two separate clusters: same app, same Service name, different pod ranges

Same app, same Service name, different pod ranges. A client in ckne sends 20 requests.

```bash
kubectl get pods -l app=echo -o wide
kubectl --context kind-ckne2 get pods -l app=echo -o wide
kubectl exec client -- sh -c 'for i in $(seq 1 20); do wget -qO- -T 2 http://echo/hostname; echo; done' | sort | uniq -c
```

Our output:

```text
$ kubectl get pods -l app=echo -o wide
NAME                    READY   STATUS    RESTARTS   AGE   IP           NODE          NOMINATED NODE   READINESS GATES
echo-777dd8d99c-49w7m   1/1     Running   0          5s    10.1.1.189   ckne-worker   <none>           <none>
echo-777dd8d99c-7n5mp   1/1     Running   0          5s    10.1.1.66    ckne-worker   <none>           <none>
$ kubectl --context kind-ckne2 get pods -l app=echo -o wide
NAME                    READY   STATUS    RESTARTS   AGE   IP           NODE           NOMINATED NODE   READINESS GATES
echo-6b959bb657-69n22   1/1     Running   0          5s    10.2.1.115   ckne2-worker   <none>           <none>
echo-6b959bb657-tql72   1/1     Running   0          5s    10.2.1.198   ckne2-worker   <none>           <none>
$ kubectl exec client -- sh -c 'for i in $(seq 1 20); do wget -qO- -T 2 http://echo/hostname; echo; done' | sort | uniq -c
     20 ckne-echo
The client only reaches its own cluster's pods: ckne2's Service is invisible from here.
```

**What to look for:** pods in 10.1.x.x and 10.2.x.x, and `20 ckne-echo`: the other cluster is invisible.

### 2. Trust: both clusters must use the same certificate authority

Cluster Mesh uses mTLS between clusters; give ckne2 the same CA as ckne before turning the mesh on.

```bash
kubectl --context kind-ckne2 -n kube-system delete secret cilium-ca
kubectl --context kind-ckne -n kube-system get secret cilium-ca -o yaml | kubectl --context kind-ckne2 create -f - >/dev/null && echo copied
```

Our output:

```text
$ kubectl --context kind-ckne2 -n kube-system delete secret cilium-ca
secret "cilium-ca" deleted from kube-system namespace
$ kubectl --context kind-ckne -n kube-system get secret cilium-ca -o yaml | kubectl --context kind-ckne2 create -f - >/dev/null && echo copied
```

**What to look for:** `copied`.

### 3. Turn on Cluster Mesh in both clusters and list the members

In each cluster: a clustermesh API server (NodePort 32379 and 32380, different per cluster as the chart advises) and the list of members.

```bash
CP1=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' ckne-control-plane); CP2=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' ckne2-control-plane)
for c in "kind-ckne 32379 $CP1" "kind-ckne2 32380 $CP2"; do set -- $c
cat <<EOF | helm --kube-context $1 upgrade cilium cilium/cilium --version 1.20.5 -n kube-system --reuse-values -f - --wait
clustermesh:
  useAPIServer: true
  apiserver:
    service: {type: NodePort, nodePort: $2}
    tls: {auto: {enabled: true, method: helm}, server: {extraIpAddresses: ["$3"]}}
  config:
    enabled: true
    clusters:
    - {name: ckne,  address: "$CP1", port: 32379}
    - {name: ckne2, address: "$CP2", port: 32380}
EOF
kubectl --context $1 -n kube-system rollout restart ds/cilium; kubectl --context $1 -n kube-system rollout status ds/cilium
done
kubectl -n kube-system get svc clustermesh-apiserver
kubectl -n kube-system exec ds/cilium -c cilium-agent -- cilium-dbg status | grep -A2 ClusterMesh
```

Our output:

```text
# clustermesh values (each cluster gets its own NodePort: 32379 for ckne, 32380 for ckne2)
clustermesh:
  useAPIServer: true
  apiserver: {service: {type: NodePort, nodePort: 32379}, tls: {auto: {enabled: true, method: helm}}}
  config:
    enabled: true
    clusters:
    - {name: ckne,  address: 172.18.0.3,  port: 32379}
    - {name: ckne2, address: 172.18.0.5, port: 32380}
$ CP1=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' ckne-control-plane); CP2=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' ckne2-control-plane)
for c in "kind-ckne 32379 $CP1" "kind-ckne2 32380 $CP2"; do set -- $c
cat <<EOF | helm --kube-context $1 upgrade cilium cilium/cilium --version 1.20.5 -n kube-system --reuse-values -f - --wait
clustermesh:
  useAPIServer: true
  apiserver:
    service: {type: NodePort, nodePort: $2}
    tls: {auto: {enabled: true, method: helm}, server: {extraIpAddresses: ["$3"]}}
  config:
    enabled: true
    clusters:
    - {name: ckne,  address: "$CP1", port: 32379}
    - {name: ckne2, address: "$CP2", port: 32380}
EOF
kubectl --context $1 -n kube-system rollout restart ds/cilium; kubectl --context $1 -n kube-system rollout status ds/cilium
done
$ kubectl -n kube-system get svc clustermesh-apiserver
NAME                    TYPE       CLUSTER-IP      EXTERNAL-IP   PORT(S)          AGE
clustermesh-apiserver   NodePort   10.96.159.131   <none>        2379:32379/TCP   56s
$ kubectl -n kube-system exec ds/cilium -c cilium-agent -- cilium-dbg status | grep -A2 ClusterMesh
ClusterMesh:             1/1 remote clusters ready
IPv4 BIG TCP:            Disabled
IPv6 BIG TCP:            Disabled
```

**What to look for:** `ClusterMesh: 1/1 remote clusters ready`.

### 4. A global Service: the same name in both clusters, marked global

Annotate the Service as global in both clusters.

```bash
kubectl annotate svc echo service.cilium.io/global=true
kubectl --context kind-ckne2 annotate svc echo service.cilium.io/global=true
sleep 10
kubectl exec client -- sh -c 'for i in $(seq 1 20); do wget -qO- -T 2 http://echo/hostname; echo; done' | sort | uniq -c
kubectl -n kube-system exec ds/cilium -c cilium-agent -- cilium-dbg service list | grep -A3 "$(kubectl get svc echo -o jsonpath='{.spec.clusterIP}'):80/TCP"
```

Our output:

```text
$ kubectl annotate svc echo service.cilium.io/global=true
service/echo annotated
$ kubectl --context kind-ckne2 annotate svc echo service.cilium.io/global=true
service/echo annotated
$ kubectl exec client -- sh -c 'for i in $(seq 1 20); do wget -qO- -T 2 http://echo/hostname; echo; done' | sort | uniq -c
wget: download timed out
wget: download timed out
      2
      7 ckne-echo
     11 ckne2-echo
$ kubectl -n kube-system exec ds/cilium -c cilium-agent -- cilium-dbg service list | grep -A3 "$(kubectl get svc echo -o jsonpath='{.spec.clusterIP}'):80/TCP"
7    10.96.243.244:80/TCP     ClusterIP      1 => 10.1.1.66:8080/TCP (active)
                                             2 => 10.1.1.189:8080/TCP (active)
                                             3 => 10.2.1.115:8080/TCP (active)
                                             4 => 10.2.1.198:8080/TCP (active)
```

**What to look for:** requests split between ckne-echo and ckne2-echo, and four backends for echo's ClusterIP: two 10.1 and two 10.2. Right after the annotation a request or two may time out while the remote backends are programmed (two did in this run): wait a few seconds and repeat.

### 5. Prefer local, fail over to remote

Affinity local keeps traffic home while local pods exist.

```bash
kubectl annotate svc echo service.cilium.io/affinity=local
sleep 5
kubectl exec client -- sh -c 'for i in $(seq 1 20); do wget -qO- -T 2 http://echo/hostname; echo; done' | sort | uniq -c
kubectl scale deploy echo --replicas=0
sleep 15
kubectl exec client -- sh -c 'for i in $(seq 1 20); do wget -qO- -T 2 http://echo/hostname; echo; done' | sort | uniq -c
```

Our output:

```text
$ kubectl annotate svc echo service.cilium.io/affinity=local
service/echo annotated
$ kubectl exec client -- sh -c 'for i in $(seq 1 20); do wget -qO- -T 2 http://echo/hostname; echo; done' | sort | uniq -c
     20 ckne-echo
Local backends are healthy, so they get every request.
$ kubectl scale deploy echo --replicas=0
deployment.apps/echo scaled
$ kubectl exec client -- sh -c 'for i in $(seq 1 20); do wget -qO- -T 2 http://echo/hostname; echo; done' | sort | uniq -c
     20 ckne2-echo
No local backends left: the same Service name now reaches ckne2.
```

**What to look for:** `20 ckne-echo`, then after scaling to zero `20 ckne2-echo`.

### 6. The standard API: MCS-API ServiceExport and ServiceImport, and the clusterset.local name

The `service.cilium.io/global` annotation is Cilium's own. Kubernetes has a standard for the same idea, the Multi-Cluster Services API (MCS-API): you export a Service with a ServiceExport, every cluster that exports the same name and namespace adds its pods, and clients use the name `<svc>.<ns>.svc.clusterset.local`. Cilium 1.20 implements it: turn it on in both clusters (it installs the CRDs and adds `clusterset.local` to CoreDNS), then deploy a new app, orders, with a Deployment, a Service and a ServiceExport in each cluster ([`manifests/03-orders-ckne.yaml`](manifests/03-orders-ckne.yaml), [`manifests/04-orders-ckne2.yaml`](manifests/04-orders-ckne2.yaml)). Run these from this lab's folder (`labs/m03/3.3-clustermesh`).

```bash
for c in kind-ckne kind-ckne2; do
  helm --kube-context $c upgrade cilium cilium/cilium --version 1.20.5 -n kube-system --reuse-values \
    --set clustermesh.mcsapi.enabled=true --set clustermesh.mcsapi.corednsAutoConfigure.enabled=true
  kubectl --context $c -n kube-system rollout restart ds/cilium deploy/cilium-operator deploy/clustermesh-apiserver
done
for c in kind-ckne kind-ckne2; do kubectl --context $c -n kube-system rollout status ds/cilium --timeout=5m; kubectl --context $c -n kube-system rollout status deploy/cilium-operator --timeout=5m; done
kubectl get crd serviceexports.multicluster.x-k8s.io serviceimports.multicluster.x-k8s.io
kubectl apply -f manifests/03-orders-ckne.yaml
kubectl --context kind-ckne2 apply -f manifests/04-orders-ckne2.yaml
kubectl rollout status deploy/orders --timeout=120s; kubectl --context kind-ckne2 rollout status deploy/orders --timeout=120s
sleep 20   # the ServiceImport appears once both exports are seen; repeat the commands below if it isn't there yet
kubectl get serviceexport orders
kubectl get serviceimport orders
kubectl -n kube-system get cm coredns -o jsonpath='{.data.Corefile}' | grep -n clusterset
kubectl exec client -- nslookup orders.default.svc.clusterset.local
for i in $(seq 1 20); do kubectl exec client -- wget -qO- http://orders.default.svc.clusterset.local/hostname; echo; done | cut -d- -f1-2 | sort | uniq -c
for i in $(seq 1 20); do kubectl exec client -- wget -qO- http://orders.default.svc.cluster.local/hostname; echo; done | cut -d- -f1-2 | sort | uniq -c
```

Our output (job 172, 11 Dec 2026):

```text
$ helm upgrade cilium cilium/cilium -n kube-system --reuse-values --set clustermesh.mcsapi.enabled=true --set clustermesh.mcsapi.corednsAutoConfigure.enabled=true   # in each cluster
$ kubectl get crd serviceexports.multicluster.x-k8s.io serviceimports.multicluster.x-k8s.io 
NAME                                   SCOPE        VERSIONS                    CREATED AT
serviceexports.multicluster.x-k8s.io   Namespaced   v1alpha1,v1beta1(storage)   2026-12-11T13:34:38Z
serviceimports.multicluster.x-k8s.io   Namespaced   v1alpha1,v1beta1(storage)   2026-12-11T13:34:37Z
A new app, orders, in both clusters: a Deployment, a Service, and a ServiceExport with the same name and namespace.
$ kubectl apply -f manifests/03-orders-ckne.yaml   # Deployment + Service + ServiceExport orders
$ kubectl --context kind-ckne2 apply -f manifests/04-orders-ckne2.yaml
$ kubectl get serviceexport orders 
NAME     AGE
orders   19s
$ kubectl get serviceimport orders 
NAME     TYPE           IP                 AGE
orders   ClusterSetIP   ["10.96.21.115"]   19s
$ kubectl -n kube-system get cm coredns -o jsonpath='{.data.Corefile}' | grep -n clusterset
7:    kubernetes cluster.local clusterset.local in-addr.arpa ip6.arpa {
8:       multicluster clusterset.local
18:       disable success cluster.local clusterset.local
19:       disable denial cluster.local clusterset.local
$ kubectl exec client -- nslookup orders.default.svc.clusterset.local 
Server:		10.96.0.10
Address:	10.96.0.10:53

Name:	orders.default.svc.clusterset.local
Address: 10.96.21.115

$ kubectl exec client -- wget -qO- http://orders.default.svc.clusterset.local/hostname   # x20
     14 ckne-orders
      6 ckne2-orders
$ kubectl exec client -- wget -qO- http://orders.default.svc.cluster.local/hostname   # x20
     20 ckne-orders
Same backends as a global Service, but through the Kubernetes standard API: cluster.local stays this cluster, clusterset.local is every cluster that exports orders.
```

**What to look for:** the two MCS-API CRDs, a ServiceExport and a ServiceImport named orders (type `ClusterSetIP`, with its own IP), the `multicluster clusterset.local` line in CoreDNS, and `nslookup` answering with the ServiceImport's IP. Through `clusterset.local` the answers come from both `ckne-orders` and `ckne2-orders` pods; through `cluster.local` they stay in this cluster. The split (14 and 6 here) changes from run to run.

### 7. Check your work

Grade the cluster the way an exam task is graded. The check looks for the mesh being ready, the global annotation in both clusters, the client reaching ckne2's pods, and the MCS-API ServiceImport and clusterset.local name reaching both clusters.

```bash
bash lab.sh check
```

Our output (job 172, 11 Dec 2026):

```text
PASS  cluster ckne sees 1/1 remote clusters ready
PASS  Service echo is global in both clusters
PASS  a client in ckne reaches echo pods in ckne2 through the global Service
PASS  ckne has a ServiceImport for orders (exported from both clusters)
PASS  orders.default.svc.clusterset.local reaches orders pods in both clusters
5 passed, 0 failed
```

When you're done: `kind delete cluster --name ckne`.
