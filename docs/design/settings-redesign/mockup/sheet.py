import demos
D=demos.D
h='<!doctype html><meta charset=utf-8><link href="https://fonts.googleapis.com/css2?family=Newsreader:ital,wght@1,700&family=Nunito:wght@500;600;700;800&display=swap" rel="stylesheet"><style>'+demos.CSS+'\n'.join(demos.KF)+'body{margin:0;background:#F7F5EF;display:grid;grid-template-columns:repeat(6,1fr);gap:8px;padding:8px;font:11px Inter}body.dk{background:#141413;color:#eee;--paper:#141413;--card:#1D1D1B;--ink:#F2F0E8;--ink2:#A8A59C;--ln:#4D4B46;--accent:#FF6B6B;--sp:#A4553C;--bl:#3E619C;--ms:#3E6B4A;--im:#33322E;--link:#9DB5FF;--stage:#232220;--hl:#6b5a1c;--ad:#C99A3F;--pv:#5a574f}figure{margin:0;background:var(--stage,#EFECE3);border-radius:8px}</style>'
for k,d in D.items(): h+=f'<figure><figcaption>{k}</figcaption><svg class="d" viewBox="0 0 320 190">{demos.DEFS}{d["svg"]}</svg></figure>'
open('/tmp/aere-settings/sheet.html','w').write(h); print(len(D),len(h))
