import * as T from "./vendor/three.js";
import { floats, uints, half, mix, ramp, json } from "./packets.js";

const vector = () => new T.Vector3();
const basis = new T.Matrix4().makeRotationX(-Math.PI / 2);
const key = vector().set(-1.2, 2.1, 3).normalize(),
  fill = vector().set(2, 0.8, 3).normalize();
const bytes16 = (bytes) =>
  new Uint16Array(bytes.buffer, bytes.byteOffset, bytes.length / 2);

export async function loadTrack(url) {
  const response = await fetch(url);
  if (!response.ok) throw Error("Could not load performance " + url.pathname);
  // Some static hosts transparently decompress .gz assets.
  const data = await response.arrayBuffer();
  if (new Uint8Array(data)[0] !== 31)
    return JSON.parse(new TextDecoder().decode(data));
  return new Response(
    new Blob([data]).stream().pipeThrough(new DecompressionStream("gzip")),
  ).json();
}

async function makeHand(store, descriptor, surface, tracks, skin) {
  const [rest, indices, poses] = await Promise.all(
    ["base", "indices", "poses"].map((k) => store.get(descriptor[k])),
  );
  const base = floats(rest),
    count = base.length / 8,
    delta = bytes16(poses),
    bank = {};
  for (const track of tracks) {
    if (!surface?.[track]) throw Error("Missing fitted hand track " + track);
    bank[track] = bytes16(await store.get(surface[track]));
  }
  const g = new T.BufferGeometry();
  const pos = new T.BufferAttribute(new Float32Array(3 * count), 3),
    rgb = new T.BufferAttribute(new Float32Array(3 * count), 3);
  g.setAttribute("position", pos);
  g.setAttribute("color", rgb);
  g.setIndex(new T.BufferAttribute(uints(indices), 1));
  const mesh = new T.Mesh(
    g,
    new T.MeshBasicMaterial({ vertexColors: true, side: T.DoubleSide }),
  );
  mesh.frustumCulled = false;
  const p = vector(),
    n = vector(),
    t = vector(),
    u = vector();
  const m = new T.Matrix4(),
    sm = new T.Matrix4(),
    normal = new T.Matrix3(),
    sn = new T.Matrix3();
  function update(h) {
    m.multiplyMatrices(basis, new T.Matrix4().fromArray(h.model));
    normal.setFromMatrix4(m);
    const weights = h.weights.flatMap((w, i) =>
      w > 0 ? [[w, i * count * 8]] : [],
    );
    const fit = h.surface,
      data = fit && bank[fit.track],
      gain = fit?.amount ?? 0;
    const f = data
      ? Math.max(0, Math.min(1, fit.progress)) * (data.length / (count * 8) - 1)
      : 0;
    const a = Math.floor(f) * count * 8,
      b = Math.ceil(f) * count * 8;
    if (fit) {
      sm.multiplyMatrices(basis, new T.Matrix4().fromArray(fit.model));
      sn.setFromMatrix4(sm);
    }
    for (let i = 0; i < count; i++) {
      const j = i * 8;
      p.fromArray(base, j);
      n.fromArray(base, j + 4);
      for (const [w, offset] of weights) {
        const k = j + offset;
        p.x += w * half[delta[k]];
        p.y += w * half[delta[k + 1]];
        p.z += w * half[delta[k + 2]];
        n.x += w * half[delta[k + 4]];
        n.y += w * half[delta[k + 5]];
        n.z += w * half[delta[k + 6]];
      }
      p.applyMatrix4(m);
      n.applyMatrix3(normal).normalize();
      let occ = 0;
      if (data && gain > 0) {
        const sample = (k) =>
          mix(half[data[a + j + k]], half[data[b + j + k]], f % 1);
        t.set(sample(0), sample(1), sample(2)).applyMatrix4(sm);
        u.set(sample(4), sample(5), sample(6)).applyMatrix3(sn).normalize();
        p.lerp(t, gain);
        n.lerp(u, gain).normalize();
        occ = sample(7) * gain;
      }
      pos.setXYZ(i, p.x, p.y, p.z);
      const diffuse =
        (0.42 +
          0.51 * Math.max(0, n.dot(key)) +
          0.24 * Math.max(0, n.dot(fill))) *
        (1 - 0.72 * Math.min(1, Math.max(0, occ)));
      const nail = 0.13 * base[j + 3];
      rgb.setXYZ(
        i,
        mix(skin.r, 0.96, nail) * diffuse,
        mix(skin.g, 0.66, nail) * diffuse,
        mix(skin.b, 0.52, nail) * diffuse,
      );
    }
    pos.needsUpdate = rgb.needsUpdate = true;
  }
  return { mesh, update };
}

function spiralMotion(centers, rings, rest) {
  const points = centers.map((p) => vector().fromArray(p)),
    forward = points[1].clone().sub(points[0]).normalize();
  const axis = forward
    .clone()
    .cross(vector().set(0, 1, 0))
    .normalize();
  let previous = forward,
    total = 0;
  const chain = points.slice(1).map((p, i) => {
    const segment = p.clone().sub(points[i]),
      direction = segment.clone().normalize(),
      length = segment.length();
    const bend = Math.atan2(
      axis.dot(previous.clone().cross(direction)),
      previous.dot(direction) - previous.dot(axis) * direction.dot(axis),
    );
    total += length;
    previous = direction;
    return { segment, length, bend };
  });
  return (amount, attr) => {
    const front = Math.max(0, Math.min(1, amount)) * (total + 0.14),
      center = points[0].clone(),
      joints = [new T.Matrix4()];
    let distance = 0,
      angle = 0;
    for (const [i, { segment, length, bend }] of chain.entries()) {
      const t = Math.max(0, Math.min(1, (front - distance) / 0.14));
      angle -= bend * t * t * (3 - 2 * t);
      const q = new T.Quaternion().setFromAxisAngle(axis, angle);
      center.add(segment.clone().applyQuaternion(q));
      joints.push(
        new T.Matrix4()
          .makeRotationFromQuaternion(q)
          .setPosition(
            center.clone().sub(points[i + 1].clone().applyQuaternion(q)),
          ),
      );
      distance += length;
    }
    const p = vector();
    for (let i = 0; i < rings.length; i++) {
      p.fromArray(rest, i * 3).applyMatrix4(joints[rings[i]]);
      attr.setXYZ(i, p.x, p.y, p.z);
    }
    attr.needsUpdate = true;
  };
}

export function stageActors(parent, store, lib, root) {
  const imageIndex = json(new URL("artwork.json", root)),
    loader = new T.TextureLoader();
  const textures = new Map(),
    tracks = new Map();
  let generation = 0,
    current = null;
  async function texture(name) {
    const url = (await imageIndex)[name];
    if (!url) throw Error("Missing original texture " + name);
    if (!textures.has(url))
      textures.set(
        url,
        loader.loadAsync(new URL(url, root).href).then((t) => {
          t.colorSpace = T.SRGBColorSpace;
          return t;
        }),
      );
    return textures.get(url);
  }
  async function effectMesh(action, e, skin) {
    let mesh, animate;
    if (e.kind === "prop") {
      const desc = lib.LumaStickerProps.meshes[action][e.part];
      const [vb, ib] = await Promise.all([
        store.get(desc.vertices),
        store.get(desc.indices),
      ]);
      const v = floats(vb),
        count = v.length / 8,
        g = new T.BufferGeometry();
      for (const [name, offset, size] of [
        ["position", 0, 3],
        ["normal", 3, 3],
        ["uv", 6, 2],
      ]) {
        const data = new Float32Array(count * size);
        for (let i = 0; i < count; i++)
          data.set(v.subarray(8 * i + offset, 8 * i + offset + size), i * size);
        g.setAttribute(name, new T.BufferAttribute(data, size));
      }
      g.setIndex(new T.BufferAttribute(bytes16(ib), 1));
      const color =
        desc.material === "skin"
          ? skin
          : desc.material === "mouthpiece"
            ? new T.Color(0.125, 0.069, 0.768)
            : new T.Color(1, 1, 1);
      const m = new T.MeshLambertMaterial({
        color,
        side: T.DoubleSide,
        transparent: true,
      });
      if (desc.material === "spiral") {
        m.map = await texture("spiral");
        const rig = lib.LumaStickerProps.spiralRig;
        animate = spiralMotion(
          rig.centers,
          await store.get(rig.rings),
          g.attributes.position.array.slice(),
        );
      }
      mesh = new T.Mesh(g, m);
    } else {
      const prop = lib.LumaStickerArtwork.styles[action].props[e.source],
        map = await texture(e.trail ? prop.trail : prop.image);
      const g = new T.PlaneGeometry(
        2,
        2,
        e.mask === 1 ? 12 : 1,
        e.mask === 1 ? 10 : 1,
      );
      const uv = g.attributes.uv,
        r = e.region ?? [0, 0, 1, 1];
      for (let i = 0; i < uv.count; i++)
        uv.setXY(
          i,
          r[0] + uv.getX(i) * r[2],
          1 - r[1] - (1 - uv.getY(i)) * r[3],
        );
      const uniforms = {
        image: { value: map },
        mask: { value: e.mask ?? 0 },
        tinted: { value: !!e.tint },
        skin: { value: skin },
        alpha: { value: e.alpha },
        region: { value: new T.Vector4(...r) },
        wing: { value: new T.Vector3() },
      };
      mesh = new T.Mesh(
        g,
        new T.ShaderMaterial({
          uniforms,
          transparent: true,
          side: T.DoubleSide,
          depthWrite: false,
          forceSinglePass: true,
          vertexShader: `varying vec2 sampleUV;uniform int mask;uniform vec3 wing;uniform vec4 region;
        void main(){sampleUV=uv;vec3 p=position;if(mask==1){vec2 localUV=(vec2(uv.x,1.-uv.y)-region.xy)/region.zw;
        vec2 d=(localUV-wing.xy)/vec2(.29,.36);float weight=exp(-dot(d,d))*wing.z;p.y+=.21*weight;p.x+=(wing.x-.5)*.105*weight;}
        gl_Position=projectionMatrix*modelViewMatrix*vec4(p,1.);}`,
          fragmentShader: `varying vec2 sampleUV;uniform sampler2D image;uniform vec3 skin;uniform bool tinted;uniform float alpha;
        void main(){vec4 c=texture2D(image,sampleUV);
        if(tinted){float lo=min(skin.r,min(skin.g,skin.b)),hi=max(skin.r,max(skin.g,skin.b));c.rgb=mix(vec3(1.),(skin-lo)/max(.0001,hi-lo),.5*(1.-c.b))*c.b;}
        gl_FragColor=vec4(c.rgb,c.a*alpha);
        #include <colorspace_fragment>
        }`,
        }),
      );
    }
    mesh.matrixAutoUpdate = false;
    mesh.frustumCulled = false;
    return {
      mesh,
      update(f) {
        mesh.matrix.multiplyMatrices(
          basis,
          new T.Matrix4().fromArray(f.matrix),
        );
        mesh.matrixWorldNeedsUpdate = true;
        mesh.material.opacity = f.alpha;
        if (mesh.material.uniforms) {
          mesh.material.uniforms.alpha.value = f.alpha;
          if (f.wing) mesh.material.uniforms.wing.value.fromArray(f.wing);
        }
        if (animate) animate(f.unroll, mesh.geometry.attributes.position);
      },
    };
  }
  function free(stage) {
    if (!stage) return;
    for (const x of stage.children) {
      parent.remove(x.mesh);
      x.mesh.geometry.dispose();
      x.mesh.material.dispose();
    }
  }
  function reset() {
    generation++;
    free(current);
    current = null;
  }
  async function prepare(id, look) {
    const token = ++generation,
      file = "headAndHands-" + id;
    if (!tracks.has(file))
      tracks.set(
        file,
        loadTrack(new URL("stages/" + file + ".json.gz", root)).catch((e) => {
          tracks.delete(file);
          throw e;
        }),
      );
    const doc = await tracks.get(file),
      sides = new Map(),
      effects = new Map(),
      colors = lib.palette.skin[look.skin];
    const skin = new T.Color().setRGB(
      ...ramp(colors.flat(), 0, colors.length, 3, look.shade),
      T.SRGBColorSpace,
    );
    const descriptors = lib["Luma-Bzls-hands-continuous.lumahands"];
    const sideTracks = new Map(),
      elements = new Map();
    for (const frame of doc.frames) {
      for (const h of frame.hands) {
        if (!sideTracks.has(h.side)) sideTracks.set(h.side, new Set());
        if (h.surface) sideTracks.get(h.side).add(h.surface.track);
      }
      for (const e of frame.effects ?? []) if (e.matrix) elements.set(e.id, e);
    }
    const stage = { ...doc, hands: sides, effects, children: [], last: -1 };
    try {
      for (const [side, list] of sideTracks) {
        const h = await makeHand(
          store,
          descriptors[side],
          lib.LumaContinuousHandSurfaces[doc.handID]?.[side === 0 ? "R" : "L"],
          list,
          skin,
        );
        sides.set(side, h);
        stage.children.push(h);
      }
      for (const [name, e] of elements) {
        const obj = await effectMesh(id, e, skin);
        effects.set(name, obj);
        stage.children.push(obj);
      }
    } catch (e) {
      free(stage);
      throw e;
    }
    if (token !== generation) {
      free(stage);
      return null;
    }
    free(current);
    current = stage;
    for (const x of stage.children) {
      x.mesh.visible = false;
      parent.add(x.mesh);
    }
    return stage;
  }
  function update(stage, time) {
    if (!stage || stage !== current) return;
    const index = Math.min(
        stage.frames.length - 1,
        Math.floor(time * stage.fps),
      ),
      frame = stage.frames[index];
    if (stage.last === index) return frame;
    stage.last = index;
    for (const x of stage.children) x.mesh.visible = false;
    for (const h of frame.hands) {
      const x = stage.hands.get(h.side);
      x.mesh.visible = true;
      x.update(h);
    }
    for (const e of frame.effects ?? []) {
      const x = stage.effects.get(e.id);
      if (x && e.matrix) {
        x.mesh.visible = true;
        x.update(e);
      }
    }
    return frame;
  }
  function dispose() {
    reset();
    for (const t of textures.values())
      t.then(
        (v) => v.dispose(),
        () => {},
      );
    textures.clear();
    tracks.clear();
  }
  return { prepare, update, reset, dispose };
}
