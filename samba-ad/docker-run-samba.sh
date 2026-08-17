#!/bin/bash
# Samba AD DC container — Phase 3 Part 4
# Replace <ADMIN_PASSWORD> with your own strong password before running

docker run -d \
  --name samba_dc \
  --hostname dc1 \
  --network samba_net \
  --ip 192.168.12.150 \
  --privileged \
  --restart unless-stopped \
  -e "REALM=CONTOSO.LOCAL" \
  -e "DOMAIN=CONTOSO" \
  -e "ADMIN_PASS=<ADMIN_PASSWORD>" \
  -e "DNS_FORWARDER=1.1.1.1" \
  -e "BIND_NETWORK_INTERFACES=false" \
  -v dc1_etc:/usr/local/samba/etc \
  -v dc1_private:/usr/local/samba/private \
  -v dc1_var:/usr/local/samba/var \
  -v ~/pihole/samba-logs:/var/log/samba \
  diegogslomp/samba-ad-dc:arm64
