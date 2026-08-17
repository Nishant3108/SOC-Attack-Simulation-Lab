#!/bin/bash
# Attacker container — Kali-based, used for Kerberoasting/password-spray testing
# against the Samba AD DC lab (Phase 3 Part 5)

docker run -it --name attacker \
  --network samba_net \
  --ip 192.168.12.160 \
  kalilinux/kali-rolling /bin/bash

# Once inside the container, install tooling:
# apt update && apt install -y python3-pip impacket-scripts krb5-user iputils-ping dnsutils git
# pip3 install bloodhound --break-system-packages
