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
echo "Done. Restart Home Assistant to load new or updated integrations."
