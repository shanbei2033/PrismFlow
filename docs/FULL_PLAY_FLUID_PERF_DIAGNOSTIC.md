# Full Play Fluid Performance Diagnostic

## Result

The Full Play renderer had a repeatable CPU-work hotspot in `PrismOrganicFieldRaster`: for every output pixel and frame it evaluated three 3D value-noise fields, even though the broad field's spatial coordinates stay fixed and its time layer changes only when `floor(seconds * 0.16)` changes. The portrait raster is 72 × 104 (7,488 pixels); the landscape raster is 104 × 72. The renderer now caches the broad field's two spatial interpolation planes and only blends them per frame, leaving two per-pixel noise evaluations. The cached plane is rebuilt at most once per 6.25 seconds of animation time.

`PrismOrganicFieldRasterTest.cachedBroadNoiseMatchesBaselineAcrossTimeLayerBoundary` checks baseline pixel checksums at 0, 6.24, 6.25, and 6.292 seconds, including both sides of the cache boundary. The output is unchanged for those fixtures. This is a code-level optimization and pixel-regression result, not a device performance pass: no post-change device or emulator timing was collected.

## Existing Capture

Evidence: `C:\Users\Admin\AppData\Local\Temp\PrismFlow-v11-fixed-gfxinfo.txt`.

The capture reports 2,319 total frames and 1,162 janky frames (50.11%); UI frame percentiles are 16/17/18/18 ms (P50/P90/P95/P99), while GPU percentiles are 11/16/16/16 ms. It reports 1,161 slow issue-draw-command frames, 1,162 missed frame deadlines, and zero missed-vsync events. This points to a rendering bottleneck, but the capture does not include a CPU/GPU trace that attributes the delay to this raster code.

The task summary identifies the run as Pixel_8_API_35 and reports an emulator performance warning. The supplied file itself does not identify the device or include that warning, and its 2,319/1,162 counts do not match the summary's approximate 206/102 sample. It also contains an OpenGL Skia pipeline and a Goldfish allocator diagnostic; neither alone proves the emulator caused the slow frames. Given the 16 ms GPU P90/P95 and the reported emulator warning, emulator overhead is a material confounder. Therefore these data cannot establish either a device-independent app regression or a performance pass.

## Reproduction After Device Release

Do not run this while the acceptance worker owns the emulator. After the device owner releases it and approves a run, compare the same `app-localtest.apk` on Pixel_8_API_35 and a physical Pixel 8. Keep the track/cover, theme, motion setting, display resolution, and refresh rate unchanged; record the actual display settings rather than changing them.

1. Launch the app and open Full Play. Wait 10 seconds for the opening transition to settle.
2. Capture a starting snapshot, leave Full Play foregrounded and unchanged for exactly 60 seconds, then capture an ending snapshot. Do not reset the emulator or clear gfxinfo between snapshots.
3. Save and compare the output, including frame totals, jank totals, histograms, and `framestats`. Use counter and histogram deltas between snapshots, not lifetime totals.
4. Repeat the same procedure on the other device with the same APK and settings. A materially worse emulator-only result supports an emulator limitation; similar results on both devices warrant an app trace before assigning cause.

Snapshot commands (read-only):

```powershell
$package = 'io.github.shanbei2033.prismwave.nativeapp.prismflowqa.localtest'
adb shell dumpsys gfxinfo $package
adb shell dumpsys gfxinfo $package framestats
```

## Build Artifact

- Build command: `D:\Android\tools\gradle-8.13\bin\gradle.bat -PprismflowPersonalArtwork=true :app:testDebugUnitTest :app:assembleLocaltest`
- Tests: 162 passed, 0 failed, 0 errors, 1 skipped.
- APK: `app/build/outputs/apk/localtest/app-localtest.apk`
- SHA-256: `133706081DB948395FE6EF52B8631BBCBC8A20A81DB030A5213D79D745BD2E80`
