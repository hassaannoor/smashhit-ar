# Learnings

- **"SmashAR is no longer available" on the phone:** most likely the 7-day free Apple ID signature expiring. Re-sign `dist/SmashAR.ipa` with Sideloadly using the same Apple ID; no rebuild needed.
- **No iOS SDK on this Mac:** type-check against Mac Catalyst instead (`-target arm64-apple-ios15.0-macabi` plus the SDK's `System/iOSSupport` framework paths). It includes ARKit and UIKit. IPAs are built by GitHub Actions on push.
- **Swift type-checker timeouts:** long SIMD expressions with inline `.random(in:)` fail. Split them up and write `Float.random` explicitly.
- **Offscreen previews:** `SCNRenderer` snapshots did not advance physics or particles, and an offscreen `SCNView` barely ticked. Integrate the motion by hand, then snapshot.
- **HUD and audio can be tested without a phone:** build small Catalyst command-line programs that render the UIKit views to PNG, or run `SoundEngine` with the output muted.
- **Radial fade masks:** `drawRadialGradient` with `.destinationIn` leaves everything outside the radius untouched. Pass `.drawsAfterEndLocation`, or the corners stay visible.
- **Layered music:** all layers must have the same sample count and be started with one shared `AVAudioTime`, or they drift apart.
