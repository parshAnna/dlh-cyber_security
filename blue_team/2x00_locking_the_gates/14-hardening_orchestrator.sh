#!/bin/bash
# MedDefense Task 14 - safe, sequential hardening orchestration.
set -Eeuo pipefail
umask 077
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
RUN_JSON="$SCRIPT_DIR/hardening_run.json"
IMPROVEMENT_JSON="$SCRIPT_DIR/hardening_improvement.json"
LOG_DIR="$SCRIPT_DIR/hardening_evidence"
MODE=${1:---apply}
[[ $# -le 1 && ( $MODE == --check || $MODE == --apply ) ]] || { echo 'Usage: sudo ./14-hardening_orchestrator.sh [--check|--apply]' >&2; exit 2; }
CHECK_ONLY=0
[[ $MODE == --check ]] && CHECK_ONLY=1

STEPS=(
  0-baseline_snapshot.sh
  lynis-baseline
  4-ssh_hardening.sh
  5-sysctl_hardening.sh
  6-filesystem_hardening.sh
  7-service_minimization.sh
  8-pam_hardening.sh
  9-apparmor_config.sh
  10-auditd_config.sh
  11-audit_coverage_test.sh
  12-log_config.sh
  13-firewall_baseline.sh
  15-validation.sh
)

fail_precheck() {
  local reason="$*" tmp
  printf 'Pre-checks: FAIL - %s\n' "$reason" >&2
  if [[ "$MODE" == --apply ]] && command -v python3 >/dev/null 2>&1; then
    tmp="$(mktemp "$SCRIPT_DIR/.precheck.XXXXXX")" || exit 1
    if PRECHECK_REASON="$reason" python3 -c 'import json,os,sys; from pathlib import Path; Path(sys.argv[1]).write_text(json.dumps({"status":"failed","phase":"precheck","error":os.environ["PRECHECK_REASON"],"scheduled":13,"completed":0,"failed":0,"exit_code":1,"steps":[]},indent=2)+"\n")' "$tmp"; then
      mv -f -- "$tmp" "$SCRIPT_DIR/hardening_precheck_failure.json"
    else
      rm -f -- "$tmp"
    fi
  fi
  exit 1
}
[[ $EUID -eq 0 ]] || fail_precheck 'run with sudo/root'
[[ -f /etc/os-release ]] && . /etc/os-release
[[ ${ID:-} == ubuntu ]] || fail_precheck 'Ubuntu VM required; never run on Fedora host'
if [[ $MODE == --apply && ${SSH_ACCESS_VERIFIED:-no} != yes ]]; then fail_precheck 'verify public-key login for sysadmin AND medadmin, then export SSH_ACCESS_VERIFIED=yes'; fi
for cmd in python3 lynis flock bash date mktemp; do
  command -v "$cmd" >/dev/null 2>&1 || fail_precheck "missing command: $cmd"
done
[[ ! -L "$RUN_JSON" && ! -L "$IMPROVEMENT_JSON" && ! -L "$LOG_DIR" ]] || fail_precheck 'report path is a symlink'
for step in "${STEPS[@]}"; do
  [[ "$step" == lynis-baseline ]] && continue
  [[ -f "$SCRIPT_DIR/$step" && -r "$SCRIPT_DIR/$step" && ! -L "$SCRIPT_DIR/$step" ]] || fail_precheck "missing/unreadable/linked: $step"
  bash -n "$SCRIPT_DIR/$step" || fail_precheck "syntax error in $step"
done
printf 'Pre-checks: PASS\nSteps scheduled: %s\n' "${#STEPS[@]}"
(( CHECK_ONLY )) && { echo 'Check-only: no hardening changes made'; exit 0; }
mkdir -p -- "$LOG_DIR"
exec 9>"$LOG_DIR/.orchestrator.lock"
flock -n 9 || fail_precheck 'another orchestration is running'
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
WORK_DIR="$(mktemp -d "$LOG_DIR/.run-${RUN_ID}.XXXXXX")"
STEP_RECORDS_PATH="$WORK_DIR/steps.tsv"
: > "$STEP_RECORDS_PATH"
STARTED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
BEFORE=''; AFTER=''; COMPLETED=0; FAILED=0; ERROR=''; STATUS='failed'

# Generate atomically, even when interrupted or when an intermediate step fails.
write_reports() {
  local finished tmp1 tmp2
  finished="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  tmp1="$(mktemp "$SCRIPT_DIR/.hardening_run.XXXXXX")"
  tmp2="$(mktemp "$SCRIPT_DIR/.hardening_improvement.XXXXXX")"
  if ! RUN_ID="$RUN_ID" STARTED="$STARTED" FINISHED="$finished" STATUS="$STATUS" \
      BEFORE="$BEFORE" AFTER="$AFTER" COMPLETED="$COMPLETED" FAILED="$FAILED" ERROR="$ERROR" \
      STEP_RECORDS_PATH="$STEP_RECORDS_PATH" python3 - "$tmp1" "$tmp2" <<'PY'
import json, os, sys
from pathlib import Path
v = os.environ
score = lambda name: int(v[name]) if v[name].isdigit() else None
before, after = score('BEFORE'), score('AFTER')
steps = []
for line in Path(v['STEP_RECORDS_PATH']).read_text().splitlines():
    name, start, end, seconds, code, logfile = line.split('\t')
    steps.append(dict(step=name, started_at=start, finished_at=end,
                      duration_seconds=int(seconds), exit_code=int(code), log=logfile,
                      status='passed' if code == '0' else 'failed'))
run = dict(run_id=v['RUN_ID'], started_at=v['STARTED'], finished_at=v['FINISHED'],
           status=v['STATUS'], scheduled=13, completed=int(v['COMPLETED']),
           failed=int(v['FAILED']), error=v['ERROR'] or None, steps=steps)
improvement = dict(run_id=v['RUN_ID'], before_lynis_score=before,
                   after_lynis_score=after, delta=after-before if before is not None and after is not None else None,
                   status=v['STATUS'])
Path(sys.argv[1]).write_text(json.dumps(run, indent=2)+'\n')
Path(sys.argv[2]).write_text(json.dumps(improvement, indent=2)+'\n')
PY
  then
    echo 'ERROR: failed to generate JSON reports' >&2
    rm -f -- "$tmp1" "$tmp2"
    return 1
  fi
  mv -fT -- "$tmp1" "$RUN_JSON" || return 1
  mv -fT -- "$tmp2" "$IMPROVEMENT_JSON" || return 1
}
cleanup() {
  local code=$?
  trap - EXIT INT TERM
  if [[ "$STATUS" != success ]]; then
    [[ -n "$ERROR" ]] || ERROR="Interrupted or failed (exit $code)"
  fi
  if ! write_reports; then
    echo 'ERROR: JSON reports could not be saved' >&2
    STATUS=failed
    code=1
  fi
  rm -rf -- "$WORK_DIR"
  printf 'Steps completed: %s\nSteps failed: %s\n' "$COMPLETED" "$FAILED"
  printf 'Before Lynis score: %s\nAfter Lynis score: %s\n' "${BEFORE:-N/A}" "${AFTER:-N/A}"
  if [[ "$BEFORE" =~ ^[0-9]+$ && "$AFTER" =~ ^[0-9]+$ ]]; then
    printf 'Delta: %+d\n' "$((AFTER-BEFORE))"
  else
    echo 'Delta: N/A'
  fi
  printf 'Run log saved to: %s\nImprovement saved to: %s\n' "$RUN_JSON" "$IMPROVEMENT_JSON"
  if [[ "$STATUS" == success ]]; then exit 0; else (( code == 0 )) && code=1; exit "$code"; fi
}
trap cleanup EXIT
trap 'ERROR="Interrupted by SIGINT"; exit 130' INT
trap 'ERROR="Interrupted by SIGTERM"; exit 143' TERM

# Write one record per finished step, with timestamps, exit code and its private log.
record_step() {
  local step="$1" begin="$2" end="$3" elapsed="$4" code="$5" log="$6"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$step" "$begin" "$end" "$elapsed" "$code" "$log" >> "$STEP_RECORDS_PATH"
  if (( code == 0 )); then
    [[ "$step" == lynis-after ]] || ((COMPLETED+=1))
  else
    ((FAILED+=1)); ERROR="$step failed (exit $code)"
  fi
}

run_script() {
  local step="$1" start_iso end_iso start_s end_s code=0 log
  start_iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; start_s="$(date +%s)"
  log="$LOG_DIR/${RUN_ID}-${step%.sh}.log"
  echo "Running: $step"
  local args=()
  case "$step" in 6-*|7-*|8-*|9-*|10-*|13-*) args=(--apply);; esac
  bash "$SCRIPT_DIR/$step" "${args[@]}" >"$log" 2>&1 || code=$?
  end_iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; end_s="$(date +%s)"
  record_step "$step" "$start_iso" "$end_iso" "$((end_s-start_s))" "$code" "$log"
  (( code == 0 )) || { echo "FAILED: $step (see $log)" >&2; return "$code"; }
}

run_lynis() {
  local phase="$1" start_iso end_iso start_s end_s code=0 log report found
  start_iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; start_s="$(date +%s)"
  log="$LOG_DIR/${RUN_ID}-lynis-${phase}.log"
  report="$LOG_DIR/${RUN_ID}-lynis-${phase}.dat"
  echo "Running: Lynis $phase"
  lynis audit system --quick --no-colors --report-file "$report" >"$log" 2>&1 || code=$?
  if (( code == 0 )); then
    found="$(sed -n 's/^hardening_index=\([0-9][0-9]*\).*$/\1/p' "$report" | tail -n 1)"
    if [[ "$found" =~ ^[0-9]+$ ]] && (( found <= 100 )); then
      if [[ "$phase" == before ]]; then BEFORE="$found"; else AFTER="$found"; fi
    else
      code=1; echo 'Missing/invalid hardening_index in Lynis report' >> "$log"
    fi
  fi
  end_iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; end_s="$(date +%s)"
  record_step "lynis-$phase" "$start_iso" "$end_iso" "$((end_s-start_s))" "$code" "$log"
  (( code == 0 )) || { echo "FAILED: Lynis $phase (see $log)" >&2; return 1; }
}

run_script '0-baseline_snapshot.sh'
run_lynis before
for step in "${STEPS[@]:2}"; do run_script "$step"; done
# Final Lynis is an additional measurement, not an additional hardening step.
run_lynis after
STATUS=success
