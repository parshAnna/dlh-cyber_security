#!/usr/bin/env bash
set -Eeuo pipefail
(( EUID == 0 )) && command -v auditctl >/dev/null && command -v ausearch >/dev/null && command -v python3 >/dev/null || { echo '[ERROR] Run as root with auditd and Python 3 installed'; exit 2; }
[[ $(systemctl is-active auditd) == active ]] && auditctl -s | grep -Eq '^enabled [12]$' || { echo '[ERROR] Audit subsystem is inactive'; exit 2; }
[[ -d /opt/meddefense/billing-app && -d /etc/cron.d ]] || { echo '[ERROR] Required test directories missing'; exit 2; }
tool=/usr/bin/curl; [[ -x $tool ]] || tool=/usr/bin/wget; [[ -x $tool ]] || { echo '[ERROR] curl/wget unavailable'; exit 2; }
tmp=$(mktemp); report="$PWD/audit_validation.json"; app="/opt/meddefense/billing-app/.audit-coverage-$$"; cron="/etc/cron.d/meddefense-audit-$$"
[[ ! -e $app && ! -e $cron ]] || { rm -f -- "$tmp"; echo '[ERROR] Test path already exists'; exit 2; }
trap 'rm -f -- "$app" "$cron" "$tmp"' EXIT; trap 'exit 130' HUP INT TERM
printf 'test_name\texpected_audit_key\tcommand_executed\ttimestamp\tcapture_status\tmatching_event_count\n' > "$tmp"; echo '[*] Running audit telemetry coverage tests...'
run() {
  local name="$1" key="$2" cmd="$3" path="$4" stamp day clock events count status
  stamp=$(date -Iseconds); day=$(LC_TIME=C date +%x); clock=$(date +%H:%M:%S)
  bash -c "$cmd" >/dev/null 2>&1 || :; sleep 3
  events=$(LC_TIME=C ausearch -k "$key" -f "$path" -ts "$day" "$clock" 2>/dev/null || :)
  count=$(printf '%s\n' "$events" | awk '/^type=SYSCALL / {n++} END {print n+0}'); status=MISSED; (( count > 0 )) && status=CAPTURED || :
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$key" "$cmd" "$stamp" "$status" "$count" >> "$tmp"; printf '[*] %-36s [%s] (%s)\n' "$name" "$status" "$count"
}
run 'sudo execution' priv_esc '/usr/bin/sudo -n /usr/bin/true' /usr/bin/sudo
run 'shadow access attempt' identity '/usr/sbin/runuser -u nobody -- /usr/bin/head -c 1 /etc/shadow' /etc/shadow
run 'download tool execution' suspicious_download "$tool --version" "$tool"
run 'sshd config read' sshd_config '/usr/bin/head -c 1 /etc/ssh/sshd_config' /etc/ssh/sshd_config
run 'monitored application file write' meddefense_app ": > '$app'" "$app"
run 'cron configuration test' cron_config ": > '$cron'" "$cron"
python3 -c 'import csv,json,sys,datetime,os; p=list(csv.DictReader(open(sys.argv[1]),delimiter="\t")); list(map(lambda x: x.update(matching_event_count=int(x["matching_event_count"])),p)); ok=sum(map(lambda x: x["capture_status"]=="CAPTURED",p)); miss=len(p)-ok; json.dump({"host":os.uname().nodename,"generated_at":datetime.datetime.now(datetime.timezone.utc).isoformat(),"tests_executed":len(p),"captured":ok,"missed":miss,"tests":p},open(sys.argv[2],"w"),indent=2); print("[*] Cleaning test artifacts...\nTests executed:",len(p),"\nCaptured:",ok,"\nMissed:",miss,"\nReport saved to:",sys.argv[2]); sys.exit(bool(miss))' "$tmp" "$report"
