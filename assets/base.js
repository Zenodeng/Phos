/* Small shared layer. No third-party scripts, fonts, analytics or calls at runtime. */
(() => {
 'use strict'
 const $=(s,p=document)=>p.querySelector(s), $$=(s,p=document)=>Array.from(p.querySelectorAll(s))
 const html=document.documentElement, root=document.body.dataset.root, en=html.lang==='en', t=(a,b)=>en?b:a
 const clamp=(n,min=0,max=1)=>Math.max(min,Math.min(n,max)), mix=(a,b,z)=>a+(b-a)*z
 const ease=(t)=>1-(1-t)**4
 const reduced=()=>html.classList.contains('reduced'), system=matchMedia('(prefers-reduced-motion: reduce)')
 const fine=matchMedia('(hover:hover) and (pointer:fine)')
 function ready(){html.classList.remove('boot')}
 // In an occluded WebKit window the media clock can run while the display
 // clock is suspended. Give the page its final typography in that case.
 let drawn=false
 requestAnimationFrame(()=>requestAnimationFrame(()=>{drawn=true;ready()}))
 setTimeout(()=>{if(!drawn)html.classList.add('static-entry');ready()},480)
 const animate=(duration,update,onEnd,curve=ease)=>{
   let first,frame,deadline
   function cancel(){clearTimeout(deadline);cancelAnimationFrame(frame)}
   function done(){cancel();onEnd?.()}
   function step(now){
     if(first===undefined)first=now
     const t=reduced()?1:clamp((now-first)/duration)
     update(curve(t))
     if(t<1)frame=requestAnimationFrame(step)
     else done()
   }
   frame=requestAnimationFrame(step)
   deadline=setTimeout(()=>{update(1);done()},duration+220)
   return cancel
 }
 // A restored or backgrounded WebKit window can receive a scroll event while
 // frame callbacks are suspended. Coalesce work without losing its last update.
 const tick=fn=>{
   let id=null,backup
   function flush(){
    if(id===null)return
    cancelAnimationFrame(id);clearTimeout(backup);id=null
    fn()
   }
   return ()=>{
    if(id!==null)return
    id=requestAnimationFrame(flush)
    backup=setTimeout(flush,140)
   }
 }
 const decode=src=>{
   const img=new Image()
   img.src=src
   return img.decode().catch(()=>{if(!img.naturalWidth)throw Error('Image unavailable: '+src)}).then(()=>img)
 }
 const motion=$('[data-motion]')
 let preference=false
 try {preference=localStorage.getItem('phos-motion')==='reduce'} catch{}
 function syncMotion(){
   const reduce=preference||system.matches
   html.classList.toggle('reduced',reduce)
   motion.setAttribute('aria-pressed',String(reduce))
   motion.disabled=system.matches
   $('span',motion).textContent=system.matches?t('已跟随系统减少动态效果','System motion setting'):reduce?t('开启动效','Enable motion'):t('减少动态效果','Reduce motion')
   window.dispatchEvent(new Event('phosmotion'))
 }
 syncMotion()
 motion.addEventListener('click',()=>{
   preference=!preference
   try{localStorage.setItem('phos-motion',preference?'reduce':'auto')}catch{}
   // WebKit clamps scrollY while a long section is being folded. Keep the
   // original distance to the bottom, independently of that intermediate clamp.
   const bottom=html.scrollHeight-scrollY
   const settle=()=>{
    const y=html.scrollHeight-bottom
    if(Math.abs(scrollY-y)>1)window.scrollTo({top:y,behavior:'instant'})
   }
   html.style.overflowAnchor='none'
   syncMotion()
   settle()
   tick(()=>{settle();tick(()=>{settle();html.style.overflowAnchor=''})()})()
 })
 system.addEventListener('change',syncMotion)
 const mast=$('.mast'),menu=$('#menu'),launch=$('.menu-launch'),shade=$('.menu-shade')
 function showMenu(open){
   launch.setAttribute('aria-expanded',String(open))
   mast.classList.toggle('opened',open)
   menu.hidden=shade.hidden=!open
   for(const item of [$('#main'),$('.footer')])item.inert=open
 }
 launch.onclick=()=>showMenu(menu.hidden)
 shade.onclick=()=>showMenu(false)
 document.addEventListener('keydown',ev=>{
   if(ev.key==='Escape'&&!menu.hidden){showMenu(false);launch.focus()}
 })
 matchMedia('(max-width:900px)').addEventListener('change',()=>showMenu(false))
 mast.addEventListener('click',ev=>{if(ev.target.closest('a')&&!menu.hidden)showMenu(false)})
 function syncLanguage(){
  for(const link of $$('[data-language]'))link.hash=location.hash
 }
 syncLanguage()
 window.addEventListener('hashchange',syncLanguage)
 const presetSection=$('#silver')||$('#presets'),navs=$$('[data-item="index"],[data-item="presets"]')
 let prev=''
 function paintHeader(){
   mast.classList.toggle('scrolled',scrollY>26&&!mast.classList.contains('on-reel'))
   if(presetSection){
    const rect=presetSection.getBoundingClientRect()
    const key=rect.top<innerHeight*.46&&rect.bottom>innerHeight*.33?'presets':'index'
    if(key!==prev){
     for(const link of navs)if(link.dataset.item===key)link.setAttribute('aria-current',key==='index'?'page':'location');else link.removeAttribute('aria-current')
     prev=key
    }
   }
 }
 paintHeader()
 window.addEventListener('scroll',tick(paintHeader),{passive:true})
 // Only the explicit jump into the workspace has a directed camera move.
 // Rolling a wheel, touching the page or pressing a key immediately returns control.
 let cancelJump
 const interrupt=()=>{cancelJump?.();cancelJump=undefined}
 for(const event of ['wheel','touchstart','pointerdown','keydown','pagehide','popstate'])window.addEventListener(event,interrupt,{passive:true})
 function goTo(end,id){
   interrupt()
   const from=scrollY,to=clamp(end,0,Math.max(0,html.scrollHeight-innerHeight))
   const jump=y=>window.scrollTo({top:y,behavior:'instant'})
   const land=()=>{cancelJump=undefined;window.dispatchEvent(new CustomEvent('phosarrive',{detail:id}))}
   if(reduced()||Math.abs(from-to)<3){jump(to);land();return}
   if(id==='workspace'&&from<to&&to-from<innerHeight*1.3){
    cancelJump=animate(1280,v=>jump(mix(from,to,v)),land,x=>x*x*(3-2*x))
    return
   }
   window.scrollTo({top:to,behavior:'smooth'})
   // Some background WebKit views accept smooth scrolling without moving.
   const fallback=setTimeout(()=>{if(Math.abs(scrollY-from)<2)jump(to);land()},850)
   cancelJump=()=>clearTimeout(fallback)
 }
 document.addEventListener('click',ev=>{
   const link=ev.target.closest('a[href^="#"]')
   if(!link || ev.defaultPrevented||ev.shiftKey||ev.altKey||ev.metaKey||ev.ctrlKey||ev.button)return
   const target=document.getElementById(decodeURIComponent(link.hash.slice(1)))
   if(!target)return
   ev.preventDefault()
   if(location.hash!==link.hash){
    try{history.pushState(null,'',link.hash)}catch{location.hash=link.hash}
    syncLanguage()
   }
   if(target.tagName==='DETAILS')target.open=true
   window.dispatchEvent(new CustomEvent('phosanchor',{detail:target.id}))
   const offset=(parseFloat(getComputedStyle(html).scrollPaddingTop)||66)+(parseFloat(getComputedStyle(target).scrollMarginTop)||0)
   const toEditor=target.id==='workspace'||target.id==='glass'
   const jump=target.id==='top'?0:target.getBoundingClientRect().top+scrollY-(toEditor?0:offset)
   goTo(jump,target.id)
   if(target.id!=='top'&&!toEditor){
    target.setAttribute('tabindex','-1')
    target.focus({preventScroll:true})
   }else if(target.id==='top'){
    $('.bar>a').focus({preventScroll:true})
   }
 })
 for(const elm of $$('[data-magnet],.glass')){
  elm.addEventListener('pointermove',ev=>{
   if(reduced()||!fine.matches)return
   const {left,top,width,height}=elm.getBoundingClientRect()
   const x=clamp((ev.clientX-left)/width),y=clamp((ev.clientY-top)/height)
   if(elm.matches('[data-magnet]')){
    elm.style.setProperty('--mx',(x-.5)*9+'px')
    elm.style.setProperty('--my',(y-.5)*6+'px')
   }else{
    elm.style.setProperty('--glint-x',x*100+'%')
    elm.style.setProperty('--glint-y',y*100+'%')
   }
  })
  elm.onpointerleave=()=>{for(const k of ['--mx','--my','--glint-x','--glint-y'])elm.style.removeProperty(k)}
 }

 // Accessible native dialogs restore focus to the trigger and stop playback on every exit.
 function dismiss(dialog){
  if(!dialog.open||dialog.classList.contains('closing'))return
  dialog.dispatchEvent(new Event('phosclosing'))
  $$('video',dialog).forEach(v=>v.pause())
  const done=()=>{dialog.close();dialog.classList.remove('closing')}
  if(reduced())return done()
  dialog.classList.add('closing')
  setTimeout(done,215)
 }
 for(const d of $$('dialog')){
  d.addEventListener('cancel',ev=>{ev.preventDefault();dismiss(d)})
  d.addEventListener('click',ev=>{
   if(ev.target.closest('[data-close]'))dismiss(d)
   if(ev.target===d){
    const b=d.getBoundingClientRect()
    if(ev.clientX<b.left||ev.clientX>b.right||ev.clientY<b.top||ev.clientY>b.bottom)dismiss(d)
   }
  })
  d.addEventListener('close',()=>$$('video',d).forEach(v=>{v.pause();v.currentTime=0}))
 }
 const viewer=$('#viewer'),image=$('img',viewer),stage=$('.viewer-stage',viewer),zoomButton=$('.zoom',viewer)
 const region=$('.guide-area',stage),zoomText=$('span',zoomButton)
 const contacts=new Map()
 let sx=1,px=0,py=0,drag,pinch,guide,inspecting=false,autoFocus=null
 const stopPointer=()=>{contacts.clear();pinch=drag=null;viewer.classList.remove('moving')}
 function drawZoom(){
  const w=stage.clientWidth,h=stage.clientHeight,iw=image.naturalWidth,ih=image.naturalHeight
  if(!w||!h||!iw||!ih)return
  const fit=Math.min(w/iw,h/ih)
  if(inspecting&&guide){
   const [x,y,r,s]=guide.rect
   // Leave some air around the selected controls. Keep enough of the
   // photograph to explain their effect, even on a wide display.
   const pad=Math.min(54,w*.076,h*.10)
   const scale=Math.min((w-pad)/r,(h-pad)/s,Math.max(.885,fit*1.46))
   sx=clamp(scale/fit,1,8)
   px=(iw/2-x-r/2)*fit*sx;py=(ih/2-y-s/2)*fit*sx
  }
  const X=Math.max(0,(iw*fit*sx-w)/2),Y=Math.max(0,(ih*fit*sx-h)/2)
  px=clamp(px,-X,X);py=clamp(py,-Y,Y)
  image.style.transform='translate3d('+px+'px,'+py+'px,0) scale('+sx+')'
  viewer.classList.toggle('zoomed',sx>1)
  viewer.classList.toggle('inspecting',inspecting)
  if(guide&&region){
   const [x,y,r,s]=guide.rect,z=fit*sx
   const left=w/2+px+(x-iw/2)*z,top=h/2+py+(y-ih/2)*z
   region.style.cssText='left:'+left+'px;top:'+top+'px;width:'+r*z+'px;height:'+s*z+'px'
   if(!inspecting&&sx===1)autoFocus={left,top,right:left+r*z,bottom:top+s*z}
  }
  if(zoomText){
   const label=sx>1?t('看全图','Fit image'):t('看细节','Inspect')
   if(zoomText.textContent!==label)zoomText.textContent=label
  }else zoomButton.setAttribute('aria-pressed',String(sx>1))
 }
 function toggleZoom(x,y){
  if(sx>1){inspecting=false;sx=1;px=py=0}
  else if(guide&&(x==null||autoFocus&&x>=autoFocus.left-6&&x<=autoFocus.right+6&&y>=autoFocus.top-6&&y<=autoFocus.bottom+6)){
   inspecting=true
  }else{
   const cx=stage.clientWidth/2,cy=stage.clientHeight/2
   sx=clamp(cy/cx*1.7,2,5)
   px=(cx-(x??cx))*sx;py=(cy-(y??cy))*sx
  }
  drawZoom()
 }
 zoomButton.onclick=()=>toggleZoom()
 function view(src,name,options=null){
  const changing=viewer.open
  stopPointer()
  sx=1;px=py=0;guide=options;autoFocus=null;inspecting=!!guide?.detail
  viewer.classList.remove('zoomed','inspecting')
  viewer.classList.add('replacing')
  image.style.transform='none';image.alt=name
  $('.viewer-caption',viewer).textContent=name
  const mounted=()=>{
   if(!viewer.open||image.getAttribute('src')!==src)return
   image.onload=null;drawZoom()
   // Do not interpolate a transform from another screenshot.
   image.getBoundingClientRect()
   viewer.classList.remove('replacing')
   if(changing&&!reduced())image.animate([{opacity:.64},{opacity:1}],{duration:300,easing:'ease-out'})
  }
  image.onload=mounted
  image.src=src
  if(!changing)viewer.showModal()
  if(image.complete&&image.naturalWidth)mounted()
 }
 for(const el of $$('[data-viewer]'))el.onclick=()=>view(el.dataset.viewer,$('img',el)?.alt||el.dataset.title||'Phos')
 const twoFingers=()=>{
  const [a,b]=contacts.values(),r=stage.getBoundingClientRect()
  return {distance:Math.max(1,Math.hypot(a.x-b.x,a.y-b.y)),x:(a.x+b.x-r.left-r.right)*.5,y:(a.y+b.y-r.top-r.bottom)*.5}
 }
 stage.onpointerdown=ev=>{
   if(ev.button||contacts.size>=2)return
   contacts.set(ev.pointerId,{x:ev.clientX,y:ev.clientY})
   stage.setPointerCapture(ev.pointerId)
   if(contacts.size===2){
    drag=null;pinch={...twoFingers(),scale:sx,px,py}
    return
   }
   drag={x:ev.clientX,y:ev.clientY,px,py,moved:false}
 }
 stage.onpointermove=ev=>{
   if(!contacts.has(ev.pointerId))return
   contacts.set(ev.pointerId,{x:ev.clientX,y:ev.clientY})
   if(pinch&&contacts.size===2){
    const now=twoFingers()
    inspecting=false;viewer.classList.add('moving')
    sx=clamp(pinch.scale*now.distance/pinch.distance,1,8)
    px=now.x+(pinch.px-pinch.x)*sx/pinch.scale
    py=now.y+(pinch.py-pinch.y)*sx/pinch.scale
    drawZoom();return
   }
   if(!drag)return
   const x=ev.clientX-drag.x,y=ev.clientY-drag.y
   if(Math.hypot(x,y)>6)drag.moved=true
   if(sx===1||!drag.moved)return
   inspecting=false
   viewer.classList.add('moving');px=drag.px+x;py=drag.py+y;drawZoom()
 }
 stage.onpointerup=ev=>{
   if(!contacts.has(ev.pointerId))return
   const start=drag,r=stage.getBoundingClientRect()
   stopPointer()
   if(!start)return
   const dx=ev.clientX-start.x,dy=ev.clientY-start.y
   if(!start.moved&&Math.hypot(dx,dy)<=7)toggleZoom(ev.clientX-r.left,ev.clientY-r.top)
   else if(guide&&sx===1&&Math.abs(dx)>Math.min(70,.14*r.width)&&Math.abs(dx)>1.5*Math.abs(dy))guide.turn(dx<0?1:-1)
 }
 stage.onpointercancel=stopPointer
 viewer.addEventListener('close',stopPointer)
 viewer.addEventListener('keydown',e=>{
   if(!e.key.startsWith('Arrow')||e.metaKey||e.ctrlKey||e.altKey)return
   if(guide&&(sx===1||e.shiftKey)&&['ArrowLeft','ArrowRight'].includes(e.key)){
    e.preventDefault();guide.turn(e.key==='ArrowRight'?1:-1);return
   }
   if(sx===1)return
   e.preventDefault()
   inspecting=false
   px+=e.key==='ArrowLeft'?64:e.key==='ArrowRight'?-64:0
   py+=e.key==='ArrowUp'?64:e.key==='ArrowDown'?-64:0
   drawZoom()
 })
 new ResizeObserver(()=>{if(viewer.open)drawZoom()}).observe(stage)
 // Reusable elastic indicator for segmented controls and contact sheets.
 function spring(rail,indicator,items,{margin=0,glass=false}={}){
   let active=0,frame=0,x=0,w=0,goalX=0,goalW=0,v=0,vw=0,last=0
   function paint(){
    const speed=clamp(Math.abs(v)/1700),swell=glass?speed*.19:speed*.085
    indicator.style.width=w+'px'
    indicator.style.transform='translate3d('+x+'px,0,0) scale('+(1+swell)+','+(1-swell*.66)+')'
    if(glass){
     indicator.style.setProperty('--speed',speed)
     indicator.style.setProperty('--hot',String(v>0?75:25)+'%')
    }
   }
   function step(time){
    const dt=clamp((time-last)/1000,.004,.032)
    last=time
    for(let i=0;i<4;i++){
     v+=((goalX-x)*335-v*29)*dt*.25; x+=v*dt*.25
     vw+=((goalW-w)*355-vw*29)*dt*.25;w+=vw*dt*.25
    }
    if(!reduced()&&Math.abs(goalX-x)+Math.abs(w-goalW)+Math.abs(v)*.03>.08){paint();frame=requestAnimationFrame(step)}
    else{x=goalX;w=goalW;v=vw=frame=0;paint()}
   }
   function select(i,instant=false){
    active=i
    const a=items[i]
    const m=margin?Math.max(0,-parseFloat(getComputedStyle(indicator).left)):0
    goalX=a.offsetLeft;goalW=a.offsetWidth+2*m
    if(!goalW)return
    if(instant||reduced()){cancelAnimationFrame(frame);x=goalX;w=goalW;frame=v=vw=0;paint()}
    else if(!frame){last=performance.now();frame=requestAnimationFrame(step)}
   }
   // A finger or a scroll can carry the glass between two buttons. Measure
   // each stop once per layout and reuse its edges on the compositor path.
   let stops
   select.follow=(a,b,t)=>{
    if(!stops){
     const m=margin?Math.max(0,-parseFloat(getComputedStyle(indicator).left)):0
     stops=items.map(node=>[node.offsetLeft,node.offsetWidth+2*m])
    }
    if(!stops[a][1]){stops=null;return}
    cancelAnimationFrame(frame);frame=0
    const next=mix(stops[a][0],stops[b][0],t)
    v=clamp((next-x)*95,-1700,1700)
    x=goalX=next;vw=0;w=goalW=mix(stops[a][1],stops[b][1],t)
    active=t<.5?a:b
    paint()
   }
   new ResizeObserver(()=>{stops=null;select(active,true)}).observe(rail)
   select(0,true)
   return select
 }
 window.Phos={$, $$, en,t,root,reduced,fine,clamp,mix,animate,tick,decode,spring,dismiss,view}
})()
