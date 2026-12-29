# A Scion agent image plus the Docker CLI and the test programs.
ARG BASE_IMAGE
FROM golang:1.26.11-alpine AS tctest
COPY certs/ /tmp/certs/
RUN cat /tmp/certs/*.crt >> /etc/ssl/certs/ca-certificates.crt 2>/dev/null || true
WORKDIR /src
COPY tctest/ .
RUN CGO_ENABLED=0 go build -o /tctest .

FROM docker:29-cli AS docker
COPY certs/ /tmp/certs/
RUN cat /tmp/certs/*.crt >> /etc/ssl/certs/ca-certificates.crt 2>/dev/null || true
ARG PACK_VERSION=0.40.7
RUN wget -qO- "https://github.com/buildpacks/pack/releases/download/v${PACK_VERSION}/pack-v${PACK_VERSION}-linux.tgz" | tar xz -C /usr/local/bin pack

FROM ${BASE_IMAGE}
COPY --from=docker /usr/local/bin/docker /usr/local/bin/pack /usr/local/bin/
COPY --from=docker /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/
COPY --from=tctest /tctest /usr/local/bin/tctest
