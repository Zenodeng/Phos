// The local exposure study is a browser preview, not Phos's RAW renderer.
(() => {
 'use strict'
 const { $, $$, clamp, reduced, tick, t, decode }=window.Phos
 const pressed=(el,on)=>el.setAttribute('aria-pressed',String(on))
 function value(slider,label){
  const {min,max,value}=slider
  slider.style.setProperty('--level',100*(value-min)/(max-min)+'%')
  slider.setAttribute('aria-valuetext',label)
  $('output',slider.parentElement).value=label
 }
 const work=$('[data-mask-demo]')
 if(!work)return
 const frame=$('.trial-canvas',work),point=$('.trial-point',work),edge=$('.trial-edge',work)
 const base=$('.trial-base',work),copy=$('.trial-effect img',work)
 const modes=$$('[data-shape]',work),samples=$$('[data-trial]',work)
 const amount=$('#mask-gain'),size=$('#mask-size'),soft=$('#mask-soft')
 const before=$('.trial-before',work),overlay=$('.trial-overlay',work),foot=$('.trial-foot',work)
 let side=1,controlsTop=false,clearance=70
 let linear=false,i=0,x=.46,y=.35,drag,revision=0,touched=false,report='',wide=0,tall=0,entered=false
 const origin=[[.454,.366],[.565,.654],[.476,.354]]
 const set=(key,v)=>frame.style.setProperty(key,v)
 function paint(){
  const w=wide,h=tall
  if(!w||!h)return
  const r=(linear?h:w)*size.value/100
  const gain=2**(amount.value/2.2)
  const px=x*w,py=y*h
  // A pin stays on its original side until the edge actually leaves the
  // photograph. Do not flip it at the midpoint or while it is being resized.
  const axis=linear?py:px,span=linear?h:w
  const room=sign=>sign>0?span-axis:axis
  if(!drag?.edge&&room(side)<r+12&&room(-side)>room(side))side*=-1
  const dist=Math.min(r,Math.max(1,room(side)-10))*side
  const hx=linear?px:px+dist,hy=linear?py+dist:py
  // Make the bottom of the photo usable on a narrow screen as well.
  const first=Math.min(py,hy),last=Math.max(py,hy)
  if(controlsTop?first<clearance||last<h-clearance-22:last>h-clearance&&first>clearance+5){
   controlsTop=!controlsTop
   foot.classList.toggle('top-pins',controlsTop)
  }
  set('--cx',x*100+'%');set('--cy',y*100+'%')
  set('--hx',hx+'px');set('--hy',hy+'px')
  set('--gain',gain.toFixed(4));set('--radius',r+'px')
  set('--core',100-soft.value+'%')
  if(linear){
   // Size marks the extent, feather changes the slope inside those guides.
   const f=+soft.value/100
   set('--knee',r*(.02+.48*f)+'px')
   set('--outer',f*.25);set('--inner',1-f*.25)
  }
  const pos=t('水平 ','Horizontal ')+Math.round(100*x)+'%, '+t('垂直 ','vertical ')+Math.round(y*100)+'%'
  if(pos!==report){$('#mask-pos').textContent=report=pos}
 }
 function sync(){
  const v=Number(amount.value)
  value(amount,(v>0?'+':'')+v.toFixed(2)+' EV')
  value(size,size.value+'%');value(soft,soft.value+'%')
  paint()
 }
 function updateExtent(){
  wide=frame.clientWidth;tall=frame.clientHeight
  clearance=Math.min(.33*tall,foot.offsetHeight+Math.max(13,Math.min(28,innerWidth*.016))+21)
  paint()
 }
 function compare(on){
  if(on&&(document.activeElement===point||document.activeElement===edge))before.focus({preventScroll:true})
  frame.classList.toggle('pristine',on)
  pressed(before,on)
  $('span',before).textContent=on?t('回到调整','After'):t('对比原图','Before')
 }
 function claim(){
  if(!touched){touched=true;set('--arrive','1')}
  if(frame.classList.contains('pristine'))compare(false)
 }
 function show(on){
  pressed(overlay,on)
  frame.classList.toggle('show-selection',on)
 }
 function reset(){
  side=1
  ;[x,y]=linear?[.50,.39]:origin[i]
  amount.value=linear?-.85:1;size.value=linear?25:20;soft.value=linear?85:68
  show(false);compare(false);sync()
 }
 function move(ev){
  if(!drag||drag.id!==ev.pointerId)return
  const px=ev.clientX-drag.left,py=ev.clientY-drag.top
  if(drag.edge){
   size.value=Math.round(100*Math.abs(linear?py/tall-y:px/wide-x))
   value(size,size.value+'%')
  }else{
   if(!linear)x=clamp((px-drag.dx)/wide,.055,.945)
   y=clamp((py-drag.dy)/tall,.075,.925)
  }
  paint()
 }
 frame.addEventListener('pointerdown',e=>{
  if(!e.isPrimary||e.button!==0||frame.classList.contains('pristine'))return
  const handle=e.target.closest('button')
  // On a touch screen only the two visible pins start a drag.
  if(!handle&&e.pointerType==='touch')return
  claim();updateExtent()
  const b=frame.getBoundingClientRect()
  drag={id:e.pointerId,left:b.left,top:b.top,edge:handle===edge,
   dx:handle?e.clientX-b.left-x*wide:0,dy:handle?e.clientY-b.top-y*tall:0}
  frame.setPointerCapture(e.pointerId)
  frame.classList.add('moving-pin')
  move(e)
 })
 frame.addEventListener('pointermove',move)
 function release(e){
  if(e.pointerId!==drag?.id)return
  drag=null;frame.classList.remove('moving-pin');paint()
 }
 for(const ev of ['pointerup','pointercancel','lostpointercapture'])frame.addEventListener(ev,release)
 frame.addEventListener('click',e=>{
  if(e.pointerType!=='touch'||e.target.closest('button')||frame.classList.contains('pristine'))return
  claim()
  const box=frame.getBoundingClientRect()
  if(!linear)x=clamp((e.clientX-box.left)/box.width,.055,.945)
  y=clamp((e.clientY-box.top)/box.height,.075,.925)
  paint()
 })
 for(const slider of [amount,size,soft])slider.addEventListener('input',()=>{claim();sync()})
 for(const button of modes)button.onclick=()=>{
  claim()
  const next=button.dataset.shape==='linear'
  if(next===linear)return
  linear=next
  frame.classList.toggle('linear',linear)
  modes.forEach(m=>pressed(m,m===button))
  reset()
 }
 for(const [n,button] of samples.entries())button.onclick=async()=>{
  claim()
  const seq=++revision
  if(n===i)return
  const {src,sm,width}=button.dataset
  const useSmall=frame.clientWidth*devicePixelRatio<=+width
  try{await decode(useSmall?sm:src)}catch{return}
  if(seq!==revision)return
  const old=base.cloneNode(false)
  if(!reduced()){
   old.alt='';old.setAttribute('aria-hidden','true')
   $('.trial-effect',frame).after(old)
   const a=old.animate([{opacity:1},{opacity:0}],{duration:420,easing:'ease-out',fill:'forwards'})
   a.onfinish=a.oncancel=()=>old.remove()
   setTimeout(()=>old.remove(),650)
  }
  for(const img of [base,copy]){
   img.srcset=sm+' '+width+'w, '+src+' '+(n?2400:2304)+'w'
   img.src=sm
  }
  base.alt=$('img',button).alt
  samples.forEach(b=>pressed(b,b===button))
  i=n;reset()
 }
 before.onclick=()=>{touched=true;set('--arrive','1');compare(!frame.classList.contains('pristine'))}
 overlay.onclick=()=>{claim();show(!frame.classList.contains('show-selection'))}
 $('.trial-restore',work).onclick=()=>{claim();reset()}
 work.addEventListener('keydown',e=>{
  if(e.metaKey||e.ctrlKey||e.altKey||e.isComposing)return
  if(/^[oObB]$/.test(e.key)){
   e.preventDefault()
   if(!e.repeat)(e.key.toLowerCase()==='o'?overlay:before).click()
   return
  }
  if(![point,edge].includes(e.target)||!e.key.startsWith('Arrow'))return
  e.preventDefault();claim()
  const direction=e.key==='ArrowUp'||e.key==='ArrowLeft'?-1:1
  const delta=direction*(e.shiftKey?5:1)
  if(e.target===edge){
   size.value=+size.value+delta
   value(size,size.value+'%')
  }else if(linear||e.key==='ArrowDown'||e.key==='ArrowUp')y=clamp(y+delta/100,.075,.925)
  else x=clamp(x+delta/100,.055,.945)
  paint()
 })
 const enter=tick(()=>{
  if(touched)return
  const r=frame.getBoundingClientRect()
  if(r.top>=innerHeight||r.bottom<0)return
  const f=reduced()?1:clamp((innerHeight-r.top)/Math.min(.64*innerHeight,r.height*1.1))
  if(f===1)entered=true
  set('--arrive',entered?1:(.17+.83*f*f*(3-2*f)).toFixed(4))
 })
 const bounds=new ResizeObserver(()=>{updateExtent();enter()})
 bounds.observe(frame);bounds.observe(foot)
 window.addEventListener('scroll',enter,{passive:true})
 window.addEventListener('phosmotion',enter)
 updateExtent();reset();enter()


 // Keep the preview and download tied to the same encoded bytes. The production
 // site also works from a file URL, where external images can taint a canvas.
 const proof=$('.proof-maker')
 if(!proof)return
 const image=$('#proof-img'),quality=$('#proof-quality'),credit=$('#proof-credit'),save=$('#save-jpeg')
 const widths=$$('[data-width]',proof),filename=()=> 'Phos-Alpine-'+longEdge+'px.jpg'
 const ctx=document.createElement('canvas').getContext('2d',{alpha:false})
 const source=new Image(),status=$('#proof-status')
 let longEdge=1440,count=0,current='',encoded,queued,ready=false
 function fail(){
  save.disabled=true
  $('#proof-weight').value=t('预览失败','Unavailable')
  status.textContent=t('无法创建 JPEG 样片。','Could not encode the sample JPEG.')
 }
 function compose(id){
  if(!ctx||!source.naturalWidth)return fail()
  const w=longEdge,h=Math.round(w*source.naturalHeight/source.naturalWidth)
  ctx.canvas.width=w;ctx.canvas.height=h;ctx.imageSmoothingQuality='high'
  ctx.drawImage(source,0,0,w,h)
  const label=credit.value.trim()
  if(label){
   ctx.font='500 '+Math.round(w*.027)+'px -apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif'
   ctx.fillStyle='rgba(255,255,255,.91)';ctx.textAlign='right';ctx.textBaseline='bottom'
   ctx.shadowColor='rgba(0,0,0,.69)';ctx.shadowBlur=w*.004;ctx.shadowOffsetY=1
   ctx.fillText(label,w*.961,h-w*.032,w*.88)
  }
  ctx.canvas.toBlob(async blob=>{
   if(id!==count)return
   if(!blob||blob.type!=='image/jpeg')return fail()
   const url=URL.createObjectURL(blob)
   try{await decode(url)}catch{URL.revokeObjectURL(url);if(id===count)fail();return}
   if(id!==count){URL.revokeObjectURL(url);return}
   const previous=current
   image.src=current=url
   if(previous)setTimeout(()=>URL.revokeObjectURL(previous),1500)
   encoded=blob
   $('#proof-pixels').textContent=w+' × '+h
   const weight=blob.size>1e6?(blob.size/1e6).toFixed(2)+' MB':(blob.size/1e3).toFixed(1)+' KB'
   $('#proof-weight').value=weight
   status.textContent=[w+' × '+h,weight].join(' · ')
   save.disabled=false
  },'image/jpeg',Number(quality.value)/100)
 }
 function update(){
  save.disabled=true;value(quality,quality.value+'%')
  const n=++count
  clearTimeout(queued)
  if(ready)queued=setTimeout(()=>{if(n===count)compose(n)},60)
 }
 for(const b of widths)b.onclick=()=>{
  longEdge=+b.dataset.width;widths.forEach(k=>pressed(k,b===k))
  update()
 }
 for(const s of [quality,credit])s.addEventListener('input',update)
 save.onclick=()=>{
  if(!encoded||save.disabled)return
  const link=document.createElement('a')
  const url=URL.createObjectURL(encoded)
  link.href=url;link.download=filename()
  document.body.append(link);link.click();link.remove()
  setTimeout(()=>URL.revokeObjectURL(url),30000)
 }
 source.onload=()=>{ready=true;update()}
 source.onerror=fail
 const start=()=>{if(!source.hasAttribute('src'))source.src='data:image/webp;base64,'+$('#proof-source').textContent}
 const load=new IntersectionObserver(([e])=>{if(e.isIntersecting){start();load.disconnect()}},{rootMargin:'660px'})
 load.observe(proof)
 proof.addEventListener('focusin',start)
 update()
})()
