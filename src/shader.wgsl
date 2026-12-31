struct Uniforms {
    data: vec4<f32>, // offset_x, offset_y, width, height
};

struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) color: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) clip_position: vec4<f32>,
    @location(0) color: vec3<f32>,
};

@group(0) @binding(0) var<uniform> settings: Uniforms;

@vertex
fn vs_main(
    model: VertexInput,
) -> VertexOutput {
    var out: VertexOutput;
    out.color = model.color;

    let offset = settings.data.xy;
    let screen = settings.data.zw;

    let px = model.position.xy + offset; // position is now in pixels

    let ndc_x = (px.x / screen.x) * 2.0 - 1.0;
    let ndc_y = 1.0 - (px.y / screen.y) * 2.0; // 0,0 at top-left

    out.clip_position = vec4<f32>(ndc_x, ndc_y, model.position.z, 1.0);
    
    return out;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    return vec4<f32>(in.color, 1.0);
}
