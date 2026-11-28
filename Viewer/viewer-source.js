import { Viewer, RenderMode, SceneFormat, SceneRevealMode } from "@mkkellogg/gaussian-splats-3d";

const message = document.querySelector("#message");
const notify = data => window.webkit?.messageHandlers?.scene?.postMessage(data);
function fail(reason) {
    const text = reason?.message || String(reason);
    message.textContent = text;
    notify({ error: text });
}
window.addEventListener("error", event => fail(event.error || event.message));
window.addEventListener("unhandledrejection", event => fail(event.reason));

async function open() {
    const report = await (await fetch("scene.json")).json();
    const initial = report.camera;
    const viewer = new Viewer({
        rootElement: document.querySelector("#scene"), cameraUp: initial.up,
        initialCameraPosition: initial.eye, initialCameraLookAt: initial.target,
        sharedMemoryForWorkers: false, gpuAcceleratedSort: false,
        sphericalHarmonicsDegree: 2, renderMode: RenderMode.OnChange,
        ignoreDevicePixelRatio: true, sceneRevealMode: SceneRevealMode.Instant
    });
    await viewer.addSplatScene("scene.ply", {format: SceneFormat.Ply, showLoadingUI: false, splatAlphaRemovalThreshold: 1});
    function reset() {
        viewer.camera.fov = initial.fov;
        viewer.camera.up.fromArray(initial.up);
        viewer.camera.position.fromArray(initial.eye);
        viewer.controls.target.fromArray(initial.target);
        viewer.controls.update();
        viewer.camera.updateProjectionMatrix();
        viewer.forceRenderNextFrame();
    }
    window.resetView = reset;
    reset();
    viewer.start();
    function waitForRender() {
        const drawn = viewer.splatMesh.geometry.instanceCount;
        if (drawn > 0 && Number.isFinite(drawn) && viewer.renderer.info.render.calls > 0) {
            message.textContent = "";
            notify({ drawn, loaded: viewer.splatMesh.getSplatCount(), eye: viewer.camera.position.toArray() });
        } else {
            requestAnimationFrame(waitForRender);
        }
    }
    requestAnimationFrame(waitForRender);
}
open().catch(fail);
