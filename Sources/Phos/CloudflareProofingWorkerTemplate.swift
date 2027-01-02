import Foundation

/// Phos 内置 Cloudflare Pages 运行时模板（_worker.js、_routes.json、_headers、robots.txt、sw.js 与 D1 初始化 SQL）。
enum CloudflareProofingWorkerTemplate {
    static let workerVersion = 2

    // Shared by the LAN listener and the Pages Worker. The locked page must
    // contain no album title, client identifier, file list or inline photos.
    static let unlockHTML = """
    <!doctype html><html lang="zh-CN"><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <meta name="referrer" content="no-referrer"><title>Phos · 选片</title>
    <style>
    :root{color-scheme:light dark;font:16px -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif}
    body{margin:0;display:grid;min-height:100svh;place-items:center}
    form{width:min(20rem,82vw);display:grid;gap:1rem}
    h1{font-size:1.5rem;margin:0}small{letter-spacing:.1em}output{min-height:1.5rem}
    button,input{box-sizing:border-box;min-width:0;padding:.8rem 1rem;font:inherit;border-radius:.85rem;border:1px solid GrayText}
    button{background:CanvasText;color:Canvas;cursor:pointer}
    </style>
    <form id="passGate" method="post"><small>PHOS · 客户选片</small><h1>请输入相册口令</h1>
    <input type="password" id="passInput" aria-label="访问口令" autocomplete="current-password" required maxlength="128">
    <button id="passSubmit">进入选片</button><output id="passErr" role="status"></output></form>
    <script>
    document.querySelector('form').onsubmit=async event=>{
      event.preventDefault();
      const field=document.querySelector('input'), button=document.querySelector('button'), error=document.querySelector('output');
      button.disabled=true;
      try{
        const response=await fetch('./unlock',{method:'POST',headers:{'Content-Type':'application/json'},
          cache:'no-store',body:JSON.stringify({passcode:field.value.trim()})});
        if(response.ok){location.reload();return;}
        error.textContent=response.status===403?'口令不正确，请重试。':response.status===429?'尝试过于频繁，请稍后再试。':'相册暂时无法打开，请联系摄影师。';
        field.select();
      }catch(e){error.textContent='网络连接失败，请重试。';}
      button.disabled=false;
    };
    </script></html>
    """



    static let d1SchemaStatements: [String] = [
        """
        CREATE TABLE IF NOT EXISTS galleries (
          gallery_id     TEXT PRIMARY KEY,
          slug           TEXT NOT NULL UNIQUE,
          title          TEXT NOT NULL,
          client_secret  TEXT NOT NULL,
          passcode_hash  TEXT NOT NULL DEFAULT '',
          photo_count    INTEGER NOT NULL DEFAULT 0,
          file_count     INTEGER NOT NULL DEFAULT 0,
          status         TEXT NOT NULL DEFAULT 'active',
          created_at     INTEGER NOT NULL,
          expires_at     INTEGER NOT NULL
        );
        """,
        "CREATE INDEX IF NOT EXISTS idx_galleries_status_exp ON galleries(status, expires_at);",
        """
        CREATE TABLE IF NOT EXISTS feedback (
          gallery_id     TEXT NOT NULL,
          photo_id       TEXT NOT NULL,
          picked         INTEGER NOT NULL DEFAULT 0,
          rating         INTEGER NOT NULL DEFAULT 0,
          note           TEXT NOT NULL DEFAULT '',
          client_name    TEXT NOT NULL DEFAULT '',
          updated_at     INTEGER NOT NULL,
          PRIMARY KEY (gallery_id, photo_id)
        );
        """,
        "CREATE INDEX IF NOT EXISTS idx_feedback_gallery_updated ON feedback(gallery_id, updated_at);",
        """
        CREATE TABLE IF NOT EXISTS manifest_entries (
          path           TEXT PRIMARY KEY,
          gallery_id     TEXT NOT NULL,
          asset_hash     TEXT NOT NULL,
          size_bytes     INTEGER NOT NULL DEFAULT 0,
          updated_at     INTEGER NOT NULL
        );
        """,
        "CREATE INDEX IF NOT EXISTS idx_manifest_gallery ON manifest_entries(gallery_id);",
        """
        CREATE TABLE IF NOT EXISTS gallery_access (
          gallery_id TEXT PRIMARY KEY,
          asset_key TEXT NOT NULL,
          session_token TEXT NOT NULL,
          attempts INTEGER NOT NULL DEFAULT 0,
          window_start INTEGER NOT NULL DEFAULT 0
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS deployment_lock (
          id INTEGER PRIMARY KEY, owner TEXT NOT NULL DEFAULT '',
          expires_at INTEGER NOT NULL DEFAULT 0, revision INTEGER NOT NULL DEFAULT 0
        );
        """,
        "INSERT OR IGNORE INTO deployment_lock(id) VALUES(1);"
    ]

    static let routesJSON = """
    {"version":1,"include":["/*"],"exclude":[]}
    """

    static let headersFile = """
    /*
      X-Robots-Tag: noindex, nofollow
      Referrer-Policy: no-referrer
      Cache-Control: private, no-store
    """

    static let robotsTxt = "User-agent: *\nDisallow: /\n"

    static let rootIndexHTML = """
    <!doctype html>
    <html lang="zh-CN">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <meta name="robots" content="noindex,nofollow">
    <title>私有选片站 · Private Proofing</title>
    <style>
    :root{color-scheme:light dark;--bg:#f5f5f7;--card:#ffffff;--fg:#1d1d1f;--muted:#6e6e73;--line:#d2d2d7}
    @media(prefers-color-scheme:dark){:root{--bg:#111113;--card:#1c1c1f;--fg:#f2f2f5;--muted:#98989f;--line:#323236}}
    body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;background:var(--bg);color:var(--fg);padding:24px}
    .card{max-width:440px;width:100%;background:var(--card);border:1px solid var(--line);border-radius:16px;padding:28px;text-align:center}
    h1{margin:0 0 10px;font-size:20px;font-weight:600}
    p{margin:0;color:var(--muted);font-size:14px;line-height:1.6}
    </style>
    </head>
    <body>
    <main class="card">
      <h1>私有客户选片站</h1>
      <p>请使用摄影师发送的专属相册链接打开选片页面。<br>Please open the dedicated gallery link shared by your photographer.</p>
    </main>
    </body>
    </html>
    """

    static let serviceWorkerJS = """
    // Retire saved previews from older deployments. A gallery can expire
    // or be revoked at any time. Never store private responses for reuse.
    const obsoleteCache = 'phos-proofing-v2';
    self.addEventListener('install', e => e.waitUntil(self.skipWaiting()));
    self.addEventListener('activate', e => e.waitUntil((async () => {
      const keys = await caches.keys();
      await Promise.all(keys.filter(k => k.startsWith('phos-proofing-')).map(k => caches.delete(k)));
      await self.clients.claim();
    })()));
    self.addEventListener('fetch', e => {
      const req = e.request, url = new URL(req.url);
      if (req.method !== 'GET' || url.origin !== self.location.origin ||
          !url.pathname.startsWith('/g/') || !url.pathname.includes('/thumbs/')) return;
      e.respondWith((async () => {
        const cacheKey = url.origin + url.pathname;
        const resp = await fetch(req, {cache:'no-store'});
        if (resp.ok && (resp.headers.get('Content-Type') || '').toLowerCase().startsWith('image/')) return resp;
        if (await caches.has(obsoleteCache)) {
          const cache = await caches.open(obsoleteCache);
          await cache.delete(cacheKey);
        }
        return new Response('Image not ready', {status: 503, headers:{'Cache-Control':'no-store'}});
      })());
    });
    """

    static let workerJS = #"""
    const WORKER_VERSION = \#(workerVersion);
    const UNLOCK_PAGE = \#(String(decoding: (try? JSONEncoder().encode(unlockHTML)) ?? Data("null".utf8), as: UTF8.self));
    const MAX_FEEDBACK_BATCH = 500;
    const MAX_NOTE_LEN = 500;
    const VALID_STATUSES = new Set(['active', 'locked', 'expired']);
    const privateHeaders = {
      'Cache-Control': 'private, no-store',
      'X-Content-Type-Options': 'nosniff',
      'X-Frame-Options': 'DENY',
      'Cross-Origin-Resource-Policy': 'same-origin',
      'Referrer-Policy': 'no-referrer',
      'X-Robots-Tag': 'noindex, nofollow',
      'Content-Security-Policy': "default-src 'self'; img-src 'self' data:; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'"
    };

    function jsonResponse(payload, status = 200, extra = {}) {
      return new Response(JSON.stringify(payload), {
        status, headers: { ...privateHeaders, 'Content-Type': 'application/json; charset=utf-8', ...extra }
      });
    }
    function errorResponse(error, status) { return jsonResponse({ok:false, error}, status); }
    function nowSec() { return Math.floor(Date.now() / 1000); }
    async function readJSON(request, limit = 2 * 1024 * 1024) {
      if (!request.body || Number(request.headers.get('content-length') || 0) > limit ||
          !/^application\/json\b/i.test(request.headers.get('content-type') || '')) throw new Error('body');
      const reader = request.body.getReader();
      const decoder = new TextDecoder('utf-8', {fatal:true});
      let total = 0, data = '';
      for (;;) {
        const part = await reader.read();
        if (part.done) break;
        total += part.value.byteLength;
        if (total > limit) { await reader.cancel(); throw new Error('body'); }
        data += decoder.decode(part.value, {stream:true});
      }
      const payload = JSON.parse(data + decoder.decode());
      if (!payload || Array.isArray(payload) || typeof payload !== 'object') throw new Error('body');
      return payload;
    }
    async function digest(s) {
      return crypto.subtle.digest('SHA-256', new TextEncoder().encode(s));
    }
    async function sha256Hex(s) {
      return Array.from(new Uint8Array(await digest(s)), b => b.toString(16).padStart(2,'0')).join('');
    }
    async function sameSecret(a, b) {
      if (!a || !b || typeof a !== 'string' || typeof b !== 'string') return false;
      return crypto.subtle.timingSafeEqual(await digest(a), await digest(b));
    }
    async function isAdminAuthorized(request, env) {
      const auth = request.headers.get('Authorization') || '';
      return auth.startsWith('Bearer ') && await sameSecret(auth.slice(7).trim(), env.ADMIN_TOKEN);
    }

    async function unlockGallery(request, env, g) {
      let body;
      try { body = await readJSON(request, 2048); }
      catch { return errorResponse('invalid_json',400); }
      const now=nowSec();
      if (g.attempts>=10 && g.window_start>now-60) return errorResponse('rate_limited',429);
      const provided = typeof body.passcode==='string' ? body.passcode.trim() : '';
      if (!provided || !await sameSecret(await sha256Hex(g.gallery_id+':'+await sha256Hex(provided)),g.passcode_hash)) {
        await env.DB.prepare('UPDATE gallery_access SET attempts = CASE WHEN window_start <= ? THEN 1 ELSE attempts+1 END, window_start = CASE WHEN window_start <= ? THEN ? ELSE window_start END WHERE gallery_id=?')
          .bind(now-60,now-60,now,g.gallery_id).run();
        return errorResponse('invalid_passcode',403);
      }
      await env.DB.prepare('UPDATE gallery_access SET attempts=0 WHERE gallery_id=?').bind(g.gallery_id).run();
      return jsonResponse({ok:true},200,{'Set-Cookie':'phos_access='+g.session_token+'; Path=/g/'+g.slug+'/; Secure; HttpOnly; SameSite=Lax'});
    }

    // Only encrypted blobs are deployed to Pages. A bypassed Function,
    // retained deployment or stale asset cannot reveal a private album.
    async function galleryAsset(request, env, g, name) {
      const isIndex = name==='' || name==='index.html';
      if (!isIndex && !/^thumbs\/[0-9]{3,5}\.jpg$/.test(name)) return errorResponse('not_found',404);
      const path = '/g/'+g.slug+'/'+(isIndex ? 'gallery.bin' : name+'.bin');
      const asset = await env.ASSETS.fetch(new URL(path,request.url));
      if (asset.status !== 200) return errorResponse('not_found',404);
      // The authenticated Web Crypto operation requires a complete, bounded asset.
      const length=Number(asset.headers.get('Content-Length'));
      if (!Number.isSafeInteger(length) || length < 28 || length > 25*1024*1024) return errorResponse('invalid_asset',502);
      const bytes = new Uint8Array(await asset.arrayBuffer());
      if (bytes.byteLength!==length) return errorResponse('invalid_asset',502);
      const secret = Uint8Array.from(atob(g.asset_key), c=>c.charCodeAt(0));
      const key = await crypto.subtle.importKey('raw',secret,'AES-GCM',false,['decrypt']);
      const data = await crypto.subtle.decrypt({name:'AES-GCM',iv:bytes.subarray(0,12),additionalData:new TextEncoder().encode(path)},key,bytes.subarray(12));
      return new Response(request.method==='HEAD'?null:data,{headers:{...privateHeaders,
        'Content-Type':isIndex?'text/html; charset=utf-8':'image/jpeg'}});
    }
    async function handleGallery(request, env, url, slug, name) {
      const g = await env.DB.prepare(
        'SELECT g.*,a.session_token,a.attempts,a.window_start,a.asset_key FROM galleries g JOIN gallery_access a ON g.gallery_id=a.gallery_id WHERE g.slug=?'
      ).bind(slug).first();
      if (!g) return errorResponse('gallery_not_found',404);
      if (g.status==='expired' || g.expires_at<=nowSec()) return errorResponse('gallery_expired',410);
      if (g.passcode_hash) {
        if (name==='unlock' && request.method==='POST') return unlockGallery(request,env,g);
        const cookie=(request.headers.get('Cookie')||'').split(';').map(s=>s.trim()).find(s=>s.startsWith('phos_access='));
        if (!await sameSecret(cookie?.slice('phos_access='.length),g.session_token)) {
          if (request.method==='GET' && (name==='' || name==='index.html')) {
            return new Response(UNLOCK_PAGE,{headers:{...privateHeaders,'Content-Type':'text/html; charset=utf-8'}});
          }
          return errorResponse('passcode_required',401);
        }
      }
      if (name==='api/feedback') {
        if (!await sameSecret(request.headers.get('X-Phos-Client'),g.client_secret)) return errorResponse('invalid_secret',403);
        if (request.method==='GET' && url.searchParams.get('g')===g.gallery_id) return handleClientGetFeedback(g,env);
        if (request.method==='POST') return handleClientPostFeedback(request,env,g);
      } else if (request.method==='GET' || request.method==='HEAD') return galleryAsset(request,env,g,name);
      return errorResponse('not_found',404);
    }

    async function handleClientGetFeedback(gallery, env) {
      const galleryId=gallery.gallery_id;
      const rows = await env.DB.prepare(
        'SELECT photo_id, picked, rating, note, client_name, updated_at FROM feedback WHERE gallery_id = ? ORDER BY photo_id ASC'
      ).bind(galleryId).all();
      return jsonResponse({
        ok: true,
        gallery: {
          id: gallery.gallery_id,
          title: gallery.title,
          status: gallery.status,
          locked: gallery.status === 'locked',
          expiresAt: gallery.expires_at
        },
        items: (rows.results || []).map((r) => ({
          id: r.photo_id,
          picked: Number(r.picked) === 1,
          rating: Number(r.rating) || 0,
          note: r.note || '',
          clientName: r.client_name || '',
          updatedAt: Number(r.updated_at) || 0
        }))
      });
    }

    async function handleClientPostFeedback(request, env, gallery) {
      if (gallery.status !== 'active') return errorResponse('locked',423);
      let body;
      try { body=await readJSON(request); } catch { return errorResponse('invalid_json',400); }
      const items=body.items;
      if (body.galleryId!==gallery.gallery_id || !await sameSecret(body.clientSecret,gallery.client_secret)) return errorResponse('invalid_gallery',403);
      if (!Array.isArray(items) || !items.length || items.length>MAX_FEEDBACK_BATCH ||
          !items.every(r=>r && typeof r.id==='string' && Number.isInteger(Number(r.id)) && Number(r.id)>0 &&
            Number(r.id)<=gallery.photo_count && r.id===String(Number(r.id)).padStart(3,'0') &&
            typeof r.picked==='boolean' && Number.isInteger(r.rating) && r.rating>=0 && r.rating<=5 &&
            typeof r.note==='string' && r.note.length<=MAX_NOTE_LEN) ||
          new Set(items.map(r=>r.id)).size!==items.length) return errorResponse('invalid_items',400);
      const result=await env.DB.prepare(
        `INSERT INTO feedback (gallery_id,photo_id,picked,rating,note,client_name,updated_at)
         SELECT g.gallery_id,j.value->>'$.id',j.value->>'$.picked',j.value->>'$.rating',j.value->>'$.note','',unixepoch()
         FROM galleries AS g, json_each(?) AS j
         WHERE g.gallery_id=? AND g.status='active' AND g.expires_at>unixepoch()
         ON CONFLICT(gallery_id,photo_id) DO UPDATE SET picked=excluded.picked,rating=excluded.rating,
           note=excluded.note,client_name=excluded.client_name,updated_at=excluded.updated_at`
      ).bind(JSON.stringify(items),gallery.gallery_id).run();
      if (result.meta.changes!==items.length) return errorResponse('locked',423);
      return jsonResponse({ok:true,saved:items.length,updatedAt:nowSec()});
    }

    async function handleAdminListGalleries(env) {
      const res = await env.DB.prepare(
        `SELECT g.gallery_id, g.slug, g.title, g.photo_count, g.file_count, g.status, g.created_at, g.expires_at,
                COALESCE(SUM(CASE WHEN f.picked = 1 THEN 1 ELSE 0 END), 0) AS picked_count,
                COALESCE(SUM(CASE WHEN f.rating > 0 THEN 1 ELSE 0 END), 0) AS rated_count,
                COALESCE(SUM(CASE WHEN TRIM(f.note) != '' THEN 1 ELSE 0 END), 0) AS note_count,
                COALESCE(MAX(f.updated_at), 0) AS last_feedback_at,
                CASE WHEN g.passcode_hash != '' THEN 1 ELSE 0 END AS passcode_required
         FROM galleries g
         LEFT JOIN feedback f ON f.gallery_id = g.gallery_id
         GROUP BY g.gallery_id
         ORDER BY g.created_at DESC`
      ).all();
      return jsonResponse({
        ok: true,
        now: nowSec(),
        galleries: (res.results || []).map((r) => ({
          galleryId: r.gallery_id,
          slug: r.slug,
          title: r.title,
          photoCount: Number(r.photo_count) || 0,
          fileCount: Number(r.file_count) || 0,
          status: r.status,
          createdAt: Number(r.created_at) || 0,
          expiresAt: Number(r.expires_at) || 0,
          pickedCount: Number(r.picked_count) || 0,
          ratedCount: Number(r.rated_count) || 0,
          noteCount: Number(r.note_count) || 0,
          lastFeedbackAt: Number(r.last_feedback_at) || 0,
          passcodeRequired: Number(r.passcode_required) === 1
        }))
      });
    }

    async function handleAdminUpsertGallery(request, env) {
      let body;
      try { body=await readJSON(request,64*1024); } catch { return errorResponse('invalid_json',400); }
      const galleryId=body.galleryId;
      if (!/^[a-f0-9]{8,32}$/.test(galleryId) || !VALID_STATUSES.has(body.status)) return errorResponse('invalid_gallery',400);
      const existing=await env.DB.prepare('SELECT slug, expires_at FROM galleries WHERE gallery_id=?').bind(galleryId).first();
      if (!body.slug) {
        if (!existing) return errorResponse('not_found',404);
        const until=Number.isSafeInteger(body.expiresAt)?body.expiresAt:existing.expires_at;
        await env.DB.prepare('UPDATE galleries SET status=?, expires_at=? WHERE gallery_id=?').bind(body.status,until,galleryId).run();
        return jsonResponse({ok:true,galleryId,status:body.status,expiresAt:until});
      }
      if (!await holdsLease(env,body.lease)) return errorResponse('deployment_changed',409);
      const {slug,clientSecret,passcodeHash,assetKey,title,photoCount,fileCount,status,createdAt,expiresAt}=body;
      if (!/^[A-Za-z0-9]{24}$/.test(slug) || !/^[a-f0-9]{32}$/.test(clientSecret) ||
          !/^[A-Za-z0-9+/]{43}=$/.test(assetKey) || !(passcodeHash==='' || /^[a-f0-9]{64}$/.test(passcodeHash)) ||
          typeof title!=='string' || !Number.isSafeInteger(photoCount) || photoCount<1 || photoCount>19800 ||
          fileCount!==photoCount+1 || !Number.isSafeInteger(expiresAt) || expiresAt<=nowSec() ||
          !Number.isSafeInteger(createdAt)) return errorResponse('invalid_gallery',400);
      if (existing) {
        if (existing.slug===slug) return jsonResponse({ok:true,galleryId,slug});
        return errorResponse('immutable_gallery',409);
      }
      const files=await env.DB.prepare('SELECT COUNT(*) AS n FROM manifest_entries WHERE gallery_id=?').bind(galleryId).first();
      if (Number(files?.n)!==fileCount) return errorResponse('incomplete_manifest',409);
      const verifier=passcodeHash ? await sha256Hex(galleryId+':'+passcodeHash) : '';
      await env.DB.batch([
        env.DB.prepare(`INSERT INTO galleries (gallery_id,slug,title,client_secret,passcode_hash,photo_count,file_count,status,created_at,expires_at)
          VALUES (?,?,?,?,?,?,?,?,?,?)`).bind(galleryId,slug,title,clientSecret,verifier,photoCount,fileCount,status,createdAt,expiresAt),
        env.DB.prepare('INSERT INTO gallery_access (gallery_id,asset_key,session_token) VALUES (?,?,?)')
          .bind(galleryId,assetKey,crypto.randomUUID())
      ]);
      return jsonResponse({ok:true,galleryId,slug,status,expiresAt});
    }

    async function holdsLease(env,owner) {
      if (!owner) return false;
      const lock=await env.DB.prepare('SELECT owner FROM deployment_lock WHERE id=1 AND expires_at>unixepoch()').first();
      return await sameSecret(lock?.owner,owner);
    }
    // Multiple Macs and windows can upload blobs in parallel. Only the writer
    // that still owns the exact manifest revision may replace the active site.
    async function deploymentLease(request,env) {
      let body;
      try {body=await readJSON(request,1024);} catch {return errorResponse('invalid_json',400);}
      const {lease,revision,release}=body;
      if (!/^[a-f0-9]{32}$/.test(lease)) return errorResponse('invalid_lease',400);
      if (release===true) {
        await env.DB.prepare("UPDATE deployment_lock SET owner='',expires_at=0 WHERE id=1 AND owner=?").bind(lease).run();
        return jsonResponse({ok:true});
      }
      if (!Number.isSafeInteger(revision)) return errorResponse('invalid_revision',400);
      const res=await env.DB.prepare(`UPDATE deployment_lock SET
        revision=CASE WHEN owner=? THEN revision ELSE revision+1 END,owner=?,expires_at=unixepoch()+900
        WHERE id=1 AND (owner=? OR (expires_at<=unixepoch() AND revision=?))`).bind(lease,lease,lease,revision).run();
      if (res.meta.changes!==1) return errorResponse('deployment_changed',409);
      return jsonResponse({ok:true});
    }

    async function handleAdminDeleteGallery(url, env, request) {
      let body;
      try {body=await readJSON(request,1024);} catch {return errorResponse('invalid_json',400);}
      if (!await holdsLease(env,body.lease)) return errorResponse('deployment_changed',409);
      const galleryId = (url.searchParams.get('g') || '').trim();
      if (!galleryId) {
        return jsonResponse({ ok: false, error: 'missing_gallery_id' }, 400);
      }
      await env.DB.batch([
        env.DB.prepare('DELETE FROM gallery_access WHERE gallery_id = ?').bind(galleryId),
        env.DB.prepare('DELETE FROM feedback WHERE gallery_id = ?').bind(galleryId),
        env.DB.prepare('DELETE FROM manifest_entries WHERE gallery_id = ?').bind(galleryId),
        env.DB.prepare('DELETE FROM galleries WHERE gallery_id = ?').bind(galleryId)
      ]);
      return jsonResponse({ ok: true, deleted: galleryId });
    }

    async function handleAdminGetFeedback(url, env) {
      const galleryId = (url.searchParams.get('g') || '').trim();
      if (!galleryId) {
        return jsonResponse({ ok: false, error: 'missing_gallery_id' }, 400);
      }
      if (!await env.DB.prepare('SELECT gallery_id FROM galleries WHERE gallery_id=?').bind(galleryId).first())
        return errorResponse('gallery_not_found',404);
      const since = Math.max(0, Math.trunc(Number(url.searchParams.get('since') || '0') || 0));
      const rows = since > 0
        ? await env.DB.prepare(
            'SELECT photo_id, picked, rating, note, client_name, updated_at FROM feedback WHERE gallery_id = ? AND updated_at > ? ORDER BY photo_id ASC'
          ).bind(galleryId, since).all()
        : await env.DB.prepare(
            'SELECT photo_id, picked, rating, note, client_name, updated_at FROM feedback WHERE gallery_id = ? ORDER BY photo_id ASC'
          ).bind(galleryId).all();
      return jsonResponse({
        ok: true,
        galleryId,
        items: (rows.results || []).map((r) => ({
          id: r.photo_id,
          picked: Number(r.picked) === 1,
          rating: Number(r.rating) || 0,
          note: r.note || '',
          clientName: r.client_name || '',
          updatedAt: Number(r.updated_at) || 0
        }))
      });
    }

    async function handleAdminGetManifest(env) {
      const [lock,files,albums]=await env.DB.batch([
        env.DB.prepare('SELECT revision,expires_at FROM deployment_lock WHERE id=1'),
        env.DB.prepare(`SELECT path,gallery_id,asset_hash,size_bytes FROM manifest_entries
          WHERE gallery_id='__system__' OR gallery_id IN (SELECT gallery_id FROM galleries) ORDER BY path`),
        env.DB.prepare('SELECT gallery_id,status,expires_at,file_count FROM galleries')
      ]);
      const row=lock.results[0];
      if (!row || row.expires_at>nowSec()) return errorResponse('deployment_busy',409);
      return jsonResponse({ok:true,now:nowSec(),revision:row.revision,
        entries:files.results.map(r=>({path:r.path,galleryId:r.gallery_id,assetHash:r.asset_hash,sizeBytes:r.size_bytes})),
        galleries:albums.results.map(g=>({galleryId:g.gallery_id,status:g.status,expiresAt:g.expires_at,fileCount:g.file_count}))
      });
    }

    async function handleAdminPostManifest(request,env) {
      let body;
      try {body=await readJSON(request,8*1024*1024);} catch {return errorResponse('invalid_json',400);}
      if (!await holdsLease(env,body.lease)) return errorResponse('deployment_changed',409);
      const {removeGalleryIds,entries}=body;
      if (!Array.isArray(entries) || entries.length>19800 || !Array.isArray(removeGalleryIds) ||
          !entries.every(e=>e && typeof e.path==='string' && e.path.startsWith('/') && !e.path.includes('..') &&
             typeof e.galleryId==='string' && /^[a-f0-9]{32}$/.test(e.assetHash) && Number.isSafeInteger(e.sizeBytes))) {
        return errorResponse('invalid_manifest',400);
      }
      // Parameterized batches stay within D1 value limits. Unregistered rows
      // never enter a subsequent manifest or become accessible through /g/.
      const stmts=[
        env.DB.prepare(`DELETE FROM manifest_entries WHERE gallery_id!='__system__' AND
          gallery_id NOT IN (SELECT gallery_id FROM galleries)`),
        env.DB.prepare(`DELETE FROM manifest_entries WHERE gallery_id IN (SELECT value FROM json_each(?)) AND
          gallery_id IN (SELECT gallery_id FROM galleries WHERE expires_at<=unixepoch() OR status='expired')`)
          .bind(JSON.stringify(removeGalleryIds))
      ];
      const upsert=env.DB.prepare(`INSERT INTO manifest_entries(path,gallery_id,asset_hash,size_bytes,updated_at)
        SELECT value->>'$.path',value->>'$.galleryId',value->>'$.assetHash',value->>'$.sizeBytes',unixepoch()
        FROM json_each(?) WHERE 1 ON CONFLICT(path) DO UPDATE SET asset_hash=excluded.asset_hash,
        size_bytes=excluded.size_bytes,updated_at=excluded.updated_at
        WHERE manifest_entries.gallery_id=excluded.gallery_id`);
      for(let i=0;i<entries.length;i+=1000) stmts.push(upsert.bind(JSON.stringify(entries.slice(i,i+1000))));
      await env.DB.batch(stmts);
      return jsonResponse({ok:true,applied:entries.length});
    }

    export default {
      async fetch(request,env) {
        const url=new URL(request.url), path=url.pathname;
        try {
          const origin=request.headers.get('Origin');
          if (origin && origin!==url.origin) return errorResponse('cross_origin',403);
          if (path==='/api/health' && request.method==='GET') {
            await env.DB.prepare('SELECT id FROM deployment_lock WHERE id=1').first();
            return jsonResponse({ok:true,version:WORKER_VERSION});
          }
          const gallery=path.match(/^\/g\/([a-zA-Z0-9]{24})\/(.*)$/);
          if (gallery) return await handleGallery(request,env,url,gallery[1],gallery[2]);
          if (path.startsWith('/api/admin/')) {
            if (!await isAdminAuthorized(request,env)) return errorResponse('unauthorized',401);
            switch (request.method+' '+path) {
              case 'GET /api/admin/galleries': return await handleAdminListGalleries(env);
              case 'POST /api/admin/galleries': return await handleAdminUpsertGallery(request,env);
              case 'DELETE /api/admin/galleries': return await handleAdminDeleteGallery(url,env,request);
              case 'GET /api/admin/feedback': return await handleAdminGetFeedback(url,env);
              case 'GET /api/admin/manifest': return await handleAdminGetManifest(env);
              case 'POST /api/admin/manifest': return await handleAdminPostManifest(request,env);
              case 'POST /api/admin/deployment': return await deploymentLease(request,env);
            }
          }
          if (['/','/index.html','/sw.js','/robots.txt'].includes(path)) return await env.ASSETS.fetch(request);
          return errorResponse('not_found',404);
        } catch {
          return errorResponse('internal_error',500);
        }
      }
    };
    """#
}
