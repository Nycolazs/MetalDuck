# Changelog

All notable changes to the MetalDuck project will be documented in this file.

## [1.3.3] - 2026-12-23

A new interface that is easier for everyone, not only for people who know what every setting does, and cleaner frame generation: large moving objects stay whole, scene cuts are clean, and the picture no longer freezes for a few seconds.

### New interface
- **Everything in one window.** The whole app is redesigned with Liquid Glass. Every setting is on one page in three groups: Source, Frame generation, and Scaling. The top shows in plain words what will happen, such as "30 → 120 frames a second", next to one big Start button.
- **Monitor, Guide, and Settings open inside the window.** The Monitor explains the numbers in plain words: whether it runs smoothly, how each moment is made, and what is slowing things down.
- **Light and dark appearance**, animated icons, and support for Reduce Motion and Reduce Transparency. On macOS 15 the glass is drawn by the app itself.
- The `+` button saves your current settings as a profile. It used to save the preset you started from.

### Better frame generation
- **Large moving objects stay whole.** On macOS 26, Apple's interpolation network, running on the Neural Engine, now guides the frames in between. People crossing the screen no longer come out with torn legs or holes. On 3D test scenes the average error fell from 9.1 to 5.4. Keep Artifact guard on Balanced or Strong to use it; Off turns it off.
- **Clean scene cuts.** Cuts are found when the video fills only part of the screen, and fast camera moves are no longer mistaken for cuts, which froze fast scenes at the video's own frame rate.
- **No more double images.** Two frames are never mixed together while the motion is still being worked out, and nothing is built across a pause.
- **Keeps up on a busy Mac.** Motion analysis adapts to how busy the GPU is.

### Fixed
- **The picture froze for about four seconds, some 15 seconds into a full-screen film.** macOS was changing the display's brightness range. MetalDuck now keeps it steady.
- **The screen stayed frozen after Stop.** The picture now disappears at once.
- **Switching desktops.** The picture steps aside when you leave the video and comes back when you return. It used to cover the other desktop or pull you back.
- Relaunch no longer hangs, and the standard shortcuts (⌘Q, ⌘W, ⌘H, copy and paste) work.

### Lossless FG
- A second engine: LSFG 3.1 from your own copy of Lossless Scaling, running on Metal. Choose it under Engine; it needs your `Lossless.dll`. Contributed by [kwanLeeFrmVi](https://github.com/kwanLeeFrmVi).

### Known limits
- Two people passing right in front of each other can merge for a moment, and very fast arms and legs can look soft.
- A video in a window on a crowded desktop runs at about 100 fps at 4× on an M1 Pro. Full screen holds 120.

## [1.3.2] - 2026-11-21

Bug fixes for frame generation on full-screen video, found while watching films, trailers and anime with the Anime profile (30 fps capture, 4x, 120 Hz).

### Fixed
- **Lag and input delay.** Frames are now drawn on a render thread of their own, paced by `CAMetalDisplayLink`, so the main thread can no longer hold up the picture. The overlay stays hidden until the first frame is drawn, which fixes the black screen on Start and after Stop.
- **Uneven motion on browser video.** Browsers repaint more often than the video changes (Firefox sent over 60 frames a second for a 24 fps trailer). Repeated pictures are now skipped, frames are placed on the video's steady beat, and the capture rate is applied on average, so 24 fps video stays evenly spaced.
- **Mismatched frames at scene cuts.** Pairs of frames with nothing in common (cuts, flashes, jumps) are detected from the motion search and no frames are built between them. Flow is never borrowed across a cut.
- **See-through copies of fast objects.** Vision's flow barely sees an object crossing a still background. A block search on the GPU now follows moves up to about 320 px between frames, and uses them only where Vision is clearly wrong.
- **Halos and ghost edges around people and other large moving objects, at any speed.** In-between frames now carry the motion of both captures to the moment being built (splatting), so each spot knows which capture sees it. Background a person has just uncovered is no longer dragged along with them. On a test with a large walking figure the figure area improved by 2.5 to 3 dB, and real footage improved in all 18 tests. Cost: about 0.4 ms of GPU per in-between frame.
- **Block-shaped tears next to fast objects.** The check that lets a pixel use a nearby block's motion is stricter, and a block's motion no longer replaces the main motion unless that clearly fits better.
- **Tears and doubling in fast action and anime.** New Artifact guard setting (Off, Balanced, Strong) in the Frame Generation panel. For each pair, the GPU measures how much of the picture no known motion fits, and draws the hard pairs closer to the nearest real frame. Normal footage is not affected. Balanced is the default; Profiles saved earlier load with it on.

### Interface
- The Frame Generation panel has the Artifact guard row. The two columns of the control panel keep their own height, so the group titles no longer drift.
- The Monitor log records the artifact guard level, how hard each pair was, and how far it was calmed.

## [1.3.1] - 2026-11-20

### Interface
- The Monitor is now a page inside the main window instead of a separate sheet. Click Monitor in the sidebar, then click it again or press Esc to return. It only updates while it is showing.
- New silver duck app icon, and a redesigned installer disk image with a dark window, a background, a volume icon and a fixed layout.
- Opening the sidebar slides it on Core Animation: the layout is computed once and the layers move, so it no longer re-lays out the window on every frame. The header and the page are pushed aside, never covered.
- Switches rebuilt with layers: the knob slides on a spring and stretches while pressed. The segmented control pill, sidebar selection and entrance animations moved to Core Animation too.
- Clicks on controls no longer start a window drag.

### Performance
- Opening and closing the sidebar costs about 160-180 ms of main-thread time for three cycles, down from about 1,000 ms.
- Picking a profile reuses the sidebar rows instead of rebuilding them. Slider drags no longer re-apply every control, and capture reconfiguration runs one at a time with the latest values.
- The overlay render loop pauses while nothing is running instead of drawing at up to 120 fps.
- The Monitor's event log no longer loads the spell checker on first open, which caused a 66 ms hitch.

### Release tooling
- `scripts/create_release.sh` takes the version from `VERSION` (default 1.3.1) and writes it into the app, the disk image name, and the installer background.
- `scripts/generate_brand_assets.swift` regenerates the icon and the installer backgrounds from `Designs/MetalDuck_Logo_Silver.png`. `DMG_THEME=light` builds the light installer.

## [1.3] - 2026-10-22

### Frame generation
- Rewrote interpolation around Vision optical flow revision 1. Vectors are in pixels and a pair is ready in about 20 ms, so the frame on screen is built from the pair it sits between.
- Output follows capture timestamps and trails the source by about one capture interval. 24 fps video stays evenly spaced under a 30 fps capture cap.
- One compute kernel, `flowInterpolate`, warps both captures and rejects vectors that do not survive a round trip through the opposite field.
- The configured capture rate and queue depth are applied to the ScreenCaptureKit stream.

### Interface
- Rebuilt the control panel, added the in-app guide, the menu-bar controls, and the activity monitor.

### Removed
- The per-capture motion estimator. Nothing in the pipeline read its result.
- The Core Graphics capture fallback. MetalDuck requires macOS 15, where ScreenCaptureKit is always available.
- The unused hook for game-provided depth and motion textures.

## [1.2.0] - 2026-03-17

This release marks a major milestone in MetalDuck's evolution, focusing on **high-performance Frame Generation algorithms**, professional branding, and a refined installation experience.

### 🚀 Frame Generation & Core Engine
- **Optical Flow Optimization**: Upgraded to `.high` accuracy in Vision flow requests, significantly improving motion vector estimation for complex scenes.
- **Improved Resolution**: Increased flow computation resolution to 1280px (previously 640px) to better capture large displacements in low-framerate content like 24fps anime.
- **Seamless Interpolation**: Refined `flowWarp` and `flowCompose` shaders to reduce "ghosting" and artifacts during fast-moving sequences.
- **MetalFX Synergy**: Optimized the pipeline for deeper integration with MetalFX spatial upscaling, ensuring a stable and flicker-free presentation.

### ✨ Added
- **New Branding**: Complete refresh of the application logo and iconography (V4 design).
- **Profile Management System**: Create, rename, duplicate, and delete custom configuration profiles.
- **Global Shortcuts**: Support for global keyboard shortcuts to toggle scaling (`CMD+S` by default).
- **Professional DMG**: Standard macOS DMG installer layout for a native distribution feel.

### 🛠 Fixed
- **UI Stability**: Resolved issues with section overlaps and inconsistent layout behavior.
- **Build Process**: Streamlined the `create_release.sh` script to produce clean, versioned DMG files.
- **Redundant UI**: Removed legacy sections to focus on core performance controls.

### 🧹 Improved
- **Installer Layout**: Perfected icon alignment and window bounds for the DMG installer.
- **Documentation**: Overhauled `README.md` for better clarity and professional appeal.

---

*For more details on specific features, refer to the documentation in `docs/`.*
