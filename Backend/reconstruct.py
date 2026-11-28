"""Local photo/video -> COLMAP -> EA PERF-GS job for Scene Studio."""
import argparse
from contextlib import contextmanager
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import time
import traceback

START = time.perf_counter()
MOVIES = {".mov", ".mp4", ".m4v"}
DETAILS = {"Preview": (1000, 350_000), "Detailed": (3000, 1_000_000)}


def write_json(path, value):
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(value, indent=2, allow_nan=False))
    temp.replace(path)


class Job:
    def __init__(self, folder):
        self.folder = folder
        self.times = {}

    def status(self, stage, detail=""):
        write_json(self.folder / "status.json", {"stage": stage, "detail": detail})

    @contextmanager
    def stage(self, name):
        self.status(name)
        start = time.perf_counter()
        try:
            yield
        finally:
            self.times[name] = round(time.perf_counter() - start, 3)


def prepare(files, dest, movie):
    from PIL import Image, ImageOps
    from pillow_heif import register_heif_opener
    register_heif_opener()
    if movie:
        info = subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                                       "-of", "default=nw=1:nk=1", str(files[0])], text=True)
        duration = float(info)
        if not math.isfinite(duration) or duration <= 0:
            raise ValueError("The movie has no readable duration.")
        fps = min(3.0, 160 / duration)
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-i", str(files[0]),
                        "-map", "0:v:0", "-vf", f"fps={fps:.8f},scale=1600:1600:force_original_aspect_ratio=decrease:force_divisible_by=2",
                        "-frames:v", "160", "-q:v", "2", str(dest / "%06d.jpg")], check=True)
    else:
        for n, path in enumerate(files, start=1):
            try:
                with Image.open(path) as original:
                    image = ImageOps.exif_transpose(original)
                    exif = image.getexif()
                    image.thumbnail((1600, 1600), Image.Resampling.LANCZOS)
                    image.convert("RGB").save(dest / f"{n:06}.jpg", quality=94, exif=exif)
            except Exception as error:
                raise ValueError(f"Could not read {path.name}: {error}") from error
    count = len(list(dest.glob("*.jpg")))
    if count < 3:
        raise ValueError("Use at least three overlapping photos, or a longer clip taken while moving.")
    return count


def align(job, images, count, movie):
    import pycolmap as col
    database = job.folder / "features.db"
    models = job.folder / "models"
    scene = job.folder / "dataset"
    models.mkdir()
    with job.stage("Matching features"):
        extraction = col.FeatureExtractionOptions(num_threads=4, max_image_size=1600)
        col.extract_features(database, images, camera_mode=col.CameraMode.SINGLE if movie else col.CameraMode.AUTO,
                             extraction_options=extraction, device=col.Device.cpu)
        match = col.match_sequential if movie else col.match_exhaustive
        match(database, matching_options=col.FeatureMatchingOptions(num_threads=4), device=col.Device.cpu)
    with job.stage("Aligning cameras"):
        opts = col.IncrementalPipelineOptions(min_model_size=min(10, count), num_threads=4, random_seed=42)
        results = col.incremental_mapping(database, images, models, options=opts)
        if not results:
            raise ValueError("Unable to align these views. Add overlapping photos taken from different positions around the same subject.")
        key, model = max(results.items(), key=lambda pair: pair[1].num_reg_images())
        if model.num_reg_images() < 3 or model.num_points3D() < 4:
            raise ValueError("Too little shared detail to reconstruct a scene. Try more sharp, overlapping views.")
        col.undistort_images(scene, models / str(key), images, num_threads=4)
        sparse = scene / "sparse"
        if (sparse / "cameras.bin").exists():
            (sparse / "0").mkdir()
            for file in sparse.glob("*.bin"):
                file.rename(sparse / "0" / file.name)
        camera_model = col.Reconstruction(sparse / "0")
    return scene, camera_model


def camera_view(model):
    import numpy as np
    ordered = sorted(model.images.values(), key=lambda img: img.name)
    image = ordered[len(ordered) // 2]
    pose = image.cam_from_world()
    camera = model.cameras[image.camera_id]
    rotation = pose.rotation.matrix()
    eye = image.projection_center()
    points = [model.points3D[p.point3D_id].xyz for p in image.points2D if p.has_point3D()]
    depths = (np.array(points) - eye) @ rotation[2]
    depth = float(np.median(depths[depths > 0]))
    return {"eye": eye.tolist(), "target": (eye + rotation[2] * depth).tolist(),
            "up": (-rotation[1]).tolist(), "fov": math.degrees(2 * math.atan(camera.height / (2 * camera.focal_length_y))),
            "reference": image.name}


def train(job, scene, quality):
    steps, capacity = DETAILS[quality]
    args = [sys.executable, "-u", "-m", "trainer.frontend.app", "--scene", str(scene), "--backend", "vulkan",
            "--preset", "balanced", "--iters", str(steps), "--max-splats", str(capacity), "--downsample", "2",
            "--eval", "0", "--no-evaluation", "--no-viewer", "--save-ply", "--log-every", "100",
            "--run-name", "scene"]
    with job.stage("Training Gaussian splats"):
        with (job.folder / "training.log").open("w") as log:
            proc = subprocess.Popen(args, cwd=job.folder, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, errors="replace")
            for line in proc.stdout:
                log.write(line)
                log.flush()
                if "iter" in line.lower() and len(line.strip()) < 300:
                    job.status("Training Gaussian splats", line.strip())
            if proc.wait():
                raise RuntimeError("PERF-GS training failed. See training.log in the project folder.")
    return job.folder / "outputs" / "train" / "scene" / "output.ply"


def run(job, files, quality):
    import numpy as np
    from plyfile import PlyData
    movie = len(files) == 1 and files[0].suffix.lower() in MOVIES
    if not movie and any(path.suffix.lower() in MOVIES for path in files):
        raise ValueError("Select one video or a set of photos.")
    images = job.folder / "input-frames"
    images.mkdir()
    with job.stage("Extracting video frames" if movie else "Preparing photos"):
        count = prepare(files, images, movie)
    scene, model = align(job, images, count, movie)
    ply = train(job, scene, quality)
    with job.stage("Preparing viewer"):
        vertices = PlyData.read(ply)["vertex"].data
        if not len(vertices) or not np.isfinite(vertices["x"]).all():
            raise ValueError("PERF-GS produced an invalid scene.")
        splat_count = len(vertices)
        view = camera_view(model)
        ply.rename(job.folder / "scene.ply")
    report = {"formatVersion": 1, "mode": "video" if movie else "photos", "quality": quality,
              "steps": DETAILS[quality][0], "views": count, "aligned": model.num_reg_images(),
              "sparsePoints": model.num_points3D(), "splats": splat_count, "camera": view,
              "seconds": job.times, "totalSeconds": round(time.perf_counter() - START, 3)}
    write_json(job.folder / "scene.json", report)
    job.status("Ready")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--project", type=Path, required=True)
    parser.add_argument("--quality", choices=DETAILS, default="Preview")
    parser.add_argument("files", nargs="+", type=Path)
    args = parser.parse_args()
    # A separate process group lets the app cancel COLMAP, FFmpeg and GPU training together.
    if os.getpgrp() != os.getpid():
        os.setsid()
    args.project.mkdir(parents=True, exist_ok=True)
    job = Job(args.project.resolve())
    try:
        os.environ["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + os.environ.get("PATH", "")
        os.environ.setdefault("VK_ICD_FILENAMES", "/opt/homebrew/opt/molten-vk/etc/vulkan/icd.d/MoltenVK_icd.json")
        os.environ.setdefault("DYLD_FALLBACK_LIBRARY_PATH", "/opt/homebrew/lib:/usr/local/lib:/usr/lib")
        run(job, [p.resolve() for p in args.files], args.quality)
    except Exception as error:
        job.status("Failed", str(error))
        traceback.print_exc()
        sys.exit(1)
