# EARS-IDS gateway image: routing, nftables enforcement, packet capture.
# NFStream and the gateway API are added in Phase 3 and Phase 5 (pin exact versions then).
FROM debian:12-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends nftables iproute2 tcpdump ethtool mawk sed ca-certificates \
      python3 python3-venv libpcap0.8 \
 && rm -rf /var/lib/apt/lists/*
# Phase 3: RUN python3 -m venv /opt/ears && /opt/ears/bin/pip install nfstream==<pinned>
# Phase 5: COPY api/ /opt/ears/api/
ENV PATH=/usr/sbin:/usr/bin:/sbin:/bin
CMD ["sleep", "infinity"]
