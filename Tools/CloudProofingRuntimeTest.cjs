// Offline integration. No API token, production host, customer image or user browser profile.
// Use the Swift-generated fixture from Scripts/test_cloud_proofing.sh.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const { Miniflare, convertV4MiniflareOptions } = require('miniflare');
const root = process.argv[2];
const browserTest = process.argv.includes('--browser');
const read = name => fs.readFileSync(path.join(root, name));
const readJSON = name => JSON.parse(read(name));
const script = read('worker.mjs').toString();
const manifest = readJSON('manifest.json');
const registration = readJSON('registration.json');
const origin = 'https://proofing.test';
const base = '/g/' + registration.slug + '/';
const admin = {Authorization:'Bearer offline-admin-fixture'};
const client = {'X-Phos-Client':registration.clientSecret};
const assets = new Map(manifest.entries.map(e=>[e.path, read(e.assetHash)]));
let passed = 0;
function pass(message) { passed++; console.log('PASS:',message); }
async function fileResponse(req) {
  const file = assets.get(new URL(req.url).pathname);
  if (!file) return new Response(null,{status:404});
  return new Response(file,{headers:{'Content-Length':String(file.length),'Content-Type':'application/octet-stream'}});
}
const options = {
  host:'127.0.0.1',script,modules:true,compatibilityDate:'2026-12-15',
  d1Databases:['DB'],bindings:{ADMIN_TOKEN:'offline-admin-fixture'},
  serviceBindings:{ASSETS:fileResponse}, logRequests:false
};
const mf = new Miniflare(convertV4MiniflareOptions ? convertV4MiniflareOptions(options) : options);
const request = async (uri,expected=200,headers={},payload=null,method=payload?'POST':'GET') => {
  const init = {method,headers:{...headers}};
  if(payload) {
    init.body=JSON.stringify(payload);
    init.headers['Content-Type']='application/json';
  }
  const r=await mf.dispatchFetch(origin+uri,init);
  const bytes=Buffer.from(await r.arrayBuffer());
  assert.equal(r.status,expected,method+' '+uri+' status '+r.status+' '+(r.status>=400?bytes.toString().slice(0,70):''));
  return {bytes,headers:r.headers,json:()=>JSON.parse(bytes)};
};
const api = '/api/admin/';
const lease = registration.lease;
const gid = registration.galleryId;
const getFeedback = base+'api/feedback?g='+gid;
const postFeedback = items=>({galleryId:gid,clientSecret:registration.clientSecret,items});
const row = (id,picked,rating,note='')=>({id,picked,rating,note});
const unlock=()=>request(base+'unlock',200,{}, {passcode:'4386'});

async function testImageGuard() {
  const listeners={}, removed=[], invalidated=[];
  const uri=origin+base+'thumbs/001.jpg';
  let mime='text/html', attempts=0;
  const caches={
    keys:async()=>['phos-proofing-v1','phos-proofing-v2','unrelated'],
    delete:async k=>removed.push(k),
    has:async()=>true,
    open:async()=>({delete:async k=>invalidated.push(k)})
  };
  require('node:vm').runInNewContext(read('sw.js').toString(),{
    URL,Response,caches,
    self:{location:{origin},clients:{claim:async()=>{}},addEventListener:(n,cb)=>{listeners[n]=cb;}},
    fetch:async(req,opts)=>{
      assert.equal(opts.cache,'no-store');
      attempts++;
      return new Response(mime==='text/html'?'<html>pending</html>':read('preview.jpg'),{headers:{'Content-Type':mime}});
    }
  });
  let pending;
  listeners.activate({waitUntil:p=>{pending=p;}});
  await pending;
  assert.deepEqual(removed,['phos-proofing-v1','phos-proofing-v2']);
  function load(url){
    let result;
    listeners.fetch({request:new Request(url),respondWith:p=>{result=p;}});
    return result;
  }
  assert.equal(load(origin+base+'api/feedback'),undefined);
  assert.equal(load('https://external.invalid/g/a/thumbs/001.jpg'),undefined);
  const fallback=await load(uri+'?r=1');
  assert.equal(fallback.status,503);
  assert.equal(fallback.headers.get('Cache-Control'),'no-store');
  assert.deepEqual(invalidated,[uri]);
  mime='image/jpeg';
  assert.deepEqual(Buffer.from(await (await load(uri+'?r=2')).arrayBuffer()),read('preview.jpg'));
  assert.equal(attempts,2);
  pass('Private preview rejects fallback HTML, clears legacy preview caches and refetches JPEG');
}

async function run() {
  await testImageGuard();
  const db=await mf.getD1Database('DB');
  for (const sql of readJSON('schema.json')) await db.prepare(sql).run();
  assert.deepEqual(readJSON('routes.json').include,['/*']);
  assert.equal((await request('/api/health')).json().version,2);
  await request(api+'manifest',401);
  await request(api+'feedback?g='+gid,401);
  await request(api+'deployment',200,admin,{revision:0,lease});
  await request(api+'deployment',409,admin,{revision:0,lease:'a'.repeat(32)});
  await request(api+'manifest',409,admin);
  await request(api+'galleries',409,admin,registration);
  await request(base,404);
  await request(api+'manifest',200,admin,manifest);
  await request(api+'galleries',200,admin,registration);
  await request(api+'galleries',200,admin,registration);
  await request(api+'deployment',200,admin,{release:true,lease});
  await request(api+'deployment',409,admin,{revision:0,lease:'b'.repeat(32)});
  const snapshot=(await request(api+'manifest',200,admin)).json();
  assert.equal(snapshot.entries.length,7);
  assert.equal(snapshot.galleries.length,1);
  pass('D1 binds, validates active manifests, rejects stale and concurrent writers');
  const gate=await request(base);
  assert(gate.bytes.includes('passGate'));
  assert(!gate.bytes.includes(registration.title) && !gate.bytes.includes(registration.clientSecret));
  await request(base+'thumbs/001.jpg',401);
  await request(base+'gallery.bin',401);
  await request(getFeedback,401,client);
  await request(base+'unlock',403,{}, {passcode:'wrong'});
  await request(base+'unlock',403,{Origin:'https://other.test'},{passcode:'4386'});
  const cookie=(await unlock()).headers.get('set-cookie');
  assert(cookie.includes('HttpOnly') && cookie.includes('Secure') && cookie.includes('Path='+base));
  const headers={...client,Cookie:cookie.split(';')[0]};
  const html=await request(base,200,headers);
  assert(html.bytes.includes('window.PHOS_DATA') && !html.bytes.includes('local-private-'));
  assert(!html.bytes.includes('Phos</script>'));
  assert(!html.bytes.includes(registration.assetKey));
  assert(!html.bytes.includes('"allowDownloadOriginal":true'));
  assert.match(html.headers.get('cache-control'),/no-store/);
  const preview=await request(base+'thumbs/001.jpg',200,headers);
  assert.deepEqual(preview.bytes,read('preview.jpg'));
  assert.match(preview.headers.get('cache-control'),/no-store/);
  assert(!assets.get(base+'gallery.bin').includes('window.PHOS_DATA'));
  assert(!assets.get(base+'thumbs/001.jpg.bin').equals(preview.bytes));
  await request(base+'gallery.bin',404,headers);
  await request(base+'original/001',404,headers);
  await request(getFeedback,403,{Cookie:headers.Cookie});
  pass('Locked album, cookie scope, encrypted file parity, no path disclosure or full-size cloud downloads');
  const fb=base+'api/feedback';
  const r1=row('001',true,2);
  await request(fb,400,headers,postFeedback([r1,row('004',true,3)]));
  await request(fb,400,headers,postFeedback([r1,row('001',false,0)]));
  await request(fb,400,headers,postFeedback([row('001',false,3,'7'.repeat(501))]));
  assert.equal((await request(getFeedback,200,headers)).json().items.length,0);
  assert.equal((await request(fb,200,headers,postFeedback([r1]))).json().saved,1);
  await request(fb,200,headers,postFeedback([row('001',false,0)]));
  assert.equal((await request(getFeedback,200,headers)).json().items[0].picked,false);
  await request(api+'galleries',200,admin,{galleryId:gid,status:'locked'});
  await request(fb,423,headers,postFeedback([r1]));
  assert.equal((await request(getFeedback,200,headers)).json().gallery.locked,true);
  await request(api+'galleries',200,admin,{galleryId:gid,status:'active'});
  pass('Feedback validates entire batches, records withdrawals and enforces read-only mode');
  if (browserTest) await runBrowser();
  const feedback=(await request(api+'feedback?g='+gid,200,admin)).json();
  if (browserTest) {
    assert.deepEqual(feedback.items.map(x=>[x.id,x.picked,x.rating,x.note]),
      [['001',true,0,''],['002',false,5,''],['003',false,0,'请保留天空 ☁️']]);
    const latest=(await request(api+'galleries',200,admin)).json().galleries[0];
    assert.deepEqual([latest.pickedCount,latest.ratedCount,latest.noteCount],[1,1,1]);
    pass('Admin receives complete latest browser feedback with separate heart, rating and note counts');
  }
  await request(api+'galleries',200,admin,{galleryId:gid,status:'expired'});
  await request(base,410,headers);
  await request(base+'thumbs/001.jpg',410,headers);
  await request(getFeedback,410,headers);
  await request(api+'deployment',200,admin,{revision:snapshot.revision,lease});
  await request(api+'galleries?g='+gid,200,admin,{lease},'DELETE');
  await request(api+'deployment',200,admin,{lease,release:true});
  await request(base,404,headers);
  await request(api+'feedback?g='+gid,404,admin);
  for (const table of ['galleries','gallery_access','feedback','manifest_entries']) {
    const n=await db.prepare('SELECT COUNT(*) AS n FROM '+table+' WHERE gallery_id=?').bind(gid).first();
    assert.equal(n.n,0);
  }
  pass('Expiry blocks direct image URLs, removal clears links, key, feedback and manifest entries');
  if(browserTest) {
    fs.writeFileSync(path.join(root,'return.tmp'), JSON.stringify(feedback));
    fs.renameSync(path.join(root,'return.tmp'),path.join(root,'return-feedback.json'));
  }
  console.log('CloudProofingRuntimeTest complete:',passed,'passed, 0 failed');
}

async function runBrowser() {
  const {chromium} = require('playwright-core');
  const browser=await chromium.launch({
    executablePath: process.env.PHOS_TEST_CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    headless:true, args:['--disable-background-networking','--disable-component-update']
  });
  try {
    const context=await browser.newContext({viewport:{width:390,height:780},serviceWorkers:'block',locale:'zh-CN'});
    const errors=[];
    const page=await context.newPage();
    page.on('pageerror',e=>errors.push(e.message));
    page.setDefaultTimeout(10000);
    let disconnected=false, delayed=false, releasePost;
    let interrupted=false, retried=false;
    const lan = fs.existsSync(path.join(root,'lan-url.txt')) ? read('lan-url.txt').toString() : null;
    await context.route('**/*',async route=>{
      const req=route.request(), u=new URL(req.url());
      if (lan && req.url().startsWith(lan)) return route.continue();
      if (u.origin!==origin || disconnected) return route.abort('internetdisconnected');
      if (u.pathname===base+'thumbs/001.jpg') {
        if (!interrupted) {
          interrupted=true;
          return route.fulfill({status:503,contentType:'text/html',body:'<html>pending</html>'});
        }
        if (u.searchParams.has('r')) retried=true;
      }
      const h=await req.allHeaders();
      assert(!u.search.includes(registration.clientSecret));
      const r=await mf.dispatchFetch(req.url(),{method:req.method(),body:req.postDataBuffer()||undefined,headers:h});
      const bytes=Buffer.from(await r.arrayBuffer());
      if(delayed && req.method()==='POST' && u.pathname.endsWith('/feedback')){
        delayed=false;
        await new Promise(resolve=>{releasePost=resolve;});
      }
      const responseHeaders=Object.fromEntries(r.headers);
      delete responseHeaders['content-encoding'];
      delete responseHeaders['transfer-encoding'];
      await route.fulfill({status:r.status,headers:responseHeaders,body:bytes});
    });
    const signIn=async url=>{
      await page.goto(url);
      await page.locator('#passInput').fill('4386');
      await page.locator('#passSubmit').click();
      await page.locator('#syncBadge').getByText('已自动同步').or(page.getByText('已自动同步',{exact:true})).first().waitFor();
      assert.equal(await page.locator('.card').count(),3);
      await page.waitForFunction(()=>document.querySelector('.thumb')?.naturalWidth===640);
      assert(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth));
    };
    const waitSaved=()=>page.waitForFunction(()=>/已自动同步|已提交给摄影师/.test(document.querySelector('#syncBadge').textContent));
    const pick=i=>page.locator('.card').nth(i).locator('.heart').click();
    await signIn(origin+base);
    assert(interrupted && retried);
    pass('Mobile preview retries a failed thumbnail and decodes the recovered image');
    await pick(0);
    await page.locator('.card').nth(1).locator('.star').nth(4).click();
    await waitSaved();
    await page.reload();
    await waitSaved();
    assert.equal(await page.locator('.card .heart.on').count(),1);
    assert.equal(await page.locator('.card .star.on').count(),5);
    disconnected=true;
    await page.locator('textarea').nth(2).fill('请保留天空 ☁️');
    await page.getByText('未同步，已暂存本机',{exact:true}).waitFor();
    disconnected=false;
    await page.reload();
    await waitSaved();
    assert.equal(await page.locator('textarea').nth(2).inputValue(),'请保留天空 ☁️');
    pass('Mobile browser selects, rates, stores offline notes and syncs on reload');
    delayed=true;
    await pick(2);
    for(let i=0;i<100&&!releasePost;i++) await new Promise(r=>setTimeout(r,40));
    assert(releasePost);
    await pick(2);
    releasePost();
    await waitSaved();
    await page.reload();
    await waitSaved();
    assert.equal(await page.locator('.card .heart.on').count(),1);
    assert.equal(await page.locator('.card').nth(2).locator('.heart').getAttribute('aria-pressed'),'false');
    pass('An older in-flight save cannot overwrite a later withdrawal');
    if(lan) {
      await signIn(lan);
      await pick(1);
      await waitSaved();
      const receipt=readJSON('lan-feedback.json');
      assert.equal(receipt.items[0].id,'002');
      const [download] = await Promise.all([page.waitForEvent('download'),page.locator('.card .dl-btn').first().click()]);
      assert.equal(download.suggestedFilename(),'001.jpg');
      assert.equal(await download.failure(),null);
      pass('Browser connects to loopback LAN, submits a pick and downloads the enabled JPEG');
    }
    assert.deepEqual(errors,[]);
  } catch (e) {
    throw e;
  } finally { await browser.close(); }
}
run().catch(e=>{console.error(e); process.exitCode=1;}).finally(()=>mf.dispose());
