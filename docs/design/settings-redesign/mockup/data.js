const ENG=['Google','DuckDuckGo','Bing','Kagi','Ecosia','Brave Search'];
const sw=(k,l,v,d,n)=>({k,l,t:'sw',v,d,n}), pick=(k,l,v,o,d,n)=>({k,l,t:'pick',v,o,d,n}), btn=(k,l,b,n,d)=>({k,l,t:'btn',b,n,d});
const S=[
{id:'about',name:'About & Updates',g:0,tint:'ink',sum:()=>'Beta 43, up to date',groups:[
 {rows:[btn('version','Aere Browser',['Check for Updates'],'Version 1.0.0 beta 43 (998)')]},
 {h:'Updates',rows:[sw('autoUpdate','Check for updates automatically',1),sw('autoInstall','Download and install them automatically',1,'','Installs when you quit Aere.')]},
 {h:'Help make Aere better',rows:[sw('offerBug','Offer to report problems to the Aere team',1,'','A report never includes your sites, tabs, files or chats, and is sent only when you press Send.'),btn('bug','Something not working?',['Report a Bug…'])]}]},
{id:'general',name:'General',g:1,tint:'ink',sum:v=>v.backup?'Backed up every day':'Backups are off',groups:[
 {rows:[btn('default','Default browser',['Make Aere the Default…'],'Another browser opens your links now. macOS asks you to confirm.'),btn('import','Import from another browser',['Import…'],'Bookmarks, history and open tabs.'),btn('profiles','Profiles',['Manage…'],'Separate sign-ins, for example for work.'),btn('replay','Welcome tour',['Replay'])]},
 {h:'Backups',rows:[sw('backup','Back up Aere every day',1,'','Last backup: today at 1:02 AM.'),btn('backups','Your backups',['Back Up Now','Show All…'])]},
 {h:'With your Mac and other devices',rows:[sw('handoff','Handoff with your other devices',1,'handoff'),sw('spot','Show pinned tabs, Favorites and Notes in Spotlight',0,'spot'),{...sw('spotTabs','Include open tabs',0),ind:1,needs:'spot'}]}]},
{id:'look',name:'Appearance',g:1,tint:'ink',sum:v=>'Sidebar on the '+v.side.toLowerCase(),groups:[
 {h:'Sidebar',rows:[{k:'side',l:'Position',t:'pics',v:'Left',o:['Left','Right'],d:'side'},btn('width','Sidebar width',['Reset'],'Drag the sidebar’s edge to change it.'),sw('sketch','Show the New Sketchbook button',1)]},
 {h:'Motion',rows:[sw('motion','Always reduce motion',0,'motion'),sw('smooth','Smoother scrolling on 120 Hz displays',1,'smooth')]}]},
{id:'tabs',name:'Tabs & Spaces',g:1,tint:'ink',sum:v=>'Archived after '+v.archive,groups:[
 {h:'Tabs you’re not using',rows:[pick('archive','Archive Today tabs after','12 hours',['12 hours','1 day','1 week','1 month','Never'],'archive'),pick('sleep','Put unused tabs to sleep','Normally',['Sooner','Normally','Later','Never'],'sleep')]},
 {h:'Links from other apps',rows:[btn('flight','Flight Paths',['Edit…'],'Choose which Space each site opens in.','flight')]},
 {h:'Reading List',rows:[sw('reading','Remove items after you read them',0)]}]},
{id:'search',name:'Search',g:1,tint:'ink',sum:v=>v.engine,groups:[
 {rows:[pick('engine','Search with','Google',ENG),sw('suggest','Show suggestions as you type',0,'suggest','Sent to your search engine as you type; never addresses or numbers.'),pick('askAI','Ask AI with','None',['None','ChatGPT','Gemini','Claude','Perplexity','Copilot','Mistral Le Chat','Custom…'],'','Adds an Ask row to the Command Bar. It opens this site with only your question.')]},
 {h:'Search keywords',rows:[btn('kw','Search one site with a keyword',['Add Keyword…'],'','keyword'),
  ...[['yt','YouTube'],['gh','GitHub'],['w','Wikipedia'],['maps','Google Maps'],['ddg','DuckDuckGo']].map(([a,b])=>({k:'kw-'+a,l:b,t:'keys',keys:[a]}))]}]},
{id:'keys',name:'Shortcuts',g:1,tint:'ink',sum:()=>'Change any key',groups:[
 {h:'Tabs',rows:[['New Tab','⌘T'],['Close Tab','⌘W'],['Reopen Closed Item','⇧⌘T'],['Group Today Tabs','⌃⌘T']].map(x=>({k:'s-'+x[0],l:x[0],t:'keys',keys:[x[1]]}))},
 {h:'Pages',rows:[['Find on Page','⌘F'],['Reader','⇧⌘R'],['Summarise Page','⌥⌘S'],['Copy URL','⇧⌘C'],['Capture Region','⇧⌘2']].map(x=>({k:'s-'+x[0],l:x[0],t:'keys',keys:[x[1]]}))},
 {h:'Aere',rows:[['Toggle Sidebar','⌘S'],['Library','⇧⌘L'],['Agent Pane','⇧⌘A'],['New Private Window','⇧⌘N']].map(x=>({k:'s-'+x[0],l:x[0],t:'keys',keys:[x[1]]}))}]},
{id:'privacy',name:'Privacy & Security',g:2,tint:'blue',sum:v=>[v.ads&&'Ads',v.cookies&&'cookies',v.links&&'tracking'].filter(Boolean).join(', ')+' blocked',groups:[
 {h:'Keep out',rows:[sw('ads','Block ads and trackers',1,'ads'),{...sw('lists','Use extra ad and tracker lists',0,'','Blocks more, using EasyList and EasyPrivacy.'),ind:1,needs:'ads'},sw('cookies','Reject cookie banners',1,'cookies'),sw('links','Remove tracking from links',1,'links'),btn('filters','Filter lists',['Manage…'])]},
 {h:'Stay safe',rows:[sw('https','Upgrade connections to HTTPS',1),sw('lock','Lock private windows when the Mac locks or sleeps',1,'lock')]}]},
{id:'pass',name:'Passwords & Addresses',g:2,tint:'blue',sum:v=>v.breach?'Checked for breaches':'Breach check is off',groups:[
 {h:'Passwords',rows:[btn('passwords','Saved passwords',['Open…']),btn('never','Sites that never save',['Show…']),sw('breach','Check passwords against known data breaches',1)]},
 {h:'Addresses',rows:[sw('addr','Offer to save and fill addresses',1),btn('addrs','Saved addresses',['Open…'])]}]},
{id:'media',name:'Media & Downloads',g:2,tint:'blue',sum:v=>v.pip?'Video follows you':'Video stays in its tab',groups:[
 {h:'Video and sound',rows:[sw('pip','Keep a playing video in a floating window when you switch tabs',1,'pip'),pick('autoplay','Auto-play','Stop Media with Sound',['Allow All Auto-Play','Stop Media with Sound','Never Auto-Play'],'','Sites with their own answer keep it.')]},
 {h:'Downloads',rows:[sw('askDl','Ask where to save each download',0)]}]},
{id:'sites',name:'Websites & Extensions',g:2,tint:'blue',sum:()=>'Permissions, site by site',groups:[
 {h:'Every website',rows:[sw('notif','Let websites ask to send notifications',1),btn('trans','Always-translated languages',['Edit…']),sw('dev','Show a developer bar on sites running on this Mac',0,'dev')]},
 {h:'Site by site',rows:[btn('s1','meet.google.com',['Show'],'Camera and microphone allowed'),btn('s2','maps.apple.com',['Show'],'Location allowed'),btn('sAll','All websites',['Show All…'],'What each site may do, and the data it keeps.')]},
 {h:'Add-ons',rows:[btn('ext','Extensions',['Manage…'],'Turn them on or off, or remove them.'),btn('webapps','Web apps',['Manage…'])]}]},
{id:'ai',name:'On-Device AI',g:3,tint:'moss',sum:v=>v.aiOn?'On, only on this Mac':'Off',groups:[
 {top:1,rows:[sw('aiOn','Use on-device AI',1,'','Runs on this Mac with Apple’s built-in model. Nothing is sent anywhere.')]},
 {h:'When you ask',rows:[sw('group','Group Tabs',1,'group'),sw('titles','Shorten tab titles',1,'titles'),sw('summary','Summarise pages',1,'summary'),sw('ask','Ask about a page',1,'ask'),sw('preview','Link previews',1,'preview'),sw('find','Find tabs and History',1,'find')].map(r=>({...r,needs:'aiOn'}))},
 {h:'History',rows:[sw('meaning','Search by meaning',1,'meaning'),{...sw('pageText','Also read page text',0,'','Pages open 20 seconds or more. Cleared with History.'),ind:1},btn('index','History index',['Delete…'],'1,284 pages can be found by meaning.')].map(r=>r.t==='sw'?{...r,needs:'aiOn'}:r)},
 {h:'By itself, when plugged in or above 50% battery',rows:[sw('newTitles','Shorten new titles',0,'titles'),sw('names','Name downloads',0,'downloads'),sw('space','Suggest a Space',0,'space')].map(r=>({...r,needs:'aiOn'}))},
 {h:'Experimental',rows:[{...sw('cue','Cue voice control',0,'cue'),needs:'aiOn'}]}]},
{id:'agents',name:'AI Agents',g:3,tint:'moss',sum:v=>v.agentsOn?'2 ready to use':'Off',groups:[
 {top:1,rows:[sw('agentsOn','Let AI agents use Aere',1,'','What agents read goes to the AI service they use.')]},
 {h:'Your agents',rows:[btn('a1','Claude Code',['Tools & Skills…'],'Ready'),btn('a2','Codex',['Tools & Skills…'],'Ready, signs in with ChatGPT'),btn('a3','Antigravity',['Set It Up'],'Not on this Mac yet'),btn('a4','GitHub Copilot',['Set It Up'],'Not on this Mac yet'),btn('a5','OpenCode',['Set It Up'],'Not on this Mac yet'),btn('ownkeys','Your own keys',['Add a Service…'],'Optional. Used by OpenCode, kept in your Keychain.')]},
 {h:'What agents can do',rows:[btn('browse','Browse with Aere',['3 Sites…'],'','agent'),sw('monitor','Show a floating monitor while an agent works',1,'monitor'),sw('signed','Let agents use my signed-in sessions',0,'','Off: they use a separate, empty profile. Turning it on asks you first.'),pick('mode','New chats start in','Auto',['Auto','Accept edits','Manual','Plan','The agent’s own default'],'','You can change it for one chat in the pane.')].map(r=>r.t==='sw'?{...r,needs:'agentsOn'}:r)},
 {h:'More',rows:[sw('autoConn','Connect agents automatically',0),pick('slots','Agents working at once','Automatic (3)',['Automatic (3)','1','2','3','4','6','8']),btn('running','Running now',['Show…'],'No agent is connected.'),btn('log','Activity log',['Open…']),btn('apps','Apps that connect without asking',['Show…']),btn('copies','Saved copies',['Show…'])]}]}
];
const GROUPS=['','Browser','Web','Smart help'];
const ALL={};S.forEach(s=>s.groups.forEach(g=>g.rows.forEach(r=>{ALL[r.k]={...r,sec:s.id,secName:s.name}})));
const firstDemo=id=>{for(const g of S.find(s=>s.id===id).groups)for(const r of g.rows)if(r.d)return r.k;return null};
