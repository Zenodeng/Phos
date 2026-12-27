"""Refresh the curated CC0 catalogue. Uses only museum images, never a user library."""
import concurrent.futures, hashlib, io, json, subprocess, sys
from pathlib import Path
from PIL import Image,ImageOps
from urllib.parse import urlparse
root=Path(__file__).resolve().parents[1]
cache=Path(sys.argv[1])
cache.mkdir(exist_ok=True,parents=True)
dest=root/'Resources/Models/PhotoMasters'
dest.mkdir(exist_ok=True)
def get(url,p):
    if not p.exists():
        subprocess.run(['curl','-fsS','--proto','=https','--max-time','30','--retry','2',url,'-o',str(p)+'.part'],check=True)
        Path(str(p)+'.part').replace(p)
    return p.read_bytes()
def work(x):
    url=x['images']['web']['url']
    assert urlparse(url).hostname=='openaccess-cdn.clevelandart.org' and urlparse(x['url']).hostname=='clevelandart.org'
    name=str(x['id'])+'.jpg'
    raw=get(url,cache/name)
    im=ImageOps.exif_transpose(Image.open(io.BytesIO(raw))).convert('RGB')
    im.thumbnail((480,480),Image.Resampling.LANCZOS)
    im.save(dest/name,quality=91,optimize=True)
    return dict(id=x['id'],title=x['title'],date=x['creation_date'],source=x['url'],technique=x['technique'],license='CC0',url=url,sha256=hashlib.sha256(raw).hexdigest())
result=[]
with concurrent.futures.ThreadPoolExecutor(3) as pool:
    for term,i in [('Atget',23),('Cameron',293),('Emerson',110),('Talbot',994),('Marville',635),('Baldus',214)]:
        query='https://openaccess-api.clevelandart.org/api/artworks/?q='+term+'&has_image=1&cc0=1&limit=70'
        items=[x for x in json.loads(get(query,cache/(term+'.json')))['data'] if x.get('type')=='Photograph' and x.get('share_license_status')=='CC0' and len(x['creators'])==1 and x['creators'][0]['id']==i and x['creators'][0]['role']=='artist' and not x['creators'][0].get('qualifier')]
        works=[]
        for f in [pool.submit(work,x) for x in items]:
            try: works.append(f.result())
            except Exception as e:print(e)
        assert len(works)>=3 and len({x['sha256'] for x in works})==len(works)
        print(term,len(works),flush=True)
        result.append(dict(id=term,name=items[0]['creators'][0]['description'].split(' (')[0],works=works))
(dest/'catalog.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
