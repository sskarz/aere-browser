import json,re,os,datetime,demos
D=demos.D; OUT='/tmp/aere-settings/out/project/'
FONTS='<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Newsreader:ital,opsz,wght@1,6..72,700&amp;family=Nunito:wght@500;600;700;800&amp;display=swap">'
data=open('data.js').read(); logic=open('logic.js').read()
def page(name,title,body,css,props,script):
    pj=json.dumps(props,ensure_ascii=False).replace('&','&amp;').replace("'",'&#39;')
    h=f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>{title}</title>
<script src="./support.js"></script>
</head>
<body>
<x-dc>
<helmet>
{FONTS}
<style>
body{{margin:0}}
{css}
</style>
</helmet>
{body}
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{pj}'>
{script}
</script>
</body>
</html>
'''
    open(OUT+name,'w').write(h); print(name,len(h))
sp=lambda css:re.sub(r'\}(?=\})','} ',css)
# ---- Demo component
ifs=''.join(f'<sc-if value="{{{{ on.{k} }}}}" hint-placeholder-val="{{{{ {"true" if k=="pip" else "false"} }}}}"><svg class="{{{{ cls }}}}" viewBox="0 0 320 190" role="img" aria-label="{d["cap"]}">{demos.DEFS}{d["svg"]}</svg></sc-if>\n' for k,d in D.items())
page('Demo.dc.html','Mini tutorial',f'<div style="width: 100%; background: var(--stage, #EFECE3); border-radius: 9px; overflow: hidden">\n{ifs}</div>',sp(demos.CSS.strip()+'\n'+'\n'.join(demos.KF)),
 {"demo":{"editor":"enum","options":list(D),"default":"pip"},"still":{"editor":"boolean","default":False},"held":{"editor":"boolean","default":False},"$preview":{"width":480,"height":285}},
 '''class Component extends DCLogic {
 renderVals() {
  const id = this.props.demo ?? 'pip';
  return { on: { [id]: true }, cls: 'd' + (this.props.still ? ' still' : '') + (this.props.held ? ' held' : '') };
 }
}''')
# ---- shared look
VARS='''.win,.gal{--paper:#F7F5EF;--side:#EFECE4;--card:#FFFDF8;--ink:#151515;--ink2:#5B5953;--line:#D6D1C5;--stage:#ECE8DD;--accent:#C92A2A;--hover:#F1EDE3;--im:#E9E4D8;--ln:#CFCABD;--sp:#EC9576;--bl:#8DB2E8;--ms:#9DC7A4;--link:#23439B;--hl:#F6E08F;--ad:#F3D9A4;--pv:#8C887D;--tink:#35332E;--tblue:#23439B;--tmoss:#2C5C3B}
.win.dk,.gal.dk{--paper:#191918;--side:#141413;--card:#222220;--ink:#F2F0E8;--ink2:#B0ADA3;--line:#3B3935;--stage:#2B2A27;--accent:#FF6B6B;--hover:#2B2A27;--im:#34322E;--ln:#54514B;--sp:#A4553C;--bl:#3E619C;--ms:#3E6B4A;--link:#9DB5FF;--hl:#6B5A1C;--ad:#C99A3F;--pv:#5A574F;--tink:#57544D;--tblue:#36569E;--tmoss:#3C6A4C}
'''
BASE=VARS+'''.win{position:relative;box-sizing:border-box;overflow:hidden;background:var(--paper);color:var(--ink);font:600 13px/1.35 ui-rounded,"SF Pro Rounded",Nunito,system-ui,sans-serif;display:flex;-webkit-font-smoothing:antialiased}
.win *{box-sizing:border-box}.win button,.win input{font:inherit;color:inherit;margin:0}.win button{cursor:pointer;background:none;border:0;padding:0;text-align:left}.win button:focus-visible,.win input:focus-visible{outline:2.5px solid var(--accent);outline-offset:2px}
.win h1,.win h2,.serif{font-family:ui-serif,"New York",Newsreader,Georgia,serif;font-style:italic;font-weight:700;margin:0}
.lights{display:flex;gap:8px}.lights i{width:12px;height:12px;border-radius:50%;border:1px solid rgba(0,0,0,.18)}
.find{position:relative;display:block}.win .find input{width:100%;height:30px;border:1.4px solid var(--line);border-radius:8px;background:var(--card);padding:0 26px 0 28px}.win .find input::placeholder{color:var(--ink2);opacity:1}.find svg{position:absolute;left:9px;top:8px;width:14px;height:14px}.win .find button{position:absolute;right:4px;top:3px;width:24px;height:24px;text-align:center}
.tile{width:22px;height:22px;border-radius:6px;display:grid;place-items:center;flex:none;color:#fff}.tile svg{width:15px;height:15px}.t-ink{background:var(--tink)}.t-blue{background:var(--tblue)}.t-moss{background:var(--tmoss)}
.st{fill:none;stroke:currentColor;stroke-width:1.7;stroke-linecap:round;stroke-linejoin:round}
.win .nav{display:flex;align-items:center;gap:9px;width:100%;height:32px;padding:0 8px;border-radius:9px;border:1.5px solid transparent}.win .nav:hover{background:var(--hover)}.win .nav.on{background:var(--card);border-color:var(--ink);font-weight:700}.nav.on span{box-shadow:0 2px 0 -.2px var(--accent)}
.win .about{display:flex;align-items:center;gap:10px;width:100%;padding:7px 8px;border-radius:10px;border:1.5px solid transparent}.win .about:hover{background:var(--hover)}.win .about.on{background:var(--card);border-color:var(--ink)}.about small,.sub{display:block;font-size:12px;font-weight:600;color:var(--ink2)}.about b{font-weight:700}
.win .hit{display:block;width:100%;padding:6px 9px;border-radius:9px;border:1.5px solid transparent}.win .hit:hover{background:var(--hover)}.win .hit.on{background:var(--card);border-color:var(--ink)}
.gh{font-size:12.5px;font-weight:700;color:var(--ink2);padding:0 0 6px 3px}
.box{background:var(--card);border:1.4px solid var(--line);border-radius:12px 13px 11px 13px}.row+.row{border-top:1.2px solid var(--line)}
.row{position:relative;display:flex;align-items:center;gap:12px;padding:8px 13px;min-height:42px}.row.ind{padding-left:30px}.row .lab{flex:1;min-width:0}.off .lab,.off .ctl{opacity:.45}
.ctl{display:flex;align-items:center;gap:8px;flex:none;position:relative}
.win .play{width:22px;height:22px;border-radius:50%;border:1.6px solid var(--accent);color:var(--accent);display:inline-grid;place-items:center;flex:none}.win .play svg{width:9px;height:9px;fill:currentColor;margin-left:1px}.win .play.on{background:var(--accent);color:var(--card)}
.win .sw{width:38px;height:22px;border-radius:12px;border:1.6px solid var(--ink);background:var(--im);position:relative;flex:none}.sw i{position:absolute;left:2px;top:2px;width:14.8px;height:14.8px;border-radius:50%;background:var(--card);border:1.6px solid var(--ink);transition:transform .18s cubic-bezier(.3,.9,.3,1.2)}.win .sw.on{background:var(--ink)}.sw.on i{transform:translateX(16px)}
.win .btn{height:28px;padding:0 12px;border-radius:8px 9px 8px 9px;border:1.5px solid var(--ink);background:var(--card);white-space:nowrap}.win .btn:hover{background:var(--hover)}
.win .pop{height:28px;padding:0 8px 0 11px;border-radius:8px;border:1.4px solid var(--line);background:var(--paper);display:flex;align-items:center;gap:7px;white-space:nowrap}.win .pop:hover{border-color:var(--ink)}.pop svg{width:9px;height:13px}
.menu{position:absolute;right:0;top:32px;z-index:9;min-width:170px;padding:5px;background:var(--card);border:1.6px solid var(--ink);border-radius:11px;box-shadow:4px 5px 0 rgba(0,0,0,.16)}.menu.up{top:auto;bottom:32px}.win .menu button{display:flex;gap:7px;width:100%;padding:5px 10px 5px 6px;border-radius:7px;white-space:nowrap}.win .menu button:hover{background:var(--hover)}.menu i{width:12px;color:var(--accent);font-style:normal}
.win .shade{position:absolute;inset:0;z-index:5;cursor:default}
.key{min-width:26px;height:24px;padding:0 8px;display:inline-grid;place-items:center;border:1.4px solid var(--ink);border-bottom-width:3px;border-radius:7px;background:var(--card);font-size:12.5px}
.win .pic{width:86px;padding:4px 4px 3px;border:1.6px solid transparent;border-radius:10px;text-align:center;font-size:12px}.pic svg{display:block;width:100%;height:auto;margin-bottom:2px}.win .pic.on{border-color:var(--accent)}
.dtitle{font-size:18px;line-height:1.15}.steps{margin:0;padding:0;list-style:none;display:grid;gap:5px}.steps li{display:flex;gap:8px;font-size:12.5px;line-height:1.32}.steps b{flex:none;width:17px;height:17px;border-radius:50%;border:1.4px solid var(--accent);color:var(--accent);font-size:10.5px;display:grid;place-items:center}
.win .hold{display:inline-flex;align-items:center;gap:6px;height:24px;padding:0 10px;border:1.4px solid var(--line);border-radius:12px;background:var(--card);font-size:12px}.win .hold:hover{border-color:var(--ink)}.win .hold.round{position:absolute;left:0;bottom:0;width:26px;height:26px;padding:0;justify-content:center;border-radius:50%}.hold svg{width:9px;height:9px;fill:currentColor}
.scroll{overflow-y:auto;overflow-x:hidden;scrollbar-width:none}
@media (prefers-reduced-motion:reduce){.sw i{transition:none}}
'''
IC={'general':'M8 5.3a2.7 2.7 0 1 0 0 5.4 2.7 2.7 0 0 0 0-5.4M8 1.4v2M8 12.6v2M1.4 8h2M12.6 8h2M3.3 3.3l1.4 1.4M11.3 11.3l1.4 1.4M3.3 12.7l1.4-1.4M11.3 4.7l1.4-1.4',
'look':'M2 3.5h12v9H2zM6 3.5v9','tabs':'M2 4.5h8v6H2zM6 7.5h8v6H6z','search':'M7 2.5a4.5 4.5 0 1 0 0 9 4.5 4.5 0 0 0 0-9M10.4 10.4l3.4 3.4','keys':'M1.5 4h13v8h-13zM4 6.7h.1M6.7 6.7h.1M9.4 6.7h.1M12 6.7h.1M5 9.5h6',
'privacy':'M3.5 7.5h9v6h-9zM5.5 7.5V5a2.5 2.5 0 0 1 5 0v2.5','pass':'M5.3 6.2a2.8 2.8 0 1 0 0 5.6 2.8 2.8 0 0 0 0-5.6M7.6 7.4L13 2.5M11 4.4l2 2','media':'M2 3.5h12v9H2zM6.8 6v4l3.4-2z','sites':'M8 1.8a6.2 6.2 0 1 0 0 12.4A6.2 6.2 0 0 0 8 1.8M1.8 8h12.4M8 1.8c-4 4-4 8.4 0 12.4M8 1.8c4 4 4 8.4 0 12.4',
'ai':'M7 2.5c.6 3.2 1.6 4.2 4.8 4.8C8.600 7.900 7.600 8.900 7 12.100 6.400 8.900 5.400 7.900 2.200 7.300 5.400 6.700 6.400 5.700 7 2.500M12.500 10.500v3.400M10.800 12.200h3.400','agents':'M2 3.500h12v9H2zM4.500 6.300L6.500 8l-2 1.700M8.500 10h3'}
def ics(base): return ''.join(f'<sc-if value="{{{{ {base}.ic.{k} }}}}" hint-placeholder-val="{{{{ false }}}}"><svg viewBox="0 0 16 16" aria-hidden="true"><path class="st" d="{d}"></path></svg></sc-if>' for k,d in IC.items())
LOGO=lambda s:f'<svg viewBox="0 0 40 40" aria-hidden="true" style="width: {s}px; height: {s}px; flex: none"><rect x="2" y="2" width="36" height="36" rx="10" fill="#FFFDF8" stroke="var(--ink)" stroke-width="1.6"></rect><rect x="9" y="11" width="22" height="19" rx="4" fill="none" stroke="#151515" stroke-width="2.4"></rect><path d="M9 17h22" stroke="#151515" stroke-width="2.4"></path><path d="M15 20.500v6" stroke="#C92A2A" stroke-width="2.600" stroke-linecap="round"></path></svg>'
MAG='<svg viewBox="0 0 16 16" aria-hidden="true"><path class="st" d="M7 2.500a4.500 4.500 0 1 0 0 9 4.500 4.500 0 0 0 0-9M10.400 10.400l3.400 3.400"></path></svg>'
LIGHTS='<div class="lights" aria-hidden="true"><i style="background: #FF5F57"></i><i style="background: #FEBC2E"></i><i style="background: #28C840"></i></div>'
FIND=lambda ph='Search':f'<label class="find">{MAG}<input type="text" aria-label="Search settings" placeholder="{ph}" value="{{{{ q }}}}" onInput="{{{{ type }}}}"><sc-if value="{{{{ searching }}}}" hint-placeholder-val="{{{{ false }}}}"><button onClick="{{{{ clear }}}}" aria-label="Clear search">×</button></sc-if></label>'
PLAY='<svg viewBox="0 0 9 9" aria-hidden="true"><path d="M1 0l8 4.500-8 4.500z"></path></svg>'
CTL='''<div class="ctl">
<sc-if value="{{ r.isSw }}" hint-placeholder-val="{{ true }}"><button class="{{ r.swCls }}" role="switch" aria-checked="{{ r.ariaOn }}" aria-label="{{ r.l }}" disabled="{{ r.off }}" onClick="{{ r.flip }}"><i></i></button></sc-if>
<sc-if value="{{ r.isPick }}" hint-placeholder-val="{{ false }}"><button class="pop" aria-label="{{ r.l }}: {{ r.val }}" aria-expanded="{{ r.menuOpen }}" onClick="{{ r.openMenu }}">{{ r.val }}<svg viewBox="0 0 9 13" aria-hidden="true"><path class="st" d="M1.500 4.500l3-3 3 3M1.500 8.500l3 3 3-3"></path></svg></button>
<sc-if value="{{ r.menuOpen }}" hint-placeholder-val="{{ false }}"><div class="{{ r.menuCls }}"><sc-for list="{{ r.opts }}" as="o" hint-placeholder-count="3"><button onClick="{{ o.set }}"><i><sc-if value="{{ o.on }}" hint-placeholder-val="{{ false }}">✓</sc-if></i>{{ o.l }}</button></sc-for></div></sc-if></sc-if>
<sc-if value="{{ r.isBtn }}" hint-placeholder-val="{{ false }}"><sc-for list="{{ r.btns }}" as="b" hint-placeholder-count="1"><button class="btn">{{ b.l }}</button></sc-for></sc-if>
<sc-if value="{{ r.isKeys }}" hint-placeholder-val="{{ false }}"><sc-for list="{{ r.keyList }}" as="b" hint-placeholder-count="1"><span class="key">{{ b.l }}</span></sc-for></sc-if>
<sc-if value="{{ r.isPics }}" hint-placeholder-val="{{ false }}"><sc-for list="{{ r.pics }}" as="p" hint-placeholder-count="2"><button class="{{ p.cls }}" aria-pressed="{{ p.aria }}" onClick="{{ p.set }}"><svg viewBox="0 0 78 46" aria-hidden="true"><rect x="1" y="1" width="76" height="44" rx="6" fill="var(--sp)" stroke="var(--ink)" stroke-width="1.500"></rect><sc-if value="{{ p.left }}" hint-placeholder-val="{{ true }}"><rect x="25" y="4" width="49" height="38" rx="4" fill="var(--card)" stroke="var(--ink)"></rect><path d="M6 12h13M6 19h10M6 26h12" stroke="var(--ink)" stroke-width="2.200" stroke-linecap="round"></path></sc-if><sc-if value="{{ p.right }}" hint-placeholder-val="{{ false }}"><rect x="4" y="4" width="49" height="38" rx="4" fill="var(--card)" stroke="var(--ink)"></rect><path d="M59 12h13M59 19h10M59 26h12" stroke="var(--ink)" stroke-width="2.200" stroke-linecap="round"></path></sc-if></svg>{{ p.l }}</button></sc-for></sc-if>
</div>'''
def row(notes,hover): return f'''<div class="{{{{ r.rowCls }}}}" onMouseEnter="{{{{ r.{hover} }}}}">
<div class="lab"><span>{{{{ r.l }}}}</span>{'<sc-if value="{{ r.n }}" hint-placeholder-val="{{ false }}"><span class="sub">{{ r.n }}</span></sc-if>' if notes else ''}</div>
<sc-if value="{{{{ r.hasDemo }}}}" hint-placeholder-val="{{{{ false }}}}"><button class="{{{{ r.playCls }}}}" aria-label="{{{{ r.playLabel }}}}" onClick="{{{{ r.show }}}}" onFocus="{{{{ r.show }}}}">{PLAY}</button></sc-if>
{CTL}</div>'''
def groups(notes,hover,lst='groups',gap=18): return f'''<sc-for list="{{{{ {lst} }}}}" as="g" hint-placeholder-count="2"><section style="break-inside: avoid; margin-bottom: {gap}px"><sc-if value="{{{{ g.hasH }}}}" hint-placeholder-val="{{{{ true }}}}"><div class="gh">{{{{ g.h }}}}</div></sc-if><div class="box"><sc-for list="{{{{ g.rows }}}}" as="r" hint-placeholder-count="3">{row(notes,hover)}</sc-for></div></section></sc-for>'''
def side(w): return f'''<nav aria-label="Settings" style="width: {w}px; flex: none; background: var(--side); border-right: 1.500px solid var(--line); display: flex; flex-direction: column; padding: 18px 12px 12px; gap: 12px; min-height: 0">
<div style="padding: 0 4px 2px">{LIGHTS}</div>
{FIND()}
<div class="scroll" style="flex: 1; min-height: 0; margin: 0 -6px; padding: 0 6px 3px">
<sc-if value="{{{{ browsing }}}}" hint-placeholder-val="{{{{ true }}}}">
<button class="{{{{ aboutCls }}}}" onClick="{{{{ about }}}}">{LOGO(36)}<div><b>Aere Browser</b><small>Beta 43, up to date</small></div></button>
<sc-for list="{{{{ nav }}}}" as="n" hint-placeholder-count="3"><div style="display: grid; gap: 1px; margin-top: 11px"><sc-for list="{{{{ n.items }}}}" as="i" hint-placeholder-count="4"><button class="{{{{ i.cls }}}}" aria-current="{{{{ i.cur }}}}" onClick="{{{{ i.go }}}}"><div class="{{{{ i.tile }}}}">{ics('i')}</div><span>{{{{ i.name }}}}</span></button></sc-for></div></sc-for>
</sc-if>
<sc-if value="{{{{ searching }}}}" hint-placeholder-val="{{{{ false }}}}"><div style="display: grid; gap: 1px"><sc-for list="{{{{ hits }}}}" as="h" hint-placeholder-count="4"><button class="{{{{ h.cls }}}}" onClick="{{{{ h.go }}}}">{{{{ h.l }}}}<span class="sub">{{{{ h.sec }}}}</span></button></sc-for><sc-if value="{{{{ noHits }}}}" hint-placeholder-val="{{{{ false }}}}"><div class="sub" style="padding: 8px">No setting matches that.</div></sc-if></div></sc-if>
</div></nav>'''
BAR='''<header style="height: 54px; flex: none; display: flex; align-items: center; gap: 12px; padding: 0 22px"><button onClick="{{ back }}" disabled="{{ backOff }}" aria-label="Back" style="width: 28px; height: 28px; display: grid; place-items: center"><svg viewBox="0 0 16 16" aria-hidden="true" style="width: 16px; height: 16px"><path class="st" d="M10 3L5 8l5 5"></path></svg></button><h1 style="font-size: 22px">{{ title }}</h1></header>'''
HOLD='<button class="hold" onClick="{{ hold }}"><svg viewBox="0 0 9 9" aria-hidden="true"><sc-if value="{{ playing }}" hint-placeholder-val="{{ true }}"><path d="M1 0h2.500v9H1zM5.500 0H8v9H5.500z"></path></sc-if><sc-if value="{{ paused }}" hint-placeholder-val="{{ false }}"><path d="M1 0l8 4.500-8 4.500z"></path></sc-if></svg>{{ holdLabel }}</button>'
ROUND=HOLD.replace('class="hold"','class="hold round" aria-label="{{ holdLabel }}"').replace('</svg>{{ holdLabel }}','</svg>')
STEPS='<ol class="steps"><sc-for list="{{ steps }}" as="s" hint-placeholder-count="2"><li><b>{{ s.n }}</b><span>{{ s.l }}</span></li></sc-for></ol>'
SHADE='<sc-if value="{{ menuAny }}" hint-placeholder-val="{{ false }}"><button class="shade" onClick="{{ closeMenu }}" aria-label="Close menu" tabindex="-1"></button></sc-if>'
A=f'''<div class="{{{{ rootCls }}}}" style="width: 900px; height: 700px">
{side(228)}
<main style="flex: 1; min-width: 0; display: flex; flex-direction: column">
{BAR}
<sc-if value="{{{{ hasStage }}}}" hint-placeholder-val="{{{{ true }}}}"><section aria-label="How it works" style="flex: none; height: 212px; margin: 0 22px 16px; padding: 9px; display: flex; gap: 14px; overflow: hidden; background: var(--stage); border: 1.400px solid var(--line); border-radius: 14px">
<div style="width: 318px; flex: none; position: relative"><dc-import name="Demo" demo="{{{{ demo }}}}" still="{{{{ still }}}}" held="{{{{ held }}}}" hint-size="318px,189px"></dc-import>{ROUND}</div>
<div style="flex: 1; min-width: 0; padding: 5px 6px 0 0; display: flex; flex-direction: column; gap: 7px"><h2 class="dtitle">{{{{ dTitle }}}}</h2><div style="font-size: 12.500px">{{{{ dCap }}}}</div>{STEPS}</div>
</section></sc-if>
<div class="scroll" style="flex: 1; min-height: 0; padding: 0 22px 8px; position: relative">{groups(True,'showD')}{SHADE}</div>
</main></div>'''
B=f'''<div class="{{{{ rootCls }}}}" style="width: 1080px; height: 700px">
{side(222)}
<main style="flex: 1; min-width: 0; display: flex; flex-direction: column">
{BAR}
<div class="scroll tight" style="flex: 1; min-height: 0; padding: 0 20px 8px; position: relative">{groups(False,'show',gap=13)}{SHADE}</div>
</main>
<aside aria-label="About this setting" style="width: 336px; flex: none; background: var(--stage); border-left: 1.500px solid var(--line); padding: 18px 16px 16px; display: flex; flex-direction: column; gap: 12px">
<sc-if value="{{{{ hasStage }}}}" hint-placeholder-val="{{{{ true }}}}"><div style="border: 1.400px solid var(--line); border-radius: 11px; background: var(--paper)"><dc-import name="Demo" demo="{{{{ demo }}}}" still="{{{{ still }}}}" held="{{{{ held }}}}" hint-size="302px,179px"></dc-import></div></sc-if>
<h2 class="dtitle" style="font-size: 20px">{{{{ dTitle }}}}</h2>
<div style="font-size: 13.500px; line-height: 1.450">{{{{ dCap }}}}</div>
<sc-if value="{{{{ hasNote }}}}" hint-placeholder-val="{{{{ false }}}}"><div class="sub">{{{{ dNote }}}}</div></sc-if>
<sc-if value="{{{{ hasStage }}}}" hint-placeholder-val="{{{{ true }}}}"><div style="border-top: 1.200px solid var(--line); padding-top: 12px">{STEPS}</div><div style="margin-top: auto">{HOLD}</div></sc-if>
</aside></div>'''
CARDS=f'''<div style="display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 14px; margin-bottom: 20px"><sc-for list="{{{{ cards }}}}" as="r" hint-placeholder-count="3"><article class="{{{{ r.cardCls }}}}" onMouseEnter="{{{{ r.hov }}}}" onMouseLeave="{{{{ r.unhov }}}}" onFocus="{{{{ r.hov }}}}" onBlur="{{{{ r.unhov }}}}"><div style="position: relative"><dc-import name="Demo" demo="{{{{ r.d }}}}" still="{{{{ r.still }}}}" hint-size="100%,178px"></dc-import><sc-if value="{{{{ r.cold }}}}" hint-placeholder-val="{{{{ true }}}}"><button class="play badge" aria-label="{{{{ r.playLabel }}}}" onClick="{{{{ r.hov }}}}">{PLAY}</button></sc-if></div>
<div style="display: flex; align-items: center; gap: 10px; padding: 10px 13px 0; min-height: 44px"><div class="lab" style="flex: 1; min-width: 0; font-weight: 700; line-height: 1.250">{{{{ r.l }}}}</div>{CTL}</div><div class="sub lab" style="padding: 5px 13px 13px">{{{{ r.cap }}}}</div></article></sc-for></div>'''
C=f'''<div class="{{{{ rootCls }}}}" style="width: 1000px; height: 700px; flex-direction: column">
<header style="height: 58px; flex: none; display: flex; align-items: center; gap: 14px; padding: 0 20px; background: var(--side); border-bottom: 1.500px solid var(--line)">{LIGHTS}
<sc-if value="{{{{ notHome }}}}" hint-placeholder-val="{{{{ false }}}}"><button class="btn" onClick="{{{{ home }}}}" style="margin-left: 8px">‹ All Settings</button></sc-if>
<h1 style="font-size: 22px; flex: 1; margin-left: 6px">{{{{ title }}}}</h1><div style="width: 230px">{FIND('Search settings')}</div></header>
<div class="scroll" style="flex: 1; min-height: 0; padding: 20px 22px 14px; position: relative">
<sc-if value="{{{{ isHome }}}}" hint-placeholder-val="{{{{ true }}}}">
<div class="box" style="display: flex; align-items: center; gap: 14px; padding: 12px 16px; margin-bottom: 18px">{LOGO(46)}<div style="flex: 1"><div style="font-size: 15px; font-weight: 700">Aere Browser</div><div class="sub">Beta 43, up to date. Not your default browser yet.</div></div><button class="btn" onClick="{{{{ about }}}}">About &amp; Updates</button><button class="btn" onClick="{{{{ general }}}}">Make Default…</button></div>
<sc-for list="{{{{ nav }}}}" as="n" hint-placeholder-count="3"><section style="margin-bottom: 16px"><div class="gh">{{{{ n.name }}}}</div><div style="display: flex; flex-wrap: wrap; gap: 12px"><sc-for list="{{{{ n.items }}}}" as="i" hint-placeholder-count="4"><button class="big" onClick="{{{{ i.go }}}}"><div class="{{{{ i.tile }}}}">{ics('i')}</div><div style="font-size: 14px; font-weight: 700; line-height: 1.200">{{{{ i.name }}}}</div><div class="sub">{{{{ i.sum }}}}</div></button></sc-for></div></section></sc-for>
</sc-if>
<sc-if value="{{{{ isPage }}}}" hint-placeholder-val="{{{{ false }}}}">
{groups(True,'showD','topGroups',16)}
<sc-if value="{{{{ hasCards }}}}" hint-placeholder-val="{{{{ true }}}}">{CARDS}</sc-if>
<div style="columns: 2; column-gap: 16px">{groups(True,'showD','lists',16)}</div>
</sc-if>
<sc-if value="{{{{ isResults }}}}" hint-placeholder-val="{{{{ false }}}}"><div style="display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 8px"><sc-for list="{{{{ hits }}}}" as="h" hint-placeholder-count="4"><button class="hit box" onClick="{{{{ h.go }}}}">{{{{ h.l }}}}<span class="sub">{{{{ h.sec }}}}</span></button></sc-for></div><sc-if value="{{{{ noHits }}}}" hint-placeholder-val="{{{{ false }}}}"><div class="sub">No setting matches that.</div></sc-if></sc-if>
{SHADE}</div></div>'''
CSSA=BASE+'.row.sel{background:var(--hover)}.row:first-child{border-radius:11px 11px 0 0}.row:last-child{border-radius:0 0 11px 11px}'
CSSB=BASE+'.tight .row{min-height:35px;padding-top:3px;padding-bottom:3px}.tight .pop,.tight .btn{height:25px}.tight .gh{padding-bottom:4px}.row.sel{background:var(--hover);box-shadow:inset 0 0 0 1.5px var(--ink)}.row:first-child{border-radius:11px 11px 0 0}.row:last-child{border-radius:0 0 11px 11px}'
CSSC=BASE+'''.win .big{flex:1 1 0;min-width:0;height:128px;padding:14px;background:var(--card);border:1.4px solid var(--line);border-radius:13px 12px 14px 12px;display:flex;flex-direction:column;gap:3px}.win .big:hover{border-color:var(--ink);background:var(--hover)}.big .tile{width:32px;height:32px;border-radius:9px;margin-bottom:6px}.big .tile svg{width:21px;height:21px}
.card{background:var(--card);border:1.4px solid var(--line);border-radius:13px;overflow:visible}.card:hover{border-color:var(--ink)}.win .badge{position:absolute;right:9px;bottom:9px;width:26px;height:26px;background:var(--card)}'''
meta={k:{x:d[x] for x in('title','cap','steps')} for k,d in D.items()}
def script(mode,home): return f"const MODE='{mode}',HOME='{home}';\nconst DEMOS={json.dumps(meta,ensure_ascii=False)};\n{data}const firstDemoSafe=id=>id==='home'?null:firstDemo(id);\n{logic}"
def props(w,h): return {"dark":{"editor":"boolean","default":False},"start":{"editor":None},"pick":{"editor":None},"$preview":{"width":w,"height":h}}
page('Main.dc.html','Layout A: picture on top',A,CSSA,props(900,700),script('A','tabs'))
page('SideGuide.dc.html','Layout B: side guide',B,CSSB,props(1080,700),script('B','privacy'))
page('FrontPage.dc.html','Layout C: front page',C,CSSC,props(1000,700),script('C','home'))
def var(name,title,comp,w,h,start,pick='',dark=False):
    page(name,title,f'<div style="width: {w}px; height: {h}px"><dc-import name="{comp}" start="{start}"{f""" pick="{pick}" """ if pick else ""} dark="{{{{ {str(dark).lower()} }}}}" hint-size="{w}px,{h}px"></dc-import></div>','',{"$preview":{"width":w,"height":h}},'class Component extends DCLogic { renderVals() { return {}; } }')
var('A-ai.dc.html','A, On-Device AI','Main',900,700,'ai','group')
var('A-dark.dc.html','A, Privacy in dark','Main',900,700,'privacy','cookies',True)
var('B-ai.dc.html','B, On-Device AI','SideGuide',1080,700,'ai','cue')
var('B-dark.dc.html','B, Agents in dark','SideGuide',1080,700,'agents','browse',True)
var('C-ai.dc.html','C, On-Device AI','FrontPage',1000,700,'ai')
var('C-dark.dc.html','C, Tabs in dark','FrontPage',1000,700,'tabs','',True)
# ---- gallery
SECS=[('Tabs, sidebar and motion',['side','sleep','archive','flight','motion','smooth']),('Search',['keyword','suggest','spot','find','meaning']),('Privacy, media and sites',['ads','cookies','links','lock','pip','handoff','dev']),('On-device AI',['group','titles','summary','ask','preview','downloads','space','cue']),('AI agents',['agent','monitor'])]
assert sorted(sum((x[1] for x in SECS),[]))==sorted(D), set(D)-set(sum((x[1] for x in SECS),[]))
G='<div class="{{ cls }}">\n<header style="display: flex; align-items: center; gap: 16px; margin-bottom: 26px"><h1 class="serif" style="font-size: 34px; margin: 0; flex: 1">Mini tutorials</h1><button class="gb" onClick="{{ hold }}">{{ holdLabel }}</button><button class="gb" onClick="{{ flip }}">{{ darkLabel }}</button></header>\n'
for h,ids in SECS:
    G+=f'<h2 class="serif" style="font-size: 20px; margin: 0 0 12px">{h}</h2>\n<div style="display: grid; grid-template-columns: repeat(auto-fit, minmax(min(280px, 100%), 290px)); gap: 20px 18px; margin-bottom: 34px">\n'
    for i in ids:
        d=D[i]; G+=f'<figure style="margin: 0"><div class="fr"><dc-import name="Demo" demo="{i}" held="{{{{ held }}}}" hint-size="100%,172px"></dc-import></div><figcaption style="padding: 9px 3px 0"><div style="font-size: 14.500px; font-weight: 700">{d["title"]}</div><div style="font-size: 13px; line-height: 1.400; color: var(--ink2); margin-top: 2px">{d["cap"]}</div></figcaption></figure>\n'
    G+='</div>\n'
G+='</div>'
page('Tutorials.dc.html','Mini tutorials',G,VARS+'''.gal{box-sizing:border-box;min-height:100vh;padding:34px 40px 10px;background:var(--paper);color:var(--ink);font:600 13px/1.4 ui-rounded,"SF Pro Rounded",Nunito,system-ui,sans-serif}.serif{font-family:ui-serif,"New York",Newsreader,Georgia,serif;font-style:italic;font-weight:700}
.fr{border:1.4px solid var(--line);border-radius:11px;overflow:hidden}.gb{font:inherit;color:inherit;height:44px;padding:0 18px;border:1.5px solid var(--ink);border-radius:11px;background:var(--card);cursor:pointer}.gb:focus-visible{outline:2.5px solid var(--accent);outline-offset:2px}''',{"$preview":{"width":1300,"height":2760}},
'''class Component extends DCLogic {
 state = {};
 renderVals() {
  const s = this.state;
  return { cls: 'gal' + (s.dark ? ' dk' : ''), held: !!s.held, holdLabel: s.held ? 'Play all' : 'Pause all', darkLabel: s.dark ? 'Light' : 'Dark',
   hold: () => this.setState({ held: !s.held }), flip: () => this.setState({ dark: !s.dark }) };
 }
}''')
# ---- index
X={'A':0,'B':1000,'C':2180}
bd={}
def b(f,x,y,w,h,t,page='layouts',**k): bd[f]=dict(x=x,y=y,w=w,h=h,title=t,page=page,is_interactive=True,**k)
b('Main.dc.html',X['A'],0,900,700,'A, Tabs & Spaces',radius=14); b('SideGuide.dc.html',X['B'],0,1080,700,'B, Privacy & Security',radius=14); b('FrontPage.dc.html',X['C'],0,1000,700,'C, front page',radius=14)
b('A-ai.dc.html',X['A'],820,900,700,'A, On-Device AI',radius=14); b('B-ai.dc.html',X['B'],820,1080,700,'B, On-Device AI',radius=14); b('C-ai.dc.html',X['C'],820,1000,700,'C, On-Device AI',radius=14)
b('A-dark.dc.html',X['A'],1640,900,700,'A, Privacy, dark',radius=14); b('B-dark.dc.html',X['B'],1640,1080,700,'B, AI Agents, dark',radius=14); b('C-dark.dc.html',X['C'],1640,1000,700,'C, Tabs & Spaces, dark',radius=14)
b('Tutorials.dc.html',0,0,1300,2760,'All mini tutorials','tutorials',expand='fill'); b('Demo.dc.html',1380,0,480,285,'One tutorial',page='tutorials')
notes={k:dict(x=X[k],y=-240,text=t,kind='title1',maxW=w,page='layouts') for k,t,w in (('A','A. Picture on top',900),('B','B. Side guide',1080),('C','C. Front page',1000))}
json.dump(dict(v=3,createdOnFiles=dict(v=1,at=datetime.datetime.utcnow().strftime('%Y-%m-%dT%H:%M:%SZ')),title='Aere settings redesign: layouts and mini tutorials',launch=dict(view='canvas',page='layouts'),pages=[dict(id='layouts',name='Layouts'),dict(id='tutorials',name='Mini tutorials')],boards=bd,order=list(bd),notes=notes,designSystems=[]),open(OUT+'canvas.json','w'),indent=1)
