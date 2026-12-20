(() => {
 'use strict'
 const { $, $$, t, tick, reduced, clamp } = window.Phos
 const backdrop=$('.title-photo'),head=$('.book-title')
 const menu=$('.chapter-menu>div,.topics'),links=menu?$$('a[href^="#"]',menu):[]
 const sections=links.map(el=>document.getElementById(el.hash.slice(1)))
 let current=''
 function follow(){
  if(backdrop&&scrollY<head.clientHeight*1.5){
    const dist=reduced()||innerWidth<=680?0:clamp(scrollY/head.offsetHeight)*7
    backdrop.style.transform='translate3d(0,'+dist+'%,0)'
  }
  if(!menu)return
  const visible=sections.filter(el=>el&&!el.hidden)
  const active=visible.filter(node=>node.getBoundingClientRect().top<=Math.max(177,innerHeight*.28)).pop()||visible[0]
  if(!active||active.id===current)return
  current=active.id
  for(const a of links){
   if(a.hash==='#'+current){
    a.setAttribute('aria-current','location')
    if(menu.scrollWidth>menu.clientWidth+2)menu.scrollTo({left:a.offsetLeft-menu.clientWidth/2+a.offsetWidth/2,behavior:reduced()?'instant':'smooth'})
   }else a.removeAttribute('aria-current')
  }
 }
 follow()
 const sync=tick(follow)
 window.addEventListener('scroll',sync,{passive:true})
 window.addEventListener('resize',sync)
 window.addEventListener('phosmotion',sync)
 // The photo index, contact sheet and native recording live in catalog.js.
 const historyFilters=$$('[data-version]')
 function seeReleases(version){
   historyFilters.forEach(el=>el.setAttribute('aria-pressed',String(el.dataset.version===version)))
   for(const d of $$('.past'))d.hidden=!!version&&d.dataset.major!==version
 }
 for(const btn of historyFilters)btn.onclick=()=>seeReleases(btn.dataset.version)
 function releaseAnchor(){
   const topic=document.getElementById(location.hash.slice(1))
   if(!topic?.matches('.past'))return
   if(topic.hidden)seeReleases('')
   topic.open=true
   tick(()=>topic.scrollIntoView({block:'start',behavior:'instant'}))()
 }
 if(historyFilters.length){releaseAnchor();window.addEventListener('hashchange',releaseAnchor)}
 const search=$('#search')
 if(!$('#camera-data'))return
 const clear=$('.clear-search'),bar=$('.search-results')
 // Search the exact decoder labels. Common camera abbreviations are lookup keys only.
 const camera=$('#camera-query'),names=JSON.parse($('#camera-data').textContent)
 const index={},quick=$$('[data-model]'),state=$('#camera-status')
 function cameraTerm(v){
  return v.toLowerCase().normalize('NFKC')
   .replace(/索尼/g,'sony').replace(/尼康/g,'nikon').replace(/佳能/g,'canon').replace(/富士/g,'fujifilm')
   .replace(/松下/g,'panasonic').replace(/徕卡|莱卡/g,'leica').replace(/哈苏/g,'hasselblad')
   .replace(/奥林巴斯/g,'olympus').replace(/理光/g,'ricoh').replace(/宾得/g,'pentax')
   .replace(/α/g,'a').replace(/[^a-z0-9]/g,'').replace(/alpha(?=ilce)/g,'').replace(/ilce|alpha(?=\d)/g,'a')
   .replace(/canon(?=r\d)/g,'canoneos').replace(/mark(?=i|v)/g,'')
 }
 for(const [engine,list] of Object.entries(names)){
  index[engine]=list.map(label=>{
   const key=cameraTerm(label)
   const aka=key.replace(/^sonya(7r?|7s|9)m([2345])/,(_,n,d)=>'sonya'+n+(['','','ii','iii','iv','v'][d]))
    .replace(/^nikonz([67])2$/,'nikonz$1ii')
   return {label,key,aka}
  })
 }
 function matches(row,q){return row.key.includes(q)||row.aka.includes(q)}
 const engines=Object.entries(index)
 if(!search){
  // A model appearing in the list is a lead, not a guarantee for every RAW variant.
  window.Phos.matchCameras=value=>{
   const q=cameraTerm(value)
   if(q.length<2||!/[a-z]/.test(q)||!/[0-9]/.test(q))return null
   const counts=engines.map(([,rows])=>rows.filter(row=>matches(row,q)).length)
   return counts.some(Boolean)?counts:null
  }
  return
 }
 let autoFilled=''
 function showModels(){
  const q=cameraTerm(camera.value)
  const counts=[]
  for(const button of quick)button.setAttribute('aria-pressed',String(!!q&&cameraTerm(button.dataset.model)===q))
  for(const [engine,rows] of engines){
   const col=$('[data-engine="'+engine+'"]'),list=$('ul',col),empty=$('small',col)
   const hits=q?rows.filter(row=>matches(row,q)):[]
   hits.sort((a,b)=>Number(b.key.endsWith(q)||b.aka.endsWith(q))-Number(a.key.endsWith(q)||a.aka.endsWith(q))||a.label.length-b.label.length)
   counts.push(hits.length)
   list.hidden=!hits.length;empty.hidden=!q||!!hits.length
   list.replaceChildren(...hits.map(row=>{
    const item=document.createElement('li')
    item.textContent=row.label
    return item
   }))
   list.scrollTop=0
   list.tabIndex=list.scrollHeight>list.clientHeight?0:-1
  }
  $('.camera-empty').hidden=!q||counts.some(Boolean)
  state.textContent=q?t('匹配条目，系统 '+counts[0]+' 条，扩展 '+counts[1]+' 条。','Matching entries, Apple RAW '+counts[0]+', LibRaw '+counts[1]+'.'):''
 }
 function trackModel(){
  autoFilled='';showModels()
  if(!/^#cameras(?:\/|$)/.test(location.hash))return
  const q=camera.value.trim(),hash='#cameras'+(q?'/'+encodeURIComponent(q):'')
  try{
   history.replaceState(history.state,'',hash)
   for(const a of $$('[data-language]'))a.hash=hash
  }catch{}
 }
 camera.addEventListener('input',trackModel)
 for(const b of quick)b.onclick=()=>{
  camera.value=camera.value===b.dataset.model?'':b.dataset.model;trackModel()
 }
 function searchCatalog(raw){
  const q=cameraTerm(raw)
  const found=q.length>=2&&engines.some(([,entries])=>entries.some(row=>matches(row,q)))
  if(found){autoFilled=camera.value=raw;showModels()}
  else if(autoFilled){autoFilled=camera.value='';showModels()}
  return found
 }
 showModels()
 const normalize=s=>s.toLowerCase().normalize('NFKC').replaceAll('command','⌘').replaceAll('cmd','⌘').replaceAll('option','⌥').replaceAll('shift','⇧').replaceAll('control','⌃').replace(/[ +]/g,'')
 const corpus=sections.map(el=>{
   const copy=el.cloneNode(true)
   $$('script',copy).forEach(s=>s.remove())
   return normalize(copy.textContent)
 })
 function filter(){
  const q=normalize(search.value.trim())
  clear.hidden=!q;bar.hidden=!q
  $('.search-line kbd').hidden=!!q
  const cameraMatch=searchCatalog(search.value.trim())
  let count=0
  sections.forEach((node,i)=>{
   const show=!q||corpus[i].includes(q)||(node.id==='cameras'&&cameraMatch)
   node.hidden=links[i].hidden=!show
   if(show)count++
  })
  menu.hidden=!count
  $('p',bar).textContent=count?t('找到 '+count+' 个相关章节',count+(count===1?' matching topic':' matching topics')):t('没有找到。可以试试「XMP」「导出」或「星级」。','No matches. Try “XMP”, “export” or “rating”.')
  current='';follow()
 }
 function reset(){
   search.value='';filter();search.focus()
 }
 $('button',bar).onclick=reset;clear.onclick=reset
 search.addEventListener('input',filter)
 search.addEventListener('keydown',e=>{
   if(e.isComposing)return
   if(e.key==='Escape'){e.preventDefault();reset()}
   if(e.key==='Enter'){e.preventDefault();links.find(a=>!a.hidden)?.click()}
 })
 function revealLinkedTopic(id){
  const target=document.getElementById(id)
  if(search.value&&target?.closest('.topic[hidden]')){
   search.value='';filter()
   target.scrollIntoView({block:'start',behavior:'instant'})
  }
 }
 function linkedCamera(){
  if(!location.hash.startsWith('#cameras/'))return
  let model
  try{model=decodeURIComponent(location.hash.slice(9)).slice(0,96)}catch{return}
  if(!model)return
  revealLinkedTopic('cameras')
  camera.value=model;autoFilled='';showModels()
  // No native target exists for this hash. It must work before the first paint,
  // even when an embedded view has throttled animation callbacks.
  $('#cameras').scrollIntoView({block:'start',behavior:'instant'})
  current='';follow()
 }
 window.addEventListener('load',linkedCamera,{once:true})
 window.addEventListener('hashchange',linkedCamera)
 window.addEventListener('hashchange',()=>revealLinkedTopic(location.hash.slice(1)))
 window.addEventListener('phosanchor',e=>revealLinkedTopic(e.detail))
 window.addEventListener('keydown',e=>{
  if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'&&!$('dialog[open]')){
    e.preventDefault();search.focus({preventScroll:true});search.select()
    search.scrollIntoView({block:'center',behavior:reduced()?'instant':'smooth'})
  }
 })
 const copy=$('[data-copy]'),copyLabel=$('span',copy)
 copy.onclick=async()=>{
  let copied=false
  try{await navigator.clipboard.writeText(copy.dataset.copy);copied=true}catch{
    const range=document.createRange()
    range.selectNodeContents($('.checksum>code'))
    const selection=getSelection()
    selection.removeAllRanges();selection.addRange(range)
    try{copied=document.execCommand('copy')}catch{}
    if(copied)selection.removeAllRanges()
  }
  copyLabel.textContent=copied?t('已复制','Copied'):t('按 ⌘C 复制','Press ⌘C')
  setTimeout(()=>copyLabel.textContent=t('复制','Copy'),2100)
 }
 // The user-selected local file is never serialized, uploaded or retained.
 const fileChoice=$('#verify'),status=$('#verification'),sums=JSON.parse($('#checksums').textContent)
 let pending=0
 fileChoice.addEventListener('change',async()=>{
  const file=fileChoice.files?.[0]
  if(!file)return
  const id=++pending
  function result(text,ok=false){
   if(id!==pending)return
   status.className=ok?'good':'bad'
   status.textContent=text
  }
  if(!/\.(zip|dmg)$/i.test(file.name)||file.size>35*1024*1024){
   result(t('请选择此页的 5.0.5 安装包或可选资源包。','Choose a 5.0.5 installer or an add-on from this page.'))
  }else{
   try{
    status.className='';status.textContent=t('正在计算 SHA-256…','Calculating SHA-256…')
    const digest=await crypto.subtle.digest('SHA-256',await file.arrayBuffer())
    const sum=Array.from(new Uint8Array(digest),x=>x.toString(16).padStart(2,'0')).join('')
    const match=Object.keys(sums).find(name=>sums[name]===sum)
    if(match)result(t('校验值匹配 · ','Digest matches · ')+match,true)
    else result(t('与本页 5.0.5 安装包校验值不符。请先确认文件和来源，暂勿安装。','No match for these 5.0.5 downloads. Check the file and source before installing.'))
   }catch{result(t('浏览器无法读取文件或计算摘要，请使用下方的终端命令。','Verification is unavailable here. Use the Terminal instructions below.'))}
  }
  if(id===pending)fileChoice.value=''
 })
})()
