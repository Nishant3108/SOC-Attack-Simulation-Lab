# SOC Attack Simulation Lab — Phase 3

A home-built Security Operations Center running on a Raspberry Pi 5, extended in this phase with brute-force protection, automated threat intelligence, a self-hosted VPN, a full Active Directory lab, live attack simulation, and a correlated SIEM-style dashboard.

This is Phase 3 of the project. **[Phase One](https://github.com/Nishant3108/Raspberry-Pi-Hole-Tailscale)** and **[Phase Two](https://github.com/Nishant3108/SOC-Home-Lab)** can be accessed through these links.

If you're new to this project, I'd recommend skimming the previous phases repo first which is Phase 1 and Phase 2 as this one assumes the SOC stack from is already running.

## What's in this repo

This document walks through six parts, in the order they were actually built:

1. [Fail2Ban](#part-1--fail2ban) — automatic brute-force protection for SSH
2. [Automated Threat Intelligence Feeds](#part-2--automated-threat-intelligence-feeds) — pulling live malicious domain/IP lists and enforcing them automatically
3. [WireGuard VPN](#part-3--wireguard-vpn) — a VPN tunnel, built as a protocol level skills demonstration
4. [Active Directory Lab (Samba AD DC)](#part-4--active-directory-lab-samba-ad-dc) — a real, working Windows compatible domain controller running natively on ARM64
5. [Attack Simulation](#part-5--attack-simulation) — Kerberoasting and password spraying against the AD lab, caught live by the existing IDS stack
6. [Correlated SIEM Dashboard](#part-6--correlated-siem-dashboard) — a unified Grafana view tying every log source together into one incident timeline

## Why these tools

| Tool                           | What it does here                             | Why I chose it                                                                                                                                                                    |
| ------------------------------ | --------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Fail2Ban**                   | Bans IPs after repeated failed SSH logins     | Industry-standard, lightweight, exactly what a real SOC uses for brute-force defense                                                                                              |
| **URLhaus / Emerging Threats** | Free, no-API-key threat intelligence feeds    | Real-world, actively maintained malicious domain/IP data — no synthetic test data                                                                                                 |
| **WireGuard**                  | Modern VPN protocol                           | Simpler and faster than IPsec/OpenVPN; building it by hand (keys, peers, config) demonstrates real protocol understanding rather than clicking through a GUI installer            |
| **Samba AD DC**                | Active Directory Domain Controller            | The only way to run a genuine, Windows-compatible AD domain natively on ARM64 — Windows Server itself can't run on this Pi without heavy, impractical emulation                   |
| **Impacket / NetExec**         | Attack simulation tooling                     | Widely used, real-world pentesting tools (the same ones used in actual red-team engagements), not toy scripts                                                                     |
| **Suricata / Zeek**            | Network intrusion detection & traffic logging | Already deployed in Phase 2; extended here with sidecar containers to solve a real detection blind spot (explained below)                                                         |
| **Grafana / Loki**             | Log correlation and visualization             | Already deployed in Phase 2 for individual tool logs; extended here to build a genuine multi-source correlated timeline, the way a real SOC analyst would investigate an incident |

## Architecture

```
                         LAN (192.168.12.0/24)
                                 |
        +------------------------+------------------------+
        |                        |                         |
   Docker Host              Samba AD DC              Windows Laptop
   192.168.12.140           192.168.12.150            (domain-joined)
        |                        |                         |
     Pi-hole                 Samba DNS                 CONTOSO\jsmith
   dnscrypt-proxy          Kerberos / LDAP             CONTOSO\bwilson
   Fail2Ban                     |
   UFW + threat intel      +----+-----+
        |                  |          |
   Suricata / Zeek    Suricata     Zeek
   (host, wlan0)      sidecar      sidecar
        |             (samba_dc netns, eth0)
        +--------------------+---------------------+
                              |
                        Loki  →  Grafana
                     (correlated dashboard,
                      embedded in custom Flask UI)
```

---

## Part 1 — Fail2Ban

**What it does:** monitors SSH login attempts and automatically bans an IP address after too many failed logins in a short window.

**Why Fail2Ban specifically:** it is lightweight, well-documented, and exactly what a real small business or home SOC would deploy first.

### Setup

Installed via apt and configured through `jail.local` (never edit `jail.conf` directly — it gets overwritten on updates):

```bash
sudo apt install fail2ban
sudo nano /etc/fail2ban/jail.local
```

Relevant section:

```ini
[sshd]
enabled = true
bantime = 1h
findtime = 10m
maxretry = 5
```

This means: if an IP fails to log in 5 times within a 10-minute window, it gets banned for 1 hour.

```bash
sudo systemctl restart fail2ban
sudo systemctl status fail2ban
```

### Live test

To actually prove this works (not just that the service is running), I deliberately failed SSH login 5 times from a separate machine on the network:

```bash
ssh <name>@<IP>
# entered a wrong password 5 times
```

Then confirmed the ban landed:

```bash
sudo fail2ban-client status sshd
```

The attacking machine's IP showed up under "Banned IP list" — full loop confirmed, not just configured.

To reverse a ban (useful when testing against your own devices):

```bash
sudo fail2ban-client set sshd unbanip <IP_ADDRESS>
```

<img width="975" height="304" alt="image" src="https://github.com/user-attachments/assets/c7c899d9-fc40-46c9-b44f-7b4068cd6d5c" />

Figure 1: Fail2ban status


<img width="694" height="210" alt="image" src="https://github.com/user-attachments/assets/f0ff0cdd-3bf2-42b6-aa91-5b2e93ee0109" />

Figure 2: Fail2ban Laptop IP banned

---

## Part 2 — Automated Threat Intelligence Feeds

**What it does:** pulls live malicious domain and IP lists from two free, no-API-key-required sources — [URLhaus](https://urlhaus.abuse.ch/) (malware-hosting domains) and Emerging Threats' Compromised IPs list — and automatically enforces them via Pi-hole (domains) and UFW (IPs).

**Why these specific sources:** both are actively maintained, real-world threat feeds used by actual security teams, and neither requires signing up for an API key or paying.

### The script

`threat_feed_update.py` fetches both feeds and writes:

- Domains → `threat_feed.list`
- IPs → `threat_feed_ips.list`

The domain list gets added to Pi-hole as a custom blocklist (via its gravity database), and the IP list gets applied as UFW deny rules via a second script, `threat_ip_block.py`.

**A real mistake worth documenting:** on the first attempt, I accidentally added the domain list to Pi-hole as an _allowlist_ instead of a _blocklist_ — same UI, one wrong click. I caught this by checking gravity's own log output, which explicitly logs whether it's "blocking" or "allowing" each list, and fixed it from there.
### Automation

All three steps run daily via cron, in sequence, each 15 minutes apart so downstream steps always have fresh input:

```bash
0 6 * * * /usr/bin/python3 /home/nishant/pihole/scripts/threat_feed_update.py >> /home/nishant/pihole/scripts/threat_feed.log 2>&1
15 6 * * * /usr/bin/python3 /home/nishant/pihole/scripts/threat_ip_block.py >> /home/nishant/pihole/scripts/threat_ip_block.log 2>&1
30 6 * * * pihole updateGravity >> /home/nishant/pihole/scripts/gravity_update.log 2>&1
```

<img width="975" height="675" alt="image" src="https://github.com/user-attachments/assets/2757a54d-53c7-4b3d-b6a7-8c32b810aef0" />

Figure 3: Pi-hole threat feed blocked list


<img width="834" height="623" alt="image" src="https://github.com/user-attachments/assets/1c67c976-e54b-40b6-b73e-209688dd50d8" />

Figure 4: UFW showing the IP block rules – deny list

---

## Part 3 — WireGuard VPN

**What it does:** a WireGuard tunnel between the Pi and a Windows laptop.

**Important honesty note:** this is deliberately **not** a real remote-access replacement for Tailscale (already deployed in Phase 1). My home internet (T-Mobile Home Internet) uses CGNAT, so true public exposure isn't possible without a cloud relay — which I chose not to set up here for cost/scope reasons. This section exists specifically as a **protocol-level skills demonstration**: proving I understand how WireGuard actually works under the hood (keypair generation, peer configuration, tunnel interfaces) rather than just clicking through a GUI installer.

### Server setup (Pi)

```bash
sudo apt install wireguard
wg genkey | sudo tee /etc/wireguard/server_private.key | wg pubkey | sudo tee /etc/wireguard/server_public.key
```

`/etc/wireguard/wg0.conf` (real keys replaced with placeholders below — see `wireguard/wg0.conf.example` in this repo for the sanitized version):

```ini
[Interface]
PrivateKey = <SERVER_PRIVATE_KEY>
Address = 10.10.0.1/24
ListenPort = 51820
SaveConfig = false

[Peer]
PublicKey = <CLIENT_PUBLIC_KEY>
AllowedIPs = 10.10.0.2/32
```

```bash
sudo ufw allow 51820/udp
sudo sysctl -w net.ipv4.ip_forward=1
sudo wg-quick up wg0
```

### Client setup (Windows)

Generated a client keypair, then built a matching config — deliberately scoped `AllowedIPs` to just the tunnel subnet (`10.10.0.0/24`), **not** a full-traffic VPN redirect, since this isn't meant to route all internet traffic:

```ini
[Interface]
PrivateKey = <CLIENT_PRIVATE_KEY>
Address = 10.10.0.2/32

[Peer]
PublicKey = <SERVER_PUBLIC_KEY>
Endpoint = 192.168.xx.xxx:51820
AllowedIPs = 10.10.0.0/24
```

Imported into the official WireGuard Windows app and activated the tunnel.

### Verification

On the Pi:

```bash
sudo wg show
```

Showed the peer with a recent handshake and active data transfer.

From Windows:

```powershell
ping 10.10.0.1
```

Clean replies, 0% packet loss — full tunnel confirmed working in both directions.

<img width="894" height="242" alt="image" src="https://github.com/user-attachments/assets/f453e6c3-4688-487d-a136-74e5cd482656" />

Figure 5: Wireguard an active peer with a recent handshake and data transfer – wg show


<img width="935" height="422" alt="image" src="https://github.com/user-attachments/assets/6e882e1b-565d-4eb9-b098-cc44294c8b93" />

Figure 6: Wireguard successful ping from windows laptop through the tunnel

---

## Part 4 — Active Directory Lab (Samba AD DC)

This was the largest and most technically involved part of Phase 3. It's a real, functioning Active Directory domain — the same technology that runs corporate networks everywhere — built to eventually serve as a target for the attack simulation in Part 5.

### Why Samba, not Windows Server

The Pi 5 runs an ARM64 chip. Windows Server only ships for x86-64, and running it via emulation on a Pi is impractically slow — it would effectively be unusable for live testing. Samba's AD DC mode implements the actual Active Directory protocols (Kerberos, LDAP, DNS, SMB) and has native ARM64 builds, making it the only realistic option for a genuinely functional AD domain on this hardware.

### Domain naming

Used `contoso.local` which is the same placeholder domain Microsoft itself uses throughout its own official documentation and training materials. Using an industry-standard placeholder.

### Networking: the ipvlan decision

The Pi connects to its network over WiFi (`wlan0`) — its Ethernet port isn't in use. Docker's two options for giving a container its own real LAN IP are **macvlan** and **ipvlan**. Macvlan works by giving each container a fake MAC address, but most WiFi drivers and access points filter out frames with MAC addresses they don't recognize, making macvlan unreliable over WiFi. **ipvlan**, by contrast, shares the host's real MAC address and only varies the IP layer, which plays correctly with WiFi.

```bash
docker network create -d ipvlan \
  --subnet=192.168.xx.x/24 \
  --gateway=192.168.xx.x \
  -o parent=wlan0 \
  -o ipvlan_mode=l2 \
  samba_net
```

### Standing up the container

The first attempt used an AMD64 only Samba AD image, which Docker ran through QEMU emulation on the Pi's ARM64 chip. I switched to `diegogslomp/samba-ad-dc:arm64`, a natively built ARM64 image as this was a better fit for this project:

```bash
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
  diegogslomp/samba-ad-dc:arm64
```

### Problem 1 — Pi-hole wasn't forwarding to Samba's DNS

Pi-hole v6 no longer auto-loads custom `dnsmasq.d` config files by default (a behavior change from earlier versions). Had to explicitly enable it in Pi-hole's own config (`pihole.toml`):

```bash
sudo sed -i 's/etc_dnsmasq_d = false/etc_dnsmasq_d = true/' /home/nishant/pihole/etc-pihole/pihole.toml
docker restart pihole
```

Then added a conditional-forward rule so anything under `contoso.local` gets sent to Samba, while everything else keeps going through the normal upstream:

```
server=/contoso.local/192.168.12.150
```

### Problem 2 — the host couldn't reach the Samba container at all

This was the harder one. `ping 192.168.12.150` from the Pi itself failed with "Destination Host Unreachable" — even though Samba's DNS, Kerberos, and LDAP all worked perfectly when tested _from inside the container_. This ruled out Samba itself being broken and pointed at the network layer instead.

**Root cause:** Docker's ipvlan driver doesn't automatically let the _host_ route to containers on its own ipvlan network — only other containers on that same network, and outbound traffic to the wider LAN, work by default. The host is effectively "outside" its own ipvlan segment.

**Fix:** created a second ipvlan interface, this time attached directly to the host itself, giving it a second identity on the same L2 segment:

```bash
sudo ip link add ipvlan-shim link wlan0 type ipvlan mode l2
sudo ip addr add 192.168.12.151/32 dev ipvlan-shim
sudo ip link set ipvlan-shim up
sudo ip route add 192.168.12.150/32 dev ipvlan-shim
```

Made this persistent across reboots via a systemd service (`samba-ad/ipvlan-shim.service` in this repo):

```bash
sudo systemctl enable ipvlan-shim.service
```

After this, `ping 192.168.12.150` from the host succeeded cleanly, and the full DNS chain (A record, LDAP SRV, Kerberos SRV) resolved correctly through Pi-hole end-to-end.

### Creating test AD objects

Rather than leaving the domain empty, I populated it with a small, realistic structure — an OU, a handful of users, and a group — specifically so there'd be real targets for the attack simulation in Part 5:

```bash
docker exec -it samba_dc samba-tool ou create "OU=Employees,DC=contoso,DC=local"

docker exec -it samba_dc samba-tool user create jsmith '<PASSWORD>' --given-name=John --surname=Smith --userou=OU=Employees
docker exec -it samba_dc samba-tool user create agarcia '<PASSWORD>' --given-name=Ana --surname=Garcia --userou=OU=Employees

# Intentionally weak password — deliberately used later as the password-spray target
docker exec -it samba_dc samba-tool user create bwilson '<WEAK_PASSWORD>' --given-name=Bob --surname=Wilson --userou=OU=Employees

docker exec -it samba_dc samba-tool group create "Finance" --groupou=OU=Employees
docker exec -it samba_dc samba-tool group addmembers Finance jsmith,agarcia
```

### Joining a real Windows client to the domain

This demostrates that a real Windows machine can successfully find, authenticate against, and join this domain, just like a workstation on a real company network.

**Step 1 — point Windows at Pi-hole for DNS.** Windows needs to resolve AD's SRV records to find the domain controller, so its DNS server has to be Pi-hole, not the router.

Open the network adapter settings:

```
Win + R → ncpa.cpl → Enter
```

Right-click the active Wi-Fi adapter → **Properties** → double-click **Internet Protocol Version 4 (TCP/IPv4)** → select **"Use the following DNS server addresses"**:

- Preferred DNS: `192.168.xx.xxx` (the Pi / Pi-hole)
- Alternate DNS: `1.1.1.1` (fallback, so normal browsing still works if the Pi is ever offline)

**Step 2 — flush and renew, to make sure the new DNS setting actually takes effect immediately:**

```powershell
ipconfig /flushdns
ipconfig /release
ipconfig /renew
ipconfig /all
```

Confirmed the DNS Servers line now showed `192.168.xx.xxx`, then verified resolution actually worked before attempting the join:

```powershell
nslookup contoso.local
nslookup -type=SRV _ldap._tcp.dc._msdcs.contoso.local
```

**Step 3 — join the domain.**

```
Win + R → sysdm.cpl → Enter
```

Computer Name tab → **Change...** → select **Domain**, type `contoso.local` → OK.

Entered credentials when prompted (`administrator` / the AD admin password). A brief "Welcome to the contoso.local domain" dialog appears — this confirms the join itself succeeded, immediately followed by a prompt to restart. Restarted to complete the join.

**A recurring quirk worth noting:** Windows sometimes resets the manually-set DNS server back to the router's default after this kind of restart. If a domain related action starts failing again unexpectedly after a reboot, re-checking `ipconfig /all` for the DNS Servers line first (before assuming something bigger broke) saved a lot of time.

**Step 4 — log in as a real domain user**, not just the admin, to prove normal user authentication works end-to-end. At the lock screen: **Other user** → `CONTOSO\jsmith` → password.

Confirmed from inside Windows:

```powershell
whoami
```

Returned `contoso\jsmith` — proof of a successful domain login.

**Step 5 — confirm from the server side too.** The laptop should show up as a registered computer object in the domain:

```bash
docker exec samba_dc samba-tool computer list
```

Showed the laptop's hostname alongside `DC1$` (the domain controller's own machine account) — both server and client now agree the join is real.

<img width="619" height="378" alt="image" src="https://github.com/user-attachments/assets/462e2b5c-522c-4520-abf9-eebd5ce1fe24" />

Figure 7: Samba domain - Contoso welcome screen


<img width="642" height="573" alt="image" src="https://github.com/user-attachments/assets/1211da06-d2ca-4bd5-aebb-b0d44f1e1ebf" />

Figure 8: Samba domain Jsmith lock screen – login for first time


<img width="698" height="207" alt="image" src="https://github.com/user-attachments/assets/5fd26f3f-7fdd-4ea6-ab05-9f3672fd989e" />

Figure 9: Samaba domain Jsmith user – whoami


<img width="975" height="204" alt="image" src="https://github.com/user-attachments/assets/42885b8d-97bd-4e0c-9e71-174743f2c5fd" />

Figure 10: Laptop registered alongside DC1$ - samba computer list

---

## Part 5 — Attack Simulation

With a working AD domain in place, this part simulates real attacker techniques against it, using the same tools real penetration testers use.

### The attacker machine

A separate Kali Linux container, placed on the same network as the domain controller:

```bash
docker run -it --name attacker \
  --network samba_net \
  --ip 192.168.12.160 \
  kalilinux/kali-rolling /bin/bash
```

Installed Impacket (for Kerberoasting) and NetExec (for password spraying):

```bash
apt update && apt install -y python3-pip impacket-scripts krb5-user iputils-ping dnsutils git
pip3 install bloodhound --break-system-packages
```

### Kerberoasting — attempted, and honestly documented as a limitation

Kerberoasting exploits the fact that any authenticated domain user can request a Kerberos service ticket for any account with a Service Principal Name (SPN) set — and that ticket is encrypted with the target account's password hash, which can then be cracked offline. I set this up properly: added an SPN to the `jsmith` account, authenticated as the low-privilege `bwilson` account, and attempted to request the ticket:

```bash
python3 /usr/share/doc/python3-impacket/examples/GetUserSPNs.py CONTOSO.LOCAL/bwilson:<PASSWORD> -dc-ip 192.168.12.150 -request
```

SPN enumeration succeeded cleanly every time, but the actual ticket request consistently failed with:

```
Kerberos SessionError: KRB_AP_ERR_INAPP_CKSUM(Inappropriate type of checksum in message)
```

I isolated the issue by testing several possible causes:

- Reproduced identically across **two independent Kerberos client implementations** (Impacket and NetExec), ruling out a bug in one specific tool
- Reproduced across **two different Impacket versions** (a dev build and a stable release), ruling out a version-specific bug
- Tried forcing RC4 encryption via NTLM hash authentication instead of a plaintext password — same error
- Tried explicitly enabling legacy Kerberos encryption types in Samba's own config (`kerberos encryption types = legacy`) — same error
- Confirmed clock sync between attacker and DC was not the cause (a common false lead for Kerberos errors)

This consistently points to a genuine compatibility issue between Python based Kerberos client implementations and this specific Samba build's checksum validation, rather than a misconfiguration on my end.
<img width="975" height="247" alt="image" src="https://github.com/user-attachments/assets/fa68e8c4-58cf-4293-8a09-21e88aac5993" />

Figure 11: Kerberoasting error output – limitations 


### Password spraying — successful, and fully detected

Password spraying tries one (or a few) common passwords against many usernames — the opposite pattern from a traditional brute force, and much harder to detect with naive lockout policies. Since `bwilson` was deliberately created with a weak password, this became the realistic target.

```bash
netexec smb 192.168.12.150 -u usernames.txt -p passwords.txt --continue-on-success
```

Result: `bwilson:Summer2026` correctly identified as valid, every other user/password combination correctly rejected — no false positives, no false negatives.

<img width="975" height="344" alt="image" src="https://github.com/user-attachments/assets/0ac7e460-4820-4441-be30-487386b977c6" />

Figure 12: Kali Linux docker VM running attack password spray


### Discovering a real detection blind spot

Here's where things got genuinely interesting. After running the password spray, I checked Suricata and Zeek's logs expecting to see the attack and found nothing. Not a false negative on a specific rule; **zero packets at all** between the attacker container and Samba showed up anywhere.

I confirmed this properly rather than assuming a config error:

```bash
docker exec zeek bash -c "zeek-cut id.orig_h id.resp_h id.resp_p service < /zeek-logs/conn.log" | grep 192.168.12.160
```

This returned only the attacker container's outbound internet traffic (package installs, GitHub, etc.) and never a single packet to `192.168.12.150`. Meanwhile, traffic between the Pi host and Samba, and between the Windows laptop and Samba, both appeared in the logs completely normally.

**Root cause:** both the attacker container and Samba sit on the same ipvlan L2 network (`samba_net`). When two containers on the same L2 segment talk to each other, the Linux kernel's ipvlan driver switches that traffic directly at the driver level, so it never actually transits the physical `wlan0` interface that Suricata and Zeek were both watching. Host level network monitoring, by definition, can only see what crosses the interface it's attached to; this traffic simply never did.

### Fixing the blind spot

Rather than treating the host's network interface as the only vantage point, I deployed **sidecar containers** that share Samba's own network namespace directly, watching Samba's `eth0` from Samba's own perspective, so any traffic to or from it is captured regardless of where it originated:

```bash
docker run -d --name suricata-samba \
  --network container:samba_dc \
  --cap-add=NET_ADMIN --cap-add=NET_RAW --cap-add=SYS_NICE \
  --restart unless-stopped \
  -v ~/suricata-samba-logs:/var/log/suricata \
  -v ~/pihole/suricata-rules:/var/lib/suricata/rules \
  jasonish/suricata:latest -i eth0

docker run -d --name zeek-samba \
  --network container:samba_dc \
  --cap-add=NET_ADMIN --cap-add=NET_RAW \
  --restart unless-stopped \
  -v ~/zeek-samba-logs:/zeek-logs \
  -w /zeek-logs \
  zeek/zeek:latest zeek -i eth0 local
```

Re-ran the password spray and checked both sidecars:

```bash
docker exec suricata-samba tail -20 /var/log/suricata/fast.log
docker exec zeek-samba bash -c "zeek-cut id.orig_h id.resp_h id.resp_p service < /zeek-logs/conn.log" | grep 192.168.12.160
```

This time, both caught it cleanly — Suricata logged the full NTLM Session Setup Request/Challenge/Auth sequence, and Zeek logged every individual SMB connection from the attacker.

**One caveat worth documenting:** these sidecars bind to Samba's container ID at creation time (via `--network container:samba_dc`), not its name. If the Samba container is ever removed and recreated, both sidecars silently become orphaned and need to be recreated too — an inherent limitation of this networking mode, not something that's ever fully "fixed."

<img width="975" height="110" alt="image" src="https://github.com/user-attachments/assets/1695a20c-97ee-47f7-8ef7-b43faef5dfe8" />

Figure 13: Suricata sidecar catching the attack - alerts


<img width="941" height="939" alt="image" src="https://github.com/user-attachments/assets/041d0f35-4391-46a1-98ad-68b9dc8102fe" />

Figure 14: Zeek sidecar catching the attack

---

## Part 6 — Correlated SIEM Dashboard

Up to this point, Suricata, Zeek, and Cowrie each logged independently into Loki (set up back in Phase 2), but reconstructing what happened during an incident meant manually checking three separate log streams and piecing the timeline together by hand.

### The combined query

A single Loki query across all three log sources, sorted chronologically:

```
{job=~"suricata|zeek|cowrie"}
```

This alone turns three disconnected tools into one readable incident timeline.

### An attempted detour: getting Samba's own logs into Loki

I also tried getting Samba's internal application and Kerberos logs into this same view, via its `log file` smb.conf directive. This hit a dead end as Samba's core daemon and KDC logging continue writing to their own internal default location inside a Docker managed volume regardless of that directive. Rather than continuing to fight Samba's internal logging architecture, I switched to network-level detection instead (Suricata/Zeek, including the sidecars built in Part 5), which already fully captures every piece of Samba related activity.

### Alert volume panel

Added a second panel specifically to make attack spikes visually obvious:

```
sum(count_over_time({job="suricata"} | json | event_type="alert" [1m]))
```

Re-running the password spray produced a clearly visible spike on this graph, timestamped exactly when the attack ran.

### Embedding it into the custom dashboard

Rather than leaving this dashboard only inside Grafana, I embedded the correlated panel directly into the custom Flask SOC dashboard built in Phase 2, so everything lives in one place.

Enabled anonymous read-only access and iframe embedding on Grafana (scoped to viewer-only permissions, so nothing can be edited or deleted through the embed):

```bash
docker run -d --name grafana \
  --network host \
  --restart unless-stopped \
  -e "GF_AUTH_ANONYMOUS_ENABLED=true" \
  -e "GF_AUTH_ANONYMOUS_ORG_ROLE=Viewer" \
  -e "GF_SECURITY_ALLOW_EMBEDDING=true" \
  -v ~/pihole/grafana-data:/var/lib/grafana \
  grafana/grafana:latest
```

Added the iframe to the dashboard's HTML template:

```html
<div class="panel glass" style="grid-column: 1 / -1;">
  <div class="panel-title">Correlated Attack Timeline (Grafana)</div>
  <iframe
    src="http://192.168.xx.xxx:3000/d-solo/adzttml/suricata-alert-volume-dashboard?orgId=1&from=now-24h&to=now&timezone=browser&theme=dark&panelId=1&refresh=30s"
    width="100%"
    height="300"
    frameborder="0"
    style="border-radius: 8px;"
  >
  </iframe>
</div>
```

### Two follow-on issues, both worth documenting

**The dashboard container's template folder wasn't mounted as a volume.** Every HTML edit I made on the host filesystem was silently invisible to the running container, which had its own copy from when the image was built. Fixed by recreating the container with the templates folder properly mounted, which is a good reminder to check where a container actually reads its files from before assuming an edit will take effect.

**Grafana's port wasn't open in the firewall.** The panel loaded fine from the Pi's own browser but timed out from every other device. This was because UFW never had a rule for port 3000 in the first place. Fixed by opening it, scoped specifically to the LAN subnet rather than the whole internet:

```bash
sudo ufw allow from 192.168.12.0/24 to any port 3000 proto tcp
```

<img width="975" height="477" alt="image" src="https://github.com/user-attachments/assets/71169535-4a2c-4fae-aa0c-32fbaa789bbd" />

Figure 15: Grafana Suricata dashboard - timeline


<img width="975" height="579" alt="image" src="https://github.com/user-attachments/assets/f7b8bf59-8df1-4e73-a2c9-99a228a02c02" />
<img width="975" height="583" alt="image" src="https://github.com/user-attachments/assets/708dda3e-5799-4538-8d82-0a472e8382dd" />
<img width="975" height="406" alt="image" src="https://github.com/user-attachments/assets/9a8c8ab8-45d3-43d8-851a-7f9e1d72af40" />

Figure 16: SOC Home lab dashboard with Grafana dashboard embedded 

---

## Known limitations

- **Kerberoasting** does not currently work against this Samba build, due to a checksum interoperability issue between Python Kerberos client libraries and Samba's KDC (see Part 5 for the full investigation).
- **WireGuard** is local-only, not internet-reachable, due to CGNAT on this home internet connection.
- **Samba's own internal application/Kerberos logs** are not present in the Loki/Grafana correlation view (network-level detection covers the same activity instead — see Part 6).
- **Suricata/Zeek sidecar containers** must be manually recreated any time the Samba container itself is recreated, since they bind to its container ID rather than its name.

## Project structure

```
SOC-Attack-Simulation-Lab/
├── README.md
├── screenshots/
├── fail2ban/
│   └── jail.local
├── threat-intel/
│   ├── threat_feed_update.py
│   └── threat_ip_block.py
├── wireguard/
│   └── wg0.conf.example
├── samba-ad/
│   ├── docker-run-samba.sh
│   ├── ipvlan-network-setup.sh
│   ├── ipvlan-shim.service
│   ├── conditional-forwarding.conf
│   └── create-test-ad-objects.sh
├── attack-simulation/
│   ├── docker-run-attacker.sh
│   ├── krb5.conf.example
│   ├── usernames.txt
│   ├── passwords.txt
│   └── suricata-zeek-sidecars.sh
└── correlation-dashboard/
    ├── grafana-panel-queries.md
    └── dashboard-iframe-snippet.html
```

## References

- [Samba Wiki — Active Directory Domain Controller](https://wiki.samba.org/index.php/Setting_up_Samba_as_an_Active_Directory_Domain_Controller)
- [Fail2Ban Documentation](https://github.com/fail2ban/fail2ban)
- [WireGuard Official Documentation](https://www.wireguard.com/)
- [Impacket (Fortra)](https://github.com/fortra/impacket)
- [NetExec](https://github.com/Pennyw0rth/NetExec)
- [URLhaus](https://urlhaus.abuse.ch/)
- [Emerging Threats Rules](https://rules.emergingthreats.net/)
- [Grafana Loki Documentation](https://grafana.com/docs/loki/latest/)
- [Docker ipvlan networking](https://docs.docker.com/engine/network/drivers/ipvlan/)
