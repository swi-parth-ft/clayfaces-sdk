"""Rebuild the native and web stickers from Artwork/Stickers.

Authoring dependencies: resvg-py==0.5.0 and Pillow==13.0.0.
Run after editing an SVG master or the sticker layout.
"""
import gzip
import hashlib
import io
import json
import os
import plistlib
import struct
from pathlib import Path
import xml.etree.ElementTree as ET

from PIL import Image
import resvg_py

ROOT = Path(__file__).resolve().parents[1]
WEB = ROOT / "WebAssets"

def compact(value):
    return json.dumps(value, separators=(",", ":")).encode()

def referenced_chunks(node):
    if isinstance(node, dict):
        if "$ref" in node:
            yield node["$ref"]
        else:
            for child in node.values():
                yield from referenced_chunks(child)
    elif isinstance(node, list):
        for child in node:
            yield from referenced_chunks(child)

def write(path, data):
    pending = path.with_suffix(path.suffix + ".pending")
    pending.write_bytes(data)
    os.replace(pending, path)

def write_texture_chunk(png):
    header = compact({"$bytes": [0, len(png)]})
    packet = struct.pack("<I", len(header)) + header + b" " * (-len(header) % 4) + png
    key = hashlib.sha256(packet).hexdigest()
    target = WEB / "chunks" / (key + ".cf")
    if not target.exists():
        write(target, gzip.compress(packet, compresslevel=3, mtime=0))
    return {"$ref": key}

def render(svg):
    canvas = ET.parse(svg).getroot()
    size = int(canvas.attrib["width"]), int(canvas.attrib["height"])
    data = resvg_py.svg_to_bytes(svg_path=str(svg), zoom=3, skip_system_fonts=True)
    with Image.open(io.BytesIO(data)) as raw:
        image = raw.convert("RGBA").resize(size, Image.Resampling.LANCZOS)
    alpha = image.getchannel("A")
    if alpha.getextrema()[0] != 0 or not alpha.getbbox():
        raise ValueError(f"Expected a visible sticker on transparent canvas: {svg}")
    buffer = io.BytesIO()
    image.save(buffer, format="PNG", compress_level=9)
    return buffer.getvalue()

def main():
    styles = json.loads((ROOT / "Artwork/sticker-layout.json").read_bytes())
    textures = {"stickers/" + svg.stem + ".png": render(svg)
                for svg in sorted((ROOT / "Artwork/Stickers").glob("*.svg"))}
    used = {prop[key] for style in styles.values() for prop in style["props"]
            for key in ("image", "trail") if key in prop}
    if used != textures.keys():
        raise ValueError(f"Layout and artwork differ: {used ^ textures.keys()}")

    manifest_path = WEB / "manifest.json"
    manifest = json.loads(manifest_path.read_bytes())
    prior = manifest["libraries"]["LumaStickerArtwork"]
    old_chunks = set(referenced_chunks(prior))
    image_index = WEB / "artwork.json"
    images = json.loads(image_index.read_bytes())
    old_images = {images.pop(key) for key in prior["textures"]}
    packet = {"styles": styles, "textures": textures}
    manifest["libraries"]["LumaStickerArtwork"] = {
        "styles": styles,
        "textures": {name: write_texture_chunk(png) for name, png in textures.items()},
    }
    for name, png in textures.items():
        asset = "artwork/" + hashlib.sha256(png).hexdigest() + ".png"
        write(WEB / asset, png)
        images[name] = asset
    native = ROOT / "iOS/Sources/Clayfaces/Resources/LumaStickerArtwork.lumapack"
    write(native, plistlib.dumps(packet, fmt=plistlib.FMT_BINARY))
    write(manifest_path, compact(manifest))
    write(image_index, compact(images))
    for key in old_chunks.difference(referenced_chunks(manifest)):
        (WEB / "chunks" / (key + ".cf")).unlink(missing_ok=True)
    for asset in old_images.difference(images.values()):
        (WEB / asset).unlink(missing_ok=True)
    print(f"Built {len(textures)} stickers for iOS and web.")

if __name__ == "__main__":
    main()
