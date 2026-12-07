#version 450

// Okusan CRT Dynamics - Pass 1: Heisei-Era (1990s) Japanese CRT TV via RCA Composite Video (SDR)
// Clean baseband NTSC 3.58 MHz Y/I/Q chroma bleed & dot crawl with zero RF snow or multipath ghosts,
// dark-tinted flatter CRT glass, and a hardware-injected yellow-green "ビデオ" OSD in the top-left.

#pragma parameter OKUSAN_COMPOSITE_BLEED "RCA Composite Chroma Bleed & Dot Crawl" 0.90 0.0 1.5 0.05
#pragma parameter OKUSAN_HEISEI_OSD "Heisei TV 'VIDEO' OSD (0=Off, 1=Boot 4s, 2=Always)" 1.0 0.0 2.0 1.0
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
    float OKUSAN_COMPOSITE_BLEED;
    float OKUSAN_HEISEI_OSD;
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

layout(set = 0, binding = 2) uniform sampler2D Source;
layout(set = 0, binding = 3) uniform sampler2D Original;
layout(set = 0, binding = 4) uniform sampler2D OriginalHistory1;

#include "include/okusan-crt-common.inc"
#include "include/okusan-crt-heisei.inc"

void main()
{
    vec2 imgSz = max(params.OriginalSize.xy, vec2(1.0));
    float beamLoad = texture(Source, vec2(0.5, 0.5)).r;
    float loadExcess = max(beamLoad - BEAM_LOAD_KNEE, 0.0) * params.OKUSAN_HV_BLOOM;
    float frameSeed = mod(float(params.FrameCount), 4096.0);
    float phase = frameSeed / 59.94;
    float fieldParity = mod(float(params.FrameCount), 2.0);

    CrtTubeGeometry geom = computeCrtTubeGeometry(vTexCoord, params.OKUSAN_CURVATURE * 0.72,
                                                  HEISEI_HV_SAG_EXPANSION, loadExcess, imgSz);
    vec3 glass = vec3(0.008, 0.011, 0.014);
    if (geom.outsideBezel) {
        FragColor = vec4(glass * 0.50, 1.0);
        return;
    }

    float y = floor(geom.p.y);
    float fracY = fract(geom.p.y);
    vec3 rowA = sampleHeiseiCompositeScanline(Original, geom.p, y, params.OKUSAN_COMPOSITE_BLEED, frameSeed, imgSz);
    vec3 rowB = sampleHeiseiCompositeScanline(Original, geom.p, y + 1.0, params.OKUSAN_COMPOSITE_BLEED, frameSeed, imgSz);
    vec3 picture = mix(rowA, rowB, fracY);
    float pixelRowsPerSrc = 1.0 / max(abs(dFdy(geom.p.y)), 0.001);
    vec3 rgb = synthesizeScanlines(rowA, rowB, fracY, geom.signal, fieldParity, loadExcess,
                                   pixelRowsPerSrc, params.OKUSAN_INTERLACED);

    vec3 previous = sampleLinearPixel(OriginalHistory1, floor(geom.p + 0.5), imgSz);
    rgb += max(previous - picture, 0.0) * (P22_DECAY * 0.85);
    rgb = applyHeiseiGlassHalation(Original, rgb, geom.p, loadExcess, imgSz);

    rgb = compositeHeiseiVideoOsd(rgb, geom.p, geom.signal, fieldParity, loadExcess, pixelRowsPerSrc,
                                  params.OKUSAN_INTERLACED, params.OKUSAN_HEISEI_OSD, params.FrameCount);

    float viewWidth = params.OutputSize.x > 1.0 ? params.OutputSize.x : params.FinalViewportSize.x;
    rgb = applyPhosphorMask(rgb, gl_FragCoord.xy, viewWidth, imgSz.x, params.OKUSAN_MASK_STRENGTH, 0.0);

    float vignette = 1.0 - 0.19 * smoothstep(0.28, 1.88, dot(geom.face, geom.face));
    float dither = computeTubeDitherNoise(gl_FragCoord.xy, phase) * 0.005;

    vec3 color = finalizeSdrCrt(rgb * HEISEI_WHITE_BALANCE * vignette, geom.aperture, geom.raster, glass,
                                geom.reflection, geom.lip, dither);
    FragColor = vec4(color, 1.0);
}
