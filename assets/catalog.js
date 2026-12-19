// The index reads the illustrated chapters themselves, including collapsed rows.
(() => {
 'use strict'
 const { $, $$, t, tick, clamp, decode, reduced }=window.Phos
 const press=(button,on)=>button.setAttribute('aria-pressed',String(on))
 const active=button=>button.getAttribute('aria-pressed')==='true'
 const dialog=$('#find-tool'),field=$('#tool-input'),output=$('#tool-count'),list=$('#found')
 const tools=$$('[data-search]')
 const all=$('#read-all'),groups=$$('details.tool-list')
 function readingMode(){
  const expanded=groups.every(node=>node.open)
  all.setAttribute('aria-expanded',String(expanded))
  $('span',all).textContent=expanded?t('全部收起','Collapse all'):t('全部展开','Expand all')
 }
 all.onclick=()=>{
  const next=!groups.every(node=>node.open)
  groups.forEach(node=>node.open=next)
  readingMode()
 }
 groups.forEach(node=>node.addEventListener('toggle',readingMode))
 readingMode()
 const normalize=text=>text.normalize('NFKC').toLocaleLowerCase()
   .replace(/(\b(?:command|cmd)\b|⌘)\s*\+?\s*/g,'⌘').replace(/(\bshift\b|⇧)\s*\+?\s*/g,'⇧')
   .replace(/(\b(?:option|alt)\b|⌥)\s*\+?\s*/g,'⌥').replace(/(\b(?:control|ctrl)\b|⌃)\s*\+?\s*/g,'⌃').replace(/[’‘]/g,"'").replaceAll('×','x')
   .replace(/蒙板/g,'蒙版').replace(/[.\-_]/g,'').trim()
 const index=tools.map(el=>{
  const topic=el.closest('[data-book]'),h=$('h3',el),key=el.dataset.keys
  const name=h.textContent,note=$('p',el).textContent,group=topic.dataset.book
  const title=normalize(name+' '+el.dataset.search+' '+key)
  return {el,name,note,group,key,title,full:title+' '+normalize(note+' '+group)}
 })
 let hot=0,found=[]
 function mark(n){
  if(!found.length)return
  list.children[hot]?.classList.remove('chosen')
  hot=clamp(n,0,found.length-1)
  const focus=list.children[hot]
  focus.classList.add('chosen')
  focus.scrollIntoView({block:'nearest',inline:'nearest',behavior:'instant'})
 }
 function cameraResult(value){
  const raw=value.normalize('NFKC').trim().replace(/\s+/g,' ')
  if(!raw||raw.length>52||!/^[\p{L}\p{N} ._()\-]+$/u.test(raw))return null
  const general=/^(相机支持|查相机|机型|相机型号|机身型号|支持的相机|相机清单|camera list|camera model|camera support|supported cameras)$/i.test(raw)
  const counts=window.Phos.matchCameras?.(raw)
  if(!general&&!counts)return null
  const [a,b]=counts||[]
  return {
   route:'help.html#cameras'+(general?'':'/'+encodeURIComponent(raw)),
   group:t('相机与格式','Cameras & formats'),
   name:general?t('查询相机型号','Look up a camera'):t('查找机型 · ','Look up ')+raw,
   note:general?t('在 Apple RAW 和 LibRaw 清单中搜索机身型号。','Search the Apple RAW and LibRaw lists by camera model.'):
    t('Apple RAW 匹配 '+a+' 条，LibRaw 匹配 '+b+' 条。查看完整型号。','Matching entries in Apple RAW ('+a+') and LibRaw ('+b+'). See the full model names.')
  }
 }
 function search(){
  const q=normalize(field.value),words=q.split(/\s+/).filter(Boolean)
  found=index.filter(k=>words.every(word=>k.full.includes(word)))
  if(words.length){
   const score=r=>words.reduce((n,w)=>n+(normalize(r.name)===w||r.key.split(/\s+\/\s+/).some(k=>normalize(k)===w)?8:normalize(r.name).includes(w)?6:r.title.includes(w)?4:0),0)
   found.sort((a,b)=>score(b)-score(a))
  }
  const camera=cameraResult(field.value)
  if(camera)found.unshift(camera)
  const fragment=document.createDocumentFragment()
  for(const [i,r] of found.entries()){
   const item=document.createElement('button')
   item.type='button';item.dataset.idx=i
   const group=document.createElement('small'),name=document.createElement('strong'),desc=document.createElement('span')
   name.textContent=r.name;group.textContent=r.group;desc.textContent=r.note
   item.append(group,name,desc)
   if(r.key){
    const k=document.createElement('kbd')
    k.textContent=r.key;item.append(k)
   }
   fragment.append(item)
  }
  if(!found.length){
   const empty=document.createElement('p')
   empty.textContent=t('换个词试试，比如「曲线」「相机」或「水印」。','Try another term, such as “curves”, “camera” or “watermark”.')
   const link=document.createElement('a')
   link.textContent=t('前往帮助','Open help');link.href='help.html'
   empty.append(' ',link)
   fragment.append(empty)
  }
  output.value=camera?t(found.length+' 个结果',found.length+(found.length===1?' result':' results')):t(found.length+' 项功能',found.length+(found.length===1?' feature':' features'))
  list.replaceChildren(fragment);list.scrollTop=0;hot=0
  if(found.length)list.firstElementChild.classList.add('chosen')
 }
 function open(){
  if(document.querySelector('dialog[open]')||$('.mast.opened'))return
  field.value='';search();dialog.showModal()
  field.focus({preventScroll:true})
 }
 function reveal(el){
  const box=el.closest('details')
  if(box)box.open=true
  for(const row of tools)row.classList.toggle('referenced',row===el)
  el.focus({preventScroll:true})
  const rect=el.getBoundingClientRect()
  const offset=Math.min(innerHeight*.39,Math.max(145,(innerHeight-rect.height)*.43))
  const y=rect.top+scrollY-offset
  const far=Math.abs(y-scrollY)>innerHeight*2.6
  window.scrollTo({top:Math.max(0,y),behavior:reduced()||far?'instant':'smooth'})
  if(!reduced())el.animate([{opacity:.62},{opacity:1}],{duration:540,easing:'ease-out'})
 }
 function pick(i){
  const item=found[i]
  if(!item)return
  dialog.close()
  if(item.route){location.assign(item.route);return}
  goToArticle(item.el)
 }
 function goToArticle(el){
  if(location.hash!=='#'+el.id){
   try{history.pushState(null,'','#'+el.id);window.dispatchEvent(new Event('hashchange'))}
   catch{location.hash=el.id}
  }else reveal(el)
 }
 function deepLink(){
  const el=document.getElementById(location.hash.slice(1))
  if(el===dialog){if(!dialog.open)open();return}
  if(el?.hasAttribute('data-search'))reveal(el)
  else for(const row of tools)row.classList.remove('referenced')
 }
 $$('button.open-tools').forEach(b=>b.onclick=open)
 field.oninput=search
 for(const b of $$('.tool-examples button'))b.onclick=()=>{
  field.value=b.textContent;search();field.focus({preventScroll:true})
 }
 list.onclick=e=>{const b=e.target.closest('[data-idx]');if(b)pick(+b.dataset.idx)}
 list.addEventListener('focusin',e=>{if(e.target.matches('[data-idx]'))mark(+e.target.dataset.idx)})
 document.addEventListener('keydown',e=>{
  if(e.isComposing)return
  if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'&&!e.altKey){
   if(!dialog.open)open()
   if(dialog.open){e.preventDefault();field.focus();field.select()}
   return
  }
  if(!dialog.open)return
  if(['ArrowUp','ArrowDown'].includes(e.key)){
   e.preventDefault()
   field.focus({preventScroll:true})
   mark(hot+(e.key==='ArrowDown'?1:-1))
  }
  if(e.key==='Enter'&&e.target===field){e.preventDefault();pick(hot)}
 })
 window.addEventListener('hashchange',deepLink)
 if(location.hash){
  const target=document.getElementById(location.hash.slice(1))
  if(target?.closest('details'))target.closest('details').open=true
  window.addEventListener('load',tick(deepLink),{once:true})
 }
 // Every frame has a localized full-size counterpart for the existing viewer.
 for(const stack of $$('.proof-stack')){
  const full=$('.editor-photo',stack),img=$('img',full),buttons=$$('[data-exhibit]',stack)
  let key=0
  for(const [i,b] of buttons.entries()){
   b.addEventListener('pointerenter',()=>{
    if(!active(b)&&!navigator.connection?.saveData)decode(b.dataset.small).catch(()=>{})
   },{once:true})
   b.onclick=async()=>{
    const token=++key
    if(active(b)){full.removeAttribute('aria-busy');return}
    const {small,exhibit,label}=b.dataset
    full.setAttribute('aria-busy','true')
    try{await decode(full.clientWidth*devicePixelRatio<1080?small:exhibit)}catch{if(key===token)full.removeAttribute('aria-busy');return}
    if(token!==key)return
    $('.retiring',full)?.remove()
    if(!reduced()){
     const old=img.cloneNode(false)
     old.className='retiring';old.alt='';old.setAttribute('aria-hidden','true')
     img.after(old)
     const a=old.animate([{opacity:1},{opacity:0}],{duration:400,easing:'cubic-bezier(.33,.1,.23,1)',fill:'forwards'})
     a.onfinish=a.oncancel=()=>old.remove()
     setTimeout(()=>old.remove(),610)
    }
    img.srcset=small+' 1080w, '+exhibit+' 2400w';img.src=small;img.alt=label
    full.dataset.viewer=exhibit
    full.setAttribute('aria-label',t('放大','Enlarge ')+label)
    full.removeAttribute('aria-busy')
    buttons.forEach(v=>press(v,b===v))
   }
   b.onkeydown=e=>{
    const count=buttons.length
    const to=e.key==='ArrowLeft'?(i+count-1)%count:e.key==='ArrowRight'?(i+1)%count:e.key==='Home'?0:e.key==='End'?count-1:null
    if(to===null)return
    e.preventDefault()
    buttons[to].focus({preventScroll:true});buttons[to].click()
   }
  }
 }


 // Link a control in a real capture to its corresponding entry, in both
 // directions. No visible extra buttons in the normal reading flow.
 const plates=JSON.parse($('#plates').textContent),viewer=$('#viewer'),status=$('.guide-status')
 const current=$('.guide-index b'),note=$('.guide-note'),back=$('.guide-read')
 const number=n=>String(n).padStart(2,'0')
 const article=i=>document.getElementById(plates[i].tool)
 let visible=0,pending=0,turnToken=0
 $('.guide-total').textContent=number(plates.length)
 function showPlate(i,detail=false){
  const plate=plates[i]
  if(!plate)return
  turnToken++;visible=pending=i
  viewer.removeAttribute('aria-busy')
  note.textContent=plate.note
  current.textContent=number(i+1)
  back.setAttribute('aria-label',back.textContent+' · '+$('h3',article(i)).textContent)
  Phos.view(plate.src,plate.name,{rect:plate.rect,detail,turn})
  status.textContent=number(i+1)+' / '+plates.length+' · '+plate.name+' · '+plate.note
 }
 async function turn(direction){
  pending=(pending+direction+plates.length)%plates.length
  const n=pending,token=++turnToken
  viewer.setAttribute('aria-busy','true')
  try{await decode(plates[n].src)}
  catch{
   if(token===turnToken){
    viewer.removeAttribute('aria-busy')
    status.textContent=t('界面载入失败，请重试。','Could not load the screenshot. Try again.')
    pending=visible
   }
   return
  }
  if(token===turnToken&&viewer.open&&!viewer.classList.contains('closing'))showPlate(n,viewer.classList.contains('inspecting'))
 }
 for(const b of $$('[data-turn]'))b.onclick=()=>turn(+b.dataset.turn)
 for(const b of $$('.proof-stack [data-viewer]')){
  b.setAttribute('aria-haspopup','dialog')
  b.onclick=()=>showPlate(plates.findIndex(p=>p.src===b.dataset.viewer))
 }
 back.onclick=()=>{
  const row=article(visible)
  viewer.close()
  goToArticle(row)
 }
 viewer.addEventListener('close',()=>{turnToken++;viewer.removeAttribute('aria-busy')})
 for(const [i,plate] of plates.entries()){
  const row=article(i)
  if($('.inspect-plate',row))continue
  const b=$('#read-plate').content.firstElementChild.cloneNode(true)
  b.onclick=()=>showPlate(plates[visible].tool===plate.tool?visible:i,true)
  row.append(b)
 }

 // Keep ratings disposable. Dimming gives the same spatial reference at every
 // threshold, and the user can promote a dimmed frame without clearing filters.
 const slides=$$('.negative'),minimum=$$('[data-rating]'),only=$('[data-picked-only]')
 const originals=slides.map(el=>[Number(el.dataset.stars),active($('.take-frame',el))])
 let threshold=0
 function apply(){
  let count=0
  for(const el of slides){
   const stars=Number(el.dataset.stars),rating=$('.stars',el)
   const pass=stars>=threshold&&(!active(only)||active($('.take-frame',el)))
   if(pass)count++
   el.classList.toggle('dimmed',!pass)
   rating.setAttribute('aria-valuenow',String(stars))
   rating.setAttribute('aria-valuetext',stars+t(' 星',stars===1?' star':' stars'))
   for(const mark of $$('[data-n]',rating))mark.classList.toggle('lit',+mark.dataset.n<=stars)
  }
  minimum.forEach(b=>press(b,+b.dataset.rating===threshold))
  $('#matches').value=count+' / '+slides.length
 }
 for(const button of minimum)button.onclick=()=>{threshold=+button.dataset.rating;apply()}
 only.onclick=()=>{press(only,!active(only));apply()}
 for(const el of slides){
  const pick=$('.take-frame',el),rating=$('.stars',el)
  pick.onclick=()=>{press(pick,!active(pick));apply()}
  rating.onclick=e=>{
   const k=e.target.closest('[data-n]')
   if(!k)return
   el.dataset.stars=el.dataset.stars===k.dataset.n?'0':k.dataset.n
   apply()
  }
  rating.onkeydown=e=>{
   const old=+el.dataset.stars
   const n={ArrowLeft:old-1,ArrowDown:old-1,ArrowRight:old+1,ArrowUp:old+1,Home:0,End:5}[e.key]
   if(n===undefined&&!/^[0-5]$/.test(e.key))return
   e.preventDefault()
   el.dataset.stars=String(clamp(n??+e.key,0,5));apply()
  }
 }
 $('[data-reset-selection]').onclick=()=>{
  threshold=0;press(only,false)
  slides.forEach((el,i)=>{el.dataset.stars=originals[i][0];press($('.take-frame',el),originals[i][1])})
  apply()
 }

 apply()

 // The two orientations are actual segments of one continuous, half-speed Mac
 // capture. Stop only after the dock has come to rest on its new edge.
 const movie=$('#dock-film'),dock=$('.dock-picture'),still=$('.dock-still')
 const play=$('.dock-play'),seek=$('.dock-seek'),choices=$$('[data-dock]')
 const theatre=$('#dock-large'),figure=$('#design'),enlarge=$('.dock-open')
 const spacer=document.createElement('div')
 spacer.className='on-mac dock-spacer'
 spacer.setAttribute('aria-hidden','true')
 const cuts=[[4.49,6.24],[1.07,2.82]]
 let target=null,ticket=0,raf=0,waiting=null,held=null,settled=false,watchdog=0
 // WebKit can release the video surface between two seeks, or when its window
 // is covered. Keep the last complete frame on the page while the next decodes.
 // Keep the same media clock and controls when enlarging the recording.
 const frame=document.createElement('canvas')
 frame.className='dock-frame'
 frame.hidden=true
 frame.setAttribute('aria-hidden','true')
 dock.append(frame)
 const pen=frame.getContext('2d')
 let sampled=-1
 function cover(i){
  const src=i?still.dataset.portrait:movie.getAttribute("poster")
  still.loading='eager'
  if(still.getAttribute('src')!==src)still.src=src
  still.hidden=false
  sampled=-1
 }
 function renderFrame(now){
  if(settled||movie.seeking||waiting!==null||movie.readyState<2||!movie.videoWidth)return
  // During the first seek the decoded surface can lag the time counter.
  // Both cuts begin with a stationary photograph.
  if(!movie.paused&&target!==null&&now<cuts[target][0]+.10)return
  const sample=Math.floor(now*30+.001)
  if(sample===sampled)return
  if(!pen){still.hidden=true;return}
  try{
   const w=Math.min(movie.videoWidth,Math.ceil(movie.clientWidth*devicePixelRatio))
   if(!w)return
   if(frame.width!==w||!frame.hasAttribute('height')){
    frame.width=w;frame.height=Math.round(w*movie.videoHeight/movie.videoWidth)
   }
   pen.drawImage(movie,0,0,frame.width,frame.height)
   frame.hidden=false
   still.hidden=true
   sampled=sample
  }catch{
   // The video element remains available if a browser cannot copy a frame.
   frame.hidden=true;still.hidden=true
  }
 }
 movie.controls=false
 function lights(mode){
  for(const [i,b] of choices.entries())if(active(b)!==(i===mode))press(b,i===mode)
 }
 function timeLabel(sec){
  seek.value=sec
  seek.style.setProperty('--time',100*clamp(sec/Number(seek.max))+'%')
  const label=sec.toFixed(1)+t(' 秒',' seconds')
  if(seek.getAttribute('aria-valuetext')!==label)seek.setAttribute('aria-valuetext',label)
 }
 function deck(){
  const running=!movie.paused&&!movie.ended
  play.setAttribute('aria-label',running?t('暂停实录','Pause recording'):movie.ended?t('重播实录','Replay recording'):t('播放实录','Play recording'))
  play.classList.toggle('running',running)
 }
 function paintDock(){
  cancelAnimationFrame(raf);raf=0
  if(held!==null)return
  let now=waiting??movie.currentTime
  if(target!==null&&now>=cuts[target][1]&&!movie.seeking){
   const end=target
   clearTimeout(watchdog);target=null;movie.pause()
   // timeupdate may arrive later than rAF in a background window.
   if(now>cuts[end][1]+.06)now=movie.currentTime=cuts[end][1]
   settled=true;cover(end)
  }else if(movie.ended){clearTimeout(watchdog);settled=true;cover(0)}
  else renderFrame(now)
  timeLabel(now)
  lights(target??(now>=1.28&&now<4.68?1:0))
  if(!movie.paused&&!movie.ended)raf=requestAnimationFrame(paintDock)
 }
 function seekDock(time){
  held=null;settled=false;sampled=-1
  if(frame.hidden&&still.hidden)cover(active(choices[1])?1:0)
  if(movie.readyState<1){
   waiting=time
   if(movie.networkState===movie.NETWORK_EMPTY||movie.networkState===movie.NETWORK_IDLE)movie.load()
  }else{waiting=null;movie.currentTime=time}
  paintDock()
 }
 function hold(i){
  // Respect reduced motion and use the recorded still if playback is denied.
  clearTimeout(watchdog);movie.pause();target=null;waiting=null;held=i
  cover(i)
  lights(i);timeLabel(i?cuts[1][1]:0);deck()
 }
 // WebKit can report playback with a pending play() and a stationary clock.
 // Compare media time, excluding the jump to the requested in-point.
 function playRecording(token,mode){
  const obsolete=()=>token!==ticket||movie.ended||held!==null||target!==mode
  function stalled(){
   if(obsolete())return
   ticket++
   if(mode!==null){hold(mode);return}
   waiting=null;movie.pause()
   if(frame.hidden&&still.hidden)cover(active(choices[1])?1:0)
   deck()
  }
  function watch(time){
   clearTimeout(watchdog)
   watchdog=setTimeout(()=>{
    if(obsolete())return
    if(movie.currentTime>time+.04)watch(movie.currentTime)
    else stalled()
   },1150)
  }
  watch(waiting??movie.currentTime)
  movie.play().catch(stalled)
 }
 function start(mode=null){
  const token=++ticket,previous=held??(active(choices[1])?1:0)
  target=mode;settled=false
  if(frame.hidden&&still.hidden)cover(previous)
  if(mode!==null){
   if(reduced()){hold(mode);return}
   seekDock(cuts[mode][0])
  }else if(held!==null)seekDock(held?cuts[1][1]:0)
  else if(movie.ended||movie.duration-movie.currentTime<.13)seekDock(0)
  playRecording(token,mode)
 }
 function pause(){
  clearTimeout(watchdog);ticket++;target=null;movie.pause();deck()
 }
 function togglePlay(){movie.paused?start():pause()}
 play.onclick=dock.onclick=togglePlay
 for(const [i,b] of choices.entries())b.onclick=()=>{
  if(target===i||active(b)&&movie.paused&&i===(held??(movie.currentTime>2.4&&movie.currentTime<4.65?1:0)))return
  start(i)
 }
 seek.oninput=()=>{pause();seekDock(+seek.value)}
 movie.addEventListener('loadedmetadata',()=>{
  seek.max=movie.duration||6.867
  if(waiting!==null){movie.currentTime=waiting;waiting=null}
  paintDock()
 })
 for(const event of ['play','pause','ended','timeupdate','seeked','loadeddata','playing'])movie.addEventListener(event,()=>{
  if(event!=='timeupdate')deck()
  paintDock()
 })
 let warmed=false
 const onScreen=new IntersectionObserver(entries=>{
  if(entries[0].isIntersecting&&!warmed&&!navigator.connection?.saveData){
   warmed=true;decode(still.dataset.portrait).catch(()=>{})
  }
  if(theatre.open)return
  if(!entries[0].isIntersecting&&!movie.paused)pause()
  if(!entries[0].isIntersecting&&settled&&!frame.hidden){
   frame.hidden=true;frame.width=frame.height=1;sampled=-1
  }
 })
 onScreen.observe(movie)
 document.addEventListener('visibilitychange',()=>{if(document.hidden)pause()})
 window.addEventListener('phosmotion',()=>{if(reduced())pause()})
 // One video and one playhead. Move the whole player into the dialog, and
 // reserve its exact footprint in the article until focus comes back.
 enlarge.onclick=()=>{
  const fresh=movie.ended||(!movie.currentTime&&held===null&&waiting===null)
  const resume=!movie.paused||fresh&&!reduced()
  const mode=target
  ticket++
  spacer.style.height=figure.getBoundingClientRect().height+'px'
  figure.before(spacer)
  theatre.showModal()
  theatre.prepend(figure)
  sampled=-1
  if(resume){
   if(fresh&&movie.ended)seekDock(0)
   // Do not start a second seek when expanding a running transition.
   target=mode
   playRecording(++ticket,mode)
  }
  paintDock()
 }
 theatre.addEventListener('keydown',e=>{
  if(e.key===' '&&!e.target.closest('button,input')){
   e.preventDefault();togglePlay()
  }
 })
 theatre.addEventListener('phosclosing',pause)
 theatre.addEventListener('close',()=>{
  if(!spacer.isConnected)return
  pause()
  spacer.replaceWith(figure)
  sampled=-1;paintDock()
  enlarge.focus({preventScroll:true})
 },{capture:true})
 deck();paintDock()
})()
