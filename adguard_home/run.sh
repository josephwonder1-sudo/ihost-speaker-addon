#!/bin/bash
# AdGuard Home for the iHost. The web UI is only reachable through Home Assistant (ingress), which handles login.
set -u
CONF=/data/AdGuardHome.yaml
MON=$(jq -r '.monitor_mode // true' /data/options.json)
if [ ! -f "$CONF" ]; then
  echo "First start: writing the initial configuration"
  cat > "$CONF" <<YAML
http:
  address: 172.30.32.1:8099
users: []
dns:
  bind_hosts:
    - 0.0.0.0
  port: 53
  upstream_dns:
    - https://cloudflare-dns.com/dns-query
    - https://dns.quad9.net/dns-query
  upstream_mode: load_balance
  bootstrap_dns:
    - 1.1.1.1
    - 9.9.9.9
  fallback_dns:
    - 1.1.1.1
  ratelimit: 0
  cache_size: 4194304
querylog:
  enabled: true
  file_enabled: true
  interval: 72h
statistics:
  enabled: true
  interval: 72h
filtering:
  protection_enabled: false
  filtering_enabled: true
  parental_enabled: false
  safebrowsing_enabled: true
filters:
  - enabled: true
    url: https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt
    name: AdGuard DNS filter
    id: 1
schema_version: 28
YAML
fi
# monitor mode = log everything, block nothing (the option wins on every start)
if [ "$MON" = true ]; then sed -i 's/^\(\s*protection_enabled:\).*/\1 false/' "$CONF"; echo "Monitor mode: logging only, nothing is blocked"; fi
echo "Starting AdGuard Home $(/opt/AdGuardHome/AdGuardHome --version | head -1)"
exec /opt/AdGuardHome/AdGuardHome -c "$CONF" -w /data --no-check-update
