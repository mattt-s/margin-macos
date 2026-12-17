"""Copy selected local Ollama manifests and their verified layers, without replacing files."""
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def verify(path, layer):
    if path.is_symlink() or path.stat().st_size != layer["size"]:
        raise ValueError(f"Unexpected model file: {path}")
    digest = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(4 * 1024 * 1024), b''):
            digest.update(block)
    if 'sha256:' + digest.hexdigest() != layer['digest']:
        raise ValueError(f"Checksum mismatch: {path}")


def copy_models(source, dest, names):
    source, dest = source.resolve(), dest.resolve()
    if source == dest:
        raise ValueError('Choose an independent destination')
    verified = set()
    for name in names:
        if not re.fullmatch(r'[a-zA-Z0-9][\w.-]*:[a-zA-Z0-9][\w.-]*', name):
            raise ValueError(name)
        manifest = Path('manifests/registry.ollama.ai/library') / name.replace(':', '/')
        raw = (source / manifest).read_bytes()
        metadata = json.loads(raw)
        target = dest / manifest
        if target.exists() and target.read_bytes() != raw:
            raise FileExistsError(target)
        for layer in [metadata['config'], *metadata['layers']]:
            digest = layer['digest']
            if not re.fullmatch('sha256:[a-f0-9]{64}', digest):
                raise ValueError(digest)
            if digest in verified:
                continue
            blob = Path('blobs') / digest.replace(':', '-')
            path = dest / blob
            path.parent.mkdir(parents=True, exist_ok=True)
            if path.exists():
                verify(path, layer)
            else:
                with tempfile.TemporaryDirectory(dir=dest) as work:
                    tmp = Path(work) / path.name
                    # APFS copy-on-write clones are independent files.
                    if subprocess.call(['/bin/cp', '-c', str(source / blob), str(tmp)]) != 0:
                        shutil.copyfile(source / blob, tmp)
                    verify(tmp, layer)
                    tmp.rename(path)
            verified.add(digest)
        target.parent.mkdir(parents=True, exist_ok=True)
        if not target.exists():
            with tempfile.TemporaryDirectory(dir=dest) as work:
                tmp = Path(work) / 'manifest'
                tmp.write_bytes(raw)
                tmp.rename(target)
        print(name, "verified", flush=True)


if __name__ == '__main__':
    copy_models(Path.home() / '.ollama/models', Path(sys.argv[1]), sys.argv[2:])
