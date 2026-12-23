const {chromium}=require('playwright');(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:1980,height:1200},ignoreHTTPSErrors:true});
await p.goto('file:///tmp/aere-settings/sheet.html');await p.waitForTimeout(1200);
const T=process.argv.slice(2);
for(const f of T){ if(f==='still')await p.evaluate(()=>document.querySelectorAll('.d').forEach(e=>e.classList.add('still')));
 else if(f==='dark'){await p.evaluate(()=>{document.body.className='dk'});continue}
 else await p.evaluate(q=>document.getAnimations().forEach(a=>{a.pause();a.currentTime=a.effect.getTiming().duration*q}),+f);
 await p.screenshot({path:`/tmp/aere-settings/shots/s-${f}.png`,fullPage:true});}
await b.close()})()
