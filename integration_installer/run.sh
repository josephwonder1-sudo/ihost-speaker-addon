#!/bin/bash
# Installs each listed GitHub repository (owner/repo) as a Home Assistant custom integration.
# Uses the latest release: the zip asset named in hacs.json when zip_release is set,
# otherwise the custom_components/<domain> folder from the release source archive.
set -u
CC=/homeassistant/custom_components
mkdir -p "$CC"
for repo in $(jq -r '.repositories[]? // empty' /data/options.json); do
  echo "=== $repo"
  rel=$(curl -sfL -m 30 "https://api.github.com/repos/$repo/releases/latest") || { echo "Could not read releases of $repo"; continue; }
  tag=$(echo "$rel" | jq -r '.tag_name')
  hacs=$(curl -sfL -m 30 "https://raw.githubusercontent.com/$repo/$tag/hacs.json" || echo '{}')
  zipname=$(echo "$hacs" | jq -r 'if .zip_release then .filename else empty end')
  W=$(mktemp -d)
  if [ -n "$zipname" ]; then
    url=$(echo "$rel" | jq -r --arg n "$zipname" '.assets[] | select(.name==$n) | .browser_download_url')
    curl -sfL -m 300 -o "$W/a.zip" "$url" || { echo "Download failed: $url"; rm -rf "$W"; continue; }
    mkdir -p "$W/x" && unzip -q "$W/a.zip" -d "$W/x"
    man=$(find "$W/x" -maxdepth 3 -name manifest.json | head -1)
  else
    curl -sfL -m 300 -o "$W/a.tgz" "https://api.github.com/repos/$repo/tarball/$tag" || { echo "Download failed"; rm -rf "$W"; continue; }
    mkdir -p "$W/x" && tar -xzf "$W/a.tgz" -C "$W/x"
    man=$(find "$W/x" -path '*/custom_components/*/manifest.json' | head -1)
  fi
  if [ -z "$man" ]; then echo "No manifest.json found in $repo $tag"; rm -rf "$W"; continue; fi
  src=$(dirname "$man"); domain=$(jq -r '.domain' "$man")
  rm -rf "$CC/$domain.old"; [ -d "$CC/$domain" ] && mv "$CC/$domain" "$CC/$domain.old"
  cp -r "$src" "$CC/$domain" && rm -rf "$CC/$domain.old"
  echo "Installed $domain $(jq -r '.version' "$CC/$domain/manifest.json") from $repo $tag"
  rm -rf "$W"
done
if [ "$(jq -r '.scan_network // false' /data/options.json)" = true ]; then
  net=$(ip -4 route | awk '$1 ~ /\// && !/docker|hassio|veth|172\.30\./ {print $1; exit}')
  echo "=== Devices on $net"
  nmap -sn -n "$net" 2>/dev/null | awk '/scan report for/{ip=$5} /MAC Address/{m=$3; $1=$2=$3=""; print ip, m, $0}'
  echo "=== Open Samsung appliance ports (8888 = older HTTPS API)"
  nmap -n -Pn -p 8888,8889 --open "$net" 2>/dev/null | awk '/scan report for/{ip=$5} /open/{print ip, $1}'
fi
if [ "$(jq -r '.wifi_diagnostics // false' /data/options.json)" = true ]; then
  echo "=== Wi-Fi interfaces"; ip -br link | grep -i wl || true
  for i in /sys/class/net/wl*; do n=$(basename "$i"); echo "--- $n driver: $(basename "$(readlink -f "$i/device/driver")" 2>/dev/null)"; echo "    device: $(cat "$i/device/vendor" 2>/dev/null) $(cat "$i/device/device" 2>/dev/null) $(cat "$i/device/uevent" 2>/dev/null | tr '\n' ' ')"; ethtool -i "$n" 2>/dev/null; done
  echo "=== iw dev"; iw dev 2>&1
  echo "=== iw list (modes, combinations, bands)"; iw list 2>&1 | grep -E -A12 'Wiphy|Supported interface modes|valid interface combinations' | head -120
  echo "=== iw list: AP / monitor support"; iw list 2>&1 | grep -E '^\s+\* (AP|monitor|AP/VLAN|P2P-GO)$' || echo "(none listed)"
  echo "=== Bands"; iw list 2>&1 | grep -E 'Band [0-9]|MHz \[' | head -40
fi

if [ "$(jq -r '.router_probe // false' /data/options.json)" = true ]; then
  gw=$(ip -4 route | awk '/^default/ && !/docker|hassio/ {print $3; exit}')
  echo "=== Router probe: gateway $gw"
  nmap -n -Pn -p 21,22,23,53,80,443,7547,8080,8443,37215,37443 --open "$gw" 2>/dev/null | grep -E "open" 
  for u in "http://$gw/" "https://$gw/"; do
    echo "--- $u"
    curl -sk -m 10 -D /tmp/h -o /tmp/b -L "$u"; grep -iE "^(HTTP|server|location|set-cookie|x-)" /tmp/h | sed 's/=[^;]*/=.../' | head -8
    echo "title: $(grep -oiE '<title>[^<]*' /tmp/b | head -1 | sed 's/<title>//I')"
    grep -oiE '(HG[0-9]{3,5}[A-Za-z0-9-]*|EG[0-9]{4}[A-Za-z0-9-]*|HN[0-9]{4}[A-Za-z0-9-]*|EchoLife[^"<]{0,30}|OptiXstar[^"<]{0,30}|ZTE[^"<]{0,20}|F[0-9]{3}[0-9A-Z]*|ProductName[^,;]{0,40}|productname[^,;]{0,40}|devType[^,;]{0,40})' /tmp/b | sort -u | head -10
    grep -oiE '(src|href)="[^"]+\.(js|asp|cgi|html)[^"]*"' /tmp/b | head -12
  done
  echo "=== Internet check"; ping -c 3 -W 2 1.1.1.1 2>&1 | tail -2
fi
# ---- Huawei ONT (HG8145 family) login test: the user types router_user / router_password in Configuration ----
if [ "$(jq -r '.router_test // false' /data/options.json)" = true ]; then
  gw=$(ip -4 route | awk '/^default/ && !/docker|hassio/ {print $3; exit}')
  RU=$(jq -r '.router_user // empty' /data/options.json); RP=$(jq -r '.router_password // empty' /data/options.json)
  echo "=== Router login test ($gw, user set: $([ -n "$RU" ] && echo yes || echo no))"
  CJ=/tmp/rcj; rm -f $CJ
  echo "--- login page scripts (login-related lines)"
  curl -s -m 10 -c $CJ "http://$gw/" | grep -iE "GetRandCount|login\.cgi|PassWord|encrypt|sha256|base64|pbkdf|salt|RndSecurity|x\.X_HW_Token|Language" | sed 's/^[[:space:]]*//' | cut -c1-220 | head -30
  for f in /resource/common/safelogin.js /resource/common/RndSecurityFormat.js; do echo "--- $f"; curl -s -m 10 "http://$gw$f" | grep -oiE "function [A-Za-z0-9_]+\([^)]*\)|sha256|pbkdf2|base64|encrypt[A-Za-z]*|salt|iterations?[^;]{0,30}" | sort -u | head -20; done
  tok=$(curl -s -m 10 -b $CJ -c $CJ -X POST "http://$gw/asp/GetRandCount.asp" | tr -dc '0-9a-zA-Z'); echo "token length: ${#tok}"
  if [ -n "$RU" ] && [ -n "$RP" ]; then
    P64=$(printf %s "$RP" | base64 | tr -d '\n')
    curl -s -m 15 -b "Cookie=body:Language:english:id=-1" -c $CJ -D /tmp/lh -o /tmp/lb -X POST "http://$gw/login.cgi" \
      --data-urlencode "UserName=$RU" --data-urlencode "PassWord=$P64" --data-urlencode "Language=english" --data-urlencode "x.X_HW_Token=$tok"
    echo "login HTTP: $(head -1 /tmp/lh | tr -d '\r')"; grep -iE "^(location|set-cookie)" /tmp/lh | sed 's/=[^;]\{6,\}/=.../'
    echo "body: $(tr -d '\r\n' </tmp/lb | sed 's/<[^>]*>/ /g' | tr -s ' ' | cut -c1-300)"
    curl -s -m 10 -b $CJ "http://$gw/index.asp" | grep -oiE "(logout|devmanage|ResetBoard|ProductName[^;]{0,40}|frame[A-Za-z]*\.asp)" | sort -u | head -10
    for pg in /html/ssmp/deviceinfo/deviceinfo.asp /html/bbsp/waninfo/waninfo.asp /html/bbsp/common/wan_list.asp /html/amp/opticinfo/opticinfo.asp /html/bbsp/userdevinfo/userdevinfo.asp /html/bbsp/common/GetLanUserDevInfo.asp /html/ssmp/devmanage/devmanage.asp /html/ssmp/reset/reset.asp /asp/getMenuArray.asp; do
      code=$(curl -s -m 10 -b $CJ -o /tmp/pg -w '%{http_code}' "http://$gw$pg"); sz=$(wc -c </tmp/pg)
      echo "### $pg -> $code $sz bytes"
      [ "$code" = 200 ] && grep -oiE "(new [A-Za-z]+\([^;]{0,240}|var [A-Za-z_]+ ?= ?['\"][^'\"]{1,80}['\"]|hwonttoken[^>]{0,80}|onttoken[^>]{0,60}|ResetBoard[^\"']{0,120}|set\.cgi[^\"']{0,160}|RequestFile[^\"']{0,80}|(Rx|Tx)Power[^;]{0,60}|SysUpTime[^;]{0,40}|ConnectionStatus[^;]{0,40})" /tmp/pg | sed 's/[[:space:]]\+/ /g' | sort -u | head -25
    done
  fi
fi

echo "Done. Restart Home Assistant to load new or updated integrations."
if [ "$(jq -r '.router_monitor // false' /data/options.json)" = true ]; then exec /router.sh; fi
