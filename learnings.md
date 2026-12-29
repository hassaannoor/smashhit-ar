# Learnings

- **"SmashAR is no longer available" on the phone:** most likely the 7-day free Apple ID signature expiring. Re-sign `dist/SmashAR.ipa` with Sideloadly using the same Apple ID; no rebuild needed.
- **No iOS SDK on this Mac:** type-check against Mac Catalyst instead (`-target arm64-apple-ios15.0-macabi` plus the SDK's `System/iOSSupport` framework paths). It includes ARKit and UIKit. IPAs are built by GitHub Actions on push.
- **Swift type-checker timeouts:** long SIMD expressions with inline `.random(in:)` fail. Split them up and write `Float.random` explicitly.
- **Offscreen previews:** `SCNRenderer` snapshots did not advance physics or particles, and an offscreen `SCNView` barely ticked. Integrate the motion by hand, then snapshot.
- **HUD and audio can be tested without a phone:** build small Catalyst command-line programs that render the UIKit views to PNG, or run `SoundEngine` with the output muted.
- **Radial fade masks:** `drawRadialGradient` with `.destinationIn` leaves everything outside the radius untouched. Pass `.drawsAfterEndLocation`, or the corners stay visible.
- **Layered music:** all layers must have the same sample count and be started with one shared `AVAudioTime`, or they drift apart.
- **Music direction:** the first soundtrack (koto over chiptune) felt old and "vintage Japanese". The direction wanted is futuristic and spacey: supersaw pads, sidechain pumping, long reverbs, no traditional plucked instruments.
- **Mixing for a phone speaker:** it plays almost nothing below about 150 Hz. Check the energy per frequency band, and give kicks, bass and warning sounds enough content above 800 Hz.
- **Game-over sound:** an impact, power-down and distorted chord was "painful to hear". Use a short, clean, falling jingle: no noise, no distortion, moderate peak level.
- **`swiftc -typecheck` is not enough:** it misses errors such as overlapping access to an array element. Do a full compile (`-emit-object -wmo`) before pushing.
- **Obstacle shapes:** plain rectangular panes look bland, especially as the first thing a player sees. Build recognisable silhouettes from convex faceted pieces (`plate`, `starPoint`, `crystal`), and check the total shard count when a shape has many parts.
- **Glass shadows in SceneKit:** a material with `writesToDepthBuffer = false` never casts a shadow, even with `castsShadow = true`. Add an invisible child that writes depth but no colour (`colorBufferWriteMask = []`) with a high `renderingOrder`.
- **Play area:** never spawn behind the player; they may be sitting or lying in bed. Everything stays within 90 degrees of the direction faced at the start (`PlayArc`).
- **Proposal requirements come first:** the instructor checks the originally proposed features. Before removing or replacing something, check it is not one of them (all five proposed obstacle types, difficulty rising with score, shadows from balls and shards, vibration in time with sounds).
