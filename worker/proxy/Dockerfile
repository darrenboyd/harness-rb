# The egress proxy for worker containers: squid, allowing a tunnel to listed hosts and reads of
# the gem registry. The OpenSSL build of squid is the one that can speak TLS to the registry.
FROM ubuntu/squid:latest
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends squid-openssl ca-certificates && rm -rf /var/lib/apt/lists/*
COPY squid.conf /etc/squid/squid.conf
