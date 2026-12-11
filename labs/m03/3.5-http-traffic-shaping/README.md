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

PENDING
