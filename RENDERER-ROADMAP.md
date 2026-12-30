# From One Triangle to a Desktop App

> A roadmap written for **good Rust knowledge, zero graphics background, and little to no wgpu experience**.
> Start here after [`WGPU-EXPLAINED.md`](WGPU-EXPLAINED.md).

## Who this is for (and what the previous version got wrong)

The old roadmap listed the right destinations, but it skipped the on-ramps. It went from "one gradient triangle" to "orthographic camera uniform + instanced quads + premultiplied alpha + SDFs + glyphon + immediate-mode UI" as if you already knew what a uniform, a bind group, an instance, or an SDF was. Each of those is a whole idea on its own.

This version does three things differently:

1. **One new idea per step.** Every step explains the new word in plain English *before* using it, tells you what to change in this repo, and gives you something visible to check.
2. **Starts from the exact code you have.** `src/mesh.rs` (3 vertices), `src/shader.wgsl` (one vertex + one fragment function), `src/render_engine.rs` (one pipeline, one draw call), `src/app.rs` (winit events).
3. **Separates the two projects.** "Drawing pixels" and "building a UI" are different jobs. egui does both; you don't have to do both at once, and you can stop at any step with something that works.

### The one-sentence map

Right now your app says: *"GPU, here are 3 points, fill the triangle between them."* The journey is:

```text
3 points
  → a square (many triangles)
  → numbers sent from Rust to the shader (uniforms)
  → positions in pixels instead of -1..1 (camera)
  → hundreds of rectangles in one draw call (instancing)
  → transparency and rounded corners (blending + SDFs)
  → clipping (scissor rects)
  → text (library first, own atlas later)
  → clicks, typing, and layout (your mini UI layer)
```

### Two rules for working through this

- **Never add a crate until you can say in one sentence what problem it solves.** Graphics tutorials love throwing crate names at you. A crate is a shortcut, not an explanation.
- **Add `label: Some("...")` to every buffer, texture, pipeline, and bind group you create.** wgpu checks your code at runtime and prints excellent error messages; labels tell you *which* object was wrong. Most of your labels in `render_engine.rs` are currently `None` — fix that as you go.

### Quick reality check on scope

| If you want... | Stop at... |
|---|---|
| To understand how a GPU renderer works | Step 4 |
| To draw a static picture of your app's UI (rectangles, rounded corners, text) | Step 8 |
| A real interactive desktop app without egui | Step 9 (this is a multi-week project, mostly step 9) |
| A full replacement for a mature UI toolkit | Months. Know that going in — and build step 8 first so you have something working the whole time |

---

## Step 1 — Draw a square, and understand what a "draw call" is

**What you know now:** `src/mesh.rs` has 3 vertices (corners) and 3 indices `[0, 1, 2]`; `render_frame()` calls `draw_indexed(0..3, 0, 0..1)`. `WGPU-EXPLAINED.md` covers all of this.

**New idea: triangles are the only shape the GPU fills.** A square is two triangles glued together. Every button, panel, and letter you will ever draw is ultimately made of triangles. `PrimitiveTopology::TriangleStrip` (currently in `render_engine.rs:95`) is a clever way to connect a chain of vertices into triangles; `TriangleList` — "every 3 vertices is a separate triangle" — is a simpler mental model once shapes are unrelated, so switch to it here.

**New word: a draw call.** `draw_indexed(...)` is one command asking the GPU to draw a batch of triangles. It has CPU/driver overhead each time you call it. Two draw calls is nothing; 2,000 draw calls per frame (one per UI rectangle) is where apps start to feel slow. Keep that number in the back of your mind — Step 4 exists to fix it.

**Do this:**
1. In `src/mesh.rs`, replace the 3 vertices with 4 square corners and 6 indices (`[0, 1, 2, 0, 2, 3]` — two triangles sharing a diagonal).
2. In `src/render_engine.rs`, change `topology` to `TriangleList` and `draw_indexed(0..3, ...)` to `draw_indexed(0..6, ...)`. Remove `strip_index_format` (only used by strips).
3. Append a second square's worth of vertices + indices to the same arrays and draw `0..12`. Then try `draw_indexed(6..12, ...)` to draw *only* the second one.

**How to know it worked:** a square appears, then two squares, and changing the index range picks which one you see — proof that the GPU is just reading numbers you gave it, not "drawing a square object."

---

## Step 2 — Send numbers from Rust into the shader (uniforms & bind groups)

**The problem:** right now your shader has no way to receive a value from Rust at draw time. The only input is the vertex data uploaded once at startup. You can't even say "move the square 20 pixels right" without editing `src/mesh.rs` and recompiling.

**New idea: a uniform buffer** is a small piece of GPU memory that acts like a global variable your shaders can read. Think of it as a function parameter passed to *every* vertex and fragment invocation. Rust writes numbers into it with `queue.write_buffer(...)` each frame; WGSL reads them through a declaration like:

```wgsl
@group(0) @binding(0) var<uniform> settings: Settings;
```

**New words, in plain English:**
- **`@group` / `@binding`**: addresses for GPU resources. `@group(0)` is "slot 0 of the toolbox", `@binding(0)` is "drawer 0 in that toolbox." WGSL declares what's in the drawer; Rust fills it.
- **Bind group layout**: a description of *what kinds* of resources exist (e.g. "drawer 0 holds a uniform buffer of 16 bytes"). It goes into `PipelineLayoutDescriptor` (`render_engine.rs:79-83`, currently empty `&[]`).
- **Bind group**: the actual object that points a drawer at a specific GPU buffer. You call `render_pass.set_bind_group(0, &self.bind_group, &[])` before drawing.
- **Alignment/padding**: Rust and WGSL must agree on the *exact byte positions* of fields, and WGSL is picky (a 4-float `vec4` must start on a 16-byte boundary, `vec3` has surprising padding). The easy rule for beginners: **build your uniform structs out of `[f32; 4]` / `vec4<f32>` fields only**, with `#[repr(C)]` and `bytemuck::Pod` + `Zeroable`. No hidden padding, no surprises.

**Do this:**
1. Define `#[repr(C)] #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)] struct Uniforms { offset: [f32; 4] }` in Rust, and a matching `struct Uniforms { offset: vec4<f32> };` in `shader.wgsl`.
2. Create a `Buffer` with `BufferUsages::UNIFORM | BufferUsages::COPY_DST` (`COPY_DST` = "CPU is allowed to write into it"), plus a bind group layout, pipeline layout, and bind group. Give them labels.
3. In `vs_main`, add `settings.offset.xy` to the vertex position before writing `clip_position`.
4. In `render_frame()`, call `self.queue.write_buffer(&self.uniform_buffer, 0, bytemuck::bytes_of(&uniforms))` before `begin_render_pass`, and `set_bind_group` before `draw_indexed`.
5. Change `offset` in Rust (e.g. based on a frame counter or time) and watch the square slide across the window.

**How to know it worked:** you can move the square by changing a Rust number — no shader edit, no re-uploading vertices. That's the foundation for *everything* else (camera, resize, colors, hover states).

---

## Step 3 — Work in pixels with Y pointing down (and fix the window bugs)

**The problem with where you are now:** `src/shader.wgsl` writes `model.position` straight to `clip_position`. Those are **Normalized Device Coordinates (NDC)**: `(0, 0)` is the center of the window, `+1` is the right/top edge, and the visible box is always `2 × 2` no matter the window's size or shape. For a UI, that's miserable: you want to say "button at x=20, y=20, size 200×40", with `(0, 0)` at the **top-left** and Y increasing **downward**, like HTML/CSS.

**New idea: a 2D (orthographic) camera** is just arithmetic in the vertex shader that converts your pixel coordinates into NDC. It's not a 3D camera with perspective — no vanishing point, no depth. With window size `(W, H)` passed in via your uniform from Step 2:

```wgsl
let ndc_x = pixel_x / (W * 0.5) - 1.0;
let ndc_y = 1.0 - pixel_y / (H * 0.5); // the minus flips Y to point down
```

That's the whole thing. Later, if you want the standard packaged version, the `glam` crate's `Mat4::orthographic_rh` does this same arithmetic as a 4×4 matrix you multiply by — but learn the two lines first so the matrix isn't magic.

**New words:**
- **Logical vs physical pixels / `scale_factor()`**: on a HiDPI ("Retina") screen, one logical pixel = 2 (or 1.5) physical pixels. `winit` gives you `window.scale_factor()`. Do your UI layout in *logical* pixels; multiply by the scale factor only when talking to GPU/scissor sizes in *physical* pixels.
- **Swapchain**: the ring of spare window images the OS lets you draw into. `get_current_texture()` checks one out; `queue.present()` hands it back. Occasionally an image becomes `Outdated` or `Lost` (e.g. after a resize) and must be re-acquired or the surface reconfigured.

**Do this (this step also cleans up three real bugs in the current code):**
1. Put `(width, height)` in your uniform (extend it to `[f32; 4]` → `vec4<f32>`), update it in `resize()` / `render_frame()`, and convert pixel positions to NDC in `vs_main`. Rewrite `src/mesh.rs` vertices in pixels, e.g. `(100.0, 80.0)`.
2. **Guard `resize()`**: if `width == 0 || height == 0` (minimized window), do **not** call `surface.configure(...)` — there is no surface to draw to, and this crashes on some OSes.
3. **Handle the other `CurrentSurfaceTexture` variants** in `render_frame()` (`render_engine.rs:154-158` currently ends in `panic!("todo")`): on `Outdated`/`Lost`, reconfigure the surface and try again; on `Timeout`, skip this frame. Don't panic.
4. **Stop the GPU spin**: `main.rs:10` sets `ControlFlow::Poll` and `app.rs:63` calls `window.request_redraw()` on *every* event including `RedrawRequested` — so it redraws forever at full speed. Change to `ControlFlow::Wait` and only call `request_redraw()` when something changed (input, resize, animation). It's a tiny change that makes your laptop quiet while you work on the rest of this roadmap.
5. Optionally switch the surface format from "first non-sRGB" (`render_engine.rs:54-58`) to an sRGB format, and note that colors are then interpreted in sRGB (gamma-correct). Not urgent — current code deliberately uses raw non-sRGB values so `0.1, 0.2, 0.3` maps directly to the screen.

**How to know it worked:** the square stays the same size when you stretch the window; `(0, 0)` is the top-left corner; minimizing and restoring doesn't crash; idle CPU/GPU usage drops to near zero.

---

## Step 4 — Hundreds of rectangles in one draw call (instancing)

**The problem:** Step 1's square is baked into a vertex buffer. To draw 200 different squares you'd need 200 buffers and 200 draw calls — and that's a small UI. A real window has backgrounds, panels, borders, buttons, rows, highlights, and hundreds of glyphs.

**New idea: instancing.** Send the GPU **one** square shape (4 corners) plus a **list of descriptions** — one per rectangle: position, size, color. The GPU runs the vertex shader once per (corner × description). One `draw_indexed(0..6, 0, 0..200)` call paints all 200 rectangles. That's what `@builtin(instance_index)` or `VertexStepMode::Instance` means: "this piece of data advances once per *copy of the shape*, not once per corner."

**New words:**
- **Instance**: one copy of a shape, described by its own data.
- **`queue.write_buffer` + reuse**: instead of creating a new GPU buffer every frame (slow, leaky), allocate one big buffer up front and overwrite the first N bytes each frame with your `Vec<Instance>` — exactly like reusing a `Vec` in a loop instead of reallocating.

**Do this:**
1. Define `struct RectInstance { pos: [f32; 2], size: [f32; 2], color: [f32; 4] }` — 32 bytes, all `f32`, so `Pod` and alignment-safe.
2. Keep a `Vec<RectInstance>` in `RenderEngine`, `.clear()` it each frame, push 200 random-ish rectangles, and `queue.write_buffer(&self.instance_buffer, 0, bytemuck::cast_slice(&self.instances))`.
3. In `Vertex::desc()` (or a second `VertexBufferLayout`), mark the instance layout with `step_mode: wgpu::VertexStepMode::Instance` so the instance attributes (`@location(2)`, `@location(3)`, `@location(4)`) advance once per rectangle while `@location(0)` (the corner) repeats for all 6 indices.
4. In `vs_main`: `pixel = corner * inst.size + inst.pos`, then convert to NDC like Step 3. Pass `inst.color` to the fragment shader and return it from `fs_main`.
5. Draw with `draw_indexed(0..6, 0, 0..self.instances.len() as u32)`.

**How to know it worked:** 200 colored rectangles appear from a single draw call. Bump it to 2,000 and it should still be smooth. You now have the core of a 2D renderer: **a list of things to draw, turned into one GPU upload and one draw call.** Every later step adds a feature to this list.

---

## Step 5 — Transparency that behaves itself (blending)

**New idea:** the RGBA value your fragment shader returns isn't simply pasted onto the screen. The GPU combines it with the pixel already in the image using a formula chosen by `BlendState` in the pipeline. Today `render_engine.rs:115` uses `BlendState::ALPHA_BLENDING`, which is `src: SrcAlpha, dst: OneMinusSrcAlpha`: *"new color × its alpha + old color × (1 − alpha)"*.

**Why UI uses a slightly different formula:** with **premultiplied alpha**, your shader multiplies `rgb *= a` before returning, and the blend state becomes `src: One, dst: OneMinusSrcAlpha`. The result looks the same for simple shapes, but when you later draw anti-aliased edges, rounded corners, soft shadows, and text glyphs on top of each other, overlapping semi-transparent pixels combine cleanly instead of producing dark fringes/halos. It's the standard for 2D UI renderers.

**Do this:** draw two overlapping rectangles with alpha `0.5`, then switch to premultiplied blending (remember `rgb *= a` in `fs_main`) and compare. Also try `blend: None` to see that transparency vanishes entirely — a good proof that blending is a GPU pipeline setting, not something in your shader alone.

---

## Step 6 — Rounded corners, borders, and shadows without images (SDFs)

**The problem:** real UI isn't sharp-cornered rectangles. You could draw pre-made PNGs, but then every size and DPI needs its own image.

**New idea: a Signed Distance Field (SDF).** In the fragment shader, instead of asking "is this pixel inside the box?", compute the **distance from this pixel to the box's edge**. Negative = inside, zero = on the edge, positive = outside. One distance number gives you a lot for free:
- **Rounded corners**: use a rounded-box distance function (`sdRoundedBox`).
- **Smooth (anti-aliased) edges**: fade alpha across roughly 1 pixel around distance 0, using `fwidth(distance)` to know how much distance changes per pixel. This is what makes edges crisp on any screen.
- **Borders**: color a thin band where `abs(distance) < border_width`.
- **Soft drop shadows**: fade alpha as distance grows outside the box.

All of it runs in the *same* instanced-quad pipeline from Step 4 — you just add `radius`, `border_width`, etc. to `RectInstance` and pass the corner's local coordinates from the vertex shader to the fragment shader.

**Do this:** add `radius` to `RectInstance`, implement `sdRoundedBox` in `shader.wgsl` (Inigo Quilez's *2D distance functions* article has the exact formula — read the intro and that one function; treat the rest as reference, not homework), and smooth the edge with `fwidth`. Stretch goal: add a border width field.

**How to know it worked:** a rounded button that stays smooth at any window size and DPI, drawn in one draw call alongside plain rectangles.

---

## Step 7 — Clipping (scissor rects)

**The problem:** a scroll view or panel must stop its contents from painting outside its bounds.

**New idea:** `render_pass.set_scissor_rect(x, y, w, h)` tells the GPU "ignore every pixel outside this rectangle for subsequent draws." Simple, fast, built into wgpu — no extra shader. **Gotcha:** scissor rects are in **physical pixels**, so multiply your logical UI coordinates by `window.scale_factor()` (and round).

**Do this:** draw your 200 rectangles, set a scissor rect around a smaller "panel", draw another batch, and clear the scissor (`set_scissor_rect(0, 0, width, height)`) afterwards. No change to `RenderEngine`'s fields needed — `render_pass` is already local and mutable inside `render_frame()`. If you want to remember the current scissor between frames, add a field to `RenderEngine` and make `render_frame(&mut self)`.

---

## Step 8 — Text (the hardest part; use a library first)

This is where replacing egui gets real. Text is not "draw a letter as a rectangle." It's three separate problems:

1. **Shaping & layout**: given a string and a font, produce positioned glyphs — kerning, ligatures (`fi`), font fallback, line wrapping, right-to-left scripts (Arabic). **Never write this yourself.**
2. **Rasterization**: turn a glyph's outline into pixels at a given size.
3. **Drawing**: cache those pixels in a **texture atlas** (one big GPU image holding all glyphs, so you don't re-rasterize every frame) and draw a small textured rectangle per glyph.

**New words:** a **texture** is an image on the GPU; a **sampler** tells the GPU how to read pixels from it (e.g. smooth interpolation); **UV coordinates** are `(0..1, 0..1)` coordinates into that image, so a quad can say "show me the part of the atlas containing the letter `A`."

**The pragmatic route (recommended):** use **`glyphon`**, which is built on `cosmic-text` and does all three jobs for you, including its own wgpu pipeline. You hand it text and a position and call `draw()`. Check its version compatibility with your `wgpu = 31` before adding it (crate versions move; match the wgpu version, or adapt). This gets readable text on screen without stalling for months — and you're still writing your own renderer for everything else.

**The deep-dive route (optional, later):** replace `glyphon` with your own atlas (`etagere` for packing glyphs into the texture, `queue.write_texture` for uploading) and instanced textured quads, using `cosmic-text` or `swash` for the font work. You'd own the GPU pipeline while still letting a library handle font complexity. Do this only if you *want* to learn text rendering deeply, not because you need it to ship an app.

**Do this:**
1. Add `glyphon` and draw `"Hello, world!"` at a pixel position that lines up with your Step 3 coordinate system, at the correct `scale_factor()` DPI.
2. Build a **static mockup of one screen of your real app**: hardcoded panels, buttons, rounded corners, and text. No interactivity yet.

**How to know it worked:** you have a screenshot-worthy UI drawn entirely by your renderer, with no egui anywhere. That's a genuinely useful stopping point.

---

## Step 9 — Make it a UI (what egui actually does beyond drawing rectangles)

Now the second project begins. Two ways to structure a UI:

- **Retained mode** (classic toolkits): keep a live tree of widget objects, mutate them on events, figure out what changed. In Rust this means fighting borrows and lifetimes across a widget tree.
- **Immediate mode** (egui's approach, **recommended for you**): every frame, your app code *describes* the UI from scratch — "draw a panel, draw a button labeled Save, draw a text box." Each widget pushes rectangles/text into a `DrawList` (the list your Step 4 renderer already consumes!) and registers a clickable rectangle with an ID. Widget state that must survive between frames (hovered, pressed, focused, caret position) lives in a `HashMap<WidgetId, WidgetState>` on your UI context. No widget tree, no diffing. It fits Rust and it fits the renderer you just built.

**Do this in small increments:**
1. **Mouse position**: handle `winit`'s `CursorMoved`, `MouseInput` (button down/up), and `MouseWheel` in `src/app.rs`; store them in `App`.
2. **Hit testing**: keep a list of `(Rect, WidgetId)` from the frame, in draw order. On a click, walk it **backwards** (last drawn = on top) and pick the first rect containing the cursor. Set the cursor icon (`window.set_cursor(...)`) on hover.
3. **One working button**: change its color when hovered/pressed, run a callback on click. You now have an interactive UI.
4. **Layout**: start with hardcoded numbers and tiny `row()` / `column()` helpers that stack rects. Only when that gets tedious, consider **`taffy`** (a standalone Flexbox/Grid layout engine with no UI framework attached).
5. **Scrolling**: a scroll offset + `set_scissor_rect` from Step 7.
6. **One working text input**: keyboard events, a blinking caret, selection, and `WindowEvent::Ime` for non-English input methods. This is the hardest widget — `cosmic-text`'s `Editor` handles a large chunk of it; don't hand-roll text editing.
7. **Finish the event loop**: complete Step 3's `ControlFlow::Wait` + dirty flag (a `needs_redraw` boolean set by input, data changes, or active animations; only call `request_redraw()` when true).

**How to know it worked:** you click a button in your own window and something changes, without egui. From here it's iterative: add the widgets your actual app needs, one at a time.

---

## Where to go deeper (only when you need it)

- **Your own glyph atlas** (Step 8 deep-dive) if `glyphon` gets in your way.
- **Images/textures**: load PNGs with `image`, upload with `queue.write_texture`, add a sampler and UV coordinates to a quad pipeline. Mipmaps only if you scale images down a lot.
- **Reading real custom renderers**: Zed's **GPUI** (`zed-industries/zed`, `crates/gpui`, wgpu backend) and **Makepad**. Read them as *reference for how batches and pipelines are organized*, not as tutorials to copy end-to-end. Ryan Fleury's *UI Programming* series and Dear ImGui's FAQ ("how it works") are good on layout and immediate-mode state.
- **3D content** (if your app is a game/CAD/3D viewer rather than a 2D UI): different path — depth buffers, perspective camera, meshes, lighting, `glam` matrices from the start. Steps 1–3 still transfer; Steps 4–9 (UI shapes) are a different branch.
- **Skip for now**: compute-shader 2D renderers (Vello), bindless textures, custom font shapers, PBR lighting, ECS architectures. All interesting, none needed for a 2D desktop app.

### A warning about tutorials

`wgpu` changes its API between versions. `learn-wgpu` is great conceptually but many pages target older versions (e.g. `get_current_texture()` returning a `Result` instead of the `CurrentSurfaceTexture` enum your repo uses in wgpu 31). Treat **`docs.rs/wgpu` for version 31** and the **official wgpu 31 examples** as the source of truth, and translate older tutorials when they don't compile.

---

## Glossary (every new word from above, in one place)

| Term | Plain English |
|---|---|
| **Vertex** | One corner point fed to the GPU, with data attached (position, color, ...). |
| **Fragment** | One candidate pixel inside a triangle; the fragment shader picks its color. |
| **Pipeline** | A saved preset of all GPU settings for a kind of draw (shaders, vertex layout, blending). Set once, reused every frame. |
| **Buffer** | A block of GPU memory (vertices, indices, uniforms, instances). |
| **Draw call** | One `draw` / `draw_indexed` command. Hundreds of them are fine; thousands are slow. |
| **Uniform** | A small GPU buffer acting like a global variable the shaders can read, updated from Rust. |
| **Bind group** | The object that connects a shader's `@group` / `@binding` declaration to an actual buffer or texture. |
| **Alignment / padding** | Rules about where fields must sit in memory so Rust and WGSL agree on the bytes. Use `[f32; 4]` fields to stay out of trouble. |
| **NDC** | Normalized Device Coordinates: `-1..1` in both axes, Y up, center at `(0,0)` — what `shader.wgsl` uses today. |
| **Orthographic camera** | Simple math converting pixel coordinates (top-left origin, Y down) into NDC. |
| **Logical / physical pixels** | UI units vs real screen pixels; related by `window.scale_factor()`. |
| **Swapchain** | Ring of spare window images checked out with `get_current_texture()` and shown with `queue.present()`. |
| **Instance** | One copy of a shape described by its own data (position, size, color), drawn alongside many others in one call. |
| **Blending** | The formula combining a new pixel color with the color already on screen. |
| **Premultiplied alpha** | Storing `rgb * alpha` in the shader output so overlapping transparent edges combine cleanly. |
| **SDF** | Signed Distance Field: a function giving the distance to a shape's edge, used for rounded corners, borders, antialiasing, shadows. |
| **`fwidth`** | WGSL function telling you how fast a value changes per pixel — the key to clean anti-aliasing. |
| **Scissor rect** | A rectangle outside which the GPU ignores all pixels for subsequent draws. |
| **Texture / sampler / UVs** | GPU image / instructions for reading it / `(0..1)` coordinates into it. |
| **Texture atlas** | One big texture packed with many small images (e.g. all glyphs), so drawing text = drawing many tiny textured quads. |
| **Shaping** | Turning characters into correctly positioned glyphs (kerning, ligatures, fallback fonts, RTL). |
| **Immediate mode UI** | Rebuilding the UI description from app state every frame; state lives in a map keyed by widget ID, not in a widget tree. |
| **Draw list** | The ordered list of primitives ("draw this rect, then this text") produced by the UI and consumed by the renderer. |
