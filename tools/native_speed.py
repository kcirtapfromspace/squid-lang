#!/usr/bin/env python3
"""How fast our own machine code is, next to today's test build and the finished program, on the held-out programs. With zig-out/bin/squidc-self."""
import json, os, statistics as st, subprocess, sys, time
from pathlib import Path
root=Path(__file__).resolve().parent.parent; os.chdir(root); N=root/'.cache/native'
only=sys.argv[1:]
base={k:v for k,v in os.environ.items() if k!='SQUID_NATIVE'}
nat=dict(base,SQUID_NATIVE='only',SQUID_CACHE=str(N/'cache')); c=dict(base,SQUID_NATIVE='no',SQUID_CACHE=str(N/'ccache'))
d=str(root/'zig-out/bin/squidc-self'); (N/'rel').mkdir(parents=True,exist_ok=True); subprocess.run([d,'run','tests/run/basics.sq'],env=nat,capture_output=True)
def t(cmd,env,n=2):
    o=[]
    for _ in range(n):
        b=time.perf_counter(); p=subprocess.run(cmd,env=env,capture_output=True); o.append(time.perf_counter()-b)
        if p.returncode: return float('nan'),p.stderr[-300:].decode()
    return min(o),p.stdout
jobs=[(f,n) for g in('heldout','heldout2') for f,n in((f'evals/{g}/{k}.sq',str(max(n//3,1) if k not in('queens','matmul','life','dijkstra') else n)) for k,n in json.loads(Path(f'evals/{g}/sizes.json').read_text()).items())]
if only: jobs=[j for j in jobs if any(o in j[0] for o in only)]
from concurrent.futures import ThreadPoolExecutor
def build(j):
    r=N/'rel'/Path(j[0]).stem; subprocess.run([d,'build',j[0],'-o',r],env=c,check=True,capture_output=True); subprocess.run([d,'run',j[0],'--',j[1]],env=c,capture_output=True)
with ThreadPoolExecutor(4) as ex: list(ex.map(build,jobs))
rows=[]
print(f"{'':20}{'own':>8}{'dev C':>8}{'release':>8}   own/dev own/rel")
for f,n in jobs:
    s=Path(f).stem; a,x=t([d,'run',f,'--',n],nat); b,y=t([d,'run',f,'--',n],c); r,z=t([str(N/'rel'/s),n],base)
    note='' if x==y==z else f'  DIFFERENT {x[-150:]!r}'
    rows.append((a/b,a/r)); print(f"{s:20}{a:8.3f}{b:8.3f}{r:8.3f}   {a/b:6.2f} {a/r:6.2f}{note}",flush=True)
ok=[x for x in rows if x[0]==x[0]]
print('median own/dev %.2f, own/release %.2f; worst %.2f, %.2f'%(st.median(x[0] for x in ok),st.median(x[1] for x in ok),max(x[0] for x in ok),max(x[1] for x in ok)))
