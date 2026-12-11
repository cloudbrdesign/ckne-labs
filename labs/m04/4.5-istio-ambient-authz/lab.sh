#!/usr/bin/env bash
# Lab 4.5: Pod-level authentication and authorisation with Istio ambient. ztunnel gives every pod an identity and mTLS,
# PeerAuthentication STRICT refuses plain text, and an AuthorizationPolicy decides which identity may call the service.
LAB_ID=4.5; LAB_TITLE="Lab 4.5: Pod-level authentication and authorisation: Istio ambient mTLS + AuthorizationPolicy"; CLUSTER_PROFILE=full
source "$(cd "$(dirname "$0")/../../.." && pwd)/lib/lab.sh"
AGNHOST=registry.k8s.io/e2e-test-images/agnhost:2.52
NETSHOOT=nicolaka/netshoot:v0.13
SECRET=acct-0042-balance
CLIENTS="bank/frontend bank/intruder legacy/oldapp"
client(){ # ns name serviceaccount
  k -n "$1" create serviceaccount "$3" >/dev/null 2>&1
  k -n "$1" run "$2" --image=busybox:1.36.1 --overrides="{\"spec\":{\"serviceAccountName\":\"$3\",\"nodeName\":\"ckne-worker\"}}" -- sleep 36000 >/dev/null; }
lab_setup(){
  k create ns bank >/dev/null; k create ns legacy >/dev/null
  k -n bank create serviceaccount ledger >/dev/null
  kapply manifests/01-ledger.yaml >/dev/null
  k -n bank expose deployment ledger --port=8080 >/dev/null
  client bank frontend frontend; client bank intruder intruder; client legacy oldapp default
  k run tcpdump --image=$NETSHOOT --overrides='{"spec":{"nodeName":"ckne-worker2","hostNetwork":true}}' -- sleep 36000 >/dev/null
  k -n bank rollout status deploy/ledger --timeout=120s >/dev/null
  k -n bank wait --for=condition=Ready pod/frontend pod/intruder --timeout=120s >/dev/null
  k -n legacy wait --for=condition=Ready pod/oldapp --timeout=120s >/dev/null
  k wait --for=condition=Ready pod/tcpdump --timeout=180s >/dev/null
}
call(){ k -n "${1%/*}" exec "${1#*/}" -- timeout 8 wget -qO- -T 3 "http://ledger.bank:8080/echo?msg=$SECRET" 2>/dev/null; }
matrix(){ local c; printf '%-16s %s\n' CLIENT "-> ledger.bank:8080"
  for c in $CLIENTS; do printf '%-16s %s\n' "$c" "$(call "$c" >/dev/null && echo allowed || echo denied)"; done; }
CAP=$(mktemp)
lip(){ k -n bank get pod -l app=ledger -o jsonpath='{.items[0].status.podIP}'; }   # only ledger's traffic: other pods on ckne-worker2 can get requests on port 8080 too (seen every 10 s in job 174)
capture(){ k exec tcpdump -- sh -c "timeout 8 tcpdump -ni any -A -s0 'host $(lip) and (tcp port 8080 or tcp port 15008)' 2>/dev/null" > "$CAP" &
  sleep 2; local i; for i in 1 2 3; do call bank/frontend >/dev/null; sleep 0.5; done; wait; }
summary(){ printf 'packets to port 8080: %s   to port 15008 (HBONE): %s   lines containing "%s": %s\n' \
  "$(grep -c ' IP .*\.8080: ' "$CAP")" "$(grep -c ' IP .*\.15008: ' "$CAP")" "$SECRET" "$(grep -c "$SECRET" "$CAP")"; }
step_1(){ title "Before the mesh: everyone reaches ledger, in clear text"
  run k get pods -n bank -o wide
  matrix
  printf '%s$ kubectl exec tcpdump -- tcpdump -ni any -A "host %s and (tcp port 8080 or tcp port 15008)"   %s# on ckne-worker2, ledger'"'"'s pod IP, while frontend calls ledger\n' "$Y" "$(lip)" "$N"
  capture; grep -m1 "$SECRET" "$CAP" | cut -c1-110; summary
}
enrolled(){ local p; p=$(k -n bank get pods -o jsonpath='{range .items[*]}{.metadata.annotations.ambient\.istio\.io/redirection}{"\n"}{end}')
  [ -n "$p" ] && ! echo "$p" | grep -qv '^enabled$'; }
step_2(){ title "Join the mesh: one namespace label, and ztunnel carries the traffic over mTLS"
  run k label namespace bank istio.io/dataplane-mode=ambient
  # istio-cni enrolls each pod on its own, a few seconds after the label: wait until every pod in bank is redirected
  # and a call goes through, so the capture below only sees mesh traffic
  local i; for i in $(seq 1 60); do enrolled && break; sleep 2; done
  for i in $(seq 1 10); do call bank/frontend >/dev/null && break; sleep 1; done; sleep 2
  runp "kubectl -n bank get pods -o custom-columns='NAME:.metadata.name,NODE:.spec.nodeName,REDIRECTION:.metadata.annotations.ambient\\.istio\\.io/redirection'"
  note "istio-cni marks a pod with ambient.istio.io/redirection=enabled once it has sent the pod's traffic to ztunnel. Until then the pod still talks plain TCP."
  printf '%s$ kubectl exec tcpdump -- tcpdump -ni any -A "host %s and (tcp port 8080 or tcp port 15008)"%s\n' "$Y" "$(lip)" "$N"
  capture; grep -m2 ' IP .*\.15008: ' "$CAP" | cut -c1-110; summary
  local zt; zt=$(k -n istio-system get pod -l app=ztunnel --field-selector spec.nodeName=ckne-worker2 -o name)
  runp "kubectl -n istio-system logs $zt --since=2m | grep 'connection complete' | grep -o 'src.identity=\"[^\"]*\"\|dst.identity=\"[^\"]*\"' | sort -u"
  matrix
  note "Every pod in bank now has an identity (its service account) and talks over mTLS. The default is PERMISSIVE: plain text from outside the mesh still gets in."
}
step_3(){ title "PeerAuthentication STRICT: only mTLS is accepted in bank"
  applyy manifests/02-strict.yaml
  sleep 5; matrix
  note "oldapp is outside the mesh: it can't present an identity, so ledger's ztunnel refuses it."
}
step_4(){ title "AuthorizationPolicy: only the frontend identity may call ledger"
  applyy manifests/03-ledger-allow-frontend.yaml
  sleep 5; matrix
  note "Same namespace, same network, but intruder runs as a different service account, so it's denied."
}
step_5(){ title "How it fails: an HTTP rule that ztunnel can't evaluate denies everyone"
  applyy manifests/04-ledger-allow-frontend.yaml
  sleep 5; matrix
  note "methods is an L7 attribute. ztunnel works at L4, skips the rule, and an ALLOW policy with no matching rule denies. L7 rules need a waypoint."
  applyy manifests/05-ledger-allow-frontend.yaml
  sleep 5; matrix
}
post(){ k -n bank exec frontend -- timeout 8 wget -qO- -T 3 --post-data=x "http://ledger.bank:8080/echo?msg=post" 2>&1 | head -1; }
waypoint_ready(){ k -n bank get gateway waypoint -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}' 2>/dev/null | grep -q True; }
step_6(){ title "A waypoint enforces the L7 rule: frontend may only GET"
  applyy manifests/06-waypoint.yaml
  local i; for i in $(seq 1 60); do waypoint_ready && break; sleep 3; done
  k -n bank rollout status deploy/waypoint --timeout=180s >/dev/null 2>&1
  run k -n bank label service ledger istio.io/use-waypoint=waypoint
  run k -n bank get gateway waypoint
  note "Traffic to the Service ledger now goes through the waypoint, an Envoy that sees HTTP. ledger's ztunnel sees the waypoint's identity, not frontend's: the L4 policy moves to the waypoint."
  run k -n bank delete authorizationpolicy ledger-allow-frontend
  applyy manifests/07-ledger-l7.yaml
  for i in $(seq 1 20); do [ -n "$(call bank/frontend)" ] && post | grep -q 403 && break; sleep 3; done
  matrix
  runp "kubectl -n bank exec frontend -- wget -qO- -T 3 --post-data=x 'http://ledger.bank:8080/echo?msg=post' 2>&1 | head -1"
  note "ledger-get-only (targetRefs: the Service) runs in the waypoint: GET from frontend passes, POST gets 403. ledger-via-waypoint (selector) runs in ztunnel: only the waypoint may connect, so nobody skips the waypoint."
}
check_1(){ expect "namespace bank is in the ambient mesh" sh -c "kubectl --context $CTX get ns bank -o jsonpath='{.metadata.labels.istio\.io/dataplane-mode}' | grep -q ambient"; }
check_2(){ expect "frontend (sa frontend) reaches ledger" sh -c "kubectl --context $CTX -n bank exec frontend -- wget -qO- -T 3 http://ledger.bank:8080/hostname"; }
check_3(){ expect "intruder (sa intruder) is denied" sh -c "! kubectl --context $CTX -n bank exec intruder -- wget -qO- -T 3 http://ledger.bank:8080/hostname"; }
check_4(){ expect "oldapp (outside the mesh) is denied" sh -c "! kubectl --context $CTX -n legacy exec oldapp -- wget -qO- -T 3 http://ledger.bank:8080/hostname"; }
check_5(){ capture; expect "frontend's request is not visible in clear text on ckne-worker2 (HBONE only, 0 packets to port 8080)" sh -c "grep -q '15008' '$CAP' && ! grep -q '$SECRET' '$CAP' && ! grep -q ' IP .*\.8080: ' '$CAP'"; }
c6(){ waypoint_ready && [ "$(k -n bank get svc ledger -o jsonpath='{.metadata.labels.istio\.io/use-waypoint}')" = waypoint ]; }
check_6(){ expect "the bank waypoint is Programmed and Service ledger uses it" c6; }
check_7(){ expect "frontend's GET is allowed, its POST is refused by the waypoint (403)" sh -c "kubectl --context $CTX -n bank exec frontend -- wget -qO- -T 3 'http://ledger.bank:8080/echo?msg=get' && kubectl --context $CTX -n bank exec frontend -- timeout 8 wget -qO- -T 3 --post-data=x 'http://ledger.bank:8080/echo?msg=post' 2>&1 | grep -q 403"; }
lab_main "$@"
