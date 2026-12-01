#!/bin/bash
set -euo pipefail
mode="${1:---audit}"; [[ "$mode" == --audit || "$mode" == --apply ]] || { echo 'Usage: sudo bash 10-auditd_config.sh [--audit|--apply]'; exit 2; }
(( EUID == 0 )) || { echo '[ERROR] Run with sudo'; exit 1; }
file=/etc/audit/rules.d/meddefense.rules; echo "[*] Mode: $mode"
if [[ $mode == --audit ]]; then systemctl is-active auditd || true; command -v auditctl >/dev/null && { auditctl -s; auditctl -l; } || echo '[REVIEW] auditctl missing'; exit 0; fi
command -v augenrules >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y auditd
systemctl enable --now auditd; install -d -m 750 /etc/audit/rules.d
[[ ! -e $file ]] || cp -a "$file" "$file.backup-$(date +%Y%m%d%H%M%S)"
printf '%s\n' \
 '-w /etc/passwd -p wa -k identity' '-w /etc/shadow -p wa -k identity' '-w /etc/group -p wa -k identity' \
 '-w /etc/pam.d/ -p wa -k pam_config' '-w /etc/ssh/sshd_config -p wa -k sshd_config' \
 '-w /usr/bin/sudo -p x -k priv_esc' '-w /usr/bin/su -p x -k priv_esc' '-w /etc/sudoers -p wa -k sudoers' \
 '-w /usr/bin/wget -p x -k suspicious_download' '-w /usr/bin/curl -p x -k suspicious_download' \
 '-w /var/lib/mysql/ -p wa -k meddefense_db' '-w /etc/apache2/ -p wa -k meddefense_web' '-w /etc/init.d/ -p wa -k startup_scripts' '-w /etc/cron.d/ -p wa -k cron_config' \
 '-w /opt/meddefense/billing-app/ -p wa -k meddefense_app' > "$file"
ncpath="$(command -v nc || true)"; [[ -z $ncpath ]] || printf -- '-w %s -p x -k suspicious_netcat\n' "$(readlink -f "$ncpath")" >> "$file"
chmod 640 "$file"; echo "[*] Deploying $(wc -l < "$file") rules"; augenrules --load
auditctl -l | grep -F 'meddefense_app' >/dev/null || { echo '[ERROR] MedDefense rules not active'; exit 1; }
probe="/opt/meddefense/billing-app/.auditd-probe-$$"; : > "$probe"; rm -f "$probe"; sleep 1
if ausearch -k meddefense_app -f "$probe" -ts recent >/dev/null 2>&1; then echo '[PASS] App integrity event recorded'; else echo '[FAIL] App event not found'; exit 1; fi
echo "[*] auditd=$(systemctl is-active auditd) | kernel rules=$(auditctl -l | wc -l)"
