#version 450

// Okusan CRT Dynamics - Pass 1: 525-Line Interlaced RGB CRT Display (SDR)
// Synthesizes NTSC 480i field alternation (or 240p scanlines), flyback HV bloom,
// RGB gun convergence, P22 phosphor decay, glass halation, and aperture slots.

#pragma parameter OKUSAN_INTERLACED "NTSC 480i Field Interlace (0=240p, 1=480i)" 1.0 0.0 1.0 1.0
#pragma parameter OKUSAN_HV_BLOOM "Flyback HV Bloom Strength" 1.0 0.0 2.0 0.1
#pragma parameter OKUSAN_CURVATURE "Tube Curvature" 1.0 0.0 1.5 0.1
#pragma parameter OKUSAN_MASK_STRENGTH "Phosphor Slot Mask" 1.0 0.0 1.5 0.1

layout(push_constant) uniform Push
{
    vec4 SourceSize;
    vec4 OriginalSize;
    vec4 OutputSize;
    vec4 FinalViewportSize;
    uint FrameCount;
    float OKUSAN_INTERLACED;
    float OKUSAN_HV_BLOOM;
    float OKUSAN_CURVATURE;
    float OKUSAN_MASK_STRENGTH;
} params;

layout(std140, set = 0, binding = 0) uniform UBO
{
    mat4 MVP;
} global;

#pragma stage vertex
layout(location = 0) in vec4 Position;
layout(location = 1) in vec2 TexCoord;
layout(location = 0) out vec2 vTexCoord;

void main()
{
    gl_Position = global.MVP * Position;
    vTexCoord = TexCoord;
}

#pragma stage fragment
layout(location = 0) in vec2 vTexCoord;
layout(location = 0) out vec4 FragColor;

layout(set = 0, binding = 2) uniform sampler2D Source;           // Pass 0 output: damped quadratic beam load
layout(set = 0, binding = 3) uniform sampler2D Original;         // Current source frame
layout(set = 0, binding = 4) uniform sampler2D OriginalHistory1; // Previous source frame for phosphor persistence

#include "include/okusan-crt-common.inc"

void main()
{
    vec2 imgSz = max(params.OriginalSize.xy, vec2(1.0));
    float beamLoad = texture(Source, vec2(0.5, 0.5)).r;
    float loadExcess = max(beamLoad - BEAM_LOAD_KNEE, 0.0) * params.OKUSAN_HV_BLOOM;
    float phase = mod(float(params.FrameCount), 4096.0) / 59.94;
    float fieldParity = mod(float(params.FrameCount), 2.0);

    CrtTubeGeometry geom = computeCrtTubeGeometry(vTexCoord, params.OKUSAN_CURVATURE, HV_SAG_EXPANSION, loadExcess, imgSz);
    vec3 glass = vec3(0.010, 0.014, 0.017);
    if (geom.outsideBezel) {
        FragColor = vec4(glass * 0.50, 1.0);
        return;
    }

    float y = floor(geom.p.y);
    float fracY = fract(geom.p.y);
    vec3 rowA = sampleHorizontalBeam(Original, geom.p, y, imgSz);
    vec3 rowB = sampleHorizontalBeam(Original, geom.p, y + 1.0, imgSz);
    vec3 picture = mix(rowA, rowB, fracY);
    float pixelRowsPerSrc = 1.0 / max(abs(dFdy(geom.p.y)), 0.001);
    vec3 rgb = synthesizeScanlines(rowA, rowB, fracY, geom.signal, fieldParity, loadExcess,
                                   pixelRowsPerSrc, params.OKUSAN_INTERLACED);

    vec3 previous = sampleLinearPixel(OriginalHistory1, floor(geom.p + 0.5), imgSz);
    rgb += max(previous - picture, 0.0) * P22_DECAY;
    rgb = applyGlassHalation(Original, rgb, geom.p, loadExcess, imgSz);

    float viewWidth = params.OutputSize.x > 1.0 ? params.OutputSize.x : params.FinalViewportSize.x;
    rgb = applyPhosphorMask(rgb, gl_FragCoord.xy, viewWidth, imgSz.x, params.OKUSAN_MASK_STRENGTH, 0.0);

    float vignette = 1.0 - 0.24 * smoothstep(0.25, 1.85, dot(geom.face, geom.face));
    float hum = 1.0 + 0.003 * sin(geom.p.y * 0.08 + phase * 2.0);
    float dither = computeTubeDitherNoise(gl_FragCoord.xy, phase) * 0.008;

    vec3 color = finalizeSdrCrt(rgb * vignette * hum, geom.aperture, geom.raster, glass,
                                geom.reflection, geom.lip, dither);
    FragColor = vec4(color, 1.0);
}
