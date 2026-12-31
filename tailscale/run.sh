#!/bin/bash
# Tailscale for Home Assistant on 32-bit iHost:
#  - remote access to Home Assistant (100.x address)
#  - optional exit node (use the home internet connection from anywhere)
#  - self-healing health loop every 60 s
#  - status sensors + exit-node switch in Home Assistant over MQTT (if the broker exists)
set -u
[ -z "${SUPERVISOR_TOKEN:-}" ] && [ -f /run/s6/container_environment/SUPERVISOR_TOKEN ] && \
  SUPERVISOR_TOKEN=$(cat /run/s6/container_environment/SUPERVISOR_TOKEN)
OPT=/data/options.json
HOSTNAME=$(jq -r '.hostname // "homeassistant"' "$OPT" 2>/dev/null)
# The switch in Home Assistant saves its choice in /data/exit_node; the add-on option is only the first default.
[ -f /data/exit_node ] || jq -r '.exit_node // false' "$OPT" > /data/exit_node
B=tailscale_ihost
log() { echo "$(date '+%F %T') $*"; }

# ---------- MQTT (optional: the VPN keeps working without it) ----------
MQTT=0; H=""; P=""; U=""; W=""
MQ=$(curl -s -m 10 -H "Authorization: Bearer ${SUPERVISOR_TOKEN:-}" http://supervisor/services/mqtt 2>/dev/null)
H=$(echo "$MQ" | jq -r '.data.host // empty' 2>/dev/null)
if [ -n "$H" ]; then
  P=$(echo "$MQ" | jq -r '.data.port'); U=$(echo "$MQ" | jq -r '.data.username'); W=$(echo "$MQ" | jq -r '.data.password')
  MQTT=1; log "MQTT broker found: status sensors enabled"
else
  log "No MQTT broker: status sensors disabled (VPN still works)"
fi
pub() { [ "$MQTT" = 1 ] && mosquitto_pub -h "$H" -p "$P" -u "$U" -P "$W" -r -t "$1" -m "$2" 2>/dev/null; return 0; }

discovery() {
  local D='{"identifiers":["tailscale_ihost"],"name":"Tailscale (iHost)","manufacturer":"Tailscale","model":"VPN / exit node"}'
  local A="\"availability_topic\":\"$B/status\",\"device\":$D"
  pub "homeassistant/binary_sensor/${B}_online/config" "{\"name\":\"VPN online\",\"unique_id\":\"${B}_online\",\"object_id\":\"tailscale_vpn_online\",\"state_topic\":\"$B/online\",\"device_class\":\"connectivity\",$A}"
  pub "homeassistant/switch/${B}_exit_node/config" "{\"name\":\"Exit node\",\"unique_id\":\"${B}_exit_node\",\"object_id\":\"tailscale_exit_node\",\"command_topic\":\"$B/exit_node/set\",\"state_topic\":\"$B/exit_node\",\"payload_on\":\"true\",\"payload_off\":\"false\",\"icon\":\"mdi:earth-arrow-right\",$A}"
  pub "homeassistant/binary_sensor/${B}_approved/config" "{\"name\":\"Exit node approved\",\"unique_id\":\"${B}_approved\",\"object_id\":\"tailscale_exit_node_approved\",\"state_topic\":\"$B/approved\",\"icon\":\"mdi:shield-check\",$A}"
  pub "homeassistant/sensor/${B}_connection/config" "{\"name\":\"Connection\",\"unique_id\":\"${B}_connection\",\"object_id\":\"tailscale_connection\",\"state_topic\":\"$B/connection\",\"icon\":\"mdi:lan-connect\",$A}"
  pub "homeassistant/sensor/${B}_ip/config" "{\"name\":\"Tailscale IP\",\"unique_id\":\"${B}_ip\",\"object_id\":\"tailscale_ip\",\"state_topic\":\"$B/ip\",\"icon\":\"mdi:ip-network\",\"entity_category\":\"diagnostic\",$A}"
  pub "homeassistant/sensor/${B}_problem/config" "{\"name\":\"Problem\",\"unique_id\":\"${B}_problem\",\"object_id\":\"tailscale_problem\",\"state_topic\":\"$B/problem\",\"icon\":\"mdi:alert-circle-outline\",$A}"
  pub "homeassistant/sensor/${B}_funnel/config" "{\"name\":\"Funnel (Claude connector)\",\"unique_id\":\"${B}_funnel\",\"object_id\":\"tailscale_funnel\",\"state_topic\":\"$B/funnel\",\"icon\":\"mdi:web\",$A}"
  pub "homeassistant/sensor/${B}_repairs/config" "{\"name\":\"Self-repairs\",\"unique_id\":\"${B}_repairs\",\"object_id\":\"tailscale_self_repairs\",\"state_topic\":\"$B/repairs\",\"icon\":\"mdi:wrench-clock\",\"entity_category\":\"diagnostic\",$A}"
}

# Listens for the Home Assistant switch; "offline" is published automatically if this add-on dies.
listener() {
  while true; do
    mosquitto_sub -h "$H" -p "$P" -u "$U" -P "$W" -t "$B/exit_node/set" \
      --will-topic "$B/status" --will-payload offline --will-retain 2>/dev/null | while read -r v; do
        case "$v" in true|ON|on) v=true ;; *) v=false ;; esac
        echo "$v" > /data/exit_node; log "Exit node switched to $v from Home Assistant"
        apply_exit; pub "$B/exit_node" "$v"
      done
    sleep 5
  done
}

# ---------- Tailscale ----------
start_daemon() {
  mkdir -p /var/run/tailscale /data/tailscale
  tailscaled --state=/data/tailscale/tailscaled.state --statedir=/data/tailscale \
    --socket=/var/run/tailscale/tailscaled.sock --port=41641 &
  DPID=$!
  for i in $(seq 1 30); do [ -S /var/run/tailscale/tailscaled.sock ] && break; sleep 1; done
  sleep 2
}
bring_up() { tailscale up --hostname="$HOSTNAME" --accept-dns=false --timeout=10s >/tmp/up.log 2>&1; }
apply_exit() {
  local en; en=$(cat /data/exit_node)
  if [ "$en" = true ] && [ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null)" != 1 ]; then
    sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || log "WARNING: IP forwarding is off and cannot be turned on from the add-on"
  fi
  tailscale set --advertise-exit-node="$en" >/tmp/set.log 2>&1 || log "Could not set exit node: $(cat /tmp/set.log)"
}

FP=$(jq -r '.funnel_port // 0' "$OPT")
apply_funnel() { # publish one local port (the Claude connector) on https://<name>.ts.net via Tailscale Funnel
  if [ "${FP:-0}" -gt 0 ] 2>/dev/null; then
    if timeout 20 tailscale funnel --bg --yes "http://127.0.0.1:$FP" >/tmp/funnel.log 2>&1 || timeout 20 tailscale funnel --bg "http://127.0.0.1:$FP" >/tmp/funnel.log 2>&1; then
      FURL=$(tailscale funnel status 2>/dev/null | grep -oE 'https://[^ ]+' | head -1); log "FUNNEL ON: ${FURL:-?} -> port $FP"; pub "$B/funnel" "${FURL:-on}"
    else log "FUNNEL FAILED: $(tr '\n' ' ' </tmp/funnel.log | cut -c1-300)"; pub "$B/funnel" "failed: enable HTTPS + Funnel in the Tailscale admin console"; fi
  else timeout 10 tailscale funnel --https=443 off >/dev/null 2>&1; pub "$B/funnel" off; fi
}

start_daemon
bring_up
[ "$MQTT" = 1 ] && { discovery; pub "$B/status" online; listener & }

REPAIRS=0; [ -f /data/repairs ] && REPAIRS=$(cat /data/repairs)
OFFLINE=0; RESTARTS=0; FIRST=1
repaired() { REPAIRS=$((REPAIRS+1)); echo "$REPAIRS" > /data/repairs; pub "$B/repairs" "$REPAIRS"; log "SELF-REPAIR: $*"; }

# ---------- Health loop (every 60 s) ----------
while true; do
  # 1. Daemon alive?
  if ! kill -0 "$DPID" 2>/dev/null; then
    RESTARTS=$((RESTARTS+1))
    if [ "$RESTARTS" -gt 3 ]; then log "tailscaled keeps crashing; exiting so the Supervisor watchdog restarts the add-on"; pub "$B/status" offline; exit 1; fi
    repaired "tailscaled stopped, restarting it"; start_daemon; bring_up
  fi
  ST=$(tailscale status --json 2>/dev/null)
  STATE=$(echo "$ST" | jq -r '.BackendState // "Unknown"' 2>/dev/null)
  PROBLEM=OK
  case "$STATE" in
    Running)
      [ "$FIRST" = 1 ] && { log "CONNECTED: open http://$(tailscale ip -4 | head -1):8123 from any device in your Tailscale"; FIRST=0; apply_exit; apply_funnel; }
      if [ "$(echo "$ST" | jq -r '.Self.Online')" = true ]; then OFFLINE=0; else OFFLINE=$((OFFLINE+1)); fi
      if [ "$OFFLINE" -ge 3 ]; then repaired "offline for 3 minutes, reconnecting"; tailscale down >/dev/null 2>&1; sleep 2; bring_up; apply_exit; OFFLINE=0; fi
      ;;
    NeedsLogin)
      URL=$(echo "$ST" | jq -r '.AuthURL // empty'); [ -z "$URL" ] && { bring_up; URL=$(grep -o 'https://login.tailscale.com/[^ ]*' /tmp/up.log | head -1); }
      PROBLEM="Needs login: ${URL:-open the add-on log}"; log "LOGIN NEEDED: $URL" ;;
    Stopped|NoState|Starting|Unknown)
      repaired "state $STATE, bringing Tailscale up"; bring_up ;;
  esac
  # Funnel wanted but gone (e.g. after a reset) -> re-apply
  if [ "$STATE" = Running ] && [ "${FP:-0}" -gt 0 ] 2>/dev/null && ! tailscale funnel status 2>/dev/null | grep -q "127.0.0.1:$FP"; then repaired "funnel was off, re-applying"; apply_funnel; fi
  EN=$(cat /data/exit_node)
  # Exit node wanted but not advertised (e.g. after a reset) -> fix it.
  ADV=$(tailscale debug prefs 2>/dev/null | jq -r '(.AdvertiseRoutes // []) | index("0.0.0.0/0") != null' 2>/dev/null)
  if [ "$STATE" = Running ] && [ "$EN" = true ] && [ "$ADV" != true ]; then repaired "exit node was not advertised, re-applying"; apply_exit; fi
  APPROVED=$(echo "$ST" | jq -r '(.Self.AllowedIPs // []) | index("0.0.0.0/0") != null' 2>/dev/null)
  [ "$PROBLEM" = OK ] && [ "$EN" = true ] && [ "$APPROVED" != true ] && PROBLEM="Exit node waiting for approval in the Tailscale admin console"
  [ "$PROBLEM" = OK ] && [ "$EN" = true ] && [ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null)" != 1 ] && PROBLEM="IP forwarding is off on the host"
  CONN=$(echo "$ST" | jq -r '[.Peer[]? | select(.Online)] as $p | if ($p|length)==0 then "no devices online" elif ([$p[] | select((.CurAddr // "") != "")]|length)>0 then "direct" else "relay (slower)" end' 2>/dev/null)
  [ "$STATE" = Running ] && ONL=ON || ONL=OFF
  pub "$B/status" online; pub "$B/online" "$ONL"; pub "$B/exit_node" "$EN"
  pub "$B/approved" "$([ "$APPROVED" = true ] && echo ON || echo OFF)"
  pub "$B/connection" "${CONN:-unknown}"; pub "$B/ip" "$(tailscale ip -4 2>/dev/null | head -1)"
  pub "$B/problem" "$PROBLEM"; pub "$B/repairs" "$REPAIRS"
  sleep 60
done
