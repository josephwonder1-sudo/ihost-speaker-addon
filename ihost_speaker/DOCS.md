# iHost Speaker

Plays MP3 or WAV files from the Home Assistant **Media** folder on the iHost's built-in speaker.

In an automation:
```yaml
action: mqtt.publish
data:
  topic: ihost_speaker/play
  payload: dua_leaving.mp3
```
Entities created: Volume (number), Play file (text), Stop (button), Playing (sensor).
