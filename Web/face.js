import { half, view, uints, mix } from "./packets.js";
function smooth(a, b, x) {
  const t = Math.max(0, Math.min(1, (x - a) / (b - a)));
  return t * t * (3 - 2 * t);
}

export function lidContact(blink) {
  return smooth(0.7, 0.99, blink);
}

// The captures identify eyelids and mouth surfaces by their original pigment source IDs.
export async function facialBindings(store, lib, base) {
  if (!base.pigmentSources) return;
  const ids = uints(base.pigmentSources),
    byId = new Map(),
    lids = [],
    lining = [];
  const squintMasks = {
    left: new Float32Array(ids.length),
    right: new Float32Array(ids.length),
  };
  const add = (map, key, value) => {
    if (!map.has(key)) map.set(key, []);
    map.get(key).push(value);
  };
  for (let i = 0; i < ids.length; i++) if (ids[i]) add(byId, ids[i], i);
  const [lidData, mouthData, markers] = await Promise.all(
    [
      lib.LumaClosedLids.records,
      lib.LumaOralLining,
      lib.LumaClosedLids.lashMarkers.base,
    ].map((r) => store.get(r)),
  );
  const records = view(lidData),
    oral = view(mouthData),
    liners = [],
    marks = view(markers);
  for (let i = 0; i < records.byteLength; i += 28) {
    const list = byId.get(records.getUint32(i, true)),
      a = byId.get(records.getUint32(i + 4, true))?.at(-1),
      b = byId.get(records.getUint32(i + 8, true))?.at(-1);
    if (!list || a === undefined || b === undefined) continue;
    const values = Array.from(
      { length: 8 },
      (_, k) => half[records.getUint16(i + 12 + k * 2, true)],
    );
    const mask = squintMasks[values[2] > 0 ? "left" : "right"];
    const support = smooth(0.08, 0.6, Math.abs(values[2]));
    for (const idx of list) {
      mask[idx] = support;
      lids.push({ idx, a, b, values, support });
    }
  }
  for (let i = 0; i < marks.byteLength; i += 5) {
    const idx = marks.getUint32(i, true);
    if (idx < ids.length && !ids[idx])
      liners.push([idx, marks.getInt8(i + 4) > 0]);
  }
  const tongue = base.rig["Tongue out"];
  const first = tongue?.length ? view(tongue).getUint32(0, true) : undefined;
  for (let i = 0; i < oral.byteLength; i += 10) {
    const id = oral.getUint32(i, true),
      isTongue = id >= 2147483648,
      indices =
        isTongue && first !== undefined
          ? [first + id - 2147483648]
          : byId.get(id);
    if (indices)
      for (const idx of indices)
        lining.push([
          idx,
          isTongue,
          ...[0, 1, 2].map((c) => half[oral.getUint16(i + 4 + c * 2, true)]),
        ]);
  }
  return { lids, lining, liners, squintMasks };
}
export function poseFace(mesh, weights) {
  const bindings = mesh.userData.bindings;
  if (!bindings) return;
  const { pigment, lidCoord, position } = mesh.geometry.attributes,
    orig = mesh.userData.pigment;
  for (const { idx, a, b, values: v, support } of bindings.lids) {
    const close = weights[v[2] > 0 ? "Blink left" : "Blink right"] ?? 0;
    const factor = Math.abs(v[2]) * smooth(0.22, 0.96, close);
    lidCoord.setXYZ(idx, v[0] * factor, v[1] * factor, factor);
    for (let c = 0; c < 3; c++)
      pigment.array[idx * 4 + c] = mix(
        orig[idx * 4 + c],
        mix(orig[a * 4 + c], orig[b * 4 + c], v[3]),
        factor,
      );
    const e = weights[v[2] > 0 ? "eyeSquintLeft" : "eyeSquintRight"] ?? 0,
      cheek = weights[v[2] > 0 ? "cheekSquintLeft" : "cheekSquintRight"] ?? 0;
    position.array[idx * 3 + 1] +=
      support *
      lidContact(close) *
      (v[4] * e +
        v[5] * cheek +
        v[6] * e * cheek +
        v[7] * 16 * e * (1 - e) * cheek * (1 - cheek));
  }
  for (const [idx, left] of bindings.liners)
    lidCoord.setXYZ(
      idx,
      0,
      0,
      -smooth(0.72, 0.96, weights[left ? "Blink left" : "Blink right"] ?? 0),
    );
  const jaw = weights["Jaw open"] ?? 0,
    tongue =
      (weights["Tongue out"] ?? 0) *
      Math.max(0, Math.min(1, (jaw - 0.35) / 0.34));
  for (const [idx, isTongue, r, g, b] of mesh.userData.bindings.lining) {
    if (idx * 4 >= orig.length) continue;
    const f = isTongue ? tongue : jaw;
    pigment.setXYZ(
      idx,
      orig[idx * 4] * mix(1, r, f),
      orig[idx * 4 + 1] * mix(1, g, f),
      orig[idx * 4 + 2] * mix(1, b, f),
    );
  }
  pigment.needsUpdate = lidCoord.needsUpdate = true;
}
