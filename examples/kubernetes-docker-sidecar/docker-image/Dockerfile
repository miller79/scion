# Docker Engine set up to run inside a gVisor sandbox.
FROM docker:29-dind
# Optional extra CA certificates (*.crt), for networks that inspect TLS.
COPY certs/ /tmp/certs/
RUN cat /tmp/certs/*.crt >> /etc/ssl/certs/ca-certificates.crt 2>/dev/null || true
RUN apk add --no-cache bash util-linux-misc
COPY start.sh arp-refresh /usr/local/bin/
RUN chmod +x /usr/local/bin/start.sh /usr/local/bin/arp-refresh
ENTRYPOINT ["/usr/local/bin/start.sh"]
