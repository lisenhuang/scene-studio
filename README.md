# Scene Studio for macOS

Scene Studio builds a locally viewable 3D Gaussian splat from overlapping photos or a video. The SwiftUI interface launches COLMAP for camera alignment and Electronic Arts’ PERF-GS for training on Apple Silicon. The embedded viewer supports orbit, pan and zoom.

![Scene Studio showing a reconstructed 3D view of the Château de Sceaux, with all 11 photos aligned](docs/images/scene-studio.png)

*The Château de Sceaux reconstructed from 11 photographs by Pierre Moulon. The screenshot shows the scene after orbiting in the app.* [Sample photographs](https://github.com/openMVG/ImageDataset_SceauxCastle)

## Use the app

1. Open **Scene Studio.app** and click **Choose photos…**. Select multiple JPG, HEIC, PNG, TIFF or WebP images in the file picker. For a movie, choose **Choose video…** and select a MOV, MP4 or M4V.
2. Start with **Preview** and click **Build 3D scene**. The app accepts three or more photos. The sample run used eleven. Move around a stationary subject and keep recognizable features in adjacent views. Additional coverage helps with sides you want to explore.
3. Drag in the viewer to orbit, scroll to zoom and right-drag to pan. **Reset view** returns to the estimated camera pose.
4. Click **Show project in Finder** to get the standard Gaussian PLY, camera metadata, stage timings, training log and aligned dataset. **Open saved scene…** reopens any project folder containing both `scene.json` and `scene.ply`.

The viewer places you at a registered camera looking into the captured scene. Areas outside the photographed views can have holes or blurry splats. A blank wall, reflections, a moving subject or photos taken by rotating in place can prevent reliable alignment.

## Processing

Photos are oriented and resized to a maximum edge of 1,600 pixels. Movies are decoded by FFmpeg and sampled across their full duration at up to three frames per second, capped at 160 frames. Both routes estimate camera poses from image pixels, perform bundle adjustment, undistort registered views and train PERF-GS. Unaligned images are excluded. The app reports how many aligned.

Preview uses the Balanced training algorithm with 1,000 steps and a 350,000-splat capacity. Detailed uses 3,000 steps and capacity for one million splats. Both train at half the undistorted image resolution and use all registered cameras. Input files are read only. Jobs have separate directories under `~/Library/Application Support/SceneStudio/Projects`. The viewer loads the PLY through a temporary server bound to loopback with a random URL. All reconstruction and viewing run on the Mac.

## Measured on the M3

Each row is one complete local Preview run on this 24 GB Mac. These measurements start when a reconstruction is launched. They exclude installation and time spent in the file picker. The last column ends when the embedded viewer reports a drawn splat frame. Each reconstruction estimates new camera poses.

| Input | Aligned | Splats | Build and export | First rendered view |
| --- | ---: | ---: | ---: | ---: |
| Five overlapping château photos selected in the Mac picker | 5/5 | 341,885 | 69.8 s | 73.0 s |
| Eleven overlapping château photos | 11/11 | 339,821 | 50.2 s | 53.3 s |
| 10.07-second iPhone 12 Pro RGB clip encoded as HEVC MOV | 30/30 frames | 325,365 | 105.4 s | 108.3 s |

The eleven-photo run spent 0.9 s preparing photos, 9.0 s matching features, 3.4 s aligning and undistorting, and 36.8 s starting PERF-GS, training and exporting. The GPU training loop itself took 34.3 s. In the video run, extracting frames took 0.85 s. Its moving broom and hand reconstructed poorly while the static floor and rug were recognizable. The five-photo test used the normal multi-select picker and Build button. Orbit navigation was checked against two different views in the app.

## Build

Tested with an Apple M3 and 24 GB unified memory. Requires Apple Silicon, macOS 15 or later, Xcode with Metal tools, Homebrew and Python 3.12. The setup script installs the Python packages and Homebrew dependencies. The built app uses this local runtime.

```sh
./Scripts/setup.sh
./Scripts/build.sh
open "../Scene Studio.app"
```

The app bundle can move independently of the source. Its runtime stays under `~/Library/Application Support/SceneStudio`. Rebuild the bundled viewer only when editing the JavaScript.

```sh
(cd Viewer && npm ci && npm run build)
./Scripts/build.sh
```

## Sources

- PERF-GS at the verified Apple Silicon revision [7078edd](https://github.com/electronicarts/perf-gs/tree/7078edda5a63a43c9af6234ef561e46ad71319db). Training uses Vulkan through MoltenVK on the M3.
- Alignment uses the [COLMAP Python bindings](https://github.com/colmap/colmap).
- The viewer bundles [GaussianSplats3D](https://github.com/mkkellogg/GaussianSplats3D) and [Three.js](https://github.com/mrdoob/three.js). Their license files are in Viewer and the app bundle.
- The Château de Sceaux sample photographs are by Pierre Moulon, 2012. [openMVG sample dataset](https://github.com/openMVG/ImageDataset_SceauxCastle).
- The video check uses the RGB frames of clip EM1-1270, iPhone 12 Pro, encoded to 15 fps HEVC in a MOV container. No depth or camera poses from the capture are supplied to the app. [Caryx AI dataset and attribution](https://huggingface.co/datasets/CaryxAI/everyday-manipulation-3d-raw).
