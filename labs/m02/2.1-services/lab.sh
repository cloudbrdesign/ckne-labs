#!/usr/bin/env bash
# Lab 2.1: L4 Services. One set of pods behind ClusterIP, NodePort, LoadBalancer, ExternalName and headless Services.
LAB_ID=2.1; LAB_TITLE="Lab 2.1: L4 Services: ClusterIP, NodePort, LoadBalancer, ExternalName"; CLUSTER_PROFILE=plain
source "$(cd "$(dirname "$0")/../../.." && pwd)/lib/lab.sh"
AGNHOST=registry.k8s.io/e2e-test-images/agnhost:2.52
lab_setup(){
  k create deployment web --image=$AGNHOST --replicas=2 -- /agnhost netexec --http-port=8080 >/dev/null
  k run client --image=busybox:1.36.1 -- sleep 3600 >/dev/null
  k rollout status deploy/web --timeout=120s >/dev/null; k wait --for=condition=Ready pod/client --timeout=120s >/dev/null
}
nodeip(){ k get node "$1" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}'; }
nodeport(){ k get svc "$1" -o jsonpath='{.spec.ports[0].nodePort}'; }
step_1(){ title "ClusterIP: a stable virtual IP and name, reachable inside the cluster"
  run k expose deployment web --name=web --port=80 --target-port=8080
  run k get svc web -o wide
  run k get endpointslices -l kubernetes.io/service-name=web
  run k exec client -- wget -qO- -T 3 http://web/hostname; echo
  run k exec client -- wget -qO- -T 3 http://web.default.svc.cluster.local/hostname; echo
}
step_2(){ title "NodePort: the same Service, also open on a port of every node"
  run k expose deployment web --name=web-np --type=NodePort --port=80 --target-port=8080
  run k get svc web-np
  local p; p=$(nodeport web-np); sleep 3   # give kube-proxy a moment to program the new port
  echo "from outside the pod network (the control-plane node itself), call each worker's IP on port $p:"
  for n in ckne-worker ckne-worker2; do run docker exec ckne-control-plane curl -s -m 3 "http://$(nodeip $n):$p/hostname"; echo; done
}
step_3(){ title "LoadBalancer: asks for an external load balancer; with none installed, it stays pending"
  run k expose deployment web --name=web-lb --type=LoadBalancer --port=80 --target-port=8080
  sleep 5
  run k get svc web-lb
  echo "EXTERNAL-IP is <pending>: kind has no load-balancer controller (module 3 adds one). It still got a ClusterIP and a NodePort:"
  run docker exec ckne-control-plane curl -s -m 3 "http://$(nodeip ckne-worker):$(nodeport web-lb)/hostname"; echo
}
step_4(){ title "ExternalName: a DNS alias (CNAME), no proxying and no endpoints"
  run k create service externalname web-alias --external-name=web.default.svc.cluster.local
  run k get svc web-alias
  run k exec client -- nslookup web-alias.default.svc.cluster.local
}
step_5(){ title "Headless (clusterIP: None): DNS returns the pod IPs themselves"
  run k expose deployment web --name=web-headless --cluster-ip=None --port=80 --target-port=8080
  run k get svc web-headless
  run k exec client -- nslookup web-headless.default.svc.cluster.local
  run k get pods -l app=web -o wide
}
hits(){ k exec "$1" -- sh -c "for i in \$(seq 1 ${3:-10}); do wget -qO- -T 2 http://$2/hostname; echo; done" 2>/dev/null | grep . | sort | uniq -c; }
step_6(){ title "internalTrafficPolicy Local: a pod only reaches the endpoints on its own node"
  run k get pods -l app=web -o wide
  local NEAR; NEAR=$(k get pods -l app=web -o jsonpath='{.items[0].spec.nodeName}')
  k delete pod near far --ignore-not-found --wait=true >/dev/null 2>&1
  run k run near --image=busybox:1.36.1 --overrides="{\"spec\":{\"nodeName\":\"$NEAR\"}}" -- sleep 3600
  run k run far --image=busybox:1.36.1 --overrides='{"spec":{"nodeName":"ckne-control-plane"}}' -- sleep 3600
  k wait --for=condition=Ready pod/near pod/far --timeout=120s >/dev/null
  applyy manifests/01-web-local.yaml
  sleep 3
  echo "10 requests to web-local from near (on $NEAR), counted by the pod that answered:"; hits near web-local
  echo "the same from near to web (Cluster, the default):"; hits near web
  runp "kubectl exec far -- wget -qO- -T 3 http://web-local/hostname || echo '(no answer: no web pod on ckne-control-plane)'"
  note "Local keeps traffic on the node (no extra hop), but a node with no ready endpoint drops it: there is no fallback."
}
step_7(){ title "sessionAffinity ClientIP: every request from one client goes to the same pod"
  echo "20 requests from client to web (no affinity):"; hits client web 20
  applyy manifests/02-web-sticky.yaml
  sleep 3
  echo "20 requests from client to web-sticky:"; hits client web-sticky 20
  run k get svc web-sticky -o jsonpath='{.spec.sessionAffinity} {.spec.sessionAffinityConfig.clientIP.timeoutSeconds}s{"\n"}'
  note "kube-proxy remembers which pod each client IP used, for timeoutSeconds after its last request. Affinity is by source IP, so clients behind one NAT address all stick to the same pod."
}
check_1(){ expect "Service web is a ClusterIP Service on port 80" sh -c "[ \"\$(kubectl --context $CTX get svc web -o jsonpath='{.spec.type} {.spec.ports[0].port}')\" = 'ClusterIP 80' ]"; }
check_2(){ expect "pod client reaches web by name" k exec client -- wget -qO- -T 3 http://web/hostname; }
check_3(){ expect "web-np answers on a worker node's IP and NodePort" sh -c "docker exec ckne-control-plane curl -sf -m 3 http://$(nodeip ckne-worker2):$(nodeport web-np 2>/dev/null)/hostname"; }
check_4(){ expect "web-lb is type LoadBalancer and has a NodePort" sh -c "[ \"\$(kubectl --context $CTX get svc web-lb -o jsonpath='{.spec.type}')\" = LoadBalancer ] && [ -n \"\$(kubectl --context $CTX get svc web-lb -o jsonpath='{.spec.ports[0].nodePort}')\" ]"; }
check_5(){ expect "web-alias resolves as a CNAME to web.default.svc.cluster.local" sh -c "kubectl --context $CTX exec client -- nslookup web-alias.default.svc.cluster.local | grep -q 'canonical name = web.default.svc.cluster.local'"; }
check_6(){ expect "web-headless has no ClusterIP and DNS returns 2 pod IPs" sh -c "[ \"\$(kubectl --context $CTX get svc web-headless -o jsonpath='{.spec.clusterIP}')\" = None ] && [ \$(kubectl --context $CTX exec client -- nslookup web-headless.default.svc.cluster.local | grep -c '^Address: 10\.244\.') -ge 2 ]"; }
check_7(){ expect "web-local is internalTrafficPolicy Local and near only reaches the web pod on its node" sh -c "[ \"\$(kubectl --context $CTX get svc web-local -o jsonpath='{.spec.internalTrafficPolicy}')\" = Local ] && n=\$(kubectl --context $CTX get pod near -o jsonpath='{.spec.nodeName}') && for i in 1 2 3 4 5 6; do h=\$(kubectl --context $CTX exec near -- wget -qO- -T 2 http://web-local/hostname) || exit 1; [ \"\$(kubectl --context $CTX get pod \$h -o jsonpath='{.spec.nodeName}')\" = \$n ] || exit 1; done"; }
check_8(){ expect "far (a node with no web pod) gets no answer from web-local" sh -c "! kubectl --context $CTX exec far -- wget -qO- -T 2 http://web-local/hostname"; }
check_9(){ expect "web-sticky has sessionAffinity ClientIP and 10 requests from client reach one pod" sh -c "[ \"\$(kubectl --context $CTX get svc web-sticky -o jsonpath='{.spec.sessionAffinity}')\" = ClientIP ] && [ \$(kubectl --context $CTX exec client -- sh -c 'for i in 1 2 3 4 5 6 7 8 9 10; do wget -qO- -T 2 http://web-sticky/hostname; echo; done' | grep . | sort -u | wc -l) = 1 ]"; }
lab_main "$@"
