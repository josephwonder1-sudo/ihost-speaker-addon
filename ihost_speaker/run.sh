#!/bin/bash
# iHost Speaker: plays files from /media on the iHost speaker, controlled over MQTT.
set -u
# s6-based images keep the supervisor token here instead of the process environment
if [ -z "${SUPERVISOR_TOKEN:-}" ] && [ -f /run/s6/container_environment/SUPERVISOR_TOKEN ]; then
  SUPERVISOR_TOKEN=$(cat /run/s6/container_environment/SUPERVISOR_TOKEN)
fi
[ -z "${PULSE_SERVER:-}" ] && [ -f /run/s6/container_environment/PULSE_SERVER ] && export PULSE_SERVER=$(cat /run/s6/container_environment/PULSE_SERVER)
MQ=$(curl -s -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" http://supervisor/services/mqtt)
H=$(echo "$MQ" | jq -r '.data.host'); P=$(echo "$MQ" | jq -r '.data.port')
U=$(echo "$MQ" | jq -r '.data.username'); W=$(echo "$MQ" | jq -r '.data.password')
echo "MQTT broker: ${H}:${P} (user set: $([ -n "$U" ] && [ "$U" != null ] && echo yes || echo no))"
if [ -z "$H" ] || [ "$H" = null ]; then echo "Could not read MQTT settings: $(echo "$MQ" | jq -c '{result,message}')"; sleep 30; exit 1; fi
VOL=$(jq -r '.volume' /data/options.json)
[ -f /data/volume ] && VOL=$(cat /data/volume)
B="ihost_speaker"
pub() { mosquitto_pub -h "$H" -p "$P" -u "$U" -P "$W" -r -t "$1" -m "$2"; }

DEV='{"identifiers":["ihost_speaker"],"name":"iHost Speaker","manufacturer":"Home","model":"Built-in speaker"}'
pub "homeassistant/number/ihost_speaker_volume/config" "{\"name\":\"Volume\",\"unique_id\":\"ihost_speaker_volume\",\"command_topic\":\"$B/volume/set\",\"state_topic\":\"$B/volume\",\"min\":0,\"max\":100,\"step\":5,\"unit_of_measurement\":\"%\",\"icon\":\"mdi:volume-high\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "homeassistant/text/ihost_speaker_play/config" "{\"name\":\"Play file\",\"unique_id\":\"ihost_speaker_play\",\"command_topic\":\"$B/play\",\"state_topic\":\"$B/last\",\"icon\":\"mdi:play-circle\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "homeassistant/button/ihost_speaker_stop/config" "{\"name\":\"Stop\",\"unique_id\":\"ihost_speaker_stop\",\"command_topic\":\"$B/stop\",\"icon\":\"mdi:stop-circle\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "homeassistant/binary_sensor/ihost_speaker_playing/config" "{\"name\":\"Playing\",\"unique_id\":\"ihost_speaker_playing\",\"state_topic\":\"$B/playing\",\"device_class\":\"sound\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "$B/volume" "$VOL"; pub "$B/playing" "OFF"; pub "$B/status" "online"

PID=""
play() {
  local f="$1"
  case "$f" in *..*) echo "Refused path: $f"; return;; esac
  [ "${f:0:1}" = "/" ] || f="/media/$f"
  if [ ! -f "$f" ]; then
    local alt
    alt=$(find /media -maxdepth 3 -type f -iname "*$(basename "$1")*" 2>/dev/null | head -1)
    [ -z "$alt" ] && alt=$(find /media -maxdepth 3 -type f -iname "$(basename "$1" | cut -c1-6)*" 2>/dev/null | head -1)
    if [ -n "$alt" ]; then f="$alt"; else echo "Not found: $f"; echo "Media folder:"; find /media -maxdepth 2 2>&1 | head -30; return; fi
  fi
  [ -n "$PID" ] && kill "$PID" 2>/dev/null
  local v=$(( VOL * 65536 / 100 ))
  ( pub "$B/playing" "ON"
    case "${f,,}" in
      *.mp3) mpg123 -q -r 44100 --stereo -s "$f" | pacat --format=s16le --rate=44100 --channels=2 --volume=$v ;;
      *) paplay --volume=$v "$f" ;;
    esac
    pub "$B/playing" "OFF" ) &
  PID=$!
  echo "Playing $f at $VOL%"
}

echo "iHost Speaker ready (volume $VOL%)"
echo "Media folder:"; find /media -maxdepth 2 2>&1 | head -30
if [ -z "${PULSE_SERVER:-}" ]; then
  for sock in /run/audio/pulse.sock /data/audio/pulse.sock /run/pulse/native; do
    [ -S "$sock" ] && export PULSE_SERVER="unix:$sock" && break
  done
fi
echo "Audio output: ${PULSE_SERVER:-not set}"
ls -la /run/audio 2>&1 | head -5
pactl info 2>&1 | grep -E "Server Name|Default Sink" || echo "pactl: cannot reach audio server"
mosquitto_sub -h "$H" -p "$P" -u "$U" -P "$W" -v -t "$B/play" -t "$B/stop" -t "$B/volume/set" | while read -r topic payload; do
  case "$topic" in
    "$B/play") pub "$B/last" "$payload"; play "$payload" ;;
    "$B/stop") [ -n "$PID" ] && pkill -P "$PID" 2>/dev/null; kill "$PID" 2>/dev/null; pub "$B/playing" "OFF" ;;
    "$B/volume/set") VOL=${payload%.*}; echo "$VOL" > /data/volume; pub "$B/volume" "$VOL" ;;
  esac
done
