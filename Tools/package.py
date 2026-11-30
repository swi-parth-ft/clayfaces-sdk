"""Verify and package the Clayfaces head-and-hands developer kit."""
import gzip
import hashlib
import json
import plistlib
import struct
import sys
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED, ZIP_STORED

root = Path(__file__).resolve().parents[1]
destination = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else root / 'Releases'
destination.mkdir(parents=True, exist_ok=True)
name = 'Clayfaces-0.1.3'
archive = destination / (name + '.zip')
fields = json.loads((root/'Catalog/ClayfacesControls.json').read_bytes())
actions = json.loads((root/'Catalog/Actions.json').read_bytes())
assert len(fields) == 95 and len({f['category'] for f in fields}) == 11
assert not any(f['category'] in {'Body','Clothing'} for f in fields)
assert len({a['id'] for a in actions}) == 54
for asset in ['iOS/Sources/Clayfaces/Resources/LumaControls.json','WebAssets/LumaControls.json']:
    assert fields == json.loads((root/asset).read_bytes())
files = sorted((root/'WebAssets/stages').glob('*'))
assert len(files) == 55 and all(f.name.startswith('headAndHands-') for f in files)
hands = 0
for action in actions:
    track = json.loads(gzip.decompress((root/'WebAssets/stages'/('headAndHands-'+action['id']+'.json.gz')).read_bytes()))
    assert track['id'] == action['id'] and track['duration'] > 0 and track['frames']
    assert all(len(f['projection'])==16 and len(f['rotation'])==4 and 'arms' not in f for f in track['frames'])
    hands += int(any(f['hands'] for f in track['frames']))
assert hands == 31
def packet_refs(value):
    if isinstance(value,list):
        for item in value:
            yield from packet_refs(item)
    if isinstance(value,dict):
        if '$ref' in value:
            yield value['$ref']
        else:
            for item in value.values():
                yield from packet_refs(item)
manifest = json.loads((root/'WebAssets/manifest.json').read_bytes())
referenced = {key + '.cf' for key in packet_refs(manifest)}
packets = {p.name for p in (root/'WebAssets/chunks').iterdir() if not p.name.startswith('.')}
if referenced != packets:
    raise ValueError(f'Missing web packets: {referenced-packets}. Unused web packets: {packets-referenced}.')
# Verify the native packet, standalone PNGs and lazy web packets all ship the same artwork.
web = root/'WebAssets'
layout = json.loads((root/'Artwork/sticker-layout.json').read_bytes())
native = plistlib.loads((root/'iOS/Sources/Clayfaces/Resources/LumaStickerArtwork.lumapack').read_bytes())
stickers = manifest['libraries']['LumaStickerArtwork']
image_index = json.loads((web/'artwork.json').read_bytes())
masters = {'stickers/'+p.stem+'.png' for p in (root/'Artwork/Stickers').glob('*.svg')}
references = {prop[field] for style in layout.values() for prop in style['props']
              for field in ('image','trail') if field in prop}
assert len(masters) == 26 and masters == references == native['textures'].keys() == stickers['textures'].keys()
assert layout == stickers['styles'] == native['styles']
assert set(image_index.values()) == {f.relative_to(web).as_posix() for f in (web/'artwork').glob('*.png')}
for key, data in native['textures'].items():
    assert data.startswith(b'\x89PNG\r\n\x1a\n') and (web/image_index[key]).read_bytes() == data
    ref = stickers['textures'][key]['$ref']
    raw = gzip.decompress((web/'chunks'/(ref+'.cf')).read_bytes())
    assert hashlib.sha256(raw).hexdigest() == ref
    header_len, = struct.unpack_from('<I',raw)
    first, length = json.loads(raw[4:4+header_len])['$bytes']
    offset = 4 + (header_len+3)//4*4 + first
    assert length == len(data) and raw[offset:offset+length] == data
include = ['README.md','LICENSE','Catalog','iOS','Web','WebAssets','Artwork',
           'Conversion/build-stickers.py','Tools/package.py']
pending = archive.with_suffix('.partial')
ignored = {'.DS_Store','xcuserdata','.swiftpm','.build','__pycache__','.git'}
with ZipFile(pending,'w',allowZip64=True) as z:
    for folder in include:
        loc=root/folder
        entries=sorted(loc.rglob('*')) if loc.is_dir() else [loc]
        for f in entries:
            rel=f.relative_to(root)
            if not f.is_file() or set(rel.parts)&ignored: continue
            if 'notch-grip' in f.name or f.name.startswith(('LumaBody','LumaFabric','chestAndHands-')):
                raise ValueError('Unexpected asset '+str(rel))
            compress=ZIP_STORED if f.suffix in {'.gz','.cf','.png'} else ZIP_DEFLATED
            z.write(f,name+'/'+rel.as_posix(),compress_type=compress)
with ZipFile(pending) as z:
    if bad:=z.testzip(): raise ValueError('Corrupt archive member '+bad)
pending.replace(archive)
with archive.open('rb') as f: digest=hashlib.file_digest(f,'sha256').hexdigest()
archive.with_suffix('.sha256').write_text(f'{digest}  {archive.name}\n')
print(f'{archive} ({archive.stat().st_size:,} bytes)\n{digest}')
