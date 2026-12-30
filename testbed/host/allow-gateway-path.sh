#!/usr/bin/env bash
# Run on the host (sudo) once after boot and after every Docker restart.
#
# Why: Docker marks the lab networks `internal` and adds DOCKER-INTERNAL rules that drop any
# frame on an internal bridge whose IP destination is outside that bridge's subnet. With
# br_netfilter on, a packet from the attacker (10.10.0.10) to the web server (10.20.0.10)
# that is bridged to the gateway's MAC matches that rule and is dropped before the gateway
# sees it. Tested on Docker Engine 29.10.1 (iptables backend).
#
# Fix: in DOCKER-USER (evaluated before Docker's own chains) accept frames that enter and
# leave the SAME lab bridge. That only lets lab containers reach their gateway at layer 2.
# Traffic between different bridges, or out of the host, is still dropped by Docker.
set -euo pipefail
for br in br-ears-out br-ears-dmz br-ears-srv br-ears-usr; do
  if ! iptables -C DOCKER-USER -i "$br" -o "$br" -j ACCEPT 2>/dev/null; then
    iptables -I DOCKER-USER -i "$br" -o "$br" -j ACCEPT
    echo "added:   DOCKER-USER accept $br -> $br"
  else
    echo "present: DOCKER-USER accept $br -> $br"
  fi
done
