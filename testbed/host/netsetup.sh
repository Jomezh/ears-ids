#!/usr/bin/env bash
# Run on the host (sudo) after every `docker compose up` or container restart.
# Sets lab routes and turns off packet offloads from the host, inside each container's
# network namespace, so the lab containers themselves never need NET_ADMIN.
# If a route is missing the lab fails closed: internal networks have no default route.
set -euo pipefail
cd "$(dirname "$0")/.."
COMPOSE=(docker compose -f docker-compose.yml ${EARS_COMPOSE_EXTRA:-})

OUTSIDE=10.10.0.0/24; DMZ=10.20.0.0/24; SERVERS=10.21.0.0/24; USERS=10.22.0.0/24

pid_of() {
  local id; id=$("${COMPOSE[@]}" ps -q "$1" 2>/dev/null || true)
  [ -n "$id" ] && docker inspect -f '{{.State.Pid}}' "$id" || true
}

in_ns() { local pid=$1; shift; nsenter -t "$pid" -n -- "$@"; }

routes() {   # service, gateway address on its segment, destination subnets...
  local svc=$1 via=$2; shift 2
  local pid; pid=$(pid_of "$svc")
  if [ -z "$pid" ] || [ "$pid" = 0 ]; then echo "skip   $svc (not running)"; return; fi
  for dst in "$@"; do in_ns "$pid" ip route replace "$dst" via "$via"; done
  echo "routes $svc: $* via $via"
}

offloads_off() {   # service
  local pid; pid=$(pid_of "$1")
  if [ -z "$pid" ] || [ "$pid" = 0 ]; then return; fi
  for ifc in $(in_ns "$pid" ls /sys/class/net); do
    [ "$ifc" = lo ] && continue
    in_ns "$pid" ethtool -K "$ifc" tso off gso off gro off >/dev/null 2>&1 || true
  done
  echo "offload off: $1"
}

for s in attacker benign c2; do routes "$s" 10.10.0.2 $DMZ $SERVERS $USERS; done
routes web 10.20.0.2 $OUTSIDE $SERVERS $USERS
for s in ssh ftp; do routes "$s" 10.21.0.2 $OUTSIDE $DMZ $USERS; done
routes workstation 10.22.0.2 $OUTSIDE $DMZ $SERVERS
for s in gateway attacker benign c2 web ssh ftp workstation; do offloads_off "$s"; done
