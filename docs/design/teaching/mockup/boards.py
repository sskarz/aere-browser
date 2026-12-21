F="{{ %s }}"
def imp(scene,dark=False,still=False): return f'<dc-import name="Main" scene="{scene}" dark="{{{{ {str(dark).lower()} }}}}" still="{{{{ {str(still).lower()} }}}}" hint-size="960px,620px"></dc-import>'
DOC=VARS+f'''
.doc{{box-sizing:border-box;background:var(--paper);color:var(--ink);font:600 16px/1.45 {SANS};-webkit-font-smoothing:antialiased}}.doc *{{box-sizing:border-box}}.doc h1,.doc h2,.doc h3,.doc p{{margin:0}}.doc h1,.doc h2,.doc h3{{font-family:{SERIF};font-style:italic;font-weight:700}}
.cap{{min-height:120px;align-content:start;display:grid;grid-template-columns:1fr 1fr;gap:34px;padding:14px 26px 24px;border-top:1.75px solid var(--ink);background:var(--card)}}.cap b{{display:block;font:italic 700 17px {SERIF};margin-bottom:2px}}.cap p{{font-size:15.5px;line-height:1.42;text-wrap:pretty}}
'''
BD={}
def board(f,title,x,y,w,h,page_,**k): BD[f]=dict(x=x,y=y,w=w,h=h,title=title,page=page_,**k)
def scene(f,title,sc,when,stop,x,y,pg,dark=False,labels=('Shows when','Gone for good once'),still=False):
    body=f'''<div class="{'doc dk' if dark else 'doc'}" style="width: 960px">
{imp(sc,dark,still)}
<div class="cap"><div><b>{labels[0]}</b><p>{when}</p></div><div><b>{labels[1]}</b><p>{stop}</p></div></div>
</div>'''
    page(f,title,body,DOC,{"$preview":{"width":960,"height":740}}); board(f,title,x,y,960,740,pg,is_interactive=True)
X=[0,1040,2080]
# first run
board('Main.dc.html','Try it yourself (press Play)',0,0,960,620,'first',is_interactive=True)
scene('A-watch.dc.html','Watch it run','watch','Someone presses Show Me at the end of setup, or picks Five Quick Moves in Help.','Each move waits for the real thing: the key, the drag or the click. Nothing moves on by itself.',1040,0,'first',labels=('Starts when','How it moves on'))
scene('B-sheet.dc.html','Learn Aere (press Play)','sheet','A tab of its own, any time. Point at a picture and it plays. Click one for the steps, and Cue will show you in your own tabs.','A stamp lands the first time you really use a move, wherever you do it. The five from the walk are there already, and so are the ones that work by themselves.',0,980,'first',labels=('How it works','What fills it in'))
scene('B-again.dc.html','Finding it again','again','Help, then Learn Aere. Or type “learn” in the Command Bar. “How do I…” questions open the right page of it too.','Never by itself. It opens when you pick it, and the walk’s last card is the only place that offers it.',1040,980,'first',labels=('Where to find it','When it opens'))
# right moment
M=[('T-split.dc.html','Side by side','split','You go back and forth between the same two tabs, twice each in a minute.','you’ve used Side by Side, from a drag, a key or a menu.'),
('T-group.dc.html','Sort the pile','group','Today holds 10 or more loose tabs and you’ve scrolled or hunted through them.','you’ve sorted once. Only offered on Macs that can run it.'),
('T-capture.dc.html','Take a picture','capture','You take a Mac screenshot (⇧⌘4) while Aere is in front.','you’ve taken one with ⇧⌘2.'),
('T-fold.dc.html','A quick look','fold','You open a link and come straight back, twice on the same page.','you’ve ⇧-clicked a link.'),
('T-pin.dc.html','Keep it close','pin','You’ve opened the same site on four different days and it isn’t pinned.','you’ve pinned a tab.'),
('T-reopen.dc.html','Bring it back','reopen','You close a tab, then look for the same page again within a minute.','you’ve pressed ⇧⌘T.'),
('T-reader.dc.html','Easier to read','reader','You zoom in three steps on a page that Reader can open.','you’ve opened Reader.'),]
for i,(f,t,sc,w,s) in enumerate(M): scene(f,t,sc,w,s[0].upper()+s[1:],X[i%3],(i//3)*860,'moments')
scene('T-dark.dc.html','Sort the pile, dark','group','Same moment, dark Space.','Cue, the card and the red line take their dark inks from the app.',X[1],2*860,'moments',dark=True,labels=('Shows when','What changes'))
scene('T-still.dc.html','Side by side, Reduce Motion','split','Same moment, with Reduce Motion on in macOS.','Card, line and Cue fade in already drawn. Nothing slides, hops or blinks.',X[2],2*860,'moments',labels=('Shows when','What changes'),still=True)
scene('K-tag.dc.html','Key tags','keytag','You’ve done the same thing with the pointer three times and it has a key. It rises beside what you clicked, for two seconds.','You’ve used the key twice, or seen the tag three times.',X[0],0,'hints')
scene('K-tip.dc.html','Hover tips that grow','tooltip','You rest on a button for half a second: what it does, and its key. Keep resting and it grows a moving picture.','Never. These are always there, because you asked by pointing.',X[1],0,'hints',labels=('Shows when','Stops'))
scene('K-ask.dc.html','Ask how','howdo','You type a question like “how do I…” in the Command Bar. The answer shows you, then does it.','Never. Matched against Aere’s own list of moves, on this Mac.',X[2],0,'hints',labels=('Shows when','Stops'))
# ---- motion
ROW=lambda l,a,b,n,c='var(--ink)':f'<div class="tr"><span>{l}</span><div class="tk"><i style="left: {a/12:.1f}%; width: {(b-a)/12:.1f}%; background: {c}"></i></div><small>{n}</small></div>'
FACE=lambda inner,l,d,rot=0:f'<figure><svg viewBox="-38 -34 76 62" width="130" height="106" role="img" aria-label="Cue, {l}"><g transform="rotate({rot})"><rect x="-30" y="-21" width="60" height="42" rx="5" class="cs"></rect><path d="M-28 -12h56" class="cr"></path>{inner}</g></svg><b>{l}</b><p>{d}</p></figure>'
eyes=lambda dx,dy:f'<ellipse cx="-9" cy="-4" rx="4.200" ry="5.200" class="ce"></ellipse><ellipse cx="9" cy="-4" rx="4.200" ry="5.200" class="ce"></ellipse><circle cx="{-9+dx}" cy="{-4+dy}" r="2.200" class="cp"></circle><circle cx="{9+dx}" cy="{-4+dy}" r="2.200" class="cp"></circle>'
MOT=f'''<div class="doc" style="width: 1500px; padding: 44px 48px 48px">
<h1 style="font-size: 44px; line-height: 1.05; max-width: 900px">One red line does the pointing</h1>
<p style="max-width: 800px; margin-top: 12px; font-size: 18px">It circles the thing you need, runs over to the card and becomes the card’s own red rule. The card hangs from it, and Cue peeks over the top, looking at what the line circled.</p>
<div style="display: grid; grid-template-columns: 960px minmax(0, 1fr); gap: 0; margin-top: 30px">
<div style="border: 1.750px solid var(--ink); border-radius: 14px; overflow: hidden">{imp('line')}</div>
<div style="padding-left: 34px; display: grid; align-content: start; gap: 22px">
<div><h2 style="font-size: 24px; margin-bottom: 10px">Arriving, 1 second</h2>
{ROW('Red line draws',0,620,'0.62 s','var(--accent)')}{ROW('Card drops',300,800,'0.5 s')}{ROW('Cue pops up',520,1020,'0.5 s')}
<p style="font-size: 15px; color: var(--ink2); margin-top: 8px">Buttons work from the first frame of the card. Nothing waits for the motion.</p></div>
<div><h2 style="font-size: 24px; margin-bottom: 10px">Leaving, 0.2 seconds</h2>
{ROW('Cue ducks',0,150,'0.15 s')}{ROW('Line runs back',0,200,'0.2 s','var(--accent)')}{ROW('Card falls away',0,200,'0.2 s')}</div>
<div><h2 style="font-size: 24px; margin-bottom: 10px">When you’ve done it</h2>
{ROW('Cue hops',500,1100,'0.6 s')}{ROW('Stamp lands',620,920,'0.3 s','var(--accent)')}
<p style="font-size: 15px; color: var(--ink2); margin-top: 8px">Then the card stays for three seconds with the one thing worth remembering.</p></div>
</div></div>
<h2 style="font-size: 28px; margin: 38px 0 14px">Cue’s faces</h2>
<div class="faces">{FACE(eyes(1.8,1.6),'Looking','Eyes follow the thing being pointed at.',-2)}{FACE('<path d="M-13.200 -4h8.400M4.800 -4h8.400" class="ch"></path>','Blinking','Every four seconds or so.',-2)}{FACE('<path d="M-13.200 -2q4.200-6.500 8.400 0M4.800 -2q4.200-6.500 8.400 0" class="ch"></path>','Pleased','When you’ve done the move.',-5)}{FACE('<path d="M-13.200 -5q4.200 4.500 8.400 0M4.800 -5q4.200 4.500 8.400 0" class="ch"></path>','Asleep','Tips are off. Seen only in Settings.',-4)}{FACE(eyes(1.6,-1.8)+'<path d="M-20 8q5-4 10 0t10 0 10 0 10 0M-20 15q5-4 10 0t10 0 10 0" class="cw"></path>','Listening','The voice helper you already have. Same Cue.',-2)}</div>
</div>'''
page('Motion.dc.html','How a card moves',MOT,DOC+'''
.tr{display:grid;grid-template-columns:120px minmax(0,1fr) 52px;gap:12px;align-items:center;height:30px;font-size:15px}.tr small{font-size:14px;color:var(--ink2);text-align:right}.tk{position:relative;height:12px;border-radius:7px;background:var(--im)}.tk i{position:absolute;top:0;bottom:0;border-radius:7px}
.faces{display:grid;grid-template-columns:repeat(5,minmax(0,1fr));gap:18px}.faces figure{margin:0;padding:14px 18px 18px;border:1.75px solid var(--ink);border-radius:13px 12px 14px 12px;background:var(--card)}.faces b{display:block;font:italic 700 19px '''+SERIF+''';margin-top:4px}.faces p{font-size:15px;color:var(--ink2)}.faces svg{display:block;margin:0 auto}
.cs{fill:var(--card);stroke:var(--ink);stroke-width:2.1}.cr{fill:none;stroke:var(--accent);stroke-width:1.5;opacity:.85}.ce{fill:var(--ink)}.cp{fill:var(--card)}.ch{fill:none;stroke:var(--ink);stroke-width:2.4;stroke-linecap:round}.cw{fill:none;stroke:var(--ink2);stroke-width:1.7;stroke-linecap:round}
''',{"$preview":{"width":1500,"height":1160}}); board('Motion.dc.html','How a card moves',0,0,1500,1160,'rules',is_interactive=True)
# ---- rules
def tb(head,rows,ws):
    h='<table class="t"><thead><tr>'+''.join(f'<th scope="col" style="width: {w}%">{c}</th>' for c,w in zip(head,ws))+'</tr></thead><tbody>'
    return h+''.join('<tr>'+f'<th scope="row">{r[0]}</th>'+''.join(f'<td>{c}</td>' for c in r[1:])+'</tr>' for r in rows)+'</tbody></table>'
RUL=f'''<div class="doc" style="width: 1500px; padding: 44px 48px 52px">
<h1 style="font-size: 44px; line-height: 1.05">When Cue speaks, and when it doesn’t</h1>
<div style="display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 34px; margin-top: 28px">
<section><h2>It waits for a pause</h2><ul><li>One card at a time, never on top of another notice.</li><li>Only after a second with no typing, clicking or scrolling.</li><li>The keyboard stays with your page. Esc closes the card.</li><li>It leaves after 12 seconds, or as soon as you carry on. That doesn’t count as a no.</li></ul></section>
<section><h2>It stays quiet when</h2><ul><li>You’re in a private window or full screen.</li><li>A video is playing, or the camera or microphone is on.</li><li>An agent is waiting for your answer.</li><li>You finished the five moves less than an hour ago.</li></ul></section>
<section><h2>It takes no for an answer</h2><ul><li>First week: up to two cards a day. After that, one a day.</li><li>Not Now: that card waits two weeks. A second Not Now ends it for good.</li><li>Do the thing yourself, any way at all, and its card never shows.</li><li>Three Not Nows in a row and Cue goes quiet for a month.</li></ul></section>
</div>
<h2 style="font-size: 28px; margin: 40px 0 14px">Five ways to learn, from loud to quiet</h2>
{tb(['What','When','How long','How often'],[
['Five moves','Offered once, on the last page of setup','About a minute','Once, then any time from Learn Aere'],
['Cue cards','Something you’re doing has an easier way','Up to 12 seconds','One a day, twice per card at most'],
['Key tags','The third time you click something that has a key','2 seconds','Three times per key at most'],
['Learn Aere','You pick it in Help, the Command Bar, or on the walk’s last card','As long as you like','Always there'],
['Hover tips and “how do I…”','You point at a button, or ask in the Command Bar','As long as you like','Always']],[22,38,18,22])}
<div style="display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 34px; margin-top: 40px">
<section><h2>Turning it down</h2><p>Settings, General, Tips from Cue: On, Key tags only, or Off. Right-clicking Cue offers the same three. Show All Tips Again starts over.</p></section>
<section><h2>What it remembers</h2><p>Counts and dates, such as “sorted once” or “Not Now, 21 December”. No addresses, titles or page text are kept for this, and none of it leaves the Mac.</p></section>
<section><h2>People already using Aere</h2><p>Nobody gets the five moves by surprise. An existing split, pin or folder counts as knowing how, so its card never shows.</p></section>
</div>
</div>'''
page('Rules.dc.html','When Cue speaks',RUL,DOC+'''
.doc section h2{font-size:25px;margin-bottom:8px}.doc ul{margin:0;padding:0;list-style:none;display:grid;gap:9px}.doc li{padding-left:20px;position:relative;text-wrap:pretty}.doc li::before{content:"";position:absolute;left:0;top:10px;width:11px;height:3px;border-radius:2px;background:var(--accent);transform:rotate(-8deg)}.doc section p{text-wrap:pretty}
.t{width:100%;border-collapse:separate;border-spacing:0;overflow:clip;border:1.75px solid var(--ink);border-radius:13px;background:var(--card);text-align:left}.t th,.t td{padding:13px 18px;border-bottom:1.3px solid var(--ln);font-weight:600;vertical-align:top}.t thead th{background:var(--im);font-size:14.5px}.t tbody th{font:italic 700 19px '''+SERIF+'''}.t tbody tr:last-child th,.t tbody tr:last-child td{border-bottom:0}
''',{"$preview":{"width":1500,"height":928}}); board('Rules.dc.html','When Cue speaks',0,1300,1500,928,'rules')
board('Mini.dc.html','One small picture',1580,0,480,285,'rules',is_interactive=True)
N=lambda pg,x,y,t,w:dict(x=x,y=y,text=t,kind='title1',maxW=w,page=pg)
notes={'n1':N('first',0,-230,'First, five moves by doing',2000),'n2':N('first',0,730,'B. A page of moves',960),'n3':N('first',1040,730,'',960),
'm1':N('moments',0,-230,'Cue cards: a tip at the right moment',3040),'k1':N('hints',0,-230,'Smaller hints, always around',3040)}
notes['n2']=N('first',0,745,'Then, every move in one place',2000); del notes['n3']
json.dump(dict(v=3,createdOnFiles=dict(v=1,at=datetime.datetime.utcnow().strftime('%Y-%m-%dT%H:%M:%SZ')),title='Teaching Aere: tutorial and tips',launch=dict(view='canvas',page='first'),
 pages=[dict(id='first',name='First run'),dict(id='moments',name='Right-moment tips'),dict(id='hints',name='Small hints'),dict(id='rules',name='Motion and rules')],boards=BD,order=list(BD),notes=notes,designSystems=[]),open(OUT+'canvas.json','w'),indent=1,ensure_ascii=False)
