#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
python3 - <<'PY'
import json,sys,socket,hashlib
from pathlib import Path
names='cis_profile.json gap_analysis.json remediation_queue.json audit_validation.json validation_results.json hardening_improvement.json'.split()
def load(n):
    p=Path(n)
    if not p.is_file(): sys.exit('Missing evidence file: '+n)
    return json.loads(p.read_text())
p,g,q,a,v,h=map(load,names)
def walk(x):
    if isinstance(x,list): return sum(map(walk,x),[])
    if isinstance(x,dict): return [x]+sum(map(walk,x.values()),[])
    return []
selected=p['controls']; ids=set(map(lambda x:x['control_id'],selected)); items=list(filter(lambda x:isinstance(x,dict) and x.get('control_id') in ids,walk(v)))
verified=set(map(lambda x:x['control_id'],filter(lambda x:x.get('passed') is True or str(x.get('status',x.get('result',''))).lower() in ('pass','passed','verified','compliant'),items)))
remediated=set(map(lambda x:x['control_id'],filter(lambda x:x.get('remediated') is True or str(x.get('remediation_status','')).lower() in ('applied','completed','remediated'),items)))
raw=list(filter(lambda x:isinstance(x,dict) and x.get('control_id') in ids,walk(v.get('deviations',[])) + walk(q.get('deviations',[])))); deviations=list(map(lambda x:dict(control_id=x['control_id'],reason=x.get('reason'),risk_accepted=x.get('risk_accepted'),compensating_control=x.get('compensating_control'),owner=x.get('owner')),raw))
residual=h.get('remaining_findings',[])+h.get('new_findings',[]); percent=round(100*len(verified)/len(ids or {None}),1)
report=dict(system_identity=g.get('assessed_asset',q.get('assessed_asset',socket.gethostname())),hardening_date=v.get('hardening_date',h.get('finished_at')),selected_controls=selected,remediated_controls=sorted(remediated),verified_controls=sorted(verified),unresolved_controls=sorted(ids-verified),deviations=deviations,compensating_controls=list(filter(None,map(lambda x:x.get('compensating_control'),deviations))),residual_lynis_findings=residual,final_compliance_percentage=percent,compliance_basis='Provisional evidence coverage; not production compliance',validation_system_identity=v.get('system'),validation_control_mappings_verified=v.get('control_mappings_verified',False),validation_log_source=v.get('source_file'),validation_log_sha256=v.get('source_sha256'),assessment_status='provisional',evidence_limitations=['No dated successful production hardening run documented','Validation performed on test clone, not independently on production','No approved deviations or risk owners documented'],evidence_files_used=names,evidence_sha256=dict(map(lambda n:(n,hashlib.sha256(Path(n).read_bytes()).hexdigest()),names)),documentation_gaps=list(filter(lambda x:not all(map(lambda k:x.get(k) is not None,('reason','risk_accepted','compensating_control','owner'))),deviations)))
report['partial_control_evidence']=v.get('partial_control_evidence',[])
report['failed_validation_tests']=list(filter(lambda x:x.get('status')=='fail',v.get('tests',[])))
Path('compliance_report.json').write_text(json.dumps(report,indent=2,ensure_ascii=False)+'\n')
print('Evidence files loaded:',len(names),'\nControls selected:',len(ids),'\nControls remediated:',len(remediated),'\nControls verified:',len(verified),'\nDeviations documented:',len(deviations),'\nOverall compliance:',str(percent)+'%','\nResidual findings:',len(residual),'\nReport saved to: compliance_report.json')
PY
