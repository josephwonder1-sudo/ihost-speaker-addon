# Claude connector
Gives Claude direct, secure access to this Home Assistant, so you can ask Claude from your phone without a PC.
- The connector address is printed in the add-on log (a long secret path). Keep it private: anyone with the full address can manage your home.
- Exposed to the internet only through Tailscale Funnel (set `funnel_port: 8765` in the Tailscale (iHost) add-on).
- Off switch: turn off **Claude remote access** (input_boolean.claude_remote_access) and every request is refused.
- New address: set `new_secret: true`, restart, then set it back to false and update the connector in the Claude app.
