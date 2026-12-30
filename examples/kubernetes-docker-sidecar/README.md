# Docker for Scion agents on Kubernetes

A local test kit for [miller79/scion#37](https://github.com/miller79/scion/issues/37). It gives each agent its own Docker on Kubernetes, using a released Scion with no code changes.

## How it works

1. The Kubernetes Runtime Broker instance sets `runtime_class_name: gvisor` ([settings.yaml](settings.yaml)).
2. A `MutatingAdmissionPolicy` ([policy.yaml](policy.yaml)) adds a Docker sidecar to every agent pod in namespaces labelled `agent-docker=enabled`, and sets `DOCKER_HOST` on the agent container.
3. The agent container keeps Scion's security settings: UID 1000 and no capabilities. The sidecar's extra capabilities apply only inside the gVisor sandbox.

## Run it

You need Linux on x86-64 (WSL works) with Docker from docker.com or apt (the snap version probably can't read `/var/tmp`), `bash`, `curl`, `python3`, `bzip2`, about 12 GB of free memory and 30 GB of free disk.

```bash
./kit.sh up      # cluster, gVisor, images, policy and a Scion hub
./kit.sh test    # starts an agent through Scion and runs the tests in it
./kit.sh down    # removes the cluster, the hub and the two images it built, not the images they are based on
```

`kind`, `kubectl`, gVisor and Scion are downloaded to `/var/tmp/scion-docker-kit`. Your own Scion and kubectl settings are not used. The hub listens on `127.0.0.1:8080`.

| Variable | Default | Use |
|---|---|---|
| `SCION_VERSION` | `v0.6.0-preview.1` | Release to test |
| `BASE_IMAGE` | `us-docker.pkg.dev/ptone-misc/scion-alt/scion-claude:latest` | Agent image to extend |
| `HUB_PORT`, `BROKER_PORT` | `8080`, `9800` | If those ports are in use |
| `NODE_CPUS`, `NODE_MEMORY` | up to `8`, `12g` | Limits for the cluster |
| `WITH_PACK` | `1` | `0` skips the `pack build` test, the slowest one |
| `SKIP_VETH_FIX` | unset | `1` shows the slow downloads described below |
| `GVISOR_PLATFORM` | `systrap`, or `ptrace` on WSL | gVisor platform |
| `EXTRA_CA_FILE` | unset | PEM file, for networks that inspect TLS |

To look around after a test:

```bash
export KUBECONFIG=/var/tmp/scion-docker-kit/kubeconfig
/var/tmp/scion-docker-kit/bin/kubectl -n scion-agents get pods
/var/tmp/scion-docker-kit/bin/kubectl -n scion-agents exec -it <pod> -c agent -- bash
```

## Known limits

- **Run on WSL only so far**, with gVisor's `ptrace` platform. `systrap` and GKE have not been tried.
- **Slow downloads.** Downloads in containers ran at about 35 KB/s until transmit checksum offload was turned off on the node's veth interfaces. `kit.sh test` does this for you.
- **The agent can't reach the hub**, because dev sign-in only allows a loopback hub. Agents run with `--no-auth`.
- **Workspace volume.** The sidecar gets the agent's own `/workspace` and `/scion-volumes/` mounts, `subPath` included, so on a shared storage claim it sees only that agent's folders. This kit runs with Scion's default `emptyDir`; shared NFS storage was tried in a separate test.
- **The hub's metadata protection is not covered.** Use a `NetworkPolicy`; in a separate test it also applied to containers the agent starts. This kit doesn't test that.
- **Images are pulled again for each agent**, and Docker's storage is in memory (6 GiB) in this policy.
