#!/usr/bin/env bash
# Lab 4.6: Cilium L7 and deny policies. A CiliumNetworkPolicy that allows by identity and port, then by HTTP method,
# path and header (enforced by Cilium's Envoy), then an explicit ingressDeny that wins over every allow.
LAB_ID=4.6; LAB_TITLE="Lab 4.6: Cilium L7 and deny policies: HTTP rules and explicit deny"; CLUSTER_PROFILE=cilium
source "$(cd "$(dirname "$0")/../../.." && pwd)/lib/lab.sh"
CURL=curlimages/curl:8.11.1
lab_setup(){
  k create ns shop >/dev/null
  kapply manifests/01-api.yaml >/dev/null
  local p; for p in web-1:web web-2:web admin:admin attacker:attacker; do
    k -n shop run "${p%:*}" --image=$CURL --labels="app=${p#*:}" -- sleep 36000 >/dev/null; done
  k -n shop rollout status deploy/api --timeout=180s >/dev/null
  k -n shop wait --for=condition=Ready pod/web-1 pod/web-2 pod/admin pod/attacker --timeout=180s >/dev/null
}
RELAY(){ echo "$(k -n kube-system get svc hubble-relay -o jsonpath='{.spec.clusterIP}'):80"; }
code(){ # pod method path [header]: the HTTP status the pod gets from api (000 = no answer: the packets were dropped)
  k -n shop exec "$1" -- curl -s -o /dev/null -m 3 -w '%{http_code}' -X "$2" ${4:+-H "$4"} "http://api:8080$3" 2>/dev/null; }
table(){ printf '%-10s %-34s %s\n' FROM REQUEST STATUS
  printf '%-10s %-34s %s\n' web-1 "GET /hostname" "$(code web-1 GET /hostname)"
  printf '%-10s %-34s %s\n' web-1 "GET /echo?msg=hi" "$(code web-1 GET '/echo?msg=hi')"
  printf '%-10s %-34s %s\n' web-1 "GET /clientip" "$(code web-1 GET /clientip)"
  printf '%-10s %-34s %s\n' web-1 "POST /echo?msg=hi" "$(code web-1 POST '/echo?msg=hi')"
  printf '%-10s %-34s %s\n' web-2 "GET /hostname" "$(code web-2 GET /hostname)"
  printf '%-10s %-34s %s\n' admin "GET /clientip" "$(code admin GET /clientip)"
  printf '%-10s %-34s %s\n' admin "GET /clientip  X-Team: platform" "$(code admin GET /clientip 'X-Team: platform')"
  printf '%-10s %-34s %s\n' attacker "GET /hostname" "$(code attacker GET /hostname)"; }
settle(){ local i; for i in $(seq 1 20); do "$@" && return 0; sleep 3; done; return 1; }
step_1(){ title "No policy yet: every client may call api, any method, any path"
  run k -n shop get pods -o wide --show-labels
  table
  note "200 = answered. agnhost serves /hostname, /echo, /clientip and more: today anyone in the cluster can call all of them."
}
step_2(){ title "L3/L4: allow only web and admin, on port 8080"
  applyy manifests/02-api-l4.yaml
  settle sh -c "[ \"\$(kubectl --context $CTX -n shop exec attacker -- curl -s -o /dev/null -m 2 -w '%{http_code}' http://api:8080/hostname 2>/dev/null)\" = 000 ]"
  table
  note "attacker gets 000: its packets are dropped, there is no answer at all. web and admin still reach every path: L4 knows ports, not URLs."
}
step_3(){ title "L7: web may only GET /hostname and /echo; admin must send X-Team: platform"
  applyy manifests/03-api-l7.yaml
  settle sh -c "[ \"\$(kubectl --context $CTX -n shop exec web-1 -- curl -s -o /dev/null -m 3 -w '%{http_code}' http://api:8080/clientip 2>/dev/null)\" = 403 ]"
  table
  note "403 = refused by Cilium's Envoy proxy, not by the app. Paths are regular expressions matched against the whole path (/echo.* also covers the query). attacker is still dropped at L3."
  runp "kubectl -n kube-system exec ds/cilium -c cilium-agent -- hubble observe --server $(RELAY) --namespace shop --http-status 403 --last 2"
}
step_4(){ title "Explicit deny: quarantine one web pod; the deny wins over every allow"
  applyy manifests/04-deny-quarantined.yaml
  run k -n shop label pod web-2 quarantine=true
  settle sh -c "[ \"\$(kubectl --context $CTX -n shop exec web-2 -- curl -s -o /dev/null -m 2 -w '%{http_code}' http://api:8080/hostname 2>/dev/null)\" = 000 ]"
  table
  note "web-2 still matches the allow rule for app=web, but ingressDeny is checked first: deny beats allow, whatever order the policies were written in. Deny rules work at L3/L4 only (no HTTP rules)."
  runp "kubectl -n kube-system exec ds/cilium -c cilium-agent -- hubble observe --server $(RELAY) --verdict DROPPED --from-pod shop/web-2 --last 2"
  run k -n shop get cnp
}
check_1(){ expect "attacker gets no answer from api (dropped at L3/L4)" sh -c "[ \"$(code attacker GET /hostname)\" = 000 ]"; }
check_2(){ expect "web-1: GET /hostname 200, GET /clientip 403, POST /echo 403" sh -c "[ '$(code web-1 GET /hostname) $(code web-1 GET /clientip) $(code web-1 POST '/echo?msg=hi')' = '200 403 403' ]"; }
check_3(){ expect "admin: 403 without X-Team: platform, 200 with it" sh -c "[ '$(code admin GET /clientip) $(code admin GET /clientip 'X-Team: platform')' = '403 200' ]"; }
check_4(){ expect "web-2 (quarantine=true) is dropped despite the allow rule for app=web" sh -c "[ \"$(code web-2 GET /hostname)\" = 000 ]"; }
check_5(){ expect "CiliumNetworkPolicy deny-quarantined has an ingressDeny rule" sh -c "kubectl --context $CTX -n shop get cnp deny-quarantined -o jsonpath='{.spec.ingressDeny}' | grep -q quarantine"; }
lab_main "$@"
