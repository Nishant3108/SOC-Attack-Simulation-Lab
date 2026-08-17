import subprocess

IP_LIST_FILE = "/home/nishant/pihole/etc-pihole/threat_feed_ips.list"

def get_current_denied_ips():
    result = subprocess.run(["sudo", "ufw", "status"], capture_output=True, text=True)
    denied = set()
    for line in result.stdout.splitlines():
        if "DENY" in line:
            parts = line.split()
            if parts:
                denied.add(parts[0])
    return denied

def main():
    with open(IP_LIST_FILE) as f:
        threat_ips = {line.strip() for line in f if line.strip() and not line.startswith("#")}

    already_blocked = get_current_denied_ips()
    new_ips = threat_ips - already_blocked

    added = 0
    for ip in new_ips:
        result = subprocess.run(["sudo", "ufw", "deny", "from", ip], capture_output=True, text=True)
        if result.returncode == 0:
            added += 1

    print(f"Added {added} new UFW deny rules ({len(threat_ips)} total threat IPs, {len(already_blocked)} already blocked)")

if __name__ == "__main__":
    main()
