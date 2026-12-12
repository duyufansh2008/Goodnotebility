struct Params {
    slot: array<vec4<f32>, 1>,
}

struct FragmentOutput {
    @location(0) outColor: vec4<f32>,
}

@group(0) @binding(0)
var<uniform> params: Params;
@group(0) @binding(1)
var glassSampler: sampler;
var<private> vUv_1: vec2<f32>;
@group(0) @binding(2)
var texuTex: texture_2d<f32>;
var<private> outColor: vec4<f32>;

fn main_1() {
    let _e7 = vUv_1;
    let _e11 = params.slot[0];
    let _e13 = textureSampleLevel(texuTex, glassSampler, _e7, _e11.x);
    outColor = _e13;
    return;
}

@fragment
fn main(@location(0) vUv: vec2<f32>) -> FragmentOutput {
    vUv_1 = vUv;
    main_1();
    let _e14 = outColor;
    return FragmentOutput(_e14);
}
