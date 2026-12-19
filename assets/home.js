(() => {
 'use strict'
 const { $, $$, en,t,root,clamp,mix,spring,reduced,fine,animate,tick,decode,view }=window.Phos
 const picks=JSON.parse($('#picks-data').textContent)
 const route=(key)=>root+'images/'+key+'.webp'
 const studioURL=(key,sm=false)=>route('studio/'+(en?'en-':'')+key+(sm?'-sm':''))
 const factor=(x,a,b)=>clamp((x-a)/(b-a)),smooth=p=>p*p*(3-2*p)
 const ramp=(x,a,b)=>smooth(factor(x,a,b))
 const hero=$('.hero'),frame=$('.studio-frame')
 const pinch=matchMedia('(max-width:760px)'),portrait=matchMedia('(max-aspect-ratio:4/5)')
 const short=$('#short'),film=$('video',short)
 $('[data-film]').onclick=e=>{
   if(e.metaKey||e.ctrlKey||e.shiftKey)return
   e.preventDefault();short.showModal()
   film.play().catch(()=>{})
 }
 // A tiny real-time refraction sample. Read no pixels back from the photograph.
 // Narrow concentric rings bend the two images differently near the glass rim.
 function optics(box,handle){
   const canvas=document.createElement('canvas'),ctx=canvas.getContext('2d')
   if(!ctx)return ()=>{}
   canvas.className='optic';canvas.setAttribute('aria-hidden','true')
   canvas.width=canvas.height=112
   handle.prepend(canvas)
   let picture,after,before
   return tick(()=>{
     if(reduced()||!box.offsetWidth||box.classList.contains('in-flight'))return
     if(box.classList.contains('shifting'))return
     const pair=$('.photo-pair:not([aria-hidden=true])',box)
     if(!pair)return
     if(pair!==picture){picture=pair;after=$('.developed img',pair);before=$('.original img',pair)}
     if(!after.naturalWidth||!before.naturalWidth)return
     const h=handle.getBoundingClientRect(),r=pair.getBoundingClientRect()
     const origin=getComputedStyle(after).objectPosition.split(' ').map(v=>parseFloat(v)/100)
     const scale=Math.max(r.width/after.naturalWidth,r.height/after.naturalHeight)
     const x=(h.left+h.width/2-r.left-(r.width-after.naturalWidth*scale)*origin[0])/scale
     const y=(h.top+h.height/2-r.top-(r.height-after.naturalHeight*scale)*origin[1])/scale
     ctx.clearRect(0,0,112,112)
     for(let i=20;i>=0;i--){
       const d=i/20, radius=56*(.48+.52*d)
       const magnification=1.21-.62*Math.pow(d,2.75)
       const u=handle.offsetWidth/2/(scale*magnification)
       ctx.save();ctx.beginPath();ctx.arc(56,56,radius,0,Math.PI*2);ctx.clip()
       ctx.drawImage(before,x-u,y-u,u,2*u,0,0,56,112)
       ctx.drawImage(after,x,y-u,u,2*u,56,0,56,112)
       ctx.restore()
     }
   })
 }
 function comparison(box,initial){
   const input=$('.divider-input',box),line=$('.hero-line',box),handle=$('.handle',box)
   const lens=optics(box,handle)
   let split=initial,drag=null,timer,settle,stop,prev=0,changed=false
   function set(n,silent=false){
    split=clamp(n,0,100)
    box.style.setProperty('--split',split+'%')
    box.classList.toggle('crosses-copy',split<(en?47:39))
    line.classList.toggle('edge-left',split<(pinch.matches?26:10))
    line.classList.toggle('edge-right',split>(pinch.matches?74:90))
    if(!silent){
      input.value=String(split)
      input.setAttribute('aria-valuetext',t('原片占比 '+Math.round(split)+'%',Math.round(split)+'% original'))
    }
    lens()
   }
   function addGlass(x){
     const dx=clamp((x-prev)*.012,-.27,.27)
     prev=x
     if(reduced())return
     handle.style.transform='scale('+(1+Math.abs(dx))+','+(1-Math.abs(dx)*.55)+')'
     handle.style.setProperty('--glint-x',(50-dx*120)+'%')
     clearTimeout(settle)
     settle=setTimeout(()=>handle.style.removeProperty('transform'),70)
   }
   function point(ev){
    const n=(ev.clientX-drag.rect.left)/drag.rect.width*100
    addGlass(ev.clientX)
    set(clamp(n,2,98))
   }
   function start(ev){
     if(!ev.isPrimary||ev.button!==0||ev.target.closest('a,button,.hero-foot')||box.classList.contains('in-flight'))return
     const key=ev.target===input,rect=box.getBoundingClientRect()
     stop?.()
     drag={key,id:ev.pointerId,startX:ev.clientX,startY:ev.clientY,rect,moved:false}
     prev=ev.clientX
     if(key){
      ev.preventDefault()
      clearTimeout(timer);box.classList.remove('inspect');box.classList.add('dragging')
      box.setPointerCapture(ev.pointerId)
     }
   }
   function move(ev){
     if(!drag||ev.pointerId!==drag.id)return
     if(!drag.moved){
      const dx=Math.abs(ev.clientX-drag.startX),dy=Math.abs(ev.clientY-drag.startY)
      if(!drag.key&&dy>dx&&dy>5){drag=null;return}
      if(dx<(drag.key?1:6))return
      drag.moved=true;changed=true
      box.setPointerCapture(ev.pointerId)
      clearTimeout(timer);box.classList.remove('inspect');box.classList.add('dragging')
     }
     point(ev)
   }
   function end(ev){
     if(!drag||ev.pointerId!==drag.id)return
     if(drag.key||drag.moved){
      if(drag.key&&!drag.moved&&ev.type==='pointerup'){
        const from=split,to=split>=47?18:78
        changed=true;stop=animate(680,z=>set(mix(from,to,z)))
      }
      handle.style.removeProperty('transform')
      inspect(900)
     }
     box.classList.remove('dragging')
     drag=null
   }
   function inspect(ms){
    clearTimeout(timer)
    box.classList.add('inspect')
    timer=setTimeout(()=>box.classList.remove('inspect'),ms)
   }
   box.addEventListener('pointerdown',start)
   box.addEventListener('pointermove',move)
   box.addEventListener('pointerup',end)
   box.addEventListener('pointercancel',end)
   box.addEventListener('lostpointercapture',end)
   input.addEventListener('input',()=>{if(!drag){changed=true;stop?.();inspect(1150);set(+input.value)}})
   input.addEventListener('keydown',e=>{if(e.key==='Escape'){stop?.();set(box===hero?startSplit():initial);box.classList.remove('inspect')}})
   function intro(delay=0){
     if(reduced()||scrollY>4&&box===hero||changed)return
     const end=split
     stop?.();set(94,true)
     const key=setTimeout(()=>{
      const cancel=animate(1370,k=>set(mix(94,end,k),true),()=>set(end),x=>1-Math.pow(1-x,4)*Math.cos(3.2*x))
      stop=()=>{cancel();stop=null;set(end)}
     },delay)
     stop=()=>{clearTimeout(key);stop=null;set(end)}
   }
   set(initial)
   box.addEventListener('load',lens,true)
   window.addEventListener('resize',lens)
   return {set,intro,lens,get split(){return split},cancel(){stop?.()},get touched(){return changed}}
 }
 let current=0,viewName='grade',geometry
 const wideShort=matchMedia('(max-height:520px) and (orientation:landscape)')
 const startSplit=(i=current)=>i===1?(pinch.matches&&!wideShort.matches?28:innerHeight>innerWidth?73:63):wideShort.matches?62:pinch.matches?53:57
 const mainSlider=comparison(hero,startSplit())
 const studio=$('.studio-wrap'),screen=$('#workspace-main'),glass=$('#glass-film'),play=$('.studio-play')
 const rail=$('.rail'),panels=$$('[data-view]',rail),caption=$('.stage-copy')
 const glide=spring(rail,$('.lens',rail),panels,{glass:true})
 const reel=$('.reel'),thumbs=$$('[data-shot]',reel),selectThumb=spring(reel,$('.reel-focus',reel),thumbs,{margin:true})
 const baseShot=()=>picks[current].title
 function setScreen(key,description,target=screen){
  const src=studioURL(key),small=studioURL(key,true)
  target.srcset=small+' 1080w, '+src+' 2400w'
  target.src=src;target.alt=description
 }
 // A paint suspended in an embedded WebKit view must never leave the old
 // photograph covering a newly selected photograph.
 function retire(node,animation){
  const cleanup=()=>node.remove()
  animation.onfinish=animation.oncancel=cleanup
  setTimeout(cleanup,690)
 }
 function pulse(node){
  if(reduced()||document.hidden)return
  // Successive detents can be closer than one fade. Keep the number and
  // the label readable for the whole move, including the very first frame.
  const a=node.animate([{opacity:.68,transform:'translateY(3px)'},{opacity:1,transform:'translateY(0)'}],{duration:290,easing:'cubic-bezier(.22,1,.36,1)'})
  // A suspended WebKit animation must not leave the caption displaced.
  setTimeout(()=>{if(a.playState!=='finished')a.cancel()},380)
 }

 // The editor is a real Phos capture. Warm up only the selected photograph.
 const still=root+'media/glass-cover.webp'
 let stageTicket=0,allowedToPlay=false,autoplay=false,frameRequest
 // Video may be suspended or require a gesture, even for a muted movie.
 // In that case scroll through sixteen stills of the same native capture.
 // Do not start another player or attempt to override the browser setting.
 const glassSteps=new Image(),ticks=[32,36,43,49,52,53,54,55,56,57,58,60,62,64,67,73]
 glassSteps.className='glass-steps';glassSteps.alt='';glassSteps.draggable=false;glassSteps.hidden=true
 glassSteps.setAttribute('aria-hidden','true');screen.after(glassSteps)
 let seekByScroll=false,stopFrame=0
 const playhead=()=>glassSteps.hidden?glass.currentTime:ticks[stopFrame]/30
 function previewGlass(){
  if(!geometry||viewName!=='glass'||!autoplay||reduced()||glass.classList.contains('presented'))return
  // Complete the turn a little before the pin releases, so the vertical
  // strip has settled before the next sheet starts climbing over it.
  const move=clamp((scrollY-finale)/(geometry.h*.30))
  stopFrame=Math.round(move*(ticks.length-1))
  if(!stopFrame){glassSteps.hidden=true;renderPlay();return}
  if(!glassSteps.hasAttribute('src')){
   glassSteps.onload=previewGlass
   glassSteps.src=root+'media/glass-steps.webp'
  }
  if(!glassSteps.naturalWidth)return
  glassSteps.style.transform='translate3d('+(-25*(stopFrame%4))+'%,'+(-25*Math.floor(stopFrame/4))+'%,0)'
  glassSteps.hidden=false
  renderPlay()
 }
 function showPoster(error){
  if(viewName==='glass'&&autoplay&&glass.paused){
   seekByScroll=error?.name==='NotAllowedError'
   previewGlass()
  }
  renderPlay()
 }
 function revealMovie(){
  if(viewName!=='glass'||glass.seeking||glass.readyState<2||glass.paused)return
  glassSteps.hidden=true
  glass.classList.add('presented')
  renderPlay()
 }
 function renderPlay(){
  play.classList.toggle('paused',glass.paused)
  play.classList.toggle('start',glassSteps.hidden&&glass.paused&&!glass.classList.contains('presented'))
  play.setAttribute('aria-label',glass.paused?t('播放实录','Play recording'):t('暂停实录','Pause recording'))
 }
 function playback(userGesture=false){
  const inView=userGesture===true||(allowedToPlay&&!document.hidden)
  if(viewName==='glass'&&inView&&autoplay&&!document.querySelector('dialog[open]')){
   if(!seekByScroll||userGesture===true){
    glass.muted=true;glass.play().catch(showPoster)
   }else previewGlass()
  }else{glass.pause();previewGlass()}
  renderPlay()
 }
 // Keep a still on screen until the video compositor has a frame to show.
 // The video stays opaque so WebKit can start it even when autoplay is disabled.
 glass.onplaying=()=>{
  seekByScroll=false
  renderPlay()
  if(!glass.requestVideoFrameCallback)return revealMovie()
  if(frameRequest!=null)glass.cancelVideoFrameCallback(frameRequest)
  frameRequest=glass.requestVideoFrameCallback(()=>{frameRequest=null;revealMovie()})
 }
 glass.ontimeupdate=()=>{if(glass.currentTime>0&&!glass.classList.contains('presented'))revealMovie()}
 glass.onpause=renderPlay
 glass.onerror=()=>{glass.classList.remove('presented');previewGlass();renderPlay()}
 play.onclick=()=>{
  seekByScroll=false;autoplay=glass.paused
  if(autoplay&&!glassSteps.hidden)glass.currentTime=playhead()
  playback(true)
 }
 document.addEventListener('visibilitychange',playback)
 new IntersectionObserver(([entry])=>{allowedToPlay=entry.isIntersecting;playback()},{threshold:.2}).observe(studio)
 for(const d of $$('dialog'))d.addEventListener('close',playback)
 function selectView(i,instant=false,linked=false){
  const button=panels[i],key=button.dataset.view
  if(viewName===key&&!instant){if(key==='glass'){glass.currentTime=0;autoplay=true;playback(true)}return}
  const ticket=++stageTicket
  seekByScroll=false
  glassSteps.hidden=true;stopFrame=0
  viewName=key;activePanel=i;glide(i,instant)
  panels.forEach((n,k)=>n.setAttribute('aria-pressed',String(k===i)))
  $('span',caption).textContent=button.dataset.copy
  $('a',caption).href='features.html#'+button.dataset.chapter
  if(!instant)pulse(caption)
  const isFilm=key==='glass',shot=key==='grade'?baseShot():key
  if(!isFilm)glass.pause()
  const change=()=>{
   if(ticket!==stageTicket)return
   const prev=!instant&&!reduced()&&screen.alt?screen.cloneNode(false):null
   frame.querySelectorAll('.old-view,.still-frame').forEach(el=>el.remove())
   if(prev){
    prev.removeAttribute('id');prev.alt='';prev.className='old-view'
    frame.insertBefore(prev,$('.studio-zoom'))
    const a=prev.animate([{opacity:1},{opacity:0}],{duration:470,easing:'cubic-bezier(.4,0,.1,1)'})
    retire(prev,a)
   }
   play.hidden=!isFilm
   glass.setAttribute('aria-hidden',String(!isFilm))
   glass.classList.remove('presented')
   if(isFilm){
    screen.removeAttribute('srcset')
    screen.src=still;screen.alt=''
    if(!glass.poster){
     glass.poster=still
     frame.style.backgroundImage='url("'+still+'")'
    }
    glass.hidden=false
    if(glass.readyState)glass.currentTime=0
    autoplay=!linked||!reduced();playback(!linked)
   }else{
    if(i===0)deskShot=shot
    setScreen(shot,'Phos · '+$('span',button).textContent)
   }
  }
  if(instant||isFilm)change()
  else decode(studioURL(shot,innerWidth*devicePixelRatio<1120)).then(change).catch(()=>{if(ticket===stageTicket)selectView(0,true)})
 }
 panels.forEach((btn,i)=>{
   btn.addEventListener('click',()=>chooseView(i))
   btn.addEventListener('pointerenter',()=>{if(fine.matches&&i>0&&i<5)decode(studioURL(btn.dataset.view)).catch(()=>{})},{once:true})
 })
 function keySelect(group,items,chosen,onMove){
  group.addEventListener('keydown',event=>{
   const key=event.key
   if(!['ArrowLeft','ArrowRight','Home','End'].includes(key))return
   const i=chosen()
   const destination=key==='End'?items.length-1:key==='Home'?0:(i+(key==='ArrowRight'?1:-1)+items.length)%items.length
   event.preventDefault()
   items[destination].focus({preventScroll:true});onMove(destination)
  })
 }
 keySelect(rail,panels,()=>panels.findIndex(btn=>btn.dataset.view===viewName),chooseView)
 // The capsule stretches under the pointer. Release inside a segment to select it.
 let scrub=null
 rail.addEventListener('pointerdown',e=>{
   if(!e.isPrimary||e.button!==0)return
   const el=e.target.closest('button')
   if(!el)return
   scrub={x:e.clientX,index:panels.indexOf(el),moved:false}
   rail.classList.add('pressed')
 })
 rail.addEventListener('pointermove',e=>{
   if(!scrub)return
   if(!scrub.moved&&Math.abs(e.clientX-scrub.x)>6){
    scrub.moved=true;rail.setPointerCapture(e.pointerId)
   }
   if(!scrub.moved)return
   const i=panels.findIndex(el=>{const r=el.getBoundingClientRect();return r.left<=e.clientX&&r.right>=e.clientX})
   if(i>=0&&scrub.index!==i){scrub.index=i;glide(i)}
 })
 function endScrub(e){
   if(!scrub)return
   if(scrub.moved&&e.type==='pointerup'){
     chooseView(scrub.index)
   }else glide(panels.findIndex(el=>el.dataset.view===viewName))
   rail.classList.remove('pressed');scrub=null
 }
 window.addEventListener('pointerup',endScrub)
 window.addEventListener('pointercancel',endScrub)
 const expand=$('.studio-zoom'),cinema=$('#glass-full'),largeFilm=$('video',cinema)
 // The two players share a playhead while the window expands and returns.
 // Keep a single frame over the arriving video during either decoder handoff.
 function freeze(from,before){
  const image=from instanceof HTMLCanvasElement
  const w=image?from.width:from.videoWidth,h=image?from.height:from.videoHeight
  if(!w||!h||(!image&&from.readyState<2))return
  const copy=document.createElement('canvas')
  copy.className='still-frame';copy.setAttribute('aria-hidden','true')
  copy.width=w;copy.height=h
  try{copy.getContext('2d').drawImage(from,0,0)}catch{return}
  before.parentNode.querySelector('.still-frame')?.remove()
  before.before(copy)
  return copy
 }
 function bridgeFrame(from,to,before){
  const copy=freeze(from,before)
  if(!copy)return
  let token,deadline
  function release(){
   copy.remove();clearTimeout(deadline)
   if(token!=null)to.cancelVideoFrameCallback(token)
   to.removeEventListener('playing',painted)
  }
  function painted(){requestAnimationFrame(()=>requestAnimationFrame(release))}
  if(to.requestVideoFrameCallback)token=to.requestVideoFrameCallback(painted)
  else to.addEventListener('playing',painted,{once:true})
  deadline=setTimeout(release,700)
 }
 function dockRect(r=frame.getBoundingClientRect()){
  if(!cinema.open||reduced()||r.bottom<0||r.top>innerHeight)return
  const w=cinema.offsetWidth,h=cinema.offsetHeight
  if(!r.width||!w||!h)return
  const dx=r.left+r.width/2-innerWidth/2,dy=r.top+r.height/2-innerHeight/2
  cinema.style.setProperty('--dock','translate3d('+dx+'px,'+dy+'px,0) scale('+r.width/w+')')
 }
 function returnPlayhead(){
  if(viewName==='glass'&&largeFilm.readyState>0&&Math.abs(glass.currentTime-largeFilm.currentTime)>.03)glass.currentTime=largeFilm.currentTime
 }
 // Freeze before pause: WebKit may detach the video surface during the return
 // animation. The same frame remains underneath until the inline movie resumes.
 cinema.addEventListener('phosclosing',()=>{
  if(viewName!=='glass')return
  const hold=freeze(largeFilm,$('.close',cinema))
  if(hold)freeze(hold,expand)
  returnPlayhead()
 })
 cinema.addEventListener('close',()=>{
  returnPlayhead()
  $('canvas',cinema)?.remove()
  const freezeFrame=$('.still-frame',frame)
  if(freezeFrame)setTimeout(()=>freezeFrame.remove(),85)
 },true)
 window.addEventListener('resize',tick(dockRect))
 expand.onclick=()=>{
   if(viewName==='glass'){
    if(!largeFilm.poster)largeFilm.poster=still
    largeFilm.currentTime=playhead()
    const origin=frame.getBoundingClientRect()
    glass.pause();bridgeFrame(glass,largeFilm,$('.close',cinema))
    cinema.showModal();dockRect(origin)
    largeFilm.play().catch(()=>{})
   }else view(screen.src,screen.alt)
 }
 

 // There is one continuous camera coordinate for the two reels and the zoom
 // between them. The camera never gets reset halfway through a moving frame.
 // Leave native scrolling, history and the document scrollbar entirely alone.
 function transport(render){
   let gesture=-Infinity
   const driving=()=>{gesture=performance.now()}
   for(const event of ['wheel','touchmove'])window.addEventListener(event,driving,{passive:true})
   let at=0,raw=0,goal=0,speed=0,anchor,frameID,timer,deadline,stamp,lag=0,manual,painted=false
   function stop(){
    cancelAnimationFrame(frameID);frameID=0;clearTimeout(timer);clearTimeout(deadline)
    manual?.();manual=null;speed=0
   }
   function place(n,reset=false){
    at=clamp(n,0,deskStart+deskEnd);painted=true
    render(at,reset)
   }
   function step(now){
    // Spread lost time over later frames. Keep the first move short and allow
    // slightly more time per frame near rest, where the remaining travel is small.
    const span=Math.max(0,now-stamp),gap=goal-at
    const limit=38+44*(1-ramp(Math.abs(gap),.015,.33))
    const dt=Math.min(span+lag,span*1.46,limit)
    lag=clamp(span+lag-dt,0,92)
    stamp=now
    // Exact solution for a critically damped spring. Limit how far ahead its
    // driver can get on a flick, without clipping the incoming velocity.
    const omega=.021+.009*(1-ramp(Math.abs(gap),.022,.26))
    const reach=.365+Math.max(0,Math.abs(gap)-1.18)*.27
    const dx=clamp(gap,-reach,reach),decay=Math.exp(-omega*dt)
    const k=(speed-omega*dx)*dt
    const next=at+dx+(k-dx)*decay
    speed=(speed-omega*k)*decay
    if((goal-next)*gap<=0||Math.abs(goal-next)<.00074&&Math.abs(speed)<.000024){
     frameID=0;clearTimeout(deadline);speed=0;place(goal);return
    }
    place(next)
    frameID=requestAnimationFrame(step)
   }
   function finishIfSuspended(){
    if(!frameID)return
    const idle=performance.now()-stamp
    if(idle<220){deadline=setTimeout(finishIfSuspended,245-idle);return}
    // Restore the final pose when an offscreen WebKit view suspends rAF.
    cancelAnimationFrame(frameID);frameID=0;speed=0;place(goal)
   }
   function follow(n){
    goal=n
    if(!frameID&&goal!==at){
     lag=0;stamp=performance.now();frameID=requestAnimationFrame(step)
     deadline=setTimeout(finishIfSuspended,245)
    }
   }
   function park(n){
    stop();anchor=null;raw=goal=n
    place(n,true)
   }
   function read(n,reset=false){
    if(Math.abs(n-Math.round(n))<.003)n=Math.round(n)
    const bridge=n>photoEnd&&n<deskStart
    // Direct links, history restoration and scrollbar jumps can skip a reel.
    // A wheel may also deliver a very large, coalesced event. Keep that one
    // animated while the whole movement still belongs to the same reel.
    const live=performance.now()-gesture<190&&((n<=photoEnd&&raw<=photoEnd)||(n>=deskStart&&raw>=deskStart))
    if(!painted||prevPhase==='quiet'||Math.abs(n-raw)>2.55&&!live){
     park(bridge?n:Math.round(n))
     raw=n
     if(n!==at)anchor={origin:n,stop:at}
     return
    }
    if(n===raw){
     if(reset&&!manual)place(at,true)
     return
    }
    if(manual)stop()
    clearTimeout(timer)
    const forward=n>raw
    raw=n
    if(bridge){anchor=null;follow(n);return}
    // Interpolate from the actual resting position, including if a gesture
    // changes direction. Only release this anchor at the *next* landmark.
    let desired=n
    if(anchor){
     const direction=Math.sign(n-anchor.origin)
     const limit=clamp(anchor.stop+direction,n<=photoEnd?0:deskStart,n<=photoEnd?photoEnd:deskStart+deskEnd)
     if(!direction)desired=anchor.stop
     else if((n-limit)*direction>=0||n<=photoEnd&&anchor.stop>=deskStart||n>=deskStart&&anchor.stop<=photoEnd)anchor=null
     else desired=mix(anchor.stop,limit,clamp((n-anchor.origin)/(limit-anchor.origin)))
    }
    const a=Math.floor(desired),f=desired-a
    follow(a+mix(f,smooth(f),.61))
    if(f>0&&f<1){
     // Let trackpad momentum finish. Short motions return to the same photo.
     timer=setTimeout(()=>{
      const dest=a+(f>=(forward?.475:.525)?1:0)
      anchor={origin:raw,stop:dest}
      follow(dest)
     },178)
    }
   }
   function choose(from,to,y,offset,draw){
    stop();anchor=null;raw=goal=to+offset
    // Only an explicit button/key selection repositions the scroll bar.
    if(!reduced())window.scrollTo({top:y,behavior:'instant'})
    const land=()=>{manual=null;at=raw;draw(to,to,0)}
    if(from===to||reduced()){land();return}
    painted=true
    draw(from,to,0,true)
    manual=animate(610,z=>{
      at=offset+mix(from,to,z);draw(from,to,z,true)
    },land,smooth)
   }
   return {read,park,choose,stop}
 }

 const mast=$('.mast'),grid=$('.studio-grid'),endReel=$('#reel-end'),desk=$('#workspace'),endDesk=$('#glass')
 const pairs=[$('.photo-pair',hero)],shade=$('.shade',hero)
 const fullReel=picks.length-1,deskEnd=panels.length-1,journey=$('.journey')
 let run=0,stage=0,finale=0,lastLayout=startSplit(),prevPhase=''
 let photoEnd=fullReel,deskStart=photoEnd+1,departed=false
 function readStops(){
   run=endReel.offsetTop
   stage=desk.offsetTop
   finale=endDesk.offsetTop
 }
 // An explicit shortcut ends the first strip at the chosen negative. All
 // stops *before* that negative keep their exact document coordinates. The
 // omitted stops return below the viewport on the way back up, so the scroll
 // wheel never has to be intercepted or moved to recover the original order.
 function cutAfter(index){
   if(photoEnd===index)return
   photoEnd=index;deskStart=index+1;departed=false
   if(index===fullReel)journey.style.removeProperty('--shot-count')
   else journey.style.setProperty('--shot-count',index)
   readStops()
 }
 let visiblePhotos=[0],activePanel=0,deskShot=baseShot()
 function pairAt(i){
   if(pairs[i])return pairs[i]
   const pick=picks[i],pair=document.createElement('div')
   pair.className='photo-pair'
   pair.dataset.active=pick.id;pair.hidden=true
   pair.setAttribute('aria-hidden','true')
   for(const before of [false,true]){
    const picture=document.createElement('picture'),image=new Image()
    const key=pick.id+(before?'-before':'')
    picture.className=before?'original':'developed'
    image.alt=before?'':pick.alt;image.draggable=false;image.decoding='async'
    image.width=2400;image.height=Math.round(2400/pick.ratio)
    image.sizes='max(100vw,160svh)'
    image.srcset=route(key+'-sm')+' 1320w, '+route(key)+' 2400w'
    image.src=route(key)
    picture.append(image);pair.append(picture)
   }
   pair.style.backgroundImage='url("'+route(pick.id+'-thumb')+'")'
   shade.before(pair)
   pairs[i]=pair
   return pair
 }
 function activate(i){
   if(current===i)return
   pairAt(current).setAttribute('aria-hidden','true')
   pairAt(i).removeAttribute('aria-hidden')
   thumbs[current].setAttribute('aria-pressed','false')
   thumbs[i].setAttribute('aria-pressed','true')
   current=i
   const pick=picks[i]
   $('#shot-no').textContent=pick.n
   $('#shot-caption').textContent=pick.n+' / 05 · '+pick.label+' · '+pick.alt
   pulse($('#shot-no'))
 }
 // The through-line and type are fixed. Each negative takes the cut in its own
 // coordinates, so the original always meets the grade at exactly the handle.
 function develop(a,b,t){
   const focus=t<.5?a:b,moving=a!==b&&t>0&&t<1
   const wasMoving=hero.classList.contains('shifting'),changed=focus!==current
   if(!moving&&!wasMoving&&!changed&&visiblePhotos.length===1&&!pairs[focus].hidden)return
   const now=moving?[a,b]:[focus]
   for(const i of visiblePhotos)if(!now.includes(i)){
    const p=pairs[i];p.hidden=true;p.style.removeProperty('transform');p.style.removeProperty('--shift')
   }
   const distance=geometry?.w||hero.clientWidth
   const offset=Math.round(t*distance*devicePixelRatio)/devicePixelRatio
   for(const i of now){
    const p=pairAt(i)
    if(p.hidden)p.hidden=false
    if(moving){
     const x=(i===a?offset:offset-distance)*(b<a?-1:1)
     p.style.transform='translate3d('+x+'px,0,0)'
     p.style.setProperty('--shift',x+'px')
    }else{
     p.style.removeProperty('transform');p.style.removeProperty('--shift')
    }
   }
   visiblePhotos=now
   hero.classList.toggle('shifting',moving)
   if(changed)activate(focus)
   if(!mainSlider.touched){
    mainSlider.cancel()
    lastLayout=mix(startSplit(a),startSplit(b),t)
    if(Math.abs(lastLayout-mainSlider.split)>.001||!moving)mainSlider.set(lastLayout,moving)
   }
   hero.style.setProperty('--wound',mix(a,b,t)/fullReel)
   if(moving)selectThumb.follow(a,b,t)
   else{selectThumb(focus,true);mainSlider.lens()}
 }
 const camera=transport(present)
 function chooseSample(i){
   const from=current
   cutAfter(fullReel)
   camera.choose(from,i,run*i/fullReel,0,develop)
   if(reduced()&&viewName==='grade'){setScreen(baseShot(),screen.alt);deskShot=baseShot()}
 }
 thumbs.forEach((el,i)=>el.onclick=()=>chooseSample(i))
 keySelect(reel,thumbs,()=>current,chooseSample)

 // The center window remains interactive. Only the window entering / leaving
 // the viewport is a second, inaccessible projection of the native capture.
 const projection=document.createElement('div'),ghost=new Image()
 projection.className='studio-frame studio-pass';projection.hidden=true
 projection.setAttribute('aria-hidden','true');projection.inert=true
 ghost.alt='';ghost.sizes=screen.sizes;ghost.draggable=false
 projection.append(ghost);frame.after(projection)
 const workspaceShot=i=>i===0?baseShot():panels[i].dataset.view
 let projected=''
 function project(i){
   const key=workspaceShot(i)
   if(projected===key)return
   if(key==='glass'){ghost.removeAttribute('srcset');ghost.src=still}
   else setScreen(key,'',ghost)
   projected=key
 }
 function slideWindow(node,x){
   const d=Math.abs(x),w=geometry.fw,gap=clamp(w*.038,14,51)
   const lift=1-.062*smooth(d)
   const dx=(w+gap)*x
   node.style.transform='translate3d('+dx.toFixed(2)+'px,0,0) scale('+lift.toFixed(5)+')'
   node.style.opacity=1-ramp(d,.55,.995)
 }
 function centerWindow(){
   if(!grid.classList.contains('shifting'))return
   grid.classList.remove('shifting');projection.hidden=true
   frame.style.opacity='';frame.style.transform=''
   if(!scrub)glide(activePanel,true)
 }
 function showWindows(a,b,t,direct=false){
   const lead=!direct&&t<.5
   const focus=lead?a:b,adjacent=lead?b:a
   const moving=a!==b&&(direct||t>0)&&t<1
   if(activePanel!==focus||viewName!==panels[focus].dataset.view||(focus===0&&deskShot!==baseShot())){
    selectView(focus,true,!direct)
    pulse(caption)
   }
   if(!moving){centerWindow();return}
   project(adjacent)
   projection.hidden=false;grid.classList.add('shifting')
   const sign=b<a?-1:1
   slideWindow(frame,sign*(lead?t:t-1))
   slideWindow(projection,sign*(lead?t-1:t))
   if(!scrub)glide.follow(a,b,t)
 }
 function chooseView(i){
   const from=activePanel
   if(reduced()){selectView(i);return}
   camera.choose(from,i,mix(stage,finale,i/deskEnd),deskStart,showWindows)
   if(i===from&&i===deskEnd)selectView(i)
 }
 // Request just the neighbour at rest and the next few during travel. Avoid
 // swapping in a new shot partway through a slow network decode.
 const warmed=new Set()
 function warmShot(i){
   if(i<1||i>fullReel||warmed.has(i))return
   warmed.add(i)
   for(const img of $$('img',pairAt(i)))img.decode().catch(()=>{})
 }
 function warmView(i){
   if(i<0||i>deskEnd)return
   const key=workspaceShot(i)
   if(warmed.has(key))return
   warmed.add(key)
   if(key==='glass'&&!navigator.connection?.saveData&&!reduced())glass.preload='auto'
   decode(key==='glass'?still:studioURL(key,innerWidth*devicePixelRatio*.91<1080)).catch(()=>{})
 }
 function prepareNext(){
   if(!reduced()&&!navigator.connection?.saveData&&scrollY<run)warmShot(1)
 }
 if(document.readyState==='complete')prepareNext()
 else window.addEventListener('load',prepareNext,{once:true})

 // Calculate the exact photo rectangle inside each native screenshot. The two
 // layers use the same origin and scale until the grain of the photo disappears.
 const title=$('.stage-head'),stageBar=$('.stage-bar')
 const clearPose=pair=>{
   for(const prop of ['width','height','left','right','top','bottom','transform','clip-path','--split','--shift'])pair.style.removeProperty(prop)
 }
 function calibrate(){
  const pair=pairs[current]
  // A cached navigation may restore scrollY before either stylesheet is applied.
  // Never calculate the crop from the unstyled stack of intrinsic image sizes.
  if(!pair||getComputedStyle(grid).display!=='grid'||!hero.clientHeight||!frame.clientWidth)return
  if(hero.classList.contains('in-flight'))clearPose(pair)
  const w=hero.clientWidth,h=hero.clientHeight,pw=pair.offsetWidth,ph=pair.offsetHeight
  const fw=frame.clientWidth,fh=frame.clientHeight
  const left=frame.offsetLeft+grid.offsetLeft,top=frame.offsetTop+grid.offsetTop
  // Reserve the free space above the screenshot on tablets and compact windows.
  studio.style.setProperty('--room',Math.max(0,top-66)+'px')
  studio.style.setProperty('--shot-bottom',top+fh+'px')
  studio.classList.toggle('roomy',h-top-fh>256&&w<=900)
  title.classList.toggle('fits',top>164)
  const ratio=picks[current].ratio
  const cw=fw*Math.min(1088,706*ratio)/1440,ch=cw/ratio
  const cx=fw*564/1440-cw/2,cy=fh*414/936-ch/2
  const tall=portrait.matches&&current===0
  const art=tall?2/3:ratio
  const sw=Math.max(pw,ph*art),sh=sw/art
  const [ox,oy]=getComputedStyle($('img',pair)).objectPosition.split(' ').map(v=>parseFloat(v)/100)
  const sx=(pw-sw)*ox+pair.offsetLeft,sy=(ph-sh)*oy+pair.offsetTop
  const crop=tall?.378-(ch*art/cw)*.292:0,tail=tall?1-crop-ch*art/cw:0
  const factor=sw/cw
  geometry={w,h,fw,top,left,sw,sh,sx,sy,cx,cy,fx:left+cx,fy:top+cy-crop*cw/art,crop,tail,factor,pair}
  if(!hero.classList.contains('shifting')&&!mainSlider.touched&&startSplit()!==lastLayout){mainSlider.cancel();mainSlider.set(startSplit());lastLayout=startSplit()}
 }
 function measure(){
  if(reduced())cutAfter(fullReel)
  readStops()
  calibrate()
  compose(true)
 }
 let rise=0
 function compose(reset=false){
  if(!geometry||(!stage&&!reduced()))return
  const y=Math.max(0,scrollY),h=geometry.h,calm=reduced()
  // Ease the pinned content from rest into the natural speed of the paper.
  // Sticky positioning supplies the other half of the curve after release.
  const band=h*.115,d=y-(journey.offsetHeight-h)
  const lift=calm?0:Math.max(0,band-Math.abs(d))**2/(4*band)
  if(lift!==rise){
   rise=lift
   if(rise)studio.style.setProperty('--tail-y',(-rise).toFixed(3)+'px')
   else studio.style.removeProperty('--tail-y')
  }
  if(calm){
   camera.stop()
   present(current,reset)
   return
  }
  const index=y<=run?(run?photoEnd*clamp(y/run):0):y>=stage?
    deskStart+deskEnd*clamp((y-stage)/(finale-stage)):
    photoEnd+factor(y,run+h*.09,stage-h*.075)
  if(y>run+1)departed=true
  camera.read(index,reset)
  if(y>0&&y<run){
   warmShot(Math.floor(index)+1);warmShot(Math.floor(index)+2)
   if(index>photoEnd-1)warmView(0)
  }else if(y>=stage&&y<finale+h){
   const i=index-deskStart
   warmView(Math.floor(i)+1);warmView(Math.floor(i)+2);warmView(Math.ceil(i)-1)
  }else if(y>=run&&y<stage)warmView(1)
  if(viewName==='glass'&&y<finale+h*1.42)previewGlass()
 }
 function present(index,reset=false){
  const calm=reduced(),p=calm?0:clamp(index-photoEnd)
  const phase=calm?'quiet':p===0?'hero':p>=1?'studio':'travel'
  const onReel=!calm&&p<.045
  if(mast.classList.contains('on-reel')!==onReel){
   mast.classList.toggle('on-reel',onReel)
   mast.classList.toggle('scrolled',!onReel&&scrollY>26)
  }
  if(phase!==prevPhase){
   if(prevPhase==='studio'||calm){
    centerWindow()
    if(!calm)showWindows(0,0,0)
   }
   if(calm)develop(current,current,0)
   else if(p>0){
    develop(photoEnd,photoEnd,0)
    if(geometry.pair!==pairs[current])calibrate()
   }
  }
  if(phase==='travel'&&(viewName!=='grade'||deskShot!==baseShot()))selectView(0,true)
  zoom(p,phase,calm,reset)
  if(phase==='hero'){
   develop(Math.floor(index),Math.ceil(index),index%1)
   if(departed&&photoEnd<fullReel&&scrollY<=run)cutAfter(fullReel)
  }
  if(phase==='studio'){
   const i=index-deskStart
   showWindows(Math.floor(i),Math.ceil(i),i%1)
  }
 }
 function zoom(p,phase,calm,reset){
  const {w,h,top,left,sw,sh,sx,sy,cx,cy,fx,fy,crop,tail,factor,pair}=geometry
  if(phase===prevPhase&&(p===0||p===1)&&!reset)return
  if(prevPhase!==phase||reset){
   const moving=phase==='travel'
   hero.classList.toggle('in-flight',moving)
   studio.classList.toggle('in-flight',moving)
   if(!moving){
    if(!hero.classList.contains('shifting'))clearPose(pair)
    hero.style.removeProperty('--split')
    mainSlider.set(mainSlider.split)
    hero.style.opacity='';hero.style.removeProperty('--copy-alpha')
    hero.style.removeProperty('--shade-alpha')
    hero.style.removeProperty('--intro-shift')
    frame.style.transform='none'
    stageBar.style.cssText=title.style.cssText=''
   }else{
    mainSlider.cancel()
    pair.getAnimations().forEach(a=>a.cancel())
    pair.style.cssText='width:'+sw+'px;height:'+sh+'px;left:'+sx+'px;top:'+sy+'px;right:auto;bottom:auto'
   }
   prevPhase=phase
  }
  const active=calm||p>.67, cover=calm||p<.815
  studio.classList.toggle('visible',active);studio.inert=!active
  hero.inert=!calm&&p>.22
  hero.style.visibility=cover?'visible':'hidden'
  if(phase==='travel'){
    const hide=ramp(p,0,.15),edge=ramp(p,0,.21),wide=ramp(p,.16,.91)
    const s=Math.pow(factor,1-wide)
    const blend=factor>1.001?clamp((factor-s)/(factor-1)):wide
    const lx=mix(sx,fx,blend),ly=mix(sy,fy,blend)
    const tx=lx-cx*s-left,ty=ly+crop*sh*s/factor-cy*s-top
    hero.style.setProperty('--copy-alpha',1-hide)
    hero.style.setProperty('--intro-shift',-48*hide+'px')
    // The expanded photo can be much wider than the viewport (especially on phones).
    // Keep its crop on the divider until the divider leaves the screen.
    const cut=w*(1-edge)*mainSlider.split/100
    hero.style.setProperty('--split',cut+'px')
    pair.style.setProperty('--split',edge===1?'0%':100*clamp((cut-lx)/(sw*s/factor))+'%')
    hero.style.setProperty('--shade-alpha',1-edge)
    // Cross-fade only after both rectangles meet at the same pixels.
    hero.style.opacity=1-ramp(p,.53,.8)
    pair.style.transform='translate3d('+(lx-sx)+'px,'+(ly-sy)+'px,0) scale('+(s/factor)+')'
    if(crop)pair.style.clipPath='inset('+(crop*100*ramp(p,.14,.68))+'% 0 '+(tail*100*ramp(p,.14,.68))+'%)'
    frame.style.transform='translate3d('+tx+'px,'+ty+'px,0) scale('+s+')'
    const show=ramp(p,.68,.97)
    stageBar.style.opacity=title.style.opacity=expand.style.opacity=show
    stageBar.style.transform='translate3d(0,'+((1-show)*46)+'px,0)'
    title.style.transform='translate3d(0,'+((1-show)*-32)+'px,0)'
  }else expand.style.opacity=''
 }
 window.addEventListener('scroll',tick(()=>compose()),{passive:true})
 const remeasure=tick(measure)
 window.addEventListener('resize',remeasure)
 function restoreStage(){
  measure()
  if(geometry)openLinkedFilm()
 }
 const dimensions=new ResizeObserver(restoreStage)
 dimensions.observe(hero)
 dimensions.observe(frame)
 window.addEventListener('load',restoreStage)
 window.addEventListener('pageshow',restoreStage)
 document.addEventListener('visibilitychange',()=>{if(!document.hidden)restoreStage()})
 window.addEventListener('phosmotion',()=>{if(reduced()){autoplay=false;glassSteps.hidden=true;playback()}measure()})
 // A direct link should open the recording exactly once, after the editor lands.
 let linkedFilm=location.hash==='#glass'
 function openLinkedFilm(){
  if(!geometry||!linkedFilm||location.hash!=='#glass'||(!reduced()&&scrollY<finale-3))return
  linkedFilm=false
  compose(true)
  if(viewName!=='glass')selectView(deskEnd,true,true)
 }
 const filmReady=tick(openLinkedFilm)
 window.addEventListener('scroll',filmReady,{passive:true})
 window.addEventListener('hashchange',()=>{linkedFilm=location.hash==='#glass';filmReady()})
 window.addEventListener('phosanchor',e=>{
  linkedFilm=e.detail==='glass'
  if(e.detail==='workspace'&&!reduced()&&prevPhase==='hero'){
   cutAfter(current);camera.park(photoEnd)
   window.scrollTo({top:run,behavior:'instant'})
  }
 })
 window.addEventListener('phosarrive',e=>{
  if(!['workspace','glass'].includes(e.detail))return
  compose(true)
  if(e.detail==='glass')openLinkedFilm()
  studio.setAttribute('tabindex','-1')
  if(!studio.inert)studio.focus({preventScroll:true})
 })
 if(!reduced()&&['#workspace','#refine'].includes(location.hash))cutAfter(0)
 measure()
 if(!location.hash||location.hash==='#top')mainSlider.intro(90)
 // Never keep the entrance keyframes when a WebKit tab is restored mid-animation.
 function finishEntrance(){
  if(!document.hidden&&!reduced()){
   const b=$('.hero-in h1 b')
   // If the embedded view has not advanced its CSS clock, keep content readable.
   if(b.getAnimations().some(a=>a.animationName==='rise'&&a.playState==='running'&&a.currentTime<190))
    document.documentElement.classList.add('timing-fallback')
  }
  hero.classList.add('entered')
 }
 setTimeout(finishEntrance,1750)
 window.addEventListener('pageshow',e=>{if(e.persisted){finishEntrance();mainSlider.cancel()}})
 document.addEventListener('visibilitychange',()=>{if(document.hidden){finishEntrance();mainSlider.cancel()}})
 // An edge-to-edge proof with the original and graded frame in identical crops.
 const proof=$('.look-dialog'),cover=$('.look-picture',proof)
 const fullSlider=comparison(cover,50)
 let proofIndex=0,proofSeq=0
 function fitProof(){
  const ratio=picks[proofIndex].ratio
  const landscape=innerWidth>innerHeight&&innerHeight<511
  const maxH=landscape?innerHeight*.87:innerHeight-$('.look-footer',proof).offsetHeight-(innerWidth<680?70:58)
  const size=Math.min(innerWidth*(landscape?.575:innerWidth<680?1:.935),maxH*ratio,1880)
  cover.style.width=size+'px';cover.style.height=size/ratio+'px'
  fullSlider.lens()
 }
 function showProof(i){
   const seq=++proofSeq
   const p=picks[proofIndex=(i+picks.length)%picks.length]
   $('#modal-name').textContent=p.n+'   /   '+p.label+(en?'':' · '+p.title)
   $('.look-footer p').textContent=p.note
   $('.look-buttons a',proof).href=root+'presets/'+p.title+'.xmp'
   if(!proof.open)proof.showModal()
   fitProof()
   const images=$$('img',cover)
   images[0].alt=p.alt
   images.forEach((img,j)=>{img.src=route(p.id+(j?'-before':''))})
   fullSlider.set(50)
   Promise.all(images.map(i=>i.decode())).then(()=>{
     if(seq!==proofSeq)return
     fitProof()
     if(!reduced())cover.animate([{opacity:.55},{opacity:1}],{duration:450,easing:'ease-out'})
   }).catch(()=>{})
 }
 $$('.print').forEach((card,i)=>card.onclick=()=>showProof(i))
 for(const link of $$('[data-contact]'))link.addEventListener('click',ev=>{
   if(ev.metaKey||ev.ctrlKey||ev.altKey||ev.shiftKey||ev.button)return
   ev.preventDefault()
   showProof(Number(link.dataset.contact))
 })
 function linkedProof(){
   const i=picks.findIndex(p=>location.hash==='#proof-'+p.id)
   if(i>=0&&!proof.open)showProof(i)
 }
 window.addEventListener('load',linkedProof)
 window.addEventListener('hashchange',linkedProof)
 $('[data-prev]',proof).onclick=()=>showProof(proofIndex-1)
 $('[data-next]',proof).onclick=()=>showProof(proofIndex+1)
 $('.expand-photo').onclick=()=>showProof(current)
 proof.addEventListener('keydown',e=>{
   if(e.target.tagName==='INPUT')return
   if(e.key==='ArrowLeft'||e.key==='ArrowRight'){e.preventDefault();showProof(proofIndex+(e.key==='ArrowLeft'?-1:1))}
 })
 window.addEventListener('resize',()=>{if(proof.open)fitProof()})


 // All 21 states and RGB histograms were rendered once by Phos on this Mac.
 // Never infer AI output from CSS filters or send an image to a service.
 const ai=JSON.parse($('#ai-data').textContent)
 const amount=$('#amount'),examples=$$('[data-example]'),output=$('.amount output'),hold=$('.hold')
 const svg=$$('.hist path'),stats=$$('.ai-values dd'),aiScreen=$('#ai-result')
 let sample='fox',amountState=ai.fox[4],previous=100,activeAI=0,movingHist
 const aiSource=(name,v)=>route('auto-'+name+'-'+v)
 const fmt=(n,i)=>{
  const digits=i===0?2:1,rounded=Number(n.toFixed(digits))
  return (rounded>0?'+':'')+rounded.toFixed(digits)
 }
 function drawGraph(state){
  svg.forEach((el,i)=>el.setAttribute('d','M0 100 '+state.bins[i].map((value,j)=>'L'+(3*j)+' '+(100-value)).join('')+' L285 100 Z'))
  stats.forEach((dd,i)=>dd.textContent=fmt(state.props[i],i))
 }
 function updateAI(following=false){
  const level=+amount.value,before=level===0
  const target=ai[sample][level/25],src=aiSource(sample,level)
  const seq=++activeAI
  amount.style.setProperty('--amount',level/1.5+'%')
  amount.setAttribute('aria-valuetext',level+'%')
  output.value=level+'%'
  $('.ai-hint').hidden=!before
  hold.setAttribute('aria-pressed',String(before))
  $('span',hold).textContent=before?t('查看初修','Show edit'):t('对比原片','Show original')
  examples.forEach(el=>el.setAttribute('aria-pressed',String(el.dataset.example===sample)))
  const display=()=>{
   if(seq!==activeAI)return
   const state=amountState,old=aiScreen.getAttribute('src')
   if(src!==old){
    if(!reduced()&&(following||!old.includes('auto-'+sample+'-'))&&aiScreen.complete&&aiScreen.naturalWidth){
      if(following)$$('.ai-ghost').forEach(n=>n.remove())
      const ghost=aiScreen.cloneNode(false);ghost.alt='';ghost.removeAttribute('id');ghost.className='ai-ghost'
      aiScreen.after(ghost)
      const a=ghost.animate([{opacity:1},{opacity:0}],{duration:following?210:440,easing:'ease-out'})
      retire(ghost,a)
    }
    aiScreen.src=src;aiScreen.alt=examples.find(n=>n.dataset.example===sample).getAttribute('aria-label')+' · '+level+'%'
   }
   movingHist?.()
   movingHist=animate(following?214:300,z=>{
    amountState={props:target.props.map((n,i)=>mix(state.props[i],n,z)),bins:target.bins.map((ch,i)=>ch.map((n,j)=>Math.round(mix(state.bins[i][j],n,z))))}
    drawGraph(amountState)
   })
  }
  if(src===aiScreen.getAttribute('src'))display()
  else decode(src).then(display).catch(()=>{if(seq===activeAI)output.value=t('加载失败','Unavailable')})
 }
 function prefetch(){
  for(const state of ai[sample])decode(aiSource(sample,state.amount)).catch(()=>{})
 }
 const nearAI=new IntersectionObserver(entries=>{
   if(entries.some(e=>e.isIntersecting)){prefetch();nearAI.disconnect()}
 },{rootMargin:'350px 0px'})
 nearAI.observe($('.ai-demo'))
 examples.forEach(button=>button.onclick=()=>{
   if(sample===button.dataset.example)return
   sample=button.dataset.example
   $('[data-tip]').textContent=button.dataset.note
   if(!+amount.value)amount.value=previous
   updateAI();prefetch()
 })
 amount.oninput=()=>{
  if(+amount.value)previous=+amount.value
  updateAI()
 }
 hold.onclick=()=>{
  if(+amount.value){previous=+amount.value;amount.value=0}
  else amount.value=previous
  updateAI()
 }
 $('.ai-reset').onclick=()=>{previous=100;amount.value=100;updateAI()}
 drawGraph(amountState)
 window.addEventListener('pageshow',()=>{
  if(!activeAI&&Number(amount.value)!==100){previous=+amount.value||100;updateAI()}
 })
 // Manual control always wins, including a keyboard or assistive-tech change.
 let owned=false,rolling=false
 const autoDemo=$('[data-auto]')
 for(const ev of ['pointerdown','focusin','input','click']){
   autoDemo.addEventListener(ev,e=>{if(e.target.closest('input,button'))owned=true},{capture:true,passive:true})
 }
 window.Phos.previewAmount=level=>{
   if(owned)return
   if(level==null){
    if(!rolling)return
    level=100;rolling=false
   }else rolling=true
   if(+amount.value===level)return
   amount.value=level
   if(level)previous=level
   updateAI(true)
 }
 // Native details retain readable content in text-only and script-free modes.
 const steps=$$('.step-list details'),workflow=$('.flow-frame'),flowImage=$('img',workflow)
 let stepSeq=0
 steps.forEach((el,i)=>el.addEventListener('toggle',()=>{
  if(!el.open)return
  for(const other of steps)if(other!==el)other.open=false
  const key=el.dataset.step,seq=++stepSeq
  const small=studioURL(key,true),big=studioURL(key)
  decode(innerWidth*devicePixelRatio*.64>1080?big:small).then(()=>{
   if(seq!==stepSeq)return
   $$('.old-step',workflow).forEach(old=>old.remove())
   const old=flowImage.cloneNode(false)
   if(!reduced()){
    old.className='old-step';old.alt='';flowImage.after(old)
    const a=old.animate([{opacity:1,transform:'translateY(0)'},{opacity:0,transform:'translateY(-8px)'}],{duration:315,easing:'cubic-bezier(.4,0,.15,1)'})
    retire(old,a)
   }
   flowImage.alt=$('summary',el).innerText.trim().replace(/^0[0-9]\s*/,'')
   flowImage.srcset=small+' 1080w, '+big+' 2400w';flowImage.src=big
   workflow.dataset.viewer=big
   $('.loupe img',workflow).src=big
  }).catch(()=>{})
 }))
 for(const card of $$('.print')){
  card.addEventListener('pointermove',ev=>{
   if(reduced()||!fine.matches)return
   const r=card.getBoundingClientRect()
   const x=clamp((ev.clientX-r.left)/r.width),y=clamp((ev.clientY-r.top)/r.height)
   card.style.setProperty('--ry',(x-.5)*-11+'deg')
   card.style.setProperty('--rx',(y-.5)*9+'deg')
   card.style.setProperty('--gx',x*100+'%');card.style.setProperty('--gy',y*100+'%')
  })
  card.onpointerleave=()=>{card.style.removeProperty('--rx');card.style.removeProperty('--ry')}
 }
})()
