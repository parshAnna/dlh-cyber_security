

#!/bin/bash
set -Eeuo pipefail
cd "$(dirname -- "$0")"
[[ -s lynis_findings.json ]] || { echo 'Missing baseline lynis_findings.json' >&2; exit 1; }
if [[ -f hardening_improvement.json ]] && ! grep -q '"resolved_findings"' hardening_improvement.json; then echo 'Back up Task 14 hardening_improvement.json first' >&2; exit 1; fi
if [[ ! -s lynis_post_findings.json ]]; then
  [[ $EUID -eq 0 && $(. /etc/os-release; echo "$ID") == ubuntu ]] || { echo 'Provide post JSON or run with sudo on Ubuntu' >&2; exit 1; }
  report=$(mktemp); trap 'rm -f "$report"' EXIT
  lynis audit system --quick --no-colors --report-file "$report" >/dev/null
  bash ./2-lynis_parse.sh "$report" > lynis_post_findings.json
fi
python3 - <<'PY'
import json; from pathlib import Path; from collections import Counter
b=json.loads(Path('lynis_findings.json').read_text())
a=json.loads(Path('lynis_post_findings.json').read_text())
key=lambda x:(x['severity'],x['test_id'],x['message'])
old,new=Counter(map(key,b['findings'])),Counter(map(key,a['findings']))
inflate=lambda c:list(map(lambda x:dict(zip(('severity','test_id','message'),x)),sorted(c.elements())))
r,m,n=old-new,old&new,new-old
bs,af=int(b['hardening_index']),int(a['hardening_index'])
warnings=sum(map(lambda x:x[0]=='warning',(m+n).elements()))
out={'before_score':bs,'after_score':af,'delta':af-bs,'resolved_findings':inflate(r),'remaining_findings':inflate(m),'new_findings':inflate(n),'resolved_count':r.total(),'remaining_count':m.total(),'new_count':n.total(),'residual_risk_summary':f'{m.total()} persistent and {n.total()} new findings; {warnings} warnings remain or are new. Review new issues first.'}
Path('hardening_improvement.json').write_text(json.dumps(out,indent=2)+'\n')
print(f'Before: {bs}\nAfter: {af}\nDelta: {af-bs:+d}\nFindings resolved: {r.total()}\nFindings remaining: {m.total()}\nNew findings: {n.total()}\nReport saved to: hardening_improvement.json')
PY
