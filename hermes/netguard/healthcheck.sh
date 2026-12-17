#!/bin/sh
set -eu

pid_one_uid="$(awk '/^Uid:/{print $2}' /proc/1/status)"
[ "$pid_one_uid" = "${GUARD_UID:-10001}" ]

iptables -w -C OUTPUT -m owner --uid-owner "${HERMES_UID:-10000}" -d 192.168.0.0/16 -j REJECT --reject-with icmp-port-unreachable
iptables -w -C OUTPUT -m owner --uid-owner "${HERMES_UID:-10000}" -p tcp -j ACCEPT
iptables -w -C OUTPUT -m owner --uid-owner "${HERMES_UID:-10000}" -p udp -j ACCEPT
