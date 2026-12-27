#!/bin/bash
# iHost Speaker: plays files from /media on the iHost speaker, controlled over MQTT.
set -u
# s6-based images keep the supervisor token here instead of the process environment
if [ -z "${SUPERVISOR_TOKEN:-}" ] && [ -f /run/s6/container_environment/SUPERVISOR_TOKEN ]; then
  SUPERVISOR_TOKEN=$(cat /run/s6/container_environment/SUPERVISOR_TOKEN)
fi
[ -z "${PULSE_SERVER:-}" ] && [ -f /run/s6/container_environment/PULSE_SERVER ] && export PULSE_SERVER=$(cat /run/s6/container_environment/PULSE_SERVER)
# Wait for the MQTT broker (after a reboot it can start later than this add-on).
while true; do
  MQ=$(curl -s -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" http://supervisor/services/mqtt)
  H=$(echo "$MQ" | jq -r '.data.host'); P=$(echo "$MQ" | jq -r '.data.port')
  U=$(echo "$MQ" | jq -r '.data.username'); W=$(echo "$MQ" | jq -r '.data.password')
  if [ -n "$H" ] && [ "$H" != null ]; then break; fi
  echo "Waiting for MQTT broker: $(echo "$MQ" | jq -c '{result,message}' 2>/dev/null)"; sleep 10
done
echo "MQTT broker: ${H}:${P}"
until mosquitto_pub -h "$H" -p "$P" -u "$U" -P "$W" -t "ihost_speaker/ping" -m "1" 2>/dev/null; do echo "Broker not reachable yet, retrying..."; sleep 5; done
VOL=$(jq -r '.volume' /data/options.json)
ENHANCE=$(jq -r '.enhance // true' /data/options.json)
[ -f /data/enhance ] && ENHANCE=$(cat /data/enhance)
[ -f /data/volume ] && VOL=$(cat /data/volume)
B="ihost_speaker"
pub() { mosquitto_pub -h "$H" -p "$P" -u "$U" -P "$W" -r -t "$1" -m "$2"; }

DEV='{"identifiers":["ihost_speaker"],"name":"iHost Speaker","manufacturer":"Home","model":"Built-in speaker"}'
pub "homeassistant/number/ihost_speaker_volume/config" "{\"name\":\"Volume\",\"unique_id\":\"ihost_speaker_volume\",\"command_topic\":\"$B/volume/set\",\"state_topic\":\"$B/volume\",\"min\":0,\"max\":100,\"step\":5,\"unit_of_measurement\":\"%\",\"icon\":\"mdi:volume-high\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "homeassistant/text/ihost_speaker_play/config" "{\"name\":\"Play file\",\"unique_id\":\"ihost_speaker_play\",\"command_topic\":\"$B/play\",\"state_topic\":\"$B/last\",\"icon\":\"mdi:play-circle\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "homeassistant/button/ihost_speaker_stop/config" "{\"name\":\"Stop\",\"unique_id\":\"ihost_speaker_stop\",\"command_topic\":\"$B/stop\",\"icon\":\"mdi:stop-circle\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "homeassistant/binary_sensor/ihost_speaker_playing/config" "{\"name\":\"Playing\",\"unique_id\":\"ihost_speaker_playing\",\"state_topic\":\"$B/playing\",\"device_class\":\"sound\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "homeassistant/switch/ihost_speaker_enhance/config" "{\"name\":\"Sound enhancement\",\"unique_id\":\"ihost_speaker_enhance\",\"command_topic\":\"$B/enhance/set\",\"state_topic\":\"$B/enhance\",\"payload_on\":\"true\",\"payload_off\":\"false\",\"icon\":\"mdi:equalizer\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "homeassistant/button/ihost_speaker_record/config" "{\"name\":\"Record 5 seconds\",\"unique_id\":\"ihost_speaker_record\",\"command_topic\":\"$B/record\",\"payload_press\":\"5\",\"icon\":\"mdi:microphone\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "homeassistant/sensor/ihost_speaker_mic_level/config" "{\"name\":\"Mic level\",\"unique_id\":\"ihost_speaker_mic_level\",\"state_topic\":\"$B/mic/level\",\"unit_of_measurement\":\"dB\",\"icon\":\"mdi:microphone\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "homeassistant/sensor/ihost_speaker_mic_peak/config" "{\"name\":\"Mic peak\",\"unique_id\":\"ihost_speaker_mic_peak\",\"state_topic\":\"$B/mic/peak\",\"unit_of_measurement\":\"dB\",\"icon\":\"mdi:waveform\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
pub "$B/enhance" "$ENHANCE"
pub "$B/volume" "$VOL"; pub "$B/playing" "OFF"; pub "$B/status" "online"

PID=""
play() {
  local f="$1"
  # Keep the iHost speaker output itself at full volume and unmuted (it can drift down);
  # the per-sound volume (adhan / dua / chime sliders) is applied to the stream.
  pactl set-sink-mute @DEFAULT_SINK@ 0 2>/dev/null
  pactl set-sink-volume @DEFAULT_SINK@ 100% 2>/dev/null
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
    if [ "$ENHANCE" = "true" ]; then
      # Tuned for the iHost's small speaker: drop sub-bass, lift the voice band, compress, limit, mono
      ffmpeg -nostdin -loglevel error -i "$f" -vn \
        -af "highpass=f=180,lowpass=f=14000,equalizer=f=350:t=q:w=1.2:g=-3,equalizer=f=2800:t=q:w=1.4:g=4,acompressor=threshold=-20dB:ratio=3:attack=8:release=200:makeup=4,alimiter=limit=0.89" \
        -ac 1 -ar 44100 -f s16le - | pacat --format=s16le --rate=44100 --channels=1 --volume=$v
    else
      case "${f,,}" in
        *.mp3) mpg123 -q -r 44100 --stereo -s "$f" | pacat --format=s16le --rate=44100 --channels=2 --volume=$v ;;
        *) paplay --volume=$v "$f" ;;
      esac
    fi
    pub "$B/playing" "OFF" ) &
  PID=$!
  echo "Playing $f at $VOL% (enhance: $ENHANCE)"
}

record() {
  local secs=${1:-5}; secs=${secs%.*}; [ "$secs" -gt 0 ] 2>/dev/null || secs=5; [ "$secs" -gt 30 ] && secs=30
  mkdir -p /media/recordings
  local out=/media/recordings/last.wav
  echo "Recording $secs s from the microphone..."
  pub "$B/mic/recording" "ON"
  timeout "$secs" parecord --channels=1 --rate=16000 --format=s16le --file-format=wav "$out" 2>&1 | head -3
  local st; st=$(ffmpeg -nostdin -hide_banner -i "$out" -af volumedetect -f null - 2>&1)
  local mean=$(echo "$st" | grep -o 'mean_volume: [-0-9.]*' | awk '{print $2}')
  local peak=$(echo "$st" | grep -o 'max_volume: [-0-9.]*' | awk '{print $2}')
  echo "Recorded $out ($(stat -c %s "$out" 2>/dev/null) bytes) mean=${mean} dB peak=${peak} dB"
  pub "$B/mic/level" "${mean:-unknown}"; pub "$B/mic/peak" "${peak:-unknown}"; pub "$B/mic/recording" "OFF"
}

micdiag() {
  echo "=== MIC DIAGNOSTIC ==="
  cat /proc/asound/cards 2>&1
  ls /dev/snd 2>&1 | tr '\n' ' '; echo
  for c in 0 1; do echo "--- card $c capture controls ---"; amixer -c $c scontents 2>&1 | grep -iE -B1 "capture|mic|adc|pga|record" | head -40; done
  for d in hw:0,0 hw:0,1 hw:1,0 plughw:0,0 plughw:1,0; do
    rm -f /tmp/t.wav
    timeout 4 arecord -D $d -f S16_LE -r 16000 -c 2 -d 3 /tmp/t.wav >/tmp/ar.log 2>&1
    lv=$(ffmpeg -nostdin -hide_banner -i /tmp/t.wav -af volumedetect -f null - 2>&1 | grep -oE '(mean|max)_volume: [-0-9.]+' | tr '\n' ' ')
    echo "$d -> ${lv:-no audio} $(head -c 150 /tmp/ar.log | tr '\n' ' ')"
  done
  echo "=== END ==="
}

micdiag2() {
  echo "=== MIC DIAG 2 ==="
  timeout 4 arecord -D hw:1,0 --dump-hw-params -d 1 /dev/null 2>&1 | grep -E "FORMAT|CHANNELS|RATE|PERIOD_SIZE|error|busy" | head -8
  for f in S32_LE S24_LE S16_LE; do for r in 44100 48000; do
    rm -f /tmp/t.wav
    timeout 5 arecord -D hw:1,0 -f $f -r $r -c 2 -d 3 /tmp/t.wav >/tmp/ar.log 2>&1
    lv=$(ffmpeg -nostdin -hide_banner -i /tmp/t.wav -af volumedetect -f null - 2>&1 | grep -oE '(mean|max)_volume: [-0-9.]+' | tr '\n' ' ')
    echo "hw:1,0 $f r=$r -> ${lv:-no audio} $(grep -o 'arecord:.*' /tmp/ar.log | head -c 100)"
  done; done
  echo "=== END 2 ==="
}

micdiag3() {
  echo "=== MIC DIAG 3 ==="
  pactl list cards 2>&1 | grep -E "^Card|Name:|alsa.card |output:|input:|Active Profile" | head -40
  pactl list sources short 2>&1
  for prof in "output:stereo-fallback+input:stereo-fallback" "input:stereo-fallback+output:stereo-fallback" "output:analog-stereo+input:analog-stereo"; do
    for card in $(pactl list cards short | awk '{print $2}'); do
      pactl set-card-profile "$card" "$prof" 2>/dev/null && echo "SET $card -> $prof"
    done
  done
  echo "--- sources after ---"; pactl list sources short 2>&1
  for src in $(pactl list sources short | awk '{print $2}' | grep -v monitor); do
    rm -f /tmp/t.wav
    timeout 4 parecord -d "$src" --channels=1 --rate=16000 --format=s16le --file-format=wav /tmp/t.wav 2>/dev/null
    lv=$(ffmpeg -nostdin -hide_banner -i /tmp/t.wav -af volumedetect -f null - 2>&1 | grep -oE '(mean|max)_volume: [-0-9.]+' | tr '\n' ' ')
    echo "SRC $src -> ${lv:-no audio}"
  done
  echo "--- sinks ---"; pactl list sinks short 2>&1; pactl info | grep "Default Sink"
  echo "=== END 3 ==="
}

micdiag4() {
  echo "=== MIC DIAG 4 ==="
  SINK=$(pactl list sinks short | awk '/alsa_output.1/{print $2}' | head -1)
  echo "suspending $SINK"; pactl suspend-sink "$SINK" 1; sleep 1
  pactl list sinks short
  for f in S16_LE S32_LE; do for r in 44100 48000; do
    rm -f /tmp/t.wav
    timeout 6 arecord -D hw:1,0 -f $f -r $r -c 2 -d 4 /tmp/t.wav >/tmp/ar.log 2>&1
    lv=$(ffmpeg -nostdin -hide_banner -i /tmp/t.wav -af volumedetect -f null - 2>&1 | grep -oE '(mean|max)_volume: [-0-9.]+' | tr '\n' ' ')
    echo "hw:1,0 $f r=$r -> ${lv:-no audio} $(grep -o 'arecord:.*' /tmp/ar.log | head -c 100)"
    if [ -n "$lv" ]; then mkdir -p /media/recordings; ffmpeg -nostdin -loglevel error -y -i /tmp/t.wav -ac 1 /media/recordings/mic_test.wav; break 2; fi
  done; done
  pactl suspend-sink "$SINK" 0; echo "resumed $SINK"
  echo "=== END 4 ==="
}

# ---- Bluetooth on/off switch (enables/disables HA's Bluetooth integration) ----
ws() { # send one HA websocket command (JSON) and print the result message
  printf '%s\n%s\n' "{\"type\":\"auth\",\"access_token\":\"$SUPERVISOR_TOKEN\"}" "$1" | timeout 8 websocat -t -n ws://supervisor/core/websocket 2>/dev/null | grep '"id":1' | head -1
}
bt_entry() { ws '{"id":1,"type":"config_entries/get","domain":"bluetooth"}' | jq -r '.result[0].entry_id // empty'; }
bt_radio() { # block/unblock the Bluetooth radio itself (powers the chip off/on)
  if command -v rfkill >/dev/null 2>&1; then
    if [ "$1" = "OFF" ]; then timeout 5 rfkill block bluetooth 2>&1 | head -2; else timeout 5 rfkill unblock bluetooth 2>&1 | head -2; fi
    echo "Bluetooth radio: $(timeout 5 rfkill list bluetooth 2>/dev/null | grep -o 'Soft blocked: [a-z]*' | head -1)"
  fi
}
bt_publish() {
  local r; r=$(ws '{"id":1,"type":"config_entries/get","domain":"bluetooth"}')
  local dis; dis=$(echo "$r" | jq -r '.result[0].disabled_by // "none"')
  local blk; blk=$(timeout 5 rfkill list bluetooth 2>/dev/null | grep -c 'Soft blocked: yes')
  if [ "$dis" = "none" ] && [ "${blk:-0}" = "0" ]; then pub "$B/bluetooth" "ON"; else pub "$B/bluetooth" "OFF"; fi
}
bt_set() {
  echo "$1" > /data/bluetooth
  pub "$B/bluetooth" "$1"
  local id; id=$(bt_entry)
  if [ "$1" = "ON" ]; then
    bt_radio ON; sleep 2
    [ -n "$id" ] && ws "{\"id\":1,\"type\":\"config_entries/disable\",\"entry_id\":\"$id\",\"disabled_by\":null}" >/dev/null
  else
    [ -n "$id" ] && ws "{\"id\":1,\"type\":\"config_entries/disable\",\"entry_id\":\"$id\",\"disabled_by\":\"user\"}" >/dev/null
    sleep 2; bt_radio OFF
  fi
  echo "Bluetooth set $1"; ( sleep 15; bt_publish ) &
}
# re-apply the saved choice at start (rfkill is reset by a reboot)
[ "$(cat /data/bluetooth 2>/dev/null)" = "OFF" ] && ( bt_radio OFF ) &
pub "homeassistant/switch/ihost_bluetooth/config" "{\"name\":\"Bluetooth\",\"unique_id\":\"ihost_bluetooth\",\"command_topic\":\"$B/bluetooth/set\",\"state_topic\":\"$B/bluetooth\",\"icon\":\"mdi:bluetooth\",\"availability_topic\":\"$B/status\",\"device\":$DEV}"
( sleep 8; bt_publish ) &

# ---- Water heater extra data ----
# HA's Tuya integration receives "work_state" (heating/standby) and "fault" from the heater
# but does not create entities for them. Read them from the integration's device diagnostics
# every 20 s and publish them as MQTT sensors.
core() { curl -s -m 15 -H "Authorization: Bearer $SUPERVISOR_TOKEN" -H "Content-Type: application/json" "$@"; }
wh_loop() {
  local WD='{"identifiers":["water_heater_extra"],"name":"Water heater data","manufacturer":"Tuya","model":"Water Heater-40430"}'
  local AV="\"availability\":[{\"topic\":\"$B/status\"},{\"topic\":\"$B/wh/online\"}],\"availability_mode\":\"all\""
  pub "homeassistant/binary_sensor/water_heater_heating/config" "{\"name\":\"Heating now\",\"unique_id\":\"water_heater_heating\",\"object_id\":\"water_heater_heating\",\"state_topic\":\"$B/wh/heating\",\"device_class\":\"heat\",\"icon\":\"mdi:fire\",$AV,\"device\":$WD}"
  pub "homeassistant/sensor/water_heater_work_state/config" "{\"name\":\"Work state\",\"unique_id\":\"water_heater_work_state\",\"object_id\":\"water_heater_work_state\",\"state_topic\":\"$B/wh/work_state\",\"icon\":\"mdi:water-boiler\",\"entity_category\":\"diagnostic\",$AV,\"device\":$WD}"
  pub "homeassistant/sensor/water_heater_fault/config" "{\"name\":\"Fault code\",\"unique_id\":\"water_heater_fault\",\"object_id\":\"water_heater_fault\",\"state_topic\":\"$B/wh/fault\",\"icon\":\"mdi:alert-circle-outline\",\"entity_category\":\"diagnostic\",$AV,\"device\":$WD}"
  local ids="" url="" j st last=""
  while true; do
    if [ -z "$url" ]; then
      ids=$(core -X POST -d '{"template":"{{ config_entry_id(\"climate.water_heater\") }} {{ device_id(\"climate.water_heater\") }}"}' http://supervisor/core/api/template)
      set -- $ids
      if [ $# -eq 2 ] && [ "$1" != None ] && [ "$2" != None ]; then
        url="http://supervisor/core/api/diagnostics/config_entry/$1/device/$2"; echo "Water heater data: polling diagnostics"
      else echo "Water heater data: climate.water_heater not found ($ids)"; sleep 120; continue; fi
    fi
    j=$(core "$url")
    st=$(echo "$j" | jq -c '{o:.data.online, w:.data.status.work_state, f:.data.status.fault}' 2>/dev/null)
    if [ -z "$st" ] || [ "$(echo "$st" | jq -r '.w')" = null ]; then
      echo "Water heater data: read failed, will retry"; url=""; pub "$B/wh/online" "offline"; sleep 60; continue
    fi
    if [ "$st" != "$last" ]; then
      last="$st"
      if [ "$(echo "$st" | jq -r '.o')" = true ]; then pub "$B/wh/online" "online"; else pub "$B/wh/online" "offline"; fi
      pub "$B/wh/work_state" "$(echo "$st" | jq -r '.w')"
      pub "$B/wh/fault" "$(echo "$st" | jq -r '.f')"
      if [ "$(echo "$st" | jq -r '.w')" = heating ]; then pub "$B/wh/heating" "ON"; else pub "$B/wh/heating" "OFF"; fi
    fi
    sleep 20
  done
}
( sleep 10; wh_loop ) &

micdiag5() {
  echo "=== MIC DIAG 5 ==="
  SINK=$(pactl list sinks short | awk '/alsa_output.1/{print $2}' | head -1)
  try() { # $1=label, rest = arecord args
    local lab="$1"; shift; rm -f /tmp/t.wav
    timeout 7 arecord -D hw:1,0 -d 3 "$@" /tmp/t.wav >/tmp/ar.log 2>&1
    local lv; lv=$(ffmpeg -nostdin -hide_banner -i /tmp/t.wav -af volumedetect -f null - 2>&1 | grep -oE '(mean|max)_volume: [-0-9.]+' | tr '\n' ' ')
    echo "$lab -> ${lv:-no audio} $(grep -o 'arecord:.*' /tmp/ar.log | head -c 90)"
    [ -n "$lv" ] && { mkdir -p /media/recordings; ffmpeg -nostdin -loglevel error -y -i /tmp/t.wav -ac 1 /media/recordings/mic_test.wav; }
  }
  echo "-- A: speaker released, explicit buffer sizes"
  pactl suspend-sink "$SINK" 1; sleep 1
  for ps in 256 512 1024; do try "A S16 44.1k period=$ps" -f S16_LE -r 44100 -c 2 --period-size=$ps --buffer-size=$((ps*4)); done
  try "A S16 48k period=1024" -f S16_LE -r 48000 -c 2 --period-size=1024 --buffer-size=4096
  try "A S32 48k period=1024" -f S32_LE -r 48000 -c 2 --period-size=1024 --buffer-size=4096
  echo "-- B: raw playback of silence running at the same time (shared clock)"
  ( timeout 9 aplay -D hw:1,0 -f S16_LE -r 44100 -c 2 /dev/zero >/tmp/ap.log 2>&1 & ); sleep 1
  try "B S16 44.1k while playing" -f S16_LE -r 44100 -c 2 --period-size=1024 --buffer-size=4096
  echo "   playback: $(head -c 100 /tmp/ap.log | tr '\n' ' ')"
  sleep 5
  pactl suspend-sink "$SINK" 0
  echo "-- C: speaker playing silence through Home Assistant audio at the same time"
  ( timeout 9 pacat --format=s16le --rate=44100 --channels=2 --volume=0 < /dev/zero & ); sleep 1
  try "C S16 44.1k while HA plays" -f S16_LE -r 44100 -c 2 --period-size=1024 --buffer-size=4096
  sleep 5
  echo "=== END 5 ==="
}

micfix() { # raise every capture control to its max and switch capture on, then test
  echo "=== MIC FIX ==="
  for c in 0 1; do
    amixer -c $c scontrols 2>/dev/null | sed -n "s/^Simple mixer control '\(.*\)',\([0-9]*\)$/\1,\2/p" | while IFS= read -r ctl; do
      if amixer -c $c sget "$ctl" 2>/dev/null | grep -qiE "Capture|cswitch|cvolume"; then
        amixer -c $c sset "$ctl" 100% cap >/dev/null 2>&1 || amixer -c $c sset "$ctl" cap >/dev/null 2>&1
        echo "card $c '$ctl': $(amixer -c $c sget "$ctl" 2>/dev/null | grep -oE 'Capture [0-9]+ \[[0-9]+%\]( \[[-0-9.]+dB\])?( \[(on|off)\])?' | head -1)"
      fi
    done
  done
  echo "--- full card 1 controls ---"; amixer -c 1 scontents 2>&1 | grep -E "Simple mixer|Capture|Mono|Front Left|Items|Item0" | head -60
  pactl list sources short 2>&1
  for src in $(pactl list sources short | awk '{print $2}' | grep -v monitor); do
    pactl set-source-mute "$src" 0 2>/dev/null; pactl set-source-volume "$src" 100% 2>/dev/null
    rm -f /tmp/t.wav; timeout 5 parecord -d "$src" --channels=1 --rate=16000 --format=s16le --file-format=wav /tmp/t.wav 2>/dev/null
    lv=$(ffmpeg -nostdin -hide_banner -i /tmp/t.wav -af volumedetect -f null - 2>&1 | grep -oE '(mean|max)_volume: [-0-9.]+' | tr '\n' ' ')
    echo "SRC $src -> ${lv:-no audio}"
    [ -n "$lv" ] && { mkdir -p /media/recordings; ffmpeg -nostdin -loglevel error -y -i /tmp/t.wav /media/recordings/mic_fix_test.wav; }
  done
  SINK=$(pactl list sinks short | awk '/alsa_output.1/{print $2}' | head -1)
  pactl suspend-sink "$SINK" 1 2>/dev/null; sleep 1
  rm -f /tmp/t.wav; timeout 6 arecord -D hw:1,0 -f S16_LE -r 44100 -c 2 -d 4 /tmp/t.wav >/tmp/ar.log 2>&1
  lv=$(ffmpeg -nostdin -hide_banner -i /tmp/t.wav -af volumedetect -f null - 2>&1 | grep -oE '(mean|max)_volume: [-0-9.]+' | tr '\n' ' ')
  echo "hw:1,0 direct -> ${lv:-no audio} $(grep -o 'arecord:.*' /tmp/ar.log | head -c 90)"
  pactl suspend-sink "$SINK" 0 2>/dev/null
  echo "=== END FIX ==="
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
while true; do
pub "$B/status" "online"
mosquitto_sub -h "$H" -p "$P" -u "$U" -P "$W" -v -t "$B/play" -t "$B/stop" -t "$B/volume/set" -t "$B/enhance/set" -t "$B/record" -t "$B/micdiag" -t "$B/micdiag2" -t "$B/micdiag3" -t "$B/micdiag4" -t "$B/bluetooth/set" -t "$B/micdiag5" -t "$B/micfix" | while read -r topic payload; do
  case "$topic" in
    "$B/play") pub "$B/last" "$payload"; play "$payload" ;;
    "$B/record") record "$payload" ;;
    "$B/micdiag") micdiag ;;
    "$B/micdiag2") micdiag2 ;;
    "$B/micdiag3") micdiag3 ;;
    "$B/micdiag4") micdiag4 ;;
    "$B/micdiag5") micdiag5 ;;
    "$B/micfix") micfix ;;
    "$B/bluetooth/set") bt_set "$payload" ;;
    "$B/stop") [ -n "$PID" ] && pkill -P "$PID" 2>/dev/null; kill "$PID" 2>/dev/null; pub "$B/playing" "OFF" ;;
    "$B/enhance/set") ENHANCE="$payload"; echo "$ENHANCE" > /data/enhance; pub "$B/enhance" "$ENHANCE" ;;
    "$B/volume/set") VOL=${payload%.*}; echo "$VOL" > /data/volume; pub "$B/volume" "$VOL" ;;
  esac
done
echo "MQTT connection lost, reconnecting in 5 s..."; sleep 5
[ -f /data/volume ] && VOL=$(cat /data/volume); [ -f /data/enhance ] && ENHANCE=$(cat /data/enhance)
done
