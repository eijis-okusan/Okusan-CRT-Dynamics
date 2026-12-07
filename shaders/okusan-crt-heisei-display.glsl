#version 120

// Okusan CRT Dynamics - Pass 1: Heisei-Era (1990s) Japanese CRT TV via RCA Composite Video (SDR)
// Clean baseband NTSC 3.58 MHz Y/I/Q chroma bleed & dot crawl with zero RF snow or multipath ghosts,
// dark-tinted flatter CRT glass, and a hardware-injected yellow-green "ビデオ" OSD in the top-left.

#pragma parameter OKUSAN_COMPOSITE_BLEED "RCA Composite Chroma Bleed & Dot Crawl" 0.90 0.0 1.5 0.05
#pragma parameter OKUSAN_HEISEI_OSD "Heisei TV 'VIDEO' OSD (0=Off, 1=Boot 4s, 2=Always)" 1.0 0.0 2.0 1.0
#pragma parameter OKUSAN_INTERLACED "NTSC 480i Field Interlace (0=240p, 1=480i)" 1.0 0.0 1.0 1.0
#pragma parameter OKUSAN_HV_BLOOM "Flyback HV Bloom Strength" 1.0 0.0 2.0 0.1
#pragma parameter OKUSAN_CURVATURE "Tube Curvature" 1.0 0.0 1.5 0.1
#pragma parameter OKUSAN_MASK_STRENGTH "Phosphor Slot Mask" 1.0 0.0 1.5 0.1

#if defined(VERTEX)

uniform mat4 MVPMatrix;
uniform vec2 InputSize;
uniform vec2 TextureSize;
attribute vec4 VertexCoord;
attribute vec2 TexCoord;
varying vec2 vTexCoord;

void main()
{
    gl_Position = MVPMatrix * VertexCoord;
    vec2 inputScale = max(InputSize / max(TextureSize, vec2(1.0)), vec2(0.0001));
    vTexCoord = TexCoord / inputScale;
}

#elif defined(FRAGMENT)

const float SRC_GAMMA = 2.25;
const float DISPLAY_INV_GAMMA = 1.0 / 2.2;
const float BEAM_LOAD_KNEE = 0.14;
const float HEISEI_HV_SAG_EXPANSION = 0.011;
const float NTSC_VISIBLE_LINES = 480.0;
const float PI = 3.14159265;
const float SUBCARRIER_RAD_PER_TEXEL = 2.09439510; // 2 * pi / 3 per source pixel (~3.58 MHz)
const vec3 LUMA_WEIGHTS = vec3(0.299, 0.587, 0.114);
const vec3 HEISEI_GUN_CONVERGENCE = vec3(-0.07, 0.0, 0.09);
const vec3 HEISEI_WHITE_BALANCE = vec3(0.97, 0.99, 1.02);
const vec3 P22_DECAY = vec3(0.055, 0.11, 0.075);

uniform sampler2D Texture;          // Pass 0 output: damped quadratic beam load
uniform sampler2D OrigTexture;      // Current source frame
uniform sampler2D PrevTexture;      // Previous source frame for phosphor persistence
uniform vec2 OrigInputSize;
uniform vec2 OrigTextureSize;
uniform vec2 OutputSize;
uniform int FrameCount;

#ifdef PARAMETER_UNIFORM
uniform float OKUSAN_COMPOSITE_BLEED;
uniform float OKUSAN_HEISEI_OSD;
uniform float OKUSAN_INTERLACED;
uniform float OKUSAN_HV_BLOOM;
uniform float OKUSAN_CURVATURE;
uniform float OKUSAN_MASK_STRENGTH;
#else
#define OKUSAN_COMPOSITE_BLEED 0.90
#define OKUSAN_HEISEI_OSD 1.0
#define OKUSAN_INTERLACED 1.0
#define OKUSAN_HV_BLOOM 1.0
#define OKUSAN_CURVATURE 1.0
#define OKUSAN_MASK_STRENGTH 1.0
#endif

varying vec2 vTexCoord;

vec3 sampleVideoPixel(sampler2D source, vec2 texelCoord, vec2 imgSz, vec2 texSz)
{
    vec2 clamped = clamp(texelCoord, vec2(0.0), imgSz - 1.0);
    vec2 uv = (clamped + 0.5) / max(texSz, vec2(1.0));
    return max(texture2D(source, uv).rgb, vec3(0.0));
}

vec3 sampleLinearPixel(sampler2D source, vec2 texelCoord, vec2 imgSz, vec2 texSz)
{
    return pow(max(sampleVideoPixel(source, texelCoord, imgSz, texSz), vec3(1e-6)), vec3(SRC_GAMMA));
}

vec3 rgbToYiq(vec3 c)
{
    return vec3(
        dot(c, LUMA_WEIGHTS),
        dot(c, vec3(0.596, -0.274, -0.322)),
        dot(c, vec3(0.211, -0.523,  0.312))
    );
}

vec3 yiqToRgb(vec3 yiq)
{
    return vec3(
        yiq.x + 0.956 * yiq.y + 0.621 * yiq.z,
        yiq.x - 0.272 * yiq.y - 0.647 * yiq.z,
        yiq.x - 1.106 * yiq.y + 1.703 * yiq.z
    );
}

// Clean baseband NTSC Y/I/Q composite modulation & 6-tap orthogonal subcarrier demodulation:
// reproduces authentic RCA yellow-jack chroma bleed, dot crawl, and subtle cross-color
// without VHF RF snow, 300-ohm multipath ghosts, sync flutter, or black-level lift.
vec3 sampleHeiseiCompositeScanline(vec2 p, float row, float compositeBleed, float frameSeed, vec2 imgSz, vec2 texSz)
{
    float subcarrierLinePhase = row * PI + mod(frameSeed, 2.0) * 0.45;
    float wash = clamp(compositeBleed * 0.14, 0.0, 0.45);

    float yAcc = 0.0;
    float iAcc = 0.0;
    float qAcc = 0.0;

    for (int k = 0; k < 6; ++k) {
        float offset = (float(k) - 2.5) * 0.5;
        float xPos = p.x + offset;

        float x0 = floor(xPos);
        float fx = xPos - x0;
        vec3 s0 = sampleVideoPixel(OrigTexture, vec2(x0, row), imgSz, texSz);
        vec3 s1 = sampleVideoPixel(OrigTexture, vec2(x0 + 1.0, row), imgSz, texSz);
        vec3 vid = mix(s0, s1, fx);

        vec3 yiq = rgbToYiq(vid);
        yiq.yz *= mix(1.0, 0.88, wash);
        yiq.x = mix(yiq.x, yiq.x * 0.94 + 0.012, wash * 0.50);

        float scPhase = xPos * SUBCARRIER_RAD_PER_TEXEL + subcarrierLinePhase;
        float scCos = cos(scPhase);
        float scSin = sin(scPhase);
        float chromaDrive = clamp(compositeBleed, 0.0, 1.5);
        float carrier = yiq.x + chromaDrive * (yiq.y * scCos + yiq.z * scSin);

        yAcc += carrier * (1.0 / 6.0);
        iAcc += carrier * scCos * (2.0 / 6.0);
        qAcc += carrier * scSin * (2.0 / 6.0);
    }

    vec3 outYiq;
    if (compositeBleed <= 0.001) {
        vec3 cleanYiq = rgbToYiq(sampleVideoPixel(OrigTexture, vec2(floor(p.x + 0.5), row), imgSz, texSz));
        outYiq = vec3(yAcc, cleanYiq.y, cleanYiq.z);
    } else {
        outYiq = vec3(yAcc, iAcc * 0.96, qAcc * 0.96);
    }

    vec3 outVid = clamp(yiqToRgb(outYiq), vec3(1e-6), vec3(1.08));
    vec3 lin = pow(outVid, vec3(SRC_GAMMA));

    vec3 convShift = HEISEI_GUN_CONVERGENCE * 0.5;
    vec3 linL = sampleLinearPixel(OrigTexture, vec2(floor(p.x - 1.0 + 0.5), row), imgSz, texSz);
    vec3 linR = sampleLinearPixel(OrigTexture, vec2(floor(p.x + 1.0 + 0.5), row), imgSz, texSz);
    return mix(lin, vec3(linR.r, lin.g, linL.b) * 0.14 + lin * 0.86, abs(convShift.b));
}

float roundedBezelDistance(vec2 p)
{
    vec2 d = abs(p) - vec2(0.924, 0.906);
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - 0.074;
}

vec3 synthesizeScanlines(vec3 rowA, vec3 rowB, float fracY, vec2 signal, float fieldParity, float loadExcess, float pixelRowsPerSrc)
{
    vec3 picture = mix(rowA, rowB, fracY);
    if (OKUSAN_INTERLACED > 0.5) {
        float tvLine = (signal.y * 0.5 + 0.5) * NTSC_VISIBLE_LINES - 0.5;
        float dist = abs(mod(tvLine - fieldParity + 1.0, 2.0) - 1.0);
        float prevDist = 1.0 - dist;
        float peakLum = max(picture.r, max(picture.g, picture.b));
        float beamWidth = 0.48 + 0.12 * sqrt(peakLum) + 0.03 * loadExcess;
        float d1 = dist / beamWidth;
        float d2 = prevDist / beamWidth;
        float currentLight = exp(-0.5 * d1 * d1);
        float residualLight = exp(-0.5 * d2 * d2);
        float fieldLight = 0.34 + 0.66 * (currentLight + 0.55 * residualLight);
        float fieldPixels = 2.0 / max(abs(dFdy(tvLine)), 0.001);
        return picture * mix(0.86, fieldLight, smoothstep(1.8, 4.0, fieldPixels));
    }

    float wa = mix(0.24, 0.42, sqrt(max(rowA.r, max(rowA.g, rowA.b))));
    float wb = mix(0.24, 0.42, sqrt(max(rowB.r, max(rowB.g, rowB.b))));
    vec3 scan = rowA * exp(-0.5 * fracY * fracY / (wa * wa));
    scan += rowB * exp(-0.5 * (1.0 - fracY) * (1.0 - fracY) / (wb * wb));
    return mix(picture * 0.83, scan, smoothstep(1.35, 3.1, pixelRowsPerSrc));
}

vec3 applyHeiseiGlassHalation(vec3 rgb, vec2 p, float loadExcess, vec2 imgSz, vec2 texSz)
{
    vec3 halo = vec3(0.0);
    for (int i = 0; i < 4; ++i) {
        vec2 d = i < 2 ? vec2(2.6, 0.0) : vec2(0.0, 1.65);
        if (mod(float(i), 2.0) == 0.0) d = -d;
        vec3 neighbor = sampleLinearPixel(OrigTexture, floor(p + d + 0.5), imgSz, texSz);
        halo += neighbor * neighbor;
    }
    return rgb * 1.12 + halo * (0.035 + 0.026 * loadExcess);
}

// Exact 22-bit IEEE-754 float lookup tables for the 44x14 angular "ビデオ" OSD ROM bitmap
// (GLSL 120 has no uint or bitwise operators; every 22-bit integer < 2^24 is exact in float).
float getHeiseiRowHi(int gy)
{
    if (gy == 0)  return 4608.0;     // 0x001200
    if (gy == 1)  return 1579776.0;  // 0x181B00
    if (gy == 2)  return 1575199.0;  // 0x18091F
    if (gy == 3)  return 1572895.0;  // 0x18001F
    if (gy == 4)  return 1580032.0;  // 0x181C00
    if (gy == 5)  return 1637376.0;  // 0x18FC00
    if (gy == 6)  return 2089023.0;  // 0x1FE03F
    if (gy == 7)  return 2031679.0;  // 0x1F003F
    if (gy == 8)  return 1572864.0;  // 0x180000
    if (gy == 9)  return 1572864.0;  // 0x180000
    if (gy == 10) return 1572865.0;  // 0x180001
    if (gy == 11) return 1572867.0;  // 0x180003
    if (gy == 12) return 2096142.0;  // 0x1FFC0E
    if (gy == 13) return 2096140.0;  // 0x1FFC0C
    return 0.0;
}

float getHeiseiRowLo(int gy)
{
    if (gy == 0)  return 294912.0;   // 0x048000
    if (gy == 1)  return 442392.0;   // 0x06C018
    if (gy == 2)  return 3293208.0;  // 0x324018
    if (gy == 3)  return 3145752.0;  // 0x300018
    if (gy == 4)  return 8191.0;     // 0x001FFF
    if (gy == 5)  return 8191.0;     // 0x001FFF
    if (gy == 6)  return 4128824.0;  // 0x3F0038
    if (gy == 7)  return 4128888.0;  // 0x3F0078
    if (gy == 8)  return 3145944.0;  // 0x3000D8
    if (gy == 9)  return 3146136.0;  // 0x300198
    if (gy == 10) return 2097944.0;  // 0x200318
    if (gy == 11) return 1560.0;     // 0x000618
    if (gy == 12) return 3320.0;     // 0x000CF8
    if (gy == 13) return 248.0;      // 0x0000F8
    return 0.0;
}

// Exact binary right-shift using IEEE-754 exact negative powers of two (no exp2 rounding error).
bool extractBit22(float word, int shift)
{
    int s = shift;
    float v = word;
    if (s >= 16) { v *= 0.0000152587890625; s -= 16; }
    if (s >= 8)  { v *= 0.00390625;         s -= 8;  }
    if (s >= 4)  { v *= 0.0625;             s -= 4;  }
    if (s >= 2)  { v *= 0.25;               s -= 2;  }
    if (s >= 1)  { v *= 0.5;                         }
    return mod(floor(v), 2.0) > 0.5;
}

bool sampleHeiseiOsdRawBit(int gx, int gy)
{
    if (gy < 0 || gy >= 14 || gx < 0 || gx >= 44) return false;
    if (gx < 22) {
        return extractBit22(getHeiseiRowHi(gy), 21 - gx);
    }
    return extractBit22(getHeiseiRowLo(gy), 43 - gx);
}

float sampleHeiseiOsdHalo(int gx, int gy)
{
    float acc = 0.0;
    if (sampleHeiseiOsdRawBit(gx - 1, gy)) acc += 0.20;
    if (sampleHeiseiOsdRawBit(gx + 1, gy)) acc += 0.20;
    if (sampleHeiseiOsdRawBit(gx, gy - 1)) acc += 0.20;
    if (sampleHeiseiOsdRawBit(gx, gy + 1)) acc += 0.20;
    if (sampleHeiseiOsdRawBit(gx - 1, gy - 1)) acc += 0.15;
    if (sampleHeiseiOsdRawBit(gx + 1, gy + 1)) acc += 0.05;
    return clamp(acc, 0.0, 1.0);
}

vec3 compositeHeiseiVideoOsd(vec3 crtRgb, vec2 p, vec2 signal, float fieldParity, float loadExcess, float pixelRowsPerSrc)
{
    bool showOsd = (OKUSAN_HEISEI_OSD > 1.5) || (OKUSAN_HEISEI_OSD > 0.5 && FrameCount < 228);
    if (!showOsd) return crtRgb;

    // Evaluate screen-space derivative in uniform control flow before per-pixel bounds rejection.
    float tvLine = (signal.y * 0.5 + 0.5) * NTSC_VISIBLE_LINES - 0.5;
    float tvLineDy = max(abs(dFdy(tvLine)), 0.001);

    vec2 uvSig = signal * 0.5 + 0.5;
    vec2 local = (uvSig - vec2(0.060, 0.066)) / vec2(0.164 / 44.0, 0.071 / 14.0);
    if (local.x < -1.0 || local.x >= 45.0 || local.y < -1.0 || local.y >= 15.0) return crtRgb;

    int gx = int(floor(local.x));
    int gy = int(floor(local.y));
    float core = sampleHeiseiOsdRawBit(gx, gy) ? 1.0 : 0.0;
    float halo = (core > 0.5) ? 0.0 : sampleHeiseiOsdHalo(gx, gy);
    if (core <= 0.001 && halo <= 0.001) return crtRgb;

    float scanFactor;
    if (OKUSAN_INTERLACED > 0.5) {
        float dist = abs(mod(tvLine - fieldParity + 1.0, 2.0) - 1.0);
        float prevDist = 1.0 - dist;
        float beamWidth = 0.60 + 0.03 * loadExcess;
        float d1 = dist / beamWidth;
        float d2 = prevDist / beamWidth;
        float fieldLight = 0.34 + 0.66 * (exp(-0.5 * d1 * d1) + 0.55 * exp(-0.5 * d2 * d2));
        float fieldPixels = 2.0 / tvLineDy;
        scanFactor = mix(0.86, fieldLight, smoothstep(1.8, 4.0, fieldPixels));
    } else {
        float fracY = fract(p.y);
        float invTwoW2 = 0.5 / (0.42 * 0.42);
        float scan = exp(-fracY * fracY * invTwoW2) + exp(-(1.0 - fracY) * (1.0 - fracY) * invTwoW2);
        scanFactor = mix(0.83, scan, smoothstep(1.35, 3.1, pixelRowsPerSrc));
    }

    float blankAmt = (core > 0.5) ? 1.0 : clamp(halo * 1.4, 0.0, 1.0);
    vec3 outRgb = crtRgb * mix(1.0, 0.20, blankAmt);

    vec3 osdYellowGreen = vec3(0.35, 1.00, 0.006);
    outRgb += osdYellowGreen * (core * scanFactor * 1.06);
    outRgb += osdYellowGreen * (halo * 0.09);
    return outRgb;
}

vec3 applyPhosphorMask(vec3 rgb, vec2 screen, float viewWidth, float srcWidth)
{
    float pitch = clamp(viewWidth / max(srcWidth * 1.35, 1.0), 3.0, 6.0);
    float maskRow = floor(screen.y / pitch);
    float stripe = fract(screen.x / pitch + 0.5 * mod(maskRow, 2.0));
    vec3 slots = 1.0 - smoothstep(vec3(0.06), vec3(0.235),
                     abs(fract(stripe - vec3(0.0, 0.3333, 0.6667) + 0.5) - 0.5));
    float rowGap = smoothstep(0.27, 0.47, abs(fract(screen.y / pitch) - 0.5));
    float strength = mix(0.56, 1.0, smoothstep(360.0, 750.0, viewWidth)) * OKUSAN_MASK_STRENGTH;
    return rgb * mix(vec3(1.0), (0.72 + 0.45 * slots) * (1.0 - 0.15 * rowGap), clamp(strength, 0.0, 1.0));
}

void main()
{
    vec2 imgSz = max(OrigInputSize, vec2(1.0));
    vec2 texSz = max(OrigTextureSize, vec2(1.0));
    float beamLoad = texture2D(Texture, vec2(0.5, 0.5)).r;
    float loadExcess = max(beamLoad - BEAM_LOAD_KNEE, 0.0) * OKUSAN_HV_BLOOM;
    float frameSeed = mod(float(FrameCount), 4096.0);
    float phase = frameSeed / 59.94;
    float fieldParity = mod(float(FrameCount), 2.0);

    float curv = OKUSAN_CURVATURE * 0.72;
    vec2 face = vTexCoord * 2.0 - 1.0;
    vec2 warp = vec2(0.083, 0.110) * curv;
    vec2 curved = face * (vec2(1.0 + 0.015 * curv) + face.yx * face.yx * warp);
    float edgeDistance = roundedBezelDistance(curved);
    vec3 glass = vec3(0.008, 0.011, 0.014);
    if (edgeDistance > 0.07) {
        gl_FragColor = vec4(glass * 0.50, 1.0);
        return;
    }

    float aperture = 1.0 - smoothstep(-0.012, 0.005, edgeDistance);
    float lip = exp(-abs(edgeDistance - 0.023) * 75.0);

    float hvBloom = 1.0 + HEISEI_HV_SAG_EXPANSION * loadExcess;
    vec2 signal = curved / (vec2(0.94, 0.90) * hvBloom);
    vec2 signalEdge = abs(signal);
    float raster = (1.0 - smoothstep(1.0, 1.0 + 2.0 / imgSz.x, signalEdge.x))
                 * (1.0 - smoothstep(1.0, 1.0 + 2.0 / imgSz.y, signalEdge.y));

    vec2 p = (signal * 0.5 + 0.5) * imgSz - 0.5;
    float y = floor(p.y);
    float fracY = fract(p.y);

    vec3 rowA = sampleHeiseiCompositeScanline(p, y, OKUSAN_COMPOSITE_BLEED, frameSeed, imgSz, texSz);
    vec3 rowB = sampleHeiseiCompositeScanline(p, y + 1.0, OKUSAN_COMPOSITE_BLEED, frameSeed, imgSz, texSz);
    vec3 picture = mix(rowA, rowB, fracY);
    float pixelRowsPerSrc = 1.0 / max(abs(dFdy(p.y)), 0.001);
    vec3 rgb = synthesizeScanlines(rowA, rowB, fracY, signal, fieldParity, loadExcess, pixelRowsPerSrc);

    vec2 q = floor(p + 0.5);
    vec3 previous = sampleLinearPixel(PrevTexture, q, imgSz, texSz);
    rgb += max(previous - picture, 0.0) * (P22_DECAY * 0.85);
    rgb = applyHeiseiGlassHalation(rgb, p, loadExcess, imgSz, texSz);

    rgb = compositeHeiseiVideoOsd(rgb, p, signal, fieldParity, loadExcess, pixelRowsPerSrc);

    float viewWidth = OutputSize.x > 1.0 ? OutputSize.x : (1.0 / max(abs(dFdx(vTexCoord.x)), 0.0001));
    rgb = applyPhosphorMask(rgb, gl_FragCoord.xy, viewWidth, imgSz.x);

    float vignette = 1.0 - 0.19 * smoothstep(0.28, 1.88, dot(face, face));
    float noise = fract(sin(dot(mod(gl_FragCoord.xy, 317.0), vec2(12.9898, 78.233)) + phase * 17.0) * 43758.5453) - 0.5;
    vec3 light = pow(max(rgb * HEISEI_WHITE_BALANCE * vignette, vec3(1e-6)), vec3(DISPLAY_INV_GAMMA)) + noise * 0.005;

    float reflection = exp(-4.0 * dot(face - vec2(-0.42, -0.53), face - vec2(-0.42, -0.53)));
    vec3 color = max(light, vec3(0.0)) * aperture * raster + glass * (0.74 + 0.48 * reflection + lip);
    gl_FragColor = vec4(color, 1.0);
}

#endif
