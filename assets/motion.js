/* Phos · scroll studies. Layout reads come before paint, and the browser owns scrolling. */
(() => {
 'use strict'
 const { $, $$, en, root, reduced, fine, tick, mix, clamp, decode } = window.Phos
 const html=document.documentElement, mast=$('.mast'), meter=$('.meter')
 const scenes=[], watches=new Set(), reflow=[]
 const px=n=>+n.toFixed(2)+'px', unit=n=>+n.toFixed(4)
 const smooth=n=>n*n*(3-2*n), progress=(x,a,b)=>clamp((x-a)/(b-a))
 const ramp=(x,a,b)=>smooth(progress(x,a,b))
 const put=(node,k,v)=>{if(node.style.getPropertyValue(k)!==String(v))node.style.setProperty(k,v)}
 const rect=el=>el.getBoundingClientRect()
 // Out-of-view scenes get one final frame, including on keyboard and anchor jumps.
 function scene(node,read,reset,bleed=120){
  if(!node)return
  watches.add(node)
  let side
  scenes.push((h,dirty)=>{
   if(reduced()){
    if(side!=='off')reset?.()
    side='off'
    return
   }
   const r=rect(node),next=r.top>h+bleed?-1:r.bottom< -bleed?1:0
   if(next&&next===side&&!dirty)return
   side=next
   return read(r,h,next)
  })
 }
 const lab=$('.lab')
 if(lab){
  const pin=$('.lab-pin'),plate=$('.plate'),gallery=$('#presets'),tray=$('.presets'),prints=$('.prints'),silver=$('[data-look="3"]')
  // Read the slot, never the hover transform of the card. Use native CSS crop at both ends.
  const train=$$('img',plate)
  let warming=false
  const warm=()=>{
   if(warming)return
   warming=true
   train.forEach(img=>{img.loading='eager';img.decode().catch(()=>{})})
  }
  watches.add(prints)
  // Never let a transparent projection absorb a press on a visible print.
  // If the train is still on the way into the deck it is already the Silver button.
  plate.addEventListener('click',()=>silver.click())
  gallery.addEventListener('focusin',e=>{
   if(!e.target.matches('button:focus-visible,a:focus-visible')||!lab.classList.contains('merging'))return
   if(!lab.classList.contains('browsable'))gallery.scrollIntoView({behavior:'instant',block:'start'})
  })
  scene(lab,(r,h,side)=>{
   if(side)return ()=>{pin.style.visibility='hidden';lab.classList.remove('merging','browsable');put(prints,'--spread',1)}
   const box=rect(pin),W=box.width,H=box.height
   if(!H)return
   const g=rect(gallery),d=g.top-box.top
   const enter=ramp(r.top,H*.88,0),reveal=ramp(d/H,1.83,1.01)
   const slot=rect(prints),rw=silver.offsetWidth,rh=silver.offsetHeight
   // The deck has perspective, so the offset parent is the deck itself.
   const targetLeft=slot.left-box.left+silver.offsetLeft
   const targetTop=slot.top-rect(tray).top+silver.offsetTop
   const end=clamp(Math.min(H*.184,H-targetTop-rh-12),79,164)
   const m=ramp(d,Math.max(H*.927,end+140),end)
   const padding=(1-enter)*Math.min(50,W*.057),radius=Math.min(13,W<900?W*.022:13)
   const left=m*targetLeft+padding,top=m*(targetTop+end)
   const width=mix(W,rw,m)-2*padding,height=mix(H,rh,m)
   const light=ramp(reveal,0,.045)*ramp(reveal,1,.95)
   return ()=>{
    warm()
    const merging=m<.99999
    lab.classList.toggle('merging',merging)
    lab.classList.toggle('browsable',merging&&m>.635)
    pin.style.visibility=merging?'visible':'hidden'
    put(prints,'--spread',merging?unit(ramp(m,.46,.975)):1)
    if(!merging)return
    plate.style.transform=`translate3d(${px(left)},${px(top)},0)`
    plate.style.width=px(width);plate.style.height=px(height)
    plate.style.borderRadius=px(m*radius+(1-enter)*20)
    put(plate,'--cut',+(100-100*reveal).toFixed(3)+'%')
    put(plate,'--knife',unit(light))
    put(pin,'--rise',px((1-enter)*54-m*70))
    put(pin,'--notation',unit(ramp(enter,.15,1)*ramp(m,.17,0)))
    put(tray,'--shuttle',px((end-d)*ramp(m,.29,.84)))
    put(tray,'--headline',unit(ramp(m,W>900?.59:.76,W>900?.79:.9)))
    put(tray,'--button',unit(ramp(m,.832,.974)))
    put(tray,'--others',unit(ramp(m,.43,.77)))
   }
  },()=>{
   lab.classList.remove('merging','browsable');pin.style.visibility=''
   put(prints,'--spread',1)
  },620)
 }
 const sky=$('.outro'),day=$('.day')
 if(sky){
  const layers=$$('.sky',sky)
  scene(sky,(r,h)=>{
   const p=clamp((h-r.top)/(h+r.height))
   const sun=ramp(r.top,h*.96,Math.max(75,h*.21))
   return ()=>{
    layers.forEach(el=>{el.style.transform='translate3d(0,'+unit((p-.5)*17)+'%,0)'})
    put(sky,'--dawn',unit(sun))
    day.style.opacity=unit(1-sun)
   }
  },()=>{
   layers.forEach(el=>el.style.transform='')
   sky.style.removeProperty('--dawn')
  })
 }
 const sheet=$('#studio'),flow=$('#workflow')
 if(sheet&&flow){
  const grid=$('.studio-grid'),demo=$('[data-auto]'),caption=$('.figure-note')
  scene(sheet,(r,h)=>{
   const open=ramp(r.top,h,h*.14)
   return ()=>{
    put(sheet,'--leaf',px((1-open)*Math.min(50,innerWidth*.068)))
    put(sheet,'--heading-y',px((1-open)*54))
    put(grid,'--studio-size',unit(1-.055*open))
   }
  })
  scene(demo,(r,h,side)=>{
   const enter=ramp(r.top,h*1.04,h*.19),captionStart=ramp(r.bottom,h*1.19,h*.86)
   const finish=clamp((h-r.height)*.32,.075*h,.2*h)
   const p=ramp(r.top,h*(innerWidth>900?.77:.64),finish)
   const level=Math.round(4*p)*25
   const drag=Math.abs(Math.sin(p*4*Math.PI))**2
   return ()=>{
    put(demo,'--easel',unit(1.079-enter*.079))
    put(demo,'--halo',px(drag*4))
    put(caption,'--caption',unit(.45+.55*captionStart))
    if(side!==-1)window.Phos.previewAmount?.(level)
   }
  },()=>window.Phos.previewAmount?.(null),260)
  const sheetEnd=$('#mask-trial')||flow
  scene(document.querySelector('main'),()=>{
   const lit=rect(sheet).top<40&&rect(sheetEnd).bottom>40
   return ()=>mast.classList.toggle('daylight',lit)
  },()=>mast.classList.remove('daylight'))
  inspectFlow(flow)
 }
 function inspectFlow(section){
  const page=$('.wrap',section),list=$('.step-list',page),steps=$$('details',list)
  const frame=$('.flow-frame',page),scope=$('.loupe',page),glass=$('img',scope)
  const stops=[
   [.186,.363,.238,.363],   // ratings in the first row
   [.866,.438,.853,.568], // auto, then exposure
   [.225,.66,.43,.66],    // the centre and edge of the radial mask
   [.405,.345,.432,.595]  // output type, then quality
  ]
  let space=0,lead=0,manual=false,focus=null,loaded=false,chosen=-1
  let W=0,H=0,D=0,zoom=2
  watches.add(page);watches.add(frame)
  const warm=()=>{
   if(loaded)return
   loaded=true
   for(const step of steps)decode(root+'images/studio/'+(en?'en-':'')+step.dataset.step+'.webp').catch(()=>{})
  }
  // A changing paragraph must not change the length of a wheel gesture.
  // Measure all four at this font size, outside the accessible document.
  let metrics=''
  function measureParagraphs(){
   const p=getComputedStyle($('p',steps[0]))
   const key=[list.clientWidth,p.fontSize,p.lineHeight,p.paddingBottom,p.paddingLeft].join('/')
   if(key===metrics)return
   metrics=key
   const sample=list.cloneNode(true)
   sample.inert=true;sample.setAttribute('aria-hidden','true')
   sample.style.cssText='position:absolute;left:0;top:0;pointer-events:none;visibility:hidden;width:'+list.clientWidth+'px;--lines:0px'
   for(const item of $$('details',sample)){item.removeAttribute('name');item.open=true}
   list.after(sample)
   const tallest=Math.max(...$$('details p',sample).map(p=>p.offsetHeight))
   sample.remove()
   put(list,'--lines',px(tallest))
  }
  reflow.push(()=>{
   if(reduced()){
    section.classList.remove('is-pinned');metrics='';space=0
    return
   }
   measureParagraphs()
   const vh=$('.lab-pin')?.offsetHeight||innerHeight
   W=frame.offsetWidth;H=frame.offsetHeight
   zoom=W<460?2.42:2.16
   D=Math.min(W*(W<460?.33:.266),217)
   put(scope,'--diameter',px(D));put(scope,'--magnified',px(W*zoom))
   // If the whole chapter doesn't fit, keep the normal, clickable accordion.
   const content=page.offsetHeight,top=Math.floor((vh+62-content)*.5)
   space=top>=75&&W>0?Math.round(vh*(W<460?1.14:1.26)):0
   section.classList.toggle('is-pinned',!!space)
   put(section,'--stop-y',px(top));put(section,'--distance',px(space))
   lead=(parseFloat(getComputedStyle(section).paddingTop)||0)-top
  })
  list.addEventListener('click',ev=>{
   if(!ev.target.closest('summary'))return
   manual=true;focus=null
   queueMicrotask(redrawFlow)
  },true)
  // Direct inspection works on a trackpad or mouse, without trapping a touch scroll.
  frame.addEventListener('pointermove',ev=>{
   if(!fine.matches||reduced()||ev.pointerType==='touch'||!ev.movementX&&!ev.movementY)return
   const b=rect(frame)
   focus=[clamp((ev.clientX-b.left)/b.width),clamp((ev.clientY-b.top)/b.height)]
   redrawFlow()
  })
  frame.addEventListener('pointerleave',()=>{if(focus){focus=null;redrawFlow()}})
  window.addEventListener('scroll',()=>{focus=null},{passive:true})
  function redrawFlow(){redraw()}
  const sample=(k,p)=>[mix(stops[k][0],stops[k][2],p),mix(stops[k][1],stops[k][3],p)]
  // Keep both the lens rim and the enlarged texture attached to the same pixel.
  function loupe([x,y],fade){
   const l=clamp(x*W-D/2,0,W-D),t=clamp(y*H-D/2,0,H-D)
   const dx=clamp(x*W*zoom-D/2,0,W*zoom-D),dy=clamp(y*H*zoom-D/2,0,H*zoom-D)
   scope.style.transform=`translate3d(${px(l)},${px(t)},0) scale(${unit(.77+.23*fade)})`
   glass.style.transform=`translate3d(${px(-dx)},${px(-dy)},0)`
   scope.style.opacity=unit(fade)
  }
  scene(section,(r,h,side)=>{
   if(side&&side===-1&&!loaded)return
   const top=rect(page).top,bottom=rect(page).bottom
   const p=space?clamp((-r.top-lead)/space):clamp((h-top)/(h+page.offsetHeight))
   const idx=Math.min(steps.length-1,Math.floor(4*p))
   const locked=manual||!space||list.contains(document.activeElement)&&document.activeElement.matches(':focus-visible')
   const active=locked?steps.findIndex(n=>n.open):idx
   const read=locked?p:4*p-active
   const z=ramp(read,.09,.93)
   const where=sample(Math.max(0,active),z)
   const retreat=ramp(bottom,h*.28,h*.72),enter=ramp(top,h*.97,h*.23)
   // A lens lifts briefly when moving to another part of the interface.
   const changing=locked?1:Math.min(active===0?1:ramp(read,0,.18),active===3?1:ramp(read,1,.86))
   return ()=>{
    if(side){
      manual=false;chosen=-1;scope.style.opacity=0;return
    }
    warm()
    if(active>=0&&!locked&&(chosen!==active||!steps[active].open))steps[active].open=true
    chosen=active
    for(let i=0;i<steps.length;i++)put(steps[i],'--read',unit(i===active?(locked?1:.04+.96*read):0))
    put(frame,'--screen',unit(.955+.045*enter))
    loupe(focus||where,focus?1:active<0?0:changing*enter*retreat)
   }
  },()=>{manual=false;focus=null;chosen=-1;scope.style.opacity=0},350)
 }
 // Reading pages. Avoid translating body copy, controls and search results.
 const title=$('.book-title')
 if(title)scene(title,(r,h)=>{
  const z=ramp(r.top,0,-r.height)
  return ()=>put(title,'--depth',unit(1+.065*z))
 })
 for(const link of $$('.chapter-menu a,.topics a')){
  const target=document.getElementById(link.hash.slice(1))
  if(target)scene(target,(r,h)=>{
   const k=progress(r.top,Math.max(177,h*.28),Math.max(177,h*.28)-r.height||-1)
   if(r.height)return ()=>put(link,'--chapter',unit(.1+.9*k))
  })
 }
 const latest=$('.latest')
 if(latest)scene(latest,(r,h)=>{
  const k=progress(r.top,h*.58,-r.height+h*.7)
  return ()=>put(latest,'--completed',unit(k))
 })
 for(const section of $$('.two-col,.on-mac,.release-screen')){
  const photo=$('.editor-photo',section)||section
  scene(section,(r,h)=>{
   const front=photo!==section?rect(photo).top:r.top
   const q=ramp(front,h*.99,h*.22)
   return ()=>{
    put(photo,'--drift',px((1-q)*27))
    put(photo,'--angle',unit((1-q)*4.5)+'deg')
    put(photo,'--proof-size',unit(.934+.066*q))
   }
  })
 }
 for(const a of $$('.feature-notes article')){
  scene(a,(r,h)=>{
   const z=ramp(r.top,h-.18*r.left,h*.6-.15*r.left)
   return ()=>put(a,'--measure',unit(z))
  })
 }
 for(const strip of $$('.contact-grid,.guidelooks')){
  const photos=Array.from(strip.children)
  scene(strip,(r,h)=>{
    const starts=photos.map((el,i)=>ramp(rect(el).top,h*.973-i%4*18,h*.57-i%4*20))
    return ()=>photos.forEach((el,i)=>{
     put(el,'--unroll',px(28*(1-starts[i])))
     put(el,'--turn',unit((i%4-1.5)*1.75*(1-starts[i]))+'deg')
    })
  })
 }
 for(const row of $$('.questions details,.past')){
  scene(row,(r,h)=>{
   if(!r.height)return
   const a=ramp(r.top,h,h*.64)
   return ()=>{
    put(row,'--line-in',unit(a))
    put(row,'--line-text',unit(.72+.28*a))
    put(row,'--line-shift',px((1-a)*-11))
   }
  })
 }
 const roll=$('.proof-roll')
 if(roll){
   const photos=$$('a',roll),end=$('.foot-note'),back=$('.back',end)
   scene(roll,(r,h)=>{
    const b=rect(end)
    const developed=ramp(r.top,h,Math.max(60,h-(b.bottom-r.top)*.96))
    const wound=ramp(b.top,h,h-b.height)
    return ()=>{
     photos.forEach((photo,i)=>put(photo,'--dense',unit(.8*ramp(developed,i*.112+.55,i*.112))))
     put(back,'--return',unit(100*wound)+'%')
     put(back,'--up',px((1-wound)*5))
    }
   })
 }
 // Work is event-driven. An idle page schedules no animation frames.
 let dirty=true
 function paint(){
  const h=innerHeight
  if(!h)return
  const jobs=scenes.map(read=>read(h,dirty))
  const progress=clamp(scrollY/Math.max(1,html.scrollHeight-h))
  dirty=false
  if(!reduced()){
   put(meter,'--meter',unit(progress))
   put(meter,'--stop',+(progress*100).toFixed(3)+'%')
  }
  for(const job of jobs)job?.()
 }
 const redraw=tick(paint)
 const measure=tick(()=>{
  for(const size of reflow)size()
  dirty=true;redraw()
 })
 function start(){
  html.classList.toggle('moving',!reduced())
  for(const size of reflow)size()
  dirty=true;paint();measure()
 }
 const resize=new ResizeObserver(measure)
 watches.add(document.body)
 for(const node of watches)resize.observe(node)
 for(const ev of ['scroll','scrollend','focusin','focusout','phosarrive'])window.addEventListener(ev,redraw,{passive:true})
 for(const ev of ['load','pageshow','resize','orientationchange','visibilitychange'])window.addEventListener(ev,measure)
 window.addEventListener('phosmotion',start)
 document.fonts?.ready.then(measure)
 start()
})()

