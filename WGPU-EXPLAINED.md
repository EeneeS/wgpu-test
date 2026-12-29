# WGPU From Zero: Understanding Your First Triangle

> A beginner-friendly walkthrough of this exact project, written for someone with good Rust knowledge and zero graphics background.

## Table of Contents

1. [The entire program in one sentence](#1-the-entire-program-in-one-sentence)
2. [Three mental shifts that make everything click](#2-three-mental-shifts-that-make-everything-click)
3. [The shape, position, and colors: `src/mesh.rs` + `src/shader.wgsl`](#3-the-shape-position-and-colors-srcmeshrs--srcshaderwgsl)
4. [The Rust plumbing, in the order it runs](#4-the-rust-plumbing-in-the-order-it-runs)
5. [`render_frame()` — what happens every single frame](#5-render_frame--what-happens-every-single-frame)
6. [Make it stick: 5 tiny experiments](#6-make-it-stick-5-tiny-experiments)

---

## 1. The entire program in one sentence

> "OS, open a window. GPU, here are 3 points with 3 colors. Draw a triangle connecting those 3 points, blending their colors across the middle. Put that image on the window. Repeat."

Everything else — all 300 lines — is either:

1. **Talking to the OS** to get a window and know when to draw.
2. **Finding the GPU** and setting up a connection to it.
3. **Describing your data layout** so the GPU knows how to read your Rust bytes.
4. **Recording drawing commands** and handing them to the GPU.

### The 4 crates in your `Cargo.toml`

| Crate | What it does | Analogy |
|---|---|---|
| `winit` | Creates an OS window and delivers events (key press, resize, close, "please redraw"). **Knows nothing about graphics.** | `stdin` / event loop for a GUI window |
| `wgpu` | Cross-platform API for talking to the GPU (wraps Vulkan on Linux, Metal on macOS, DX12 on Windows). | A graphics driver API |
| `bytemuck` | Safely reinterprets Rust structs as raw bytes (`&[u8]`) so we can copy them into GPU memory. | `unsafe` transmute, but checked at compile time |
| `pollster` | Runs an `async` function to completion by blocking the current thread. | A tiny 5-line `block_on` instead of pulling in Tokio |

---

## 2. Three mental shifts that make everything click

### Shift A: Two programs are running on two different chips

Your project contains **two separate programs written in two languages**:

- **Rust (`src/*.rs`)**: runs on the **CPU**, one instruction at a time (per thread). Its job is setup and command recording.
- **WGSL (`src/shader.wgsl`)**: a completely different language that runs **on the GPU**, executing **thousands of copies simultaneously in parallel**. The Rust code compiles this text and uploads it to the GPU.

They never "call" each other like normal functions. The CPU loads data into GPU memory and says "run the GPU program using that data."

### Shift B: The GPU does not know what a "triangle shape" is — it fills pixels between 3 points

To draw a 2D triangle, this exact sequence happens:

1. You supply **3 vertices** (corner points), each with a position and a color.
2. **Vertex shader (`vs_main`)** runs **3 times** — once per corner. Its only job: *"Where on screen does this corner go, and what extra data do I attach to it?"*
3. **The rasterizer** (fixed hardware inside the GPU — **you wrote zero code for this**) looks at the 3 screen positions and figures out **which pixels on the screen fall inside those 3 corners**. Then, for every pixel inside, it **interpolates** (blends) the extra data across the triangle.
   - **This is why your triangle is a red-green-blue gradient!** Nobody wrote gradient code. The corners are pure red, pure green, pure blue, and the hardware blends the `color` value for every pixel based on how close it is to each corner.
4. **Fragment shader (`fs_main`)** runs **once per pixel inside the triangle** (thousands of times!). Its job: *"Given the blended data for this one pixel, what RGBA color should this pixel be?"*

That's it. That pipeline — **vertex shader → rasterizer (interpolation) → fragment shader** — is 80% of graphics programming.

### Shift C: GPU drawing is *recorded*, not immediate

When Rust calls `draw_indexed(...)`, **nothing appears on screen.** It's not like `println!` or HTML canvas.

Instead, Rust **records a list of commands into a buffer** (like pushing items into a `Vec<GpuCommand>`), then says:

1. `queue.submit(...)` → "GPU, execute this recorded list."
2. `queue.present(...)` → "OS, show the finished image on the window."

The GPU works asynchronously — it executes those commands on its own time while your CPU moves on to recording the next frame.

---

## 3. The shape, position, and colors: `src/mesh.rs` + `src/shader.wgsl`

### Where the coordinates come from

Graphics uses a special coordinate space called **Normalized Device Coordinates (NDC)** for vertex positions:

```text
(-1, +1) -------- (0, +1) -------- (+1, +1)     <- top of window (y = +1)
   |                 |                 |
   |              (0, 0)              |          <- center of window
   |              center              |
(-1, -1) -------- (0, -1) -------- (+1, -1)     <- bottom of window (y = -1)
```

- **`(0, 0)` is the center of the window**, not the top-left.
- **`+Y` is UP** (opposite of normal pixel coordinates!).
- The visible area is always `x` in `-1.0..1.0` and `y` in `-1.0..1.0`, **regardless of window size or aspect ratio**. Anything outside gets cut off ("clipped").

Now look at your 3 vertices in `src/mesh.rs:29-42`:

```rust
Vertex { position: [0.0, 0.5, 0.0],   color: [1.0, 0.0, 0.0] }, // TOP center,    pure RED
Vertex { position: [-0.5, -0.5, 0.0], color: [0.0, 1.0, 0.0] }, // BOTTOM left,   pure GREEN
Vertex { position: [0.5, -0.5, 0.0],  color: [0.0, 0.0, 1.0] }, // BOTTOM right,  pure BLUE
```

- `x` goes from `-0.5` to `+0.5` out of `-1.0` to `+1.0` → **half the window's width**.
- `y` goes from `-0.5` to `+0.5` → **half the window's height**, centered.
- `z = 0.0` is depth. You have `depth_stencil: None` (no 3D depth buffer), so `z` does nothing here.
- `color` is `[red, green, blue]`, each from `0.0` to `1.0`. `[1.0, 0.0, 0.0]` = 100% red, 0% green, 0% blue.

**Those 3 positions are literally why a triangle of that exact size and orientation appears there.**

### Why `#[repr(C)]`, `Pod`, and `Vertex::desc()` exist

The GPU is a separate processor. You cannot pass a Rust reference to it. You must **copy raw bytes** into GPU memory, and then tell the GPU **which bytes mean what**.

In `src/mesh.rs`:

```rust
#[repr(C)]                                  // 1. Guarantees field order in memory, no reordering
#[derive(Copy, Clone, Debug, bytemuck::Pod, bytemuck::Zeroable)]
//            2. Pod = "Plain Old Data": no pointers, no padding bytes, safe to view as raw bytes
pub struct Vertex {
    position: [f32; 3], // 3 f32s = 12 bytes
    color: [f32; 3],    // 3 f32s = 12 bytes
}
```

A `Vertex` is exactly **24 bytes** laid out like this in memory:

```text
byte:   0        4        8        12       16       20       24
        |--- x ---|--- y ---|--- z ---|--- r ---|--- g ---|--- b ---|
        |<------- position ------>|<------- color ------>|
        ^                          ^
        offset 0                   offset 12
```

`Vertex::desc()` (`mesh.rs:9-26`) is just the **manual for reading those 24 bytes**:

- `array_stride: 24` → "each vertex is 24 bytes apart in the array."
- Attribute `shader_location: 0`, `offset: 0`, `format: Float32x3` → *"To fill `@location(0)`, read 3 floats starting at byte 0."*
- Attribute `shader_location: 1`, `offset: 12`, `format: Float32x3` → *"To fill `@location(1)`, read 3 floats starting at byte 12."*

Now open `src/shader.wgsl` and watch those numbers line up **by hand**:

```wgsl
struct VertexInput {
    @location(0) position: vec3<f32>,  // <- matches shader_location: 0 (position, 3 floats)
    @location(1) color: vec3<f32>,     // <- matches shader_location: 1 (color, 3 floats)
};
```

**`@location(N)` is the glue between Rust's byte offsets and WGSL's struct fields.** If you swap the offsets or locations, the shader reads position bytes as color and vice versa.

### What the two GPU functions actually do

`src/shader.wgsl`:

```wgsl
struct VertexOutput {
    @builtin(position) clip_position: vec4<f32>, // SPECIAL: screen position of this vertex
    @location(0) color: vec3<f32>,               // NORMAL: passed through & interpolated
};

@vertex
fn vs_main(model: VertexInput) -> VertexOutput {
    var out: VertexOutput;
    out.color = model.color;                          // forward the vertex's color unchanged
    out.clip_position = vec4<f32>(model.position, 1.0); // (x, y, z) -> (x, y, z, w=1.0)
    return out;
}
```

- `vec4<f32>(model.position, 1.0)` makes a 4-float vector `(x, y, z, 1.0)`. Why 4 floats when screen is 2D? GPUs use a 4th coordinate `w` for perspective math (internally it computes `x/w, y/w, z/w`). For 2D with `w = 1.0`, dividing by `1.0` does nothing. For now, treat `1.0` as "magic constant you put at the end."
- **Runs 3 times** → produces 3 points on screen, each tagged with its corner's color.

Then the hardware **rasterizer** takes those 3 points, finds every pixel inside them, and computes `in.color` for each pixel by blending the 3 corner colors (e.g., a pixel halfway between the red and green corners gets roughly `[0.5, 0.5, 0.0]` — yellowish).

Then **for each of those pixels**, this runs:

```wgsl
@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    return vec4<f32>(in.color, 1.0); // RGB = the interpolated color, A = 1.0 (fully opaque)
}
```

`@location(0)` on a fragment shader's return value means **"write this color to output target 0 (the window image)."**

### What about `INDICES`?

At the bottom of `mesh.rs`:

```rust
pub const INDICES: &[u16] = &[0, 1, 2];
```

Instead of drawing vertices in buffer order, you give the GPU an array of **indices into the vertex buffer**: "use vertex 0, then vertex 1, then vertex 2."

For one triangle it's pointless overhead. For a 3D model with 10,000 triangles, adjacent triangles share corners, so listing indices (`0, 1, 2`, then `2, 1, 3`, ...) avoids duplicating vertex data and speeds up the GPU.

---

## 4. The Rust plumbing, in the order it runs

### `src/main.rs` — start the OS event loop

```rust
let event_loop = EventLoop::new().unwrap();
event_loop.set_control_flow(ControlFlow::Poll); // never sleep waiting for events; keep polling
let mut app = App::default();
let _ = event_loop.run_app(&mut app);
```

`run_app` **never returns until the app closes.** It loops forever, receiving OS events and calling methods on your `App` via the `ApplicationHandler` trait.

This is **inversion of control**: *you don't write the loop — `winit` owns the loop and calls your callbacks.*

### `src/app.rs` — window creation and events

Why are the fields `Option`?

```rust
#[derive(Default)]
pub struct App {
    window: Option<Arc<Window>>,
    render_engine: Option<RenderEngine>,
}
```

Because `App::default()` runs **before the OS window exists**. Modern `winit` (0.30) forbids creating windows until the OS says the app is active — which arrives as the `resumed()` callback. So they start as `None` and get filled in inside `resumed()`.

Inside `resumed()` (`app.rs:20-33`):

1. `event_loop.create_window(...)` → opens an actual window on your desktop.
2. `Arc::new(window)` + `.clone()` → **shared ownership**. `self.window` holds one `Arc`, and `RenderEngine` holds another. Why? Because `wgpu`'s `Surface` must keep the window alive as long as the surface exists, independent of `App`'s field. That's why the parameter type is `Surface<'static>` — the `Arc` guarantees the window never gets dropped out from under the GPU.
3. `pollster::block_on(async move { RenderEngine::new(...).await })` → asking the OS/driver for a GPU is an `async` operation (it may wait on driver replies). You aren't in an async runtime, so `pollster::block_on` parks the thread until GPU setup finishes.

Inside `window_event()` (`app.rs:34-64`):

- `Escape` or window X button → `event_loop.exit()` (quits).
- `Resized` → `render_engine.resize(width, height)` (reconfigures GPU buffers for the new window pixel size).
- `RedrawRequested` → `render_engine.render_frame()` (**draws one frame**).
- **Line 63 (`window.request_redraw()` at the very bottom, outside the `match`)**: *every* time any window event is handled — **including `RedrawRequested` itself** — it asks for another redraw. So `RedrawRequested` triggers `render_frame()`, which triggers another `RedrawRequested`... an infinite draw loop. That's why it renders continuously at hundreds/thousands of FPS even when you touch nothing.

### `RenderEngine::new()` (`src/render_engine.rs:21-151`) — ignore the noise

This function looks terrifying only because Rust struct literals require naming every field of big config structs. Let's group the lines into 5 jobs.

**Job 1: Connect to a GPU and the window (lines 26–72)**

| Variable | Type | What it actually is |
|---|---|---|
| `instance` | `Instance` | Entry point to `wgpu` itself. Used to find GPUs and create surfaces. |
| `surface` | `Surface` | The bridge to your OS window — the thing the OS will display pixels from. |
| `adapter` | `Adapter` | Represents **one physical (or software) GPU** in your machine that is capable of drawing to that `surface`. (You might have an integrated Intel GPU and a discrete NVIDIA GPU — `request_adapter` picks one compatible with the window.) |
| `device` | `Device` | Your **logical connection/session** to that GPU. Almost everything (`create_buffer`, `create_shader_module`, `create_render_pipeline`) is a method on `Device`. |
| `queue` | `Queue` | The **submission pipe** to that GPU. You send recorded command buffers to `queue`. |

Then `SurfaceConfiguration` + `surface.configure(&device, &config)`:
Tells the GPU "when rendering to this window, use images of `width` × `height` pixels, pixel format `format`." Until `configure` is called, the surface can't be drawn to.

- `usage: TextureUsages::RENDER_ATTACHMENT` → "we will use these images as a target to draw onto."
- `format` → lines 54–58 pick a non-sRGB format so the raw RGB numbers you write (`0.1, 0.2, 0.3`, etc.) map directly to screen values without gamma adjustment. Don't worry about sRGB yet.
- `present_mode: surface_capabilities.present_modes[0]` → how frames sync with your monitor refresh rate (usually vsync).
- `desired_maximum_frame_latency: 2` → allow CPU to get at most 2 frames ahead of the GPU.

**Job 2: Compile the WGSL shader (lines 74–77)**

```rust
let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
    label: Some("Shader"),
    source: wgpu::ShaderSource::Wgsl(include_str!("shader.wgsl").into()),
});
```

`include_str!("shader.wgsl")` is a **Rust macro** that embeds the file's text into your compiled binary at Rust compile time (so you don't need the `.wgsl` file sitting next to the `.exe` at runtime).
`create_shader_module` hands that text to the GPU driver, which compiles WGSL into actual machine code for your specific GPU.

**Job 3: Build the `RenderPipeline` (lines 79–121)**

Think of `RenderPipeline` as a **saved preset of all GPU settings for a draw call**. GPUs have dozens of switches (which shaders, how to group vertices, wireframe vs solid, blending, etc.). Changing switches is slow, so you configure them all once up front into an immutable `pipeline` object, and per frame you just say `set_pipeline(&self.pipeline)`.

Here's every block in plain English:

- `layout` (lines 79–83): *"What external resources (textures, uniform buffers) can the shaders bind to?"* `bind_group_layouts: &[]` = **none**. Your shader only gets vertex data.
- `vertex` (lines 88–93): *"Run function `vs_main` in `shader`. Vertex data arrives in buffer slot 0, laid out according to `Vertex::desc()`."*
- `primitive` (lines 94–102):
  - `topology: PrimitiveTopology::TriangleStrip` → how vertices get grouped into triangles (for 3 vertices, strip and list both make 1 triangle; `TriangleList` is what you'd normally use once you draw many separate triangles).
  - `front_face: FrontFace::Cw`, `cull_mode: None` → `cull_mode: None` means **draw triangles even if they face away from you**. (With culling on, vertex clockwise/counter-clockwise order determines if a triangle is invisible from behind.)
  - `polygon_mode: PolygonMode::Fill` → solid filled triangle, not wireframe.
- `depth_stencil: None` (line 103) → **no depth buffer / 3D occlusion**. If you drew 10 triangles, later draws would simply paint over earlier draws like paint layers, regardless of `z`.
- `multisample` (lines 104–108): `count: 1` → anti-aliasing (MSAA) is off.
- `fragment` (lines 109–118): *"After rasterization, run `fs_main`, write its color to the surface (format `format`), blend using `ALPHA_BLENDING` (transparency via the alpha channel), and allow writing to R, G, B, and A (`ColorWrites::ALL`)."*

You can safely ignore `cache`, `multiview_mask`, `compilation_options`, `conservative`, `unclipped_depth`, `immediate_size` — those are for advanced features you're not using.

**Job 4: Copy vertex & index data into GPU buffers (lines 123–139)**

GPU memory is separate from your CPU's RAM. These two blocks allocate GPU memory (`Buffer`) and copy your `VERTICES` and `INDICES` into them at startup:

```rust
contents: bytemuck::cast_slice(VERTICES), // &[Vertex] -> &[u8] (24 bytes * 3 = 72 bytes)
usage: wgpu::BufferUsages::VERTEX,        // "this buffer holds vertex attributes"
```

and the same for `INDICES` with `BufferUsages::INDEX`.

Finally lines 141–150 store everything in the `RenderEngine` struct so it's kept alive for future frames.

---

## 5. `render_frame()` — what happens every single frame

`src/render_engine.rs:153-208`. Read it as **5 steps**:

### Step 1: Get the next blank image from the OS (lines 154–171)

```rust
let surface_texture = match self.surface.get_current_texture() { ... };
let surface_texture_view = surface_texture.texture.create_view(...);
```

- Your monitor is currently displaying image A. While it does, `wgpu`/the OS keeps spare images (B, C...) in a ring buffer called the **swapchain** (double/triple buffering, so you never draw onto an image mid-refresh).
- `get_current_texture()` checks out the next spare image to draw on.
- `create_view(...)` creates a **TextureView**: a lightweight handle describing how to read/write that texture. Render passes attach `TextureView`s, not raw `Texture`s. All the fields (`mip_level`, `array_layer`, `swizzle`) are defaults because it's a plain 2D image — ignore them.

### Step 2: Start recording commands (lines 173–175)

```rust
let mut encoder = self.device.create_command_encoder(...);
```

`encoder` is your command recorder. Nothing has touched the GPU yet.

### Step 3: Record a render pass (lines 177–204)

```rust
{
    let mut render_pass = encoder.begin_render_pass(...);
    ...
}
```

- `begin_render_pass` says: *"We are going to draw onto `surface_texture_view`."*
- `ops` (lines 183–191):
  - `load: wgpu::LoadOp::Clear(wgpu::Color { r: 0.1, g: 0.2, b: 0.3, a: 1.0 })` → **Before drawing anything, fill the entire image with this dark blue-grey color.** That's where your background color comes from!
  - `store: wgpu::StoreOp::Store` → **Keep what we drew in this texture when the pass ends** (rather than discarding it).

Inside the block (lines 200–203):

```rust
render_pass.set_pipeline(&self.pipeline);                                  // use our preset (shaders + settings)
render_pass.set_vertex_buffer(0, self.vertex_buffer.slice(..));           // slot 0 = our Vertex buffer
render_pass.set_index_buffer(self.index_buffer.slice(..), wgpu::IndexFormat::Uint16); // indices are u16
render_pass.draw_indexed(0..3, 0, 0..1);                                   // DRAW!
```

`draw_indexed(0..3, 0, 0..1)` means:

1. `0..3`: use indices `0, 1, 2` from the index buffer (3 indices → 1 triangle). Those resolve to `VERTICES[0]`, `VERTICES[1]`, `VERTICES[2]`.
2. `0`: add 0 to each index (an offset if you pack multiple meshes into one big buffer — you don't).
3. `0..1`: draw **1 instance** of this mesh (you can draw 10,000 copies in one call by writing `0..10000`!).

**Why the `{ ... }` curly braces around `render_pass`?**
Two reasons, one of which is pure Rust:

- `render_pass` holds a mutable borrow of `encoder`. You can't call `encoder.finish()` while `render_pass` is still alive.
- Dropping `render_pass` at the closing `}` **officially ends the render pass** on the GPU. So the `{ }` scopes both the borrow and the GPU pass.

### Steps 4 & 5: Submit to GPU and show on screen (lines 206–207)

```rust
self.queue.submit(iter::once(encoder.finish()));
self.queue.present(surface_texture);
```

- `encoder.finish()` stops recording and produces a `CommandBuffer`. `iter::once(...)` wraps that single buffer in an iterator because `submit` accepts any `IntoIterator` of command buffers (nice Rust API design — you could submit several at once).
- `queue.submit(...)` sends the command buffer to the GPU. **Now the GPU actually executes your draw calls.**
- `queue.present(surface_texture)` hands the finished image back to the OS compositor: *"put this on screen at the next refresh."*

### The complete loop, end to end

`cargo run` → `main` starts `winit` loop → `App::resumed` opens window + `RenderEngine::new` finds GPU, compiles WGSL, builds pipeline, uploads 3 vertices & 3 indices → `window_event` calls `render_frame()` → borrows next swapchain image → records `[Clear to (0.1,0.2,0.3), Draw vertices 0,1,2]` → `submit` → GPU runs `vs_main` 3 times → rasterizer finds ~100,000 pixels inside those 3 points and blends their colors → GPU runs `fs_main` ~100,000 times → `present` puts that image on your monitor → line 63 `request_redraw()` schedules the next frame → repeat forever.

---

## 6. Make it stick: 5 tiny experiments

Reading only gets you halfway. Spend 3 minutes breaking/changing these — each one proves one piece of the mental model:

1. **Prove `Clear` paints the background**
   In `src/render_engine.rs:184-189`, change `r: 0.1, g: 0.2, b: 0.3` to `r: 1.0, g: 0.0, b: 0.0`.
   → Background turns pure red, triangle unchanged. The background is just a full-screen paint bucket.

2. **Prove `fs_main` chooses the final pixel color (and kill the gradient)**
   In `src/shader.wgsl:23`, change `return vec4<f32>(in.color, 1.0);` to:
   `return vec4<f32>(1.0, 0.0, 1.0, 1.0);` (magenta).
   → The whole triangle becomes solid magenta. The gradient was *only* coming from `in.color` being interpolated!

3. **See alpha blending in action**
   Keep magenta, but change the `1.0` alpha to `0.5`: `vec4<f32>(1.0, 0.0, 1.0, 0.5)`.
   → The background bleeds through the triangle! That happens *only* because `blend: Some(BlendState::ALPHA_BLENDING)` is set in `render_engine.rs:115`. Change it to `blend: None` and the transparency stops working.

4. **Prove NDC coordinates and clipping**
   In `src/mesh.rs:31`, change the top vertex's position to `[0.0, 2.0, 0.0]`.
   → The triangle's tip shoots past `y = 1.0` and gets **sliced flat at the top edge of the window**. That's GPU clipping against the visible box.

5. **Prove it's counting indices, not "drawing a triangle object"**
   In `src/render_engine.rs:203`, change `draw_indexed(0..3, 0, 0..1)` to `draw_indexed(0..2, 0, 0..1)`.
   → The triangle **vanishes**, only the blue-grey background remains. You asked for 2 indices; 2 points can't form a triangle, so 0 triangles are drawn. (If you try `0..4`, `wgpu` panics with a validation error because your index buffer only has 3 elements — that's `wgpu`'s built-in bounds safety checking.)

---

## Suggested next steps

- Add inline comments directly into your source files explaining each block so your editor becomes the reference.
- Do a guided "4th vertex → square (2 triangles)" exercise, which forces indices, topology, and winding to make sense for real.
