// Shared Heisei-era (1990s) Japanese CRT television composite video decoding,
// controlled glass halation, and hardware-injected yellow-green "ビデオ" OSD
// for Okusan CRT Dynamics Slang shaders.
// Expects `okusan-crt-common.inc` and `okusan-crt-rf.inc` to be included first.

const float HEISEI_HV_SAG_EXPANSION = 0.011;
const vec3 HEISEI_GUN_CONVERGENCE = vec3(-0.07, 0.0, 0.09);
const vec3 HEISEI_WHITE_BALANCE = vec3(0.97, 0.99, 1.02);

// Clean baseband NTSC Y/I/Q composite modulation & 6-tap orthogonal subcarrier demodulation:
// reproduces authentic RCA yellow-jack chroma bleed, dot crawl, and subtle cross-color
// without VHF RF snow, 300-ohm multipath ghosts, sync flutter, or black-level lift.
vec3 sampleHeiseiCompositeScanline(sampler2D origTex,
                                   vec2 p,
                                   float row,
                                   float compositeBleed,
                                   float frameSeed,
                                   vec2 imgSz)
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
        vec3 s0 = sampleVideoPixel(origTex, vec2(x0, row), imgSz);
        vec3 s1 = sampleVideoPixel(origTex, vec2(x0 + 1.0, row), imgSz);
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
        vec3 cleanYiq = rgbToYiq(sampleVideoPixel(origTex, vec2(floor(p.x + 0.5), row), imgSz));
        outYiq = vec3(yAcc, cleanYiq.y, cleanYiq.z);
    } else {
        outYiq = vec3(yAcc, iAcc * 0.96, qAcc * 0.96);
    }

    vec3 outVid = clamp(yiqToRgb(outYiq), vec3(1e-6), vec3(1.08));
    vec3 lin = pow(outVid, vec3(SRC_GAMMA));

    vec3 convShift = HEISEI_GUN_CONVERGENCE * 0.5;
    vec3 linL = sampleLinearPixel(origTex, vec2(floor(p.x - 1.0 + 0.5), row), imgSz);
    vec3 linR = sampleLinearPixel(origTex, vec2(floor(p.x + 1.0 + 0.5), row), imgSz);
    return mix(lin, vec3(linR.r, lin.g, linL.b) * 0.14 + lin * 0.86, abs(convShift.b));
}

// Controlled 1990s dark-tinted CRT glass halation.
vec3 applyHeiseiGlassHalation(sampler2D origTex, vec3 rgb, vec2 p, float loadExcess, vec2 imgSz)
{
    vec3 halo = vec3(0.0);
    for (int i = 0; i < 4; ++i) {
        vec2 d = i < 2 ? vec2(2.6, 0.0) : vec2(0.0, 1.65);
        if (mod(float(i), 2.0) == 0.0) d = -d;
        vec3 neighbor = sampleLinearPixel(origTex, floor(p + d + 0.5), imgSz);
        halo += neighbor * neighbor;
    }
    return rgb * 1.12 + halo * (0.035 + 0.026 * loadExcess);
}

// 44x14 crisp angular 1990s Japanese TV OSD ROM bitmap for "ビデオ" (22-bit hi/lo words).
bool sampleHeiseiOsdRawBit(int gx, int gy)
{
    if (gy < 0 || gy >= 14 || gx < 0 || gx >= 44) return false;
    const uint kHi[14] = uint[14](
        0x001200u, 0x181B00u, 0x18091Fu, 0x18001Fu, 0x181C00u, 0x18FC00u, 0x1FE03Fu,
        0x1F003Fu, 0x180000u, 0x180000u, 0x180001u, 0x180003u, 0x1FFC0Eu, 0x1FFC0Cu
    );
    const uint kLo[14] = uint[14](
        0x048000u, 0x06C018u, 0x324018u, 0x300018u, 0x001FFFu, 0x001FFFu, 0x3F0038u,
        0x3F0078u, 0x3000D8u, 0x300198u, 0x200318u, 0x000618u, 0x000CF8u, 0x0000F8u
    );
    if (gx < 22) {
        return ((kHi[gy] >> uint(21 - gx)) & 1u) != 0u;
    }
    return ((kLo[gy] >> uint(43 - gx)) & 1u) != 0u;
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

// Hardware-injected chartreuse yellow-green "ビデオ" OSD placed in normalized CRT raster space
// so proportions stay identical across 240p, 224p, 480i, and high-res RetroArch cores.
vec3 compositeHeiseiVideoOsd(vec3 crtRgb,
                             vec2 p,
                             vec2 signal,
                             float fieldParity,
                             float loadExcess,
                             float pixelRowsPerSrc,
                             float interlacedFlag,
                             float osdMode,
                             uint frameCount)
{
    bool showOsd = (osdMode > 1.5) || (osdMode > 0.5 && frameCount < 228u);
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
    if (interlacedFlag > 0.5) {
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

    const vec3 kOsdYellowGreen = vec3(0.35, 1.00, 0.006);
    outRgb += kOsdYellowGreen * (core * scanFactor * 1.06);
    outRgb += kOsdYellowGreen * (halo * 0.09);
    return outRgb;
}
