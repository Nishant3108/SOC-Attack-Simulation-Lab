#!/bin/bash
# Suricata and Zeek sidecars — solve a real architectural blind spot where
# host-level Suricata/Zeek (watching wlan0) never see traffic between two
# containers on the same ipvlan L2 network. These sidecars share Samba's own
# network namespace, watching its eth0 directly, so ALL traffic to/from
# Samba is captured regardless of source.

docker run -d --name suricata-samba \
  --network container:samba_dc \
  --cap-add=NET_ADMIN --cap-add=NET_RAW --cap-add=SYS_NICE \
  --restart unless-stopped \
  -v ~/suricata-samba-logs:/var/log/suricata \
  -v /home/nishant/pihole/suricata-rules:/var/lib/suricata/rules \
  jasonish/suricata:latest -i eth0

docker run -d --name zeek-samba \
  --network container:samba_dc \
  --cap-add=NET_ADMIN --cap-add=NET_RAW \
  --restart unless-stopped \
  -v ~/zeek-samba-logs:/zeek-logs \
  -w /zeek-logs \
  zeek/zeek:latest zeek -i eth0 local

# NOTE: these sidecars bind to samba_dc's container ID at creation time via
# --network container:samba_dc. If samba_dc is ever removed and recreated,
# both sidecars must be recreated too (docker rm -f suricata-samba zeek-samba,
# then rerun this script) — they will NOT automatically follow the new container.
