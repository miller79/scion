#!/bin/bash
# Local test of Docker for Scion agents on Kubernetes. See README.md.
#   ./kit.sh up      cluster, gVisor, images, policy, Scion hub
#   ./kit.sh test    start an agent through Scion and run the Docker tests in it
#   ./kit.sh down    remove the cluster, the hub and the two images it built
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:-/var/tmp/scion-docker-kit}            # keep this outside $HOME: Scion looks for .scion in parent folders
scion_version=${SCION_VERSION:-v0.6.0-preview.1}
# Keep the caller's Scion settings (database, storage, tokens, hub) out of the test hub.
for v in $(compgen -e | grep '^SCION_' || true); do unset "$v"; done
KIND_VERSION=${KIND_VERSION:-v0.33.0}
GVISOR_RELEASE=${GVISOR_RELEASE:-20261228.0}          # use 20261130.0 or newer: older ones sometimes fail to start pods
BASE_IMAGE=${BASE_IMAGE:-us-docker.pkg.dev/ptone-misc/scion-alt/scion-claude:latest}
HUB_PORT=${HUB_PORT:-8080}; BROKER_PORT=${BROKER_PORT:-9800}
NODE_MEMORY=${NODE_MEMORY:-12g}; cpus=$(nproc); NODE_CPUS=${NODE_CPUS:-$((cpus < 8 ? cpus : 8))}
EXTRA_CA_FILE=${EXTRA_CA_FILE:-}                   # optional PEM file, for networks that inspect TLS
CLUSTER=scion-docker-kit; NODE=$CLUSTER-control-plane; NS=scion-agents
DOCKER_IMAGE=scion-docker-kit/docker-in-gvisor:test; AGENT_IMAGE=scion-docker-kit/agent:test
# gVisor's default platform (systrap) does not start under WSL.
if grep -qi microsoft /proc/version; then GVISOR_PLATFORM=${GVISOR_PLATFORM:-ptrace}; else GVISOR_PLATFORM=${GVISOR_PLATFORM:-systrap}; fi
export KUBECONFIG=$WORK/kubeconfig PATH=$WORK/bin:$PATH
HUB=http://127.0.0.1:$HUB_PORT
say() { echo "== $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
scion_() { (cd "$WORK/home" && env HOME="$WORK/home" SCION_SERVER_SESSION_SECRET="$(cat "$WORK/session")" "$WORK/bin/scion" "$@"); }
api() { curl -sS -H "Authorization: Bearer $(cat "$WORK/home/.scion/dev-token")" -H 'Content-Type: application/json' "$@"; }
# Without this, downloads in containers under gVisor crawled (about 35 KB/s) in our tests.
veth_fix() {
  [ -n "${SKIP_VETH_FIX:-}" ] && return 0
  docker exec "$NODE" sh -c 'for v in $(ip -br link | grep -o "^veth[^@]*"); do ethtool -K "$v" tx off >/dev/null 2>&1 || true; done'
}
load() { docker save "$1" | docker exec -i "$NODE" ctr -n k8s.io images import - >/dev/null; }

up() {
  [ ! -e "$WORK" ] || die "$WORK exists; run ./kit.sh down first"
  local p; for p in "$HUB_PORT" "$BROKER_PORT"; do
    if timeout 2 bash -c "exec 3<>/dev/tcp/127.0.0.1/$p" 2>/dev/null; then die "port $p is in use; set HUB_PORT or BROKER_PORT"; fi
  done
  mkdir -p "$WORK/bin" "$WORK/gvisor" "$WORK/home/.scion"; touch "$WORK/.created-by-kit"
  say "download kind, gVisor and Scion $scion_version"
  curl -fsSLo "$WORK/bin/kind" "https://github.com/kubernetes-sigs/kind/releases/download/$KIND_VERSION/kind-linux-amd64" &
  curl -fsSL "https://github.com/GoogleCloudPlatform/scion/releases/download/$scion_version/scion-linux-amd64.tar.gz" | tar xz -C "$WORK/bin" &
  local g=https://storage.googleapis.com/gvisor/releases/release/$GVISOR_RELEASE/x86_64
  (cd "$WORK/gvisor" && curl -fsSO "$g/gvisor.tar.bz2" && curl -fsSO "$g/gvisor.tar.bz2.sha512" && sha512sum -c --quiet gvisor.tar.bz2.sha512 && tar xjf gvisor.tar.bz2) &
  local j; for j in $(jobs -p); do wait "$j"; done
  chmod +x "$WORK/bin/kind"
  local runsc; runsc=$(dirname "$(find "$WORK/gvisor" -name runsc -type f | head -1)")
  printf '[runsc_config]\n  platform = "%s"\n  net-raw = "true"\n  allow-packet-socket-write = "true"\n' "$GVISOR_PLATFORM" > "$WORK/runsc.toml"

  say "create the cluster"
  cat > "$WORK/kind.yaml" <<Y
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
- role: control-plane
  extraMounts:
  - {hostPath: $WORK/runsc.toml, containerPath: /etc/containerd/runsc.toml}
containerdConfigPatches:
- |-
  [plugins."io.containerd.cri.v1.runtime".containerd.runtimes.runsc]
    runtime_type = "io.containerd.runsc.v1"
    [plugins."io.containerd.cri.v1.runtime".containerd.runtimes.runsc.options]
      TypeUrl = "io.containerd.runsc.v1.options"
      ConfigPath = "/etc/containerd/runsc.toml"
Y
  kind create cluster --name "$CLUSTER" --config "$WORK/kind.yaml" --kubeconfig "$KUBECONFIG" --wait 120s
  docker update --memory "$NODE_MEMORY" --memory-swap "$NODE_MEMORY" --cpus "$NODE_CPUS" "$NODE" >/dev/null
  docker cp "$runsc/." "$NODE:/usr/local/bin/" >/dev/null
  docker cp "$NODE:/usr/bin/kubectl" "$WORK/bin/kubectl" >/dev/null

  say "build and load the images (the agent image is several GB)"
  cp -r "$HERE/docker-image" "$HERE/agent-image" "$WORK/"
  [ -n "$EXTRA_CA_FILE" ] && for d in docker-image agent-image; do cp "$EXTRA_CA_FILE" "$WORK/$d/certs/extra.crt"; done
  docker build -q -t "$DOCKER_IMAGE" "$WORK/docker-image" & local b1=$!
  docker build -q -t "$AGENT_IMAGE" --build-arg BASE_IMAGE="$BASE_IMAGE" "$WORK/agent-image" & local b2=$!
  wait $b1; wait $b2
  load "$DOCKER_IMAGE"; load "$AGENT_IMAGE"

  say "add the RuntimeClass and the policy"
  kubectl create namespace "$NS"; kubectl label namespace "$NS" agent-docker=enabled
  printf 'apiVersion: node.k8s.io/v1\nkind: RuntimeClass\nmetadata: {name: gvisor}\nhandler: runsc\n' | kubectl apply -f -
  kubectl apply -f "$HERE/policy.yaml"

  say "start the Scion hub on $HUB"
  head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$WORK/session"
  scion_ init --machine --image-registry "${BASE_IMAGE%/*}" --non-interactive > "$WORK/init.log" 2>&1 || { tail -5 "$WORK/init.log"; die "scion init failed"; }
  cp "$HERE/settings.yaml" "$WORK/home/.scion/settings.yaml"
  (cd "$WORK/home" && exec env HOME="$WORK/home" SCION_SERVER_SESSION_SECRET="$(cat "$WORK/session")" \
    setsid "$WORK/bin/scion" --global server start --foreground --enable-hub --enable-web --enable-runtime-broker --auto-provide --dev-auth \
    --host 127.0.0.1 --web-port "$HUB_PORT" --runtime-broker-port "$BROKER_PORT" > "$WORK/hub.log" 2>&1 < /dev/null) &
  echo $! > "$WORK/hub.pid"
  local ok=; for _ in $(seq 40); do if curl -sf "$HUB/healthz" >/dev/null; then ok=1; break; fi; sleep 1; done
  [ -n "$ok" ] || { tail -5 "$WORK/hub.log"; die "the hub did not become healthy; see $WORK/hub.log"; }
  sleep 2
  local broker project
  broker=$(api "$HUB/api/v1/runtime-brokers" | python3 -c 'import json,sys; print(json.load(sys.stdin)["brokers"][0]["id"])')
  project=$(api -X POST "$HUB/api/v1/projects" -d '{"name":"kit"}' | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
  api -X POST "$HUB/api/v1/projects/$project/providers" -d "{\"brokerId\":\"$broker\"}" >/dev/null
  say "ready: ./kit.sh test"
}

test_() {
  [ -f "$WORK/hub.pid" ] || die "run ./kit.sh up first"
  local a=kit-$RANDOM pod old
  # Each agent keeps its Docker storage in memory, so remove earlier test agents first.
  for old in $(kubectl -n "$NS" get pods -o name | sed 's/.*--//'); do scion_ delete "$old" --hub "$HUB" --project kit --yes >/dev/null; done
  say "start agent $a through Scion"
  scion_ start "$a" --hub "$HUB" --project kit --harness claude --image "$AGENT_IMAGE" --no-auth --yes "idle" 2>&1 | tail -4
  pod=$(kubectl -n "$NS" get pods -o name | grep -- "--$a\$") || die "Scion created no pod for $a"
  kubectl -n "$NS" get "$pod"
  veth_fix
  kubectl -n "$NS" exec -i "$pod" -c agent -- env WITH_PACK="${WITH_PACK:-1}" bash -s < "$HERE/test-in-agent.sh"
}

down() {
  if [ ! -e "$WORK/.created-by-kit" ]; then echo "nothing to remove in $WORK"; return 0; fi
  if [ -f "$WORK/hub.pid" ]; then
    local p; for p in $(pgrep -f "^$WORK/bin/scion --global server start" || true); do kill "$p" || true; done
  fi
  if [ -x "$WORK/bin/kind" ]; then
    "$WORK/bin/kind" delete cluster --name "$CLUSTER" --kubeconfig "$KUBECONFIG" || die "the cluster was not deleted; $WORK is kept, so you can run down again"
  fi
  docker image rm "$DOCKER_IMAGE" "$AGENT_IMAGE" >/dev/null 2>&1 || true
  rm -rf "$WORK"
  echo "Removed. Base images pulled by the build ($BASE_IMAGE, docker:29-*, golang, kindest/node), the build cache and the Docker network 'kind' are left in place."
}
case "${1:-}" in up) up;; test) test_;; down) down;; *) sed -n '2,6p' "$0"; exit 2;; esac
