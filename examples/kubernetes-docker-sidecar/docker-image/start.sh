#!/bin/sh
# Starts dockerd inside a gVisor sandbox. Extra arguments go to dockerd.
set -eu
# gVisor implements the legacy iptables interface, not nftables. dockerd calls
# "iptables" for its name lookup between containers, so legacy must come first.
export PATH=/usr/local/sbin/.iptables-legacy:$PATH
dev=$(ip route show default | awk '{print $5; exit}')
addr=$(ip -4 -o addr show dev "$dev" | awk '{sub("/.*", "", $4); print $4; exit}')
mtu=$(ip link show "$dev" | sed -n 's/.*mtu \([0-9]*\).*/\1/p' | head -1)
echo 1 > /proc/sys/net/ipv4/ip_forward || true
# dockerd does not manage iptables here, so give containers a way out.
for p in tcp udp; do
  iptables -t nat -A POSTROUTING -o "$dev" -j SNAT --to-source "$addr" -p "$p"
done
# Docker 29 refuses the old API versions that Testcontainers 1.x (Java) uses.
export DOCKER_MIN_API_VERSION=1.24
rm -f /var/run/docker.pid
(sleep 5; exec /usr/local/bin/arp-refresh) >/tmp/arp-refresh.log 2>&1 &
exec dockerd --host=unix:///var/run/docker.sock --iptables=false --ip6tables=false --mtu="${mtu:-1460}" "$@"
