const pal={ink:'t-ink',blue:'t-blue',moss:'t-moss'};
class Component extends DCLogic{
 state={};
 page(){return this.state.page??this.props.start??HOME}
 vals(){const v={};for(const k in ALL)v[k]=ALL[k].v;return {...v,...(this.state.v||{})}}
 go(id,row){const h=[...(this.state.hist||[]),this.page()];this.setState({page:id,sel:row||(id==='home'?null:firstDemo(id)),hist:h,menu:null,q:row?this.state.q:''})}
 renderVals(){
  const st=this.state,v=this.vals(),page=this.page(),dark=this.props.dark??false,q=(st.q??'').trim().toLowerCase();
  const set=(k,x)=>this.setState({v:{...(this.state.v||{}),[k]:x},menu:null});
  const sec=S.find(s=>s.id===page);
  let sel=st.sel??this.props.pick??(sec?firstDemo(page):null);
  if(sel&&(!ALL[sel]||(sec&&ALL[sel].sec!==page)))sel=sec?firstDemo(page):null;
  const still=!!v.motion&&sel!=='motion';
  const mk=(r,i,n)=>{const on=!!v[r.k],off=!!(r.needs&&!v[r.needs]),dm=r.d&&DEMOS[r.d];return{...r,val:v[r.k],on,
   ariaOn:on?'true':'false',off,isSw:r.t==='sw',isPick:r.t==='pick',isBtn:r.t==='btn',isPics:r.t==='pics',isKeys:r.t==='keys',hasDemo:!!r.d,plain:!r.d,
   swCls:'sw'+(on?' on':''),rowCls:'row'+(r.k===sel?' sel':'')+(off?' off':'')+(r.ind?' ind':''),cardCls:'card'+(off?' off':''),
   playCls:'play'+(r.k===sel?' on':''),playLabel:'Show how “'+r.l+'” works',
   flip:()=>!off&&this.setState({v:{...(this.state.v||{}),[r.k]:on?0:1},sel:r.k,menu:null}),
   show:()=>{if(this.state.sel!==r.k&&(r.d||r.n))this.setState({sel:r.k})},
   showD:()=>{if(r.d&&this.state.sel!==r.k)this.setState({sel:r.k})},
   hov:()=>{if(this.state.hot!==r.k)this.setState({hot:r.k})},unhov:()=>{if(this.state.hot===r.k)this.setState({hot:null})},
   still:still||st.hot!==r.k,cold:st.hot!==r.k,cap:r.n||(dm?dm.cap:''),
   btns:(r.b||[]).map(l=>({l})),keyList:(r.keys||[]).map(l=>({l})),
   menuOpen:st.menu===r.k,menuCls:'menu'+(st.up?' up':''),openMenu:e=>{const b=e.currentTarget.getBoundingClientRect(),w=e.currentTarget.ownerDocument.defaultView;this.setState({menu:st.menu===r.k?null:r.k,up:b.top>w.innerHeight*.62,sel:r.d||(MODE==='B'&&r.n)?r.k:this.state.sel})},
   opts:(r.t==='pick'?r.o:[]).map(o=>({l:o,on:o===v[r.k],set:()=>set(r.k,o)})),
   pics:(r.t==='pics'?r.o:[]).map(o=>({l:o,left:o==='Left',right:o==='Right',cls:'pic'+(o===v[r.k]?' on':''),aria:o===v[r.k]?'true':'false',set:()=>this.setState({v:{...(this.state.v||{}),[r.k]:o},sel:r.k})}))}};
  const cur=sel?mk(ALL[sel]):null,dm=cur&&cur.d?DEMOS[cur.d]:null;
  const nav=[1,2,3].map(g=>({name:GROUPS[g],items:S.filter(s=>s.g===g).map(s=>({name:s.name,sum:s.sum(v),tile:'tile '+pal[s.tint],go:()=>this.go(s.id),cls:'nav'+(s.id===page?' on':''),cur:s.id===page?'page':undefined,ic:Object.fromEntries(S.map(x=>[x.id,x.id===s.id]))}))}));
  const hits=q?Object.values(ALL).filter(r=>(r.l+' '+(r.n||'')+' '+r.secName+' '+(r.d?DEMOS[r.d].title+' '+DEMOS[r.d].cap:'')).toLowerCase().includes(q)).slice(0,12).map(r=>({l:r.l,sec:r.secName,go:()=>this.go(r.sec,r.k),cls:'hit'+(r.k===sel?' on':'')})):[];
  const gs=sec?sec.groups.map(g=>({h:g.h||'',hasH:!!g.h,top:!!g.top,rows:g.rows.map(mk)})):[];
  const hist=st.hist||[];
  return{rootCls:'win'+(dark?' dk':''),nav,searching:!!q,browsing:!q,q:st.q??'',type:e=>this.setState({q:e.target.value}),clear:()=>this.setState({q:''}),hits,noHits:!!q&&!hits.length,
   isHome:page==='home'&&!q,isPage:page!=='home'&&!(q&&MODE==='C'),isResults:!!q&&MODE==='C',notHome:page!=='home',
   title:sec?sec.name:'Settings',groups:gs,topGroups:gs.filter(g=>g.top),cards:gs.flatMap(g=>g.rows.filter(r=>r.hasDemo)),lists:gs.filter(g=>!g.top).map(g=>({...g,rows:g.rows.filter(r=>!r.hasDemo)})).filter(g=>g.rows.length),
   hasCards:gs.some(g=>g.rows.some(r=>r.hasDemo)),aboutCls:'about'+(page==='about'?' on':''),about:()=>this.go('about'),home:()=>this.go('home'),general:()=>this.go('general','default'),
   back:()=>{const p=hist[hist.length-1];if(p)this.setState({page:p,hist:hist.slice(0,-1),sel:firstDemoSafe(p),menu:null})},backOff:!hist.length,
   demo:dm?cur.d:'',hasStage:!!dm,noStage:!dm,dTitle:dm?dm.title:(cur?cur.l:sec?sec.name:''),dCap:dm?dm.cap:(cur?cur.n||'':''),
   hasNote:!!(dm&&cur.n),dNote:dm?cur.n||'':'',steps:(dm?dm.steps:[]).map((l,i)=>({l,n:dm.steps.length>1?i+1:'✓'})),
   still,held:!!st.held,hold:()=>this.setState({held:!st.held}),playing:!st.held,paused:!!st.held,holdLabel:st.held?'Play':'Pause',
   menuAny:!!st.menu,closeMenu:()=>this.setState({menu:null})};
 }
}
