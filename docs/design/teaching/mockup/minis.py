# New mini tutorials in the settings redesign's own drawing language (olddemos.py), for tips and the practice page.
import olddemos as o
from olddemos import *
def page_lines(x,y,w,k=4): return lines(x,y,[w*.5],h=8)+lines(x,y+20,[w,w*.92,w,w*.74][:k])
# find anything
demo('bar','Go anywhere','One bar searches, opens and finds tabs.',['Press ⌘T.'],
 scene(key(112,20,'⌘',28,at=6)+key(146,20,'T',28,at=8)+g(bar(56)+c(48,73,5,'ik')+p('M52 77l4 4')+typed(66,78,'kyoto',22,38),drop(12))
  +panel(98,66,38)+res(104,'Kyoto in autumn','Open tab',drop(42),True)+res(130,'kyoto weather','Search',drop(46))))
# split by dragging
demo('split','Side by side','Drag a tab onto the page and both stay open.',['Drag a tab onto the page.'],
 scene(win(inner=
   r(90,18,198,148,'pg2',7)
   +g(page_lines(104,34,164)+r(104,92,164,58,'im',5),'transform-origin:0 0;transform:scaleX(.5);'+an({(0,60):'transform:scaleX(1)',(70,100):'transform:scaleX(.5)'}))
   +g(r(190,22,94,140,'im',5)+p('M194 26h86v132h-86z','acs','stroke-dasharray:5 5'),'opacity:0;'+an({(0,38):'opacity:0',(44,58):'opacity:1',(64,100):'opacity:0'}))
   +g(p('M189 20v144','ik')+page_lines(200,34,78)+r(200,92,78,58,'bl',5),an({(0,60):'opacity:0;transform:translateX(24px)',(70,100):'opacity:1;transform:none'}))
   +tab(30,38,54,True)+tab(30,74,54,icon='q',lw=22)
   +g(tab(30,56,54,True,'q'),'transform:translate(0,0);'+an({(0,20):'transform:translate(0,0)',50:'transform:translate(176px,30px) rotate(-3deg)',58:'transform:translate(176px,30px) rotate(-3deg);opacity:1',62:'transform:translate(176px,30px) scale(.8);opacity:0',(63,68):'transform:translate(0,0);opacity:0',(74,100):'transform:translate(0,0);opacity:1'},ease='cubic-bezier(.45,.05,.25,1)'))
   +cursor({(0,8):(150,150),18:(62,62),21:(62,62,.8),50:(238,92,.8),58:(238,92,.8),62:(238,92),(78,100):(250,150)}))))
# capture
demo('capture','A picture of any part','Point at something on the page and click. It snaps to the edges.',['Press ⇧⌘2.'],
 scene(win(sb=20,inner=lines(60,32,[90],h=8)+r(60,50,96,62,'sp',5)+c(96,76,12,'hl')+lines(168,52,[104,96,104,70])+lines(60,124,[210,196,150])
  +g(p('M44 18h244v148h-244z','ikfl','opacity:.24'),an({(0,14):'opacity:0',(18,62):'opacity:1',(68,100):'opacity:0'}))
  +g(r(56,46,104,70,'acr',7),'opacity:0;'+an({(0,30):'opacity:0;transform:translate(106px,0) scale(1.1,.8)',34:'opacity:1;transform:translate(106px,0) scale(1.1,.8)',(48,64):'opacity:1;transform:none',(70,100):'opacity:0;transform:none'}))
  +g(r(186,104,92,56,'chk',7)+r(182,100,92,56,'cd',7)+r(188,106,42,28,'sp',3)+t(236,122,'Copied','ts')+lines(188,142,[60]),an({(0,66):'opacity:0;transform:translate(-60px,-30px) scale(.8)',(74,100):'opacity:1;transform:none'}))
  +cursor({(0,16):(260,150),32:(220,78),(48,58):(110,82),62:(110,82,.8),(66,100):(110,82)}))
  +key(96,158,'⇧',26,at=10)+key(126,158,'⌘',26,at=10)+key(156,158,'2',26,at=12)))
# fold a link over the page
demo('fold','A quick look','Hold ⇧ and click a link. It opens over the page.',['⇧-click a link.'],
 scene(win(inner=tab(30,38,54,True)+tab(30,56,icon='q')+lines(106,34,[84],h=8)+lines(106,54,[164,150])+lines(106,76,[52])+ln(162,76,60,4,'lk')+lines(226,76,[40])+lines(106,92,[164,140,160,120])
  +g(r(90,18,198,148,'ikfl',7,'opacity:.18')+r(118,38,150,116,'chk',9)+r(113,33,150,116,'cd',9)+lines(124,46,[64],h=7)+r(124,62,128,42,'ms',5)+lines(124,114,[128,110,80],10),'opacity:1;transform-origin:50% 30%;'+an({(0,42):'opacity:0;transform:scale(.7)',(50,90):'opacity:1;transform:scale(1)',(96,100):'opacity:0;transform:scale(.8)'}))
  +cursor({0:(250,150),(26,34):(190,80),38:(190,80,.8),(42,100):(190,80)}))+g(key(34,122,'⇧',38),an({(0,28):'transform:translateY(0)',(32,42):'transform:translateY(3px)',(48,100):'transform:translateY(0)'}))))
# hide the sidebar
demo('hide','Just the page','⌘S tucks the sidebar away. Touch the edge and it slides back.',['Press ⌘S.'],
 scene(r(28,19,268,156,'chk',10)+r(24,14,268,156,'sp ow',10)
  +g(''.join(tab(30,38+i*18,54,i==0,lw=[30,24,28][i]) for i in range(3))+''.join(c(33+i*7,24,2.2,'cdot') for i in range(3)),an({(0,22):'transform:translateX(0);opacity:1',(32,66):'transform:translateX(-66px);opacity:0',(76,100):'transform:translateX(0);opacity:1'}))
  +g(r(28,18,260,148,'pg',7),'transform-origin:100% 50%;transform:scaleX(.762);'+an({(0,22):'transform:scaleX(.762)',(32,66):'transform:scaleX(1)',(76,100):'transform:scaleX(.762)'}))
  +g(lines(106,36,[90],h=8)+lines(106,56,[160,150,164,120])+r(106,104,164,46,'im',5),an({(0,22):'transform:translateX(0)',(32,66):'transform:translateX(-30px)',(76,100):'transform:translateX(0)'}))
  +key(126,158,'⌘',28,at=16)+key(160,158,'S',28,at=18)))
# spaces
def sp_side(x,col,n): return r(x,14,66,156,col,0)+''.join(tab(x+6,38+i*18,54,i==0,'c' if i%2 else 'q',lw=[26,30,20,28][(i+n)%4]) for i in range(3+n%2))
demo('spaces','Spaces for each part of life','Swipe two fingers on the sidebar to change Space.',['Swipe the sidebar.'],
 '<defs><clipPath id="spc"><rect x="24" y="14" width="66" height="156" rx="10"></rect></clipPath></defs>'+
 scene(r(28,19,268,156,'chk',10)+r(24,14,268,156,'sp ow',10)+g(r(24,14,268,156,'bl ow',10),'opacity:0;'+an({(0,30):'opacity:0',(42,74):'opacity:1',(86,100):'opacity:0'}))
  +g(g(sp_side(24,'sp',0)+sp_side(90,'bl',1),an({(0,30):'transform:translateX(0)',(42,74):'transform:translateX(-66px)',(86,100):'transform:translateX(0)'})),'','clip-path="url(#spc)"')
  +r(24,14,268,156,'ow none',10)+r(90,18,198,148,'pg',7)
  +g(lines(106,36,[90],h=8)+lines(106,56,[160,150,164,120])+r(106,104,164,46,'sp',5),an({(0,30):'opacity:1',(40,76):'opacity:0',(86,100):'opacity:1'}))
  +g(lines(106,36,[60],h=8)+r(106,56,76,94,'bl',5)+lines(194,58,[76,70,76,60,72]),'opacity:0;'+an({(0,32):'opacity:0',(42,74):'opacity:1',(84,100):'opacity:0'}))
  +g(c(0,0,6,'cur')+c(15,-3,6,'cur'),'opacity:0;transform-box:view-box;'+an({(0,16):'transform:translate(72px,130px);opacity:0',22:'transform:translate(72px,130px);opacity:.8',42:'transform:translate(38px,130px);opacity:.8',(48,60):'transform:translate(38px,130px);opacity:0',66:'transform:translate(38px,130px);opacity:.8',86:'transform:translate(72px,130px);opacity:.8',(92,100):'transform:translate(72px,130px);opacity:0'}))))
# pin
demo('pin','Keep a tab for good','Drag a tab up to Pinned and it stays there.',['Drag it to Pinned.'],
 scene(win(sb=96,inner=t(32,40,'Pinned','hd')+p('M31 43c12 1 22-1 34 0','acs')+t(32,92,'Today','hd')+p('M31 95c10 1 18-1 28 0','acs')
  +tab(30,48,84)+tab(30,118,84,icon='q')
  +g(tab(30,100,84,True,'q'),'transform:translateY(-35px);'+an({(0,28):'transform:translateY(0)',(54,100):'transform:translateY(-35px)'}))
  +lines(138,36,[80],h=8)+lines(138,56,[130,120,134,100])+r(138,104,134,46,'im',5)
  +cursor({(0,8):(200,140),22:(70,106),26:(70,106,.8),54:(70,72,.8),(58,100):(76,76)}))))
# reopen
demo('reopen','Get a closed tab back','⇧⌘T brings back what you closed, where it was.',['Press ⇧⌘T.'],
 scene(win(sb=96,inner=t(32,40,'Today','hd')+tab(30,48,84)+tab(30,84,84,icon='q')
  +g(tab(30,66,84,True),an({(0,22):'opacity:1;transform:none',(30,58):'opacity:0;transform:translateX(-24px)',(68,100):'opacity:1;transform:none'}))
  +lines(138,36,[80],h=8)+lines(138,56,[130,120,134,100])+r(138,104,134,46,'im',5)
  +cursor({0:(200,140),16:(106,72),20:(106,72,.8),(26,40):(106,72),(60,100):(190,140)}))+key(140,150,'⇧',28,at=48)+key(174,150,'⌘',28,at=48)+key(208,150,'T',28,at=50)))
# ---- more moves, for the Learn Aere page
def pw(side,page,over=''): return r(28,19,268,156,'chk',10)+r(24,14,268,156,'sp ow',10)+over+side+r(90,18,198,148,'pg',7)+page
demo('reader','Just the words','Reader drops everything but the words, at any size you like.',['Press ⇧⌘R on a long page.','Press it again to go back.'],
 scene(win(sb=20,inner=g(lines(60,30,[96],h=8)+lines(60,50,[128,120,130,110,126,118,90],14)+r(204,28,76,56,'adb',4)+r(204,92,76,60,'im',4),'opacity:0;'+an({(0,26):'opacity:1',(34,100):'opacity:0'}))
  +g(lines(112,32,[104],h=10)+lines(98,56,[132,126,132,118,130,124,84],15,5,'tl'),an({(0,30):'opacity:0;transform:translateY(8px)',(42,100):'opacity:1;transform:none'})))
  +key(96,158,'⇧',26,at=20)+key(126,158,'⌘',26,at=20)+key(156,158,'R',26,at=22)))
demo('paint','Paint a Space','Give each Space its own colour, and you’ll know where you are at a glance.',['Right-click a Space and pick Edit Theme Colour…','Drag the dot around the pad.'],
 scene(pw(g(r(24,14,268,156,'ms ow',10),'opacity:0;'+an({(0,34):'opacity:0',(42,58):'opacity:1',(66,100):'opacity:0'}))+g(r(24,14,268,156,'bl ow',10),an({(0,58):'opacity:0',(66,100):'opacity:1'}))
   +''.join(tab(30,38+q*18,54,q==0,lw=[30,24,28][q]) for q in range(3)),lines(212,36,[56],h=7)+lines(212,54,[64,58,64,50,62,40]))
  +r(104,40,96,104,'chk',10)+r(100,35,96,104,'cd',10)+''.join(c(112+a*12,48+b*12,1.4,'fa') for a in range(7) for b in range(7))+lines(110,130,[76],h=3)
  +g(c(0,0,8,'sp ow'),'transform:translate(124px,60px);transform-box:view-box;'+an({(0,24):'transform:translate(124px,60px)',42:'transform:translate(172px,72px)',52:'transform:translate(172px,72px)',(68,100):'transform:translate(148px,108px)'}))
  +cursor({0:(230,150),20:(125,61),24:(125,61,.8),42:(173,73,.8),52:(173,73,.8),68:(149,109,.8),72:(149,109),(84,100):(220,150)})))
demo('recent','Flip through recent tabs','Hold Control and press Tab. Your last few tabs line up, newest first.',['Hold ⌃ and press ⇥.','Keep pressing to move along. Let go to open.'],
 scene(win(inner=tab(30,38,54,True)+tab(30,56,icon='q')+tab(30,74)+lines(106,34,[84],h=8)+lines(106,54,[164,150,160,120]))
  +g(r(56,50,220,84,'chk',12)+r(52,45,220,84,'cd',12)+g(r(0,0,64,56,'im',7)+r(0,0,64,56,'acr',7),'transform:translate(130px,53px);transform-box:view-box;'+an({(0,30):'transform:translate(60px,53px)',(36,100):'transform:translate(130px,53px)'}))
   +''.join(r(65+q*70,58,54,36,k,4)+lines(65+q*70,100,[w],h=4,k='tl') for q,(k,w) in enumerate([('sp',34),('bl',40),('ms',28)])),an({(0,14):'opacity:0;transform:scale(.95)',(18,64):'opacity:1;transform:none',(70,100):'opacity:0'}))
  +key(126,152,'⌃',28,at=12)+key(160,152,'⇥',28,at=28)))
demo('translate','Read it in your language','A page in another language, in place, with the same layout.',['Pick View, then Translate Page.','Show Original puts it back.'],
 scene(win(inner=tab(30,38,54,True)+tab(30,56,icon='q')+r(216,34,60,60,'sp',5)
  +g(t(104,48,'京都の秋','txl')+lines(104,62,[84,70,80],12)+lines(104,108,[172,160,120],12),'opacity:0;'+an({(0,38):'opacity:1',(46,92):'opacity:0',(98,100):'opacity:1'}))
  +g(t(104,48,'Kyoto, autumn','txl')+lines(104,62,[80,84,60],12,4,'tl')+lines(104,108,[166,172,96],12,4,'tl'),an({(0,42):'opacity:0',(52,92):'opacity:1',(97,100):'opacity:0'})))
  +g(r(148,130,124,24,'cd',8)+t(210,146,'Translate Page','tx',a='middle'),'opacity:0;'+an({(0,10):'opacity:0',(16,40):'opacity:1',(46,100):'opacity:0'}))+cursor({0:(260,60),(24,30):(214,144),34:(214,144,.8),(38,100):(236,164)})))
demo('sketch','Sketchbooks','A canvas for a project. Clip a live page onto it, draw round it, leave a note.',['Press ⌘T and pick New Sketchbook.','Right-click any page and pick Add Page to Sketchbook.','Draw, write and move things about.'],
 scene(r(28,19,268,156,'chk',10)+r(24,14,268,156,'cd',10)+''.join(c(40+a*20,30+b*20,1,'fa') for a in range(13) for b in range(7))
  +g(r(62,42,112,84,'chk',7)+r(58,38,112,84,'cd',7)+r(64,44,100,42,'sp',4)+lines(66,94,[60,88,72],9),an({(0,10):'opacity:0;transform:translate(60px,-30px) rotate(4deg)',(24,100):'opacity:1;transform:rotate(-2deg)'})+';transform:rotate(-2deg)')
  +p('M112 32c46-6 74 12 72 34s-40 34-78 30-62-24-54-42 34-24 66-22','acs2','stroke-dasharray:330;'+an({(0,34):'stroke-dashoffset:330',(58,100):'stroke-dashoffset:0'}))
  +g(r(208,86,64,54,'hl ow2',3,'opacity:1')+lines(216,98,[46,38,44],10,4,'tl'),an({(0,64):'opacity:0;transform:scale(.8)',(72,100):'opacity:1;transform:none'}))
  +nib(0,0,'transform:translate(118px,34px);transform-box:view-box;'+an({(0,30):'transform:translate(230px,130px)',34:'transform:translate(112px,32px)',42:'transform:translate(182px,60px)',50:'transform:translate(80px,92px)',58:'transform:translate(118px,34px)',(70,100):'transform:translate(260px,130px)'}))))
demo('note','A note beside your tabs','Notes live in the sidebar with your tabs, in the same Space.',['Press ⌃⌘N.','Write. It saves itself.'],
 scene(win(inner=tab(30,38)+tab(30,56,icon='q')+g(r(30,74,54,15,'sel',5)+p('M36 78h7M36 81.500h7M36 85h4','ik','stroke-width:1.1')+ln(47,79.7,28,3.6,'tl'),an({(0,20):'opacity:0;transform:translateX(-10px)',(28,100):'opacity:1;transform:none'}))
  +g(typed(108,50,'Things to pack',34,52,k='txl')+''.join(g(r(108,64+q*20,9,9,'fld',2)+ln(124,66.5+q*20,w,4.5,'tl'),show(54+q*8)) for q,w in enumerate([96,72,110,64]))+p('M110 68l2.500 3 4-5.500','acs',show(84)),show(22)))
  +key(96,152,'⌃',26,at=12)+key(126,152,'⌘',26,at=12)+key(156,152,'N',26,at=14)))
demo('library','Library','Downloads, notes, Sketchbooks, captures and archived tabs, all in one place.',['Press ⇧⌘L.','Click a kind along the top, or search them all.'],
 scene(win(inner=tab(30,38,54,True)+tab(30,56,icon='q')+lines(196,36,[70],h=8)+lines(196,56,[84,76,84,60]))
  +g(r(84,22,112,148,'chk',9)+r(80,18,112,148,'cd',9)+t(90,36,'Library','hd')+''.join(r(90+q*24,44,20,10,'ikfl' if q==0 else 'im',5) for q in range(4))
   +''.join(r(90+(q%2)*48,62+(q//2)*50,42,32,k,4)+lines(90+(q%2)*48,98+(q//2)*50,[w],h=4) for q,(k,w) in enumerate([('sp',30),('bl',36),('ms',26),('im',34)])),an({(0,18):'opacity:0;transform:translateX(-40px)',(28,86):'opacity:1;transform:none',(94,100):'opacity:0;transform:translateX(-40px)'}))
  +key(206,136,'⇧',24,at=12)+key(233,136,'⌘',24,at=12)+key(260,136,'L',24,at=14)))
demo('plane','Paper Plane','A small window for a quick look at a link from another app. Keep it, or let it go.',['Click a link in Mail or Messages, or press ⌥⌘N.','Pick Open in Space to keep it.'],
 scene(r(28,34,150,120,'chk',9)+r(24,29,150,120,'cd',9)+t(36,46,'Mail','tx')+lines(36,58,[110,124,96])+ln(36,96,70,4.5,'lk')+lines(36,110,[120,90])
  +g(r(154,28,138,136,'chk',10)+r(150,23,138,136,'sp ow',10)+''.join(c(159+q*7,32,2.200,'cdot') for q in range(3))+r(154,40,130,115,'pg',6)+lines(164,50,[70],h=7)+r(164,64,110,46,'bl',4)+lines(164,118,[108,96,60],10),an({(0,34):'opacity:0;transform:translate(-90px,20px) scale(.2) rotate(-14deg)',(50,100):'opacity:1;transform:none'},ease='cubic-bezier(.2,.8,.3,1)'))
  +p('M0 0l26-10-9 25-5-9z','cd','transform:translate(150px,60px);opacity:0;transform-box:view-box;'+an({(0,30):'transform:translate(80px,96px);opacity:0',34:'transform:translate(86px,92px);opacity:1',46:'transform:translate(150px,60px);opacity:1',(50,100):'transform:translate(170px,50px);opacity:0'}))
  +cursor({0:(150,140),(18,26):(74,96),30:(74,96,.8),(36,100):(66,140)})))
demo('ext','Extensions','Add-ons from the Chrome Web Store and Firefox Add-ons work here too.',['Open a store page for the one you want.','Press Add to Aere.'],
 scene(win(inner=tab(30,38,54,True)+tab(30,56,icon='q')+r(106,34,48,48,'ms ow2',10)+p('M120 58h7c-4-9 9-9 5 0h8v7c8-4 8 9 0 5v7h-20z','cd')+lines(164,40,[80],h=8)+lines(164,56,[104,70])
  +r(106,96,86,22,'ikfl',7)+t(149,111,'Add to Aere','tinv',a='middle')+lines(106,130,[164,140])
  +g(check(208,107),an({(0,48):'opacity:0;transform:scale(2)',(54,100):'opacity:1;transform:none'})+';transform-origin:208px 107px')
  +g(r(32,144,20,16,'sel',5)+p('M37 151h3c-2-4 4-4 2 0h4v5h-9z','ikf'),show(56)))+cursor({0:(250,150),(30,40):(150,108),44:(150,108,.8),(48,60):(150,108),(76,100):(250,150)})))
demo('project','Projects for your agents','Pick a folder and it gets its own Space, with your tabs on one side and your agents on the other.',['Pick File, then New Project…','Press ⌘J to flip between tabs and agents.'],
 scene(win(sb=96,col='bl',inner=g(t(32,42,'Tabs','hd')+tab(30,50,84,True)+tab(30,68,84,icon='q')+tab(30,86,84),'opacity:0;'+an({(0,34):'opacity:1',(40,84):'opacity:0;transform:translateX(-5px)',(92,100):'opacity:1;transform:none'}))
  +g(t(32,42,'Agents','hd')+''.join(r(30,50+q*24,84,19,'sel',6)+c(39,59.500+q*24,3,'ac' if q==0 else 'fa')+ln(47,57.500+q*24,w,4,'tl') for q,w in enumerate([50,40,56])),an({(0,38):'opacity:0;transform:translateX(16px)',(46,82):'opacity:1;transform:none',(88,100):'opacity:0'}))
  +lines(138,36,[80],h=8)+lines(138,56,[130,120,134,100])+r(138,104,134,46,'im',5))+key(166,150,'⌘',28,at=30)+key(200,150,'J',28,at=32)))
GROUPS=[('Start here',[('bar','Go anywhere','⌘T'),('split','Side by side','⌃⇧='),('group','Sort the pile','⌃⌘T'),('capture','Take a picture','⇧⌘2'),('hide','Just the page','⌘S')]),
('Tabs and Spaces',[('pin','Keep a tab for good',''),('reopen','Get a tab back','⇧⌘T'),('recent','Recent tabs','⌃⇥'),('spaces','Change Space','⌃1'),('paint','Paint a Space',''),('sleep','Tabs that nap',''),('archive','Today clears itself',''),('side','Sidebar on either side',''),('space','A better home for a tab','')]),
('Reading',[('fold','A quick look','⇧ click'),('reader','Just the words','⇧⌘R'),('ask','Ask the page','⌘F'),('summary','The short version','⌥⌘S'),('preview','Peek at a link','⇧ hold'),('translate','Read it in your language',''),('pip','Video that follows you','')]),
('Finding things',[('keyword','Search one site',''),('find','Find a tab by topic','⌘T'),('meaning','History by topic','⌘Y'),('spot','Aere in Spotlight','')]),
('Keeping things',[('sketch','Sketchbooks',''),('note','Notes','⌃⌘N'),('library','Library','⇧⌘L'),('downloads','Downloads with real names','')]),
('Private and quiet',[('ads','No ads',''),('cookies','No cookie banners',''),('links','Links without the tail',''),('lock','Private windows that lock','⇧⌘N')]),
('With other apps',[('plane','Paper Plane','⌥⌘N'),('flight','Flight Paths',''),('handoff','Pick it up on iPhone',''),('ext','Extensions','')]),
('Agents and voice',[('agent','Your agent’s own tab','⇧⌘A'),('project','Projects','⌘J'),('monitor','Keep an eye on it',''),('cue','Talk to Cue','⌃⌥ hold'),('dev','Your own sites','')])]
AI={'group','space','ask','summary','preview','find','meaning','downloads'}
USE=[q[0] for _,l in GROUPS for q in l]
D['split']['steps']=['Drag a tab from the sidebar onto the page.','Drop it where you want it.','Up to four pages fit at once.']
D['capture']['steps']=['Press ⇧⌘2.','Point at a part of the page and click.','Save it, or put it in a Sketchbook.']
D['bar']['steps']=['Press ⌘T.','Type a site, a search or an open tab.','Press Return.']
D['hide']['steps']=['Press ⌘S.','Touch the edge to peek at your tabs.','Press ⌘S again to keep it open.']
D['fold']['steps']=['Hold ⇧ and click a link.','Press Esc to put it away, or unfold it into a tab.']
D['spaces']['steps']=['Swipe with two fingers on the sidebar.','Or press ⌃1, ⌃2, ⌃3.']
D['pin']['steps']=['Drag a tab up to Pinned.','Drag it back down to let it go.']
D['reopen']['steps']=['Press ⇧⌘T.','Keep pressing to go further back.']
def learn():
    out=[]
    for gname,l in GROUPS:
        out.append([gname,[[k,n,key_,D[k]['cap'],D[k]['steps'],1 if k in AI else 0] for k,n,key_ in l]])
    return out
M={k:D[k] for k in USE}
