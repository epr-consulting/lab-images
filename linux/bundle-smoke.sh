#!/usr/bin/env bash
# Component parser/ownership proof using mocked CRI, not runtime qualification.
set -euo pipefail
umask 022
image=${1:?usage: bundle-smoke.sh IMAGE}
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
chmod 0755 "$fixture"
mkdir "$fixture/bundle" "$fixture/fixtures"

cat > "$fixture/crictl" <<'SH'
#!/bin/sh
set -eu
# execve must replace caller-supplied runtime/proxy/configuration environment.
test "${MLS_RUNTIME_PARENT_CANARY-unset}" = unset
test "${CONTAINER_RUNTIME_ENDPOINT-unset}" = unset
test "${CRI_CONFIG_FILE-unset}" = unset
test "${HTTP_PROXY-unset}" = unset
test "$HOME" = /nonexistent
test "$PATH" = /usr/local/bin:/usr/bin:/bin
test "$LANG" = C
test "$LC_ALL" = C
test "$1" = --runtime-endpoint
test "$2" = unix:///runtime.sock
test "$3" = --timeout
test "$4" = 2s
shift 4
printf '%s\n' raw-runtime-stderr-canary >&2
case "$1" in
    inspect)
        test "$#" = 4
        test "$2" = -o
        test "$3" = json
        test "${#4}" = 64
        case "$4" in *[!0-9a-f]*) exit 91 ;; esac
        cat /fixtures/inspect.json
        ;;
    pods)
        test "$#" = 3
        test "$2" = -o
        test "$3" = json
        cat /fixtures/pods.json
        ;;
    ps)
        test "$#" = 4
        test "$2" = -a
        test "$3" = -o
        test "$4" = json
        cat /fixtures/containers.json
        ;;
    *) exit 91 ;;
esac
SH
chmod 0755 "$fixture/crictl"

prepare() {
    python3 - "$fixture" "$1" <<'PY'
import copy
import json
import os
from pathlib import Path
import shutil
import sys

base, case = Path(sys.argv[1]), sys.argv[2]
cid, sandbox = "a" * 64, "b" * 64
proc_dir, data = base / "bundle", base / "fixtures"
shutil.rmtree(proc_dir)
proc_dir.mkdir(mode=0o755)
# The real proc stat comm field may contain spaces and closing parentheses.
(proc_dir / "stat").write_text("2323 (kata shim (worker) ) S 1 2 3 4\n")
# /machine represents only the selected shim's /proc/PID directory. The
# container bundle is reached through that process's root/mount namespace.
bundle_dir = proc_dir / "root/run/k3s/containerd/io.containerd.runtime.v2.task/k8s.io" / cid
bundle_dir.mkdir(mode=0o755, parents=True)
root = bundle_dir / "rootfs"
root.mkdir(mode=0o755)
for name in ["etc", "proc", "dev", "sys", "run", "covered", "covered-neighbor"]:
    (root / name).mkdir(mode=0o755)
(root / "etc/config").write_text("saved-state")
(root / "covered/secret").write_text("covered-baseline")
(root / "covered-neighbor/secret").write_text("neighbor-state")
(root / "config-link").symlink_to("/etc/config")
(root / "image-alias").symlink_to("/covered")
os.chmod(root / "etc/config", 0o644)

ns, pod = "vlab-host-0123456789ab", "machine-0123456789ab"
uid, other_uid = "01234567-89ab-4cde-8fab-0123456789ab", "01234567-89ab-4cde-8fab-0123456789ac"
annotations = {
    "io.kubernetes.cri.container-type": "container",
    "io.kubernetes.cri.container-name": "machine",
    "io.kubernetes.cri.sandbox-namespace": ns,
    "io.kubernetes.cri.sandbox-name": pod,
    "io.kubernetes.cri.sandbox-uid": uid,
    "io.kubernetes.cri.sandbox-id": sandbox,
}
labels = {"io.kubernetes.pod.namespace": ns, "io.kubernetes.pod.name": pod,
          "io.kubernetes.pod.uid": uid}
bundle = {"root": {"path": "rootfs"}, "annotations": copy.deepcopy(annotations),
          "mounts": [{"destination": p, "type": t} for p, t in
                     [("/proc", "proc"), ("/dev", "tmpfs"), ("/sys", "sysfs"), ("/run", "tmpfs")]]}
inspect = {"status": {"id": cid, "state": "CONTAINER_RUNNING",
                       "metadata": {"name": "machine", "attempt": 0}, "labels": labels,
                       "annotations": {"unrelated": "runtime-secret-canary"}},
           "info": {"runtimeType": "io.containerd.kata-qemu-runtime-rs.v2", "pid": 2323,
                    "sandboxID": sandbox, "runtimeSpec": copy.deepcopy(bundle)}}
pods = {"items": []}
containers = {"containers": []}
sandbox_item = {"id": sandbox, "state": "SANDBOX_NOTREADY",
                "metadata": {"namespace": ns, "name": pod, "uid": uid, "attempt": 0}}
container_item = {"id": cid, "state": "CONTAINER_EXITED", "podSandboxId": sandbox,
                  "metadata": {"name": "machine", "attempt": 0}, "labels": copy.deepcopy(labels)}

if case == "baseline":
    pass
elif case == "inspect-cid":
    inspect["status"]["id"] = "c" * 64
elif case == "inspect-uid":
    inspect["status"]["labels"]["io.kubernetes.pod.uid"] = other_uid
elif case == "inspect-runtime":
    inspect["info"]["runtimeType"] = "io.containerd.runc.v2"
elif case == "inspect-stopped":
    inspect["status"]["state"] = "CONTAINER_EXITED"
elif case == "inspect-state-type":
    inspect["status"]["state"] = 1
elif case == "inspect-pid-zero":
    inspect["info"]["pid"] = 0
elif case == "inspect-pid-overflow":
    inspect["info"]["pid"] = 4194305
elif case == "inspect-pid-type":
    inspect["info"]["pid"] = "2323"
elif case == "inspect-type":
    inspect["info"]["runtimeSpec"]["annotations"]["io.kubernetes.cri.container-type"] = "sandbox"
elif case == "inspect-annotation-uid":
    inspect["info"]["runtimeSpec"]["annotations"]["io.kubernetes.cri.sandbox-uid"] = other_uid
elif case == "inspect-sandbox":
    inspect["info"]["sandboxID"] = "../../unowned"
elif case == "inspect-no-runtime-spec":
    del inspect["info"]["runtimeSpec"]
elif case == "bundle-uid":
    bundle["annotations"]["io.kubernetes.cri.sandbox-uid"] = other_uid
elif case == "bundle-sandbox":
    bundle["annotations"]["io.kubernetes.cri.sandbox-id"] = "c" * 64
elif case == "bundle-root":
    bundle["root"]["path"] = "/etc"
elif case == "bundle-mount-shape":
    bundle["mounts"] = {}
elif case == "mount-element-number":
    bundle["mounts"].append(1)
elif case == "mount-element-string":
    bundle["mounts"].append("not-a-mount")
elif case == "mount-element-null":
    bundle["mounts"].append(None)
elif case == "bundle-root-symlink":
    shutil.rmtree(root)
    root.symlink_to("/etc", target_is_directory=True)
elif case == "proc-pid":
    (proc_dir / "stat").write_text("2324 (different process) S 1 2 3\n")
elif case == "proc-malformed":
    (proc_dir / "stat").write_text("not-a-pid (shim) S 1 2 3\n")
elif case == "proc-symlink":
    (proc_dir / "stat").unlink()
    (proc_dir / "stat").symlink_to("/etc/passwd")
elif case == "mount-trailing":
    bundle["mounts"].append({"destination": "/covered/", "type": "bind"})
elif case == "mount-image-alias":
    bundle["mounts"].append({"destination": "/image-alias/", "type": "bind"})
elif case == "mount-relative":
    bundle["mounts"].append({"destination": "covered", "type": "bind"})
elif case == "mount-nul":
    bundle["mounts"].append({"destination": "/covered\0ignored", "type": "bind"})
elif case == "sandbox-before-container":
    pods["items"].append(sandbox_item)
elif case == "exited-container":
    containers["containers"].append(container_item)
elif case == "init-container":
    container_item["metadata"]["name"] = "initialize-root"
    containers["containers"].append(container_item)
elif case == "foreign-uid":
    sandbox_item["metadata"]["uid"] = other_uid
    container_item["labels"]["io.kubernetes.pod.uid"] = other_uid
    pods["items"].append(sandbox_item)
    containers["containers"].append(container_item)
elif case == "inventory-wrong-scope":
    sandbox_item["metadata"]["namespace"] = "other-namespace"
    pods["items"].append(sandbox_item)
elif case == "inventory-missing-sandboxes":
    pods = {}
elif case == "inventory-missing-containers":
    containers = {}
elif case == "inventory-container-labels":
    container_item["labels"] = {}
    containers["containers"].append(container_item)
elif case == "inventory-sandbox-state":
    sandbox_item["state"] = 1
    pods["items"].append(sandbox_item)
elif case == "inventory-container-state":
    container_item["state"] = []
    containers["containers"].append(container_item)
elif case not in ["malformed-inspect", "trailing-inspect", "oversized-inspect", "deep-inspect"]:
    raise AssertionError("unknown fixture: " + case)

for filename, value in [("inspect", inspect), ("pods", pods), ("containers", containers)]:
    (data / (filename + ".json")).write_text(json.dumps(value))
if case == "malformed-inspect":
    (data / "inspect.json").write_text('{"status":')
elif case == "trailing-inspect":
    (data / "inspect.json").write_text(json.dumps(inspect) + " {}")
elif case == "oversized-inspect":
    inspect["oversized"] = "x" * 1048576
    (data / "inspect.json").write_text(json.dumps(inspect))
elif case == "deep-inspect":
    nested = {}
    for _ in range(35):
        nested = {"nested": nested}
    inspect["deep"] = nested
    (data / "inspect.json").write_text(json.dumps(inspect))
(bundle_dir / "config.json").write_text(json.dumps(bundle))
PY
}

docker_args=(run --rm --pull never --network none --cap-drop ALL --read-only
    --security-opt no-new-privileges
    --mount "type=bind,src=$fixture/bundle,dst=/machine,readonly"
    --mount "type=bind,src=$fixture/fixtures,dst=/fixtures,readonly"
    --mount "type=bind,src=$fixture/crictl,dst=/usr/local/bin/crictl,readonly"
    --env MLS_RUNTIME_PARENT_CANARY=must-not-reach-child
    --env CONTAINER_RUNTIME_ENDPOINT=unix:///forbidden.sock
    --env CRI_CONFIG_FILE=/forbidden-config
    --env HTTP_PROXY=http://forbidden.invalid)
cid=$(printf 'a%.0s' {1..64})
sandbox=$(printf 'b%.0s' {1..64})
ns=vlab-host-0123456789ab
pod=machine-0123456789ab
uid=01234567-89ab-4cde-8fab-0123456789ab
machine=(--machine "$cid" 2323 "$ns" "$pod" "$uid")
inspect=(--inspect "$cid" "$ns" "$pod" "$uid")
inventory=(--inventory "$ns" "$pod" "$uid")

expect() {
    local wanted=$1 status
    shift
    set +e
    docker "${docker_args[@]}" "$image" "$@" > "$fixture/output" 2> "$fixture/error"
    status=$?
    set -e
    if [[ "$status" != "$wanted" ]]; then
        printf 'observer component test: expected exit %s, received %s\n' "$wanted" "$status" >&2
        head -c 1000 "$fixture/error" >&2
        exit 1
    fi
    if grep -Eq 'raw-runtime-stderr-canary|runtime-secret-canary' "$fixture/output" "$fixture/error"; then
        echo 'observer leaked raw runtime data' >&2
        exit 1
    fi
    if [[ "$wanted" != 0 ]]; then test ! -s "$fixture/output"; fi
}
reject() { expect 1 "$@"; }

prepare baseline
expect 0 "${inspect[@]}"
python3 - "$fixture/output" "$sandbox" <<'PY'
import json, sys
assert json.load(open(sys.argv[1])) == {"pid": 2323, "sandbox_id": sys.argv[2]}
PY
expect 0 "${machine[@]}" read /etc/config 64
test "$(cat "$fixture/output")" = saved-state
owner=$(docker "${docker_args[@]}" --entrypoint /bin/busybox "$image" stat -c '%u %g' "/machine/root/run/k3s/containerd/io.containerd.runtime.v2.task/k8s.io/$cid/rootfs/etc/config")
read -r owner_uid owner_gid <<< "$owner"
expect 0 "${machine[@]}" stat-follow /config-link
python3 - "$fixture/output" "$owner_uid" "$owner_gid" <<'PY'
import json, sys
assert json.load(open(sys.argv[1])) == {
    "type": "file", "mode": "0644", "uid": int(sys.argv[2]), "gid": int(sys.argv[3])}
PY
expect 2 "${machine[@]}" read /missing 64
expect 3 "${machine[@]}" read /etc/config 2
reject --inspect "$sandbox" "$ns" "$pod" "$uid"
reject --machine "$cid" 2324 "$ns" "$pod" "$uid" read /etc/config 64
reject --inspect "$cid" "$ns" "$pod" 01234567-89ab-4cde-8fab-0123456789ac
reject --inspect "$cid" vlab-host-fedcba987654 machine-fedcba987654 "$uid"

for case in inspect-cid inspect-uid inspect-runtime inspect-stopped inspect-state-type \
    inspect-pid-zero inspect-pid-overflow inspect-pid-type inspect-type \
    inspect-annotation-uid inspect-sandbox malformed-inspect trailing-inspect \
    oversized-inspect deep-inspect; do
    prepare "$case"
    reject "${inspect[@]}"
done
prepare inspect-no-runtime-spec
expect 0 "${inspect[@]}"
for case in bundle-uid bundle-sandbox bundle-root bundle-mount-shape bundle-root-symlink \
    mount-element-number mount-element-string mount-element-null \
    proc-pid proc-malformed proc-symlink \
    mount-relative mount-nul; do
    prepare "$case"
    reject "${machine[@]}" read /etc/config 64
done
prepare proc-pid
reject "${machine[@]}" read /missing 64
for case in mount-trailing mount-image-alias; do
    prepare "$case"
    reject "${machine[@]}" read /covered/secret 64
    expect 0 "${machine[@]}" read /covered-neighbor/secret 64
    test "$(cat "$fixture/output")" = neighbor-state
done

prepare baseline
expect 0 "${inventory[@]}"
test ! -s "$fixture/output"
expect 64 /unused unexpected-operation /anything
grep -q -- '--machine CID PID' "$fixture/error"
grep -q -- '--inventory NAMESPACE POD UID' "$fixture/error"
if grep -q -- '--bundle' "$fixture/error"; then exit 1; fi
for case in sandbox-before-container exited-container init-container; do
    prepare "$case"
    expect 2 "${inventory[@]}"
done
prepare foreign-uid
expect 0 "${inventory[@]}"
test ! -s "$fixture/output"
for case in inventory-wrong-scope inventory-missing-sandboxes inventory-missing-containers \
    inventory-container-labels inventory-sandbox-state inventory-container-state; do
    prepare "$case"
    reject "${inventory[@]}"
done
echo 'observer bundle/parser smoke passed (mock CRI; not runtime qualification)'
