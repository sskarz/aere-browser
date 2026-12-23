# Mini tutorials: one 320x190 SVG each, CSS keyframes. Base styles are the still picture; keyframes start in `from`.
KF=[]
_n=[0]
E='cubic-bezier(.3,.8,.3,1)'
def an(frames,dur=6,ease=E):
    _n[0]+=1; name=f'k{_n[0]}'
    KF.append('@keyframes %s{%s}'%(name,''.join('%s{%s}'%(','.join(f'{q}%' for q in (p if isinstance(p,tuple) else (p,))),c) for p,c in frames.items())))
    return f'animation:{name} {dur}s {ease} infinite both'
def g(inner,style='',extra=''): return f'<g style="{style}" {extra}>{inner}</g>'
def r(x,y,w,h,c,rx=3,s=''): return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" class="{c}" style="{s}"></rect>'
def c(x,y,rad,k,s=''): return f'<circle cx="{x}" cy="{y}" r="{rad}" class="{k}" style="{s}"></circle>'
def p(d,k='ik',s=''): return f'<path d="{d}" class="{k}" style="{s}"></path>'
def t(x,y,txt,k='tx',s='',a='start'): return f'<text x="{x}" y="{y}" class="{k}" text-anchor="{a}" style="{s}">{txt}</text>'
def ln(x,y,w,h=4,k='fa',s=''): return r(x,y,w,h,k,h/2,s)
def show(a,b=None,dur=6):
    """opacity 0 -> 1 at a%, back to 0 at b%"""
    f={(0,a):'opacity:0',a+4:'opacity:1'}
    if b: f[b]='opacity:1'; f[(b+4,100)]='opacity:0'
    else: f[100]='opacity:1'
    return an(f,dur)
def cursor(frames,dur=6,s=''):
    f={k:f'transform:translate({v[0]}px,{v[1]}px)'+(f' scale({v[2]})' if len(v)>2 else '') for k,v in frames.items()}
    last=list(frames.values())[-1]
    return g(p('M0 0V13L3.3 10.1 5.5 15 8 13.9 5.8 9.2H10.2Z','cur'),f'transform:translate({last[0]}px,{last[1]}px);transform-box:view-box;transform-origin:0 0;{an(f,dur,"cubic-bezier(.45,.05,.25,1)")}')
def key(x,y,lab,w=24,at=None,dur=6):
    st=''
    if at: st=an({(0,at):'transform:translateY(0)',at+3:'transform:translateY(3px)',(at+10,100):'transform:translateY(0)'},dur)
    return r(x+0,y+3,w,22,'chk',6)+g(r(x,y,w,22,'cd',6)+t(x+w/2,y+15,lab,'tx',a='middle'),st)
def typed(x,y,txt,a,b,dur=6,k='tx',out=None):
    f={(0,a):'clip-path:inset(-4px 100%% -4px 0);animation-timing-function:steps(%d)'%len(txt),b:'clip-path:inset(-4px -4px -4px 0)'}
    f[100]='clip-path:inset(-4px -4px -4px 0)'
    return t(x,y,txt,k,an(f,dur))
def win(x=24,y=14,w=268,h=156,sb=64,col='sp',page='cd',inner='',over=''):
    s=r(x+4,y+5,w,h,'chk',10)+r(x,y,w,h,col+' ow',10)+over
    s+=''.join(c(x+9+i*7,y+10,2.2,'cdot') for i in range(3))
    s+=r(x+sb,y+4,w-sb-4,h-8,'pg',7)
    return s+inner
def tab(x,y,w=52,sel=False,icon='c',s='',lab=None,lw=None):
    b=r(x,y,w,15,'sel' if sel else 'none',5)
    b+= c(x+8,y+7.5,3,'ikf') if icon=='c' else r(x+5,y+4.5,6,6,'ikf',1.5)
    b+= t(x+15,y+11.3,lab,'tab') if lab else ln(x+15,y+5.7,lw or w-24,3.6,'tl')
    return g(b,s)
def check(x,y): return c(x,y,8,'stamp')+p(f'M{x-3.6} {y+.2}l2.7 2.9 4.8-5.6','acs')
def nib(x,y,s=''): return g(p(f'M{x} {y}l4.2 11.5 3.2-1.4 5.3 5.3 2.7-2.7-5.3-5.3 1.4-3.2Z','nib'),s)
D={}
def demo(id,title,cap,steps,svg,dur=6): D[id]=dict(title=title,cap=cap,steps=steps,svg=svg,dur=dur)
def scene(s,dur=6): return g(s,an({0:'opacity:0',(4,96):'opacity:1',100:'opacity:0'},dur,'linear'))
def lines(x,y,ws,gap=11,h=4,k='fa'): return ''.join(ln(x,y+i*gap,w,h,k) for i,w in enumerate(ws))

# ---- sidebar side
sbc=''.join(tab(30,38+i*18,54,i==0,lw=[30,24,28,20][i]) for i in range(4))+''.join(c(33+i*7,24,2.2,'cdot') for i in range(3))+c(36,158,4,'ikf')+c(50,158,4,'bl ow2')+c(64,158,4,'ms ow2')
demo('side','Sidebar on the left or right','Your tabs move to the side you pick. The page takes the rest.',
 ['Pick Left or Right.','Drag the sidebar’s inner edge to make it wider.','Reset puts the width back.'],
 r(28,19,268,156,'chk',10)+r(24,14,268,156,'sp ow',10)
 +g(sbc,'transform:translateX(202px);'+an({(0,18):'transform:translateX(0)',(34,68):'transform:translateX(202px)',(84,100):'transform:translateX(0)'}))
 +g(r(90,18,198,148,'pg',7)+lines(106,36,[90],h=8)+lines(106,56,[160,150,164,120])+r(106,104,164,46,'im',5),'transform:translateX(-62px);'+an({(0,18):'transform:translateX(0)',(34,68):'transform:translateX(-62px)',(84,100):'transform:translateX(0)'})))

# ---- tab sleep (dog-ear)
def slp(y,icon,wake=False):
    f={(0,28):'opacity:1',(36,72 if wake else 100):'opacity:.42'}
    ear={(0,28):'opacity:0;transform:scale(0)',(36,72 if wake else 100):'opacity:1;transform:scale(1)'}
    if wake: f[(77,100)]='opacity:1'; ear[(77,100)]='opacity:0;transform:scale(0)'
    return tab(30,y,54,False,icon,'opacity:.42;'+an(f))+g(p(f'M84 {y+1}v8l-8-8z','ac'),'transform-origin:100% 0;'+an(ear))
demo('sleep','Dog-ear: tabs that nap','Tabs you haven’t used fold their corner and free memory. Click one and it opens right where you left off.',
 ['Sooner, Normally or Later sets how long a tab waits.','A folded corner means the tab is asleep.','Tabs with sound, calls or notifications stay awake.'],
 scene(win(inner=
  g(r(30,38,54,15,'sel',5),an({(0,70):'transform:translateY(0)',(76,100):'transform:translateY(36px)'}))
  +tab(30,38)+slp(56,'q')+slp(74,'c',True)+slp(92,'q')
  +g(lines(106,36,[84],h=8)+lines(106,56,[160,150,164,120]),an({(0,70):'opacity:1',(76,100):'opacity:.0'}))
  +g(r(106,34,164,40,'im',5)+lines(106,84,[160,146,110]),'opacity:0;'+an({(0,70):'opacity:0',(76,100):'opacity:1'}))
  +t(106,148,'Memory used','ts')+r(176,141,94,8,'trk',4)+r(176,141,94,8,'ikfl',4,'transform-origin:0 50%;transform:scaleX(.38);'+an({(0,28):'transform:scaleX(.95)',(40,72):'transform:scaleX(.38)',(80,100):'transform:scaleX(.5)'}))
  +cursor({(0,50):(190,120),66:(66,82),70:(66,82,.8),(73,100):(66,82)}))),6.5)

# ---- archive
demo('archive','Today clears itself','Tabs you leave alone move out of Today into Archived tabs. Pinned tabs always stay.',
 ['Pick how long a tab waits: 12 hours to 1 month, or Never.','Find old ones in Library, under Archived.'],
 scene(win(sb=96,inner=
  t(32,40,'Pinned','hd')+tab(30,45,84)+t(32,78,'Today','hd')+tab(30,83,84,True)+
  g(tab(30,100,84,icon='q'),'opacity:.45;transform:translate(0,18px);'+an({(0,42):'opacity:1;transform:translate(0,0)',50:'opacity:1;transform:translate(6px,0)',(66,100):'opacity:0;transform:translate(24px,40px) scale(.4)'}))
  +g(r(66,146,20,13,'cd',2)+p('M72 151h8'),an({(0,60):'transform:scale(1)',66:'transform:scale(1.25)',(74,100):'transform:scale(1)'}))
  +g(r(63,141.5,26,5,'cd',2),'transform-origin:0 100%;'+an({(0,46):'transform:rotate(0)',(54,64):'transform:rotate(-28deg)',(72,100):'transform:rotate(0)'}))
  +c(202,78,30,'cd')+p('M202 58v4M202 94v4M182 78h4M218 78h4')+g(p('M202 78V63','ik2'),'transform-box:view-box;transform-origin:202px 78px;'+an({(0,8):'transform:rotate(0)',(46,100):'transform:rotate(720deg)'},ease='cubic-bezier(.4,0,.3,1)'))
  +g(p('M202 78l9 6','ik2'),'transform-box:view-box;transform-origin:202px 78px;'+an({(0,8):'transform:rotate(0)',(46,100):'transform:rotate(180deg)'},ease='cubic-bezier(.4,0,.3,1)'))
  +t(202,132,'12 hours later','tx',show(40),'middle'))))

# ---- floating video
demo('pip','Video that follows you','Switch tabs while a video plays and it keeps going in a small floating window.',
 ['Start a video, then click another tab.','Drag the small window anywhere.','Back to Tab returns to the page.'],
 scene(win(inner=
  g(r(30,38,54,15,'sel',5),'transform:translateY(18px);'+an({(0,34):'transform:translateY(0)',(40,100):'transform:translateY(18px)'}))
  +tab(30,38)+tab(30,56,icon='q')+tab(30,74,lw=20)
  +g(lines(106,34,[84],h=8)+lines(106,54,[164,152,166,140,158,96]),an({(0,36):'opacity:0',(42,100):'opacity:1'}))
  +g(r(112,34,156,88,'vid',6)+p('M182 66l18 12-18 12z','vp')+r(122,110,136,4,'vtrk',2)+r(122,110,136,4,'ac',2,'transform-origin:0 50%;transform:scaleX(.6);'+an({0:'transform:scaleX(.15)',100:'transform:scaleX(.85)'},ease='linear')),
     'transform:translate(60px,58px) scale(.5);'+an({(0,38):'transform:translate(0,0) scale(1)',(54,100):'transform:translate(60px,58px) scale(.5)'}))
  +cursor({(0,12):(150,140),30:(62,60),34:(62,60,.8),(37,100):(62,60)}))))

# ---- flight paths
demo('flight','Flight Paths','Links you click in other apps land in the Space you choose for that site.',
 ['Add a site, like github.com, and pick a Space.','Click a link in Mail or Messages.','It opens in that Space, not on top of what you were doing.'],
 scene(r(14,48,84,96,'cd',8)+t(24,66,'Mail','tx')+lines(24,76,[60,52])+ln(24,100,46,4,'lk')+lines(24,114,[60,34])
  +win(130,22,174,136,56,inner=tab(135,44,46)+tab(135,62,46,icon='q')+g(tab(135,80,46,True),show(66))
    +lines(200,42,[60],h=7,k='fa')+lines(200,60,[86,78,88,60]),
    over=r(130,22,174,136,'bl ow',10,an({(0,56):'opacity:0',(64,100):'opacity:1'})))
  +g(p('M0 7L20 0 11 18 8.5 10.5Z','cd'),'transform:translate(208px,30px) rotate(10deg);transform-box:view-box;opacity:0;'+an({(0,20):'transform:translate(44px,92px) rotate(0);opacity:0',24:'transform:translate(44px,88px) rotate(-10deg);opacity:1',42:'transform:translate(104px,44px) rotate(12deg);opacity:1',60:'transform:translate(146px,78px) rotate(50deg);opacity:1',(64,100):'transform:translate(146px,82px) rotate(50deg) scale(.4);opacity:0'},ease='linear'))
  +cursor({0:(80,150),14:(50,102),18:(50,102,.8),(22,100):(50,102)})
  +g(r(160,146,114,20,'cd',10)+t(217,160,'github.com → Work','tx',a='middle'),an({(0,60):'opacity:0;transform:translateY(8px)',(68,100):'opacity:1;transform:translateY(0)'}))))

# ---- cookies
demo('cookies','Cookie banners, answered','Aere says no to cookie banners for you, so the page is just the page.',
 ['Nothing to do. It works on every site while it’s on.','A site needs its banner? Turn it off for that site in Websites.'][:1],
 scene(win(inner=tab(30,38,54,True)+tab(30,56,icon='q')+lines(106,34,[84],h=8)+lines(106,54,[164,152,166,140])+r(106,102,164,50,'im',5)
  +g(r(100,112,176,46,'cd',7)+t(110,128,'We use cookies','tx')+r(110,136,62,14,'ikfl',5)+t(141,146.5,'Accept all','tinv',a='middle')+r(178,136,44,14,'cd',5)+t(200,146.5,'Reject','ts',a='middle'),
     an({(0,14):'transform:translateY(70px);opacity:0',(24,56):'transform:translateY(0);opacity:1',(66,100):'transform:translateY(60px);opacity:0'}))
  +p('M184 151c10 3 24 2 34-1','acs2','stroke-dasharray:40;'+an({(0,34):'stroke-dashoffset:40;opacity:1',(44,56):'stroke-dashoffset:0;opacity:1',(58,100):'stroke-dashoffset:0;opacity:0'})))))

# ---- link cleaning
demo('links','Links without the tail','The part of a link that follows you around is cut off. The page is the same.',
 ['Works on links you open and links you copy.'][:0] or ['Nothing to do. Links are cleaned as they open.'],
 scene(r(24,72,280,40,'chk',12)+r(20,67,280,40,'cd',12)+c(38,87,5,'ik')+p('M42 91l4 4')
  +t(164,91,'shop.com/shoes','txl',a='end')
  +g(t(165,91,'?utm_source=mail','txg'),'opacity:.6;'+an({(0,50):'opacity:1;transform:translateY(0) rotate(0)',(66,100):'opacity:0;transform:translateY(46px) rotate(7deg)'},ease='cubic-bezier(.5,0,.8,.5)'))
  +p('M165 88c30-4 70 3 104-1','acs2','stroke-dasharray:150;'+an({(0,24):'stroke-dashoffset:150;opacity:1',(40,50):'stroke-dashoffset:0;opacity:1',(58,100):'stroke-dashoffset:0;opacity:0'}))
  +t(160,44,'The link you got','ts',an({(0,50):'opacity:1',(56,100):'opacity:0'}),'middle')+t(160,44,'The link Aere opens','ts','opacity:0;'+an({(0,58):'opacity:0',(64,100):'opacity:1'}),'middle')))

# ---- ads
def ad(x,y,w,h): return r(x,y,w,h,'adb',4)+t(x+w/2,y+h/2+4,'Ad','adt',a='middle')
demo('ads','A page without the ads','Ads and trackers never load. Pages get shorter, calmer and faster.',
 ['On for every Space. Turn it off for one Space or site from the page controls.'][:0] or ['On in every Space, including new ones.','Extra lists block even more.'],
 scene(win(inner=tab(30,38,54,True)+tab(30,56,icon='q')+lines(106,32,[84],h=8)
  +g(ad(106,48,164,26),'transform-origin:50% 0;'+an({(0,30):'opacity:1;transform:scaleY(1)',(42,100):'opacity:0;transform:scaleY(0)'}))
  +g(lines(106,84,[100,92,104,88,60])+g(ad(222,82,48,52),an({(0,36):'opacity:1;transform:scale(1)',(48,100):'opacity:0;transform:scale(.4)'}))
     +g(r(222,82,48,52,'im',5),'opacity:0;'+an({(0,46):'opacity:0',(56,100):'opacity:1'})),
     an({(0,34):'transform:translateY(0)',(48,100):'transform:translateY(-34px)'}))
  +g(lines(106,112,[164,150,160]),'opacity:0;'+an({(0,48):'opacity:0;transform:translateY(12px)',(58,100):'opacity:1;transform:translateY(0)'}))
  +p('M112 52c50 10 100 4 150 20M262 52c-50 6-100 8-150 20','acs2','stroke-dasharray:170;'+an({(0,14):'stroke-dashoffset:170;opacity:1',(28,32):'stroke-dashoffset:0;opacity:1',(38,100):'stroke-dashoffset:0;opacity:0'})))))

# ---- private lock
lockg=r(174,82,32,25,'cd',5)+p('M180 82v-7a10 10 0 0 1 20 0v7')+c(190,94,2.6,'ikfl')
demo('lock','Private windows lock themselves','When your Mac locks or sleeps, private windows are covered until it’s really you.',
 ['Close the lid or lock your Mac.','Come back and use Touch ID or your password.'],
 scene(win(col='pv',page='pv',inner=tab(30,38,54,True)+tab(30,56,icon='q')+lines(106,36,[84],h=8)+lines(106,56,[160,150,164,120])+r(106,104,164,46,'im',5)
  +g(r(89,19,198,146,'pg2',6)+lockg+t(190,126,'Locked','tx',a='middle'),an({(0,34):'opacity:0',(42,72):'opacity:1',(80,100):'opacity:0'}))
  +g(c(190,140,0,'ik')+''.join(p(f'M{190-q} {146}a{q} {q} 0 0 1 {2*q} 0','acs') for q in (4,8,12)),'opacity:0;'+an({(0,56):'opacity:0;transform:scale(.8)',(62,72):'opacity:1;transform:scale(1)',(80,100):'opacity:0'})))
  +g(r(112,3,100,22,'cd',11)+p('M129 8a6 6 0 1 0 5 9.5 5.2 5.2 0 0 1-5-9.5z','ikfl')+t(142,18,'Mac sleeps','tx'),an({(0,16):'opacity:0;transform:translateY(-8px)',(22,46):'opacity:1;transform:translateY(0)',(52,100):'opacity:0'}))))

# ---- command bar helpers
def bar(y=38,h=34,x=30,w=260): return r(x+4,y+4,w,h,'chk',11)+r(x,y,w,h,'cd',11)
def res(y,txt,tag='',s='',sel=False,x=30,w=260):
    return g((r(x+8,y,w-16,22,'selr',6) if sel else '')+c(x+22,y+11,4,'ik')+t(x+34,y+15,txt,'tx')+(t(x+w-18,y+15,tag,'ts',a='end') if tag else ''),s)
def drop(a,y=0): return an({(0,a):f'opacity:0;transform:translateY(-6px)',(a+5,100):'opacity:1;transform:translateY(0)'})
def panel(y,h,a,x=30,w=260): return g(r(x+4,y+4,w,h,'chk',11)+r(x,y,w,h,'cd',11),drop(a))
demo('keyword','Search one site, fast','Type a site’s keyword, press Tab, and your search goes straight to that site.',
 ['Press ⌘T and type a keyword, like yt.','Press Tab.','Type what you want and press Return.'],
 scene(bar(30)+g(typed(46,52,'yt',8,14),'opacity:0;'+an({(0,30):'opacity:1',(33,100):'opacity:0'}))
  +g(r(40,37,66,20,'ikfl',7)+t(73,51,'YouTube','tinv',a='middle'),an({(0,31):'opacity:0;transform:scale(.7)',(37,100):'opacity:1;transform:scale(1)'}))
  +typed(116,51,'lofi beats',42,58)
  +key(136,150,'Tab',46,at=24)
  +panel(72,66,60)+res(78,'lofi beats','Search YouTube',drop(62),True)+res(104,'lofi beats to study to','',drop(65))))
demo('suggest','Suggestions as you type','Your search engine finishes the sentence while you type.',
 ['Press ⌘T and start typing.','Arrow down to a suggestion and press Return.','Addresses and numbers are never sent.'],
 scene(bar(26)+c(48,43,5,'ik')+p('M52 47l4 4')+typed(66,48,'weath',10,30)
  +panel(68,92,30)+res(74,'weather today','',drop(33),True)+res(100,'weather this weekend','',drop(37))+res(126,'weather radar','',drop(41))))
demo('find','Find a tab by what it was about','Describe the page. Aere finds the open tab or History page, even if the words don’t match.',
 ['Press ⌘T and describe it in your own words.','Pick the match to jump there.'],
 scene(bar(30)+c(48,47,5,'ik')+p('M52 51l4 4')+typed(66,52,'that flight to tokyo',8,38)
  +panel(72,66,42)+res(78,'SFO to Haneda, Nov 4','Open tab',drop(46),True)+res(104,'Narita train times','History',drop(50))))
demo('meaning','History that gets it','Search History by topic. You don’t need the page’s exact title.',
 ['Open History with ⌘Y and type a topic.','Only titles are remembered, on this Mac.'],
 scene(r(34,18,260,154,'chk',10)+r(30,13,260,154,'cd',10)+t(44,34,'History','hd')+r(110,21,168,20,'fld',7)+typed(120,35,'noodle soup',10,32)
  +''.join(g(c(52,58+i*24,4.5,'ik')+t(66,62+i*24,l,'tx'),'' if hit else 'opacity:.25;'+an({(0,38):'opacity:1',(48,100):'opacity:.22'})) for i,(l,hit) in enumerate([('Train times to Oakland',0),('Easy ramen at home',1),('Phone bill, October',0),('Desk lamp reviews',0)]))
  +p('M66 90c30 3 70-2 104 1','acs2','stroke-dasharray:110;'+an({(0,46):'stroke-dashoffset:110',(58,100):'stroke-dashoffset:0'}))))

# ---- group tabs
rowsG=[('q',0,58,'w1'),('c',1,76,'t'),('q',2,94,'w'),('c',3,112,'t')]
tgt={0:117,1:59,2:133,3:75}
demo('group','Group Tabs','One press sorts Today’s tabs into named folders. Undo puts them back.',
 ['Press the sort button beside Today, or ⌃⌘T.','Check the folders. Undo is right there.'],
 scene(win(sb=128,inner=t(32,40,'Today','hd')+p('M132 33h12M132 37h9M132 41h6')
  +''.join(g(tab(32,y,108,icon=i,lw=[60,48,66,52][n]),f'transform:translate(10px,{tgt[n]-y}px);'+an({(0,30):'transform:translate(0,0)',(48,100):f'transform:translate(10px,{tgt[n]-y}px)'})) for n,(i,_,y,_2) in enumerate(rowsG))
  +g(p('M36 48h6l2 2h8v8H36z')+t(57,57,'Japan trip','tab'),show(44))+g(p('M36 106h6l2 2h8v8H36z')+t(57,115,'Kitchen','tab'),show(46))
  +lines(170,36,[70],h=8)+lines(170,56,[104,96,108,80])+r(170,104,108,46,'im',5)
  +cursor({(0,8):(200,120),20:(136,36),24:(136,36,.8),(28,60):(136,36),(72,100):(190,130)}))))

# ---- titles
def ttl(y,long,short,a,w=158): return r(32,y,w,17,'sel',5)+c(41,y+8.5,3,'ikf')+t(50,y+12.5,long,'tab',an({(0,a):'opacity:1',(a+5,100):'opacity:0'})+';opacity:0')+t(50,y+12.5,short,'tab',an({(0,a+4):'opacity:0;transform:translateY(5px)',(a+10,100):'opacity:1;transform:translateY(0)'}))+p(f'M50 {y+9}c36-3 80 2 112-1','acs2',f'stroke-dasharray:140;opacity:0;'+an({(0,a-14):'stroke-dashoffset:140;opacity:1',a:'stroke-dashoffset:0;opacity:1',(a+5,100):'stroke-dashoffset:0;opacity:0'}))
demo('titles','Tab titles you can read','Long page titles are cut down to what the page is about.',
 ['Right-click a tab to shorten its title, or let Aere do it as pages load.','Undo brings the full title back.'],
 scene(win(sb=172,inner=t(32,40,'Today','hd')+ttl(48,'Best Running Shoes 2026…','Running shoes',28)+ttl(72,'Buy Tickets Online - City…','Museum tickets',42)+ttl(96,'How To Fix A Dripping…','Fix a dripping tap',56)
  +lines(212,36,[50],h=8)+lines(212,56,[66,60,68,50])+r(212,104,68,46,'im',5))))

# ---- link preview
demo('preview','Peek at a link first','Hold Shift over a link to see what’s behind it, without opening it.',
 ['Rest the pointer on a link.','Hold ⇧ Shift.','Let go and the card is gone.'],
 scene(win(inner=tab(30,38,54,True)+tab(30,56,icon='q')+lines(106,32,[84],h=8)+lines(106,50,[164,150])
  +lines(106,122,[60])+ln(170,122,56,4,'lk')+lines(230,122,[40])+lines(106,133,[164,100])
  +g(r(150,46,126,64,'chk',8)+r(146,42,126,64,'cd',8)+t(156,58,'Sourdough, step by step','tx','font-size:9.5px')+lines(156,68,[104,96,70],9),'transform-origin:40% 100%;'+an({(0,40):'opacity:0;transform:scale(.6)',(48,84):'opacity:1;transform:scale(1)',(90,100):'opacity:0;transform:scale(.8)'}))
  +cursor({0:(250,150),(24,100):(196,125)}))+g(key(34,122,'⇧',38),an({(0,34):'transform:translateY(0)',(38,84):'transform:translateY(3px)',(88,100):'transform:translateY(0)'}))))

# ---- ask page
demo('ask','Ask the page','Type a question in the find bar and get the answer from the page you’re on.',
 ['Press ⌘F.','Type a question instead of a word.','The answer shows the part of the page it came from.'],
 scene(win(sb=20,inner=lines(60,34,[70],h=8)+lines(60,56,[110,100,112,90])+ln(60,104,96,4,'fa')+lines(60,118,[108,112,60])
  +g(r(56,100,104,12,'hl',3),an({(0,54):'opacity:0',(62,100):'opacity:1'}))+ln(60,104,96,4,'fa')
  +r(174,30,112,24,'cd',8)+typed(182,45.5,'How long to bake?',10,40,k='tab')
  +g(r(178,66,112,56,'chk',8)+r(174,62,112,56,'cd',8)+t(184,81,'45 minutes','txl')+t(184,97,'at 180 °C, then','ts')+t(184,109,'rest for 10.','ts'),drop(50)))))

# ---- summarise
demo('summary','The short version','Turns a long page into a few lines you can read in seconds.',
 ['Press ⌥⌘S on any page.','Read the short version beside it.'],
 scene(win(sb=20,inner=lines(60,30,[80],h=8)+lines(60,48,[106,98,108,92,104,100,106,88,102,60],10.6)
  +g(r(184,38,100,106,'chk',8)+r(180,34,100,106,'cd',8)+t(190,52,'In short','hd')
     +''.join(g(c(193,68+i*22,2,'ac')+lines(200,64+i*22,[70,50],8),drop(46+i*8)) for i in range(3)),'transform-origin:0 50%;'+an({(0,36):'opacity:0;transform:translateX(30px)',(46,100):'opacity:1;transform:translateX(0)'}))
  +g(r(60,46,108,106,'hl',4),'opacity:0;transform-origin:50% 0;'+an({(0,20):'opacity:0;transform:scaleY(0)',24:'opacity:1;transform:scaleY(.1)',42:'opacity:1;transform:scaleY(1)',(50,100):'opacity:0;transform:scaleY(1)'}))
  )+key(96,152,'⌥',24,at=16)+key(124,152,'⌘',24,at=16)+key(152,152,'S',24,at=17)))

# ---- downloads
demo('downloads','Downloads with real names','A finished download gets a name you’ll recognise later. Undo keeps the original.',
 ['Download a file as usual.','Aere reads what it is and renames it.'],
 scene(r(34,59,260,74,'chk',12)+r(30,54,260,74,'cd',12)+p('M50 70h20l10 10v32H50z','cd')+p('M70 70v10h10')+lines(56,90,[18,18,12],7,3)
  +t(98,87,'scan_0042 (3).pdf','txl','opacity:0;'+an({(0,46):'opacity:1',(52,100):'opacity:0'}))
  +p('M98 84c40-3 60 2 106-1','acs2','opacity:0;stroke-dasharray:120;'+an({(0,32):'stroke-dashoffset:120;opacity:1',(44,46):'stroke-dashoffset:0;opacity:1',(52,100):'opacity:0;stroke-dashoffset:0'}))
  +t(98,87,'March rent receipt.pdf','txl',an({(0,50):'opacity:0;transform:translateY(6px)',(58,100):'opacity:1;transform:translateY(0)'}))
  +r(98,100,150,6,'trk',3)+r(98,100,150,6,'ikfl',3,'transform-origin:0 50%;'+an({0:'transform:scaleX(0)',(26,100):'transform:scaleX(1)'},ease='linear'))
  +g(check(270,91),an({(0,26):'opacity:0;transform:scale(.3)',(32,100):'opacity:1;transform:scale(1)'}))))

# ---- suggest a space
demo('space','A better home for a tab','When a new tab fits another Space better, Aere offers to move it.',
 ['Open a page as usual.','Press Move, or ignore it and it goes away.'],
 scene(win(sb=84,inner=tab(30,38,72,lw=30)+tab(30,56,72,icon='q',lw=36)
  +g(tab(30,74,72,True,lw=42),'opacity:1;'+an({(0,58):'transform:translate(0,0) scale(1);opacity:1',(72,100):'transform:translate(-14px,76px) scale(.2);opacity:0'}))
  +c(38,156,5,'sp ow2')+g(c(54,156,5,'bl ow2'),an({(0,68):'transform:scale(1)',74:'transform:scale(1.6)',(82,100):'transform:scale(1)'}))+c(70,156,5,'ms ow2')
  +lines(126,36,[80],h=8)+lines(126,56,[140,130,144,100])
  +g(r(132,96,148,46,'chk',9)+r(128,92,148,46,'cd',9)+t(138,109,'This looks like Work.','tx')+r(138,116,48,16,'ikfl',6)+t(162,127.5,'Move','tinv',a='middle')+t(200,127.5,'Not now','ts'),an({(0,20):'opacity:0;transform:translateY(10px)',(28,56):'opacity:1;transform:translateY(0)',(62,100):'opacity:0'}))
  +cursor({(0,30):(240,150),46:(166,124),50:(166,124,.8),(54,100):(166,124)}))))

# ---- Cue
def cue(x,y):
    return g(r(x,y,72,52,'cd',9,'stroke-width:3')+p(f'M{x+3} {y+13}h66','acs2')
      +''.join(f'<ellipse cx="{q}" cy="{y+25}" rx="4" ry="5" class="ikfl"></ellipse>'+c(q+1.3,y+23,1.5,'wh') for q in (x+26,x+46))
      +''.join(p(f'M{x+12} {y+37+j*7}q4-3 8 0t8 0 8 0 8 0 8 0 8 0','ik',"stroke-width:1.8;opacity:.55;stroke-dasharray:60;"+an({(0,20+j*12):'stroke-dashoffset:60',(34+j*12,100):'stroke-dashoffset:0'})) for j in (0,1)),
      'transform:rotate(-3deg);'+an({0:'transform:rotate(-3deg)',50:'transform:rotate(3deg)',100:'transform:rotate(-3deg)'},ease='ease-in-out'))
demo('cue','Cue, your voice helper','Hold two keys, say what you want, let go. Your speech stays on this Mac.',
 ['Hold ⌃ Control and ⌥ Option.','Say “new tab”, “switch to Work” or “open github.com”.','Let go. Esc stops it.'],
 scene(cue(34,60)+g(check(102,110),an({(0,58):'opacity:0;transform:scale(2)',(64,100):'opacity:1;transform:scale(1)'}))
  +g(r(28,24,84,24,'cd',11)+p('M62 47l5 7 5-7','cd')+t(70,40,'“new tab”','tx',a='middle'),drop(22))
  +g(key(40,132,'⌃',28)+key(74,132,'⌥',28),an({(0,10):'transform:translateY(0)',(14,54):'transform:translateY(3px)',(58,100):'transform:translateY(0)'}))
  +win(146,30,152,126,52,inner=tab(151,50,42)+tab(151,68,42,icon='q')+g(tab(151,86,42,True),an({(0,60):'opacity:0;transform:translateX(-10px)',(68,100):'opacity:1;transform:translateX(0)'}))+lines(210,50,[50],h=7)+lines(210,68,[72,64,74,50]))))

# ---- agents
demo('agent','An agent with its own tab','Agents browse in their own marked tabs, and ask before visiting a new site.',
 ['Ask your agent for something in the Agent pane, ⇧⌘A.','It asks the first time it needs a site.','Press Allow. Take it back any time under Sites.'],
 scene(win(inner=tab(30,38)+tab(30,56,icon='q')+g(r(30,78,54,15,'sel',5)+r(34,82,8,8,'ac',2)+ln(47,83.7,28,3.6,'tl'),show(8))
  +g(lines(106,34,[84],h=8)+''.join(r(106+i*57,52,50,44,'im',5)+lines(106+i*57,102,[44,30],8) for i in range(3)),an({(0,56):'opacity:0',(62,100):'opacity:1'}))
  +g(r(118,52,148,68,'chk',9)+r(114,48,148,68,'cd',9)+t(126,67,'Visit kettles.com?','tx')+t(126,81,'Your agent is asking.','ts')+r(126,90,50,17,'ikfl',6)+t(151,102,'Allow','tinv',a='middle')+r(182,90,52,17,'cd',6)+t(208,102,'Not now','ts',a='middle'),'opacity:0;'+an({(0,18):'opacity:0;transform:scale(.9)',(24,50):'opacity:1;transform:scale(1)',(55,100):'opacity:0'}))
  +cursor({(0,26):(250,150),42:(156,98),46:(156,98,.8),(50,58):(156,98),(66,100):(262,156)})
  +nib(0,0,'transform:translate(200px,80px);transform-box:view-box;'+an({(0,60):'transform:translate(110px,140px);opacity:0',66:'transform:translate(120px,80px);opacity:1',76:'transform:translate(120px,80px)',86:'transform:translate(182px,74px)',(94,100):'transform:translate(238px,80px);opacity:1'}))
  +p('M163 118c14 3 28 2 40 0','acs2','stroke-dasharray:44;'+an({(0,84):'stroke-dashoffset:44',(92,100):'stroke-dashoffset:0'})))),7)
demo('monitor','Keep an eye on it','A small floating card shows what your agent is doing. Pause, stop or take over from there.',
 ['It appears when an agent starts working.','Pause, Stop or Take over at any time.'],
 scene(win(14,22,190,140,50,inner=tab(18,44,42,True)+tab(18,62,42,icon='q')+lines(78,42,[60],h=7)+lines(78,60,[108,96,110,80,104,60]))
  +r(170,34,136,100,'chk',10)+r(166,29,136,100,'cd',10)+c(179,42,4,'ac',an({(0,60):'opacity:1',(64,100):'opacity:.25'}))+t(188,46,'Comparing kettles','tx','font-size:9.5px')
  +r(176,54,116,44,'im',5)+g(nib(0,0),'transform:translate(230px,66px);transform-box:view-box;'+an({0:'transform:translate(186px,60px)',24:'transform:translate(262px,64px)',44:'transform:translate(206px,74px)',(62,100):'transform:translate(240px,68px)'}))
  +r(176,105,52,17,'cd',6)+t(202,117,'Pause','tx','opacity:0;'+an({(0,60):'opacity:1',(62,100):'opacity:0'}),'middle')+t(202,117,'Resume','tx',an({(0,60):'opacity:0',(62,100):'opacity:1'}),'middle')+r(234,105,42,17,'cd',6)+t(255,117,'Stop','tx',a='middle')
  +cursor({(0,30):(280,160),54:(206,113),58:(206,113,.8),(62,100):(206,113)})))

# ---- developer bar
demo('dev','A toolbar for your own sites','Pages running on this Mac get a slim bar with the tools you reach for.',
 ['Open a local site, like localhost:3000.','Use Inspector, Reload or Capture from the bar.'],
 scene(win(sb=20,inner=r(50,24,232,20,'fld',7)+t(62,38,'localhost:3000','tab')
  +g(lines(60,60,[90],h=8)+lines(60,80,[210,196,214])+r(60,122,212,18,'im',5),'transform:translateY(20px);'+an({(0,26):'transform:translateY(0)',(38,100):'transform:translateY(20px)'}))
  +g(r(50,48,232,22,'ikfl',7)+''.join(t(x,63,l,'tinv',a='middle') for x,l in ((92,'Inspector'),(166,'Reload'),(240,'Capture'))),'transform-origin:50% 0;'+an({(0,24):'opacity:0;transform:scaleY(0)',(34,100):'opacity:1;transform:scaleY(1)'}))
  +g(r(202,46,76,26,'acr',8),'opacity:0;'+an({(0,56):'opacity:0;transform:scale(1.2)',(62,80):'opacity:1;transform:scale(1)',(86,100):'opacity:0'})))))

# ---- spotlight
demo('spot','Aere in Spotlight','Find a pinned tab, Favorite or Note from anywhere on your Mac.',
 ['Press ⌘Space and type a few letters.','Pick the one with Aere’s mark.'],
 scene(bar(34,34,44,232)+c(62,51,5.5,'ik')+p('M66 55l4 4')+typed(80,56,'recip',10,30,k='txl')
  +panel(76,72,34,44,232)+''.join(g((r(52,82+i*32,216,28,'selr',7) if i==0 else '')+r(60,87+i*32,18,18,'sp ow2',5)+p(f'M60 {92.5+i*32}h18','ik','stroke-width:1.2')+t(88,100+i*32,l,'tx')+t(260,100+i*32,k,'ts',a='end'),drop(38+i*5)) for i,(l,k) in enumerate([('Recipes to try','Pinned tab'),('Recipe swaps','Note')]))))

# ---- handoff
demo('handoff','Pick it up on another device','The page you’re reading here is ready to open on your iPhone or iPad.',
 ['Keep both devices near each other, signed in to the same Apple Account.','Tap the browser icon in the iPhone’s app switcher.'],
 scene(win(14,24,196,136,48,inner=tab(18,46,40,True)+tab(18,64,40,icon='q')+lines(76,44,[70],h=8)+lines(76,62,[116,104,118,80])+r(76,108,118,38,'im',5))
  +r(236,38,64,120,'chk',12)+r(232,33,64,120,'cd',12)+r(254,38,20,4,'ikfl',2)
  +g(lines(240,52,[34],h=6)+lines(240,66,[48,42,48,30],8)+r(240,102,48,34,'im',4),an({(0,58):'opacity:0;transform:translateY(20px)',(68,100):'opacity:1;transform:translateY(0)'}))
  +p('M196 20c20-14 44-12 58 6','acs2','stroke-dasharray:4 6;'+an({0:'stroke-dashoffset:40',100:'stroke-dashoffset:0'},ease='linear'))
  +g(r(0,0,26,20,'cd',4)+lines(5,5,[16,12,14],5,2.4),'opacity:0;transform-box:view-box;'+an({(0,26):'transform:translate(186px,16px) scale(.6);opacity:0',32:'transform:translate(186px,10px);opacity:1',46:'transform:translate(222px,0);opacity:1',(58,100):'transform:translate(250px,44px) scale(.7);opacity:0'}))))

# ---- motion
def mc(x,lab,an1): return t(x+58,176,lab,'ts',a='middle')+r(x,24,116,134,'fld',9)+g(r(x+16,46,88,92,'chk',7)+r(x+12,42,88,92,'cd',7)+lines(x+22,54,[44],h=7)+lines(x+22,70,[66,58,68,40]),an1)
demo('motion','Less movement','Things fade in place instead of sliding, bouncing or flying.',
 ['macOS’s own Reduce Motion is always respected, even when this is off.'],
 mc(32,'Usual',an({0:'transform:translate(-70px,40px) scale(.6);opacity:0',18:'transform:translate(8px,-6px) scale(1.04);opacity:1',(26,80):'transform:none;opacity:1',(94,100):'transform:translate(-70px,40px) scale(.6);opacity:0'},4))
 +mc(172,'Reduced',an({0:'opacity:0',(22,80):'opacity:1',(94,100):'opacity:0'},4,'linear')),4)
def col(x): return ''.join(lines(x,20+i*52,[50],h=6)+lines(x,32+i*52,[88,78,84],8) for i in range(7))
demo('smooth','Smoother scrolling','Pages scroll at your display’s full speed on 120 Hz screens, like a MacBook Pro’s.',
 ['Uses a little more battery while you scroll.'][:0] or ['Turn it on and scroll a long page. Displays at 60 Hz look the same either way.'],
 '<defs><clipPath id="sm1"><rect x="33" y="25" width="114" height="132" rx="8"></rect></clipPath><clipPath id="sm2"><rect x="173" y="25" width="114" height="132" rx="8"></rect></clipPath></defs>'
 +r(32,24,116,134,'cd',9)+g(g(col(46),an({0:'transform:translateY(0)',100:'transform:translateY(-208px)'},4,'steps(26)')),'','clip-path="url(#sm1)"')+t(90,176,'Off','ts',a='middle')
 +r(172,24,116,134,'cd',9)+g(g(col(186),an({0:'transform:translateY(0)',100:'transform:translateY(-208px)'},4,'linear')),'','clip-path="url(#sm2)"')+t(230,176,'On','ts',a='middle'),4)

CSS='''
.d{display:block;width:100%;height:auto;font-family:ui-rounded,"SF Pro Rounded",Nunito,system-ui,sans-serif;--k:var(--ink,#151515)}
.d g,.d rect,.d path,.d text,.d circle{transform-box:fill-box;transform-origin:center}
.d .ik{fill:none;stroke:var(--ink,#151515);stroke-width:1.5;stroke-linecap:round;stroke-linejoin:round}
.d .ik2{fill:none;stroke:var(--ink,#151515);stroke-width:2.4;stroke-linecap:round}
.d .ikf{fill:none;stroke:var(--ink,#151515);stroke-width:1.3}
.d .ikfl{fill:var(--ink,#151515)}
.d .cd{fill:var(--card,#FFFDF8);stroke:var(--ink,#151515);stroke-width:1.5;stroke-linejoin:round}
.d .pg{fill:var(--card,#FFFDF8);stroke:var(--ink,#151515);stroke-width:1.3}
.d .pg2{fill:var(--card,#FFFDF8)}
.d .ow{stroke:var(--ink,#151515);stroke-width:1.6}.d .ow2{stroke:var(--ink,#151515);stroke-width:1.2}
.d .sp{fill:var(--sp,#EC9576)}.d .bl{fill:var(--bl,#8DB2E8)}.d .ms{fill:var(--ms,#9DC7A4)}.d .pv{fill:var(--pv,#8C887D)}
.d .sel{fill:var(--card,#FFFDF8);stroke:var(--ink,#151515);stroke-width:1.2}.d .none{fill:none}
.d .selr{fill:var(--im,#E9E4D8)}
.d .fa{fill:var(--ln,#CFCABD)}.d .tl{fill:var(--ink,#151515);opacity:.62}.d .lk{fill:var(--link,#23439B)}
.d .im{fill:var(--im,#E9E4D8)}.d .trk{fill:var(--im,#E9E4D8)}
.d .fld{fill:var(--paper,#F7F5EF);stroke:var(--ln,#CFCABD);stroke-width:1.2}
.d .vid{fill:#1C1B19;stroke:var(--ink,#151515);stroke-width:1.6}.d .vp{fill:#F7F5EF}.d .vtrk{fill:#5B5953}
.d .ac{fill:var(--accent,#C92A2A)}.d .acs{fill:none;stroke:var(--accent,#C92A2A);stroke-width:1.9;stroke-linecap:round;stroke-linejoin:round}
.d .acs2{fill:none;stroke:var(--accent,#C92A2A);stroke-width:2.4;stroke-linecap:round}.d .acr{fill:none;stroke:var(--accent,#C92A2A);stroke-width:2}
.d .stamp{fill:var(--card,#FFFDF8);stroke:var(--accent,#C92A2A);stroke-width:1.9}
.d .nib{fill:var(--accent,#C92A2A);stroke:var(--card,#FFFDF8);stroke-width:1.2;stroke-linejoin:round}
.d .cur{fill:var(--ink,#151515);stroke:var(--card,#FFFDF8);stroke-width:1.2;stroke-linejoin:round}
.d .cdot{fill:var(--card,#FFFDF8);opacity:.85}.d .wh{fill:var(--card,#FFFDF8)}
.d .adb{fill:var(--ad,#F3D9A4);stroke:var(--ink,#151515);stroke-width:1.1}.d .adt{fill:#151515;font-size:11px;font-weight:700}
.d .hl{fill:var(--hl,#F6E08F);opacity:.65}
.d .chk{fill:url(#chk)}
.d text{fill:var(--ink,#151515);font-size:11px}
.d .tx{font-weight:600}.d .txl{font-size:13.5px;font-weight:700}.d .txg{font-size:12px;font-weight:600;fill:var(--ink2,#5B5953)}
.d .ts{fill:var(--ink2,#5B5953);font-size:10.5px;font-weight:600}.d .tab{font-size:10px;font-weight:600}.d .tinv{fill:var(--card,#FFFDF8);font-weight:700;font-size:10.5px}
.d .hd{font-family:ui-serif,"New York",Newsreader,Georgia,serif;font-style:italic;font-weight:700;font-size:12px}
.d.still *{animation:none!important}
.d.held *{animation-play-state:paused!important}
@media (prefers-reduced-motion:reduce){.d *{animation:none!important}}
'''
DEFS='<defs><pattern id="chk" width="3" height="3" patternUnits="userSpaceOnUse"><rect width="1.5" height="1.5" style="fill:var(--ink,#151515)"></rect><rect x="1.5" y="1.5" width="1.5" height="1.5" style="fill:var(--ink,#151515)"></rect></pattern></defs>'
