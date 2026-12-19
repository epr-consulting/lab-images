#!/bin/bash
# Three-node smoke of the lab-kubernetes-node image on a Kubernetes cluster that has
# the Sysbox runtime (RuntimeClass sysbox-runc): the target the image is built for.
# One control-plane Pod and two worker Pods run the image; the script
#   1. boots the control plane and waits for a Ready node (time to Ready),
#   2. joins both workers (mls-join-info, mls-join-worker) and waits for three
#      Ready nodes (time to three nodes, against the 120 s target of
#      epr-consulting/workspace#71),
#   3. runs a workload that spreads over the workers,
#   4. runs kube-bench on every node,
#   5. upgrades the control plane and then the workers to the staged version,
# and writes the result as Markdown. It changes only its own namespace, which it
# deletes at the end (KEEP=1 keeps it). Exit status: 0 every phase passed,
# 1 a phase failed, 2 bad usage or an unreachable cluster.
#
#   IMAGE=ghcr.io/epr-consulting/lab-kubernetes-node@sha256:... \
#     ./three-node-smoke.sh [result.md]
#
# Environment: IMAGE (required; pin a digest), CNI (flannel|cilium, default
# flannel), RUNTIME_CLASS (default sysbox-runc), NODE_SELECTOR (a key=value label of
# the Sysbox node pool, optional), NAMESPACE (default mls-three-node-smoke),
# TARGET_SECONDS (default 120), KEEP (1 to keep the namespace), KUBECONTEXT.
#
# This needs a real Sysbox node: it was written against the image's contract and
# has not been run in CI, which cannot provide one.
set -uo pipefail

image=${IMAGE:?set IMAGE to the lab-kubernetes-node image, by digest}
cni=${CNI:-flannel}
runtime_class=${RUNTIME_CLASS:-sysbox-runc}
ns=${NAMESPACE:-mls-three-node-smoke}
target=${TARGET_SECONDS:-120}
result=${1:-three-node-smoke-result.md}
[[ $cni == flannel || $cni == cilium ]] || { echo "CNI must be flannel or cilium, not $cni" >&2; exit 2; }
k=(kubectl)
[[ -n ${KUBECONTEXT:-} ]] && k+=(--context "$KUBECONTEXT")
"${k[@]}" version --request-timeout=10s > /dev/null 2>&1 || { echo 'the cluster is not reachable with kubectl' >&2; exit 2; }
"${k[@]}" get runtimeclass "$runtime_class" > /dev/null 2>&1 || { echo "RuntimeClass $runtime_class does not exist: this needs Sysbox" >&2; exit 2; }

nodes=(cp w1 w2)
declare -A phase_status phase_seconds phase_note
failed=0
log() { echo "[$(date +%T)] $*" >&2; }
start=$SECONDS
now() { echo $((SECONDS - start)); }

cleanup() {
  [[ ${KEEP:-0} == 1 ]] && { log "keeping namespace $ns"; return; }
  "${k[@]}" delete namespace "$ns" --wait=false > /dev/null 2>&1 || true
}
trap cleanup EXIT

# in_pod <name> <command...>: run a command in a node's Pod.
in_pod() { local pod=$1; shift; "${k[@]}" --namespace "$ns" exec "mls-$pod" -- "$@"; }

# phase <name> <command...>: run, record its status and its time, remember a failure.
phase() {
  local name=$1 t0 out; shift
  t0=$SECONDS
  log "phase $name"
  if out=$("$@" 2>&1); then
    phase_status[$name]=PASS
  else
    phase_status[$name]=FAIL
    failed=1
  fi
  phase_seconds[$name]=$((SECONDS - t0))
  phase_note[$name]=$(tail -n 3 <<< "$out" | tr '\n|' '  ')
  log "phase $name: ${phase_status[$name]} (${phase_seconds[$name]} s)"
  [[ ${phase_status[$name]} == PASS ]]
}

manifests() {
  local selector=''
  [[ -n ${NODE_SELECTOR:-} ]] && selector=$'\n  nodeSelector:\n    '"${NODE_SELECTOR%%=*}: \"${NODE_SELECTOR#*=}\""
  cat << MANIFEST
apiVersion: v1
kind: Namespace
metadata:
  name: $ns
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: mls-node-config
  namespace: $ns
data:
  cni: "$cni"
  control-plane: "control-plane"
  worker: "worker"
MANIFEST
  for pod in "${nodes[@]}"; do
    role=control-plane; [[ $pod == cp ]] || role=worker
    cat << MANIFEST
---
apiVersion: v1
kind: Pod
metadata:
  name: mls-$pod
  namespace: $ns
  labels: {app: mls-three-node-smoke, node: $pod}
spec:
  runtimeClassName: $runtime_class
  hostUsers: false
  automountServiceAccountToken: false
  restartPolicy: Never$selector
  tolerations:
    - {key: mylabskills.io/dedicated, operator: Equal, value: lab, effect: NoSchedule}
  containers:
    - name: node
      image: $image
      imagePullPolicy: IfNotPresent
      volumeMounts:
        - {name: config, mountPath: /etc/mls/cni, subPath: cni}
        - {name: config, mountPath: /etc/mls/role, subPath: $role}
  volumes:
    - name: config
      configMap:
        name: mls-node-config
MANIFEST
  done
}

boot_control_plane() {
  manifests | "${k[@]}" apply -f - || return 1
  "${k[@]}" --namespace "$ns" wait --for=condition=Ready pod/mls-cp pod/mls-w1 pod/mls-w2 --timeout=300s || return 1
  in_pod cp mls-wait-cluster 300
}

join_workers() {
  local info pod
  info=$(in_pod cp mls-join-info) || return 1
  for pod in w1 w2; do
    # shellcheck disable=SC2086
    in_pod "$pod" mls-join-worker $info || return 1
  done
  in_pod cp kubernetes-node-smoke nodes 3
}

workload() {
  local pod_node
  in_pod cp env KUBECONFIG=/root/.kube/config kubectl create deployment mls-spread --image=registry.k8s.io/pause:3.10.1 --replicas=4 || return 1
  in_pod cp env KUBECONFIG=/root/.kube/config kubectl set resources deployment mls-spread --requests=cpu=10m || return 1
  in_pod cp env KUBECONFIG=/root/.kube/config kubectl rollout status deployment/mls-spread --timeout=180s || return 1
  pod_node=$(in_pod cp env KUBECONFIG=/root/.kube/config kubectl get pods -l app=mls-spread -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | wc -l)
  echo "pods run on $pod_node nodes"
  [[ $pod_node -ge 2 ]] || return 1
  in_pod cp env KUBECONFIG=/root/.kube/config kubectl delete deployment mls-spread --wait=true
}

bench_all() {
  local pod
  for pod in "${nodes[@]}"; do
    in_pod "$pod" kubernetes-node-smoke kube-bench || return 1
  done
}

upgrade_all() {
  local pod kc=(env KUBECONFIG=/root/.kube/config kubectl) upgrade_version
  upgrade_version=$(in_pod cp bash -c '. /etc/mls/node.env; echo $K8S_UPGRADE_VERSION') || return 1
  in_pod cp kubernetes-node-smoke upgrade-control-plane || return 1
  for pod in w1 w2; do
    local node
    node=$(in_pod "$pod" hostname) || return 1
    in_pod cp "${kc[@]}" drain "$node" --ignore-daemonsets --delete-emptydir-data --timeout=180s || return 1
    in_pod "$pod" kubernetes-node-smoke upgrade-node || return 1
    in_pod cp "${kc[@]}" uncordon "$node" || return 1
  done
  in_pod cp kubernetes-node-smoke nodes 3 "$upgrade_version"
}

summary() {
  local name
  {
    echo '# Three-node smoke: lab-kubernetes-node'
    echo
    echo "- Image: \`$image\`"
    echo "- Pod network: $cni; runtime class: $runtime_class"
    echo "- Cluster: $("${k[@]}" config current-context 2> /dev/null || echo unknown)"
    echo "- Run: $(date -u +%FT%TZ)"
    echo
    echo '| Phase | Result | Seconds | Last output |'
    echo '| --- | --- | --- | --- |'
    for name in boot join workload kube-bench upgrade; do
      echo "| $name | ${phase_status[$name]:-NOT RUN} | ${phase_seconds[$name]:-} | ${phase_note[$name]:-} |"
    done
    echo
    echo "- Time from applying the Pods to three Ready nodes: ${total_ready:-n/a} s (target $target s): ${ready_verdict:-not measured}"
    echo
    echo 'Measured by this script from the client, so it includes the Pod start and the image pull on a cold node;'
    echo 'epr-consulting/workspace#71 records the figure that the platform measures.'
  } > "$result"
  cat "$result"
}

log "namespace $ns, image $image, cni $cni"
t_apply=$SECONDS
phase boot boot_control_plane && phase join join_workers
if [[ ${phase_status[join]:-} == PASS ]]; then
  total_ready=$((SECONDS - t_apply))
  [[ $total_ready -le $target ]] && ready_verdict=MET || ready_verdict=MISSED
  phase workload workload
  phase kube-bench bench_all
  phase upgrade upgrade_all
fi
summary
exit $failed
