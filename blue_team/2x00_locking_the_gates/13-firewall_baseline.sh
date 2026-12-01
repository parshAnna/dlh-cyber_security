#!/bin/bash
set -Eeuo pipefail
[[ $EUID -eq 0 ]] || { echo '[ERROR] Run as root'; exit 2; }
command -v ufw >/dev/null || { echo '[ERROR] Install ufw first: apt install ufw'; exit 2; }
mode=${1:---audit}; [[ $mode == --audit || $mode == --apply ]] || { echo 'Usage: sudo bash 13-firewall_baseline.sh [--audit|--apply]'; exit 2; }
mgmt=10.10.1.0/24; app=10.10.2.0/24; peer="${SSH_CONNECTION:-${SSH_CLIENT:-}}"; peer=${peer%% *}; peer=${peer:-${LAB_ADMIN_IP:-}}
echo "[*] Mode: $mode | SSH peer: ${peer:-unknown} | Lab admin: ${LAB_ADMIN_IP:-none}"
if [[ $mode == --audit ]]; then ufw status verbose; ufw show added; exit 0; fi
if [[ $(ufw status | head -n 1) == 'Status: active' ]]; then
  status=$(ufw status verbose)
  admin=${LAB_ADMIN_IP:-192.168.40.1}
  expected=$(printf '%s\n' "22/tcp ALLOW IN $mgmt" "80/tcp ALLOW IN Anywhere" "443/tcp ALLOW IN Anywhere" "3306/tcp ALLOW IN $app" "22/tcp ALLOW IN $admin" "80/tcp (v6) ALLOW IN Anywhere (v6)" "443/tcp (v6) ALLOW IN Anywhere (v6)" | sort)
  actual=$(printf '%s\n' "$status" | awk '/ (ALLOW|DENY|LIMIT|REJECT) (IN|OUT) / {sub(/[[:space:]]+#.*$/, ""); gsub(/[[:space:]]+/, " "); sub(/^ /, ""); print}' | sort)
  if [[ $actual == "$expected" && $status == *"Default: deny (incoming), allow (outgoing), disabled (routed)"* && $status == *"Logging: on (low)"* ]]; then
    echo '[PASS] ALREADY COMPLIANT: existing UFW baseline verified'
    exit 0
  fi
  echo '[ERROR] Active UFW differs from expected baseline; no changes made' >&2
  exit 3
fi
[[ $(ufw status | head -n 1) == 'Status: inactive' ]] || { echo '[ERROR] Firewall already active; review manually'; exit 3; }
[[ $(ufw show added | grep -c '^ufw ' || :) == 0 ]] || { echo '[ERROR] Existing UFW rules; review manually'; exit 3; }
[[ -n $peer ]] || { echo '[ERROR] Cannot identify SSH source; use VM console to configure'; exit 3; }
if ! python3 -c 'import ipaddress,sys;sys.exit(ipaddress.ip_address(sys.argv[1]) not in ipaddress.ip_network(sys.argv[2]))' "$peer" "$mgmt"; then
  [[ ${LAB_ADMIN_IP:-} == "$peer" ]] || { echo "[ERROR] SSH source $peer outside $mgmt; rerun with LAB_ADMIN_IP=$peer if authorized"; exit 3; }
fi
ufw default deny incoming
ufw default allow outgoing
ufw allow from "$mgmt" to any port 22 proto tcp comment 'MedDefense SSH management'
ufw allow 80/tcp comment 'MedDefense HTTP'
ufw allow 443/tcp comment 'MedDefense HTTPS'
ufw allow from "$app" to any port 3306 proto tcp comment 'MedDefense MySQL application'
if [[ -n ${LAB_ADMIN_IP:-} ]]; then ufw allow from "$LAB_ADMIN_IP" to any port 22 proto tcp comment 'Temporary lab hypervisor SSH'; fi
ufw logging low
ufw --force enable
ufw status verbose
ufw status numbered
