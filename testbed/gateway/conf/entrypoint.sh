#!/bin/sh
# Gateway start-up: find interfaces by IP (Docker does not guarantee eth0/eth1 order),
# load the static nftables ruleset, then hand over to the main process.
set -eu

ifname_for() {
  ip -o -4 addr show | awk -v ip="$1" '{ split($4, a, "/"); if (a[1] == ip) { print $2; exit } }'
}

OUT=$(ifname_for "$GW_OUTSIDE_IP")
DMZ=$(ifname_for "$GW_DMZ_IP")
SRV=$(ifname_for "$GW_SERVERS_IP")
USR=$(ifname_for "$GW_USERS_IP")
CTL=$(ifname_for "$GW_CONTROL_IP")
for pair in "out:$OUT" "dmz:$DMZ" "srv:$SRV" "usr:$USR" "ctl:$CTL"; do
  case "$pair" in *:) echo "gateway: interface lookup failed ($pair)" >&2; exit 1 ;; esac
done

[ "$(cat /proc/sys/net/ipv4/ip_forward)" = "1" ] || { echo "gateway: ip_forward is off" >&2; exit 1; }

sed -e "s/@OUT@/$OUT/g" -e "s/@DMZ@/$DMZ/g" -e "s/@SRV@/$SRV/g" -e "s/@USR@/$USR/g" \
    -e "s/@CTL@/$CTL/g" -e "s/@IDS_IP@/$IDS_IP/g" -e "s/@C2_IP@/$C2_IP/g" \
    /etc/ears/nftables.conf.tmpl > /tmp/ears.nft
nft -c -f /tmp/ears.nft            # syntax check before loading
nft -f /tmp/ears.nft

printf 'OUT=%s\nDMZ=%s\nSRV=%s\nUSR=%s\nCTL=%s\n' "$OUT" "$DMZ" "$SRV" "$USR" "$CTL" > /tmp/ifaces.env
echo "gateway ready: outside=$OUT dmz=$DMZ servers=$SRV users=$USR control=$CTL"
exec "$@"
