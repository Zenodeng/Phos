"""Independent style archive writers with a barrier after reading the same head."""
from pathlib import Path
import fcntl
import hashlib
import json
import os
import select
import shutil
import subprocess
import sys
import tempfile

root, report = (Path(p).resolve() for p in sys.argv[1:])
assert root.name.startswith('Phos524.') and root.parent == Path('/private/tmp')
area = root / 'races'
area.mkdir()
env = dict(os.environ, HOME=str(root / 'home'), CFFIXED_USER_HOME=str(root / 'home'), TMPDIR=str(root / 'tmp') + '/')
prefix = ['sandbox-exec', '-f', env['PHOS_524_SANDBOX']] if env.get('PHOS_524_SANDBOX') else []


def read(path):
    return json.loads(path.read_bytes())['exemplars']


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def start(folder, addition, count):
    worker = subprocess.Popen(prefix + [str(root / 'race'), str(folder), main.stem, addition],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              cwd=root, env=env, text=True, bufsize=1)
    if not select.select([worker.stdout], [], [], 20)[0]:
        worker.terminate()
        worker.wait(timeout=10)
        raise RuntimeError('worker did not reach read barrier')
    ready = worker.stdout.readline().strip()
    if ready != f'READY {count}':
        worker.terminate()
        raise RuntimeError((ready, worker.communicate(timeout=10)))
    return worker


def commit(*workers):
    for worker in workers:
        worker.stdin.write('commit\n')
        worker.stdin.flush()
    outcomes = []
    for worker in workers:
        stdout, stderr = worker.communicate(timeout=20)
        assert worker.returncode == 0, (worker.returncode, stderr[-250:])
        outcomes.append(stdout.strip())
    return outcomes


by_name = {}
for path in (root / 'profiles').glob('*.json'):
    sample, = read(path)
    if not sample['origin'].get('copyID'):
        by_name[sample['fileName']] = path
main, first, second = [by_name[name] for name in ('2414.ARW', '2783.RAF', '3582.NEF')]
rows = []
for case in ('two-appends', 'delete', 'same-bytes-recreated', 'busy', 'backup-failure'):
    for iteration in range(30):
        with tempfile.TemporaryDirectory(prefix=case + '-', dir=area) as tmp:
            folder = Path(tmp)
            for source in (main, first, second):
                shutil.copy2(source, folder / source.name)
            head = folder / main.name
            history = folder / 'History' / main.stem
            stale = start(folder, first.stem, 1)
            if case == 'two-appends':
                other = start(folder, second.stem, 1)
                order = [first, second]
                pending = [stale, other]
                if iteration % 2:
                    pending.reverse()
                    order.reverse()
                result = commit(*pending)
                assert result.count('COMMITTED') == 1 and result.count('BUSY') + result.count('CHANGED') == 1
                assert len(read(head)) == 2
                middle = digest(head)
                retry = order[1 - result.index('COMMITTED')].stem
                assert commit(start(folder, retry, 2)) == ['COMMITTED']
                assert {item['id'] for item in read(head)} == {read(p)[0]['id'] for p in (main, first, second)}
                assert len(read(head)) == 3
                assert sorted(map(digest, history.glob('*.json'))) == sorted([digest(main), middle])
            elif case in ('delete', 'same-bytes-recreated'):
                assert commit(start(folder, 'delete', 1)) == ['COMMITTED']
                assert not head.exists()
                if case == 'same-bytes-recreated':
                    shutil.copy2(main, head)
                result = commit(stale)
                assert result == ['CHANGED']
                assert (not head.exists()) if case == 'delete' else digest(head) == digest(main)
                assert list(map(digest, history.glob('*.json'))) == [digest(main)]
            elif case == 'busy':
                with (folder / '.write-lock').open('ab') as handle:
                    fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    result = commit(stale)
                    assert result == ['BUSY'] and digest(head) == digest(main) and not history.exists()
                assert commit(start(folder, first.stem, 1)) == ['COMMITTED'] and len(read(head)) == 2
            else:
                (folder / 'History').write_bytes(b'blocked history directory')
                result = commit(stale)
                assert result == ['BACKUP_UNAVAILABLE'] and digest(head) == digest(main)
                assert (folder / 'History').read_bytes() == b'blocked history directory'
            rows.append(dict(group=case, iteration=iteration + 1, outcomes=result, before=digest(main),
                             samples=len(read(head)) if head.exists() else 0,
                             after=digest(head) if head.exists() else None,
                             backups=sorted(map(digest, history.glob('*.json')))))
    print('PASS R07', case, iteration + 1, flush=True)
assert len(rows) == 150
(report / 'processes.json').write_text(json.dumps(rows, indent=2) + '\n')
