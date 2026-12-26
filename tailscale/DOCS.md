# Tailscale (iHost)

Reach Home Assistant from anywhere through your private Tailscale network, and optionally use your home internet connection as a VPN (exit node).

## First setup
Start the add-on, open its Log, and open the "LOGIN NEEDED" link to add this Home Assistant to your Tailscale account.
Install the Tailscale app on your phone or PC, sign in with the same account, and open http://homeassistant:8123 (or the 100.x.x.x address in the log).

## Exit node (home VPN)
1. Turn on the "Exit node" switch in Home Assistant (device "Tailscale (iHost)"), or set the option `exit_node: true`.
2. In the Tailscale admin console (Machines > homeassistant > ... > Edit route settings) tick "Use as exit node".
3. Also there: ... > "Disable key expiry", so the iHost never logs itself out.
4. On a phone or PC: Tailscale app > Exit node > homeassistant. Turn on "Allow local network access" if you need devices on the network you are visiting.
Home Assistant stays reachable at its 100.x address while the exit node is in use.

## Self-healing
Every 60 s the add-on checks itself: it restarts Tailscale if it stopped, reconnects after 3 minutes offline, and re-applies the exit node if it was lost. If Tailscale keeps crashing it exits so the Supervisor watchdog restarts the add-on (turn "Watchdog" on in the add-on page).
Sensors (with MQTT): VPN online, Exit node approved, Connection (direct / relay), Tailscale IP, Problem, Self-repairs.
