export const files={
'page.html':`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Gift cards</title>
<style>
:root{--accent:#12443f;--round:14px;--tilt:4deg}
*{box-sizing:border-box} body{margin:0;background:#f3f7f4;color:#14201e;font:18px/1.5 system-ui,sans-serif;min-height:100vh}
nav{display:flex;gap:30px;padding:36px 64px;font-size:17px} nav b{margin-right:auto;font-size:22px} nav a{color:inherit;text-decoration:none}
main{display:grid;grid-template-columns:1fr 1fr;gap:40px;padding:24px 64px;align-items:center}
h1{font-size:66px;line-height:1.02;letter-spacing:-.02em;margin:0 0 18px} p{margin:0 0 22px;max-width:380px}
.pills{display:flex;gap:10px;margin-bottom:26px} .pills button{height:46px;padding:0 18px;border-radius:var(--round);border:2px solid #c9d2cd;background:none;font:600 18px system-ui;color:inherit}
.cta{display:inline-block;background:var(--accent);color:#f4f6f3;padding:14px 30px;border-radius:var(--round);font-weight:600;font-size:19px;text-decoration:none}
.gift{aspect-ratio:25/16;border-radius:24px;background:var(--accent);rotate:calc(-1*var(--tilt));position:relative;color:#f4f6f3;padding:26px;font-weight:700}
html[data-card="off"] .gift{visibility:hidden}
</style></head>
<body>
<nav><b>kettle shop</b><a href="#">Kettles</a><a href="#">Tea</a><a href="#">Gift cards</a></nav>
<main>
  <section>
    <h1>Give someone
      a slow morning</h1>
    <p>For any kettle, tea or <b>cup in the shop</b>. By email, or in a little box.</p>
    <div class="pills"><button>€25</button><button>€50</button><button>€100</button></div>
    <a class="cta" href="checkout.html">Choose this card</a>
  </section>
  <div class="gift" data-name="Gift card">kettle shop<svg viewBox="0 0 120 80" width="60%" style="position:absolute;left:20%;top:22%"><circle cx="60" cy="45" r="28" fill="#fff"/></svg></div>
</main>
<script>document.body.append('SCRIPT RAN')</script>
</body></html>
`,
'phone.html':`<!doctype html><html><head><style>body{margin:0;font:17px/1.5 system-ui;background:#f3f7f4;padding:28px}h1{font-size:40px;line-height:1.05}.b{background:var(--accent,#12443f);color:#fff;border:0;border-radius:var(--round,14px);padding:16px;width:100%;font:600 18px system-ui}</style></head><body><b>kettle shop</b><h1>Give someone a slow morning</h1><button class="b" data-goes-to="checkout.html">Choose this card</button></body></html>`,
'checkout.html':`<!doctype html><html><head><style>body{margin:0;font:17px/1.5 system-ui;background:#f3f7f4;padding:36px}h2{font-size:38px;margin:0 0 20px}label{display:block;margin-bottom:12px}input{display:block;height:44px;width:300px;border:1px solid #bbb;border-radius:10px;padding:0 12px;font:inherit}.tall{height:700px;background:#e7eeea;margin-top:20px}</style></head><body><h2>Who is it for?</h2><label>Name<input value="Maya"></label><div class="tall"></div></body></html>`};
export const design=JSON.stringify({frames:[{id:'page',name:'Page',file:'page.html',x:0,y:0,width:1000,height:640},{id:'phone',name:'Phone',file:'phone.html',x:1080,y:0,width:390,height:640},{id:'checkout',name:'Checkout',file:'checkout.html',x:0,y:760,width:640}],
notes:[{id:'n1',x:760,y:800,width:250,height:190,text:'Ask Maya for a real photo of the blue kettle'}],
dials:[{id:'accent',name:'Accent',kind:'color',options:['#12443f','#1e3a6e','#5a2145','#8e2d22'],value:'#12443f'},{id:'round',name:'Roundness',kind:'range',min:0,max:36,unit:'px',value:14},{id:'tilt',name:'Tilt',kind:'range',min:0,max:12,unit:'deg',value:4},{id:'card',name:'Show the gift card',kind:'switch',value:true}]});
