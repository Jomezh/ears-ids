#!/usr/bin/env bash
# Checks for the EARS-IDS testbed: routing, segment policy, isolation, capture, blocking, kill switch.
# Run on the host with sudo after `docker compose up -d`, allow-gateway-path.sh and netsetup.sh.
# Needs in the lab images: ping, wget, traceroute (attacker); wget (web, workstation);
# HTTP listeners on web:80, ssh:22, ftp:21, c2:80 and c2:8080 (the smoke-test stand-ins provide these).
set -uo pipefail
cd "$(dirname "$0")/.."
C=(docker compose -f docker-compose.yml ${EARS_COMPOSE_EXTRA:-})
ATT=10.10.0.10; C2=10.10.0.20; WEB=10.20.0.10; SSH=10.21.0.11; FTP=10.21.0.12; WS=10.22.0.20
pass=0; fail=0
check() {   # name, expected-substring, command...
  local name=$1 want=$2; shift 2
  local got; got=$("$@" 2>&1)
  if grep -q -- "$want" <<<"$got"; then echo "PASS  $name"; pass=$((pass+1))
  else echo "FAIL  $name"; echo "      expected: $want"; echo "      got: $(tail -2 <<<"$got" | tr '\n' ' ')"; fail=$((fail+1)); fi
}
ex()  { "${C[@]}" exec -T "$@"; }
gw()  { ex gateway "$@"; }
pid() { docker inspect -f '{{.State.Pid}}' "$("${C[@]}" ps -q "$1")"; }
reach() {   # from-service url -> prints ALLOW or DENY
  if ex "$1" wget -q -O /dev/null -T 2 "$2" >/dev/null 2>&1; then echo ALLOW; else echo DENY; fi
}

echo "== 1. Gateway and routes"
check "gateway forwards IPv4"                 "1"                         gw cat /proc/sys/net/ipv4/ip_forward
check "attacker has no default route"         "^$"                        sh -c "${C[*]} exec -T attacker ip route | grep default || true"
check "attacker routes dmz via gateway"       "10.20.0.0/24 via 10.10.0.2" ex attacker ip route
check "attacker cannot change routes"         "Operation not permitted"   ex attacker ip route replace 10.20.0.0/24 via 10.10.0.1
check "no internet from attacker"             "unreachable"               ex attacker ping -c1 -W1 1.1.1.1
check "first hop is the gateway"              " 1  10.10.0.2"             ex attacker traceroute -n -w1 -q1 -m2 $WEB

echo "== 2. Segment policy (new connections)"
check "outside -> dmz web"                    "ALLOW" reach attacker   http://$WEB/
check "outside -> published ssh"              "ALLOW" reach attacker   http://$SSH:22/
check "outside -> published ftp"              "ALLOW" reach attacker   http://$FTP:21/
check "outside -> users"                      "DENY"  reach attacker   http://$WS/
check "dmz -> servers (lateral path)"         "ALLOW" reach web        http://$SSH:22/
check "users -> servers (lateral path)"       "ALLOW" reach workstation http://$SSH:22/
check "users -> dmz"                          "ALLOW" reach workstation http://$WEB/
check "users -> c2 sink :8080 (egress)"       "ALLOW" reach workstation http://$C2:8080/
check "dmz -> c2 sink :80 (egress)"           "ALLOW" reach web        http://$C2:80/
check "users -> other outside host"           "DENY"  reach workstation http://$ATT/
check "servers -> dmz"                        "DENY"  reach ssh        http://$WEB/
check "dmz -> users"                          "DENY"  reach web        http://$WS/
check "denied egress is counted"              "packets [1-9]"             gw nft list counter inet ears egress_denied

echo "== 3. Only the gateway connects segments"
P=$(pid attacker)
nsenter -t "$P" -n ip route replace 10.20.0.0/24 via 10.10.0.1
check "bypass via host bridge fails"          "100% packet loss"          ex attacker ping -c2 -W1 $WEB
nsenter -t "$P" -n ip route replace 10.20.0.0/24 via 10.10.0.2
"${C[@]}" stop gateway >/dev/null 2>&1
check "gateway down = no path"                "DENY"  reach attacker http://$WEB/
check "gateway down = no lateral path"        "DENY"  reach web      http://$SSH:22/
"${C[@]}" start gateway >/dev/null 2>&1; sleep 2; ./host/netsetup.sh >/dev/null

echo "== 4. Capture: every inter-segment packet exactly once"
# Capture from the host inside the gateway's network namespace, with the host's tcpdump.
# (tcpdump inside the gateway would need CAP_SETUID/CAP_SETGID to drop privileges; the gateway keeps only
#  NET_ADMIN and NET_RAW. The real sensor, NFStream, does not drop privileges and needs neither.)
command -v tcpdump >/dev/null || { echo "FAIL  host needs tcpdump (sudo apt install tcpdump)"; exit 1; }
PCAP=$(mktemp /tmp/ears-verify.XXXXXX.pcap)
GWPID=$(pid gateway)
nsenter -t "$GWPID" -n timeout 8 tcpdump -Z root -i any -nn -U -w "$PCAP" 'inbound and tcp and not net 10.30.0.0/24' 2>/dev/null &
sleep 1
ex attacker    wget -q -O /dev/null -T 5 http://$WEB/
ex web         wget -q -O /dev/null -T 5 http://$SSH:22/
ex workstation wget -q -O /dev/null -T 5 http://$C2:8080/
wait
CAP=$(tcpdump -Z root -nn -r "$PCAP" 2>/dev/null); rm -f "$PCAP"
NPK=$(grep -c . <<<"$CAP" || true)
check "capture recorded packets"              "ok"                        sh -c "[ $NPK -ge 10 ] && echo ok || echo packets=$NPK"
check "outside->dmz, both directions"         "$WEB\.80 > $ATT"           echo "$CAP"
check "lateral dmz->servers, both directions" "$SSH\.22 > $WEB"           echo "$CAP"
check "egress users->c2, both directions"     "$C2\.8080 > $WS"           echo "$CAP"
DUP=$(grep -c ' Out ' <<<"$CAP" || true)
check "no packet captured twice"              "^0$"                       echo "$DUP"
MAX=$(awk '{for(i=1;i<=NF;i++) if($i=="length"){l=$(i+1)+0; if(l>m)m=l}} END{print m+0}' <<<"$CAP")
check "no offload super-packets (<=1460)"     "ok"                        sh -c "[ $MAX -le 1460 ] && echo ok || echo max=$MAX"

echo "== 5. Blocking and the kill switch"
gw nft add element inet ears dyn_svc "{ $ATT . tcp . $WEB . 80 timeout 60s }"
check "service block stops attacker HTTP"     "DENY"  reach attacker http://$WEB/
check "service block leaves ICMP"             " 0% packet loss"           ex attacker ping -c1 -W1 $WEB
gw nft add element inet ears dyn_src "{ $WS timeout 60s }"
check "containment: workstation cut off"      "DENY"  reach workstation http://$C2:8080/
check "containment: others unaffected"        "ALLOW" reach web         http://$SSH:22/
check "block has an expiry"                   "expires"                   gw nft list set inet ears dyn_src
gw sh -c 'nft flush set inet ears dyn_src && nft flush set inet ears dyn_svc'
check "kill switch restores traffic"          "ALLOW" reach attacker    http://$WEB/
check "kill switch keeps segment policy"      "DENY"  reach web         http://$WS/
gw nft add element inet ears dyn_src "{ $ATT timeout 3s }"; sleep 4
check "expired block lifts by itself"         " 0% packet loss"           ex attacker ping -c1 -W1 $WEB

echo "== $pass passed, $fail failed"
[ "$fail" -eq 0 ]
