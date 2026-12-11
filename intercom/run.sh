#!/bin/bash
# iHost Intercom: auto-answering SIP softphone (baresip) using Home Assistant's audio (USB mic + speaker).
for v in SUPERVISOR_TOKEN PULSE_SERVER; do
  [ -z "${!v:-}" ] && [ -f /run/s6/container_environment/$v ] && export $v="$(cat /run/s6/container_environment/$v)"
done
[ -z "${PULSE_SERVER:-}" ] && [ -S /run/audio/pulse.sock ] && export PULSE_SERVER=unix:/run/audio/pulse.sock
EXT=$(jq -r '.extension // "home"' /data/options.json)
AEC=$(jq -r '.echo_cancel // true' /data/options.json)

while true; do
  MQ=$(curl -s -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" http://supervisor/services/mqtt)
  H=$(echo "$MQ" | jq -r '.data.host'); P=$(echo "$MQ" | jq -r '.data.port')
  U=$(echo "$MQ" | jq -r '.data.username'); W=$(echo "$MQ" | jq -r '.data.password')
  [ -n "$H" ] && [ "$H" != null ] && break
  echo "Waiting for MQTT..."; sleep 10
done
pub() { mosquitto_pub -h "$H" -p "$P" -u "$U" -P "$W" -r -t "$1" -m "$2"; }
B=ihost_intercom
DEV='{"identifiers":["ihost_intercom"],"name":"iHost Intercom","manufacturer":"Home","model":"baresip"}'
pub "homeassistant/binary_sensor/ihost_intercom_call/config" "{\"name\":\"Call active\",\"unique_id\":\"ihost_intercom_call\",\"state_topic\":\"$B/call\",\"device_class\":\"sound\",\"icon\":\"mdi:phone-in-talk\",\"device\":$DEV}"
pub "homeassistant/sensor/ihost_intercom_address/config" "{\"name\":\"Call address\",\"unique_id\":\"ihost_intercom_address\",\"state_topic\":\"$B/address\",\"icon\":\"mdi:phone\",\"device\":$DEV}"
pub "$B/call" "OFF"

# Addresses (home Wi-Fi and Tailscale)
LAN=$(ip -4 route get 1.1.1.1 2>/dev/null | grep -o 'src [0-9.]*' | awk '{print $2}')
TS=$(ip -4 addr show tailscale0 2>/dev/null | grep -o 'inet [0-9.]*' | awk '{print $2}')
echo "Call me at: sip:$EXT@$LAN  (outside, with Tailscale: sip:$EXT@$TS)"
pub "$B/address" "sip:$EXT@$LAN"

# Echo cancellation: a virtual mic/speaker pair from PulseAudio's echo canceller
SRC="" ; SNK=""
if [ "$AEC" = "true" ]; then
  MIC=$(pactl list sources short | awk '{print $2}' | grep -i usb | grep -v monitor | head -1)
  SPK=$(pactl list sinks short | awk '{print $2}' | grep 'alsa_output.1' | head -1)
  pactl list modules short | grep -q "source_name=intercom_mic" || \
    pactl load-module module-echo-cancel aec_method=webrtc source_master="$MIC" sink_master="$SPK" source_name=intercom_mic sink_name=intercom_spk >/dev/null 2>&1 \
    && echo "Echo cancellation on (mic: $MIC)" || echo "Echo cancellation not available, using plain mic"
  pactl list sources short | grep -q intercom_mic && SRC=intercom_mic && SNK=intercom_spk
fi
[ -z "$SRC" ] && SRC=$(pactl list sources short | awk '{print $2}' | grep -i usb | grep -v monitor | head -1)
[ -z "$SNK" ] && SNK=$(pactl list sinks short | awk '{print $2}' | grep 'alsa_output.1' | head -1)
echo "Audio: mic=$SRC speaker=$SNK"

echo "Available baresip modules: $(cat /baresip-modules.txt 2>/dev/null | tr '\n' ' ')"
echo "Pulse sources:"; pactl list sources short 2>&1
echo "Pulse sinks:"; pactl list sinks short 2>&1
mkdir -p /data/baresip
MODDIR=/usr/lib/baresip/modules
mods=""
for m in g711 opus g722 pulse alsa contact stun; do [ -f "$MODDIR/$m.so" ] && mods="$mods
module $m.so"; done
# Route ALSA "pulse" device to Home Assistant's PulseAudio
cat > /etc/asound.conf <<ASND
pcm.!default { type pulse }
ctl.!default { type pulse }
pcm.pulse { type pulse }
ctl.pulse { type pulse }
ASND
AUMOD=alsa; AUDEV=pulse
[ -f "$MODDIR/pulse.so" ] && AUMOD=pulse && AUDEV=""
[ -z "$SRC" ] && echo "WARNING: no USB microphone found"
cat > /data/baresip/config <<CFG
sip_listen 0.0.0.0:5060
audio_player $AUMOD,${AUDEV:-$SNK}
audio_source $AUMOD,${AUDEV:-$SRC}
audio_alert $AUMOD,${AUDEV:-$SNK}
module_path $MODDIR
$mods
module_app account.so
module_app menu.so
CFG
echo "<sip:$EXT@${LAN:-0.0.0.0}>;regint=0;answermode=auto" > /data/baresip/accounts
: > /data/baresip/contacts
echo "Modules: $(echo $mods | tr '\n' ' ')"

while true; do
  stdbuf -oL baresip -f /data/baresip 2>&1 < <(tail -f /dev/null) | while IFS= read -r line; do
    echo "$line"
    case "$line" in
      *"Incoming call"*|*"incoming call"*) pub "$B/call" "ON"; mosquitto_pub -h "$H" -p "$P" -u "$U" -P "$W" -t ihost_speaker/play -m confirm_up.wav ;;
      *"Call established"*|*"established"*) pub "$B/call" "ON" ;;
      *"terminated"*|*"Call closed"*|*"closed"*) pub "$B/call" "OFF" ;;
    esac
  done
  echo "baresip stopped, restarting in 5 s"; pub "$B/call" "OFF"; sleep 5
done
