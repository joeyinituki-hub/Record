ARG NETGUARD_BASE_IMAGE=debian:bookworm-slim
FROM ${NETGUARD_BASE_IMAGE}

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
         iptables \
         procps \
         util-linux \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 egressguard \
    && useradd --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin egressguard

COPY --chmod=0755 netguard/entrypoint.sh /usr/local/sbin/egress-entrypoint
COPY --chmod=0755 netguard/healthcheck.sh /usr/local/sbin/egress-healthcheck

ENTRYPOINT ["/usr/local/sbin/egress-entrypoint"]
