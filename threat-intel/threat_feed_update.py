import urllib.request
import subprocess
from datetime import datetime

URLHAUS_URL = "https://urlhaus.abuse.ch/downloads/hostfile/"
ET_COMPROMISED_URL = "https://rules.emergingthreats.net/blockrules/compromised-ips.txt"

OUTPUT_FILE = "/home/nishant/pihole/etc-pihole/threat_feed.list"

def fetch(url):
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
        with urllib.request.urlopen(req, timeout=15) as response:
            return response.read().decode("utf-8", errors="ignore")
    except Exception as e:
        print(f"Failed to fetch {url}: {e}")
        return ""

def parse_urlhaus(content):
    # Format: "0.0.0.0 baddomain.com"
    domains = set()
    for line in content.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) == 2:
            domains.add(parts[1])
    return domains

def parse_et_ips(content):
    # Format: one IP per line, no domain names - these go in a SEPARATE ip-based list
    ips = set()
    for line in content.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        ips.add(line)
    return ips

def main():
    urlhaus_domains = parse_urlhaus(fetch(URLHAUS_URL))
    et_ips = parse_et_ips(fetch(ET_COMPROMISED_URL))

    with open(OUTPUT_FILE, "w") as f:
        f.write(f"# Threat intel feed - last updated {datetime.now().isoformat()}\n")
        f.write(f"# Source: URLhaus (malware-hosting domains)\n")
        for domain in sorted(urlhaus_domains):
            f.write(f"{domain}\n")

    ip_output_file = OUTPUT_FILE.replace(".list", "_ips.list")
    with open(ip_output_file, "w") as f:
        f.write(f"# Threat intel feed - last updated {datetime.now().isoformat()}\n")
        f.write(f"# Source: Emerging Threats (compromised/malicious IPs)\n")
        for ip in sorted(et_ips):
            f.write(f"{ip}\n")

    print(f"Updated: {len(urlhaus_domains)} domains (URLhaus), {len(et_ips)} IPs (ET Compromised)")

if __name__ == "__main__":
    main()
