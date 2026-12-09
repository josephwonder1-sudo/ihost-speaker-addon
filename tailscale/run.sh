#!/bin/bash
# Tailscale for Home Assistant on 32-bit iHost.
HOSTNAME=$(jq -r '.hostname // "homeassistant"' /data/options.json 2>/dev/null)
mkdir -p /var/run/tailscale /data/tailscale
echo "Starting Tailscale..."
tailscaled --state=/data/tailscale/tailscaled.state --statedir=/data/tailscale \
  --socket=/var/run/tailscale/tailscaled.sock --port=41641 &
for i in $(seq 1 30); do tailscale status >/dev/null 2>&1 && break; [ -S /var/run/tailscale/tailscaled.sock ] && break; sleep 1; done
sleep 2
tailscale up --hostname="$HOSTNAME" --accept-dns=false --timeout=5s >/tmp/up.log 2>&1
while true; do
  if tailscale status --json | jq -e '.BackendState=="Running"' >/dev/null 2>&1; then
    IP=$(tailscale ip -4 | head -1)
    echo "CONNECTED: open http://$IP:8123 (or http://$HOSTNAME:8123) from any device signed in to your Tailscale."
    break
  fi
  URL=$(tailscale status --json 2>/dev/null | jq -r '.AuthURL // empty')
  [ -z "$URL" ] && { tailscale up --hostname="$HOSTNAME" --accept-dns=false --timeout=5s >/tmp/up.log 2>&1; URL=$(grep -o 'https://login.tailscale.com/[^ ]*' /tmp/up.log | head -1); }
  [ -n "$URL" ] && echo "LOGIN NEEDED: open this link and sign in: $URL"
  sleep 20
done
wait
