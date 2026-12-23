# Measuring the performance

The client measures itself. **F3** shows the result on the screen, `/perf [file]` writes every frame into a table.

## 1. The overlay (F3)

All numbers are averages of the last 120 frames and the largest value among them, in milliseconds.

The line below the resolution names **what limits the frame rate** at the moment:

| | |
|---|---|
| `limit: gpu` | the render thread mostly waits for the gpu. Look at the passes, or lower the render scale (G) |
| `limit: refresh rate of the screen` | everything is fast enough, it waits for the screen |
| `limit: game thread` | the render thread waits for the next frame |
| `limit: render thread` | uploading meshes and recording commands take longest |

The graph shows the single frames: orange the time of the gpu, blue the rest. The white line is at 60 frames per second, or
at the average if that is slower. Single high bars are stutter, which averages hide.

**Passes of the gpu**

| name | what | renderer |
|---|---|---|
| shadow map | everything around the camera seen from the sun | rasterizer |
| blocks, sky | the visible chunks, creatures and the sky | rasterizer |
| water | | rasterizer |
| accel. structures | trees of new chunks and creatures, and the one over everything | path tracer |
| g-buffer | what every pixel sees, rasterized | path tracer |
| radiance cache | paths of 1 in 25 pixels, and averaging the entries | path tracer |
| direct light, indirect light | the rays of every pixel | path tracer |
| changes | samples of the last frame that are calculated again | path tracer |
| temporal, a-trous filter, composite | the denoiser, see [pathtracing.md](pathtracing.md) | path tracer |
| anti aliasing, hud | | both |

**Parts of the processor**

| thread | name | what |
|---|---|---|
| game | network | messages, moving the entities |
| | game | input, physics, particles |
| | meshing | turning changed chunks into triangles, at most 3 chunks per step |
| | scene | choosing what is visible, creatures, hud |
| render | wait screen | until there is an image to draw into |
| | wait game | until the game thread has a new frame |
| | upload | copying new chunks |
| | record | telling the gpu what to do |
| | wait gpu | until the last frame but one is finished, two may be on their way |
| | present | |

If the gpu is slow, the game thread makes several versions of a frame and only the last one is drawn. Its times are the sum of
all of them. Grey bars are waiting, not work.

## 2. The table

`/perf` writes one line per frame into `perf.csv` (or the file that is given), `/perf` again stops. `MC_PERF=file.csv` does so from
the start. This is the better way to compare two versions: stand at the same place, record some seconds with each, and compare
the medians. Any spreadsheet opens the file.

Turn `MC_VALIDATION` off, it costs a lot of time. A small window with a render scale of 100 % and a large one with 50 % show
whether the resolution is the problem.

To compare the **quality** of the path tracer: `MC_TIME=<seconds>` stops the sun, `/reference <paths per pixel> [bounces] <file.pfm>` calculates the exact
picture of a place and saves it, `/capture <file.pfm>` saves the normal one, `/tracing <part>` turns parts on and off. `compare_images.d` (its first lines say how to build it) prints the error between them.
Turn off the anti aliasing with `/aa` for that, it moves the picture by a part of a pixel.

## 3. How it works

- **Gpu**: two timestamps (`vkCmdWriteTimestamp`) around each pass. They are taken at the end of the pipeline, so the time of a pass
  begins when the one before has finished. The results are read when the frame is finished, so nothing waits for them. The overlay therefore shows the passes of a frame that is up to two frames old.
  Devices without timestamps show only the times of the processor.
- **Processor**: a clock that is read between the parts (`Stopwatch` in `perf.d`).
- To measure another pass, add it to `GpuPass` and `gpuNames` in `perf.d` and put `beginPass` and `endPass` around it in
  `renderer.d`. For the processor the same goes for `CpuPart`.

It measures all the time, not only while the overlay is visible. That costs a few reads of a clock per frame. The overlay itself is visible in
the times of `scene` and `hud`.

## 4. External tools

The overlay answers **which** pass is slow. **Why** it is slow (memory, waiting, which line of a shader) only a profiler of the
manufacturer can say:

| tool | for |
|---|---|
| [Radeon GPU Profiler](https://gpuopen.com/rgp/) | AMD. Everything that the gpu does in one frame, down to single instructions |
| [Radeon Raytracing Analyzer](https://github.com/GPUOpen-Tools/radeon_raytracing_analyzer) | AMD. Quality of the acceleration structures |
| [Nsight Graphics](https://developer.nvidia.com/nsight-graphics) | the counterpart of NVIDIA |
| [RenderDoc](https://renderdoc.org) | finding **errors** in the rasterizer, not for speed. It [cannot look into ray tracing](https://renderdoc.org/docs/behind_scenes/raytracing.html) |
| `perf record -g bin/client`, then `perf report` | which functions of the processor are slow |

With an AMD card and the Mesa driver nothing has to be built in, the driver
[writes the file itself](https://docs.mesa3d.org/envvars.html) (to `/tmp`):

    MESA_VK_TRACE=rgp MESA_VK_TRACE_FRAME=600 MC_RENDERER=pathtrace bin/client
    MESA_VK_TRACE=rra MESA_VK_TRACE_FRAME=600 MC_RENDERER=pathtrace bin/client

While it records, the card runs at a fixed high clock, so the times differ a bit from normal playing.

**Recommendation**: begin with F3. Take an external tool when it is known which pass is worth it.
