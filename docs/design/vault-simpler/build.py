import os, re
OUT=os.path.dirname(os.path.abspath(__file__))+'/'
BG,CARD,LINE,INK,GREY,BRASS,DARK='#0E0D0C','#1A1817','#2A2725','#F4F2EE','#A8A29A','#C9A45C','#0E0D0C'
RED,REDLINE,GREEN='#EFA08C','#6B3A30','#8FBF8F'
P={
'back':'<path d="m15 18-6-6 6-6"></path>','right':'<path d="m9 18 6-6-6-6"></path>','down':'<path d="m6 9 6 6 6-6"></path>','up':'<path d="m18 15-6-6-6 6"></path>',
'plus':'<path d="M5 12h14"></path><path d="M12 5v14"></path>',
'info':'<circle cx="12" cy="12" r="10"></circle><path d="M12 16v-4"></path><path d="M12 8h.01"></path>',
'check':'<path d="M20 6 9 17l-5-5"></path>',
'search':'<circle cx="11" cy="11" r="7"></circle><path d="m20 20-3.5-3.5"></path>',
'refresh':'<path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.7 2.7L21 8"></path><path d="M21 3v5h-5"></path><path d="M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.7-2.7L3 16"></path><path d="M8 16H3v5"></path>',
'file':'<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z"></path><path d="M14 2v4a2 2 0 0 0 2 2h4"></path>',
'cloud':'<path d="M12 13v8"></path><path d="M4 14.9A7 7 0 1 1 15.7 8h1.8a4.5 4.5 0 0 1 2.5 8.2"></path><path d="m8 17 4-4 4 4"></path>',
'monitor':'<rect x="2" y="3" width="20" height="14" rx="2"></rect><path d="M8 21h8"></path><path d="M12 17v4"></path>',
'mic':'<path d="M12 2a3 3 0 0 0-3 3v7a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3Z"></path><path d="M19 10v2a7 7 0 0 1-14 0v-2"></path><path d="M12 19v3"></path>',
'download':'<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"></path><path d="m7 10 5 5 5-5"></path><path d="M12 15V3"></path>',
'alert':'<path d="m21.7 18-8-14a2 2 0 0 0-3.5 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.7-3Z"></path><path d="M12 9v4"></path><path d="M12 17h.01"></path>',
'shield':'<path d="M20 13c0 5-3.5 7.5-7.7 9a1 1 0 0 1-.6 0C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.2-2.7a1.2 1.2 0 0 1 1.6 0C14.5 3.8 17 5 19 5a1 1 0 0 1 1 1z"></path>',
'key':'<circle cx="7.5" cy="15.5" r="5.5"></circle><path d="m21 2-9.6 9.6"></path><path d="m15.5 7.5 3 3L22 7l-3-3"></path>',
'lock':'<rect x="3" y="11" width="18" height="11" rx="2"></rect><path d="M7 11V7a5 5 0 0 1 10 0v4"></path>',
'eye':'<path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7-10-7-10-7Z"></path><circle cx="12" cy="12" r="3"></circle>',
'globe':'<circle cx="12" cy="12" r="10"></circle><path d="M2 12h20"></path><path d="M12 2a15 15 0 0 1 0 20 15 15 0 0 1 0-20"></path>',
'pencil':'<path d="M12 20h9"></path><path d="M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4Z"></path>',
'enter':'<path d="m9 10-5 5 5 5"></path><path d="M20 4v7a4 4 0 0 1-4 4H4"></path>',
'code':'<path d="M4 9h16"></path><path d="M4 15h16"></path><path d="M10 3 8 21"></path><path d="m16 3-2 18"></path>',
'qr':'<rect x="3" y="3" width="7" height="7" rx="1"></rect><rect x="14" y="3" width="7" height="7" rx="1"></rect><rect x="3" y="14" width="7" height="7" rx="1"></rect><path d="M14 14h3v3"></path><path d="M21 14v7h-4"></path><path d="M14 21v-1"></path>',
'puzzle':'<path d="M19.4 12.9a2.5 2.5 0 1 0 0-3.8V6a2 2 0 0 0-2-2h-3.1a2.5 2.5 0 1 0-3.8 0H7a2 2 0 0 0-2 2v3.2a2.5 2.5 0 1 1 0 3.6V18a2 2 0 0 0 2 2h3.2a2.5 2.5 0 1 1 3.6 0H17a2 2 0 0 0 2-2z"></path>',
'vault':'<rect x="3" y="3" width="18" height="18" rx="3"></rect><circle cx="12" cy="12" r="3.5"></circle><path d="M12 5.5v3"></path><path d="M12 15.5v3"></path><path d="M5.5 12h3"></path><path d="M15.5 12h3"></path>',
'pin':'<rect x="3" y="7" width="18" height="10" rx="2"></rect><path d="M8 12h.01"></path><path d="M12 12h.01"></path><path d="M16 12h.01"></path>',
'paste':'<rect x="8" y="2" width="8" height="4" rx="1"></rect><path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"></path>',
'wand':'<path d="m3 21 12-12"></path><path d="M15 4V2"></path><path d="M15 16v-2"></path><path d="M8 9h2"></path><path d="M20 9h2"></path><path d="M17.8 11.8 19 13"></path><path d="M17.8 6.2 19 5"></path><path d="M12.2 6.2 11 5"></path>',
'image':'<rect x="3" y="3" width="18" height="18" rx="2"></rect><circle cx="9" cy="9" r="2"></circle><path d="m21 15-3.1-3.1a2 2 0 0 0-2.8 0L6 21"></path>',
'more':'<circle cx="5" cy="12" r="1"></circle><circle cx="12" cy="12" r="1"></circle><circle cx="19" cy="12" r="1"></circle>',
'clock':'<circle cx="12" cy="12" r="10"></circle><path d="M12 6v6l4 2"></path>',
'note':'<path d="M4 6h16"></path><path d="M4 12h16"></path><path d="M4 18h10"></path>',
'passkey':'<circle cx="9" cy="8" r="4"></circle><path d="M2 21a7 7 0 0 1 10.5-6"></path><circle cx="17.5" cy="14.5" r="2.5"></circle><path d="M17.5 17v5l1.5-1.5"></path>',
'restore':'<path d="M3 12a9 9 0 1 0 3-6.7L3 8"></path><path d="M3 3v5h5"></path>',
}
def ic(n,size=20,color=BRASS,w=2,label=None,extra=''):
    a=f'role="img" aria-label="{label}"' if label else 'aria-hidden="true"'
    return f'<svg {a} width="{size}" height="{size}" viewBox="0 0 24 24" fill="none" stroke="{color}" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round" style="display: block; flex: none{extra}">{P[n]}</svg>'
EMBER=''.join(f'<rect x="{x}" y="{y}" width="14" height="14" fill="{c}"></rect>' for y,row in zip([7,25,43,61,79],[
 ['#262626','#262626','#5C4A2C','#262626','#262626'],['#262626','#7A6238','#C9A45C','#7A6238','#262626'],['#5C4A2C','#C9A45C','#F4F2EE','#C9A45C','#5C4A2C'],
 ['#262626','#7A6238','#C9A45C','#7A6238','#262626'],['#262626','#262626','#5C4A2C','#262626','#262626']]) for x,c in zip([7,25,43,61,79],row))
def circle(icon,label):
    return f'<button type="button" aria-label="{label}" style="width: 44px; height: 44px; border-radius: 22px; border: 1px solid {LINE}; background: {CARD}; display: flex; align-items: center; justify-content: center; padding: 0">{ic(icon,18)}</button>'
def bare(icon,label):
    return f'<button type="button" aria-label="{label}" style="width: 44px; height: 44px; border: 0; background: none; display: flex; align-items: center; justify-content: center; padding: 0; flex: none">{ic(icon,20)}</button>'
def topbar(left=('back','Back'),right=None):
    r=circle(*right) if right and right[0]!='info' else (bare('info',right[1]) if right else '<span style="width: 44px"></span>')
    return f'<div style="display: flex; align-items: center; justify-content: space-between; height: 44px; margin-bottom: 4px">{circle(*left)}<div role="img" aria-label="Favilla KEY" style="display: flex; align-items: center; gap: 8px; font-size: 15px; line-height: 20px"><svg aria-hidden="true" width="20" height="20" viewBox="0 0 100 100">{EMBER}</svg><span><b style="font-weight: 700">FAVILLA</b><span style="margin-left: 6px; font-weight: 300; letter-spacing: 2.7px; color: {BRASS}">KEY</span></span></div>{r}</div>'
def h1(t,color=INK,tag='h1'): return f'<{tag} style="margin: 0; font-size: 26px; line-height: 32px; font-weight: 700; color: {color}">{t}</{tag}>'
def stepbar(n,at): return '<div role="img" aria-label="Step %d of %d" style="display: flex; gap: 6px">'%(at,n)+''.join(f'<span style="flex: 1; height: 4px; border-radius: 2px; background: {BRASS if i<at else LINE}"></span>' for i in range(n))+'</div>'
def strip(steps,then=None,label='ON YOUR KEY'):
    t=''
    for i,(name,icon) in enumerate(steps):
        last=i==len(steps)-1
        if i: t+=f'<span style="height: 52px; display: flex; align-items: center">{ic("right",14,"#8C857C")}</span>'
        t+=f'<div style="flex: 1; display: flex; flex-direction: column; align-items: center; gap: 8px"><span style="width: 52px; height: 52px; border-radius: 13px; background: {BRASS if last else CARD}; display: flex; align-items: center; justify-content: center">{ic(icon,26,DARK if last else BRASS)}</span><span style="font-size: 13px; line-height: 16px; text-align: center; font-weight: {700 if last else 400}; color: {INK if last else GREY}">{name}</span></div>'
    th=f'<div style="border-top: 1px solid #3A3732; padding-top: 12px; text-align: center; font-size: 15px; line-height: 20px"><span style="color: {GREY}">Then&nbsp; </span><b style="font-weight: 600">{then}</b></div>' if then else ''
    return f'<div style="border: 1px solid #3A3732; border-radius: 16px; background: #000000; padding: 14px 10px; display: flex; flex-direction: column; gap: 12px"><span style="font-size: 13px; line-height: 16px; font-weight: 600; letter-spacing: 1.5px; color: {BRASS}; padding-left: 4px">{label}</span><div style="display: flex; align-items: flex-start">{t}</div>{th}</div>'
def row(icon,title,sub=None,right='chev',big=False,num=None,badge=None):
    h,ts,rr=(76,48,12) if big else (56,40,10)
    tile=f'<span aria-hidden="true" style="width: {ts}px; height: {ts}px; border-radius: {rr}px; background: {BG}; display: flex; align-items: center; justify-content: center; flex: none">{ic(icon,24 if big else 20) if not num else f"<b style=&quot;color: {BRASS}; font-size: 16px&quot;>{num}</b>".replace("&quot;",chr(34))}</span>'
    s=f'<span style="font-size: 14px; line-height: 18px; color: {GREY}">{sub}</span>' if sub else ''
    r={'chev':ic('right',16,GREY,extra='; margin-right: 8px'),'info':ic('info',20,extra='; margin-right: 8px'),'none':''}.get(right,right)
    b=f'<span style="font-size: 13px; font-weight: 600; color: {DARK}; background: {BRASS}; border-radius: 10px; padding: 1px 8px; margin-left: 8px">{badge}</span>' if badge else ''
    return f'<button type="button" style="min-height: {h}px; padding: {14 if big else 8}px; border: 1px solid {LINE}; border-radius: 16px; background: {CARD}; color: {INK}; display: flex; align-items: center; gap: 14px; text-align: left; width: 100%">{tile}<span style="flex: 1; min-width: 0; display: flex; flex-direction: column"><span style="font-size: 17px; line-height: 22px; font-weight: 600">{title}{b}</span>{s}</span>{r}</button>'
def drop(icon,title,open=False,count=None):
    c=f'<span style="font-size: 14px; color: {GREY}; margin-right: 6px">{count}</span>' if count else ''
    return f'<button type="button" aria-expanded="{"true" if open else "false"}" style="min-height: 52px; padding: 0 16px; border: 1px solid {LINE}; border-radius: 16px; background: {CARD}; color: {INK}; display: flex; align-items: center; gap: 12px; text-align: left; width: 100%">{ic(icon,20)}<span style="flex: 1; font-size: 17px; line-height: 22px; font-weight: 600">{title}</span>{c}{ic("up" if open else "down",16,GREY)}</button>'
def btn(text,filled=True,danger=False):
    if filled: st=f'background: {BRASS}; color: {DARK}; border: 0'
    else: st=f'background: {CARD}; color: {INK}; border: 1px solid {LINE}'
    return f'<button type="button" style="height: 54px; border-radius: 14px; {st}; font-size: 15px; font-weight: 700; letter-spacing: 2px; width: 100%">{text}</button>'
def chip(icon,text,grow=1): return f'<button type="button" style="flex: {grow} 1 auto; padding: 0 14px; white-space: nowrap; height: 44px; border-radius: 12px; border: 1px solid {LINE}; background: {CARD}; color: {INK}; font-size: 15px; font-weight: 600; display: flex; align-items: center; justify-content: center; gap: 8px">{ic(icon,18)}{text}</button>'
def label(t): return f'<span style="font-size: 13px; line-height: 16px; font-weight: 600; letter-spacing: 1.5px; color: {GREY}; margin-top: 4px">{t}</span>'
def warn(title,text=None):
    s=f'<span style="font-size: 14px; line-height: 18px; color: {INK}">{text}</span>' if text else ''
    return f'<div style="border: 1px solid {REDLINE}; border-radius: 16px; background: {CARD}; padding: 12px 14px; display: flex; align-items: flex-start; gap: 12px">{ic("alert",20,RED,extra="; margin-top: 1px")}<div style="display: flex; flex-direction: column; gap: 2px"><span style="font-size: 17px; line-height: 22px; font-weight: 600; color: {RED}">{title}</span>{s}</div></div>'
def spacer(): return '<div style="flex: 1"></div>'
def field(lab,ph,value=None,right=''):
    v=f'value="{value}"' if value else ''
    idv=re.sub(r'\W','',lab.lower())
    return f'<div style="display: flex; flex-direction: column; gap: 6px"><label for="f-{idv}" style="font-size: 13px; line-height: 16px; font-weight: 600; letter-spacing: 1.5px; color: {GREY}">{lab.upper()}</label><div style="display: flex; align-items: center; height: 54px; border: 1px solid {LINE}; border-radius: 14px; background: {CARD}; padding: 0 6px 0 16px"><input id="f-{idv}" type="text" placeholder="{ph}" {v} style="flex: 1; min-width: 0; border: 0; background: none; color: {INK}; font-family: Archivo, Arial, sans-serif; font-size: 17px; outline: none">{right}</div></div>'
def sitecard(lab,site,lines,danger=False):
    ls=''.join(f'<span style="font-size: 14px; line-height: 18px; color: {GREY}">{l}</span>' for l in lines)
    return f'<div style="border: 1px solid {LINE}; border-radius: 16px; background: {CARD}; padding: 14px 16px; display: flex; flex-direction: column; gap: 2px"><span style="font-size: 13px; line-height: 16px; font-weight: 600; letter-spacing: 1.5px; color: {GREY}">{lab}</span><span style="font-size: 20px; line-height: 26px; font-weight: 700; overflow-wrap: anywhere">{site}</span>{ls}</div>'
def sheet(title,points=None,body=None,button='GOT IT'):
    inner=body or ''.join(f'<div style="display: flex; align-items: center; gap: 14px"><span aria-hidden="true" style="width: 44px; height: 44px; border-radius: 11px; background: {BG}; display: flex; align-items: center; justify-content: center; flex: none">{ic(i,22)}</span><span style="font-size: 16px; line-height: 22px">{t}</span></div>' for i,t in points)
    b=btn(button) if button else ''
    return f'<div style="position: absolute; inset: 0; background: rgba(0,0,0,0.62)"></div><div role="dialog" aria-label="{title}" style="position: absolute; left: 0; right: 0; bottom: 0; background: {CARD}; border-radius: 24px 24px 0 0; padding: 28px 20px 28px; display: flex; flex-direction: column; gap: 16px"><h2 style="margin: 0; font-size: 22px; line-height: 28px; font-weight: 700">{title}</h2>{inner}{b}</div>'
def page(name,title,body,over=''):
    html=f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>{title}</title>
<script src="./support.js"></script>
</head>
<body>
<x-dc>
<helmet>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Archivo:wght@300;400;600;700&display=swap">
<style>
body{{margin:0}}
button{{font-family:Archivo,Arial,sans-serif;margin:0;cursor:pointer}}
button:focus-visible,input:focus-visible{{outline:3px solid #F4F2EE;outline-offset:2px}}
input::placeholder{{color:#8C857C}}
</style>
</helmet>
<div style="position: relative; width: 390px; height: 844px; box-sizing: border-box; overflow: hidden; background: {BG}; color: {INK}; font-family: Archivo, Arial, sans-serif">
<div style="height: 100%; box-sizing: border-box; padding: 20px 20px 24px; display: flex; flex-direction: column; gap: 12px">
{body}
</div>
{over}
</div>
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{{"$preview":{{"width":390,"height":844}}}}'>
class Component extends DCLogic {{
renderVals() {{ return {{}}; }}
}}
</script>
</body>
</html>
'''
    open(OUT+name+'.dc.html','w').write(html)

# ---------- 01 Vault
def acct(letter,site,user,state,last=False):
    r={'Breached':f'<span style="font-size: 13px; font-weight: 600; color: {RED}; border: 1px solid {REDLINE}; border-radius: 12px; padding: 3px 9px">Breached</span>',
       'ok':ic('check',18,GREEN,2.4,label='Strong')}.get(state) or f'<span style="font-size: 13px; font-weight: 600; color: {BRASS}; border: 1px solid #5C4A2C; border-radius: 12px; padding: 3px 9px">{state}</span>'
    return f'<button type="button" style="height: 60px; padding: 0 14px; border: 0; {"" if last else f"border-bottom: 1px solid {LINE}; "}background: none; color: {INK}; display: flex; align-items: center; gap: 12px; text-align: left"><span aria-hidden="true" style="width: 36px; height: 36px; border-radius: 9px; background: {BG}; color: {BRASS}; font-size: 16px; font-weight: 700; display: flex; align-items: center; justify-content: center; flex: none">{letter}</span><span style="flex: 1; min-width: 0; display: flex; flex-direction: column"><span style="font-size: 17px; line-height: 22px; font-weight: 600">{site}</span><span style="font-size: 14px; line-height: 18px; color: {GREY}">{user}</span></span>{r}</button>'
def pill(t,on=False,n=None):
    nn=f'<span style="color: {RED}; margin-left: 4px">{n}</span>' if n else ''
    st=f'border: 0; background: {BRASS}; color: {DARK}' if on else f'border: 1px solid {LINE}; background: {CARD}; color: {INK}'
    return f'<button type="button" style="height: 36px; padding: 0 16px; border-radius: 18px; {st}; font-size: 14px; font-weight: 600">{t}{nn}</button>'
def quick(icon,name,sub): return f'<button type="button" style="flex: 1; min-width: 0; padding: 12px 6px 10px; border: 1px solid {LINE}; border-radius: 16px; background: {CARD}; color: {INK}; display: flex; flex-direction: column; align-items: center; gap: 6px">{ic(icon,22)}<span style="display: flex; flex-direction: column; align-items: center"><span style="font-size: 14px; line-height: 18px; font-weight: 600; white-space: nowrap">{name}</span><span style="font-size: 13px; line-height: 16px; color: {GREY}; white-space: nowrap">{sub}</span></span></button>'
SEARCH=f'<div style="display: flex; align-items: center; gap: 10px; height: 48px; border: 1px solid {LINE}; border-radius: 14px; background: {CARD}; padding: 0 4px 0 14px">{ic("search",18,GREY)}<input type="search" aria-label="Search your logins" placeholder="Search" style="flex: 1; min-width: 0; border: 0; background: none; color: {INK}; font-family: Archivo, Arial, sans-serif; font-size: 17px; outline: none">{bare("mic","Say a login")}</div>'
QUICK='<div style="display: flex; gap: 8px">'+quick('lock','Sealed folder','5 files')+quick('cloud','Backup','Today')+quick('monitor','Computers','2 paired')+'</div>'
VAULT=topbar(('back','Home'),('plus','Add or sign in'))+h1('Vault')+SEARCH+QUICK+f'''<div style="display: flex; align-items: center; gap: 14px; padding: 12px 8px 12px 14px; border: 1px solid {LINE}; border-radius: 16px; background: {CARD}">
<svg role="img" aria-label="Half of your logins are strong" width="44" height="44" viewBox="0 0 44 44" style="flex: none"><circle cx="22" cy="22" r="18" fill="none" stroke="{LINE}" stroke-width="4"></circle><path d="M22 4a18 18 0 0 1 0 36" fill="none" stroke="{BRASS}" stroke-width="4" stroke-linecap="round"></path><text x="22" y="26" text-anchor="middle" font-family="Archivo, Arial, sans-serif" font-size="12" font-weight="700" fill="{INK}">50%</text></svg>
<div style="flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 2px"><span style="font-size: 17px; line-height: 22px; font-weight: 600">3 of 6 strong</span><span style="font-size: 14px; line-height: 18px; color: {RED}">3 need attention</span></div>{bare('refresh','Check for breaches again')}{bare('info','About the score')}</div>
<div style="display: flex; gap: 8px">{pill('All',True)}{pill('Needs attention',n=3)}{pill('Has a code')}</div>
<div style="border: 1px solid {LINE}; border-radius: 16px; background: {CARD}; display: flex; flex-direction: column; overflow: hidden">'''+acct('E','example-bank.com','you@example.com','Breached')+acct('M','mail.example.com','you@example.com','Reused')+acct('S','shop.example.net','you','Weak')+acct('C','cloud.example.io','you@example.com, 2 passkeys','ok')+acct('C','code.example.org','you, with a code','ok')+acct('N','news.example.com','reader','ok',True)+'</div>'
page('Main','Vault',VAULT)
page('HealthInfo','Vault, about the score',VAULT,sheet('Your score',[('shield','Strong: long, used once, and in no known breach.'),('passkey','A code or a passkey on a login lifts it.'),('refresh','The breach check sends 5 characters of a hash. Never a password.')]))
page('Add','Vault, add or sign in',VAULT,sheet('Add or sign in',body='<div style="display: flex; flex-direction: column; gap: 8px">'+row('plus','New account','Save a login on your KEY')+row('monitor','Sign in on a computer',"Scan the browser's code")+row('download','Import','From another password manager')+'</div>',button=None))

# ---------- 04 / 05 a login
def hero(letter,site,user): return f'<div style="display: flex; align-items: center; gap: 14px"><span aria-hidden="true" style="width: 52px; height: 52px; border-radius: 13px; background: {CARD}; border: 1px solid {LINE}; color: {BRASS}; font-size: 22px; font-weight: 700; display: flex; align-items: center; justify-content: center; flex: none">{letter}</span><div style="display: flex; flex-direction: column; min-width: 0"><h1 style="margin: 0; font-size: 22px; line-height: 28px; font-weight: 700; overflow-wrap: anywhere">{site}</h1><span style="font-size: 15px; line-height: 20px; color: {GREY}">{user}</span></div></div>'
def login(web):
    b=topbar(right=('more','More for this login'))+hero('E','example-bank.com','you@example.com')+btn('SIGN IN ON THE SITE')+warn('Seen in a breach','Change this password.')
    b+='<div style="display: flex; flex-direction: column; gap: 8px">'+row('x','Change the password',num=1)+row('x','Add a code','Two-factor, kept on the KEY',num=2)+row('x','Add a passkey','If the site offers one',num=3)+'</div>'
    b+=drop('globe','Websites',web,'2')
    if web:
        b+=f'<div style="border: 1px solid {LINE}; border-radius: 16px; background: {CARD}; display: flex; flex-direction: column"><div style="height: 52px; padding: 0 16px; display: flex; align-items: center; border-bottom: 1px solid {LINE}"><span style="flex: 1; font-size: 16px">example-bank.com</span><span style="font-size: 14px; color: {GREY}">Its name</span></div><div style="height: 52px; padding: 0 8px 0 16px; display: flex; align-items: center; border-bottom: 1px solid {LINE}"><span style="flex: 1; font-size: 16px">my.example-bank.com.au</span><button type="button" style="height: 44px; padding: 0 12px; border: 0; background: none; color: {RED}; font-size: 15px; font-weight: 600">Remove</button></div><div style="height: 52px; padding: 0 8px 0 16px; display: flex; align-items: center"><input type="text" aria-label="Add a website" placeholder="Add a website" style="flex: 1; min-width: 0; border: 0; background: none; color: {INK}; font-family: Archivo, Arial, sans-serif; font-size: 16px; outline: none"><button type="button" style="height: 44px; padding: 0 12px; border: 0; background: none; color: {BRASS}; font-size: 15px; font-weight: 600">Add</button></div></div>'
    b+=drop('note','Details',False)
    return b
page('Login','A login',login(False))
page('LoginWebsites','A login, websites open',login(True))

# ---------- 06 / 07 change password
small=f'<div style="display: flex; align-items: center; gap: 12px; padding: 10px 14px; border: 1px solid {LINE}; border-radius: 16px; background: {CARD}"><span aria-hidden="true" style="width: 36px; height: 36px; border-radius: 9px; background: {BG}; color: {BRASS}; font-size: 16px; font-weight: 700; display: flex; align-items: center; justify-content: center; flex: none">E</span><span style="display: flex; flex-direction: column"><span style="font-size: 17px; line-height: 22px; font-weight: 600">example-bank.com</span><span style="font-size: 14px; line-height: 18px; color: {GREY}">you@example.com</span></span></div>'
toggle=f'<div style="display: flex; align-items: center; gap: 4px; padding: 6px 8px 6px 16px; border: 1px solid {LINE}; border-radius: 16px; background: {CARD}"><span id="keep" style="flex: 1; font-size: 17px; line-height: 22px; font-weight: 600">Keep the old one as a spare</span>{bare("info","About the spare copy")}<button type="button" role="switch" aria-checked="true" aria-labelledby="keep" style="width: 52px; height: 32px; border-radius: 16px; border: 0; background: {BRASS}; padding: 3px; display: flex; justify-content: flex-end; flex: none; margin-right: 6px"><span style="width: 26px; height: 26px; border-radius: 13px; background: {INK}"></span></button></div>'
page('Change','Change password',topbar()+h1('Change password')+small+field('New password','Type or paste it',right=bare('eye','Show the password'))+f'<div style="display: flex; gap: 8px">{chip("paste","Paste")}{chip("wand","Make a strong one")}</div>'+toggle+spacer()+btn('CHANGE ON THE KEY'))
wait=f'<div style="display: flex; align-items: center; gap: 12px; padding: 14px 16px; border: 1px solid {LINE}; border-radius: 16px; background: {CARD}"><svg role="img" aria-label="Waiting" width="22" height="22" viewBox="0 0 24 24" fill="none" stroke-width="2.5" stroke-linecap="round" style="flex: none"><circle cx="12" cy="12" r="9" stroke="{LINE}"></circle><path d="M12 3a9 9 0 0 1 9 9" stroke="{BRASS}"></path></svg><span style="font-size: 17px; line-height: 22px; font-weight: 600">Waiting for your KEY</span></div>'
plain=lambda icon,t: f'<div style="display: flex; align-items: center; gap: 10px; padding: 0 4px">{ic(icon,18)}<span style="font-size: 15px; line-height: 20px; font-weight: 600">{t}</span></div>'
page('ChangeKey','Change password, on the KEY',topbar()+h1('Hold ENTER on your KEY')+strip([('CHANGE ENTRY','pencil'),('Hold ENTER','enter')],'check it shows example-bank.com')+wait+plain('eye','Nothing changes until you hold ENTER')+spacer()+btn('CANCEL',False))

# ---------- 08 new account
page('New','New account',topbar()+h1('New account')+field('Site','example.com')+field('Username','you@example.com')+field('Password','Type or paste it',right=bare('eye','Show the password'))+f'<div style="display: flex; gap: 8px">{chip("paste","Paste")}{chip("wand","Make a strong one")}</div>'+drop('note','Add a note')+spacer()+btn('ADD TO THE KEY'))

# ---------- 09 to 11 sign in on a computer
cam=f'<div style="flex: 1; border-radius: 16px; background: {CARD}; position: relative; display: flex; align-items: center; justify-content: center"><span style="font-size: 14px; color: {GREY}">The camera shows here</span>'+''.join(f'<span aria-hidden="true" style="position: absolute; {v}: 22px; {h}: 22px; width: 34px; height: 34px; border-{v}: 2px solid {BRASS}; border-{h}: 2px solid {BRASS}; border-{v}-{h}-radius: 6px"></span>' for v in ('top','bottom') for h in ('left','right'))+'</div>'
page('ComputerScan','Sign in on a computer, scan',topbar(right=('info','About signing in on a computer'))+stepbar(3,1)+h1("Scan the browser's code")+strip([('Favilla button','puzzle'),('Its code','qr')],label='ON THE COMPUTER')+cam+f'<span style="text-align: center; font-size: 15px; line-height: 20px; color: {GREY}">Point this iPhone at the code.</span>')
codecard=f'<div style="border: 1px solid #5C4A2C; border-radius: 16px; background: {CARD}; padding: 14px 16px; display: flex; flex-direction: column; gap: 2px"><span style="font-size: 13px; line-height: 16px; font-weight: 600; letter-spacing: 1.5px; color: {GREY}">CODE</span><span style="font-size: 34px; line-height: 40px; font-weight: 700; color: {BRASS}; letter-spacing: 1px">201 822</span><span style="font-size: 15px; line-height: 20px; font-weight: 600">The browser shows the same six digits</span></div>'
page('ComputerCheck','Sign in on a computer, check',topbar(right=('info','About signing in on a computer'))+stepbar(3,2)+h1('Same code? Hold ENTER')+sitecard('NEW LOGIN ON','eessplatform.eess.gov.au',['as accounts@example.com','Chrome on Windows'])+codecard+strip([('NEW ENTRY','plus'),('Hold ENTER','enter')],'check it shows the same site')+plain('alert','Different digits? Stop. Do not press ENTER.').replace(BRASS,RED)+spacer()+btn('STOP',False))
page('ComputerWarn','A browser not paired',topbar(right=('info','About pairing a browser'))+h1('Not a browser you have paired',RED)+sitecard('SIGNING IN ON','eessplatform.eess.gov.au',['as accounts@example.com','Chrome on Windows'])+warn('It asks for a saved password','Go on only if you opened this code yourself, from the Favilla button in your own browser.')+btn('STOP')+drop('monitor','Pair this browser')+spacer())

# ---------- 12 / 13 sealed folder
lockcard=f'<div style="display: flex; align-items: center; gap: 14px; padding: 14px; border: 1px solid {LINE}; border-radius: 16px; background: {CARD}"><span aria-hidden="true" style="width: 48px; height: 48px; border-radius: 12px; background: {BG}; display: flex; align-items: center; justify-content: center; flex: none">{ic("lock",24)}</span><span style="display: flex; flex-direction: column"><span style="font-size: 17px; line-height: 22px; font-weight: 600">Locked</span><span style="font-size: 14px; line-height: 18px; color: {GREY}">5 files, 120 KB</span></span></div>'
page('FolderLocked','Sealed folder, locked',topbar(right=('info','About the sealed folder'))+h1('Sealed folder')+lockcard+btn('OPEN WITH THE KEY')+strip([('VAULT','vault'),('Press ENTER','enter')],'when it asks')+drop('qr','Open by QR code instead')+spacer())
def frow(icon,name,sub,last=False): return f'<div style="height: 60px; padding: 0 2px 0 14px; display: flex; align-items: center; gap: 12px; {"" if last else f"border-bottom: 1px solid {LINE}"}"><span aria-hidden="true" style="width: 36px; height: 36px; border-radius: 9px; background: {BG}; display: flex; align-items: center; justify-content: center; flex: none">{ic(icon,18)}</span><span style="flex: 1; min-width: 0; display: flex; flex-direction: column"><span style="font-size: 17px; line-height: 22px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">{name}</span><span style="font-size: 14px; line-height: 18px; color: {GREY}">{sub}</span></span><button type="button" aria-label="More for {name}" style="width: 44px; height: 44px; border: 0; background: none; display: flex; align-items: center; justify-content: center; padding: 0">{ic("more",20,GREY)}</button></div>'
page('FolderOpen','Sealed folder, open',topbar(right=('lock','Lock the folder'))+f'<div style="display: flex; align-items: baseline; justify-content: space-between">{h1("Sealed folder")}<span style="font-size: 14px; color: {GREY}">Open, 5 files</span></div>'+f'<div style="display: flex; gap: 8px">{chip("file","Add files")}{chip("image","Add photos")}</div>'+f'<div style="border: 1px solid {LINE}; border-radius: 16px; background: {CARD}; display: flex; flex-direction: column">'+frow('file','Title deed.pdf','12 KB, 26 Dec')+frow('file','Insurance policy.pdf','10 KB, 23 Dec')+frow('image','Passport photo page.jpg','45 KB, 17 Dec')+frow('note','Recovery notes.txt','56 bytes, 26 Nov')+frow('file','Will 2026.docx','48 KB, 12 Nov',True)+'</div>'+plain('clock','Locks when you leave, and after 5 minutes')+spacer())

# ---------- 14 backup
done=f'<div style="display: flex; align-items: center; gap: 14px; padding: 14px; border: 1px solid {LINE}; border-radius: 16px; background: {CARD}"><span aria-hidden="true" style="width: 48px; height: 48px; border-radius: 12px; background: {BG}; display: flex; align-items: center; justify-content: center; flex: none">{ic("check",24,GREEN,2.4)}</span><span style="display: flex; flex-direction: column"><span style="font-size: 17px; line-height: 22px; font-weight: 600">Backed up</span><span style="font-size: 14px; line-height: 18px; color: {GREY}">Today, 9:41</span></span></div>'
page('Backup','Backup',topbar(right=('info','About the backup'))+h1('Backup')+done+btn('BACK UP NOW')+strip([('VAULT','vault'),('PIN in','pin')],label='YOUR KEY NEEDS')+drop('restore','Restore')+spacer())
print('ok')
