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

PENDING
