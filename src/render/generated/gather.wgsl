struct Params {
    slot: array<vec4<f32>, 18>,
}

struct FragmentOutput {
    @location(0) outColor: vec4<f32>,
}

@group(0) @binding(0)
var<uniform> params: Params;
@group(0) @binding(1)
var glassSampler: sampler;
var<private> outColor: vec4<f32>;
@group(0) @binding(2)
var texuPage: texture_2d<f32>;
var<private> gl_FragCoord_1: vec4<f32>;

fn page(p: vec2<f32>, lod: f32) -> vec4<f32> {
    var p_1: vec2<f32>;
    var lod_1: f32;

    p_1 = p;
    lod_1 = lod;
    let _e10 = p_1;
    let _e14 = params.slot[1];
    let _e22 = lod_1;
    let _e23 = textureSampleLevel(texuPage, glassSampler, clamp((_e10 / _e14.xy), vec2(0f), vec2(1f)), _e22);
    return _e23;
}

fn soft(p_2: vec2<f32>, r: f32) -> vec4<f32> {
    var p_3: vec2<f32>;
    var r_1: f32;
    var lod_2: f32;
    var acc: vec4<f32>;
    var i: i32 = 1i;
    var fi: f32;
    var a: f32;

    p_3 = p_2;
    r_1 = r;
    let _e10 = r_1;
    if (_e10 < 0.4f) {
        let _e13 = p_3;
        let _e15 = page(_e13, 0f);
        return _e15;
    }
    let _e17 = r_1;
    let _e21 = params.slot[2];
    lod_2 = max(0f, log2(((_e17 * _e21.x) / 5f)));
    let _e29 = p_3;
    let _e30 = lod_2;
    let _e31 = page(_e29, _e30);
    acc = _e31;
    loop {
        let _e35 = i;
        if !((_e35 < 16i)) {
            break;
        }
        {
            let _e42 = i;
            fi = f32(_e42);
            let _e45 = fi;
            a = (_e45 * 2.39996f);
            let _e49 = acc;
            let _e50 = p_3;
            let _e51 = a;
            let _e53 = a;
            let _e56 = fi;
            let _e61 = r_1;
            let _e64 = lod_2;
            let _e65 = page((_e50 + ((vec2<f32>(cos(_e51), sin(_e53)) * sqrt((_e56 / 16f))) * _e61)), _e64);
            acc = (_e49 + _e65);
        }
        continuing {
            let _e39 = i;
            i = (_e39 + 1i);
        }
    }
    let _e67 = acc;
    return (_e67 / vec4(16f));
}

fn main_1() {
    var px: vec2<f32>;
    var d: vec2<f32>;
    var dist: f32;
    var local: vec2<f32>;
    var dir: vec2<f32>;
    var within: f32;
    var near: f32;
    var move_: vec2<f32>;
    var blur: f32;
    var u: f32;
    var crest: f32;
    var trough: f32;
    var shown: f32;
    var q: vec2<f32>;
    var sp: vec2<f32>;
    var col: vec4<f32>;
    var split: f32;
    var lod_3: f32;

    let _e7 = gl_FragCoord_1;
    let _e12 = params.slot[0];
    let _e18 = params.slot[1];
    px = ((_e7.xy / _e12.xy) * _e18.xy);
    let _e22 = px;
    let _e26 = params.slot[3];
    d = (_e22 - _e26.xy);
    let _e30 = d;
    dist = length(_e30);
    let _e33 = dist;
    if (_e33 > 0.001f) {
        let _e36 = d;
        let _e37 = dist;
        local = (_e36 / vec2(_e37));
    } else {
        local = vec2(0f);
    }
    let _e43 = local;
    dir = _e43;
    let _e50 = params.slot[5];
    let _e56 = params.slot[5];
    let _e58 = dist;
    within = (1f - smoothstep((0.6f * _e50.x), _e56.x, _e58));
    let _e62 = dist;
    let _e67 = params.slot[12];
    let _e73 = params.slot[4];
    near = exp((-(_e62) / (_e67.y * _e73.x)));
    let _e79 = d;
    let _e83 = params.slot[7];
    let _e89 = params.slot[12];
    let _e93 = near;
    move_ = (((_e79 * _e83.x) * _e89.x) * _e93);
    let _e99 = params.slot[8];
    let _e104 = params.slot[13];
    let _e110 = params.slot[6];
    let _e113 = near;
    let _e115 = near;
    let _e123 = params.slot[4];
    let _e127 = dist;
    blur = (((((_e99.x * _e104.x) * _e110.x) * _e113) * _e115) * smoothstep(48f, (48f + (0.22f * _e123.x)), _e127));
    let _e131 = dist;
    let _e135 = params.slot[9];
    let _e141 = params.slot[10];
    u = ((_e131 - _e135.x) / _e141.x);
    let _e145 = u;
    let _e147 = u;
    crest = exp((-(_e145) * _e147));
    let _e151 = u;
    trough = exp(-(pow(abs(((_e151 + 2.6f) / 1.4f)), 2f)));
    let _e162 = move_;
    let _e163 = dir;
    let _e164 = crest;
    let _e168 = params.slot[13];
    let _e171 = trough;
    let _e175 = params.slot[13];
    let _e183 = params.slot[11];
    let _e189 = params.slot[6];
    move_ = (_e162 - (((_e163 * ((_e164 * _e168.y) - (_e171 * _e175.z))) * _e183.x) * _e189.x));
    let _e193 = blur;
    let _e197 = params.slot[13];
    let _e202 = params.slot[6];
    let _e208 = params.slot[11];
    let _e211 = u;
    blur = (_e193 + (((_e197.w * _e202.x) * _e208.x) * exp(-(pow(abs((((_e211 * 0.5f) + 0.2f) / 0.9f)), 2f)))));
    let _e225 = move_;
    let _e226 = within;
    move_ = (_e225 * _e226);
    let _e228 = blur;
    let _e229 = within;
    blur = (_e228 * _e229);
    let _e233 = move_;
    let _e235 = blur;
    shown = smoothstep(0.2f, 1.2f, (length(_e233) + _e235));
    let _e242 = params.slot[15];
    if (_e242.z > 0f) {
        {
            let _e246 = px;
            let _e250 = params.slot[15];
            let _e257 = params.slot[15];
            let _e263 = params.slot[16];
            q = ((abs((_e246 - _e250.xy)) - _e257.zw) + vec2(_e263.x));
            let _e268 = shown;
            let _e274 = params.slot[17];
            let _e278 = q;
            let _e283 = q;
            let _e285 = q;
            let _e294 = params.slot[16];
            shown = (_e268 * smoothstep((-0.5f - _e274.x), 0.5f, ((length(max(_e278, vec2(0f))) + min(max(_e283.x, _e285.y), 0f)) - _e294.x)));
        }
    }
    let _e299 = shown;
    if (_e299 <= 0f) {
        {
            outColor = vec4(0f);
            return;
        }
    }
    let _e304 = px;
    let _e305 = move_;
    sp = (_e304 + _e305);
    let _e308 = sp;
    let _e309 = blur;
    let _e310 = soft(_e308, _e309);
    col = _e310;
    let _e312 = crest;
    let _e316 = params.slot[11];
    let _e322 = params.slot[14];
    let _e328 = params.slot[6];
    let _e331 = within;
    split = ((((_e312 * _e316.x) * _e322.x) * _e328.x) * _e331);
    let _e334 = split;
    if (_e334 > 0.3f) {
        {
            let _e338 = blur;
            let _e342 = params.slot[2];
            lod_3 = max(0f, log2(((_e338 * _e342.x) / 5f)));
            let _e351 = sp;
            let _e352 = dir;
            let _e353 = split;
            let _e356 = lod_3;
            let _e357 = page((_e351 + (_e352 * _e353)), _e356);
            col.x = _e357.x;
            let _e360 = sp;
            let _e361 = dir;
            let _e362 = split;
            let _e365 = lod_3;
            let _e366 = page((_e360 - (_e361 * _e362)), _e365);
            col.z = _e366.z;
        }
    }
    let _e368 = col;
    let _e370 = shown;
    let _e371 = (_e368.xyz * _e370);
    let _e372 = shown;
    outColor = vec4<f32>(_e371.x, _e371.y, _e371.z, _e372);
    return;
}

@fragment
fn main(@builtin(position) gl_FragCoord: vec4<f32>) -> FragmentOutput {
    gl_FragCoord_1 = gl_FragCoord;
    main_1();
    let _e12 = outColor;
    return FragmentOutput(_e12);
}
