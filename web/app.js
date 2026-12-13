'use strict'
const $ = selector => document.querySelector(selector)
const $$ = selector => document.querySelectorAll(selector)
const el = (tag, cls, text) => {
  const n = document.createElement(tag)
  if (cls) n.className = cls
  if (text !== undefined) n.textContent = text
  return n
}
function icon(id, cls = '') {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
  const use = document.createElementNS(svg.namespaceURI, 'use')
  use.setAttribute('href', '#' + id)
  svg.append(use)
  svg.setAttribute('aria-hidden','true')
  if (cls) svg.setAttribute('class',cls)
  return svg
}
const today = () => new Intl.DateTimeFormat('sv-SE', {timeZone:'Asia/Shanghai'}).format(new Date())
const dateLabel = (date,options) => new Date(date+'T12:00:00+08:00').toLocaleDateString('zh-CN',{timeZone:'Asia/Shanghai',...options})
let items = [], drafts = [], draftId, tab = 'todo', etag = '', day = today(), connected = false, loading, noticeTimer
let androidModel=''
window.voiceAndroidModel=model=>{ androidModel=encodeURIComponent(model) }
function notice(message, duration = 4000) {
  clearTimeout(noticeTimer)
  $('#notice').textContent = message
  $('#notice').hidden = !message
  if (duration) noticeTimer = setTimeout(() => { $('#notice').hidden = true }, duration)
}
function showBoard(on) {
  connected = on
  $('#boot').hidden = true
  $('#gate').hidden = on
  $('#board').hidden = $('#connect').hidden = !on
  if (!on) {
    $('#updateApp').hidden=true
    showDevices({})
    $$('dialog[open]').forEach(d=>d.close())
    items = []
    drafts = []
    $('#drafts').replaceChildren()
    etag = ''
    $('#items').replaceChildren()
  }
}
async function api(path, method='GET', body, headers={}) {
  if (body && typeof body === 'object' && !(body instanceof Blob)) {
    headers['Content-Type'] = 'application/json'
    body = JSON.stringify(body)
  }
  headers['X-Voice-List'] = '1'
  if (path==='tasks' && androidModel) headers['X-Voice-Android']=androidModel
  const res = await fetch('api/'+path,{method,body,headers,cache:'no-store'})
  if (path==='tasks' && [200,304].includes(res.status)) {
    const version=res.headers.get('X-Voice-Build')
    nextBuild=version && version!==document.documentElement.dataset.build
  }
  if (res.status === 304) return null
  if (res.status === 401) showBoard(false)
  const data = await res.json()
  if (!res.ok) throw Object.assign(new Error(data.error),{status:res.status, text:data.text})
  if (path==='tasks') etag=res.headers.get('etag')
  return data
}
function errorText(e) { return e.status ? e.message : '网络连接中断，请检查网络后重试' }
async function refresh() {
  if (loading) return loading
  loading = (async()=>{
    try {
      const values = await api('tasks','GET',undefined,etag ? {'If-None-Match':etag} : {})
      if (values) {
        items=values.items
        drafts=values.drafts
        checkAndroid(values.android)
        showDevices(values.devices || {})
      }
      if (!connected) showBoard(true)
      if (values || today() !== day) draw()
      $('#status').textContent = '已同步'
      $('#status').className = ''
    } catch(e) {
      if (e.status===401) return
      $('#status').textContent = '同步中断'
      $('#status').className = 'offline'
      if (!connected) $('#boot').textContent='未连上清单，联网后会自动重试'
    } finally { loading = null }
  })()
  await loading
}
async function reload() {
  if (loading) await loading
  return refresh()
}
function groupName(t) {
  if (t.done) return '已完成'
  if (!t.due) return '待安排'
  const d=t.due.slice(0,10)
  return d===day ? '今天' : d<day ? '已过期' : '接下来'
}
let openRow, drag, mutations=0
function slideClosed(){
  if (!openRow) return
  openRow.classList.remove('revealed')
  openRow.querySelector('.delete-action').hidden=true
  openRow=null
}
function swipeRow(row, surface, remove){
  let suppress=false
  const width=80
  surface.onpointerdown=e=>{
    if (e.button!==0 || !e.isPrimary) return
    suppress=openRow===row
    drag={row,x:e.clientX,y:e.clientY,start:suppress?-width:0}
  }
  surface.onpointermove=e=>{
    if (drag?.row!==row || !e.isPrimary) return
    const dx=e.clientX-drag.x,dy=e.clientY-drag.y
    if (!drag.horizontal){
      if (Math.max(Math.abs(dx),Math.abs(dy))<9) return
      if (Math.abs(dx)<Math.abs(dy)*1.4) { drag=null; slideClosed(); return }
      drag.horizontal=true
      surface.setPointerCapture(e.pointerId)
      surface.classList.add('dragging')
      remove.hidden=false
      suppress=true
    }
    const offset=Math.min(0,Math.max(-width,drag.start+dx))
    surface.style.transform='translateX('+offset+'px)'
  }
  function finish(e){
    if (drag?.row!==row) return
    const reveal=e.type==='pointerup' && drag.horizontal && drag.start+e.clientX-drag.x < -width/2
    drag=null
    surface.classList.remove('dragging')
    surface.style.transform=''
    slideClosed()
    remove.hidden=!reveal
    if (reveal) {openRow=row; row.classList.add('revealed')}
  }
  surface.onpointercancel=surface.onpointerup=finish
  surface.addEventListener('click',e=>{
    if (suppress && e.detail!==0) { e.preventDefault(); e.stopPropagation() }
    suppress=false
  },true)
}
document.addEventListener('pointerdown',e=>{
  if (openRow && !openRow.contains(e.target)) slideClosed()
},true)
window.addEventListener('scroll',slideClosed,{passive:true})
document.addEventListener('keydown',e=>{ if (e.key==='Escape') slideClosed() })

const confirmBox=$('#confirmDelete')
function confirmRemoval(title, path, after, draft=false){
  const confirm=$('#confirmRemove'), warning=$('#deleteError')
  slideClosed()
  $('#deleteHeading').textContent=draft?'删除这段原文？':'删除这条任务？'
  $('#deleteTitle').textContent=title
  warning.textContent=''
  confirm.disabled=false
  confirm.onclick=async()=>{
    if (confirm.disabled) return
    confirm.disabled=true
    $('#keepTask').disabled=true
    mutations++
    try {
      await api(path,'DELETE')
      confirmBox.close()
      after()
      await reload()
      notice(draft?'原文已删除':'任务已删除')
    } catch(e) {
      warning.textContent=errorText(e)
      confirm.disabled=e.status===409
      await reload()
    } finally { mutations--; $('#keepTask').disabled=false }
  }
  confirmBox.showModal()
  $('#keepTask').focus()
}
confirmBox.oncancel=e=>{ if ($('#keepTask').disabled) e.preventDefault() }
$('#keepTask').onclick=()=>confirmBox.close()
confirmBox.onclick=e=>{
  if (e.target===confirmBox && !$('#keepTask').disabled) {
    const b=confirmBox.getBoundingClientRect()
    if (e.clientX<b.left || e.clientX>b.right || e.clientY<b.top || e.clientY>b.bottom) confirmBox.close()
  }
}
function removeTask(task){
  confirmRemoval(task.title,'tasks/'+task.id+'?updated='+task.updated,()=>{
    if ($('#edit').open) $('#edit').close()
  })
}

function editDraft(draft) {
  draftId=draft.id
  textBox.value=draft.text
  mode('writer')
  textBox.focus()
}
function drawDrafts() {
  const box=$('#drafts')
  box.replaceChildren()
  for (const draft of drafts) {
    const row=el('div','draft')
    const title=el('strong','',draft.working?'已收到，正在整理，可以先离开':'还没整理好，已保留原文')
    row.append(title,el('p','',draft.text))
    if (draft.working) row.id='working'
    else {
      const controls=el('div','row')
      const write=el('button','', '编辑并重试')
      const discard=el('button','danger','删除原文')
      write.onclick=()=>editDraft(draft)
      discard.onclick=()=>confirmRemoval(draft.text,'drafts/'+draft.id,()=>{
        if (draftId===draft.id) {draftId=undefined;textBox.value='';mode('rest')}
      },true)
      controls.append(write,discard)
      row.append(controls)
    }
    box.append(row)
  }
}
function draw() {
  slideClosed()
  drag=null
  drawDrafts()
  day=today()
  $('#today').textContent=dateLabel(day,{month:'long',day:'numeric',weekday:'long'})
  const groups=['已过期','今天','接下来','待安排','已完成']
  const counts = {todo:0,today:0,done:0}
  const lists=new Map(groups.map(g=>[g,[]]))
  for (const t of items) {
    const g=groupName(t)
    counts[t.done?'done':'todo']++
    if (g==='今天') counts.today++
    if ((tab==='today' && g==='今天') || (tab==='done' && t.done) || (tab==='todo' && !t.done)) lists.get(g).push(t)
  }
  for (const b of $$('[data-tab]')) {
    b.setAttribute('aria-pressed',b.dataset.tab===tab)
    b.querySelector('span').textContent=counts[b.dataset.tab]
  }
  const content=document.createDocumentFragment()
  for (const [g,entries] of lists) {
    if (!entries.length) continue
    const section=el('section','group'+(g==='已过期'?' late':''))
    const heading=el('h2','',g)
    heading.append(el('span','',entries.length))
    const list=el('div','list')
    if (g!=='已完成') entries.sort((a,b)=>b.urgent-a.urgent||(a.due||'').localeCompare(b.due||''))
    for (const t of entries) {
      const row=el('div',t.done?'task finished':'task')
      const mark=el('button','tick')
      mark.setAttribute('aria-label',(t.done?'恢复 ':'完成 ')+t.title)
      mark.setAttribute('aria-pressed',Boolean(t.done))
      mark.append(icon('check'))
      mark.onclick=async()=>{
        mark.disabled=true
        mark.setAttribute('aria-busy','true')
        mutations++
        try {
          await api('tasks/'+t.id,'PATCH',{done:!t.done,updated:t.updated})
          await reload()
          notice(t.done?'已恢复到待办':'已完成，可在「已完成」里恢复',2200)
        } catch(e) { notice(errorText(e)); await reload() }
        finally { mutations--; mark.disabled=false; mark.removeAttribute('aria-busy') }
      }
      const detail=el('button','details')
      detail.append(el('span','name',t.title))
      if (t.urgent) {
        const flag=icon('flag','flag')
        flag.removeAttribute('aria-hidden')
        flag.setAttribute('aria-label','重要')
        detail.append(flag)
      }
      if (t.due) {
        const [date,hour]=t.due.split('T')
        const label=date===day?'今天':dateLabel(date,{year:date.slice(0,4)!==day.slice(0,4)?'numeric':undefined,month:'short',day:'numeric'})
        const time=el('time')
        time.dateTime=t.due
        time.append(icon('date'), (g==='今天' && hour?'':label+' ')+(hour||''))
        detail.append(time)
      }
      detail.append(icon('arrow','chevron'))
      detail.onclick=()=>edit(t)
      detail.setAttribute('aria-label','编辑 '+t.title+(t.urgent?'，重要':'')+(t.due?'，'+t.due.replace('T',' '):''))
      const surface=el('div','task-face')
      surface.append(mark,detail)
      const remove=el('button','delete-action','删除')
      remove.hidden=true
      remove.setAttribute('aria-label','删除 '+t.title)
      remove.onclick=()=>removeTask(t)
      row.append(remove,surface)
      swipeRow(row,surface,remove)
      list.append(row)
    }
    if (tab==='todo') section.append(heading)
    section.append(list)
    content.append(section)
  }
  $('#items').replaceChildren(content)
  $('#empty').hidden=counts[tab]!==0 || drafts.length>0
  const empty={
    todo:counts.done?['待办都完成了','有新的安排，随时说一段。']:['说一段，记下好几件事','试试说「明早九点交报告，下午三点取快递，还有，抽空改一下简历。」'],
    today:['今天还没有安排','带有今天日期的待办会显示在这里。'],
    done:['还没有已完成的任务','点任务前的圆圈，就能把它移到这里。']
  }[tab]
  $('#empty h2').textContent=empty[0]
  $('#empty p').textContent=empty[1]
}
for (const b of $$('[data-tab]')) b.onclick=()=>{ tab=b.dataset.tab; draw() }
for (const b of $$('.close')) b.onclick=()=>b.closest('dialog').close()

function edit(task) {
  notice('')
  const d=$('#edit'), form=$('#editor'), remove=$('#remove'), alert=form.querySelector('p')
  const [date='',time='']=(task.due||'').split('T')
  $('#title').value=task.title
  $('#day').value=date
  $('#clock').value=time
  $('#urgent').checked=!!task.urgent
  alert.textContent=''
  remove.textContent='删除任务'
  $('#noDue').onclick=()=>{ $('#day').value=''; $('#clock').value='' }
  const save=form.querySelector('.primary')
  form.onsubmit=async ev=>{
    ev.preventDefault()
    if (save.disabled) return
    const day=$('#day').value, clock=$('#clock').value, title=$('#title').value.trim()
    if (!title) {alert.textContent='请输入任务内容';return}
    if (clock && !day) { alert.textContent='请选日期，或清除时间'; return }
    save.disabled=remove.disabled=true
    mutations++
    try {
      await api('tasks/'+task.id,'PATCH',{title,due:day ? day+(clock?'T'+clock:'') : null,
        urgent:$('#urgent').checked,updated:task.updated})
      d.close()
      await reload()
      notice('修改已保存',1800)
    } catch(e) { alert.textContent=errorText(e); await reload() }
    finally { save.disabled=remove.disabled=false; mutations-- }
  }
  remove.onclick=()=>removeTask(task)
  d.showModal()
  $('#title').blur()
  d.querySelector('.close').focus({preventScroll:true})
}

function mode(id) {
  for (const child of $('#dock').children) child.hidden=child.id!==id
}
for (const box of $$('.levels')) for (let i=0;i<13;i++) box.append(el('i'))
const textBox=$('#writer textarea')
let pending
async function submit(body, id=draftId||crypto.randomUUID()) {
  notice('')
  mode('busy')
  const audio = body instanceof Blob
  $('#stage').textContent=audio?'正在上传录音…':'正在整理待办…'
  const progress=setTimeout(()=>{ $('#stage').textContent='正在整理待办…'; refresh() },2000)
  try {
    const saved=await api('capture/'+id,'POST',body)
    pending=null
    draftId=undefined
    textBox.value=''
    tab='todo'
    mode('rest')
    await reload()
    draw()
    notice('已记下 '+saved.count+' 件事，点任务可以修改')
    window.scrollTo({top:0,behavior:'instant'})
  } catch(e) {
    if (e.text) {
      await reload()
      editDraft({id,text:e.text})
    } else if (e.status===422 || e.status===400) {
      mode(audio?'rest':'writer')
    } else {
      pending={body,id}
      mode('retry')
    }
    notice(errorText(e),0)
  } finally { clearTimeout(progress) }
}
$('#resend').onclick=()=>submit(pending.body,pending.id)
$('#discard').onclick=()=>{ pending=null; draftId=undefined; textBox.value='';mode('rest'); notice('') }
$('#typeBtn').onclick=()=>{ mode('writer'); notice(''); textBox.focus() }
$('#cancelText').onclick=()=>{ if(draftId) textBox.value=''; draftId=undefined; mode('rest'); notice('') }
$('#writer').onsubmit=e=>{
  e.preventDefault()
  if (textBox.value.trim()) submit(textBox.value.trim())
}
$('#single').onclick=()=>{
  const title=textBox.value.trim()
  if (title.length>500) { notice('单条最多 500 字，请缩短或选择自动整理');return }
  if (title) submit({title,due:null,urgent:false})
}
$('#speak').onclick=async()=>{
  notice('')
  $('#speak').disabled=true
  let mic
  try {
    mic=await navigator.mediaDevices.getUserMedia({audio:true})
    const rec=new MediaRecorder(mic,{audioBitsPerSecond:48000})
    const chunks=[]
    let cancelled=false, timer
    const stop=cancel=>{
      cancelled=cancel
      if (rec.state==='recording') rec.stop()
      mic.getTracks().forEach(t=>t.stop())
    }
    rec.ondataavailable=e=>{ if (e.data.size) chunks.push(e.data) }
    rec.onstop=()=>{
      clearInterval(timer)
      mic.getTracks().forEach(t=>t.stop())
      if (cancelled) { mode('rest'); return }
      if (!chunks.length) { notice('没有录到声音，请再试一次'); mode('rest'); return }
      submit(new Blob(chunks,{type:rec.mimeType}))
    }
    $('#cancelRec').onclick=()=>stop(true)
    $('#finish').onclick=()=>stop(false)
    rec.start(1000)
    mode('recording')
    const started=Date.now()
    $('#duration').textContent='0:00'
    timer=setInterval(()=>{
      const seconds=Math.floor((Date.now()-started)/1000)
      $('#duration').textContent=Math.floor(seconds/60)+':'+String(seconds%60).padStart(2,'0')
      if (seconds>=90) stop(false)
      else if (seconds>=80) notice('还可录 '+(90-seconds)+' 秒，录满自动发送',1200)
    },400)
  } catch(e) {
    mic?.getTracks().forEach(t=>t.stop())
    notice(e.name==='NotAllowedError'?'请在浏览器里允许使用麦克风，也可以直接打字':'无法开始录音，请用系统浏览器打开，或点打字',0)
  } finally { $('#speak').disabled=false }
}
async function connect(code) {
  try {
    await api('login','POST',code)
    $('#loginError').textContent=''
    $('#code').value=''
    await refresh()
    if (connected && /^\d{8}$/.test(code)) notice('配对成功，清单已同步')
  } catch(e) { showBoard(false); $('#loginError').textContent=errorText(e) }
}
$('#login').onsubmit=e=>{e.preventDefault();connect($('#code').value.trim())}
let pairTimer, pairRound=0
const pairDialog=$('#pair')
let devices={}
function showDevices(next,justPaired=false) {
  devices=next
  const linked='android' in devices && 'mac' in devices
  $('#connect').classList.toggle('linked',linked)
  $('#connect span').textContent=linked?'已配对':'我的设备'
  $('#pairSuccess').hidden=!(linked || justPaired)
  $('#deviceHint').textContent=linked || justPaired ?
    '设备已共用一份清单。' : '已连接的另一台设备打开随口记后，型号会自动显示。'
  const list=$('#deviceList')
  list.replaceChildren()
  for (const [kind,label] of [['android','安卓手机'],['mac','Mac 电脑']]) {
    if (kind in devices) list.append(el('dt','',label),el('dd','',devices[kind] || '型号暂不可用'))
  }
  if ($('#invite').hidden) $('#refreshPin').textContent=linked || justPaired ? '连接其他设备' : '生成连接码'
}
function deviceSummary(justPaired=false) {
  $('#invite').hidden=true
  $('#deviceSummary').hidden=false
  $('#pairTitle').textContent='设备与配对'
  $('#qr').removeAttribute('src')
  $('#pin').textContent=''
  $('#valid').textContent=''
  showDevices(devices,justPaired)
}
pairDialog.onclose=()=>{
  clearTimeout(pairTimer)
  pairRound++
  deviceSummary()
}
async function pair() {
  const round=++pairRound
  clearTimeout(pairTimer)
  $('#refreshPin').disabled=true
  try {
    const data=await api('pair','POST')
    if (round!==pairRound) return
    $('#deviceSummary').hidden=true
    $('#invite').hidden=false
    $('#pairTitle').textContent='连接其他设备'
    $('#qr').hidden=$('#pin').hidden=false
    $('#pairHint').textContent='请在另一台设备扫码或输入下方连接码。'
    $('#valid').textContent='5 分钟内有效，只能使用一次'
    $('#refreshPin').textContent='刷新连接码'
    $('#qr').src=data.image
    $('#pin').textContent=data.code.slice(0,4)+' '+data.code.slice(4)
    async function poll(){
      if (!pairDialog.open || round!==pairRound) return
      try {
        const reply=await api('pair-status','GET',undefined,{'X-Voice-Receipt':data.receipt})
        if (!pairDialog.open || round!==pairRound) return
        if (reply.status==='pending') {pairTimer=setTimeout(poll,2000); return}
        if (reply.status==='paired') {
          deviceSummary(true)
          await reload()
          return
        }
        $('#qr').hidden=$('#pin').hidden=true
        $('#pin').textContent=''
        $('#qr').removeAttribute('src')
        $('#pairHint').textContent='连接码已失效。'
        $('#valid').textContent=''
        $('#refreshPin').textContent='刷新连接码'
      } catch(e){if (round===pairRound) $('#valid').textContent='暂时查不到连接状态，已登录的设备无需重连'}
    }
    pairTimer=setTimeout(poll,2000)
  } catch(e) {pairDialog.close(); notice(errorText(e))}
  finally {$('#refreshPin').disabled=false}
}
$('#connect').onclick=()=>{
  deviceSummary()
  pairDialog.showModal()
  refresh()
}
$('#refreshPin').onclick=pair
$('#logout').onclick=async()=>{
  try { await api('logout','POST'); location.reload() }
  catch(e) { $('#pair').close(); notice(errorText(e)) }
}
// The original Android shell has the default WebView UA; newer builds add the APK version.
const appCode=Number(navigator.userAgent.match(/Suikouji\/(\d+)/)?.[1] ||
  (/Android.*; wv\)/.test(navigator.userAgent)?1:0))
let latest, nextBuild, lastInput=Date.now(), requestedUpdate=false
for (const event of ['pointerdown','input','keydown','scroll']) {
  window.addEventListener(event,()=>{lastInput=Date.now()},{passive:true})
}
function checkPageUpdate(){
  if (!nextBuild || requestedUpdate || document.hidden || Date.now()-lastInput<3000 ||
      $('dialog[open]') || mutations || drag || openRow || pending || draftId ||
      $('#rest').hidden || $('#speak').disabled || loading ||
      drafts.some(d=>d.working)) return
  requestedUpdate=true
  // 取消打字后仍可继续写。仅在换版时把收起的文字带到下一页。
  sessionStorage.setItem('afterRelease',JSON.stringify({tab,scroll:scrollY,text:textBox.value}))
  location.reload()
}

const updateApp=$('#updateApp')
function checkAndroid(release){
  latest=release
  updateApp.hidden=!appCode
  updateApp.classList.toggle('available',release?.code>appCode)
  if (appCode>=3) updateApp.href='update/check'
}

const updateDialog=$('#updateDialog')
updateApp.onclick=async event=>{
  if ($('#rest').hidden || $('#speak').disabled || pending || mutations || textBox.value.trim()) {
    event.preventDefault()
    notice(textBox.value.trim() && !$('#rest').hidden ? '请先点「打字」处理未发送的内容，再检查更新' : '请先处理完正在记录的内容，再检查更新')
    return
  }
  if (appCode>=3) return
  event.preventDefault()
  $('#releaseName').textContent='检查更新'
  $('#releaseNotes').textContent=''
  $('#updateGuide').hidden=true
  $('#downloadApk').hidden=$('#copyLink').hidden=$('#manualLink').hidden=true
  $('#updateInfo').textContent='正在检查版本…'
  updateDialog.showModal()
  try {
    await refresh()
    if (!updateDialog.open) return
    if ($('#status').classList.contains('offline') || !latest) {
      $('#updateInfo').textContent='无法检查更新，请联网后重试'
      return
    }
    if (latest.code<=appCode) {
      $('#updateInfo').textContent='已是最新版本 · 随口记 '+latest.name
      return
    }
    $('#releaseName').textContent='更新到随口记 '+latest.name
    $('#releaseNotes').textContent=latest.notes
    $('#updateGuide').hidden=false
    $('#updateInfo').textContent='正在准备安装包…'
    const {url}=await api('update','POST')
    if (!updateDialog.open) return
    $('#manualLink').value=url
    $('#downloadApk').href=url
    $('#downloadApk').hidden=appCode===1
    $('#copyLink').hidden=appCode!==1
    $('#updateInfo').textContent=appCode===1 ?
      '首次升级请复制链接到手机浏览器下载。链接 5 分钟内有效。' :
      '将在手机浏览器中下载，打开安装包后确认更新。'
  } catch(e){ $('#updateInfo').textContent=errorText(e) }
}
$('#copyLink').onclick=async()=>{
  try {
    await navigator.clipboard.writeText($('#manualLink').value)
    $('#updateInfo').textContent='已复制，请粘贴到手机浏览器地址栏。'
  } catch {
    $('#manualLink').hidden=false
    $('#manualLink').select()
    $('#updateInfo').textContent='请长按复制下方链接，在手机浏览器打开。'
  }
}
updateDialog.onclose=()=>{
  $('#manualLink').value=''
  $('#downloadApk').removeAttribute('href')
}
$('#downloadApk').addEventListener('click',()=>setTimeout(()=>updateDialog.close(),250))

window.voiceBack=()=>{
  const d=$('dialog[open]:last-of-type') || Array.from($$('dialog[open]')).pop()
  if (d) {
    if(!mutations) d.close()
    return true
  }
  if(openRow) {slideClosed(); return true}
  return false
}

async function start() {
  const restore=JSON.parse(sessionStorage.getItem('afterRelease')||'null')
  if (restore) {
    sessionStorage.removeItem('afterRelease')
    tab=restore.tab
    textBox.value=restore.text || ''
  }
  const code=new URLSearchParams(location.hash.slice(1)).get('pair')
  if (location.hash) history.replaceState(null,'',location.pathname)
  if (code) await connect(code)
  else await refresh()
  if (restore) window.scrollTo(0,restore.scroll)
  async function sync(){
    if (document.hidden || (!connected && $('#boot').hidden)) return
    await refresh()
    checkPageUpdate()
  }
  window.voiceRefresh=sync
  setInterval(sync,3500)
  document.addEventListener('visibilitychange',sync)
  window.addEventListener('online',sync)
  if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js')
}
start()
