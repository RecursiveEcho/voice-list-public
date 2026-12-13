// 仅缓存应用外壳。语音、清单与登录请求始终直达服务。
const cacheName='voice-shell-1'
const shell=['./','style.css','app.js','icon.svg','manifest.webmanifest','icon-192.png','icon-512.png']
self.addEventListener('install', e=>e.waitUntil(caches.open(cacheName).then(c=>c.addAll(shell)).then(()=>self.skipWaiting())))
self.addEventListener('activate',e=>e.waitUntil(self.clients.claim()))
self.addEventListener('fetch', e=>{
  if (!shell.some(path=>new URL(path,self.registration.scope).href===e.request.url)) return
  e.respondWith(fetch(e.request).then(async res=>{
    if (res.ok) await (await caches.open(cacheName)).put(e.request,res.clone())
    return res
  }).catch(()=>caches.match(e.request)))
})
