#!/usr/bin/env bash
# Lab 3.5: HTTP traffic shaping with Gateway API. One HTTPRoute grows step by step: a weighted canary, a header match
# for testers, a path rewrite with an added header; a second route redirects an old hostname to HTTPS.
LAB_ID=3.5; LAB_TITLE="Lab 3.5: HTTP traffic shaping: canary weights, header matches, redirects and rewrites"; CLUSTER_PROFILE=cilium
source "$(cd "$(dirname "$0")/../../.." && pwd)/lib/lab.sh"
AGNHOST=registry.k8s.io/e2e-test-images/agnhost:2.52
CURL=curlimages/curl:8.11.1
HOST=shop.ckne.test
lab_setup(){
  local v; for v in v1 v2; do
    k create deployment echo-$v --image=$AGNHOST -- /agnhost netexec --http-port=8080 >/dev/null
    k expose deployment echo-$v --port=80 --target-port=8080 >/dev/null
  done
  # Gateways get a LoadBalancer address: a small pool from kind's Docker network (lab 3.1 explains LB IPAM)
  local PRE; PRE=$(docker network inspect kind -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' | tr ' ' '\n' | grep -m1 '\.' | cut -d. -f1-2)
  kapply manifests/01-lab-pool.yaml >/dev/null || echo "could not create the LB IP pool"
  k run client --image=$CURL -- sleep 36000 >/dev/null
  k rollout status deploy/echo-v1 --timeout=120s >/dev/null; k rollout status deploy/echo-v2 --timeout=120s >/dev/null
  k wait --for=condition=Ready pod/client --timeout=120s >/dev/null
}
gwaddr(){ k get gateway web -o jsonpath='{.status.addresses[0].value}'; }
# hits N [curl options...]: N requests to http://shop.ckne.test/hostname through the Gateway, counted by version
hits(){ local n=$1 a; shift; a=$(gwaddr)
  k exec client -- sh -c "for i in \$(seq 1 $n); do curl -s -m 3 -H 'Host: $HOST' $* http://$a/hostname; echo; done" | grep . | sed 's/-[a-z0-9]*-[a-z0-9]*$//' | sort | uniq -c; }
settle(){ local i; for i in $(seq 1 20); do "$@" >/dev/null 2>&1 && return 0; sleep 3; done; return 1; }   # wait until Envoy has the new route
has_v2(){ hits 20 | grep -q echo-v2; }
step_1(){ title "A Gateway, and two versions of one app behind it"
  applyy manifests/02-gateway.yaml
  run k wait --for=condition=Programmed gateway/web --timeout=180s
  run k get gateway web
  run k get pods -l 'app in (echo-v1,echo-v2)' -o wide
}
step_2(){ title "Weighted canary: 90% of requests to v1, 10% to the new v2"
  applyy manifests/03-shop.yaml
  settle has_v2
  printf '%s$ kubectl exec client -- curl -s -H "Host: %s" http://%s/hostname   %s# x100\n' "$Y" "$HOST" "$(gwaddr)" "$N"; hits 100
  note "Weights are relative: 90 and 10 out of 100. Each request picks a backend at random by weight, so the counts are close to 90/10, not exact."
}
step_3(){ title "v2 looks healthy: shift the weights to 50/50"
  applyy manifests/04-shop.yaml
  sleep 4
  printf '%s$ kubectl exec client -- curl -s -H "Host: %s" http://%s/hostname   %s# x100\n' "$Y" "$HOST" "$(gwaddr)" "$N"; hits 100
  note "A rollout is a series of edits to one number. Weight 0 sends nothing to a backend but keeps it in the route, ready to roll back."
}
v2_only(){ [ "$(hits 10 -H "'x-canary: always'")" = "     10 echo-v2" ]; }
step_4(){ title "Header match: testers who send x-canary: always get v2, every time"
  applyy manifests/05-shop.yaml
  settle v2_only
  printf '%s$ kubectl exec client -- curl -s -H "Host: %s" -H "x-canary: always" http://%s/hostname   %s# x20\n' "$Y" "$HOST" "$(gwaddr)" "$N"; hits 20 -H "'x-canary: always'"
  printf '%s$ kubectl exec client -- curl -s -H "Host: %s" http://%s/hostname   %s# x20, no header\n' "$Y" "$HOST" "$(gwaddr)" "$N"; hits 20
  note "A rule with a match is more specific than the catch-all rule, so it wins for requests that carry the header; everyone else still gets the 50/50 split."
}
redirect(){ k exec client -- curl -s -o /dev/null -m 3 -w '%{http_code} %{redirect_url}\n' -H 'Host: old.ckne.test' "http://$(gwaddr)/cart?id=7"; }
redirect_ok(){ [ "$(redirect | sed 's#^\(301 https://[^/:]*\):443/#\1/#')" = '301 https://shop.ckne.test/cart?id=7' ]; }  # https://host:443/ is the same URL as https://host/
step_5(){ title "Redirect: the old hostname sends clients to https://shop.ckne.test with a 301"
  applyy manifests/06-old-redirect.yaml
  settle redirect_ok
  runp "kubectl exec client -- curl -s -o /dev/null -w '%{http_code} %{redirect_url}\\n' -H 'Host: old.ckne.test' http://$(gwaddr)/cart?id=7"
  note "The Gateway answers by itself, without calling any backend: status 301 and a Location header. Path and query are kept; scheme and hostname are replaced."
  note "Cilium's Envoy writes the port into the Location header (https://shop.ckne.test:443/...). Port 443 is the default for https, so browsers treat it as the same URL as https://shop.ckne.test/...; other gateways may leave the :443 out."
}
store(){ k exec client -- curl -s -m 3 -H "Host: $HOST" "http://$(gwaddr)/store$1"; }
store_ok(){ [ "$(store /hostname | cut -d- -f1-2)" = echo-v1 ] && [ "$(store '/header?key=X-Route')" = store ]; }
step_6(){ title "Rewrite: /store/... reaches the app as /..., with a header added on the way"
  applyy manifests/07-shop.yaml
  settle store_ok
  runp "kubectl exec client -- curl -s -H 'Host: $HOST' http://$(gwaddr)/store/hostname; echo"
  runp "kubectl exec client -- curl -s -H 'Host: $HOST' 'http://$(gwaddr)/store/header?key=X-Route'; echo"
  runp "kubectl get httproute shop -o jsonpath='{range .status.parents[0].conditions[*]}{.type}={.status} {end}{\"\\n\"}'"
  note "The app only knows /hostname and /header: URLRewrite swapped the /store prefix for /, and RequestHeaderModifier set X-Route: store before the request left the Gateway."
}
CTXQ="kubectl --context $CTX"
check_1(){ expect "Gateway web is Programmed" sh -c "[ \"\$($CTXQ get gateway web -o jsonpath='{.status.conditions[?(@.type==\"Programmed\")].status}')\" = True ]"; }
check_2(){ expect "HTTPRoutes shop and old are Accepted" sh -c "for r in shop old; do [ \"\$($CTXQ get httproute \$r -o jsonpath='{.status.parents[0].conditions[?(@.type==\"Accepted\")].status}')\" = True ] || exit 1; done"; }
both(){ local o; o=$(hits 40); echo "$o" | grep -q echo-v1 && echo "$o" | grep -q echo-v2; }
check_3(){ expect "requests without a header reach both echo-v1 and echo-v2" both; }
check_4(){ expect "x-canary: always reaches echo-v2 every time (10 of 10)" v2_only; }
check_5(){ expect "old.ckne.test answers 301 to https://shop.ckne.test/cart?id=7" redirect_ok; }
check_6(){ expect "/store/hostname reaches echo-v1 with the header X-Route: store" store_ok; }
lab_main "$@"
