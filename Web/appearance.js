import { facialBindings } from "./face.js";
import { floats, uints, view, half, mix, ramp } from "./packets.js";

export function validate(input, fields, tones) {
  const { skin = 12, shade = 0, values = {} } = input;
  if (
    !Number.isInteger(skin) ||
    skin < 0 ||
    skin >= tones ||
    !Number.isFinite(shade) ||
    Math.abs(shade) > 1 ||
    !values ||
    typeof values !== "object" ||
    Array.isArray(values)
  )
    throw Error("Invalid Clayfaces recipe");
  const clean = {};
  for (const [name, value] of Object.entries(values)) {
    if (name.startsWith("Body/") || name.startsWith("Clothing/")) continue;
    const f = fields.get(name);
    if (
      !f ||
      !Number.isFinite(value) ||
      (f.kind === "Float"
        ? Math.abs(value) > 1
        : f.kind === "Bool"
          ? ![0, 1].includes(value)
          : !f.options.some((o) => o.value === value))
    )
      throw Error("Invalid option: " + name);
    if (value !== f.initial) clean[name] = value;
  }
  return { skin, shade, values: clean };
}
function patch(array, bytes) {
  const d = view(bytes);
  for (let o = 0; o < d.byteLength; o += 16) {
    const i = d.getUint32(o, true) * 4;
    for (let c = 0; c < 3; c++)
      array[i + c] += d.getFloat32(o + 4 + c * 4, true);
  }
}
function faceRig(part, extra = {}) {
  const result = {};
  for (const key of new Set([...Object.keys(part), ...Object.keys(extra)])) {
    const records = [part[key], ...(extra[key] ?? [])].filter(Boolean);
    const n = records.reduce((s, r) => s + r.length / 10, 0),
      ids = new Uint32Array(n),
      delta = new Float32Array(n * 3);
    let i = 0;
    for (const r of records) {
      const d = view(r);
      for (let o = 0; o < r.length; o += 10, i++) {
        ids[i] = d.getUint32(o, true);
        for (let c = 0; c < 3; c++)
          delta[i * 3 + c] = half[d.getUint16(o + 4 + c * 2, true)];
      }
    }
    result[key] = { ids, delta };
  }
  return result;
}
async function applySkin(store, blob, colors, skin, shade, lighting) {
  if (skin === 12 && shade === 0) return;
  const d = view(await store.get(blob)),
    n = d.getUint32(12, true),
    steps = d.getUint32(20, true);
  const row = ((shade + 1) / 2) * (steps - 1),
    start = 24 + n * 4;
  const sample = (tone, s, i, c) =>
    half[d.getUint16(start + ((tone * steps + s) * n + i) * 6 + 2 * c, true)];
  for (let i = 0; i < n; i++) {
    const idx = d.getUint32(24 + i * 4, true) * 4;
    for (let c = 0; c < 3; c++) {
      const target = mix(
          sample(skin, Math.floor(row), i, c),
          sample(skin, Math.ceil(row), i, c),
          row % 1,
        ),
        gold = sample(12, (steps - 1) >> 1, i, c),
        diff = sample(7, Math.round(((steps - 1) * 2) / 3), i, c) - gold;
      const correction =
        lighting && Math.abs(diff) > 0.008
          ? lighting[idx + c] *
            Math.min(1.6, Math.max(-1, (target - gold) / diff))
          : 0;
      colors[idx + c] = Math.max(
        0,
        (Math.max(0, colors[idx + c]) * (target + 0.0001)) / (gold + 0.0001) +
          correction,
      );
    }
  }
}
async function facePaint(store, lib, values, colors) {
  const layers = {
    "Skin details/Freckles": null,
    "Skin details/Cheeks": "Skin details/Cheek color",
    "Skin details/Beauty spots": null,
    "Eyebrows/Shape": "Eyebrows/Color",
    "Eye makeup/Eyeliner style": "Eye makeup/Eyeliner color",
    "Eye makeup/Eyeshadow style": "Eye makeup/Eyeshadow color",
    "Forehead marks/Style": "Forehead marks/Color",
    "Mouth/Color": "Mouth/Color",
  };
  for (const [field, color] of Object.entries(layers)) {
    if (values[field] !== undefined) {
      const d = view(
        await store.get(lib.LumaFacePaint[field + "-" + values[field]]),
      );
      for (let o = 0; o < d.byteLength; o += 20) {
        const idx = d.getUint32(o, true) * 4,
          gain = d.getFloat32(o + 4, true);
        for (let c = 0; c < 3; c++)
          colors[idx + c] = Math.max(
            0,
            gain * colors[idx + c] + d.getFloat32(o + 8 + c * 4, true),
          );
      }
    }
    const p = lib.LumaCosmetics[color];
    if (!p) continue;
    if (
      values[p.shade] === undefined &&
      !(p.style && values[color] !== undefined)
    )
      continue;
    const id = values[color] ?? p.initial,
      shade = values[p.shade] ?? p.defaultShade;
    const target = ramp(p.factors[id], 0, 3, 3, shade),
      base = ramp(p.factors[p.style ? p.initial : id], 0, 3, 3, p.defaultShade);
    const d = view(await store.get(p.masks[values[p.style] ?? p.defaultStyle]));
    for (let o = 0; o < d.byteLength; o += 16) {
      const idx = d.getUint32(o, true) * 4;
      for (let c = 0; c < 3; c++)
        colors[idx + c] = Math.max(
          0,
          colors[idx + c] +
            (target[c] - base[c]) * d.getFloat32(o + 4 + c * 4, true),
        );
    }
  }
}
export async function assemble(store, lib, fields, recipe) {
  const v = recipe.values,
    pick = (name) => v[name] ?? fields.get(name)?.initial;
  const original = await store.get(lib.LumaBasic),
    w = lib.LumaWearables;
  const hat = pick("Headwear/Style"),
    hair = pick("Hairstyle/Style"),
    hi = w.hats.indexOf(hat),
    si = w.hair.indexOf(hair);
  let base = original;
  if (w.smallEars[hi]) {
    const preset = lib.LumaPresets.entries.find(
      (e) => e.field === "Ears/Shape" && e.value === w.smallEarChoice,
    );
    if (preset) base = await store.get(preset.packet);
  }
  const p = floats(base.vertices).slice(),
    neutral = floats(original.vertices);
  const scalp = w.hairModes[hi] !== 3 && w.scalp.includes(hair);
  const color0 = scalp
    ? await store.get(w.parts["s:" + hair + ":" + (hi ? 1 : 0)])
    : base.colors;
  const colors = floats(color0).slice(),
    extra = {},
    removed = new Set();
  if (
    scalp &&
    (pick("Hairstyle/Base color") !== 4 || pick("Hairstyle/Base shade") !== 0)
  ) {
    const d = lib.LumaWearableDyes,
      key = "s:" + hair + ":" + (hi ? 1 : 0),
      coeff = d.parts[key] ? view(await store.get(d.parts[key])) : null;
    const palette = floats(await store.get(d.parts.hairPalette)),
      row = d.hairColors.indexOf(pick("Hairstyle/Base color"));
    const a = ramp(palette, 2, 65, 4, 0).slice(0, 3),
      b = ramp(palette, row, 65, 4, pick("Hairstyle/Base shade")).slice(0, 3),
      defaultColors = floats(base.colors);
    for (let i = 0; i < colors.length / 4; i++) {
      const off = i * 4,
        orig = lum(defaultColors.subarray(off, off + 3)),
        now = lum(colors.subarray(off, off + 3));
      for (let j = 0; j < 3; j++) {
        const delta = b[j] - a[j];
        const light = delta * [0.756, 1.054, 0.659][j],
          coverage =
            delta * [0.147, -0.147, 0.089][j] +
            (Math.max(...b) - Math.max(...a)) * [0.016, 0.1, 0.138][j];
        colors[off + j] = Math.max(
          0,
          colors[off + j] +
            (coeff
              ? light * half[coeff.getUint16(i * 4, true)] +
                coverage * half[coeff.getUint16(i * 4 + 2, true)]
              : delta *
                0.65 *
                clamp((orig - now - 0.035) / Math.max(0.2, orig - 0.04))),
        );
      }
    }
  }
  const shadowRef =
      hi && lib.LumaWearableShadows.parts["w:" + hat + ":" + w.fits[hi][si]],
    shadow = shadowRef ? await store.get(shadowRef) : null;
  function shadeHat(col, bytes) {
    if (!bytes) return;
    const v = view(bytes);
    for (let i = 0; i < col.length / 4; i++) {
      const amount = half[v.getUint16(i * 2, true)];
      for (let c = 0; c < 3; c++) {
        const j = i * 4 + c;
        col[j] *=
          1 -
          amount *
            ([0.7042, 0.7934, 0.8648][c] +
              [-0.0365, -0.1315, -0.2134][c] * Math.sqrt(Math.max(0, col[j])));
      }
    }
  }
  if (shadow) shadeHat(colors, shadow.base);
  const face = lib.LumaFaceShapes,
    keys = [];
  if (
    v["Head shape/Size"] !== undefined ||
    v["Head shape/Family"] !== undefined
  )
    keys.push(
      "head-" + pick("Head shape/Family") + "-" + pick("Head shape/Size"),
    );
  for (const f of [
    "Head shape/Age",
    "Eyes/Shape",
    "Nose/Shape",
    "Mouth/Shape",
    "Ears/Shape",
  ])
    if (v[f] !== undefined && !(f === "Ears/Shape" && w.smallEars[hi]))
      keys.push(f + "-" + v[f]);
  for (const key of keys) {
    const f = await store.get(face.entries[key]);
    patch(p, f.vertices);
    patch(colors, f.colors);
    for (const [ch, r] of Object.entries(f.rig)) (extra[ch] ??= []).push(r);
  }
  const head = {
    points: p,
    colors,
    indices: uints(base.indices),
    rig: faceRig(base.rig, extra),
    eye: floats(base.detailUVs ?? original.detailUVs),
    face: floats(base.faceDetailUVs ?? original.faceDetailUVs),
  };
  head.bindings = await facialBindings(store, lib, base);
  const parts = [head];
  const wearKeys = [];
  if (w.hairModes[hi] !== 3 && hair !== w.hair.at(-1) && !scalp)
    wearKeys.push(["h:" + hair + ":" + w.hairModes[hi], "hair"]);
  if (hi > 0) wearKeys.push(["w:" + hat + ":" + w.fits[hi][si], "hat"]);
  for (const [k, type] of wearKeys) {
    const m = await store.get(w.parts[k]);
    const topo = m.topology ? await store.get(w.parts[m.topology]) : m;
    const pigment = floats(m.colors).slice();
    await wearColor(store, lib, k, type, topo.regions, pigment, pick);
    if (type === "hat" && shadow) shadeHat(pigment, shadow.hat);
    parts.push({
      removable:
        type === "hat" && ![18, 19, 24, 25, 26, 27, 28, 29].includes(hat),
      points: floats(m.vertices),
      colors: pigment,
      indices: uints(topo.indices),
    });
  }
  const selections = { ...v };
  for (const group of ["Audio accessories", "Earrings"]) {
    if (pick(group + "/Match ears") !== 0)
      selections[group + "/Right style"] = v[group + "/Left style"];
    const covered =
      group === "Earrings"
        ? [16, 17, 22, 23, 24, 25, 26, 43]
        : [16, 17, 22, 23, 24, 25, 26];
    if (covered.includes(hat - 2))
      (delete selections[group + "/Left style"],
        delete selections[group + "/Right style"]);
  }
  for (const f of Object.keys(selections).sort()) {
    const key = f + "-" + selections[f],
      ref = lib.LumaAccessories[key] ?? lib.LumaFeatures[key];
    if (!ref) continue;
    const a = await store.get(ref),
      pos = floats(a.vertices).slice(),
      anchors = uints(a.anchors);
    for (let j = 0; j < anchors.length; j++) {
      const off = anchors[j] * 4;
      for (let c = 0; c < 3; c++)
        pos[j * 4 + c] += p[off + c] - neutral[off + c];
    }
    if (a.replace) for (const id of uints(a.replace)) removed.add(id);
    const d = view(a.paint);
    for (let o = 0; o < d.byteLength; o += 10) {
      const id = d.getUint32(o, true) * 4;
      for (let c = 0; c < 3; c++)
        colors[id + c] += half[d.getUint16(o + 4 + c * 2, true)];
    }
    const pig = floats(a.colors).slice();
    await accessoryColor(store, lib, key, f, pig, pick);
    parts.push({
      points: pos,
      colors: pig,
      indices: uints(a.indices),
      rig: faceRig(a.rig),
    });
  }
  if (removed.size) {
    const idx = head.indices,
      kept = [];
    for (let i = 0; i < idx.length; i += 3)
      if (!removed.has(idx[i])) kept.push(idx[i], idx[i + 1], idx[i + 2]);
    head.indices = Uint32Array.from(kept);
  }
  let lighting = null;
  if (keys.length && (recipe.skin !== 12 || recipe.shade !== 0)) {
    lighting = new Float32Array(colors.length);
    for (const key of keys)
      if (lib.LumaFaceLighting[key])
        patch(lighting, await store.get(lib.LumaFaceLighting[key]));
  }
  await applySkin(
    store,
    lib.LumaBasicSkin,
    colors,
    recipe.skin,
    recipe.shade,
    lighting,
  );
  await facePaint(store, lib, v, colors);
  return parts;
}
const lum = ([r, g, b]) => 0.213 * r + 0.715 * g + 0.072 * b;
const clamp = (x) => Math.min(1, Math.max(0, x));
const blend = (a, b, x) => a.map((n, i) => mix(n, b[i], clamp(x)));
function hsvShift(rgb, hue, saturation, value) {
  const hi = Math.max(...rgb),
    lo = Math.min(...rgb),
    d = hi - lo;
  let h = d
    ? (hi === rgb[0]
        ? (rgb[1] - rgb[2]) / d
        : hi === rgb[1]
          ? 2 + (rgb[2] - rgb[0]) / d
          : 4 + (rgb[0] - rgb[1]) / d) / 6
    : 0;
  h = h + hue - Math.floor(h + hue);
  const s = hi === 0 ? 0 : (d * saturation) / hi,
    v = hi * value;
  return [5, 3, 1].map(
    (n) =>
      v * (1 - s * clamp(Math.min((n + 6 * h) % 6, 4 - ((n + 6 * h) % 6)))),
  );
}
function hairTerms(g, ao, t) {
  const sunny = clamp(t[0] + 1),
    sat = (s) => mix(0.95 * s, s + lum(g.p) * 0.1, sunny);
  const shadow = hsvShift(g.p, g.s[0], sat(g.s[1]), sunny * g.s[2] + 0.109);
  const light = blend(shadow, g.p, t[1]),
    diff = blend(
      light,
      hsvShift(light, 0, sat(ao[1]), 0.66),
      0.33 * (1 - t[2]),
    );
  const strength = g.r[2] * t[3],
    sheen = hsvShift(diff, g.r[0], g.r[1], 1);
  const reflect = blend(
    sheen,
    hsvShift(sheen, 0, (1 - lum(diff)) * g.r[3], 1),
    Math.sqrt(Math.max(0, strength)),
  );
  return { diff, reflect, strength };
}
async function wearColor(store, lib, k, type, regions, color, pick) {
  const d = lib.LumaWearableDyes,
    isHair = type === "hair",
    field = isHair ? "Hairstyle" : "Headwear";
  const modes = pick(field + "/Color mode") === 3;
  const main = isHair ? "Base" : "Main",
    current = pick(field + "/" + main + " color"),
    shade = pick(field + "/" + main + " shade");
  if (!modes && shade === 0 && current === (isHair ? 4 : 2)) return;
  const coeff = d.parts[k] ? view(await store.get(d.parts[k])) : null;
  const palette = floats(
    await store.get(d.parts[isHair ? "hairPalette" : "hatPalette"]),
  );
  const finish = isHair ? floats(await store.get(d.parts.hairFinish)) : null;
  function hair(id, sh) {
    const row = d.hairColors.indexOf(id);
    return {
      p: ramp(palette, row, 65, 4, sh).slice(0, 3),
      s: ramp(finish, row + 15, 65, 4, sh),
      r: ramp(finish, row + 30, 65, 4, sh),
    };
  }
  if (isHair) {
    const base = hair(4, 0),
      choice = hair(current, shade);
    const alt = modes
      ? hair(
          pick("Hairstyle/Highlight color"),
          pick("Hairstyle/Highlight shade"),
        )
      : null;
    const masks =
      alt && d.parts["m" + k.slice(1)]
        ? await store.get(d.parts["m" + k.slice(1)])
        : null;
    const technique = pick("Hairstyle/Highlight style") - 2;
    for (let i = 0; i < color.length / 4; i++) {
      const t = coeff
        ? [0, 1, 2, 3].map((c) => half[coeff.getUint16(i * 8 + c * 2, true)])
        : [0, 0, 0, 3];
      if (t[0] < -1.01) continue;
      const a = hairTerms(base, base.s, t),
        b = hairTerms(choice, choice.s, t),
        c = alt && masks ? hairTerms(alt, choice.s, t) : b;
      const weight = masks ? masks[i * 3 + technique] / 255 : 0;
      for (let j = 0; j < 3; j++)
        color[4 * i + j] = Math.max(
          0,
          color[4 * i + j] +
            0.871 *
              (mix(b.diff[j], c.diff[j], weight) +
                mix(b.reflect[j], c.reflect[j], weight) *
                  mix(b.strength, c.strength, weight) -
                a.diff[j] -
                a.reflect[j] * a.strength),
        );
    }
  } else {
    const swatch = (row, sh) =>
      [0, 13, 26].map((n) => ramp(palette, n + row, 65, 4, sh));
    const base = swatch(0, 0),
      slots = ["Main", "Second", "Third"].map((s) => {
        const a = modes ? s : "Main";
        return swatch(
          d.hatColors.indexOf(pick("Headwear/" + a + " color")),
          pick("Headwear/" + a + " shade"),
        );
      });
    for (let i = 0; i < color.length / 4; i++) {
      const t = coeff
          ? [0, 1, 2, 3].map((c) => half[coeff.getUint16(i * 8 + c * 2, true)])
          : [0, 0, 0, 3],
        slot = slots[regions[i] - 2];
      for (let j = 0; j < 3; j++) {
        let delta = 0;
        if (t[3] === 2)
          delta =
            (mix(
              mix(slots[0][0][j], slots[2][0][j], t[2]),
              slots[1][0][j],
              t[1],
            ) -
              base[0][j]) *
            t[0];
        else if (slot) {
          const diff = slot[0][j] - base[0][j],
            diffuse = slot[1][j] - base[1][j];
          delta =
            t[3] === 3
              ? diffuse *
                (0.08 + 0.64 * clamp(lum(color.subarray(4 * i, 4 * i + 3))))
              : (t[2] === 1 ? (diff + diffuse) * 0.5 : diff) * t[0] +
                (slot[2][j] - base[2][j]) * t[1];
        }
        color[4 * i + j] = Math.max(0, color[4 * i + j] + delta);
      }
    }
  }
}
function accessoryFields(key, pick) {
  const [group, style] = key.split("/");
  if (group === "Eyewear")
    return style === "Style"
      ? ["Eyewear/Frame color", "Eyewear/Frame shade", 3]
      : ["Eyewear/Patch color", "Eyewear/Patch shade", 2];
  if (group === "Facial hair")
    return ["Facial hair/Base color", "Facial hair/Base shade", 4];
  if (group === "Headwear")
    return ["Headwear/Facewear color", "Headwear/Facewear shade", 2];
  if (group === "Earrings" || group === "Audio accessories") {
    const side = pick(group + "/Match ears") ? "Left" : style.split(" ")[0];
    return [
      group + "/" + side + (group === "Earrings" ? " finish" : " color"),
      group + "/" + side + " shade",
      2,
    ];
  }
  return [group + "/Finish", group + "/Shade", 2];
}
async function accessoryColor(store, lib, key, field, colors, pick) {
  const bank = lib.LumaAccessoryPigments;
  if (!bank.regions[key]) return;
  const [color, shade, initial] = accessoryFields(field, pick);
  if (!bank.swatches[color]) return;
  async function swatch(name, id, sh) {
    const data = floats(await store.get(bank.swatches[name][id - 2]));
    return ramp(data, 0, data.length / 4, 4, sh);
  }
  const base = await swatch(color, initial, 0),
    sel = await swatch(color, pick(color) ?? initial, pick(shade) ?? 0);
  const lens =
    field === "Eyewear/Style" && pick("Eyewear/Color mode") === 3
      ? await swatch(
          "Eyewear/Lens color",
          pick("Eyewear/Lens color"),
          pick("Eyewear/Lens shade"),
        )
      : null;
  const alt =
    field === "Facial hair/Style" && pick("Facial hair/Color mode") === 3
      ? await swatch(
          "Facial hair/Highlight color",
          pick("Facial hair/Highlight color"),
          pick("Facial hair/Highlight shade"),
        )
      : null;
  const regions = await store.get(bank.regions[key]);
  for (let i = 0; i < colors.length / 4; i++) {
    const code = regions[i * 3];
    if (!code) continue;
    const idx = i * 4;
    if (code === 2) {
      if (lens) {
        const a = clamp(lens[3]),
          opacity = Math.max(colors[idx + 3], a);
        for (let c = 0; c < 3; c++)
          colors[idx + c] = mix(
            colors[idx + c],
            lens[c],
            a / Math.max(0.001, opacity),
          );
        colors[idx + 3] = opacity;
      }
      continue;
    }
    const light = Math.min(
      1.25,
      lum(colors.subarray(idx, idx + 3)) / Math.max(0.018, lum(base)),
    );
    const weight = alt
      ? regions[i * 3 + (pick("Facial hair/Highlight style") === 3 ? 2 : 1)] /
        255
      : 0;
    for (let c = 0; c < 3; c++)
      colors[idx + c] = Math.max(
        0,
        colors[idx + c] +
          light * (mix(sel[c], alt?.[c] ?? sel[c], weight) - base[c]),
      );
  }
}
