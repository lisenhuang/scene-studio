#!/bin/bash
set -euo pipefail
commit=7078edda5a63a43c9af6234ef561e46ad71319db
runtime="$HOME/Library/Application Support/SceneStudio"
mkdir -p "$runtime"
brew install molten-vk vulkan-loader ffmpeg
if ! xcrun -f metal >/dev/null 2>&1; then xcodebuild -downloadComponent MetalToolchain; fi
if [[ ! -d "$runtime/perf-gs/.git" ]]; then
    git clone https://github.com/electronicarts/perf-gs.git "$runtime/perf-gs"
fi
if [[ "$(git -C "$runtime/perf-gs" rev-parse HEAD)" != "$commit" ]]; then
    git -C "$runtime/perf-gs" fetch origin "$commit"
    git -C "$runtime/perf-gs" checkout --detach "$commit"
fi
if [[ ! -x "$runtime/venv/bin/python" ]]; then
    if ! command -v python3.12 >/dev/null; then brew install python@3.12; fi
    python3.12 -m venv "$runtime/venv"
fi
"$runtime/venv/bin/python" -m pip install -e "$runtime/perf-gs" pycolmap==4.2.1 pillow-heif==1.9.0
