"""Exercise public browser downloads without loading any model code."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

model = sys.argv[1]
assert model in ('flint','inkling')
files = json.loads(Path(__file__).with_name(f'{model}.json').read_text())
total = sum(size for _,size,_,_ in files)
with tempfile.TemporaryDirectory() as scratch:
    root = Path(scratch)/model
    for cycle in (1,2):
        assert not root.exists() and shutil.disk_usage(scratch).free >= total + 2_000_000_000
        root.mkdir()
        for name,size,digest,url in files:
            assert url.startswith(('https://codegraff.com/flint/files/', 'https://huggingface.co/thinkingmachines/Inkling-2-Mini/resolve/'))
            path = root / name
            assert path.resolve().is_relative_to(root.resolve()) and not path.exists()
            path.parent.mkdir(exist_ok=True,parents=True)
            print(model,cycle,name,size,flush=True)
            subprocess.run(['curl','--fail','--silent','--show-error','--location','--proto','=https',
                            '--retry','4','--continue-at','-','--speed-limit','1024','--speed-time','90',
                            '--output',str(path),url],check=True)
            assert path.stat().st_size == size
            with path.open('rb') as content:
                if len(digest) == 64:
                    actual = hashlib.file_digest(content, 'sha256').hexdigest()
                else:
                    actual = hashlib.sha1(f'blob {size}\0'.encode() + content.read(),usedforsecurity=False).hexdigest()
                assert actual == digest, name
        shutil.rmtree(root)
        assert not root.exists() and not list(Path(scratch).iterdir())
        print(f'PASS {model} cycle={cycle} verified_files={len(files)} bytes={total} deleted=true',flush=True)
