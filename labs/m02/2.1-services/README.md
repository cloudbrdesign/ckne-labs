# Lab 2.1: L4 Services: ClusterIP, NodePort, LoadBalancer, ExternalName

Lab for the course lesson **2.1 L4 Services: ClusterIP, NodePort, LoadBalancer, ExternalName**. It creates a fresh 3-node kind cluster named `ckne` (kind's default network plugin (kindnet) and kube-proxy in iptables mode), runs the steps below, and then checks the result the way an exam task is graded.

## Run it

```bash
cd labs/m02/2.1-services
bash lab.sh run       # fresh cluster, every step, then the check
bash lab.sh steps     # list the steps
bash lab.sh step 3    # run one step and look
bash lab.sh check     # grade your cluster
bash lab.sh down      # delete the cluster
```

Prefer to type it yourself? Jump to [the walkthrough](#walkthrough-copy-paste-compare): every command, our output, and what to look for.

## Steps

1. ClusterIP: a stable virtual IP and name, reachable inside the cluster
2. NodePort: the same Service, also open on a port of every node
3. LoadBalancer: asks for an external load balancer; with none installed, it stays pending
4. ExternalName: a DNS alias (CNAME), no proxying and no endpoints
5. Headless (clusterIP: None): DNS returns the pod IPs themselves
6. internalTrafficPolicy Local: a pod only reaches the endpoints on its own node
7. sessionAffinity ClientIP: every request from one client goes to the same pod

## What the check looks for

- Service web is a ClusterIP Service on port 80
- pod client reaches web by name
- web-np answers on a worker node's IP and NodePort
- web-lb is type LoadBalancer and has a NodePort
- web-alias resolves as a CNAME to web.default.svc.cluster.local
- web-headless has no ClusterIP and DNS returns 2 pod IPs
- web-local is internalTrafficPolicy Local and near only reaches the web pod on its node
- far (a node with no web pod) gets no answer from web-local
- web-sticky has sessionAffinity ClientIP and 10 requests from client reach one pod

<!-- files:start -->
## Files

Every manifest and config this lab applies, as a file you can open, copy or paste (`lab.sh` applies these same files). A `${NAME}` is a value only known at run time, such as an IP address; `lab.sh` fills it in and prints the result, so copy from its output, or replace it by hand.

| Step | File | Filled in at run time |
|---|---|---|
| 6. internalTrafficPolicy Local: a pod only reaches the endpoints on its own node | [`manifests/01-web-local.yaml`](manifests/01-web-local.yaml) |  |
| 7. sessionAffinity ClientIP: every request from one client goes to the same pod | [`manifests/02-web-sticky.yaml`](manifests/02-web-sticky.yaml) |  |
<!-- files:end -->

## Tested

18 November 2026, versions from `lib/versions.env`: all checks passed on Ubuntu 24.04 (68 s for `bash lab.sh run`) and on an Apple silicon Mac with Colima (74 s). Steps 6 and 7 (internalTrafficPolicy, sessionAffinity) added for the classroom edition; on 11 December 2026 the whole lab passed again on Ubuntu 24.04 (73 s, job 161).

## Walkthrough: copy, paste, compare

The fourth way to do this lab: run each command yourself, compare with our output, and read what to look for. Outputs are from our real run (Ubuntu 24.04, 18 Nov 2026, job 065); names, IPs and ages will differ on your machine.

### 0. Create the cluster

A fresh 3-node kind cluster called `ckne` (one control plane, two workers). It uses kind's default network plugin (kindnet) and kube-proxy in iptables mode.

```bash
kind delete cluster --name ckne 2>/dev/null
cat <<'EOF' | kind create cluster --name ckne --config -
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
networking: {disableDefaultCNI: false, kubeProxyMode: iptables}
nodes: [{role: control-plane}, {role: worker}, {role: worker}]
EOF
kubectl wait --for=condition=Ready nodes --all --timeout=5m
kubectl -n kube-system rollout status deploy/coredns --timeout=5m
kubectl get nodes -o wide
```

`bash lab.sh up` does exactly this. Versions are pinned in [lib/versions.env](../../../lib/versions.env).

### Set up the lab

Two web pods (Kubernetes' test server, which answers `/hostname` with its pod name) and a client pod.

```bash
kubectl create deployment web --image=registry.k8s.io/e2e-test-images/agnhost:2.52 --replicas=2 -- /agnhost netexec --http-port=8080
kubectl run client --image=busybox:1.36.1 -- sleep 3600
kubectl rollout status deploy/web --timeout=120s
kubectl wait --for=condition=Ready pod/client --timeout=120s
```

### 1. ClusterIP: a stable virtual IP and name, reachable inside the cluster

The default type: a virtual IP and a DNS name, reachable only from inside the cluster.

```bash
kubectl expose deployment web --name=web --port=80 --target-port=8080
kubectl get svc web -o wide
kubectl get endpointslices -l kubernetes.io/service-name=web
kubectl exec client -- wget -qO- -T 3 http://web/hostname; echo
kubectl exec client -- wget -qO- -T 3 http://web.default.svc.cluster.local/hostname; echo
```

Our output:

```text
$ kubectl expose deployment web --name=web --port=80 --target-port=8080
service/web exposed
$ kubectl get svc web -o wide
NAME   TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)   AGE   SELECTOR
web    ClusterIP   10.96.107.215   <none>        80/TCP    0s    app=web
$ kubectl get endpointslices -l kubernetes.io/service-name=web
NAME        ADDRESSTYPE   PORTS   ENDPOINTS               AGE
web-mkb8r   IPv4          8080    10.244.3.2,10.244.1.2   0s
$ kubectl exec client -- wget -qO- -T 3 http://web/hostname; echo
web-5bfd9679bc-pndq4
$ kubectl exec client -- wget -qO- -T 3 http://web.default.svc.cluster.local/hostname; echo
web-5bfd9679bc-pndq4
```

**What to look for:** a ClusterIP from the Service range, an EndpointSlice with both pod IPs on port 8080, and an answer from one of the pods (by short name and by full name).

### 2. NodePort: the same Service, also open on a port of every node

The same Service, also opened on one port of every node. We call it from the control-plane node, which is outside the pod network.

```bash
kubectl expose deployment web --name=web-np --type=NodePort --port=80 --target-port=8080
kubectl get svc web-np
sleep 3
docker exec ckne-control-plane curl -s -m 3 http://$(kubectl get node ckne-worker -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}'):$(kubectl get svc web-np -o jsonpath='{.spec.ports[0].nodePort}')/hostname; echo
docker exec ckne-control-plane curl -s -m 3 http://$(kubectl get node ckne-worker2 -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}'):$(kubectl get svc web-np -o jsonpath='{.spec.ports[0].nodePort}')/hostname; echo
```

Our output:

```text
$ kubectl expose deployment web --name=web-np --type=NodePort --port=80 --target-port=8080
service/web-np exposed
$ kubectl get svc web-np
NAME     TYPE       CLUSTER-IP      EXTERNAL-IP   PORT(S)        AGE
web-np   NodePort   10.96.227.160   <none>        80:30439/TCP   0s
from outside the pod network (the control-plane node itself), call each worker's IP on port 30439:
$ docker exec ckne-control-plane curl -s -m 3 http://$(kubectl get node ckne-worker -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}'):$(kubectl get svc web-np -o jsonpath='{.spec.ports[0].nodePort}')/hostname; echo
web-5bfd9679bc-pndq4
$ docker exec ckne-control-plane curl -s -m 3 http://$(kubectl get node ckne-worker2 -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}'):$(kubectl get svc web-np -o jsonpath='{.spec.ports[0].nodePort}')/hostname; echo
web-5bfd9679bc-pndq4
```

**What to look for:** `80:3xxxx/TCP` in PORT(S): the second number is the node port (30000-32767 by default). Both workers answer, even the one without the pod that replied.

### 3. LoadBalancer: asks for an external load balancer; with none installed, it stays pending

Asks for an external load balancer. kind has none, so the address stays pending, but the ClusterIP and NodePort still work.

```bash
kubectl expose deployment web --name=web-lb --type=LoadBalancer --port=80 --target-port=8080
sleep 5
kubectl get svc web-lb
docker exec ckne-control-plane curl -s -m 3 http://$(kubectl get node ckne-worker -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}'):$(kubectl get svc web-lb -o jsonpath='{.spec.ports[0].nodePort}')/hostname; echo
```

Our output:

```text
$ kubectl expose deployment web --name=web-lb --type=LoadBalancer --port=80 --target-port=8080
service/web-lb exposed
$ kubectl get svc web-lb
NAME     TYPE           CLUSTER-IP      EXTERNAL-IP   PORT(S)        AGE
web-lb   LoadBalancer   10.96.110.141   <pending>     80:30095/TCP   5s
EXTERNAL-IP is <pending>: kind has no load-balancer controller (module 3 adds one). It still got a ClusterIP and a NodePort:
$ docker exec ckne-control-plane curl -s -m 3 http://$(kubectl get node ckne-worker -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}'):$(kubectl get svc web-lb -o jsonpath='{.spec.ports[0].nodePort}')/hostname; echo
web-5bfd9679bc-t7sk5
```

**What to look for:** `EXTERNAL-IP <pending>`, and the NodePort answering anyway: the types are nested. Module 3 adds a load-balancer controller.

### 4. ExternalName: a DNS alias (CNAME), no proxying and no endpoints

A DNS alias: the cluster DNS answers with a CNAME. No proxying, no endpoints.

```bash
kubectl create service externalname web-alias --external-name=web.default.svc.cluster.local
kubectl get svc web-alias
kubectl exec client -- nslookup web-alias.default.svc.cluster.local
```

Our output:

```text
$ kubectl create service externalname web-alias --external-name=web.default.svc.cluster.local
service/web-alias created
$ kubectl get svc web-alias
NAME        TYPE           CLUSTER-IP   EXTERNAL-IP                     PORT(S)   AGE
web-alias   ExternalName   <none>       web.default.svc.cluster.local   <none>    0s
$ kubectl exec client -- nslookup web-alias.default.svc.cluster.local
Server:		10.96.0.10
Address:	10.96.0.10:53
web-alias.default.svc.cluster.local	canonical name = web.default.svc.cluster.local
Name:	web.default.svc.cluster.local
Address: 10.96.107.215
```

**What to look for:** `canonical name = web.default.svc.cluster.local`, then the address of that name. In real use the target is usually outside the cluster (a managed database, say).

### 5. Headless (clusterIP: None): DNS returns the pod IPs themselves

No ClusterIP at all: DNS returns the pod IPs, and the client chooses.

```bash
kubectl expose deployment web --name=web-headless --cluster-ip=None --port=80 --target-port=8080
kubectl get svc web-headless
kubectl exec client -- nslookup web-headless.default.svc.cluster.local
kubectl get pods -l app=web -o wide
```

Our output:

```text
$ kubectl expose deployment web --name=web-headless --cluster-ip=None --port=80 --target-port=8080
service/web-headless exposed
$ kubectl get svc web-headless
NAME           TYPE        CLUSTER-IP   EXTERNAL-IP   PORT(S)   AGE
web-headless   ClusterIP   None         <none>        80/TCP    1s
$ kubectl exec client -- nslookup web-headless.default.svc.cluster.local
Server:		10.96.0.10
Address:	10.96.0.10:53
Name:	web-headless.default.svc.cluster.local
Address: 10.244.3.2
Name:	web-headless.default.svc.cluster.local
Address: 10.244.1.2
$ kubectl get pods -l app=web -o wide
NAME                   READY   STATUS    RESTARTS   AGE   IP           NODE           NOMINATED NODE   READINESS GATES
web-5bfd9679bc-pndq4   1/1     Running   0          16s   10.244.1.2   ckne-worker    <none>           <none>
web-5bfd9679bc-t7sk5   1/1     Running   0          16s   10.244.3.2   ckne-worker2   <none>           <none>
```

**What to look for:** `CLUSTER-IP None`, and one `Address:` line per pod, matching the pod IPs.

### 6. internalTrafficPolicy Local: a pod only reaches the endpoints on its own node

Two test pods: near runs on the node of the first web pod, and far runs on ckne-control-plane, which has no web pod. Then a second Service for the same pods, [`manifests/01-web-local.yaml`](manifests/01-web-local.yaml), with `internalTrafficPolicy: Local`. Run these from this lab's folder (`labs/m02/2.1-services`).

```bash
kubectl get pods -l app=web -o wide
NEAR=$(kubectl get pods -l app=web -o jsonpath='{.items[0].spec.nodeName}')
kubectl run near --image=busybox:1.36.1 --overrides="{\"spec\":{\"nodeName\":\"$NEAR\"}}" -- sleep 3600
kubectl run far --image=busybox:1.36.1 --overrides='{"spec":{"nodeName":"ckne-control-plane"}}' -- sleep 3600
kubectl wait --for=condition=Ready pod/near pod/far --timeout=120s
kubectl apply -f manifests/01-web-local.yaml
# 10 requests from near, counted by the pod that answered: first web-local, then web
kubectl exec near -- sh -c 'for i in $(seq 1 10); do wget -qO- -T 2 http://web-local/hostname; echo; done' | sort | uniq -c
kubectl exec near -- sh -c 'for i in $(seq 1 10); do wget -qO- -T 2 http://web/hostname; echo; done' | sort | uniq -c
kubectl exec far -- wget -qO- -T 3 http://web-local/hostname || echo '(no answer: no web pod on ckne-control-plane)'
```

Our output (job 161, 11 Dec 2026: a later run than the steps above, so names and IPs differ):

```text
$ kubectl get pods -l app=web -o wide
NAME                   READY   STATUS    RESTARTS   AGE   IP           NODE           NOMINATED NODE   READINESS GATES
web-5bfd9679bc-bbfkv   1/1     Running   0          14s   10.244.2.2   ckne-worker    <none>           <none>
web-5bfd9679bc-g66h8   1/1     Running   0          14s   10.244.1.2   ckne-worker2   <none>           <none>
$ kubectl run near --image=busybox:1.36.1 --overrides='{"spec":{"nodeName":"ckne-worker"}}' -- sleep 3600
pod/near created
$ kubectl run far --image=busybox:1.36.1 --overrides='{"spec":{"nodeName":"ckne-control-plane"}}' -- sleep 3600
pod/far created
$ kubectl apply -f manifests/01-web-local.yaml
    apiVersion: v1
    kind: Service
    metadata: {name: web-local}
    spec:
      selector: {app: web}
      ports: [{port: 80, targetPort: 8080}]
      internalTrafficPolicy: Local
10 requests to web-local from near (on ckne-worker), counted by the pod that answered:
     10 web-5bfd9679bc-bbfkv
the same from near to web (Cluster, the default):
      6 web-5bfd9679bc-bbfkv
      4 web-5bfd9679bc-g66h8
$ kubectl exec far -- wget -qO- -T 3 http://web-local/hostname || echo '(no answer: no web pod on ckne-control-plane)'
wget: download timed out
command terminated with exit code 1
(no answer: no web pod on ckne-control-plane)
```

**What to look for:** through web-local, all 10 answers come from the web pod on near's own node. Through web (`Cluster`, the default) they are spread over both pods. far gets **no answer**: with `Local`, a node with no ready endpoint drops the traffic, and there is no fallback to other nodes. Local saves a hop, but only use it where every client node runs an endpoint (a DaemonSet, for example).

### 7. sessionAffinity ClientIP: every request from one client goes to the same pod

A third Service for the same pods, [`manifests/02-web-sticky.yaml`](manifests/02-web-sticky.yaml), with `sessionAffinity: ClientIP` and a 600 s timeout.

```bash
kubectl exec client -- sh -c 'for i in $(seq 1 20); do wget -qO- -T 2 http://web/hostname; echo; done' | sort | uniq -c
kubectl apply -f manifests/02-web-sticky.yaml
kubectl exec client -- sh -c 'for i in $(seq 1 20); do wget -qO- -T 2 http://web-sticky/hostname; echo; done' | sort | uniq -c
kubectl get svc web-sticky -o jsonpath='{.spec.sessionAffinity} {.spec.sessionAffinityConfig.clientIP.timeoutSeconds}s{"\n"}'
```

Our output (job 161):

```text
20 requests from client to web (no affinity):
     10 web-5bfd9679bc-bbfkv
     10 web-5bfd9679bc-g66h8
$ kubectl apply -f manifests/02-web-sticky.yaml
    apiVersion: v1
    kind: Service
    metadata: {name: web-sticky}
    spec:
      selector: {app: web}
      ports: [{port: 80, targetPort: 8080}]
      sessionAffinity: ClientIP
      sessionAffinityConfig: {clientIP: {timeoutSeconds: 600}}
20 requests from client to web-sticky:
     20 web-5bfd9679bc-g66h8
$ kubectl get svc web-sticky -o jsonpath='{.spec.sessionAffinity} {.spec.sessionAffinityConfig.clientIP.timeoutSeconds}s{"\n"}'
ClientIP 600s
```

**What to look for:** without affinity the 20 requests are spread over both pods; with `ClientIP` all 20 go to **one** pod. kube-proxy remembers which pod each client IP used, until `timeoutSeconds` after that client's last request. Affinity is by source IP, so clients behind one NAT address all stick to the same pod.

### 8. Check your work

Grade the cluster the way an exam task is graded. The check looks for each Service type and tests it the way a client would use it, including the two traffic policies.

```bash
bash lab.sh check
```

Our output (job 161, 11 Dec 2026):

```text
PASS  Service web is a ClusterIP Service on port 80
PASS  pod client reaches web by name
PASS  web-np answers on a worker node's IP and NodePort
PASS  web-lb is type LoadBalancer and has a NodePort
PASS  web-alias resolves as a CNAME to web.default.svc.cluster.local
PASS  web-headless has no ClusterIP and DNS returns 2 pod IPs
PASS  web-local is internalTrafficPolicy Local and near only reaches the web pod on its node
PASS  far (a node with no web pod) gets no answer from web-local
PASS  web-sticky has sessionAffinity ClientIP and 10 requests from client reach one pod
9 passed, 0 failed
```

When you're done: `kind delete cluster --name ckne`.
