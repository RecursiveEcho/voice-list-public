import hashlib
import os
import unittest
from uuid import uuid4

from aiohttp.test_utils import AioHTTPTestCase

from server import create


class TestVoiceList(AioHTTPTestCase):
    async def get_application(self):
        os.environ.update(SESSION_SECRET='test-session',OWNER_HASH=hashlib.sha256(b'owner').hexdigest(),
                          ORIGIN='https://example.test')
        self.texts = []
        async def extract(text):
            self.texts.append(text)
            return [self.one, dict(title="取快递", due=None, urgent=False)]
        self.one = dict(title="交报告",due='2026-12-14T09:00',urgent=True)
        self.request_headers = {'X-Voice-List':'1'}
        self.url = '/api/capture/' + str(uuid4())
        return create(':memory:', None, extract)

    async def auth(self, code='owner'):
        r = await self.client.post('/api/login',data=code,headers=self.request_headers)
        self.assertEqual(r.status,200)
        c = r.cookies['voice_session']
        self.assertTrue(c['httponly'] and c['secure'] and c['samesite']=='Strict')
        return {**self.request_headers, 'Cookie':'voice_session='+c.value}

    async def test_no_access(self):
        for method, url in [('GET','/api/tasks'), ('PATCH','/api/tasks/1'), ('DELETE','/api/tasks/1'),
                            ('POST',self.url), ('POST','/api/pair')]:
            r = await self.client.request(method,url,headers=self.request_headers)
            self.assertEqual(r.status,401)
        self.assertEqual((await self.client.get('/.env')).status,404)
        self.assertEqual((await self.client.post('/api/login',data='owner')).status,403)
        self.assertFalse(self.texts)

    async def test_device_code(self):
        r = await self.client.post('/api/pair',headers=await self.auth())
        data=await r.json()
        self.assertTrue(data["image"].startswith("data:image/png;"))
        await self.auth(data['code'])
        r = await self.client.post('/api/login',headers=self.request_headers,data=data['code'])
        self.assertEqual(r.status,401)

    async def test_android_download(self):
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from unittest.mock import patch
        with TemporaryDirectory() as tmp, patch("server.ROOT", Path(tmp)):
            (Path(tmp)/"suikouji.apk").write_bytes(b"test-apk")
            self.assertEqual((await self.client.get("/install/bad/suikouji.apk")).status,404)
            data = await (await self.client.post('/api/pair?install=android',headers=await self.auth())).json()
            url = "/install/" + self.app["access"]["download"] + "/suikouji.apk"
            self.assertEqual(await (await self.client.get(url)).read(), b"test-apk")
            self.assertEqual((await self.client.get("/install/bad/suikouji.apk")).status,404)
            await self.auth(data["code"])
            self.assertEqual((await self.client.get(url)).status,404)

    async def test_wrong_code(self):
        for i in range(9):
            r = await self.client.post('/api/login',headers=self.request_headers,data='wrong')
        self.assertEqual(r.status,429)

    async def test_save_once_and_sync(self):
        a,b=await self.auth(),await self.auth()
        for _ in range(2):
            r=await self.client.post(self.url,headers=a,data='交报告，取快递')
            self.assertEqual(await r.json(),{'count':2})
        self.assertEqual(len(self.texts),1)
        r=await self.client.get('/api/tasks', headers=b)
        tasks=(await r.json())["items"]
        self.assertEqual([t['title'] for t in tasks],['交报告','取快递'])
        self.assertIsNone(tasks[1]['due'])
        old={**a,'If-None-Match':r.headers['ETag']}
        self.assertEqual((await self.client.get('/api/tasks',headers=old)).status,304)
        url='/api/tasks/'+str(tasks[0]['id'])
        change={'done':True,'updated':0}
        self.assertEqual((await self.client.patch(url,headers=b,json=change)).status,200)
        self.assertEqual((await self.client.patch(url,headers=a,json=change)).status,409)
        r=await self.client.get('/api/tasks',headers=old)
        self.assertEqual((await r.json())["items"][0]['done'],1)
        edit=dict(self.one, title='交新报告',due='2026-12-16',updated=1)
        self.assertEqual((await self.client.patch(url,headers=a,json=edit)).status,200)
        self.assertEqual((await self.client.delete(url+'?updated=1',headers=b)).status,409)
        self.assertEqual((await self.client.delete(url+'?updated=2',headers=b)).status,200)
        self.assertEqual(len((await (await self.client.get('/api/tasks',headers=a)).json())["items"]),1)

    async def test_date(self):
        a=await self.auth()
        for d,status in [('2026-02-30',400),('2026-12-14',200)]:
            r=await self.client.post(self.url,headers=a,json=dict(self.one,due=d))
            self.assertEqual(r.status,status)

    async def test_full_failure_preserves_text(self):
        async def down(text):
            raise RuntimeError('unavailable')
        self.app._state["extract"]=down
        a=await self.auth()
        r=await self.client.post(self.url,headers=a,data='交作业')
        self.assertEqual(r.status,503)
        self.assertEqual((await r.json())['text'],'交作业')
        first = await (await self.client.get('/api/tasks',headers=a)).json()
        self.assertEqual(first["items"],[])
        self.assertEqual(first["drafts"][0]["text"],"交作业")
        self.assertFalse(first["drafts"][0]["working"])
        self.assertEqual((await self.client.post(self.url,headers=a,json=self.one)).status,200)
        saved = await (await self.client.get('/api/tasks',headers=a)).json()
        self.assertFalse(saved["drafts"])
        self.assertEqual(len(saved["items"]),1)

    async def test_receipt_while_processing(self):
        import asyncio
        received=asyncio.Event()
        finish=asyncio.Event()
        async def slow(text):
            received.set()
            await finish.wait()
            return [self.one]
        self.app._state["extract"]=slow
        a=await self.auth()
        request=asyncio.ensure_future(self.client.post(self.url,headers=a,data="交报告"))
        await asyncio.wait_for(received.wait(),2)
        state=await (await self.client.get('/api/tasks',headers=a)).json()
        self.assertTrue(state["drafts"][0]["working"])
        self.assertEqual(state["drafts"][0]["text"],"交报告")
        finish.set()
        self.assertEqual((await request).status,200)
        state=await (await self.client.get('/api/tasks',headers=a)).json()
        self.assertFalse(state["drafts"])
        self.assertEqual(len(state["items"]),1)

    async def test_pair_receipt(self):
        owner, other = await self.auth(), await self.auth()
        self.assertNotEqual(owner["Cookie"],other["Cookie"])
        async def issue():
            data = await (await self.client.post("/api/pair?install=android",headers=owner)).json()
            return data["code"], data["receipt"]
        async def status(receipt, session):
            r = await self.client.get("/api/pair-status",headers={**session,"X-Voice-Receipt":receipt})
            return await r.json()
        code,receipt = await issue()
        self.assertEqual((await self.client.get('/api/pair-status')).status,401)
        self.assertEqual(await status(receipt,other),{"status":"expired"})
        self.assertEqual(await status(receipt,owner),{"status":"pending"})
        await self.client.post('/api/login',headers=self.request_headers,data='wrong')
        self.assertEqual(await status(receipt,owner),{"status":"pending"})
        code,current = await issue()
        self.assertEqual(await status(receipt,owner),{"status":"expired"})
        await self.auth(code)
        self.assertEqual(await status(current,owner),{"status":"paired"})
        self.assertEqual(await status(current,other),{"status":"expired"})
        self.app['access']['paired_until']=0
        self.assertEqual(await status(current,owner),{"status":"expired"})
        code,expired=await issue()
        self.app['access']['until']=0
        self.assertEqual(await status(expired,owner),{"status":"expired"})

    async def test_existing_devices_and_explicit_invitation(self):
        mac={**await self.auth(),'X-Voice-Mac':'MacBook%20Pro'}
        ua='Mozilla/5.0 (Linux; Android 16; V2222A Build/TEST; wv) Suikouji/3'
        phone={**await self.auth(),'User-Agent':ua}
        async def sync(headers):
            return await self.client.get('/api/tasks',headers=headers)
        first=await sync(mac)
        self.assertEqual((await first.json())['devices'],{'mac':'MacBook Pro'})
        invitation=await (await self.client.post('/api/pair',headers=mac)).json()
        await sync(phone)
        second=await sync({**mac,'If-None-Match':first.headers['ETag']})
        self.assertEqual((await second.json())['devices'],{'mac':'MacBook Pro','android':'V2222A'})
        self.assertEqual((await sync({**phone,'If-None-Match':second.headers['ETag']})).status,304)
        self.assertEqual(self.app['access']['code'],invitation['code'])
        await self.auth(invitation['code'])
        self.app['access']['paired_until']=0
        native={**phone,'X-Voice-Android':'vivo%20V2222A'}
        await sync(native)
        await sync(phone)
        self.assertEqual((await (await sync(mac)).json())['devices']['android'],'vivo V2222A')
        for name in ('V2183A','vivo%20V2183A'):
            await sync({**phone,'X-Voice-Android':name})
            self.assertEqual((await (await sync(mac)).json())['devices']['android'],'vivo X80（V2183A）')
        await self.client.post('/api/logout',headers=phone)
        self.assertNotIn('android',(await (await sync(mac)).json())['devices'])

    async def test_device_expiry_and_reduced_ua(self):
        mac={**await self.auth(),'X-Voice-Mac':'MacBook%20Pro'}
        phone={**await self.auth(),'User-Agent':'Mozilla/5.0 (Linux; Android 16; K; wv) Suikouji/3'}
        await self.client.get('/api/tasks',headers=phone)
        res=await self.client.get('/api/tasks',headers=mac)
        self.assertEqual((await res.json())['devices'],{'mac':'MacBook Pro','android':''})
        db=self.app['db']
        with db:
            db.execute("UPDATE devices SET expires=0 WHERE kind='android'")
        res=await self.client.get('/api/tasks',headers=mac)
        self.assertEqual((await res.json())['devices'],{'mac':'MacBook Pro'})

    async def test_update_independent_of_pairing(self):
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from unittest.mock import patch
        from urllib.parse import urlparse
        self.assertEqual((await self.client.post('/api/update',headers=self.request_headers)).status,401)
        owner=await self.auth()
        pair=await (await self.client.post('/api/pair',headers=owner)).json()
        link=await (await self.client.post('/api/update',headers=owner)).json()
        path=urlparse(link['url']).path.removeprefix('/voice-list')
        with TemporaryDirectory() as tmp, patch('server.ROOT',Path(tmp)):
            (Path(tmp)/'suikouji.apk').write_bytes(b'signed')
            r=await self.client.get(path)
            self.assertEqual(await r.read(),b'signed')
            self.assertEqual((await self.client.get(path.replace('/update/','/update/0'))).status,404)
            with patch('server.time.time',return_value=20000000000):
                self.assertEqual((await self.client.get(path)).status,404)
        await self.auth(pair['code'])

    async def test_existing_session_and_web_update(self):
        from server import sign
        import time
        expiry=str(int(time.time())+200)
        old={'Cookie':'voice_session='+expiry+'.'+sign(self.app['secret'],expiry)}
        r=await self.client.get('/api/tasks',headers=old)
        self.assertEqual(r.status,200)
        build=r.headers['X-Voice-Build']
        self.assertIn('data-build="'+build+'"',await (await self.client.get('/')).text())
        cached=await self.client.get('/api/tasks',headers={**old,'If-None-Match':r.headers['ETag']})
        self.assertEqual(cached.status,304)
        self.assertEqual(cached.headers['X-Voice-Build'],build)
