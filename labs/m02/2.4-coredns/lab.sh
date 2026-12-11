#!/usr/bin/env bash
# Lab 2.4: Customising CoreDNS. Send one domain (corp.example) to a separate DNS server: a stub domain.
LAB_ID=2.4; LAB_TITLE="Lab 2.4: Customising CoreDNS: stub domains and forwarders"; CLUSTER_PROFILE=plain
source "$(cd "$(dirname "$0")/../../.." && pwd)/lib/lab.sh"
lab_setup(){
  # A stand-in for a company DNS server: its own CoreDNS, answering for corp.example only.
  local COREDNS_IMAGE; COREDNS_IMAGE=$(k -n kube-system get deploy coredns -o jsonpath='{.spec.template.spec.containers[0].image}')
  k create ns corp-dns >/dev/null
  kapply manifests/01-corp-dns.yaml -n corp-dns >/dev/null
  k run client --image=busybox:1.36.1 -- sleep 3600 >/dev/null
  k -n corp-dns rollout status deploy/corp-dns --timeout=120s >/dev/null; k wait --for=condition=Ready pod/client --timeout=120s >/dev/null
  # a Ready pod is not yet a DNS server reachable on its Service IP: wait until it answers (silent)
  local i; for i in $(seq 1 30); do k exec client -- nslookup -timeout=1 app.corp.example "$(corpip)" >/dev/null 2>&1 && break; sleep 2; done
}
corpip(){ k -n corp-dns get svc corp-dns -o jsonpath='{.spec.clusterIP}'; }
step_1(){ title "Before: the cluster's DNS doesn't know corp.example"
  run k exec client -- nslookup -timeout=2 app.corp.example || true
  run k -n corp-dns get svc corp-dns
  run k exec client -- nslookup app.corp.example "$(corpip)"
}
step_2(){ title "CoreDNS's config: the Corefile in ConfigMap coredns"
  run k -n kube-system get cm coredns -o jsonpath='{.data.Corefile}'
}
step_3(){ title "Add a stub domain: send corp.example to the corp DNS server"
  local CORP_DNS_IP; CORP_DNS_IP=$(corpip)   # fills ${CORP_DNS_IP} in files/corp-example.Corefile
  echo "We add this server block to the Corefile (in the exam: kubectl -n kube-system edit cm coredns):"
  render files/corp-example.Corefile
  k -n kube-system get cm coredns -o jsonpath='{.data.Corefile}' > /tmp/ckne-Corefile
  render files/corp-example.Corefile >> /tmp/ckne-Corefile
  runp "kubectl -n kube-system create cm coredns --from-file=Corefile=/tmp/ckne-Corefile --dry-run=client -o yaml | kubectl replace -f -"
  echo "The reload plugin picks up the change by itself; each CoreDNS pod reloads on its own timer. Waiting until every CoreDNS pod answers ..."
  local i ip ok; for i in $(seq 1 60); do ok=1
    for ip in $(k -n kube-system get pods -l k8s-app=kube-dns -o jsonpath='{.items[*].status.podIP}'); do
      k exec client -- nslookup -timeout=2 app.corp.example "$ip" 2>/dev/null | grep -q 10.10.10.42 || ok=0; done
    [ $ok = 1 ] && break; sleep 3; done
  echo "all CoreDNS pods answered after about $((i * 3)) s"
}
step_4(){ title "After: the name resolves through the cluster's DNS, and cluster names still work"
  run k exec client -- nslookup app.corp.example
  run k exec client -- nslookup kubernetes.default.svc.cluster.local
  runp "kubectl -n corp-dns logs deploy/corp-dns | grep app.corp.example | tail -2"
}
step_5(){ title "Forwarders: everything else goes upstream (the forward line in the default block)"
  runp "kubectl -n kube-system get cm coredns -o jsonpath='{.data.Corefile}' | grep -n forward"
}
check_1(){ expect "ConfigMap coredns has a corp.example server block" sh -c "kubectl --context $CTX -n kube-system get cm coredns -o jsonpath='{.data.Corefile}' | grep -q '^corp.example:53'"; }
check_2(){ expect "pod client resolves app.corp.example to 10.10.10.42 through cluster DNS" sh -c "kubectl --context $CTX exec client -- nslookup -timeout=2 app.corp.example | grep -q 10.10.10.42"; }
check_3(){ expect "cluster names still resolve" k exec client -- nslookup -timeout=2 kubernetes.default.svc.cluster.local; }
lab_main "$@"
