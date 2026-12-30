// Four slides, for the tests.
export const slides = {
'start.html': `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<style>
body { margin: 0; width: 1280px; height: 720px; position: relative; overflow: hidden; background: #F4F6F3; color: #14201E; font: 34px/1.35 system-ui, sans-serif; }
h1 { position: absolute; left: 80px; top: 72px; width: 900px; margin: 0; font-size: 68px; line-height: 1; letter-spacing: -.02em; }
</style>
</head>
<body style="background: #12443F; color: #F4F6F3">
<h1 style="top: 420px; width: 700px; font-size: 104px">Winter at the kettle shop</h1>
<svg viewBox="0 0 200 140" style="position: absolute; right: 90px; top: 120px; width: 480px" aria-hidden="true"><path d="M40 120h110l12-60a60 50 0 0 0-134 0z" fill="#F2B632"/><circle cx="95" cy="20" r="9" fill="#F2B632"/></svg>
</body>
</html>
`,
'sold.html': `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<style>
body { margin: 0; width: 1280px; height: 720px; position: relative; overflow: hidden; background: #F4F6F3; color: #14201E; font: 34px/1.35 system-ui, sans-serif; }
h1 { position: absolute; left: 80px; top: 72px; width: 900px; margin: 0; font-size: 68px; line-height: 1; letter-spacing: -.02em; }
.bars { position: absolute; left: 80px; bottom: 120px; display: flex; align-items: flex-end; gap: 40px; }
.bars i { width: 180px; background: #12443F; }
.names { position: absolute; left: 80px; bottom: 56px; display: flex; gap: 40px; }
.names span { width: 180px; }
</style>
</head>
<body>
<h1>Three kettles sold out</h1>
<div class="bars" data-name="Bars"><i style="height: 340px"></i><i style="height: 270px"></i><i style="height: 240px"></i><i style="height: 120px; background: #B9C7C2"></i><i style="height: 76px; background: #B9C7C2"></i></div>
<div class="names"><span>Blue</span><span>Moss</span><span>Sand</span><span>White</span><span>Black</span></div>
</body>
</html>
`,
'prices.html': `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<style>
body { margin: 0; width: 1280px; height: 720px; position: relative; overflow: hidden; background: #F4F6F3; color: #14201E; font: 34px/1.35 system-ui, sans-serif; }
h1 { position: absolute; left: 80px; top: 72px; width: 900px; margin: 0; font-size: 68px; line-height: 1; letter-spacing: -.02em; }
</style>
</head>
<body style="background: #F2B632">
<h1 style="top: 200px; width: 1100px; font-size: 122px">Prices drop on 10 January</h1>
</body>
</html>
`,
'who.html': `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<style>
body { margin: 0; width: 1280px; height: 720px; position: relative; overflow: hidden; background: #F4F6F3; color: #14201E; font: 34px/1.35 system-ui, sans-serif; }
h1 { position: absolute; left: 80px; top: 72px; width: 900px; margin: 0; font-size: 68px; line-height: 1; letter-spacing: -.02em; }
dl { position: absolute; left: 80px; top: 250px; margin: 0; display: grid; grid-template-columns: 260px 1fr; gap: 36px 0; }
dt { font-weight: 600; }
dd { margin: 0; }
</style>
</head>
<body>
<h1>Who does what</h1>
<dl><dt>Maya</dt><dd>Photos of the blue kettle</dd><dt>Jon</dt><dd>Prices, online and in the shop</dd><dt>Ana</dt><dd>The newsletter</dd></dl>
</body>
</html>
`,
};
export const deck = JSON.stringify({ slides: true, frames: [{ id: 'start', name: 'Start', file: 'start.html' }, { id: 'sold', name: 'Sold out', file: 'sold.html' }, { id: 'prices', name: 'Prices', file: 'prices.html' }, { id: 'who', name: 'Who', file: 'who.html' }] });
