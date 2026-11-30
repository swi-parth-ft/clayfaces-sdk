#include <metal_stdlib>
using namespace metal;
#include "StudioNotchClip.h"

struct StickerPropVertex {
    packed_float3 point, normal;
    float2 uv;
};

struct StickerPropVarying {
    float4 position [[position]];
    float3 normal;
    float2 uv;
};

struct StickerPropTransform {
    float4x4 artwork, group;
    float3x3 normal;
    uint usesRings;
};

vertex StickerPropVarying lumaStickerPropVertex(uint id [[vertex_id]],
    device const StickerPropVertex *vertices [[buffer(0)]],
    constant StickerPropTransform &transform [[buffer(1)]],
    constant float4x4 &camera [[buffer(2)]],
    constant float &distance [[buffer(3)]], device const uchar *rings [[buffer(4)]],
    constant float4x4 *joints [[buffer(5)]]) {
    StickerPropVertex input = vertices[id];
    float4 localPoint = float4(float3(input.point), 1);
    float3 normal = input.normal;
    if (transform.usesRings) {
        float4x4 joint = joints[rings[id]];
        localPoint = joint * localPoint;
        normal = (joint * float4(normal, 0)).xyz;
    }
    float3 point = (transform.artwork * localPoint).xyz;
    // XY preserves the reference silhouette. Depth stays available for overlap
    // with the posed face and hands in the notch's stage.
    point.xy *= 1 - point.z / distance;
    float4 clip = camera * transform.group * float4(point, 1);
    clip.z = (clip.z + clip.w) * 0.5f;
    return {clip, transform.normal * normal, input.uv};
}

fragment void lumaStickerPropDepth(StickerPropVarying in [[stage_in]],
    constant float4 &window [[buffer(2)]], constant float &openingTop [[buffer(3)]], constant float *cornerProfile [[buffer(11)]],
    constant float2 &rasterOrigin [[buffer(13)]]) {
    in.position.xy += rasterOrigin;
    if (lumaOutsideStage(in.position.xy, window, openingTop, cornerProfile)) discard_fragment();
}

fragment float4 lumaStickerPropColor(StickerPropVarying in [[stage_in]], bool front [[front_facing]],
    constant float4 &color [[buffer(0)]],
    constant uint &textured [[buffer(1)]],
    constant float4 &window [[buffer(2)]], constant float &openingTop [[buffer(3)]],
    texture2d<float> diffuse [[texture(0)]], constant float *cornerProfile [[buffer(11)]],
    constant float2 &rasterOrigin [[buffer(13)]]) {
    in.position.xy += rasterOrigin;
    if (lumaOutsideStage(in.position.xy, window, openingTop, cornerProfile)) discard_fragment();
    constexpr sampler source(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    float3 pigment = textured ? diffuse.sample(source, in.uv).rgb : color.rgb;
    float3 n = normalize(in.normal) * (front ? 1.0f : -1.0f);
    float3 key = normalize(float3(-1.2f, 2.1f, 3)), fill = normalize(float3(2, 0.8f, 3));
    float light = 0.42f + 0.51f * saturate(dot(n, key)) + 0.24f * saturate(dot(n, fill));
    float gloss = 0.032f * pow(saturate(dot(n, normalize(key + float3(0, 0, 1)))), 18.0f);
    return float4(pigment * light + gloss, color.a);
}
