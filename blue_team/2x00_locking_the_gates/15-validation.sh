#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID -eq 0 ]] || { echo 'Run with sudo'; exit 2; }
pass=0; fail=0
check() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then echo "[PASS] $label"; ((pass+=1)); else echo "[FAIL] $label"; ((fail+=1)); fi; }
mount_secure() { local opts; opts="$(findmnt -rn -M "$1" -o OPTIONS)" || return 1; [[ ",$opts," == *,noexec,* && ",$opts," == *,nosuid,* && ",$opts," == *,nodev,* ]]; }
persisted() { awk -v p="$1" '$1 !~ /^#/ && $2==p && $4 ~ /(^|,)noexec(,|$)/ && $4 ~ /(^|,)nosuid(,|$)/ && $4 ~ /(^|,)nodev(,|$)/ {ok=1} END {exit !ok}' /etc/fstab; }
sshd_effective() { /usr/sbin/sshd -T | grep -x "$1 $2" >/dev/null; }
pam_module() { grep -Eq "^[[:space:]]*(auth|account|password)[[:space:]]+.*$1" /etc/pam.d/common-{auth,account,password}; }
ssh_allowusers() { [[ "$(/usr/sbin/sshd -T | sed -n 's/^allowusers //p' | tr ' ' '\n' | sort -u)" == $'medadmin\nsysadmin' ]]; }
check 'sshd syntax' /usr/sbin/sshd -t
check 'SSH public keys enabled' sshd_effective pubkeyauthentication yes
check 'SSH password disabled' sshd_effective passwordauthentication no
check 'SSH root login disabled' sshd_effective permitrootlogin no
check 'SSH service active' systemctl is-active --quiet ssh
check 'UFW active' bash -c 'ufw status | grep -qx "Status: active"'
check 'auditd active' systemctl is-active --quiet auditd
check 'AppArmor active' systemctl is-active --quiet apparmor
check 'rsyslog active' systemctl is-active --quiet rsyslog
check 'audit rules loaded' bash -c 'auditctl -l | grep -qv "No rules"'
check 'PAM pwquality present' pam_module pam_pwquality.so
check 'PAM password history present' pam_module pam_pwhistory.so
check 'PAM faillock present' pam_module pam_faillock.so
check 'rsyslog configuration' rsyslogd -N1
for p in /tmp /var/tmp /dev/shm; do check "$p live mount hardened" mount_secure "$p"; check "$p fstab persistent" persisted "$p"; done
check 'fstab parse errors absent' bash -c 'findmnt --verify 2>&1 | grep -Eq "0 parse errors, 0 errors"'
# Task 15 SSH/UFW extensions
check 'MaxAuthTries = 3' sshd_effective maxauthtries 3
check 'PermitEmptyPasswords = no' sshd_effective permitemptypasswords no
check 'X11Forwarding = no' sshd_effective x11forwarding no
check 'ClientAliveInterval = 300' sshd_effective clientaliveinterval 300
check 'ClientAliveCountMax = 2' sshd_effective clientalivecountmax 2
check 'LoginGraceTime = 60' sshd_effective logingracetime 60
check 'KbdInteractiveAuthentication = no' sshd_effective kbdinteractiveauthentication no
check 'AllowUsers = medadmin sysadmin' ssh_allowusers
check 'SSH Banner = /etc/issue.net' sshd_effective banner /etc/issue.net
check 'Default incoming = deny' bash -c 'ufw status verbose | grep -Fq "Default: deny (incoming)"'
check 'Default outgoing = allow' bash -c 'ufw status verbose | grep -Fq "allow (outgoing)"'
check 'UFW logging = on (low)' bash -c 'ufw status verbose | grep -Fq "Logging: on (low)"'

# Task 15 PAM value checks
pam_value() { local actual; actual=$(awk -v k="$2" '$1==k && $2=="=" {v=$3} END {print v}' "$1") || return 1; [[ "$actual" == "$3" ]]; }
check 'PAM minlen = 14' pam_value /etc/security/pwquality.conf minlen 14
check 'PAM dcredit = -1' pam_value /etc/security/pwquality.conf dcredit -1
check 'PAM ucredit = -1' pam_value /etc/security/pwquality.conf ucredit -1
check 'PAM lcredit = -1' pam_value /etc/security/pwquality.conf lcredit -1
check 'PAM ocredit = -1' pam_value /etc/security/pwquality.conf ocredit -1
check 'PAM maxrepeat = 3' pam_value /etc/security/pwquality.conf maxrepeat 3
check 'PAM usercheck = 1' pam_value /etc/security/pwquality.conf usercheck 1
check 'PAM deny = 5' pam_value /etc/security/faillock.conf deny 5
check 'PAM unlock_time = 900' pam_value /etc/security/faillock.conf unlock_time 900
check 'PAM fail_interval = 900' pam_value /etc/security/faillock.conf fail_interval 900
check 'PAM history = 12' grep -Eq 'pam_pwhistory\.so.*remember=12' /etc/pam.d/common-password

# Task 15 sysctl checks - live values, read-only
sysctl_check() { local actual; actual="$(sysctl -n "$1" 2>/dev/null)" || actual=unavailable; if [[ "$actual" == "$2" ]]; then printf '[PASS] %s = %s\n' "$1" "$actual"; ((pass+=1)); else printf '[FAIL] %s = %s (expected: %s)\n' "$1" "$actual" "$2"; ((fail+=1)); fi; }
expected_sysctl='net.ipv4.ip_forward=0|net.ipv4.conf.all.accept_redirects=0|net.ipv4.conf.default.accept_redirects=0'
expected_sysctl+='|net.ipv4.conf.all.send_redirects=0|net.ipv4.conf.all.accept_source_route=0|net.ipv4.conf.all.log_martians=1'
expected_sysctl+='|net.ipv4.tcp_syncookies=1|net.ipv4.icmp_echo_ignore_broadcasts=1|net.ipv6.conf.all.disable_ipv6=1'
expected_sysctl+='|net.ipv6.conf.default.disable_ipv6=1|kernel.randomize_va_space=2|fs.suid_dumpable=0'
expected_sysctl+='|kernel.dmesg_restrict=1|kernel.kptr_restrict=2'
while IFS='=' read -r key value; do sysctl_check "$key" "$value"; done < <(tr '|' '\n' <<< "$expected_sysctl")

# Task 15 global filesystem checks (read-only)
fs_scan_clean() {
  local found
  if [[ "$1" == files ]]; then
    found=$(find / \( -path /proc -o -path /sys -o -path /dev -o -path /snap \) -prune -o -type f -perm -0002 -print -quit 2>/dev/null) || return 1
  else
    found=$(find / \( -path /proc -o -path /sys -o -path /dev -o -path /snap \) -prune -o -type d -perm -0002 ! -perm -1000 -print -quit 2>/dev/null) || return 1
  fi
  [[ -z "$found" ]]
}
check 'No world-writable regular files' fs_scan_clean files
check 'No world-writable directories without sticky bit' fs_scan_clean dirs

# Task 15 filesystem permissions (read-only)
cron_policy() {
  [[ -f /etc/cron.allow && $(stat -c %U /etc/cron.allow) == root ]] || return 1
  [[ $(cat /etc/cron.allow) == $'root\nmedadmin\nsysadmin' ]] || return 1
  if getent group crontab >/dev/null; then
    [[ $(stat -c '%G:%a' /etc/cron.allow) == crontab:640 ]]
  else
    [[ $(stat -c '%G:%a' /etc/cron.allow) == root:644 ]]
  fi
}
no_suid() { [[ ! -e "$1" || ! -u "$1" ]]; }
no_sgid() { [[ ! -e "$1" || ! -g "$1" ]]; }
check 'cron.allow authorized users and permissions' cron_policy
check 'oldtool SUID removed' no_suid /usr/local/bin/oldtool
check 'legacy setuid-app SUID removed' no_suid /opt/legacy/setuid-app
check 'shared SGID removed' no_sgid /usr/local/bin/shared

# Task 15 AppArmor and firewall verification
aa_enforced() { aa-status 2>/dev/null | awk -v p="$1" '/profiles are in enforce mode/{on=1;next} /profiles are in complain mode/{on=0} on && $1==p {found=1} END{exit !found}'; }
check 'Apache AppArmor enforce' aa_enforced /usr/sbin/apache2
check 'MySQL AppArmor enforce' aa_enforced /usr/sbin/mysqld
check 'Billing AppArmor enforce' aa_enforced /opt/meddefense/billing-app/app.sh
ufw_baseline() {
  local actual expected
  actual="$(ufw status verbose | awk '/ (ALLOW|DENY|LIMIT|REJECT) (IN|OUT) / {sub(/[[:space:]]+#.*$/, ""); gsub(/[[:space:]]+/, " "); sub(/^ /, ""); print}' | sort)" || return 1
  expected="$(printf '%s\n' "22/tcp ALLOW IN 10.10.1.0/24" "22/tcp ALLOW IN ${LAB_ADMIN_IP:-192.168.40.1}" "80/tcp ALLOW IN Anywhere" "443/tcp ALLOW IN Anywhere" "3306/tcp ALLOW IN 10.10.2.0/24" "80/tcp (v6) ALLOW IN Anywhere (v6)" "443/tcp (v6) ALLOW IN Anywhere (v6)" | sort)"
  [[ "$actual" == "$expected" ]]
}
check 'UFW exact rule baseline' ufw_baseline

# Task 15 logging checks (read-only)
log_policy() { awk -v target="/var/log/$1" -v days="$2" '
$1==target && $2=="{" {inside=1; r=m=d=c=0; next}
inside && $1=="}" {inside=0; if(r && m && d && c) ok=1; next}
inside && $1=="rotate" && $2==days {r=1}
inside && $1=="maxage" && $2==days {m=1}
inside && $1=="daily" {d=1}
inside && $1=="create" && $2=="0600" {c=1}
END {exit !ok}' /etc/logrotate.d/meddefense; }
check 'auth.log retention 90 days' log_policy auth.log 90
check 'syslog retention 60 days' log_policy syslog 60
check 'auth.log permissions 0600' bash -c '[[ $(stat -c %a /var/log/auth.log) == 600 ]]'
check 'syslog permissions 0600' bash -c '[[ $(stat -c %a /var/log/syslog) == 600 ]]'
check 'MedDefense JSON template' grep -Fq 'template(name="MedDefenseJSON"' /etc/rsyslog.d/20-meddefense-template.conf
check 'Auth JSON routing' grep -Fq 'file="/var/log/auth.log" template="MedDefenseJSON"' /etc/rsyslog.d/49-meddefense.conf
check 'Syslog JSON routing' grep -Fq 'file="/var/log/syslog" template="MedDefenseJSON"' /etc/rsyslog.d/49-meddefense.conf

# Task 15 service minimization checks (read-only)
service_disabled() { ! systemctl is-active --quiet "$1" && ! systemctl is-enabled --quiet "$1"; }
unneeded='avahi-daemon.service|cups.service|cups-browsed.service|ModemManager.service'
unneeded+='|bluetooth.service|rpcbind.service|multipathd.service|open-iscsi.service'
unneeded+='|open-vm-tools.service|lxd-agent.service|vgauth.service'
while IFS= read -r svc; do check "$svc disabled and inactive" service_disabled "$svc"; done < <(tr '|' '\n' <<< "$unneeded")
check 'Apache service active' systemctl is-active --quiet apache2
check 'MySQL service active' systemctl is-active --quiet mysql
check 'Cron service active' systemctl is-active --quiet cron
check 'Time synchronization active' systemctl is-active --quiet systemd-timesyncd

# Task 15 audit rule coverage (read-only)
audit_key() { auditctl -l | grep -Eq -- "(^|[[:space:]])(-k[[:space:]]+|-F[[:space:]]+key=)$1([[:space:]]|$)"; }
check 'Audit identity rules' audit_key identity
check 'Audit PAM configuration' audit_key pam_config
check 'Audit SSH configuration' audit_key sshd_config
check 'Audit privilege escalation' audit_key priv_esc
check 'Audit sudoers' audit_key sudoers
check 'Audit suspicious downloads' audit_key suspicious_download
check 'Audit billing database' audit_key meddefense_db
check 'Audit Apache configuration' audit_key meddefense_web
check 'Audit startup scripts' audit_key startup_scripts
check 'Audit cron configuration' audit_key cron_config
check 'Audit billing application' audit_key meddefense_app

printf 'Validation passed: %d | failed: %d\n' "$pass" "$fail"
(( fail == 0 ))
