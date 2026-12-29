#!/bin/bash
# Runs inside the agent container, as the agent user.
cd /workspace && mkdir -p t/app
passed=0 failed=0
T() {
  local name=$1 s; shift; s=$(date +%s)
  if timeout 400 bash -c "$*" </dev/null >/tmp/out 2>&1; then printf 'PASS'; passed=$((passed + 1)); else printf 'FAIL'; failed=$((failed + 1)); fi
  printf ' %-22s %4ss | %s\n' "$name" "$(($(date +%s) - s))" "$(grep -v '^$' /tmp/out | tail -1 | tr '\r' ' ' | cut -c1-120)"
}
echo "agent: uid=$(id -u) capabilities=$(awk '/CapEff/{print $2}' /proc/self/status) DOCKER_HOST=$DOCKER_HOST"
echo from-the-workspace > t/file
printf 'FROM alpine:3\nCOPY file /file\nRUN sed -i s,https:,http:, /etc/apk/repositories && apk add --no-cache curl\nCMD cat /file\n' > t/Dockerfile
printf 'services:\n  r:\n    image: redis:7-alpine\n  c:\n    image: redis:7-alpine\n    command: ["sh","-c","sleep 3; redis-cli -h r ping | grep PONG"]\n    depends_on: [r]\n' > t/compose.yaml
echo 'web: sleep 1' > t/app/Procfile
T agent-unprivileged "[ \$(id -u) = 1000 ] && grep -q '^CapEff:.*0000000000000000' /proc/self/status && echo uid 1000, no capabilities"
T server "docker version --format '{{.Server.Version}} on kernel {{.Server.KernelVersion}}'"
T pull "docker pull -q alpine:3 && docker pull -q redis:7-alpine && docker pull -q nginx:alpine"
T run "docker run --rm alpine:3 echo hello"
T testcontainers-x5 "for i in 1 2 3 4 5; do tctest || exit 1; done; echo 5 of 5"
T workspace-bind-mount "docker run --rm -v /workspace/t/file:/m alpine:3 cat /m | grep from-the-workspace"
T published-port "docker run -d --rm --name web -p 8088:80 nginx:alpine; for i in \$(seq 40); do curl -s -m2 http://localhost:8088 | grep -m1 -o 'Welcome to nginx' && exit 0; sleep 1; done; exit 1"
T build-with-download "docker build -q -t built:1 t && docker run --rm built:1 | grep from-the-workspace"
T compose "docker compose -f t/compose.yaml up --abort-on-container-exit --exit-code-from c"
T privileged-in-gvisor "docker run --rm --privileged alpine:3 uname -r | grep gvisor"
[ "${WITH_PACK:-1}" = 1 ] && T pack-build "pack build packed:1 --path t/app --builder paketobuildpacks/builder-jammy-tiny --buildpack paketo-buildpacks/procfile --trust-builder"
docker stop web >/dev/null 2>&1
echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
