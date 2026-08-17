#!/bin/bash
# Creates the ipvlan network used by the Samba AD DC container
# ipvlan (not macvlan) was required because this Pi connects via WiFi (wlan0),
# and macvlan doesn't reliably pass traffic over most WiFi adapters/APs.

docker network create -d ipvlan \
  --subnet=192.168.12.0/24 \
  --gateway=192.168.12.1 \
  -o parent=wlan0 \
  -o ipvlan_mode=l2 \
  samba_net
