#!/bin/sh
set -eu

HERMES_UID="${HERMES_UID:-10000}"
GUARD_UID="${GUARD_UID:-10001}"
HERMES_LOOPBACK_TCP_PORTS="${HERMES_LOOPBACK_TCP_PORTS:-9119}"

if [ "$(id -u)" -ne 0 ]; then
  echo "FATAL: egress-guard needs root only while installing namespace firewall rules." >&2
  exit 70
fi

iptables -w -F OUTPUT
iptables -w -P OUTPUT DROP

# Replies and Docker's embedded DNS are required inside the shared namespace.
iptables -w -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -w -A OUTPUT -m owner --uid-owner "$HERMES_UID" -d 127.0.0.11/32 -p udp --dport 53 -j ACCEPT
iptables -w -A OUTPUT -m owner --uid-owner "$HERMES_UID" -d 127.0.0.11/32 -p tcp --dport 53 -j ACCEPT
# Docker can rewrite the embedded-DNS destination port before filter/OUTPUT.
iptables -w -A OUTPUT -m owner --uid-owner "$HERMES_UID" -o lo -d 127.0.0.11/32 -p udp -j ACCEPT
iptables -w -A OUTPUT -m owner --uid-owner "$HERMES_UID" -o lo -d 127.0.0.11/32 -p tcp -j ACCEPT
iptables -w -A OUTPUT -m owner --uid-owner "$HERMES_UID" -o lo -p tcp -m multiport --dports "$HERMES_LOOPBACK_TCP_PORTS" -j ACCEPT

# Never let agent-controlled code reach the host, LAN, other containers,
# link-local services, multicast, documentation ranges, or cloud metadata.
for cidr in \
  0.0.0.0/8 \
  10.0.0.0/8 \
  100.64.0.0/10 \
  127.0.0.0/8 \
  169.254.0.0/16 \
  172.16.0.0/12 \
  192.0.0.0/24 \
  192.0.2.0/24 \
  192.88.99.0/24 \
  192.168.0.0/16 \
  198.18.0.0/15 \
  198.51.100.0/24 \
  203.0.113.0/24 \
  224.0.0.0/4 \
  240.0.0.0/4; do
  iptables -w -A OUTPUT -m owner --uid-owner "$HERMES_UID" -d "$cidr" -j REJECT --reject-with icmp-port-unreachable
done

# Transparent host TUN mode means no in-container proxy contract is needed.
# Public TCP, UDP and ICMP remain available for normal developer tooling.
iptables -w -A OUTPUT -m owner --uid-owner "$HERMES_UID" -p tcp -j ACCEPT
iptables -w -A OUTPUT -m owner --uid-owner "$HERMES_UID" -p udp -j ACCEPT
iptables -w -A OUTPUT -m owner --uid-owner "$HERMES_UID" -p icmp -j ACCEPT
iptables -w -A OUTPUT -m owner --uid-owner "$HERMES_UID" -j REJECT --reject-with icmp-port-unreachable

# The keepalive process and any unexpected UID receive no network access.
iptables -w -A OUTPUT -m owner --uid-owner "$GUARD_UID" -j REJECT --reject-with icmp-port-unreachable
iptables -w -A OUTPUT -j REJECT --reject-with icmp-port-unreachable

iptables -w -C OUTPUT -m owner --uid-owner "$HERMES_UID" -d 192.168.0.0/16 -j REJECT --reject-with icmp-port-unreachable
iptables -w -C OUTPUT -m owner --uid-owner "$HERMES_UID" -p tcp -j ACCEPT
iptables -w -C OUTPUT -m owner --uid-owner "$HERMES_UID" -p udp -j ACCEPT

exec setpriv \
  --reuid="$GUARD_UID" \
  --regid="$GUARD_UID" \
  --clear-groups \
  --no-new-privs \
  --inh-caps=-all \
  --ambient-caps=-all \
  --bounding-set=-all \
  /usr/bin/sleep infinity
