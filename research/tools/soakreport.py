#!/usr/bin/env python3
"""soakreport.py <trace> <start HH:MM:SS> <seconds>: what every unit said during a recorded soak.
State and elapsed of each status, timecode drift against ATEM, battery. Elapsed uses our clock at arrival."""
import sys,json,os,statistics as st
f,start,secs=sys.argv[1],sys.argv[2],float(sys.argv[3])
names={d['mac'][-6:]:d['name'] for d in json.load(open(os.path.expanduser('~/Library/Application Support/unpleasant-production/Devices.json')))['devices']}
up0=None; S={}; B={}; bat={}
def bits(v,s,n): return v>>s&((1<<n)-1)
for l in open(f):
    p=l.split()
    if up0 is None and len(p)>1 and p[1][:8]>=start: up0=float(p[0])
    if len(p)<5 or p[2]!='R' or p[4]!='FF03' and 'B51E' not in p[-1][:4]: continue
    h=p[-1]
    if not h.startswith('B51E') or len(h)!=60: continue
    b=bytes.fromhex(h); n=names.get(b[6:9].hex().upper()); pl=b[9:29]
    if n is None or (sum(pl[:19])+pl[0])&255!=pl[19]: continue
    t=float(p[0]); d=pl[3:17]; v=int.from_bytes(d,'little')
    if pl[0]==0x4C:
        tc=bits(v,1,5)*3600+bits(v,6,6)*60+bits(v,12,6)+bits(v,18,6)/24
        S.setdefault(n,[]).append((t,tc,bits(v,24,10)*3600+bits(v,34,6)*60+bits(v,40,6),bits(v,86,3),bits(v,46,10)*3600+bits(v,56,6)*60+bits(v,62,6)))
    elif pl[0]==0x54:
        if n[:3]!='MIC': bat.setdefault(n,[]).append((t,d[7]&7,0))
        w=int.from_bytes(d[2:5],'little'); S.setdefault(n,[]).append((t,bits(w,1,5)*3600+bits(w,6,6)*60+bits(w,12,6)+bits(w,18,6)/24,None,None,None))
    elif pl[0]==0x3D and n[:3]=='MIC':
        w=int.from_bytes(d[7:10],'little'); bat.setdefault(n,[]).append((t,bits(w,12,3),bits(w,0,6)*60+bits(w,6,6)))
def off(rows):
    # replies are only ever late, so the largest (timecode - our clock) is nearest the truth
    o=sorted((((r[1]-r[0]+43200)%86400-43200) for r in rows)); return o[-max(1,len(o)//50)-0] if len(o)>50 else o[-1]
end=up0+secs; res={}
for n,rows in S.items():
    a=[r for r in rows if up0+5<r[0]<up0+905]; z=[r for r in rows if end-905<r[0]<end-5]
    res[n]=(off(a),off(z))
ref=res['ATEM'][1]-res['ATEM'][0]
for n in names.values():
    rows=S.get(n,[]); inn=[r for r in rows if up0+4<r[0]<end-1 and r[3] is not None]
    a,z=res[n]; s=f"{n:7} drift from ATEM {(z-a-ref)*24:+.1f} frames, from Mac {(z-a)*1000:+.0f} ms"
    if inn:
        states={x:sum(r[3]==x for r in inn) for x in {r[3] for r in inn}}
        back=sum(1 for x,y in zip(inn,inn[1:]) if y[2]<x[2]-3); lead=[r[2]-(r[0]-up0) for r in inn]
        s+=f" | states {states} elapsed back>3s {back}, last {inn[-1][2]} s, lead {min(lead):.1f}..{max(lead):.1f} | card used {inn[0][4]-inn[-1][4]} s"
    q=bat.get(n,[])
    if q: 
        ch=[]; 
        for t,x,m in q:
            if not ch or ch[-1][1]!=x: ch.append((round((t-up0)/60),x))
        s+=f" | battery {ch[:8]}"
    print(s)
