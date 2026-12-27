#!/bin/bash
# Router monitor for Huawei ONT (HG8145 family): MQTT sensors + restart button. Login comes from the add-on options (typed by the user).
set -u
O=/data/options.json
GW=$(ip -4 route | awk '/^default/ && !/docker|hassio/ {print $3; exit}')
RU=$(jq -r '.router_user // empty' $O); RP=$(jq -r '.router_password // empty' $O)
TRACK=$(jq -r '(.track_macs // []) | map(ascii_downcase) | join(" ")' $O)
for f in /run/s6/container_environment/SUPERVISOR_TOKEN /var/run/s6/container_environment/SUPERVISOR_TOKEN; do [ -z "${SUPERVISOR_TOKEN:-}" ] && [ -r "$f" ] && SUPERVISOR_TOKEN=$(cat "$f"); done
SUPERVISOR_TOKEN=${SUPERVISOR_TOKEN:-${HASSIO_TOKEN:-}}
[ -z "$SUPERVISOR_TOKEN" ] && echo "Router monitor: no Supervisor token; env has: $(env | cut -d= -f1 | grep -iE "token|super|hassio" | tr "\n" " ")"
MQ=$(curl -s -H "Authorization: Bearer $SUPERVISOR_TOKEN" http://supervisor/services/mqtt | jq -r '.data // empty')
[ -z "$MQ" ] && { echo "Router monitor: no MQTT broker, stopping"; exit 0; }
H=$(echo "$MQ"|jq -r .host); P=$(echo "$MQ"|jq -r .port); U=$(echo "$MQ"|jq -r .username); W=$(echo "$MQ"|jq -r .password)
B=homenet; CJ=/tmp/rcj; RESET_PAGE=""; RESET_ACTION=""
pub(){ mosquitto_pub -h "$H" -p "$P" -u "$U" -P "$W" -r -t "$1" -m "$2"; }
dec(){ printf '%b' "$(printf %s "$1" | sed 's/\\\\/\\/g')"; }
DEV='{"identifiers":["homenet_router"],"name":"Router (Huawei)","manufacturer":"Huawei","model":"HG8145B7N-50"}'
AV="\"availability_topic\":\"$B/status\""
disc(){ pub "homeassistant/$1/$2/config" "$3"; }
disc binary_sensor homenet_internet "{\"name\":\"Internet\",\"unique_id\":\"homenet_internet\",\"object_id\":\"router_internet\",\"device_class\":\"connectivity\",\"state_topic\":\"$B/internet\",$AV,\"device\":$DEV}"
disc sensor homenet_ping "{\"name\":\"Internet ping\",\"unique_id\":\"homenet_ping\",\"object_id\":\"router_ping\",\"unit_of_measurement\":\"ms\",\"state_class\":\"measurement\",\"state_topic\":\"$B/ping\",$AV,\"device\":$DEV}"
disc sensor homenet_rx "{\"name\":\"Fibre signal RX\",\"unique_id\":\"homenet_rx\",\"object_id\":\"router_fibre_rx\",\"unit_of_measurement\":\"dBm\",\"device_class\":\"signal_strength\",\"state_class\":\"measurement\",\"state_topic\":\"$B/rx\",$AV,\"device\":$DEV}"
disc sensor homenet_tx "{\"name\":\"Fibre signal TX\",\"unique_id\":\"homenet_tx\",\"object_id\":\"router_fibre_tx\",\"unit_of_measurement\":\"dBm\",\"device_class\":\"signal_strength\",\"entity_category\":\"diagnostic\",\"state_topic\":\"$B/tx\",$AV,\"device\":$DEV}"
disc sensor homenet_temp "{\"name\":\"Fibre module temperature\",\"unique_id\":\"homenet_temp\",\"object_id\":\"router_temperature\",\"unit_of_measurement\":\"°C\",\"device_class\":\"temperature\",\"state_class\":\"measurement\",\"entity_category\":\"diagnostic\",\"state_topic\":\"$B/temp\",$AV,\"device\":$DEV}"
disc sensor homenet_optic "{\"name\":\"Fibre status\",\"unique_id\":\"homenet_optic\",\"object_id\":\"router_fibre_status\",\"icon\":\"mdi:fiber-manual-record\",\"state_topic\":\"$B/optic\",$AV,\"device\":$DEV}"
disc sensor homenet_devices "{\"name\":\"Devices online\",\"unique_id\":\"homenet_devices\",\"object_id\":\"router_devices_online\",\"icon\":\"mdi:devices\",\"state_class\":\"measurement\",\"state_topic\":\"$B/devices\",\"json_attributes_topic\":\"$B/devices/attr\",$AV,\"device\":$DEV}"
disc binary_sensor homenet_login "{\"name\":\"Router login\",\"unique_id\":\"homenet_login\",\"object_id\":\"router_login\",\"device_class\":\"connectivity\",\"entity_category\":\"diagnostic\",\"state_topic\":\"$B/login\",$AV,\"device\":$DEV}"
disc button homenet_restart "{\"name\":\"Restart router\",\"unique_id\":\"homenet_restart\",\"object_id\":\"router_restart\",\"device_class\":\"restart\",\"command_topic\":\"$B/restart\",$AV,\"device\":$DEV}"
pub "$B/status" online

login(){
  rm -f $CJ
  [ -z "$RU" ] || [ -z "$RP" ] && { pub "$B/login" OFF; return 1; }
  curl -s -m 10 -c $CJ "http://$GW/" >/dev/null
  local tok; tok=$(curl -s -m 10 -b $CJ -c $CJ -X POST "http://$GW/asp/GetRandCount.asp" | tr -dc '0-9a-zA-Z')
  curl -s -m 15 -b "Cookie=body:Language:english:id=-1" -c $CJ -o /tmp/lb -X POST "http://$GW/login.cgi" \
    --data-urlencode "UserName=$RU" --data-urlencode "PassWord=$(printf %s "$RP" | base64 | tr -d '\n')" \
    --data-urlencode "Language=english" --data-urlencode "x.X_HW_Token=$tok"
  if grep -q "index.asp" /tmp/lb; then pub "$B/login" ON; return 0; fi
  pub "$B/login" OFF; echo "Router login failed: $(tr -d '\r\n' </tmp/lb | sed 's/<[^>]*>/ /g' | tr -s ' ' | cut -c1-160)"; return 1
}
get(){ # fetch a page; re-login once if the session has expired
  curl -s -m 15 -b $CJ -o /tmp/pg "http://$GW$1"
  if ! grep -q "new \|hwonttoken\|Onttoken" /tmp/pg; then login && curl -s -m 15 -b $CJ -o /tmp/pg "http://$GW$1"; fi
}
find_reset(){ # find the restart-only reboot form (x=...ResetBoard) in the menu pages; never one that also sets other values
  get /asp/getMenuArray.asp
  local all="" p a
  for p in $(grep -oE "html/[A-Za-z0-9_/]+\.asp" /tmp/pg | sort -u) html/ssmp/devmanage/cfgfile.asp html/ssmp/accoutcfg/ontmngt.asp; do
    get "/$p"
    for a in $(grep -oE "[A-Za-z0-9_./]*(set|reset)[A-Za-z]*\.cgi\?[^\"' ]*ResetBoard[^\"' ]*" /tmp/pg | sort -u); do
      all="$all\n  /$p -> $a"
      if [ -z "$RESET_ACTION" ] && echo "$a" | grep -qE "\?x=InternetGatewayDevice\.X_HW_DEBUG\.SMP\.DM\.ResetBoard(&RequestFile=[^&]*)?$"; then RESET_PAGE="/$p"; RESET_ACTION="$a"; fi
    done
  done
  echo -e "Reboot forms found:${all:- none}"
  [ -n "$RESET_ACTION" ] && echo "Using restart-only form: $RESET_PAGE -> $RESET_ACTION" || echo "No restart-only form found: the restart button stays disabled"
}
restart(){
  [ -z "$RESET_ACTION" ] && find_reset
  [ -z "$RESET_ACTION" ] && { echo "Cannot restart: reboot form unknown"; return; }
  get "$RESET_PAGE"
  local tk; tk=$(grep -oE 'id="hwonttoken" value="[^"]+' /tmp/pg | sed 's/.*value="//' | head -1)
  local url="http://$GW/${RESET_ACTION#/}"; case "$RESET_ACTION" in html/*|/*) ;; *) url="http://$GW$(dirname "$RESET_PAGE")/$RESET_ACTION";; esac
  echo "Restarting router: POST $url"
  curl -s -m 15 -b $CJ -o /tmp/rr -w 'HTTP %{http_code}\n' -X POST "$url" --data-urlencode "x.X_HW_Token=$tk"
  pub "$B/internet" OFF
}
dump(){ # read-only: print the settings objects of a router page, never keys or passwords
  local pg="$1"
  if [ "$pg" = menu ]; then get /asp/getMenuArray.asp; echo "=== MENU"; grep -oE "html/[A-Za-z0-9_/]+\.asp" /tmp/pg | sort -u | tr '\n' ' '; echo; echo "=== END DUMP"; return; fi
  get "$pg"; echo "=== DUMP $pg ($(wc -c </tmp/pg) bytes)"
  grep -oE "(new [A-Za-z0-9_]+\([^;]{0,250}|var [A-Za-z0-9_]+ ?= ?['\"][^'\"]{0,60}['\"])" /tmp/pg \
    | grep -viE "wpa|psk|key|wep|pass|pwd|secret|radius|token|ntp|cert" | sed 's/[[:space:]]\+/ /g' | sort -u | head -80
  echo "=== END DUMP"
}
grepdump(){ # read-only: "page|regex" -> matching lines of a router page (secrets filtered out)
  local pg="${1%%|*}" rx="${1#*|}"
  get "$pg"; echo "=== GREP $pg"
  tr ';' '\n' </tmp/pg | grep -E "$rx" | grep -viE "psk|wpakey|keypass|presharedkey|password|pwd|secret" | sed 's/[[:space:]]\+/ /g' | cut -c1-300 | head -60
  echo "=== END GREP"
}
setcgi(){ # "page|action|k=v&k=v": POST a settings form exactly like the router page does (token taken from that page)
  local pg="${1%%|*}" rest="${1#*|}"; local act="${rest%%|*}" kv="${rest#*|}"
  get "$pg"; local tk; tk=$(grep -oE 'id="hwonttoken" value="[^"]+' /tmp/pg | sed 's/.*value="//' | head -1)
  local args=() IFS='&'; for p in $kv; do args+=(--data-urlencode "$p"); done; unset IFS
  echo "=== SET $act ($kv)"
  curl -s -m 20 -b $CJ -o /tmp/sr -w 'HTTP %{http_code}\n' -X POST "http://$GW$(dirname "$pg")/$act" "${args[@]}" --data-urlencode "x.X_HW_Token=$tk"
  echo "reply: $(tr -d '\r\n' </tmp/sr | sed 's/<[^>]*>/ /g' | tr -s ' ' | cut -c1-200)"; echo "=== END SET"
}
lanprobe(){ for ip in $1; do echo "--- $ip: $(curl -s -m 5 -L "http://$ip/" | grep -oiE '<title>[^<]*|(TL-|RE[0-9]{3}|Mercusys|MW[0-9]{3}|Tenda|Xiaomi|Mi Repeater|TP-Link|Huawei|ZTE|Netis|Wavlink|COMFAST|D-Link|Totolink|Linksys|repeater|extender)[^"<]{0,30}' | sort -u | head -5 | tr '\n' ' ')"; done; echo "=== END PROBE"; }
poll(){
  local ms; ms=$(ping -c 2 -W 3 1.1.1.1 2>/dev/null | awk -F/ '/rtt/{printf "%.0f",$5}')
  [ -z "$ms" ] && ms=$(ping -c 2 -W 3 8.8.8.8 2>/dev/null | awk -F/ '/rtt/{printf "%.0f",$5}')
  if [ -n "$ms" ]; then pub "$B/internet" ON; pub "$B/ping" "$ms"; else pub "$B/internet" OFF; fi
  get /html/amp/opticinfo/opticinfo.asp
  local o; o=$(grep -oE 'new stOpticInfo\("[^)]*' /tmp/pg | head -1)
  if [ -n "$o" ]; then
    IFS='|' read -r _ st tx rx _ te _ <<<"$(echo "$o" | sed 's/^new stOpticInfo(//; s/","/|/g; s/"//g')"
    pub "$B/optic" "$(dec "$st")"; pub "$B/tx" "$(dec "$tx" | tr -d ' ')"; pub "$B/rx" "$(dec "$rx" | tr -d ' ')"; pub "$B/temp" "$te"
  fi
  get /html/bbsp/common/GetLanUserDevInfo.asp
  local js='[]' line
  while IFS= read -r line; do
    IFS='|' read -r _ ip mac port _ _ st ct ot hn _ <<<"$(echo "$line" | sed 's/^new USERDevice(//; s/","/|/g; s/"//g')"
    ip=$(dec "$ip"); mac=$(dec "$mac" | tr 'A-F' 'a-f'); hn=$(dec "$hn"); ot=$(dec "$ot"); port=$(dec "$port")
    js=$(echo "$js" | jq -c --arg ip "$ip" --arg mac "$mac" --arg n "$hn" --arg s "$st" --arg c "$ct" --arg t "$ot" --arg p "$port" \
      'if any(.[]; .mac==$mac) then . else . + [{name:$n,ip:$ip,mac:$mac,status:$s,link:$c,net:$p,online_time:$t}] end')
  done < <(grep -oE 'new USERDevice\("[^)]*' /tmp/pg)
  local on; on=$(echo "$js" | jq '[.[]|select(.status=="Online")]')
  pub "$B/devices" "$(echo "$on" | jq length)"
  pub "$B/devices/attr" "$(echo "$on" | jq -c '{devices: map("\(.name // "?") \(.ip) \(.link)")}')"
  # presence: phones by name, plus MACs listed in track_macs
  echo "$js" | jq -c --arg t "$TRACK" '.[] | select((.name|test("iphone|phone|android|galaxy|redmi|xiaomi|oppo|huawei|pixel";"i")) or ((.mac) as $m | ($t|split(" ")|index($m))))' | while IFS= read -r d; do
    mac=$(echo "$d" | jq -r .mac); id=$(echo "$mac" | tr -d ':'); nm=$(echo "$d" | jq -r '.name // "Phone"'); [ -z "$nm" ] && nm="Phone"
    [ -f "/tmp/seen_$id" ] || { pub "homeassistant/device_tracker/homenet_$id/config" "{\"name\":\"$nm ($mac)\",\"unique_id\":\"homenet_$id\",\"object_id\":\"wifi_$id\",\"state_topic\":\"$B/presence/$id\",\"json_attributes_topic\":\"$B/presence/$id/attr\",\"source_type\":\"router\",\"payload_home\":\"home\",\"payload_not_home\":\"not_home\",\"device\":$DEV}"; touch "/tmp/seen_$id"; }
    pub "$B/presence/$id" "$( [ "$(echo "$d" | jq -r .status)" = Online ] && echo home || echo not_home)"
    pub "$B/presence/$id/attr" "$(echo "$d" | jq -c '{ip,mac,link,net,online_time}')"
  done
}
login && { echo "Router monitor: logged in to $GW"; find_reset; } || echo "Router monitor: login failed (check router_user / router_password)"
mosquitto_sub -h "$H" -p "$P" -u "$U" -P "$W" -v -t "$B/restart" -t "$B/dump" -t "$B/grep" -t "$B/set" -t "$B/probe" | while read -r t pl; do case "$t" in "$B/restart") restart ;; "$B/dump") dump "$pl" ;; "$B/grep") grepdump "$pl" ;; "$B/set") setcgi "$pl" ;; "$B/probe") lanprobe "$pl" ;; esac; done &
while true; do poll; sleep 60; done
