import * as T from "./vendor/three.js";
import { json, PacketStore, mix } from "./packets.js";
import { assemble, validate } from "./appearance.js";
import { makeMesh, poseMesh, setSurface, loadTextures } from "./geometry.js";
import { stageActors, loadTrack } from "./stage.js";

export async function createClayfaces(host, options = {}) {
  const root = new URL(options.assets ?? "../WebAssets/", import.meta.url),
    store = new PacketStore(root);
  const [manifest, fields, palette, actions] = await Promise.all(
    [
      "manifest.json",
      "LumaControls.json",
      "LumaPalette.json",
      "Actions.json",
    ].map((file) => json(new URL(file, root))),
  );
  const lib = manifest.libraries;
  lib.palette = palette;
  const idle = await loadTrack(
    new URL("stages/headAndHands-idle.json.gz", root),
  );
  const reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
  const channelList = Object.keys((await store.get(lib.LumaBasic)).rig).sort();
  const fieldMap = new Map(fields.map((f) => [f.id, f]));
  const textures = await loadTextures(root, store, lib);
  const renderer = new T.WebGLRenderer({
    antialias: true,
    alpha: true,
    powerPreference: "low-power",
  });
  renderer.setClearColor(0, 0);
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
  const canvas = renderer.domElement;
  canvas.style.cssText =
    "display:block;width:100%;height:100%;touch-action:none";
  canvas.setAttribute("aria-label", "Clayfaces interactive 3D character");
  canvas.tabIndex = 0;
  host.append(canvas);
  const scene = new T.Scene(),
    orbit = new T.Group(),
    head = new T.Group(),
    attachments = new T.Group();
  const light = new T.DirectionalLight(0xffffff, 1.2);
  light.position.set(-1.2, 2.1, 3);
  scene.add(light, new T.AmbientLight(0xffffff, 1), orbit);
  orbit.add(head, attachments);
  const camera = new T.Camera(),
    toNative = new T.Matrix4().makeRotationX(Math.PI / 2);
  const raster = new T.Vector2();
  const aspectFit = new T.Matrix4(),
    projection = new T.Matrix4();
  let currentProjection = idle.frames[0].projection;
  function frameCamera(matrix) {
    currentProjection = matrix;
    camera.projectionMatrix
      .multiplyMatrices(aspectFit, projection.fromArray(matrix))
      .multiply(toNative);
    camera.projectionMatrixInverse.copy(camera.projectionMatrix).invert();
  }
  function size() {
    const w = Math.max(1, host.clientWidth),
      h = Math.max(1, host.clientHeight),
      aspect = w / h;
    aspectFit.makeScale(Math.min(1, 1 / aspect), Math.min(1, aspect), 1);
    frameCamera(currentProjection);
    renderer.setSize(w, h, false);
    renderer.getDrawingBufferSize(raster);
  }
  const observer = new ResizeObserver(size);
  observer.observe(host);
  let dead = false,
    revision = 0,
    actionRevision = 0,
    look,
    active = null,
    manual = null,
    lastFrame = null,
    raf = 0;
  const actors = stageActors(attachments, store, lib, root);
  function clear(group) {
    for (const child of [...group.children]) {
      group.remove(child);
      child.geometry.dispose();
      child.material.dispose();
    }
  }
  async function setAppearance(value) {
    if (dead) throw Error("This Clayfaces view was disposed");
    const recipe = validate(value, fieldMap, palette.skin.length),
      rev = ++revision;
    const parts = await assemble(store, lib, fieldMap, recipe);
    if (dead || rev !== revision) return;
    clear(head);
    const { fair, ...mat } = textures;
    if (recipe.skin >= 6 && recipe.skin <= 8) mat.faceMap = fair;
    const pick = (k) => recipe.values[k] ?? fieldMap.get(k).initial;
    const eye = (key) => {
      const c = pick("Eyes/" + key + " iris"),
        shade = pick("Eyes/" + key + " shade");
      return [c === 3 && !shade ? -1 : c - 2, (shade + 1) * 2];
    };
    const right = eye("Primary"),
      left = pick("Eyes/Color mode") === 3 ? eye("Secondary") : right;
    for (const part of parts) {
      const mesh = makeMesh(
        part,
        mat,
        new T.Vector4(...left, ...right),
        recipe.skin === 12 || (recipe.skin >= 6 && recipe.skin <= 8),
      );
      head.add(mesh);
    }
    look = recipe;
    active = null;
    lastFrame = null;
    ++actionRevision;
    actors.reset();
    head.quaternion.identity();
    head.position.set(0, 0, 0);
    size();
    return structuredClone(look);
  }
  const basisQ = new T.Quaternion().setFromAxisAngle(
      new T.Vector3(1, 0, 0),
      -Math.PI / 2,
    ),
    inverseBasis = basisQ.clone().invert(),
    neck = new T.Vector3(0, -0.2, 0);
  async function play(id) {
    if (dead) throw Error("This Clayfaces view was disposed");
    if (!actions.some((action) => action.id === id))
      throw RangeError("Unknown Clayfaces performance " + id);
    active = null;
    actors.reset();
    manual = null;
    lastFrame = null;
    const rev = ++actionRevision;
    const stage = await actors.prepare(id, look);
    if (dead || rev !== actionRevision) return;
    if (stage) active = { id, stage, start: performance.now() };
  }
  let yaw = 0,
    pitch = 0,
    last = null;
  function pointerDown(e) {
    last = [e.clientX, e.clientY];
    canvas.setPointerCapture(e.pointerId);
  }
  function pointerMove(e) {
    if (!last) return;
    yaw += (e.clientX - last[0]) * 0.01;
    pitch = Math.min(
      0.8,
      Math.max(-0.8, pitch + (e.clientY - last[1]) * 0.008),
    );
    last = [e.clientX, e.clientY];
  }
  const release = () => (last = null);
  const resetCamera = () => {
    yaw = pitch = 0;
  };
  canvas.onpointerdown = pointerDown;
  canvas.onpointermove = pointerMove;
  canvas.onpointerup = canvas.onpointercancel = release;
  canvas.ondblclick = resetCamera;
  canvas.onkeydown = (e) => {
    if (e.key === "ArrowLeft" || e.key === "ArrowRight") {
      e.preventDefault();
      yaw += e.key === "ArrowLeft" ? -0.14 : 0.14;
    }
  };
  const neutralFrame = { rotation: [0, 0, 0, 1], weights: {} };
  function setExpression(weights) {
    if (dead) throw Error("This Clayfaces view was disposed");
    if (
      weights !== null &&
      (!weights ||
        typeof weights !== "object" ||
        Array.isArray(weights) ||
        Object.entries(weights).some(
          ([k, v]) =>
            !channelList.includes(k) || !Number.isFinite(v) || v < 0 || v > 1,
        ))
    )
      throw RangeError(
        "Use a catalog facial channel and a weight between zero and one",
      );
    ++actionRevision;
    active = null;
    actors.reset();
    manual =
      weights === null ? null : { ...neutralFrame, weights: { ...weights } };
    lastFrame = null;
  }
  function draw(now) {
    if (dead) return;
    orbit.rotation.set(pitch, yaw, 0, "YXZ");
    let frame;
    if (active) {
      const t = Math.max(0, (now - active.start) / 1000);
      if (t >= active.stage.duration) {
        active = null;
        actors.reset();
      } else frame = actors.update(active.stage, t);
    }
    if (!frame) {
      frame =
        manual ??
        (reduced.matches || options.idle === false
          ? neutralFrame
          : idle.frames[Math.floor(((now / 1000) % idle.duration) * idle.fps)]);
    }
    if (frame !== lastFrame) {
      frameCamera(frame.projection ?? idle.frames[0].projection);
      head.quaternion
        .fromArray(frame.rotation)
        .premultiply(basisQ)
        .multiply(inverseBasis);
      head.position
        .copy(neck)
        .applyQuaternion(head.quaternion)
        .negate()
        .add(neck);
      head.position.y += 0.0055 * (frame.breath ?? 0);
      head.position.z += 0.0025 * (frame.breath ?? 0);
      const names = Object.keys(frame.weights),
        weights = Object.values(frame.weights);
      for (const mesh of head.children) {
        setSurface(mesh, frame.surface, raster);
        poseMesh(mesh, names, weights);
      }
      lastFrame = frame;
    }
    renderer.render(scene, camera);
    raf = requestAnimationFrame(draw);
  }
  function dispose() {
    dead = true;
    ++actionRevision;
    cancelAnimationFrame(raf);
    observer.disconnect();
    clear(head);
    actors.dispose();
    for (const t of Object.values(textures)) t.dispose();
    renderer.dispose();
    canvas.remove();
  }
  try {
    await setAppearance(options.appearance ?? {}, options);
    raf = requestAnimationFrame(draw);
  } catch (e) {
    dispose();
    throw e;
  }
  return {
    fields,
    palette,
    actions,
    channels: channelList,
    play,
    setExpression,
    setAppearance,
    dispose,
    resetCamera,
    getAppearance: () => structuredClone(look),
  };
}
