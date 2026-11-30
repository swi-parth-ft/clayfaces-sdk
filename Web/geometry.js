import { lidContact, poseFace } from "./face.js";
import * as T from "./vendor/three.js";
import { half } from "./packets.js";

// Convert Blender-space Z-up vertices to viewer-space Y-up, retaining the authored front.
function positions(values, stride, alpha = false) {
  const size = alpha ? 4 : 3,
    n = values.length / stride,
    out = new Float32Array(n * size);
  for (let i = 0; i < n; i++) {
    const j = i * stride,
      k = i * size;
    if (alpha) {
      out[k] = values[j];
      out[k + 1] = values[j + 1];
      out[k + 2] = values[j + 2];
      out[k + 3] = stride === 4 ? values[j + 3] : 1;
    } else {
      out[k] = values[j];
      out[k + 1] = values[j + 2];
      out[k + 2] = -values[j + 1];
    }
  }
  return out;
}
const vertex = `
attribute vec3 lidCoord; varying vec3 lid; attribute vec4 pigment; 
attribute vec2 eyeCoord, faceCoord;
uniform float fracture;uniform vec2 skull;varying float frontDepth;
varying vec4 color; varying vec2 eye, face;
void main(){lid=lidCoord;color=pigment;eye=eyeCoord;face=faceCoord;vec3 point=position;
 if(fracture>0.){float unit=max(.001,(skull.x-skull.y)/21.);float spread=3.*clamp(((point.y-skull.y)/unit-1.)/4.-3.1-(1.-fracture)*3.,0.,1.)*unit;
 point.xz+=point.xz*inversesqrt(max(.000001,dot(point.xz,point.xz)))*spread*vec2(.5,1.);}
 frontDepth=-point.z;gl_Position=projectionMatrix*modelViewMatrix*vec4(point,1.);}
`;
const fragment = `
varying vec4 color; varying vec2 eye,face;
uniform sampler2D eyeMap,faceMap,irisBase,irisDelta;
varying float frontDepth;
uniform vec2 raster;uniform vec4 stageRect;uniform mat3 surfaceInverse;
uniform vec3 reference;uniform float fracture,watery;uniform bool removable;
uniform sampler2D fractureMask,fractureShadow;
uniform vec4 eyes;  
uniform bool faceDetail;varying vec3 lid;uniform sampler2D lidMap;
void main(){
 vec4 c=color;
 if(all(greaterThanEqual(eye,vec2(0.)))){
   vec4 ink=texture2D(eyeMap,eye);
   bool left=eye.x<0.5;vec2 s=left?eyes.xy:eyes.zw;
   if(s.x>=0.){
     float side=left?0.:1.;vec2 uv=clamp((vec2(2.*eye.x-side,eye.y)-.2)/.6,vec2(.5/128.),vec2(1.-.5/128.));
     float lo=floor(s.y);float row=(s.x+uv.y)/14.;
     vec3 d=mix(texture2D(irisDelta,vec2((5.*side+uv.x+lo)/10.,row)).rgb,
                texture2D(irisDelta,vec2((5.*side+uv.x+min(4.,lo+1.))/10.,row)).rgb,fract(s.y))*2.-1.;
     vec3 b=texture2D(irisBase,eye).rgb;
     ink.rgb=max(vec3(0.),ink.rgb+(max(vec3(0.),b+d)-b)*ink.rgb/max(b,vec3(.001)));
   }
   c.rgb=mix(c.rgb,ink.rgb,smoothstep(.01,.95,ink.a));
 }
 if(faceDetail&&all(greaterThanEqual(face,vec2(0.)))){
   vec4 f=texture2D(faceMap,face);c.rgb*=mix(vec3(1.),exp2((f.rgb*255.-128.)/64.),f.a*(1.-clamp(lid.z,0.,1.)));
 }
 if(lid.z>0.)c.rgb*=mix(1.,2.*texture2D(lidMap,lid.xy/lid.z).r,lid.z);c.a*=1.+min(0.,lid.z);
 if(fracture>0.||watery>0.){
   vec2 stageUV=(vec2(gl_FragCoord.x,raster.y-gl_FragCoord.y)-.5*raster)/min(raster.x,raster.y)+.5;
   vec2 screen=stageRect.xy+stageUV*stageRect.zw;vec3 mapped=surfaceInverse*vec3(screen,1.);
   if(mapped.z>.000001){
     vec2 source=mapped.xy/mapped.z;
     if(fracture>0.){
       vec2 p=vec2(162.,180.)+(source-reference.xy)*(186./reference.z);
       float scale=65.*tan(31.89079094*3.14159265/360.)/160.;
       vec2 uv=vec2(.5-(p.x-160.)*scale*(frontDepth>0.?-1.:1.)/40.,4.1-(13.5+(160.-p.y)*scale)/4.+(1.-fracture)*3.);
       if(removable||texture2D(fractureMask,uv).r<.9)c.a*=1.-fracture;
       float edge=1.-abs(.5-texture2D(fractureShadow,uv).r)*2.;c.rgb*=mix(1.,.2,edge*fracture);
     }
     if(watery>0.&&all(greaterThanEqual(eye,vec2(0.)))){
       vec2 pixel=(source-screen)*min(raster.x,raster.y)/stageRect.zw;
       vec2 sampleUV=eye+pixel.x*dFdx(eye)-pixel.y*dFdy(eye);
       vec2 uv=2.*(vec2(2.*sampleUV.x-step(.5,eye.x),sampleUV.y)-.2)/.6-1.;
       c.rgb+=watery*(1.-smoothstep(.175,.225,length(uv+.15))+.9*(1.-smoothstep(.025,.075,length(uv-.175))));
     }
   }
 }
 if(c.a<.008)discard;
 gl_FragColor=vec4(c.rgb,c.a);
 #include <colorspace_fragment>
}`;
export function makeMesh(part, textures, eyeSamples, faceDetail) {
  const pos = positions(part.points, part.stride ?? 4),
    n = pos.length / 3;
  const g = new T.BufferGeometry();
  g.setAttribute("position", new T.BufferAttribute(pos, 3));
  g.setAttribute(
    "pigment",
    new T.BufferAttribute(positions(part.colors, part.stride ?? 4, true), 4),
  );
  const missing = new Float32Array(n * 2).fill(-1);
  g.setAttribute("eyeCoord", new T.BufferAttribute(part.eye ?? missing, 2));
  g.setAttribute("faceCoord", new T.BufferAttribute(part.face ?? missing, 2));
  g.setIndex(new T.BufferAttribute(part.indices, 1));
  g.setAttribute("lidCoord", new T.BufferAttribute(new Float32Array(n * 3), 3));
  const uniforms = {
    raster: { value: new T.Vector2(1, 1) },
    stageRect: { value: new T.Vector4() },
    reference: { value: new T.Vector3() },
    surfaceInverse: { value: new T.Matrix3() },
    fracture: { value: 0 },
    watery: { value: 0 },
    skull: { value: new T.Vector2() },
    removable: { value: !!part.removable },
    eyes: { value: eyeSamples },
    faceDetail: { value: faceDetail },
  };
  for (const [k, value] of Object.entries(textures)) uniforms[k] = { value };
  const m = new T.ShaderMaterial({
    vertexShader: vertex,
    fragmentShader: fragment,
    uniforms,
    side: T.DoubleSide,
    transparent: true,
    forceSinglePass: true,
  });
  const obj = new T.Mesh(g, m);
  obj.userData = {
    rest: pos.slice(),
    rig: part.rig,
    bindings: part.bindings,
    pigment: part.bindings ? g.attributes.pigment.array.slice() : null,
  };
  return obj;
}
export function setSurface(mesh, e, raster) {
  const u = mesh.material.uniforms;
  u.raster.value.copy(raster);
  u.fracture.value = e?.id === "fracture" ? e.weight : 0;
  u.watery.value = e?.id === "watery-eyes" ? e.weight : 0;
  if (e) {
    u.stageRect.value.fromArray(e.viewport);
    u.reference.value.fromArray(e.reference);
    u.surfaceInverse.value.fromArray(e.inverse);
    u.skull.value.fromArray(e.skull);
  }
}
const squintEye = {
  eyeSquintLeft: "left",
  cheekSquintLeft: "left",
  eyeSquintRight: "right",
  cheekSquintRight: "right",
};

export function poseMesh(mesh, channels, weights) {
  const { rig, rest, bindings } = mesh.userData;
  if (!rig) return;
  const named = Object.fromEntries(channels.map((name, i) => [name, weights[i]]));
  const a = mesh.geometry.attributes.position;
  a.array.set(rest);
  for (let j = 0; j < channels.length; j++) {
    const w = weights[j],
      data = rig[channels[j]];
    if (!w || !data) continue;
    const eye = squintEye[channels[j]];
    const mask = bindings?.squintMasks[eye];
    const contact = mask ? lidContact(named["Blink " + eye] ?? 0) : 0;
    for (let i = 0; i < data.ids.length; i++) {
      const index = data.ids[i], k = index * 3;
      // The native rig replaces the open-eye squint with its measured lid contact.
      const weight = contact ? w * (1 - contact * (mask[index] ?? 0)) : w;
      a.array[k] += data.delta[3 * i] * weight;
      a.array[k + 1] += data.delta[3 * i + 2] * weight;
      a.array[k + 2] -= data.delta[3 * i + 1] * weight;
    }
  }
  poseFace(mesh, named);
  a.needsUpdate = true;
}
export async function loadTextures(root, store, lib) {
  const loader = new T.TextureLoader();
  async function img(name, srgb = false) {
    const t = await loader.loadAsync(new URL(name, root).href);
    if (srgb) t.colorSpace = T.SRGBColorSpace;
    return t;
  }
  async function raw(ref, w, h, type, srgb) {
    const bytes = await store.get(ref);
    const packed = new Response(bytes).body.pipeThrough(
      new DecompressionStream("deflate-raw"),
    );
    const data = await new Response(packed).arrayBuffer();
    // WebGL2 supports filterable RGBA8. Downsample 16-bit iris corrections to 8 bits.
    const rgba =
      type === 16
        ? Uint8Array.from(new Uint16Array(data), (v) => Math.round(v / 257))
        : new Uint8Array(data);
    const t = new T.DataTexture(rgba, w, h);
    t.magFilter = t.minFilter = T.LinearFilter;
    if (srgb) t.colorSpace = T.SRGBColorSpace;
    t.needsUpdate = true;
    return t;
  }
  const [eyeMap, faceMap, fair, irisBase, irisDelta] = await Promise.all([
    img("LumaEyeDetail.png", true),
    img("LumaFaceDetail.png"),
    img("LumaFaceDetailFair.png"),
    raw(lib.LumaIrisPalette.pigment, 1024, 512, 8, true),
    raw(lib.LumaIrisPalette.deltas, 1280, 1792, 16, false),
  ]);
  const light = await store.get(lib.LumaClosedLids.light),
    lidMap = new T.DataTexture(light, 512, 128, T.RedFormat);
  lidMap.minFilter = lidMap.magFilter = T.LinearFilter;
  lidMap.needsUpdate = true;
  const response = await fetch(new URL("artwork.json", root));
  if (!response.ok) throw Error("Could not load the artwork index");
  const images = await response.json();
  const [fractureMask, fractureShadow] = await Promise.all(
    [images.fractureMask, images.fractureShadow].map((f) => img(f)),
  );
  fractureMask.flipY = fractureShadow.flipY = false;
  return {
    eyeMap,
    faceMap,
    fair,
    irisBase,
    irisDelta,
    lidMap,
    fractureMask,
    fractureShadow,
  };
}
