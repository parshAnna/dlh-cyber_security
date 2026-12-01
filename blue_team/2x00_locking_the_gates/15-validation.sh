#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID -eq 0 ]] || { echo 'Run with sudo'; exit 2; }
pass=0; fail=0
check() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then echo "[PASS] $label"; ((pass+=1)); else echo "[FAIL] $label"; ((fail+=1)); fi; }
mount_secure() { local opts; opts="$(findmnt -rn -M "$1" -o OPTIONS)" || return 1; [[ ",$opts," == *,noexec,* && ",$opts," == *,nosuid,* && ",$opts," == *,nodev,* ]]; }
persisted() { awk -v p="$1" '$1 !~ /^#/ && $2==p && $4 ~ /(^|,)noexec(,|$)/ && $4 ~ /(^|,)nosuid(,|$)/ && $4 ~ /(^|,)nodev(,|$)/ {ok=1} END {exit !ok}' /etc/fstab; }
sshd_effective() { /usr/sbin/sshd -T | grep -x "$1 $2" >/dev/null; }
pam_module() { grep -Eq "^[[:space:]]*(auth|account|password)[[:space:]]+.*$1" /etc/pam.d/common-{auth,account,password}; }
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
printf 'Validation passed: %d | failed: %d\n' "$pass" "$fail"
(( fail == 0 ))
