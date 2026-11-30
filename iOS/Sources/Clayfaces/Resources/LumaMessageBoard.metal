#include <metal_stdlib>
using namespace metal;
#include "StudioNotchClip.h"

struct MessageBoardQuad {
    float4x4 projection;
    float4 topLeft;
    float4 extent;
};

struct MessageBoardArtwork {
    float4 opening;
    float4 mediaRect;
    float4 layout; // artwork size, opening top, opacity
};

struct MessageBoardVarying {
    float4 position [[position]];
    float2 uv;
};

vertex MessageBoardVarying lumaMessageBoardVertex(uint id [[vertex_id]],
    constant MessageBoardQuad &quad [[buffer(0)]]) {
    float2 uv = float2(id & 1, id >> 1);
    float4 clip = quad.projection * (quad.topLeft + float4(uv * quad.extent.xy, 0, 0));
    clip.z = 0.5f * (clip.z + clip.w);
    return {clip, uv};
}

fragment float4 lumaMessageBoardColor(MessageBoardVarying in [[stage_in]],
    constant MessageBoardArtwork &artwork [[buffer(0)]],
    texture2d<float> paper [[texture(0)]], texture2d<float> media [[texture(1)]], constant float *cornerProfile [[buffer(11)]]) {
    if (lumaOutsideStage(in.position.xy, artwork.opening, artwork.layout.z, cornerProfile)) discard_fragment();

    float2 size = artwork.layout.xy;
    float radius = min(18.0f, 0.5f * min(size.x, size.y));
    float2 p = abs((in.uv - 0.5f) * size) - (0.5f * size - radius);
    float edge = length(max(p, 0.0f)) + min(max(p.x, p.y), 0.0f) - radius;
    float pixel = max(0.1f, fwidth(edge));
    float coverage = 1 - smoothstep(-pixel, 0.0f, edge);
    if (coverage <= 0) discard_fragment();

    constexpr sampler filtering(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 color = paper.sample(filtering, in.uv).rgb;
    if (all(artwork.mediaRect.zw > 0)) {
        float2 mediaUV = (in.uv - artwork.mediaRect.xy) / artwork.mediaRect.zw;
        if (all(mediaUV >= 0) && all(mediaUV <= 1)) {
            color = media.sample(filtering, mediaUV).rgb;
        }
    }

    float rim = smoothstep(-1.5f, -0.3f, edge);
    return float4(color * (1 - 0.10f * rim), coverage * artwork.layout.w);
}
