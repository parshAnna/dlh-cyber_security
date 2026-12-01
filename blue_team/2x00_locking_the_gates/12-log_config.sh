#!/bin/bash
set -Eeuo pipefail
(( EUID == 0 )) || { echo '[ERROR] Run with sudo'; exit 2; }; command -v rsyslogd >/dev/null && command -v logrotate >/dev/null && command -v logger >/dev/null || { echo '[ERROR] Install rsyslog, logrotate, util-linux first'; exit 2; }
[[ -f /etc/rsyslog.d/50-default.conf && -f /etc/logrotate.d/rsyslog && -x /usr/lib/rsyslog/rsyslog-rotate ]] && { [[ -f /etc/logrotate.d/meddefense ]] || { grep -qx '/var/log/syslog' /etc/logrotate.d/rsyslog && grep -qx '/var/log/auth.log' /etc/logrotate.d/rsyslog; }; } || { echo '[ERROR] Expected Ubuntu 22.04 configuration missing'; exit 2; }
systemctl enable --now rsyslog >/dev/null; owner=$(ps -o user= -p "$(pgrep -xo rsyslogd)" | xargs)
mkdir -p -m 0700 /root/meddefense-log-backup; cp -n /etc/rsyslog.d/50-default.conf /root/meddefense-log-backup/50-default.conf; cp -n /etc/logrotate.d/rsyslog /root/meddefense-log-backup/rsyslog
printf '%s\n' '[*] Configuring rsyslog...'
cat > /etc/rsyslog.d/20-meddefense-template.conf <<'EOF'
template(name="MedDefenseJSON" type="string" string="{\"time\":\"%timereported:::date-rfc3339%\",\"host\":\"%hostname:::json%\",\"facility\":\"%syslogfacility-text:::json%\",\"program\":\"%programname:::json%\",\"message\":\"%msg:::json%\"}\n")
EOF
sed -i -E '/^[[:space:]]*(auth,authpriv\.\*|\*\.\*;auth,authpriv\.none)[[:space:]]/s/^/#MedDefense replaced: /' /etc/rsyslog.d/50-default.conf
printf '%s\n' "auth,authpriv.* action(type=\"omfile\" file=\"/var/log/auth.log\" template=\"MedDefenseJSON\" fileCreateMode=\"0600\" fileOwner=\"$owner\" fileGroup=\"root\")" "*.info;auth,authpriv.none action(type=\"omfile\" file=\"/var/log/syslog\" template=\"MedDefenseJSON\" fileCreateMode=\"0600\" fileOwner=\"$owner\" fileGroup=\"root\")" > /etc/rsyslog.d/49-meddefense.conf
printf '%s\n' '[*] Configuring logrotate...'
sed -i -E '/^\/var\/log\/syslog[[:space:]]*$/,/^[[:space:]]*\}[[:space:]]*$/d; /^\/var\/log\/auth\.log[[:space:]]*$/d' /etc/logrotate.d/rsyslog
policy() {
  local kind="$1" days="$2" log="$1"; [[ $kind == auth ]] && log=auth.log || :
  printf '%s\n' "/var/log/$log {" ' daily' " rotate $days" " maxage $days" ' missingok' ' notifempty' ' dateext' ' nocompress' " create 0600 $owner root" ' postrotate' '  /usr/lib/rsyslog/rsyslog-rotate' ' endscript' ' lastaction' "  find /var/log -maxdepth 1 -type f -name '$log-????????' -mtime +6 -exec gzip -- {} +" "  find /var/log -maxdepth 1 -type f -name '$log-????????.gz' -mtime +$days -delete" ' endscript' '}'
}
{ policy auth 90; policy syslog 60; } > /etc/logrotate.d/meddefense
rsyslogd -N1 && logrotate -d /etc/logrotate.conf >/root/meddefense-log-backup/logrotate-check.txt 2>&1 || { echo '[ERROR] Configuration check failed; inspect backups'; exit 1; }
touch /var/log/auth.log /var/log/syslog; chown "$owner":root /var/log/auth.log /var/log/syslog; chmod 0600 /var/log/auth.log /var/log/syslog
systemctl restart rsyslog; systemctl is-active --quiet rsyslog
stamp="meddefense-$(date +%s%N)"; logger -p authpriv.notice -t "$stamp" auth-test; logger -p user.notice -t "$stamp" syslog-test; sleep 2
grep -Fq "$stamp" /var/log/auth.log && grep -Fq "$stamp" /var/log/syslog && echo '[PASS] auth.log and syslog receiving events' || { echo '[FAIL] Missing test events'; exit 1; }
printf '[*] Retention: auth 90d, syslog 60d; compress archives aged 7+d\n'; stat -c '%n %a %U:%G' /var/log/auth.log /var/log/syslog
