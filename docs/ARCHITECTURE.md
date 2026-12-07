# Architecture & Signal Model

This document describes how **Okusan CRT Dynamics** splits temporal beam-current estimation and final CRT phosphor synthesis across its two shader passes, covering the clean RGB pass (`okusan-crt-display`), the 1990s Heisei RCA composite TV pass (`okusan-crt-heisei-display`), and the NTSC RF pass (`okusan-crt-rf-display`).

## Pass 0 — Beam Load Estimator (`okusan-crt-beamload`)

Rendered into a `32x32` floating-point framebuffer (`float_framebuffer0 = "true"`), Pass 0 estimates whole-screen beam current so Pass 1 can react to high-voltage sag without scanning dozens of pixels per viewport fragment.

1. **Grid Sampling (`sampleBeamCurrent`)**: Evaluates a uniform `8x8` grid (64 points) across the active picture area of both the current source frame (`OrigTexture` / `Original`) and the immediately preceding source frame (`PrevTexture` / `OriginalHistory1`).
2. **Power Proxy**: Each sample is converted to approximate linear RGB using `pow(max(rgb, 1e-6), SRC_GAMMA)` (`SRC_GAMMA = 2.25`), projected onto Rec.601 luminance (`LUMA_WEIGHTS = vec3(0.299, 0.587, 0.114)`), and **squared** (`luma * luma`) so bright flashes outweigh midtones similarly to actual CRT beam current demand.
3. **Capacitive Damping**: Frame load is averaged and smoothed with an asymmetric RC-style step (`mix(loadPrev, loadNow, HV_CAP_BLEND)`, `HV_CAP_BLEND = 0.58`), writing `(dampedLoad, loadNow, 0.0, 1.0)`.

Because GLSL backends frequently pad source textures to power-of-two dimensions, `sampleBeamCurrent` scales normalized grid UVs by `inputSz / max(texSz, 1.0)` before sampling.

---

## Pass 1A — Interlaced RGB CRT Display (`okusan-crt-display`)

Rendered at full viewport resolution, Pass 1 reconstructs the tube face and electron-beam raster in linear light before final gamma encoding:

### 1. Tube Curvature & Bezel SDF (`roundedBezelDistance`)
- Normalized face coordinates `[-1, 1]` undergo barrel warping (`vec2(0.083, 0.110) * OKUSAN_CURVATURE`) with subtle scale compensation (`1.0 + 0.015 * OKUSAN_CURVATURE`).
- `roundedBezelDistance` evaluates a signed distance box (`vec2(0.924, 0.906)`) with corner radius `0.074`. Pixels outside `edgeDistance > 0.07` return early with shaded bezel glass, while the transition region produces both an interior aperture mask and a specular bezel lip (`exp(-abs(edgeDistance - 0.023) * 75.0)`).

### 2. Flyback HV Bloom (`loadExcess`)
- Reads Pass 0's `dampedLoad` and applies a knee at `BEAM_LOAD_KNEE = 0.14`:
  ```glsl
  float loadExcess = max(beamLoad - BEAM_LOAD_KNEE, 0.0) * OKUSAN_HV_BLOOM;
  float hvBloom = 1.0 + HV_SAG_EXPANSION * loadExcess; // HV_SAG_EXPANSION = 0.015
  ```
- Dividing curved screen coordinates by `vec2(0.94, 0.90) * hvBloom` expands the active raster outward under heavy screen load, reproducing anode voltage sag on consumer flyback transformers.

### 3. Horizontal RGB Electron Beam & Convergence (`sampleHorizontalBeam`)
- `sampleHorizontalBeam` filters 5 horizontal source texels (`i = -2..2`) using a crisp Gaussian beam profile (`BEAM_SIGMA_X = 0.55` texels).
- Subtle per-gun convergence offsets (`GUN_CONVERGENCE = vec3(-0.13, 0.0, 0.16)` texels for R, G, B) add realistic analog gun misalignment along sharp vertical transitions without softening flat fills.

### 4. Scanline Synthesis (`synthesizeScanlines`)
- **Interlaced mode (`OKUSAN_INTERLACED > 0.5`)**:
  - Maps the vertical raster span onto `NTSC_VISIBLE_LINES = 480.0` visible lines (525 total lines minus 45 vertical blanking lines).
  - `fieldParity = mod(float(FrameCount), 2.0)` switches active lines between even and odd fields every frame.
  - Beam width expands mildly with local peak luminance and `loadExcess` (`0.48 + 0.12 * sqrt(peakLum) + 0.03 * loadExcess`), blending the current field with `0.55 * residualLight` from the alternate field and tapering smoothly via `dFdy(tvLine)` when output scale is small.
- **Progressive mode (`OKUSAN_INTERLACED <= 0.5`)**:
  - Models crisp 240p scanlines across adjacent source rows with brightness-dependent beam spot widths (`mix(0.24, 0.42, sqrt(maxChannel))`).

### 5. P22 Persistence & Glass Halation (`applyGlassHalation`)
- **Phosphor Decay**:
  - Compares `PrevTexture` / `OriginalHistory1` against the current un-interlaced sample and adds falling-edge persistence biased toward P22 green/cyan phosphors (`P22_DECAY = vec3(0.055, 0.11, 0.075)`).
- **Glass Scatter Halation**:
  - Samples 4 axial neighbors `(±2.6, 0)` and `(0, ±1.65)` in squared linear intensity, scaled by `0.044 + 0.036 * loadExcess` so bright scenes also lift internal glass scatter.

### 6. Viewport-Scaled Slot Mask & Output (`applyPhosphorMask`)
- `applyPhosphorMask` computes a physical pixel pitch clamped to `[3.0, 6.0]` screen pixels based on `viewWidth / (srcWidth * 1.35)` (matching fine HiDPI tube slot density while keeping non-HiDPI windows smooth), staggering R/G/B phosphor slots on alternating mask rows with subtle vertical row gaps.
- Mask contrast fades smoothly between `360px` and `750px` viewport widths to keep small windows legible.
- Final light undergoes corner vignetting, light 60 Hz hum (`0.003`), `DISPLAY_INV_GAMMA = 1.0 / 2.2` display gamma encoding, faint tube noise (`0.008`), bezel clipping, and subtle top-left glass reflection.

---

## Pass 1B — Loose NTSC RF CRT Display (`okusan-crt-rf-display`)

`okusan-crt-rf` reuses Pass 0 (`okusan-crt-beamload`) and the scanline/persistence/halation/mask stages identically, replacing the clean 5-tap RGB horizontal sampler with `sampleRfScanline`:

1. **Cable Echoes & AGC Washout**: Adds delayed impedance-mismatch reflections (`RF_GHOST_NEAR_TAP = -5.0` at `+0.12`, `RF_GHOST_FAR_TAP = -10.0` at `-0.04`) and weak-RF contrast/chroma washout in YIQ without rotating base hues.
2. **3.58 MHz Subcarrier Modulation & Waveform Noise (`sampleRfWaveformNoise`)**: Modulates YIQ onto a `2*pi/3` rad/texel subcarrier (`SUBCARRIER_RAD_PER_TEXEL`), then injects 1D scanline-independent noise composed of three summed band-limited 1D waves (`0.85x`, `1.35x`, `1.95x` texel rates) plus IF detector impulse spikes generated by sin-free hashes (`hash13`). Horizontal sync micro-flutter (`RF_SYNC_FLUTTER = 0.30`) slightly perturbs scanline phase.
3. **6-Tap Orthogonal Demodulation**: Integrates across one full subcarrier cycle (`6` taps at `0.5` px = `60°` increments). Flat areas cancel cross-terms cleanly, while sharp white dots/text alias into realistic cross-color, chroma transitions create dot crawl, and RF waveform noise splits into full-bandwidth luma static plus narrower chroma bandpass speckle (`RF_CHROMA_NOISE_PASSBAND = 0.45`).

---

## Pass 1C — Heisei-Era RCA Composite TV (`okusan-crt-heisei-display`)

`okusan-crt-heisei` models a 1990s Japanese living-room CRT television driven via RCA baseband composite video:

1. **Clean Baseband Composite Demodulation (`sampleHeiseiCompositeScanline`)**: Runs the same 6-tap full-cycle 3.58 MHz NTSC Y/I/Q orthogonal modulation and demodulation without RF antenna noise, 300-ohm cable reflection ghosts, sync flutter, or weak-RF black lift — yielding natural composite chroma bleed, dot crawl, and fine-detail cross-color controlled by `OKUSAN_COMPOSITE_BLEED`.
2. **1990s Tube Optics**: Tighter gun convergence (`HEISEI_GUN_CONVERGENCE = vec3(-0.07, 0.0, 0.09)`), stiffer HV regulation (`HEISEI_HV_SAG_EXPANSION = 0.011`), flatter dark-tinted glass (`0.72x` curvature, `vec3(0.008, 0.011, 0.014)`), reduced halation (`applyHeiseiGlassHalation`), and cooler Japanese TV white balance (`HEISEI_WHITE_BALANCE = vec3(0.97, 0.99, 1.02)`).
3. **Hardware-Injected Yellow-Green 「ビデオ」 OSD (`compositeHeiseiVideoOsd`)**:
   - Decodes a crisp nearest-neighbor `44×14` angular bitmap ROM (22-bit hi/lo row words in Slang; exact IEEE-754 power-of-two float shifts in GLSL `#version 120` with zero bitwise ops or `exp2` rounding).
   - Positioned in normalized CRT raster coordinates (`signal * 0.5 + 0.5`, spanning `x = 0.060..0.224`, `y = 0.066..0.137`) so glyph proportions remain consistent across `240p`, `224p`, `480i`, and high-resolution RetroArch cores.
   - Blanks underlying video behind the glyphs + 1-dot outline (`mix(1.0, 0.20, blankAmt)`), injects warm chartreuse yellow-green (`vec3(0.35, 1.00, 0.006)`) modulated by the live CRT scanline profile (with `dFdy` evaluated in uniform control flow before per-pixel bounds rejection), and passes through the phosphor slot mask and HDR10 ABL stage just like a real CRT gun-driven OSD.

---

## Modular Slang Includes & Native HDR10 Pipeline (`*-hdr`)

Shared CRT, RF, Heisei, and HDR10 functions are factored into `shaders/include/` so SDR and HDR passes share identical signal, geometry, and beam math without cross-coupling RF and Heisei paths:

- `shaders/include/okusan-crt-common.inc`: `CrtTubeGeometry` / `computeCrtTubeGeometry` (barrel warp, bezel SDF, HV-sagged raster, glass reflection), 5-tap horizontal RGB beam, shared NTSC Y/I/Q & edge-convergence helpers, 480i/240p scanlines, configurable 4-tap glass halation (`applyGlassHalationCustom`), viewport-scaled slot mask, tube dither, and SDR finalization (`finalizeSdrCrt`).
- `shaders/include/okusan-crt-rf.inc`: Coaxial echo reflections, sin-free 1D band-limited Gaussian + impulse RF waveform noise, horizontal sync jitter (`applyRfHorizontalJitter`), and 6-tap orthogonal RF demodulation (depends only on `okusan-crt-common.inc`).
- `shaders/include/okusan-crt-heisei.inc`: Clean baseband composite Y/I/Q scanline sampling, dark-tinted halation, and the normalized-space `44×14` angular 「ビデオ」 OSD overlay (depends only on `okusan-crt-common.inc`).
- `shaders/include/okusan-hdr10.inc`: Physical ABL peak regulation, soft knee limiter, Rec.709 / Expanded-709 -> Rec.2020 color matrices, and ST.2084 PQ encoding (depends only on `okusan-crt-common.inc`).

### Directory Layout

```text
Okusan-CRT-Dynamics/
├── okusan-crt-{rgb,heisei,rf}.slangp          # Slang SDR presets (Metal / Vulkan / D3D11/12)
├── okusan-crt-{rgb,heisei,rf}-hdr.slangp      # Slang native HDR10 presets (Vulkan / D3D11/12)
├── okusan-crt-{rgb,heisei,rf}.glslp           # GLSL #version 120 presets (OpenGL gl / glcore)
├── shaders/
│   ├── include/
│   │   ├── okusan-crt-common.inc              # Shared geometry, beam, YIQ, scanlines, halation, mask
│   │   ├── okusan-crt-rf.inc                  # VHF RF noise, ghosts, jitter, and demodulation
│   │   ├── okusan-crt-heisei.inc              # Baseband RCA composite + 44×14 「ビデオ」 OSD
│   │   └── okusan-hdr10.inc                   # ABL peak boost, Rec.2020 matrices, ST.2084 PQ
│   ├── okusan-crt-beamload.{slang,glsl}       # Pass 0: 32×32 float beam-load estimator
│   ├── okusan-crt-display{,-hdr}.slang        # Pass 1A: RGB CRT (Slang SDR / HDR10)
│   ├── okusan-crt-rf-display{,-hdr}.slang     # Pass 1B: VHF RF CRT (Slang SDR / HDR10)
│   ├── okusan-crt-heisei-display{,-hdr}.slang # Pass 1C: Heisei TV (Slang SDR / HDR10)
│   └── okusan-crt-{display,rf-display,heisei-display}.glsl # Self-contained GLSL 120 Pass 1 shaders
└── docs/
    ├── README.ja.md                           # Japanese documentation
    ├── ARCHITECTURE.md                        # This document
    └── preview{,-heisei,-rf}.jpg              # Reference preview screenshots
```

### HDR10 Output (`okusan-crt-display-hdr.slang` / `okusan-crt-heisei-display-hdr.slang` / `okusan-crt-rf-display-hdr.slang`)
1. **Direct HDR10 Swapchain Signaling**: Declares `#pragma format A2B10G10R10_UNORM_PACK32` so RetroArch passes the shader's ST.2084 PQ Rec.2020 output directly when **Video → HDR** is enabled.
2. **Physical ABL Peak Boost (`okusanComputeHdrFactor` / `okusanFinalizeHdr10`)**:
   - Computes headroom `clamp(MaxNits / PaperWhiteNits, 1.0, 4.0)` and drives dark/mid scenes with high highlight headroom (`1.0 + 0.92 * hdrFactor`), while heavy Pass 0 `beamLoad` flashes droop smoothly (`1.0 + 0.16 * hdrFactor`) like a real flyback Automatic Beam Limiter.
   - Modulates peak drive cleanly above shadow/midtones (`smoothstep(0.05, 0.60, lum)`) so black levels remain identical to SDR, and rolls highlights cleanly below `MaxNits` via `okusanHdrSoftLimit`.
   - Deepens slot mask shadow valleys (`0.72 -> 0.54`) while boosting phosphor centers (`0.45 -> 0.72`) to compensate for aperture mask light loss.
3. **PQ Encoding**: Transforms calibrated linear light + bezel glass into Rec.2020, scales by `OKUSAN_HDR_PAPER_WHITE / 10000.0`, and encodes via `LinearToST2084`.
