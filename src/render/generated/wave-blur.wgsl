struct Params {
    slot: array<vec4<f32>, 2>,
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
    var r: f32;
    var acc: vec4<f32> = vec4(0f);
    var wsum: f32 = 0f;
    var i: f32 = -48f;
    var w: f32;

    let _e10 = params.slot[1];
    r = ceil((_e10.x * 3f));
    loop {
        let _e24 = i;
        if !((_e24 <= 48f)) {
            break;
        }
        {
            let _e31 = i;
            let _e33 = r;
            if (abs(_e31) > _e33) {
                continue;
            }
            let _e37 = i;
            let _e39 = i;
            let _e44 = params.slot[1];
            let _e49 = params.slot[1];
            w = exp((((-0.5f * _e37) * _e39) / (_e44.x * _e49.x)));
            let _e55 = acc;
            let _e56 = vUv_1;
            let _e60 = params.slot[0];
            let _e62 = i;
            let _e65 = textureSample(texuTex, glassSampler, (_e56 + (_e60.xy * _e62)));
            let _e66 = w;
            acc = (_e55 + (_e65 * _e66));
            let _e69 = wsum;
            let _e70 = w;
            wsum = (_e69 + _e70);
        }
        continuing {
            let _e28 = i;
            i = (_e28 + 1f);
        }
    }
    let _e72 = acc;
    let _e73 = wsum;
    outColor = (_e72 / vec4(_e73));
    return;
}

@fragment
fn main(@location(0) vUv: vec2<f32>) -> FragmentOutput {
    vUv_1 = vUv;
    main_1();
    let _e14 = outColor;
    return FragmentOutput(_e14);
}
