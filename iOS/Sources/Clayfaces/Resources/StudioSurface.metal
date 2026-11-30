#include <metal_stdlib>
using namespace metal;
#include "StudioNotchClip.h"

struct StudioDrawUniforms {
    float4x4 matrix;
    float4 headRotation;
    float4x4 forearm;
    float4x4 otherForearm;
    float4 armSkinColor;
    uint usesDetail;
    uint usesFaceDetail;
    uint cullsLensBacks;
    uint fabricStart;
    uint fabricCount;
    uint movingHeadCount;
    float breath;
    uint oralVertexCount;
    float mouthOpening;
    uint movingArms;
    float2 armLift;
    float tongueExtension;
    float upperFangRegistration;
    float4x4 headClipDelta;
    uint headCount, freeHeadCount;
};

struct StudioActionVertex {
    float4 bind;
    float4 normal;
    uint skin;
    uint armMask;
};

struct StudioSurfaceVertex {
    float4 position [[position]];
    float4 color [[centroid_perspective]];
    float2 detailUV [[centroid_perspective]];
    float2 faceDetailUV [[centroid_perspective]];
    uint lens [[flat]];
    float4 fabric [[centroid_perspective]];
    float armClothGain [[centroid_perspective]];
    float fractureSide;
    uint fractureHead [[flat]];
    float3 lid;
    float3 projectedDetailUV [[center_no_perspective]];
    uint freeHead [[flat]];
};

struct StudioLidBinding {
    uint2 support;
    half4 sample;
    half4 coupling;
};

vertex StudioSurfaceVertex studioSurfaceVertex(
    uint id [[vertex_id]],
    device const float4 *vertices [[buffer(0)]],
    constant StudioDrawUniforms &uniforms [[buffer(1)]],
    device const float4 *colors [[buffer(2)]],
    device const uint *offsets [[buffer(3)]],
    device const ushort4 *influences [[buffer(4)]],
    constant float *weights [[buffer(5)]],
    device const float2 *detailUVs [[buffer(6)]],
    device const float2 *faceDetailUVs [[buffer(7)]],
    device const uchar *lensMask [[buffer(8)]],
    device const float4 *fabric [[buffer(9)]],
    device const half4 *oralGains [[buffer(10)]],
    device const StudioActionVertex *actionVertices [[buffer(11)]],
    device const StudioLidBinding *eyelids [[buffer(12)]],
    constant float4 &blink [[buffer(13)]],
    constant float4 &fracture [[buffer(14)]],
    constant uint2 &fractureHeadwear [[buffer(15)]],
    constant ushort4 &squintChannels [[buffer(16)]],
    device const uint *upperFangs [[buffer(18)]]
) {
    float4 world = vertices[id];
    float4 color = colors[id];
    float armClothGain = 1;
    float coupling = 0;
    ushort2 squint = 0;
    float3 lid = 0;
    if (id < uint(blink.z) && max(blink.x, blink.y) > 0) {
        StudioLidBinding binding = eyelids[id];
        float4 s = float4(binding.sample);
        float close = s.z > 0 ? blink.x : blink.y;
        if (abs(s.z) > 1) {
            // The closed-lid atlas carries the contact line at full closure.
            // Fade the separate liner strip while leaving lash fibers and wings.
            lid.z = -smoothstep(0.72f, 0.96f, close);
        } else {
            squint = s.z > 0 ? squintChannels.xy : squintChannels.zw;
            coupling = smoothstep(0.08f, 0.60f, abs(s.z)) * smoothstep(0.70f, 0.99f, close);
            float e = squint.x ? weights[squint.x] : 0;
            float c = squint.y ? weights[squint.y] : 0;
            world.z += coupling * dot(float4(binding.coupling), float4(e, c, e*c, 16*e*(1-e)*c*(1-c)));
            float shade = abs(s.z) * smoothstep(0.22f, 0.96f, close);
            lid = float3(s.xy * shade, shade);
            float3 skin = mix(colors[binding.support.x].rgb, colors[binding.support.y].rgb, s.w);
            color.rgb = mix(color.rgb, skin, shade);
        }
    }
    if (weights[0] > 0) {
        for (uint i = offsets[id]; i < offsets[id + 1]; ++i) {
            ushort4 influence = influences[i];
            half3 delta = half3(as_type<half>(influence.x), as_type<half>(influence.y), as_type<half>(influence.z));
            ushort channel = influence.w + 1;
            float weight = weights[channel];
            // At closure the squints share the lid with the blink. The measured
            // contact curve replaces their independent open-eye displacements.
            if (channel == squint.x || channel == squint.y) weight *= 1-coupling;
            world.xyz += float3(delta) * weight;
        }
    }
    if (uniforms.upperFangRegistration > 0 && id - upperFangs[0] < upperFangs[1]) {
        // This blend depends on both smile and jaw weights, so independent
        // sparse morphs cannot capture the authored upper-arch registration.
        device const half *tips = reinterpret_cast<device const half *>(upperFangs + 2);
        world.z -= (0.00215f + float(tips[id - upperFangs[0]])) * uniforms.upperFangRegistration;
        color.rgb *= 1 + 0.9f * uniforms.upperFangRegistration;
    }
    bool fractureHead = fracture.z > 0 && id < uint(fracture.w);
    bool removableHeadwear = fractureHead && id - fractureHeadwear.x < fractureHeadwear.y;
    if (fractureHead) {
        // Remap Luma's skull landmarks to the reference scene's head scale.
        float headUnit = max(0.001f, (fracture.x - fracture.y) / 21.0f);
        float sourceY = (world.z - fracture.y) / headUnit - 1;
        float offset = 3.1f + (1 - fracture.z) * 3.0f;
        float spread = 3 * saturate(sourceY / 4 - offset) * headUnit;
        world.xy += world.xy * rsqrt(max(1e-6f, dot(world.xy, world.xy))) * spread * float2(0.5f, 1);
    }
    float depthWeight = id < uniforms.headCount ? 1 : 0;
    if (uniforms.movingHeadCount > 0) {
        // The face, hair and accessories turn as one around the base of the neck.
        // Blend through the collar and taper the chest lift to zero at the cuffs.
        const float3 neck = float3(0, 0, -0.20);
        float turn = 1, lift = 1;
        if (id >= uniforms.movingHeadCount) {
            turn = (1 - smoothstep(0.065f, 0.155f, length(world.xy - neck.xy))) *
                   smoothstep(-0.34f, -0.22f, world.z);
            depthWeight = turn;
            lift = (1 - smoothstep(0.14f, 0.23f, abs(world.x))) *
                   smoothstep(-0.53f, -0.25f, world.z);
        }
        float4 q = uniforms.headRotation;
        float3 tangent = 2 * cross(q.xyz, world.xyz - neck);
        world.xyz += turn * (q.w * tangent + cross(q.xyz, tangent));
        world.yz += lift * uniforms.breath * float2(-0.0025f, 0.0055f);
    }
    if (uniforms.movingArms && id >= uniforms.movingHeadCount) {
        StudioActionVertex arm = actionVertices[id - uniforms.movingHeadCount];
        if ((uniforms.movingArms & arm.armMask) != 0) {
            bool other = arm.armMask == 2;
            float4x4 forearm = other ? uniforms.otherForearm : uniforms.forearm;
            float armLift = other ? uniforms.armLift.y : uniforms.armLift.x;
            float armInfluence = arm.bind.w;
            float4 bind = float4(mix(world.xyz, arm.bind.xyz, armLift), 1);
            float3 bent = (forearm * bind).xyz;
            world.xyz += armInfluence * (bent - world.xyz);
            // Remove the directional light authored in the original arm pose,
            // then light the same fitted pigments using the rotated normals.
            float3 normal = (forearm * float4(arm.normal.xyz, 0)).xyz;
            float originalLight = saturate(arm.normal.w);
            float key = saturate(dot(normal, float3(-0.23f, -0.84f, 0.49f)));
            float fill = saturate(-normal.y);
            float relight = armLift * smoothstep(0.22f, 0.95f, armInfluence);
            if (arm.skin && uniforms.armSkinColor.w > 0) {
                float skinLight = smoothstep(0.0f, 0.85f, 0.75f * key + 0.25f * fill);
                float newLight = mix(0.57f, 1.11f, skinLight);
                color.rgb = mix(color.rgb, uniforms.armSkinColor.rgb * newLight, relight);
            } else {
                float oldLight = 0.082f + 0.777f * originalLight;
                float newLight = 0.31f + 0.48f * key + 0.18f * fill;
                armClothGain = mix(1.0f, newLight / oldLight, relight);
                color.rgb = mix(color.rgb, min(color.rgb / oldLight, float3(1.08f)) * newLight, relight);
            }
        }
    }
    float4 p = uniforms.matrix * world + (uniforms.headClipDelta * world) * depthWeight;
    // Convert the authored OpenGL clip depth to Metal's 0...w range.
    p.z = (p.z + p.w) * 0.5;
    float2 uv = uniforms.usesDetail ? detailUVs[id] : float2(-1);
    float2 faceUV = uniforms.usesFaceDetail ? faceDetailUVs[id] : float2(-1);
    uint lens = uniforms.cullsLensBacks ? lensMask[id] : 0;
    uint index = id - uniforms.fabricStart;
    float4 cloth = index < uniforms.fabricCount ? fabric[index] : float4(0, 0, -1, 0);
    if (uniforms.mouthOpening > 0 && id < uniforms.oralVertexCount) {
        half4 gain = oralGains[id];
        float amount = gain.w == 0 ? uniforms.tongueExtension : uniforms.mouthOpening;
        color.rgb *= mix(float3(1), float3(gain.xyz), amount);
    }
    return {p, color, uv, faceUV, lens, cloth, armClothGain, world.y, uint(fractureHead) + uint(removableHeadwear),
            lid, float3(uv, 1) / p.w, uint(id < uniforms.freeHeadCount)};
}

float3 studioIrisColor(float3 lit, float2 uv, float4 eyes,
                       texture2d<float> pigment, texture2d<float> deltas) {
    bool left = uv.x < 0.5f;
    float2 selection = left ? eyes.xy : eyes.zw;
    if (selection.x < 0) return lit;

    constexpr sampler lookup(coord::normalized, address::clamp_to_edge, filter::linear);
    float side = left ? 0 : 1;
    float2 authored = float2(2 * uv.x - side, uv.y);
    // Match Blender's Pigment UV inset and its five shade anchors.
    float2 local = clamp((authored - 0.2f) / 0.6f, 0.5f / 128, 1 - 0.5f / 128);
    float anchor = floor(selection.y);
    float nextAnchor = min(4.0f, anchor + 1);
    float row = (selection.x + local.y) / 14;
    float x = (5 * side + local.x + anchor) / 10;
    float nextX = (5 * side + local.x + nextAnchor) / 10;
    float3 low = deltas.sample(lookup, float2(x, row), level(0)).rgb;
    float3 high = deltas.sample(lookup, float2(nextX, row), level(0)).rgb;
    float3 delta = 2 * mix(low, high, fract(selection.y)) - 1;
    float3 base = pigment.sample(lookup, uv, level(0)).rgb;
    float3 updated = max(float3(0), base + delta);
    // The neutral resolved detail retains this eye shape's studio light response.
    float3 inheritedLight = lit / max(base, float3(0.001f));
    return max(float3(0), lit + (updated - base) * inheritedLight);
}

kernel void studioRecolorIris(
    texture2d<float, access::read> detail [[texture(0)]],
    texture2d<float> pigment [[texture(1)]],
    texture2d<float> deltas [[texture(2)]],
    texture2d<half, access::write> target [[texture(3)]],
    constant float4 &eyes [[buffer(0)]],
    uint2 position [[thread_position_in_grid]]
) {
    uint2 dimensions = uint2(detail.get_width(), detail.get_height());
    if (any(position >= dimensions)) return;
    float4 color = detail.read(position);
    if (color.a > 0.01f) {
        float2 uv = (float2(position) + 0.5f) / float2(dimensions);
        color.rgb = studioIrisColor(color.rgb, uv, eyes, pigment, deltas);
    }
    target.write(half4(color), position);
}

float4 studioMaterial(StudioSurfaceVertex in, texture2d<float> detail, texture2d<float> faceDetail,
                      texture2d<float> recoloredEyes, texture2d<float> fabric, uint activeSides,
                      constant float4 *dyes) {
    float4 color = in.color;
    constexpr sampler detailSampler(coord::normalized, address::clamp_to_edge, filter::linear,
                                    mip_filter::linear, max_anisotropy(8));
    if (all(in.detailUV >= 0)) {
        uint side = in.detailUV.x < 0.5f ? 1 : 2;
        float4 sampled = activeSides & side ? recoloredEyes.sample(detailSampler, in.detailUV)
                                           : detail.sample(detailSampler, in.detailUV);
        color.rgb = mix(color.rgb, sampled.rgb, smoothstep(0.01f, 0.95f, sampled.a));
    }
    if (all(in.faceDetailUV >= 0)) {
        float4 sampled = faceDetail.sample(detailSampler, in.faceDetailUV);
        float3 ratio = exp2((sampled.rgb * 255 - 128) / 64);
        color.rgb *= mix(float3(1), ratio, sampled.a * (1-saturate(in.lid.z)));
    }
    if (in.fabric.z >= 0) {
        constexpr sampler textile(coord::normalized, address::repeat, filter::linear,
                                   mip_filter::linear, max_anisotropy(8));
        float3 pattern = fabric.sample(textile, in.fabric.xy).rgb;
        float3 pigment = mix(mix(dyes[0].rgb, dyes[2].rgb, pattern.g), dyes[1].rgb, pattern.r);
        float diffuse = min(1.0f, in.fabric.z * in.armClothGain);
        float sheen = min(0.06f, in.fabric.w * sqrt(in.armClothGain));
        color.rgb = pigment * (1 - 0.8f * pattern.b) * diffuse + sheen;
    }
    return color;
}

struct StudioSurfaceFragment {
    float4 color [[color(0)]];
    uint coverage [[sample_mask]];
};

uint studioSurfaceCoverage(float visibility, float2 position, uint sampleCount) {
    uint2 cell = uint2(position) & 1;
    uint pattern = cell.x * 2 + (cell.x ^ cell.y);
    uint covered = min(sampleCount, uint(visibility * sampleCount + (float(pattern) + 0.5f) / 4));
    uint mask = covered < 32u ? (1u << covered) - 1 : 0xffffffff;
    uint shift = pattern % sampleCount;
    return shift == 0 ? mask : (mask << shift) | (mask >> (sampleCount - shift));
}

fragment StudioSurfaceFragment studioSurfaceColor(
    StudioSurfaceVertex in [[stage_in]],
    bool front [[front_facing]],
    texture2d<float> detail [[texture(0)]],
    texture2d<float> faceDetail [[texture(1)]],
    texture2d<float> recoloredEyes [[texture(2)]],
    texture2d<float> fabric [[texture(3)]],
    texture2d<float> fractureMask [[texture(4)]],
    texture2d<float> fractureShadow [[texture(5)]],
    texture2d<float> lidLight [[texture(6)]],
    constant uint &activeSides [[buffer(0)]],
    constant float4 *dyes [[buffer(1)]],
    constant float4 &window [[buffer(2)]],
    constant float &wateryEyes [[buffer(3)]],
    constant float4 &fracture [[buffer(4)]],
    constant uint &sampleCount [[buffer(5)]],
    constant float3x3 &wateryProjection [[buffer(6)]],
    constant float3x3 &fractureProjection [[buffer(7)]],
    constant float &openingTop [[buffer(8)]],
    constant float4 &headWindow [[buffer(9)]], constant float &headTop [[buffer(10)]],
    constant float *cornerProfile [[buffer(11)]], constant float2 &actorBias [[buffer(12)]],
    constant float2 &rasterOrigin [[buffer(13)]]) {
    in.position.xy += rasterOrigin;
    float2 screen = in.position.xy * window.x - actorBias;
    float2 wateryUV = float2(-2);
    if (wateryEyes > 0) {
        float3 mapped = wateryProjection * float3(screen, 1);
        // UV / w and 1 / w interpolate linearly in raster space. Extend the
        // iris triangle to the inverse-projected sample, then divide for UV.
        float3 dx = dfdx(in.projectedDetailUV), dy = dfdy(in.projectedDetailUV);
        if (mapped.z > 1e-6f && all(in.detailUV >= 0)) {
            float2 delta = (mapped.xy / mapped.z - screen) / window.x;
            float3 sampleUV = in.projectedDetailUV + delta.x * dx + delta.y * dy;
            if (sampleUV.z > 1e-6f) {
                float side = in.detailUV.x < 0.5f ? 0 : 1;
                wateryUV = float2(2 * sampleUV.x / sampleUV.z - side, sampleUV.y / sampleUV.z);
            }
        }
    }
    if (lumaOutsideStage(in.position.xy, in.freeHead ? headWindow : window, in.freeHead ? headTop : openingTop, cornerProfile)) discard_fragment();
    if (in.lid.z <= -0.999f) discard_fragment();
    if (in.lens && !front) discard_fragment();
    float shade = 1;
    uint coverage = 0xffffffff;
    if (in.fractureHead) {
        if (in.fractureHead == 2) {
            float opacity = 1 - fracture.w;
            if (opacity <= 0) discard_fragment();
            // The same pixel keeps the same samples on both sides of the hat,
            // so a thin shell dissolves without accumulating opacity.
            coverage = studioSurfaceCoverage(opacity, in.position.xy, sampleCount);
        }
        float3 mapped = fractureProjection * float3(screen, 1);
        if (mapped.z > 1e-6f) {
            constexpr sampler maskSampler(coord::normalized, address::clamp_to_edge, filter::linear);
            // Convert the mask plane to the reference sticker camera at the
            // forehead, 13 units in front of the head origin.
            float2 reference = float2(162, 180) + (mapped.xy / mapped.z - fracture.xy) * (186 / fracture.z);
            const float pixelScale = (78 - 13) * tan(31.89079094f * M_PI_F / 360) / 160;
            float side = in.fractureSide > 0 ? -1 : 1;
            float x = 0.5f - (reference.x - 160) * pixelScale * side / 40;
            float y = 4.1f - (13.5f + (160 - reference.y) * pixelScale) / 4 + (1 - fracture.w) * 3;
            float2 uv = float2(x, y);
            if (fractureMask.sample(maskSampler, uv).r < 0.9f) {
                if (fracture.w >= 1) discard_fragment();
                coverage &= studioSurfaceCoverage(1 - fracture.w, in.position.xy, sampleCount);
            }
            float edge = 1 - abs(0.5f - fractureShadow.sample(maskSampler, uv).r) * 2;
            shade = mix(1.0f, 0.2f, edge * fracture.w);
        }
    }
    float4 color = studioMaterial(in, detail, faceDetail, recoloredEyes, fabric, activeSides, dyes);
    if (in.lid.z > 0) {
        constexpr sampler lidSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        color.rgb *= mix(1.0f, 2*lidLight.sample(lidSampler, in.lid.xy/in.lid.z).r, in.lid.z);
    }
    color.a *= 1 + min(0.0f, in.lid.z);
    color.rgb *= shade;
    if (wateryEyes > 0) {
        float2 uv = 2 * (wateryUV - 0.2f) / 0.6f - 1;
        float large = 1 - smoothstep(0.175f, 0.225f, length(uv + 0.15f));
        float small = 1 - smoothstep(0.025f, 0.075f, length(uv - 0.175f));
        color.rgb += wateryEyes * (large + 0.9f * small);
    }
    return {color, coverage};
}

struct LumaStickerQuad {
    float4x4 clipFromQuad;
    float4 region;
    float2 depthOffset;
    float opacity;
    uint mask;
    float4 wing;
};

struct LumaStickerVarying {
    float4 position [[position]];
    float2 uv;
    float opacity [[flat]];
};

vertex LumaStickerVarying lumaStickerVertex(uint id [[vertex_id]], constant LumaStickerQuad &quad [[buffer(0)]]) {
    float2 uv = float2(id & 1, id >> 1);
    if (quad.mask == 1) {
        constexpr uint corners[6] = {0, 1, 2, 2, 1, 3};
        uint cell = id / 6, corner = corners[id % 6];
        uv = (float2(cell % 12, cell / 12) + float2(corner & 1, corner >> 1)) / float2(12, 10);
    }
    float2 point = float2(2 * uv.x - 1, 1 - 2 * uv.y);
    if (quad.mask == 1) {
        float2 delta = (uv - quad.wing.xy) / float2(0.29f, 0.36f);
        float wing = exp(-dot(delta, delta)) * quad.wing.z;
        point.y += 0.21f * wing;
        point.x += (quad.wing.x - 0.5f) * 0.105f * wing;
    }
    float4 clip = quad.clipFromQuad * float4(point, 0, 1);
    float2 depth = clip.zw + quad.depthOffset;
    clip.z = 0.5f * (1 + depth.x / max(0.0001f, depth.y)) * clip.w;
    return {clip, quad.region.xy + uv * quad.region.zw, quad.opacity};
}

fragment float4 lumaStickerColor(LumaStickerVarying in [[stage_in]], constant float4 &window [[buffer(0)]],
                                constant float4 &tint [[buffer(1)]], constant float &openingTop [[buffer(2)]],
                                texture2d<float> artwork [[texture(0)]], constant float *cornerProfile [[buffer(11)]],
    constant float2 &rasterOrigin [[buffer(13)]]) {
    in.position.xy += rasterOrigin;
    if (lumaOutsideStage(in.position.xy, window, openingTop, cornerProfile)) discard_fragment();
    constexpr sampler filtering(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float4 color = artwork.sample(filtering, in.uv);
    if (tint.w > 0 && color.a > 0) {
        float3 rgb = saturate(tint.rgb);
        float high = max(rgb.r, max(rgb.g, rgb.b));
        float low = min(rgb.r, min(rgb.g, rgb.b));
        float3 hue = (rgb - low) / max(0.0001f, high - low);
        float value = color.b / color.a;
        // The source cloud material replaces the grayscale hue and keeps its value.
        color.rgb = mix(float3(1), hue, 0.5f * (1 - value)) * color.b;
    }
    return color * in.opacity;
}

// Bake the same visible materials for a portable USD export. Each triangle has
// its own tile with a clamped gutter, including its translucent lens material.
kernel void studioExportAtlas(
    device const uint *indices [[buffer(0)]], device const float4 *colors [[buffer(1)]],
    device const float2 *eyeUV [[buffer(2)]], device const float2 *faceUV [[buffer(3)]],
    device const float4 *cloth [[buffer(4)]], constant uint4 &tile [[buffer(5)]],
    constant uint4 &layout [[buffer(6)]], constant float4 *dyes [[buffer(7)]],
    texture2d<float> eyes [[texture(0)]], texture2d<float> face [[texture(1)]],
    texture2d<float> iris [[texture(2)]], texture2d<float> fabric [[texture(3)]],
    texture2d<float, access::write> target [[texture(4)]], uint2 p [[thread_position_in_grid]]) {
    if (any(p >= uint2(target.get_width(), target.get_height()))) return;
    uint faceID = p.x / tile.x + (p.y / tile.x) * tile.y;
    if (faceID >= tile.z) { target.write(0, p); return; }
    float2 ab = saturate((float2(p % tile.x) - 1) / float(tile.x - 3));
    ab /= max(1.0f, ab.x + ab.y);
    float3 weights = float3(1 - ab.x - ab.y, ab);
    StudioSurfaceVertex v = {};
    v.armClothGain = 1;
    for (uint corner = 0; corner < 3; ++corner) {
        uint id = indices[3 * faceID + corner];
        float w = weights[corner];
        v.color += w * colors[id];
        v.detailUV += w * (layout.x ? eyeUV[id] : float2(-1));
        v.faceDetailUV += w * (layout.y ? faceUV[id] : float2(-1));
        uint local = id - layout.z;
        v.fabric += w * (local < layout.w ? cloth[local] : float4(0,0,-1,0));
    }
    float4 color = saturate(studioMaterial(v, eyes, face, iris, fabric, tile.w, dyes));
    color.rgb = select(1.055f * pow(color.rgb, float3(1.0f/2.4f)) - 0.055f, 12.92f * color.rgb, color.rgb <= 0.0031308f);
    target.write(color, p);
}

struct StageHandVertex { float4 point, normal; };
struct StageHandDelta { half4 point, normal; };
struct StageHandVarying { float4 position [[position]]; float3 world, normal; float nail, occlusion, rimFinger; };

vertex StageHandVarying lumaStageHandVertex(uint id [[vertex_id]],
    device const StageHandVertex *base [[buffer(0)]], device const StageHandDelta *poses [[buffer(1)]],
    constant float4x4 &model [[buffer(2)]], constant float4x4 &camera [[buffer(3)]],
    constant float *weights [[buffer(4)]], constant uint2 &layout [[buffer(5)]],
    device const StageHandDelta *first [[buffer(6)]], device const StageHandDelta *second [[buffer(7)]],
    constant float4x4 &clipModel [[buffer(8)]], constant float4 &sample [[buffer(9)]],
    constant float4 &lens [[buffer(10)]]) {
    float3 p = base[id].point.xyz, n = base[id].normal.xyz;
    for (uint i = 0; i < layout.y; ++i) {
        if (weights[i] > 0) {
            StageHandDelta d = poses[i*layout.x+id];
            p += weights[i] * float3(d.point.xyz);
            n += weights[i] * float3(d.normal.xyz);
        }
    }
    float4 world = model * float4(p, 1);
    float3 normal = normalize((model * float4(n, 0)).xyz);
    float occlusion = 0;
    if (sample.y > 0) {
        StageHandDelta a = first[id], b = second[id];
        float3 posed = mix(float3(a.point.xyz), float3(b.point.xyz), sample.x);
        float4 lighting = mix(float4(a.normal), float4(b.normal), sample.x);
        float4 target = clipModel * float4(posed, 1);
        if (lens.w > 0) {
            float3 wrist = clipModel[3].xyz, v = target.xyz - wrist;
            float range = max(1.0f, lens.w - wrist.z);
            float2 rays = (v.xy + lens.xy*v.z) / max(0.25f, 1-lens.z*v.z);
            float2 projected = wrist.xy + rays*(1-v.z/range) - wrist.xy*v.z/range;
            target.xy = mix(target.xy, projected, sample.z);
        }
        world = mix(world, target, sample.y);
        float3 posedNormal = normalize((clipModel * float4(lighting.xyz,0)).xyz);
        normal = normalize(mix(normal, posedNormal, sample.y));
        occlusion = saturate(lighting.w) * sample.y;
    }
    float rimFinger = -1;
    if (layout.y >= 28) {
        // Final rim-release sample stores index-to-pinky bone influence in w.
        rimFinger = float(poses[(layout.y - 1) * layout.x + id].point.w);
        // Bring the thumb back to its folded grip on the moving wrist ahead of
        // the four fingers. This also covers a fitted sticker hand on its return.
        float tuck = sample.w * (1.0f - smoothstep(0.12f, 0.82f, rimFinger));
        if (tuck > 0) {
            world = mix(world, model * float4(base[id].point.xyz, 1), tuck);
            float3 tuckedNormal = normalize((model * float4(base[id].normal.xyz, 0)).xyz);
            normal = normalize(mix(normal, tuckedNormal, tuck));
        }
    }
    float4 clip = camera * world;
    clip.z = 0.5f * (clip.z + clip.w);
    return {clip, world.xyz, normal, base[id].point.w, occlusion, rimFinger};
}

fragment float4 lumaStageHandColor(StageHandVarying in [[stage_in]], constant float4 &skin [[buffer(0)]],
                                   constant float4 &sill [[buffer(1)]], constant float4 &window [[buffer(2)]],
                                   constant float &openingTop [[buffer(3)]], constant float4 &release [[buffer(4)]],
                                   constant float4 &lip [[buffer(5)]], constant float &lipTop [[buffer(6)]],
                                   constant float &palmRadius [[buffer(7)]], constant float *cornerProfile [[buffer(11)]],
    constant float2 &rasterOrigin [[buffer(13)]]) {
    in.position.xy += rasterOrigin;
    if (lumaOutsideStage(in.position.xy, window, openingTop, cornerProfile)) discard_fragment();
    float aboveLip = release.x - in.position.y * release.y;
    float palmCover = in.rimFinger < 0 ? 0 : release.w * (1.0f - smoothstep(0.12f, 0.82f, in.rimFinger));
    if (palmCover > 0 && abs(in.position.x * release.y - lip.y) <= 0.5f * abs(lip.z)) {
        float free = 1 - palmCover;
        float overhang = palmRadius * free * free / palmCover;
        if (aboveLip < -overhang) discard_fragment();
    }
    if (sill.w < 0.96f) {
        // Unfolding exposes the fingers inside the opening. The lip continues
        // to hide the palm and thumb on the screen-facing side below the edge.
        float finger = release.z * smoothstep(0.30f, 0.90f, in.rimFinger);
        // Keep the real knuckle skin connected right up to the visible rim.
        // Outside the opening the original grip occluder still hides the palm.
        float clearance = 0;
        if (release.z > 0 && !lumaOutsideStage(in.position.xy, lip, lipTop, cornerProfile)) {
            float contact = release.z * (1.0f - smoothstep(5.0f, 12.0f, aboveLip));
            float visible = max(finger, contact);
            clearance = (max(0.0f, aboveLip) + release.y) * visible / max(0.001f, 1.0f - visible);
        }
        if (in.world.z + clearance < sill.y + 0.365f * (in.world.y-sill.x) ||
            in.world.y + clearance < sill.z) discard_fragment();
    }
    float3 n = normalize(in.normal);
    float3 key = normalize(float3(-1.2f,2.1f,3)), fill = normalize(float3(2,0.8f,3));
    float3 pigment = mix(skin.rgb, mix(skin.rgb,float3(0.96f,0.66f,0.52f),0.13f), in.nail);
    float diffuse = 0.42f + 0.51f * saturate(dot(n,key)) + 0.24f * saturate(dot(n,fill));
    float gloss = pow(saturate(dot(n,normalize(key+float3(0,0,1)))), mix(22.0f,36.0f,in.nail));
    float visibility = 1 - 0.72f*in.occlusion;
    return float4((pigment*diffuse + gloss * mix(0.022f,0.048f,in.nail))*visibility, skin.a);
}
