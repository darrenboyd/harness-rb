# The proxies for worker containers, both squid. By default: the way out of the workers'
# network (squid.conf). Started with model-door: the model's door for one run (model.conf).
# The OpenSSL build of squid is the one that can speak TLS to the hosts behind them.
FROM ubuntu/squid:latest
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends squid-openssl ca-certificates && rm -rf /var/lib/apt/lists/*
COPY squid.conf model.conf /etc/squid/
COPY model-door /usr/local/bin/model-door
