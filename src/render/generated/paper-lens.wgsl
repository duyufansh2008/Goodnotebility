struct Params {
    slot: array<vec4<f32>, 124>,
}

struct FragmentOutput {
    @location(0) outColor: vec4<f32>,
}

@group(0) @binding(0)
var<uniform> params: Params;
@group(0) @binding(1)
var glassSampler: sampler;
@group(0) @binding(2)
var texuBack: texture_2d<f32>;
@group(0) @binding(3)
var texuFront: texture_2d<f32>;
@group(0) @binding(4)
var texuFrostPic: texture_2d<f32>;
@group(0) @binding(5)
var texuAround: texture_2d<f32>;
var<private> outColor: vec4<f32>;
var<private> gl_FragCoord_1: vec4<f32>;

fn toUv(d: vec2<f32>) -> vec2<f32> {
    var d_1: vec2<f32>;
    var q: vec2<f32>;

    d_1 = d;
    let _e11 = d_1;
    let _e15 = params.slot[4];
    q = (_e11 * _e15.x);
    let _e19 = q;
    let _e24 = params.slot[0];
    let _e29 = q;
    let _e34 = params.slot[0];
    return clamp(vec2<f32>((_e19.x / _e24.x), (1f - (_e29.y / _e34.y))), vec2(0.0005f), vec2(0.9995f));
}

fn backdrop(st: vec2<f32>, lod: f32) -> vec3<f32> {
    var st_1: vec2<f32>;
    var lod_1: f32;
    var c: vec4<f32>;

    st_1 = st;
    lod_1 = lod;
    let _e16 = params.slot[121];
    let _e18 = st_1;
    let _e22 = params.slot[121];
    let _e26 = lod_1;
    let _e30 = params.slot[68];
    let _e36 = params.slot[123];
    let _e41 = textureSampleLevel(texuBack, glassSampler, (_e16.xy + (_e18 * _e22.zw)), max(((_e26 - _e30.x) + _e36.x), 0f));
    c = _e41;
    let _e43 = c;
    let _e46 = c;
    let _e52 = params.slot[36];
    return (_e43.xyz + ((1f - _e46.w) * _e52.xyz));
}

fn around(d_2: vec2<f32>, spread: f32) -> vec3<f32> {
    var d_3: vec2<f32>;
    var spread_1: f32;
    var st_2: vec2<f32>;

    d_3 = d_2;
    spread_1 = spread;
    let _e13 = d_3;
    let _e17 = params.slot[70];
    let _e23 = params.slot[70];
    st_2 = clamp(((_e13 - _e17.xy) / _e23.zw), vec2(0.002f), vec2(0.998f));
    let _e35 = params.slot[36];
    return _e35.xyz;
}

fn frosted(p: vec2<f32>, sigma: f32) -> vec3<f32> {
    var p_1: vec2<f32>;
    var sigma_1: f32;
    var lod_2: f32;
    var sum: vec3<f32> = vec3(0f);
    var total: f32 = 0f;
    var i: i32 = 0i;
    var f: f32;
    var r: f32;
    var a: f32;
    var w: f32;

    p_1 = p;
    sigma_1 = sigma;
    let _e13 = sigma_1;
    let _e19 = params.slot[4];
    lod_2 = max((log2(((_e13 * 0.8f) * _e19.x)) - 0.5f), 0f);
    loop {
        let _e35 = i;
        if !((_e35 < 32i)) {
            break;
        }
        {
            let _e42 = i;
            f = (f32(_e42) + 0.5f);
            let _e47 = f;
            let _e53 = sigma_1;
            r = ((sqrt((_e47 / 32f)) * 2.5f) * _e53);
            let _e56 = f;
            a = (_e56 * 2.3999631f);
            let _e62 = r;
            let _e64 = r;
            let _e66 = sigma_1;
            let _e67 = sigma_1;
            w = exp((((-0.5f * _e62) * _e64) / (_e66 * _e67)));
            let _e72 = sum;
            let _e73 = p_1;
            let _e74 = r;
            let _e75 = a;
            let _e77 = a;
            let _e82 = toUv((_e73 + (_e74 * vec2<f32>(cos(_e75), sin(_e77)))));
            let _e83 = lod_2;
            let _e84 = backdrop(_e82, _e83);
            let _e85 = w;
            sum = (_e72 + (_e84 * _e85));
            let _e88 = total;
            let _e89 = w;
            total = (_e88 + _e89);
        }
        continuing {
            let _e39 = i;
            i = (_e39 + 1i);
        }
    }
    let _e91 = sum;
    let _e92 = total;
    return (_e91 / vec3(_e92));
}

fn bent(p_2: vec2<f32>, bend: vec2<f32>, split: f32, lod_3: f32) -> vec3<f32> {
    var p_3: vec2<f32>;
    var bend_1: vec2<f32>;
    var split_1: f32;
    var lod_4: f32;

    p_3 = p_2;
    bend_1 = bend;
    split_1 = split;
    lod_4 = lod_3;
    let _e17 = p_3;
    let _e18 = bend_1;
    let _e20 = split_1;
    let _e24 = toUv((_e17 + (_e18 * (1f + _e20))));
    let _e25 = lod_4;
    let _e26 = backdrop(_e24, _e25);
    let _e28 = p_3;
    let _e29 = bend_1;
    let _e31 = toUv((_e28 + _e29));
    let _e32 = lod_4;
    let _e33 = backdrop(_e31, _e32);
    let _e35 = p_3;
    let _e36 = bend_1;
    let _e38 = split_1;
    let _e42 = toUv((_e35 + (_e36 * (1f - _e38))));
    let _e43 = lod_4;
    let _e44 = backdrop(_e42, _e43);
    return vec3<f32>(_e26.x, _e33.y, _e44.z);
}

fn roundRect(p_4: vec2<f32>, b: vec2<f32>, r_1: f32) -> f32 {
    var p_5: vec2<f32>;
    var b_1: vec2<f32>;
    var r_2: f32;
    var q_1: vec2<f32>;

    p_5 = p_4;
    b_1 = b;
    r_2 = r_1;
    let _e15 = p_5;
    let _e17 = b_1;
    let _e19 = r_2;
    q_1 = ((abs(_e15) - _e17) + vec2(_e19));
    let _e23 = q_1;
    let _e28 = q_1;
    let _e30 = q_1;
    let _e36 = r_2;
    return ((length(max(_e23, vec2(0f))) + min(max(_e28.x, _e30.y), 0f)) - _e36);
}

fn bodyRect(p_6: vec2<f32>, r_3: vec4<f32>) -> f32 {
    var p_7: vec2<f32>;
    var r_4: vec4<f32>;
    var local: f32;
    var local_1: f32;
    var local_2: f32;

    p_7 = p_6;
    r_4 = r_3;
    let _e13 = p_7;
    let _e17 = params.slot[2];
    let _e19 = p_7;
    if (_e19.x < 0f) {
        let _e23 = p_7;
        if (_e23.y < 0f) {
            let _e27 = r_4;
            local = _e27.x;
        } else {
            let _e29 = r_4;
            local = _e29.w;
        }
        let _e32 = local;
        local_2 = _e32;
    } else {
        let _e33 = p_7;
        if (_e33.y < 0f) {
            let _e37 = r_4;
            local_1 = _e37.y;
        } else {
            let _e39 = r_4;
            local_1 = _e39.z;
        }
        let _e42 = local_1;
        local_2 = _e42;
    }
    let _e44 = local_2;
    let _e45 = roundRect(_e13, _e17.xy, _e44);
    return _e45;
}

fn melt(a_1: f32, b_2: f32, k: f32) -> f32 {
    var a_2: f32;
    var b_3: f32;
    var k_1: f32;
    var h: f32;

    a_2 = a_1;
    b_3 = b_2;
    k_1 = k;
    let _e17 = a_2;
    let _e18 = b_3;
    let _e21 = k_1;
    h = clamp((0.5f + ((0.5f * (_e17 - _e18)) / _e21)), 0f, 1f);
    let _e28 = a_2;
    let _e29 = b_3;
    let _e30 = h;
    let _e32 = k_1;
    let _e33 = h;
    let _e36 = h;
    return (mix(_e28, _e29, _e30) - ((_e32 * _e33) * (1f - _e36)));
}

fn bodyShape(p_8: vec2<f32>) -> f32 {
    var p_9: vec2<f32>;
    var body: f32;
    var d_4: f32;
    var k_2: f32 = 0.001f;
    var h_1: f32;
    var i_1: i32 = 0i;

    p_9 = p_8;
    let _e11 = p_9;
    let _e15 = params.slot[8];
    let _e23 = params.slot[11];
    let _e24 = bodyRect((_e11 - vec2<f32>(_e15.x, 0f)), _e23);
    body = _e24;
    if false {
        {
            let _e30 = p_9;
            d_4 = (length((_e30 - vec2<f32>(0f, 0f))) - 0f);
            let _e48 = d_4;
            let _e49 = body;
            let _e52 = k_2;
            h_1 = clamp((0.5f + ((0.5f * (_e48 - _e49)) / _e52)), 0f, 1f);
            let _e59 = d_4;
            let _e60 = body;
            let _e61 = h_1;
            let _e63 = k_2;
            let _e64 = h_1;
            let _e67 = h_1;
            body = (mix(_e59, _e60, _e61) - ((_e63 * _e64) * (1f - _e67)));
        }
    }
    loop {
        let _e73 = i_1;
        if !((_e73 < 4i)) {
            break;
        }
        {
            let _e80 = i_1;
            if (f32(_e80) >= 0f) {
                break;
            }
            let _e84 = p_9;
            let _e86 = i_1;
            let _e90 = params.slot[(14i + _e86)];
            let _e95 = i_1;
            let _e99 = params.slot[(14i + _e95)];
            let _e102 = body;
            let _e104 = i_1;
            let _e108 = params.slot[(14i + _e104)];
            let _e112 = melt((length((_e84 - _e90.xy)) - _e99.z), _e102, max(_e108.w, 0.001f));
            body = _e112;
        }
        continuing {
            let _e77 = i_1;
            i_1 = (_e77 + 1i);
        }
    }
    let _e113 = body;
    return _e113;
}

fn blobSoft(p_10: vec2<f32>) -> f32 {
    var p_11: vec2<f32>;
    var k_3: f32 = 0f;
    var n: f32;
    var back: f32;

    p_11 = p_10;
    let _e17 = params.slot[21];
    if (_e17.y > 0f) {
        {
            let _e22 = p_11;
            let _e27 = params.slot[21];
            let _e34 = params.slot[21];
            n = ((_e22.x - _e27.x) / _e34.y);
            let _e39 = k_3;
            let _e41 = n;
            let _e42 = n;
            k_3 = (_e39 * exp((0.2f - sqrt(((_e41 * _e42) + 0.04f)))));
        }
    }
    let _e53 = params.slot[22];
    if (_e53.x > 0f) {
        {
            let _e61 = params.slot[2];
            let _e68 = params.slot[2];
            let _e76 = params.slot[2];
            let _e83 = params.slot[22];
            let _e90 = p_11;
            let _e95 = params.slot[19];
            back = smoothstep(-(_e61.y), (-(_e68.y) + ((2f * _e76.y) * max(_e83.y, 0.01f))), (_e90.y * sign(_e95.y)));
            let _e101 = k_3;
            let _e103 = back;
            let _e107 = params.slot[22];
            k_3 = (_e101 * mix(1f, _e103, _e107.x));
        }
    }
    let _e112 = k_3;
    return max(_e112, 0.001f);
}

fn selfShape(p_12: vec2<f32>) -> f32 {
    var p_13: vec2<f32>;
    var s: f32;

    p_13 = p_12;
    let _e11 = p_13;
    let _e12 = bodyShape(_e11);
    s = _e12;
    if true {
        let _e18 = s;
        return _e18;
    }
    let _e19 = p_13;
    let _e23 = params.slot[19];
    let _e29 = params.slot[19];
    let _e33 = roundRect((_e19 - _e23.xy), _e29.zw, 0f);
    let _e34 = s;
    let _e35 = p_13;
    let _e36 = blobSoft(_e35);
    let _e37 = melt(_e33, _e34, _e36);
    return _e37;
}

fn nearBox(i_2: i32, p_14: vec2<f32>) -> f32 {
    var i_3: i32;
    var p_15: vec2<f32>;

    i_3 = i_2;
    p_15 = p_14;
    let _e13 = p_15;
    let _e15 = i_3;
    let _e19 = params.slot[(80i + _e15)];
    let _e23 = i_3;
    let _e27 = params.slot[(80i + _e23)];
    let _e30 = i_3;
    let _e34 = params.slot[(84i + _e30)];
    let _e36 = roundRect((_e13 - _e19.xy), _e27.zw, _e34.x);
    return _e36;
}

fn shape(p_16: vec2<f32>) -> f32 {
    var p_17: vec2<f32>;
    var s_1: f32;
    var i_4: i32 = 0i;

    p_17 = p_16;
    let _e11 = p_17;
    let _e12 = selfShape(_e11);
    s_1 = _e12;
    loop {
        let _e16 = i_4;
        if !((_e16 < 4i)) {
            break;
        }
        {
            let _e23 = i_4;
            if (f32(_e23) >= 0f) {
                break;
            }
            let _e27 = i_4;
            let _e28 = p_17;
            let _e29 = nearBox(_e27, _e28);
            let _e30 = s_1;
            let _e32 = i_4;
            let _e36 = params.slot[(84i + _e32)];
            let _e40 = melt(_e29, _e30, max(_e36.z, 0.001f));
            s_1 = _e40;
        }
        continuing {
            let _e20 = i_4;
            i_4 = (_e20 + 1i);
        }
    }
    let _e41 = s_1;
    return _e41;
}

fn caster(p_18: vec2<f32>) -> f32 {
    var p_19: vec2<f32>;
    var local_3: f32;

    p_19 = p_18;
    let _e18 = params.slot[65];
    if (false && (_e18.z > 0.5f)) {
        let _e23 = p_19;
        let _e24 = bodyShape(_e23);
        local_3 = _e24;
    } else {
        let _e25 = p_19;
        let _e26 = shape(_e25);
        local_3 = _e26;
    }
    let _e28 = local_3;
    return _e28;
}

fn field(p_20: vec2<f32>) -> f32 {
    var p_21: vec2<f32>;
    var f_1: f32;
    var i_5: i32 = 0i;

    p_21 = p_20;
    let _e11 = p_21;
    let _e15 = params.slot[8];
    let _e23 = params.slot[12];
    let _e24 = bodyRect((_e11 - vec2<f32>(_e15.x, 0f)), _e23);
    f_1 = _e24;
    if false {
        let _e30 = p_21;
        let _e34 = params.slot[19];
        let _e40 = params.slot[19];
        let _e44 = roundRect((_e30 - _e34.xy), _e40.zw, 0f);
        let _e45 = f_1;
        let _e46 = p_21;
        let _e47 = blobSoft(_e46);
        let _e48 = melt(_e44, _e45, _e47);
        f_1 = _e48;
    }
    loop {
        let _e51 = i_5;
        if !((_e51 < 4i)) {
            break;
        }
        {
            let _e58 = i_5;
            if (f32(_e58) >= 0f) {
                break;
            }
            let _e62 = p_21;
            let _e64 = i_5;
            let _e68 = params.slot[(80i + _e64)];
            let _e72 = i_5;
            let _e76 = params.slot[(80i + _e72)];
            let _e79 = i_5;
            let _e83 = params.slot[(84i + _e79)];
            let _e85 = roundRect((_e62 - _e68.xy), _e76.zw, _e83.y);
            let _e86 = f_1;
            let _e88 = i_5;
            let _e92 = params.slot[(84i + _e88)];
            let _e96 = melt(_e85, _e86, max(_e92.z, 0.001f));
            f_1 = _e96;
        }
        continuing {
            let _e55 = i_5;
            i_5 = (_e55 + 1i);
        }
    }
    let _e97 = f_1;
    return _e97;
}

fn dim(k_4: f32) -> f32 {
    var k_5: f32;

    k_5 = k_4;
    let _e11 = k_5;
    return pow(clamp(_e11, 0f, 1f), 0.45454544f);
}

fn dim_1(k_6: vec3<f32>) -> vec3<f32> {
    var k_7: vec3<f32>;

    k_7 = k_6;
    let _e11 = k_7;
    return pow(clamp(_e11, vec3(0f), vec3(1f)), vec3(0.45454544f));
}

fn height(p_22: vec2<f32>, bevel: f32) -> f32 {
    var p_23: vec2<f32>;
    var bevel_1: f32;
    var t: f32;

    p_23 = p_22;
    bevel_1 = bevel;
    let _e13 = p_23;
    let _e14 = shape(_e13);
    let _e16 = bevel_1;
    t = pow(clamp((-(_e14) / _e16), 0f, 1f), 0.71428573f);
    let _e28 = t;
    let _e31 = t;
    return sqrt((1f - ((1f - _e28) * (1f - _e31))));
}

fn radialRatio(d_5: f32) -> f32 {
    var d_6: f32;

    d_6 = d_5;
    let _e12 = d_6;
    let _e17 = params.slot[2];
    let _e23 = params.slot[2];
    let _e30 = params.slot[56];
    return clamp((1f - (abs(_e12) / ((min(_e17.x, _e23.y) * _e30.x) / 0.35f))), 0f, 1f);
}

fn radialBend(q_2: vec2<f32>, d_7: f32) -> vec2<f32> {
    var q_3: vec2<f32>;
    var d_8: f32;
    var c_1: vec2<f32>;
    var k_8: f32;

    q_3 = q_2;
    d_8 = d_7;
    let _e13 = q_3;
    let _e17 = params.slot[8];
    c_1 = (_e13 - vec2<f32>(_e17.x, 0f));
    let _e23 = d_8;
    let _e24 = radialRatio(_e23);
    let _e28 = params.slot[55];
    let _e35 = params.slot[69];
    let _e43 = params.slot[69];
    let _e46 = d_8;
    k_8 = (pow(_e24, _e28.x) * smoothstep((1.5f * _e35.x), (-0.5f * _e43.x), _e46));
    let _e50 = c_1;
    let _e52 = c_1;
    let _e58 = k_8;
    return (((-(_e50) / vec2(max(length(_e52), 0.0001f))) * _e58) * vec2(0f));
}

fn frostedRadial(q_4: vec2<f32>, dq: f32, sigma_2: f32) -> vec3<f32> {
    var q_5: vec2<f32>;
    var dq_1: f32;
    var sigma_3: f32;
    var lod_5: f32;
    var sum_1: vec3<f32> = vec3(0f);
    var total_1: f32 = 0f;
    var i_6: i32 = 0i;
    var f_2: f32;
    var r_5: f32;
    var a_3: f32;
    var t_1: vec2<f32>;
    var dt: f32;
    var w_1: f32;
    var local_4: vec3<f32>;

    q_5 = q_4;
    dq_1 = dq;
    sigma_3 = sigma_2;
    let _e15 = sigma_3;
    let _e21 = params.slot[4];
    lod_5 = max((log2(((_e15 * 0.8f) * _e21.x)) - 0.5f), 0f);
    loop {
        let _e37 = i_6;
        if !((_e37 < 32i)) {
            break;
        }
        {
            let _e44 = i_6;
            f_2 = (f32(_e44) + 0.5f);
            let _e49 = f_2;
            let _e55 = sigma_3;
            r_5 = ((sqrt((_e49 / 32f)) * 2.5f) * _e55);
            let _e58 = f_2;
            a_3 = (_e58 * 2.3999631f);
            let _e62 = q_5;
            let _e63 = r_5;
            let _e64 = a_3;
            let _e66 = a_3;
            t_1 = (_e62 + (_e63 * vec2<f32>(cos(_e64), sin(_e66))));
            let _e72 = t_1;
            let _e73 = shape(_e72);
            dt = _e73;
            let _e77 = r_5;
            let _e79 = r_5;
            let _e81 = sigma_3;
            let _e82 = sigma_3;
            let _e86 = dt;
            w_1 = (exp((((-0.5f * _e77) * _e79) / (_e81 * _e82))) * step(_e86, 0f));
            let _e91 = sum_1;
            let _e95 = params.slot[1];
            let _e97 = t_1;
            let _e99 = t_1;
            let _e100 = dt;
            let _e101 = radialBend(_e99, _e100);
            let _e103 = toUv(((_e95.xy + _e97) + _e101));
            let _e104 = lod_5;
            let _e105 = backdrop(_e103, _e104);
            let _e106 = w_1;
            sum_1 = (_e91 + (_e105 * _e106));
            let _e109 = total_1;
            let _e110 = w_1;
            total_1 = (_e109 + _e110);
        }
        continuing {
            let _e41 = i_6;
            i_6 = (_e41 + 1i);
        }
    }
    let _e112 = total_1;
    if (_e112 > 0.0001f) {
        let _e115 = sum_1;
        let _e116 = total_1;
        local_4 = (_e115 / vec3(_e116));
    } else {
        let _e122 = params.slot[1];
        let _e124 = q_5;
        let _e126 = q_5;
        let _e127 = dq_1;
        let _e128 = radialBend(_e126, _e127);
        let _e130 = toUv(((_e122.xy + _e124) + _e128));
        let _e131 = lod_5;
        let _e132 = backdrop(_e130, _e131);
        local_4 = _e132;
    }
    let _e134 = local_4;
    return _e134;
}

fn frostDeep(d_9: f32) -> f32 {
    var d_10: f32;
    var band: f32;

    d_10 = d_9;
    if true {
        return 0f;
    }
    let _e23 = params.slot[5];
    band = (0f * _e23.x);
    let _e28 = band;
    let _e32 = band;
    let _e34 = d_10;
    return (1f - smoothstep(-(_e28), (-0.5f * _e32), _e34));
}

fn frostPicture() -> vec3<f32> {
    let _e12 = params.slot[36];
    return _e12.xyz;
}

fn main_1() {
    var pre: bool = false;
    var local_5: vec2<f32>;
    var fc: vec2<f32>;
    var local_6: f32;
    var frostReach: f32;
    var px: vec2<f32>;
    var local_7: vec2<f32>;
    var dist: f32;
    var side: f32 = -1f;
    var share: f32 = 1f;
    var mine: f32;
    var nearTotal: f32 = 1f;
    var nearT: array<f32, 4> = array<f32, 4>(0f, 0f, 0f, 0f);
    var nearD: array<f32, 4> = array<f32, 4>(0f, 0f, 0f, 0f);
    var scale: f32 = 1f;
    var bevel_2: f32;
    var refract: f32;
    var blurShift: f32;
    var shadowAmount: f32;
    var shadowSoft: f32;
    var shadowOffset: f32;
    var ny: f32;
    var nx: f32;
    var ly: f32;
    var lightDir: vec2<f32>;
    var lineColor: vec3<f32>;
    var lineAlpha: f32;
    var lineWidth: f32;
    var mirrorShape: vec3<f32>;
    var glowNear: f32 = 0f;
    var lightNear: f32 = 0f;
    var ownLight: f32 = 1f;
    var nearest: f32 = 1000000000f;
    var sumScale: f32 = 1f;
    var sumBevel: f32;
    var sumRefract: f32;
    var sumShadow: vec3<f32>;
    var sumPlace: vec3<f32>;
    var sumDir: vec2<f32>;
    var sumLine: vec3<f32>;
    var sumAlpha: f32;
    var sumWidth: f32;
    var sumMirror: vec3<f32>;
    var apartAll: f32 = 0f;
    var glowJoined: f32 = 0f;
    var lightJoined: f32 = 0f;
    var i_7: i32 = 0i;
    var d_11: f32;
    var t_2: f32;
    var r_6: f32;
    var n_1: vec4<f32>;
    var a_4: f32;
    var join: f32;
    var apart: f32;
    var gd: vec2<f32>;
    var glow: f32;
    var light: f32;
    var vFade: f32;
    var outside: f32;
    var near: f32;
    var far: f32;
    var border: f32;
    var sh: f32;
    var stacked: f32 = 0f;
    var i_8: i32 = 0i;
    var n_2: vec4<f32>;
    var gapX: f32;
    var gapY: f32;
    var alone: bool;
    var nearAt: vec2<f32>;
    var farAt: vec2<f32>;
    var local_8: f32;
    var ownNear: f32;
    var local_9: f32;
    var ownFar: f32;
    var ownFade: f32;
    var ownOutside: f32;
    var own: f32;
    var outsideCol: vec4<f32>;
    var glowAt: f32 = 0f;
    var gd_1: vec2<f32>;
    var local_10: f32;
    var edgeDist: f32;
    var halo: f32;
    var pageL: f32;
    var pageMax: f32;
    var cover: f32;
    var aa: f32;
    var mask: f32;
    var cover_1: f32 = 1f;
    var local_11: f32;
    var fade: f32;
    var i_9: i32 = 0i;
    var s_2: f32;
    var lit: f32 = 1f;
    var own_1: f32;
    var frostCover: f32;
    var frostBlur: f32;
    var bendCurve: f32;
    var edgeBand: f32;
    var e: f32;
    var h_2: f32;
    var grad: vec2<f32>;
    var normal: vec3<f32>;
    var depth: f32;
    var edge: f32;
    var dir: vec2<f32>;
    var glass: vec3<f32>;
    var fd: f32;
    var way: vec2<f32>;
    var x: f32;
    var pull: f32;
    var middle: vec2<f32>;
    var base: vec2<f32>;
    var spread_2: vec2<f32>;
    var split_2: bool;
    var deep: f32;
    var local_12: vec3<f32>;
    var frost: vec3<f32>;
    var local_13: vec3<f32>;
    var here: vec3<f32>;
    var wide: f32;
    var a_5: vec3<f32>;
    var b_4: vec3<f32>;
    var c_2: vec3<f32>;
    var d_12: vec3<f32>;
    var f_3: vec3<f32>;
    var g: vec3<f32>;
    var k_9: vec3<f32>;
    var ratio: f32;
    var sharpLod: f32;
    var deep_1: f32;
    var local_14: vec3<f32>;
    var frost_1: vec3<f32>;
    var local_15: vec3<f32>;
    var bendEdge: f32;
    var bendDir: vec2<f32>;
    var fd_1: f32;
    var magnified: vec2<f32>;
    var bend_2: vec2<f32>;
    var split_3: f32;
    var lod_6: f32;
    var at: vec2<f32>;
    var deep_2: f32;
    var local_16: vec3<f32>;
    var frost_2: vec3<f32>;
    var local_17: vec3<f32>;
    var vivid: f32;
    var top: f32;
    var topDim: vec3<f32>;
    var seenThrough: vec3<f32>;
    var mirrorShare: f32 = 1f;
    var sumLook: vec3<f32>;
    var sumW: f32 = 1f;
    var sumMirrors: f32 = 1f;
    var i_10: i32 = 0i;
    var clearNear: bool;
    var local_18: f32;
    var local_19: f32;
    var t_3: f32;
    var w_2: f32;
    var local_20: vec3<f32>;
    var look: vec3<f32>;
    var i_11: i32 = 0i;
    var up: f32;
    var right: f32;
    var left: f32;
    var down: f32;
    var inner: f32;
    var innerBand: f32;
    var deepBand: f32;
    var hx: f32;
    var ring: f32;
    var fresnel: f32;
    var rimW: f32;
    var rimLine: f32;
    var fall: f32;
    var studio: f32;
    var lightCos: f32;
    var facing: f32;
    var away: f32;
    var aimed: f32;
    var lean: f32;
    var rimDir: f32;
    var front: f32;
    var back_1: f32;
    var into: f32;
    var look_1: f32;
    var rimAt: vec2<f32>;
    var across: vec2<f32>;
    var mirrors: bool;
    var inside: f32;
    var seen: vec3<f32> = vec3(0f);
    var local_21: vec3<f32>;
    var under: vec3<f32>;
    var i_12: i32 = 0i;
    var ahead: f32;
    var at_1: vec2<f32>;
    var below: vec2<f32>;
    var lies: vec3<f32>;
    var seenMax: f32;
    var bounce: vec3<f32>;
    var rimCol: vec3<f32>;
    var differs: vec3<f32>;
    var much: f32;
    var hue: vec3<f32>;
    var band_1: f32;
    var mirror: f32;
    var glassL: f32;
    var glowHere: f32;
    var local_22: f32;
    var white: f32;
    var toLight: f32;
    var along: f32;
    var col: vec4<f32>;

    let _e20 = pre;
    if _e20 {
        let _e21 = gl_FragCoord_1;
        let _e26 = params.slot[122];
        let _e32 = params.slot[122];
        let _e38 = params.slot[0];
        let _e41 = gl_FragCoord_1;
        let _e46 = params.slot[122];
        let _e52 = params.slot[122];
        local_5 = (vec2<f32>(((_e21.x - _e26.x) * _e32.z), (_e38.y - ((_e41.y - _e46.y) * _e52.w))) * 0f);
    } else {
        let _e60 = gl_FragCoord_1;
        let _e65 = params.slot[122];
        let _e71 = params.slot[122];
        let _e77 = params.slot[0];
        let _e80 = gl_FragCoord_1;
        let _e85 = params.slot[122];
        let _e91 = params.slot[122];
        local_5 = vec2<f32>(((_e60.x - _e65.x) * _e71.z), (_e77.y - ((_e80.y - _e85.y) * _e91.w)));
    }
    let _e97 = local_5;
    fc = _e97;
    let _e99 = pre;
    if _e99 {
        let _e108 = params.slot[5];
        local_6 = (1f + (0f * _e108.x));
    } else {
        local_6 = 1f;
    }
    let _e114 = local_6;
    frostReach = _e114;
    let _e116 = fc;
    let _e121 = params.slot[0];
    let _e124 = fc;
    px = vec2<f32>(_e116.x, (_e121.y - _e124.y));
    let _e129 = px;
    let _e133 = params.slot[4];
    let _e140 = params.slot[1];
    local_7 = ((_e129 / vec2(_e133.x)) - _e140.xy);
    let _e144 = local_7;
    let _e145 = shape(_e144);
    dist = _e145;
    let _e152 = dist;
    mine = _e152;
    let _e173 = params.slot[7];
    bevel_2 = _e173.x;
    let _e179 = params.slot[44];
    refract = _e179.x;
    let _e185 = params.slot[49];
    blurShift = _e185.x;
    let _e191 = params.slot[30];
    shadowAmount = _e191.x;
    let _e197 = params.slot[31];
    shadowSoft = _e197.x;
    let _e203 = params.slot[32];
    shadowOffset = _e203.x;
    let _e206 = local_7;
    let _e211 = params.slot[2];
    ny = (_e206.y / _e211.y);
    let _e216 = local_7;
    let _e221 = params.slot[8];
    let _e227 = params.slot[2];
    nx = ((_e216.x - _e221.x) / _e227.x);
    let _e232 = local_7;
    ly = _e232.y;
    let _e238 = params.slot[3];
    lightDir = _e238.xy;
    let _e244 = params.slot[38];
    lineColor = _e244.xyz;
    let _e251 = params.slot[39];
    let _e257 = params.slot[40];
    lineAlpha = (step(0.0001f, _e251.x) * _e257.x);
    let _e264 = params.slot[39];
    lineWidth = _e264.x;
    let _e270 = params.slot[73];
    let _e275 = params.slot[72];
    let _e280 = params.slot[77];
    mirrorShape = vec3<f32>(_e270.z, _e275.x, _e280.x);
    if false {
        {
            let _e293 = local_7;
            let _e294 = selfShape(_e293);
            mine = _e294;
            let _e302 = params.slot[7];
            sumBevel = _e302.x;
            let _e308 = params.slot[44];
            sumRefract = _e308.x;
            let _e314 = params.slot[30];
            let _e319 = params.slot[31];
            let _e324 = params.slot[32];
            sumShadow = vec3<f32>(_e314.x, _e319.x, _e324.x);
            let _e328 = ny;
            let _e329 = nx;
            let _e330 = ly;
            sumPlace = vec3<f32>(_e328, _e329, _e330);
            let _e336 = params.slot[3];
            sumDir = _e336.xy;
            let _e342 = params.slot[38];
            let _e344 = lineAlpha;
            sumLine = (_e342.xyz * _e344);
            let _e347 = lineAlpha;
            sumAlpha = _e347;
            let _e352 = params.slot[39];
            let _e354 = lineAlpha;
            sumWidth = (_e352.x * _e354);
            let _e357 = mirrorShape;
            sumMirror = _e357;
            loop {
                let _e367 = i_7;
                if !((_e367 < 4i)) {
                    break;
                }
                {
                    let _e374 = i_7;
                    if (f32(_e374) >= 0f) {
                        break;
                    }
                    let _e378 = i_7;
                    let _e379 = local_7;
                    let _e380 = nearBox(_e378, _e379);
                    d_11 = _e380;
                    let _e382 = i_7;
                    let _e384 = d_11;
                    nearD[_e382] = _e384;
                    let _e385 = nearest;
                    let _e386 = d_11;
                    nearest = min(_e385, _e386);
                    let _e389 = mine;
                    let _e390 = d_11;
                    let _e393 = i_7;
                    let _e397 = params.slot[(84i + _e393)];
                    t_2 = clamp((0.5f + ((_e389 - _e390) / max(_e397.z, 0.001f))), 0f, 1f);
                    let _e407 = i_7;
                    let _e409 = t_2;
                    nearT[_e407] = _e409;
                    let _e410 = t_2;
                    let _e412 = t_2;
                    r_6 = (_e410 / max((1f - _e412), 0.0001f));
                    let _e418 = nearTotal;
                    let _e419 = r_6;
                    nearTotal = (_e418 + _e419);
                    let _e422 = i_7;
                    let _e426 = params.slot[(80i + _e422)];
                    n_1 = _e426;
                    let _e428 = sumScale;
                    let _e429 = r_6;
                    let _e431 = i_7;
                    let _e435 = params.slot[(100i + _e431)];
                    sumScale = (_e428 + (_e429 * _e435.w));
                    let _e439 = sumBevel;
                    let _e440 = r_6;
                    let _e442 = i_7;
                    let _e446 = params.slot[(84i + _e442)];
                    sumBevel = (_e439 + (_e440 * _e446.w));
                    let _e450 = sumRefract;
                    let _e451 = r_6;
                    let _e453 = i_7;
                    let _e457 = params.slot[(96i + _e453)];
                    sumRefract = (_e450 + (_e451 * _e457.x));
                    let _e461 = sumShadow;
                    let _e462 = r_6;
                    let _e464 = i_7;
                    let _e468 = params.slot[(100i + _e464)];
                    sumShadow = (_e461 + (_e462 * _e468.xyz));
                    let _e472 = sumPlace;
                    let _e473 = r_6;
                    let _e474 = local_7;
                    let _e476 = n_1;
                    let _e479 = n_1;
                    let _e482 = local_7;
                    let _e484 = n_1;
                    let _e487 = n_1;
                    let _e490 = local_7;
                    let _e492 = n_1;
                    sumPlace = (_e472 + (_e473 * vec3<f32>(((_e474.y - _e476.y) / _e479.w), ((_e482.x - _e484.x) / _e487.z), (_e490.y - _e492.y))));
                    let _e498 = sumDir;
                    let _e499 = r_6;
                    let _e501 = i_7;
                    let _e505 = params.slot[(96i + _e501)];
                    let _e509 = i_7;
                    let _e513 = params.slot[(96i + _e509)];
                    sumDir = (_e498 + (_e499 * vec2<f32>(cos(_e505.w), sin(_e513.w))));
                    let _e520 = i_7;
                    let _e524 = params.slot[(92i + _e520)];
                    a_4 = _e524.w;
                    let _e527 = sumLine;
                    let _e528 = r_6;
                    let _e529 = a_4;
                    let _e532 = i_7;
                    let _e536 = params.slot[(92i + _e532)];
                    sumLine = (_e527 + ((_e528 * _e529) * _e536.xyz));
                    let _e540 = sumAlpha;
                    let _e541 = r_6;
                    let _e542 = a_4;
                    sumAlpha = (_e540 + (_e541 * _e542));
                    let _e545 = sumWidth;
                    let _e546 = r_6;
                    let _e547 = a_4;
                    let _e550 = i_7;
                    let _e554 = params.slot[(96i + _e550)];
                    sumWidth = (_e545 + ((_e546 * _e547) * _e554.z));
                    let _e558 = sumMirror;
                    let _e559 = r_6;
                    let _e561 = i_7;
                    let _e565 = params.slot[(104i + _e561)];
                    sumMirror = (_e558 + (_e559 * _e565.xyz));
                    let _e570 = i_7;
                    let _e574 = params.slot[(116i + _e570)];
                    let _e577 = d_11;
                    let _e578 = mine;
                    let _e586 = params.slot[2];
                    let _e592 = params.slot[120];
                    join = (_e574.y * exp((-(max((_e577 - _e578), 0f)) / max((_e586.y * _e592.x), 0.5f))));
                    let _e601 = r_6;
                    let _e603 = join;
                    apart = (_e601 * (1f - _e603));
                    let _e607 = apartAll;
                    let _e608 = apart;
                    apartAll = (_e607 + _e608);
                    let _e610 = local_7;
                    let _e612 = i_7;
                    let _e616 = params.slot[(108i + _e612)];
                    let _e620 = i_7;
                    let _e624 = params.slot[(108i + _e620)];
                    gd = ((_e610 - _e616.xy) / vec2(max(_e624.z, 1f)));
                    let _e632 = i_7;
                    let _e636 = params.slot[(108i + _e632)];
                    let _e638 = gd;
                    let _e639 = gd;
                    glow = (_e636.w * exp(-(dot(_e638, _e639))));
                    let _e646 = i_7;
                    let _e650 = params.slot[(112i + _e646)];
                    let _e653 = local_7;
                    let _e655 = i_7;
                    let _e659 = params.slot[(112i + _e655)];
                    let _e664 = i_7;
                    let _e668 = params.slot[(112i + _e664)];
                    light = (_e650.w * max((1f - (length((_e653 - _e659.xy)) / max(_e668.z, 0.001f))), 0f));
                    let _e678 = glowNear;
                    let _e679 = apart;
                    let _e680 = glow;
                    glowNear = (_e678 + (_e679 * _e680));
                    let _e683 = lightNear;
                    let _e684 = apart;
                    let _e685 = light;
                    lightNear = (_e683 + (_e684 * _e685));
                    let _e688 = glowJoined;
                    let _e689 = join;
                    let _e690 = glow;
                    glowJoined = (_e688 + (_e689 * _e690));
                    let _e693 = lightJoined;
                    let _e694 = join;
                    let _e695 = light;
                    lightJoined = (_e693 + (_e694 * _e695));
                }
                continuing {
                    let _e371 = i_7;
                    i_7 = (_e371 + 1i);
                }
            }
            let _e698 = mine;
            let _e699 = nearest;
            side = (_e698 - _e699);
            let _e702 = side;
            let _e707 = params.slot[5];
            share = clamp((0.5f - (_e702 / (4f * _e707.x))), 0f, 1f);
            let _e715 = sumScale;
            let _e716 = nearTotal;
            scale = (_e715 / _e716);
            let _e718 = sumBevel;
            let _e719 = nearTotal;
            bevel_2 = (_e718 / _e719);
            let _e721 = sumRefract;
            let _e722 = nearTotal;
            refract = (_e721 / _e722);
            let _e727 = params.slot[49];
            let _e729 = scale;
            blurShift = (_e727.x + log2(max(_e729, 0.001f)));
            let _e734 = sumShadow;
            let _e736 = nearTotal;
            shadowAmount = (_e734.x / _e736);
            let _e738 = sumShadow;
            let _e740 = nearTotal;
            shadowSoft = (_e738.y / _e740);
            let _e742 = sumShadow;
            let _e744 = nearTotal;
            shadowOffset = (_e742.z / _e744);
            let _e746 = sumPlace;
            let _e748 = nearTotal;
            ny = (_e746.x / _e748);
            let _e750 = sumPlace;
            let _e752 = nearTotal;
            nx = (_e750.y / _e752);
            let _e754 = sumPlace;
            let _e756 = nearTotal;
            ly = (_e754.z / _e756);
            let _e758 = sumDir;
            let _e759 = sumDir;
            if (dot(_e758, _e759) > 0.000001f) {
                let _e763 = sumDir;
                lightDir = normalize(_e763);
            }
            let _e765 = sumAlpha;
            let _e766 = nearTotal;
            lineAlpha = (_e765 / _e766);
            let _e768 = sumAlpha;
            if (_e768 > 0.0001f) {
                {
                    let _e771 = sumLine;
                    let _e772 = sumAlpha;
                    lineColor = (_e771 / vec3(_e772));
                    let _e775 = sumWidth;
                    let _e776 = sumAlpha;
                    lineWidth = (_e775 / _e776);
                }
            }
            let _e778 = sumMirror;
            let _e779 = nearTotal;
            mirrorShape = (_e778 / vec3(_e779));
            let _e782 = glowNear;
            let _e783 = nearTotal;
            let _e785 = glowJoined;
            glowNear = ((_e782 / _e783) + _e785);
            let _e787 = lightNear;
            let _e788 = nearTotal;
            let _e790 = lightJoined;
            lightNear = ((_e787 / _e788) + _e790);
            let _e793 = apartAll;
            let _e794 = nearTotal;
            ownLight = (1f - (_e793 / _e794));
        }
    }
    let _e800 = ny;
    vFade = ((smoothstep(-0.1f, 0.9f, _e800) * 0.92f) + 0.08f);
    let _e809 = scale;
    let _e812 = scale;
    let _e814 = dist;
    let _e820 = params.slot[33];
    outside = mix(smoothstep((-4f * _e809), (14f * _e812), _e814), 1f, _e820.x);
    let _e827 = scale;
    let _e829 = shadowSoft;
    let _e830 = local_7;
    let _e832 = shadowOffset;
    let _e835 = caster((_e830 - vec2<f32>(0f, _e832)));
    near = (1f - smoothstep((-6f * _e827), _e829, _e835));
    let _e842 = scale;
    let _e844 = shadowSoft;
    let _e847 = local_7;
    let _e849 = shadowOffset;
    let _e854 = caster((_e847 - vec2<f32>(0f, (_e849 * 1.6f))));
    far = (1f - smoothstep((-10f * _e842), (_e844 * 1.5f), _e854));
    let _e858 = px;
    let _e860 = px;
    let _e866 = params.slot[0];
    let _e869 = px;
    let _e875 = params.slot[0];
    let _e878 = px;
    border = min(min(_e858.x, _e860.y), min((_e866.x - _e869.x), (_e875.y - _e878.y)));
    let _e884 = near;
    let _e885 = far;
    let _e887 = shadowAmount;
    let _e889 = vFade;
    let _e891 = outside;
    let _e898 = border;
    sh = (clamp(((((_e884 + _e885) * _e887) * _e889) * _e891), 0f, 0.85f) * smoothstep(0f, 14f, _e898));
    if false {
        {
            loop {
                let _e909 = i_8;
                if !((_e909 < 4i)) {
                    break;
                }
                {
                    let _e916 = i_8;
                    if (f32(_e916) >= 0f) {
                        break;
                    }
                    let _e921 = i_8;
                    let _e925 = params.slot[(80i + _e921)];
                    n_2 = _e925;
                    let _e927 = n_2;
                    let _e932 = params.slot[8];
                    let _e939 = params.slot[2];
                    let _e943 = n_2;
                    gapX = ((abs((_e927.x - _e932.x)) - _e939.x) - _e943.z);
                    let _e947 = n_2;
                    let _e953 = params.slot[2];
                    let _e957 = n_2;
                    gapY = ((abs(_e947.y) - _e953.y) - _e957.w);
                    let _e961 = stacked;
                    let _e964 = gapY;
                    let _e965 = gapX;
                    let _e970 = params.slot[2];
                    let _e973 = n_2;
                    stacked = max(_e961, smoothstep(0f, 1f, ((_e964 - _e965) / max(min(_e970.y, _e973.w), 0.001f))));
                }
                continuing {
                    let _e913 = i_8;
                    i_8 = (_e913 + 1i);
                }
            }
            let _e981 = stacked;
            if (_e981 > 0f) {
                {
                    let _e991 = params.slot[65];
                    alone = (false && (_e991.z > 0.5f));
                    let _e997 = local_7;
                    let _e1002 = params.slot[32];
                    nearAt = (_e997 - vec2<f32>(0f, _e1002.x));
                    let _e1007 = local_7;
                    let _e1012 = params.slot[32];
                    farAt = (_e1007 - vec2<f32>(0f, (_e1012.x * 1.6f)));
                    let _e1025 = params.slot[31];
                    let _e1027 = alone;
                    if _e1027 {
                        let _e1028 = nearAt;
                        let _e1029 = bodyShape(_e1028);
                        local_8 = _e1029;
                    } else {
                        let _e1030 = nearAt;
                        let _e1031 = selfShape(_e1030);
                        local_8 = _e1031;
                    }
                    let _e1033 = local_8;
                    ownNear = (1f - smoothstep(-6f, _e1025.x, _e1033));
                    let _e1043 = params.slot[31];
                    let _e1047 = alone;
                    if _e1047 {
                        let _e1048 = farAt;
                        let _e1049 = bodyShape(_e1048);
                        local_9 = _e1049;
                    } else {
                        let _e1050 = farAt;
                        let _e1051 = selfShape(_e1050);
                        local_9 = _e1051;
                    }
                    let _e1053 = local_9;
                    ownFar = (1f - smoothstep(-10f, (_e1043.x * 1.5f), _e1053));
                    let _e1060 = local_7;
                    let _e1065 = params.slot[2];
                    ownFade = ((smoothstep(-0.1f, 0.9f, (_e1060.y / _e1065.y)) * 0.92f) + 0.08f);
                    let _e1078 = mine;
                    let _e1084 = params.slot[33];
                    ownOutside = mix(smoothstep(-4f, 14f, _e1078), 1f, _e1084.x);
                    let _e1088 = ownNear;
                    let _e1089 = ownFar;
                    let _e1094 = params.slot[30];
                    let _e1097 = ownFade;
                    let _e1099 = ownOutside;
                    let _e1106 = border;
                    own = (clamp(((((_e1088 + _e1089) * _e1094.x) * _e1097) * _e1099), 0f, 0.85f) * smoothstep(0f, 14f, _e1106));
                    let _e1110 = sh;
                    let _e1111 = own;
                    let _e1112 = stacked;
                    sh = mix(_e1110, _e1111, _e1112);
                }
            }
        }
    }
    let _e1119 = sh;
    let _e1121 = dim((1f - _e1119));
    outsideCol = vec4<f32>(0f, 0f, 0f, (1f - _e1121));
    let _e1130 = params.slot[60];
    if (_e1130.w > 0f) {
        {
            let _e1134 = local_7;
            let _e1138 = params.slot[60];
            let _e1144 = params.slot[60];
            gd_1 = ((_e1134 - _e1138.xy) / vec2(max(_e1144.z, 1f)));
            let _e1154 = params.slot[60];
            let _e1156 = gd_1;
            let _e1157 = gd_1;
            glowAt = (_e1154.w * exp(-(dot(_e1156, _e1157))));
            if false {
                {
                    if false {
                        let _e1170 = local_7;
                        let _e1174 = params.slot[19];
                        let _e1180 = params.slot[19];
                        let _e1184 = roundRect((_e1170 - _e1174.xy), _e1180.zw, 0f);
                        local_10 = _e1184;
                    } else {
                        let _e1185 = local_7;
                        let _e1189 = params.slot[8];
                        let _e1197 = params.slot[11];
                        let _e1198 = bodyRect((_e1185 - vec2<f32>(_e1189.x, 0f)), _e1197);
                        local_10 = _e1198;
                    }
                    let _e1200 = local_10;
                    edgeDist = _e1200;
                    let _e1202 = glowAt;
                    let _e1206 = edgeDist;
                    let _e1216 = border;
                    halo = (((_e1202 * 0f) * exp((-(max(_e1206, 0f)) / 28f))) * smoothstep(0f, 14f, _e1216));
                    let _e1223 = params.slot[36];
                    pageL = max(dot(_e1223.xyz, vec3<f32>(0.2126f, 0.7152f, 0.0722f)), 0.0001f);
                    let _e1236 = params.slot[36];
                    let _e1242 = params.slot[36];
                    let _e1249 = params.slot[36];
                    pageMax = max(max(_e1236.x, _e1242.y), _e1249.z);
                    let _e1254 = pageL;
                    let _e1257 = halo;
                    let _e1261 = pageL;
                    let _e1265 = pageMax;
                    let _e1268 = pageMax;
                    cover = clamp(((((pow(_e1254, (1f / (1f + _e1257))) / _e1261) - 1f) * _e1265) / max((1f - _e1268), 0.001f)), 0f, 1f);
                    let _e1280 = params.slot[36];
                    let _e1282 = pageMax;
                    let _e1287 = cover;
                    let _e1288 = ((_e1280.xyz / vec3(max(_e1282, 0.001f))) * _e1287);
                    let _e1289 = cover;
                    let _e1290 = outsideCol;
                    let _e1293 = cover;
                    outsideCol = vec4<f32>(_e1288.x, _e1288.y, _e1288.z, (_e1289 + (_e1290.w * (1f - _e1293))));
                }
            }
        }
    }
    let _e1301 = dist;
    let _e1302 = fwidth(_e1301);
    aa = max(_e1302, 0.0001f);
    let _e1307 = aa;
    let _e1309 = aa;
    let _e1310 = dist;
    mask = (1f - smoothstep(-(_e1307), _e1309, _e1310));
    if false {
        {
            let _e1319 = outsideCol;
            let _e1320 = stacked;
            if (_e1320 > 0f) {
                let _e1323 = share;
                let _e1325 = stacked;
                local_11 = mix(_e1323, 1f, _e1325);
            } else {
                let _e1327 = share;
                local_11 = _e1327;
            }
            let _e1329 = local_11;
            outsideCol = (_e1319 * _e1329);
            let _e1335 = params.slot[69];
            fade = (4f * _e1335.x);
            loop {
                let _e1341 = i_9;
                if !((_e1341 < 4i)) {
                    break;
                }
                {
                    let _e1348 = i_9;
                    if (f32(_e1348) >= 0f) {
                        break;
                    }
                    let _e1352 = mine;
                    let _e1353 = i_9;
                    let _e1355 = nearD[_e1353];
                    s_2 = (_e1352 - _e1355);
                    let _e1359 = i_9;
                    let _e1363 = params.slot[(116i + _e1359)];
                    if (_e1363.x > 0.5f) {
                        let _e1368 = cover_1;
                        let _e1369 = s_2;
                        let _e1370 = fade;
                        let _e1375 = params.slot[5];
                        cover_1 = (_e1368 * step(_e1369, (_e1370 + (2f * _e1375.x))));
                    } else {
                        let _e1381 = cover_1;
                        let _e1382 = fade;
                        let _e1383 = fade;
                        let _e1385 = s_2;
                        cover_1 = (_e1381 * smoothstep(_e1382, -(_e1383), _e1385));
                    }
                }
                continuing {
                    let _e1345 = i_9;
                    i_9 = (_e1345 + 1i);
                }
            }
            let _e1388 = cover_1;
            let _e1391 = pre;
            if ((_e1388 <= 0f) && !(_e1391)) {
                {
                    let _e1394 = outsideCol;
                    let _e1396 = mask;
                    outColor = (_e1394 * (1f - _e1396));
                    return;
                }
            }
        }
    }
    let _e1399 = mask;
    let _e1402 = pre;
    if ((_e1399 <= 0f) && !(_e1402)) {
        {
            let _e1405 = outsideCol;
            outColor = _e1405;
            return;
        }
    }
    if false {
        let _e1416 = local_7;
        let _e1420 = params.slot[8];
        let _e1428 = params.slot[11];
        let _e1429 = bodyRect((_e1416 - vec2<f32>(_e1420.x, 0f)), _e1428);
        lit = (1f - smoothstep(-2f, 8f, _e1429));
    }
    let _e1433 = lit;
    let _e1438 = params.slot[65];
    own_1 = ((1f - _e1433) * _e1438.z);
    let _e1445 = params.slot[50];
    let _e1450 = params.slot[64];
    let _e1452 = own_1;
    frostCover = mix(_e1445.x, _e1450.x, _e1452);
    let _e1459 = params.slot[64];
    let _e1461 = own_1;
    frostBlur = mix(0f, _e1459.y, _e1461);
    let _e1467 = params.slot[55];
    let _e1472 = params.slot[64];
    let _e1474 = own_1;
    bendCurve = mix(_e1467.x, _e1472.z, _e1474);
    let _e1480 = params.slot[56];
    let _e1485 = params.slot[64];
    let _e1487 = own_1;
    edgeBand = mix(_e1480.x, _e1485.w, _e1487);
    let _e1491 = scale;
    e = (1.25f * _e1491);
    let _e1494 = local_7;
    let _e1495 = bevel_2;
    let _e1496 = height(_e1494, _e1495);
    h_2 = _e1496;
    let _e1498 = local_7;
    let _e1499 = e;
    let _e1503 = bevel_2;
    let _e1504 = height((_e1498 + vec2<f32>(_e1499, 0f)), _e1503);
    let _e1505 = h_2;
    let _e1507 = local_7;
    let _e1509 = e;
    let _e1512 = bevel_2;
    let _e1513 = height((_e1507 + vec2<f32>(0f, _e1509)), _e1512);
    let _e1514 = h_2;
    let _e1517 = e;
    grad = (vec2<f32>((_e1504 - _e1505), (_e1513 - _e1514)) / vec2(_e1517));
    let _e1521 = grad;
    let _e1525 = scale;
    let _e1526 = ((-(_e1521) * 42f) * _e1525);
    normal = normalize(vec3<f32>(_e1526.x, _e1526.y, 1f));
    let _e1534 = h_2;
    depth = clamp((1f - _e1534), 0f, 1f);
    let _e1542 = bevel_2;
    let _e1543 = edgeBand;
    let _e1545 = dist;
    edge = (1f - smoothstep(0f, (_e1542 * _e1543), -(_e1545)));
    let _e1550 = local_7;
    let _e1551 = e;
    let _e1555 = shape((_e1550 + vec2<f32>(_e1551, 0f)));
    let _e1556 = dist;
    let _e1558 = local_7;
    let _e1560 = e;
    let _e1563 = shape((_e1558 + vec2<f32>(0f, _e1560)));
    let _e1564 = dist;
    dir = normalize((vec2<f32>((_e1555 - _e1556), (_e1563 - _e1564)) + vec2(0.000001f)));
    if false {
        {
            let _e1581 = local_7;
            let _e1582 = field(_e1581);
            fd = _e1582;
            let _e1584 = local_7;
            let _e1585 = e;
            let _e1589 = field((_e1584 + vec2<f32>(_e1585, 0f)));
            let _e1590 = fd;
            let _e1592 = local_7;
            let _e1594 = e;
            let _e1597 = field((_e1592 + vec2<f32>(0f, _e1594)));
            let _e1598 = fd;
            way = normalize((vec2<f32>((_e1589 - _e1590), (_e1597 - _e1598)) + vec2(0.000001f)));
            let _e1606 = dist;
            x = clamp((-(_e1606) / 0f), 0f, 1f);
            let _e1619 = x;
            let _e1621 = x;
            pull = (0f * (1f - sqrt(((2f - _e1619) * _e1621))));
            let _e1630 = params.slot[1];
            let _e1635 = params.slot[8];
            middle = (_e1630.xy + vec2<f32>(_e1635.x, 0f));
            let _e1641 = middle;
            let _e1642 = local_7;
            let _e1646 = params.slot[8];
            let _e1656 = way;
            let _e1657 = pull;
            base = ((_e1641 + ((_e1642 - vec2<f32>(_e1646.x, 0f)) / vec2(0f))) - (_e1656 * _e1657));
            let _e1661 = way;
            let _e1662 = pull;
            spread_2 = ((_e1661 * _e1662) * 0f);
            let _e1668 = spread_2;
            let _e1669 = spread_2;
            let _e1674 = params.slot[4];
            let _e1680 = params.slot[4];
            split_2 = (((dot(_e1668, _e1669) * _e1674.x) * _e1680.x) >= 0.04f);
            let _e1686 = frostBlur;
            let _e1689 = dist;
            let _e1690 = frostReach;
            if ((_e1686 > 0f) && (_e1689 < _e1690)) {
                {
                    let _e1693 = dist;
                    let _e1694 = frostDeep(_e1693);
                    deep = _e1694;
                    let _e1696 = deep;
                    if (_e1696 > 0f) {
                        let _e1699 = frostPicture();
                        local_12 = _e1699;
                    } else {
                        local_12 = vec3(0f);
                    }
                    let _e1703 = local_12;
                    frost = _e1703;
                    let _e1705 = deep;
                    if (_e1705 < 1f) {
                        {
                            let _e1708 = split_2;
                            if _e1708 {
                                let _e1709 = base;
                                let _e1710 = spread_2;
                                let _e1714 = frostBlur;
                                let _e1715 = frosted((_e1709 + (_e1710 * 0.7778f)), _e1714);
                                let _e1717 = base;
                                let _e1718 = frostBlur;
                                let _e1719 = frosted(_e1717, _e1718);
                                let _e1721 = base;
                                let _e1722 = spread_2;
                                let _e1726 = frostBlur;
                                let _e1727 = frosted((_e1721 - (_e1722 * 0.7778f)), _e1726);
                                local_13 = vec3<f32>(_e1715.x, _e1719.y, _e1727.z);
                            } else {
                                let _e1730 = base;
                                let _e1731 = frostBlur;
                                let _e1732 = frosted(_e1730, _e1731);
                                local_13 = _e1732;
                            }
                            let _e1734 = local_13;
                            here = _e1734;
                            let _e1736 = here;
                            let _e1737 = frost;
                            let _e1738 = deep;
                            frost = mix(_e1736, _e1737, vec3(_e1738));
                        }
                    }
                    let _e1741 = pre;
                    if _e1741 {
                        {
                            let _e1742 = frost;
                            outColor = vec4<f32>(_e1742.x, _e1742.y, _e1742.z, 1f);
                            return;
                        }
                    }
                    let _e1748 = frost;
                    glass = _e1748;
                }
            } else {
                let _e1749 = split_2;
                if _e1749 {
                    {
                        let _e1750 = spread_2;
                        let _e1755 = params.slot[4];
                        wide = max(log2(max(((length(_e1750) * _e1755.x) / 3f), 1f)), 0f);
                        let _e1766 = base;
                        let _e1767 = spread_2;
                        let _e1769 = toUv((_e1766 + _e1767));
                        let _e1770 = wide;
                        let _e1771 = backdrop(_e1769, _e1770);
                        a_5 = _e1771;
                        let _e1773 = base;
                        let _e1774 = spread_2;
                        let _e1778 = toUv((_e1773 + (_e1774 * 0.6667f)));
                        let _e1779 = wide;
                        let _e1780 = backdrop(_e1778, _e1779);
                        b_4 = _e1780;
                        let _e1782 = base;
                        let _e1783 = spread_2;
                        let _e1787 = toUv((_e1782 + (_e1783 * 0.3333f)));
                        let _e1788 = wide;
                        let _e1789 = backdrop(_e1787, _e1788);
                        c_2 = _e1789;
                        let _e1791 = base;
                        let _e1792 = toUv(_e1791);
                        let _e1793 = wide;
                        let _e1794 = backdrop(_e1792, _e1793);
                        d_12 = _e1794;
                        let _e1796 = base;
                        let _e1797 = spread_2;
                        let _e1801 = toUv((_e1796 - (_e1797 * 0.3333f)));
                        let _e1802 = wide;
                        let _e1803 = backdrop(_e1801, _e1802);
                        f_3 = _e1803;
                        let _e1805 = base;
                        let _e1806 = spread_2;
                        let _e1810 = toUv((_e1805 - (_e1806 * 0.6667f)));
                        let _e1811 = wide;
                        let _e1812 = backdrop(_e1810, _e1811);
                        g = _e1812;
                        let _e1814 = base;
                        let _e1815 = spread_2;
                        let _e1817 = toUv((_e1814 - _e1815));
                        let _e1818 = wide;
                        let _e1819 = backdrop(_e1817, _e1818);
                        k_9 = _e1819;
                        let _e1821 = a_5;
                        let _e1823 = b_4;
                        let _e1828 = c_2;
                        let _e1835 = b_4;
                        let _e1839 = c_2;
                        let _e1844 = d_12;
                        let _e1847 = f_3;
                        let _e1852 = g;
                        let _e1859 = f_3;
                        let _e1863 = g;
                        let _e1868 = k_9;
                        glass = vec3<f32>((((_e1821.x + (_e1823.x * 0.6667f)) + (_e1828.x * 0.3333f)) * 0.5f), ((((((_e1835.y * 0.3333f) + (_e1839.y * 0.6667f)) + _e1844.y) + (_e1847.y * 0.6667f)) + (_e1852.y * 0.3333f)) / 3f), ((((_e1859.z * 0.3333f) + (_e1863.z * 0.6667f)) + _e1868.z) * 0.5f));
                    }
                } else {
                    {
                        let _e1874 = base;
                        let _e1875 = toUv(_e1874);
                        let _e1877 = backdrop(_e1875, 0f);
                        glass = _e1877;
                    }
                }
            }
            let _e1881 = params.slot[54];
            if (_e1881.x != 1f) {
                let _e1885 = glass;
                let _e1892 = glass;
                let _e1896 = params.slot[54];
                glass = max(mix(vec3(dot(_e1885, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e1892, vec3(_e1896.x)), vec3(0f));
            }
        }
    } else {
        if false {
            {
                let _e1916 = dist;
                let _e1917 = radialRatio(_e1916);
                ratio = _e1917;
                let _e1922 = params.slot[49];
                sharpLod = max(_e1922.x, 0f);
                let _e1930 = dist;
                let _e1931 = frostReach;
                if (false && (_e1930 < _e1931)) {
                    {
                        let _e1934 = dist;
                        let _e1935 = frostDeep(_e1934);
                        deep_1 = _e1935;
                        let _e1937 = deep_1;
                        if (_e1937 > 0f) {
                            let _e1940 = frostPicture();
                            local_14 = _e1940;
                        } else {
                            local_14 = vec3(0f);
                        }
                        let _e1944 = local_14;
                        frost_1 = _e1944;
                        let _e1946 = deep_1;
                        if (_e1946 < 1f) {
                            let _e1949 = local_7;
                            let _e1950 = dist;
                            let _e1956 = params.slot[53];
                            let _e1958 = ratio;
                            let _e1963 = frostedRadial(_e1949, _e1950, (0f * mix(1f, _e1956.x, pow(_e1958, 1.3f))));
                            let _e1964 = frost_1;
                            let _e1965 = deep_1;
                            frost_1 = mix(_e1963, _e1964, vec3(_e1965));
                        }
                        let _e1968 = pre;
                        if _e1968 {
                            {
                                let _e1969 = frost_1;
                                outColor = vec4<f32>(_e1969.x, _e1969.y, _e1969.z, 1f);
                                return;
                            }
                        }
                        let _e1978 = params.slot[52];
                        if (_e1978.x < 1f) {
                            let _e1985 = params.slot[1];
                            let _e1987 = local_7;
                            let _e1989 = local_7;
                            let _e1990 = dist;
                            let _e1991 = radialBend(_e1989, _e1990);
                            let _e1995 = params.slot[46];
                            let _e1999 = sharpLod;
                            let _e2000 = bent((_e1985.xy + _e1987), _e1991, (_e1995.x * 0.35f), _e1999);
                            let _e2001 = frost_1;
                            let _e2005 = params.slot[52];
                            local_15 = mix(_e2000, _e2001, vec3(_e2005.x));
                        } else {
                            let _e2009 = frost_1;
                            local_15 = _e2009;
                        }
                        let _e2011 = local_15;
                        glass = _e2011;
                    }
                } else {
                    {
                        let _e2015 = params.slot[1];
                        let _e2017 = local_7;
                        let _e2019 = local_7;
                        let _e2020 = dist;
                        let _e2021 = radialBend(_e2019, _e2020);
                        let _e2025 = params.slot[46];
                        let _e2029 = sharpLod;
                        let _e2030 = bent((_e2015.xy + _e2017), _e2021, (_e2025.x * 0.35f), _e2029);
                        glass = _e2030;
                    }
                }
                let _e2034 = params.slot[54];
                if (_e2034.x != 1f) {
                    let _e2038 = glass;
                    let _e2045 = glass;
                    let _e2049 = params.slot[54];
                    glass = max(mix(vec3(dot(_e2038, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e2045, vec3(_e2049.x)), vec3(0f));
                }
            }
        } else {
            if true {
                {
                    let _e2059 = edge;
                    bendEdge = _e2059;
                    let _e2061 = dir;
                    bendDir = _e2061;
                    let _e2066 = params.slot[9];
                    if (_e2066.x > 0f) {
                        {
                            let _e2070 = local_7;
                            let _e2071 = field(_e2070);
                            fd_1 = _e2071;
                            let _e2073 = local_7;
                            let _e2074 = e;
                            let _e2078 = field((_e2073 + vec2<f32>(_e2074, 0f)));
                            let _e2079 = fd_1;
                            let _e2081 = local_7;
                            let _e2083 = e;
                            let _e2086 = field((_e2081 + vec2<f32>(0f, _e2083)));
                            let _e2087 = fd_1;
                            bendDir = normalize((vec2<f32>((_e2078 - _e2079), (_e2086 - _e2087)) + vec2(0.000001f)));
                            let _e2099 = params.slot[9];
                            let _e2101 = fd_1;
                            bendEdge = (1f - smoothstep(0f, _e2099.x, -(_e2101)));
                        }
                    }
                    let _e2105 = local_7;
                    let _e2109 = params.slot[45];
                    let _e2111 = h_2;
                    magnified = (_e2105 / vec2(((_e2109.x * _e2111) + 1f)));
                    let _e2118 = bendDir;
                    let _e2120 = refract;
                    let _e2122 = bendEdge;
                    let _e2123 = bendCurve;
                    bend_2 = ((-(_e2118) * _e2120) * pow(_e2122, _e2123));
                    let _e2130 = params.slot[46];
                    let _e2135 = own_1;
                    split_3 = ((_e2130.x * 0.35f) * (1f - _e2135));
                    let _e2142 = params.slot[47];
                    let _e2147 = params.slot[48];
                    let _e2149 = bendEdge;
                    let _e2153 = blurShift;
                    lod_6 = max((mix(_e2142.x, _e2147.x, pow(_e2149, 1.3f)) + _e2153), 0f);
                    let _e2161 = params.slot[1];
                    let _e2163 = magnified;
                    at = (_e2161.xy + _e2163);
                    let _e2166 = frostBlur;
                    let _e2169 = dist;
                    let _e2170 = frostReach;
                    if ((_e2166 > 0f) && (_e2169 < _e2170)) {
                        {
                            let _e2173 = dist;
                            let _e2174 = frostDeep(_e2173);
                            deep_2 = _e2174;
                            let _e2176 = deep_2;
                            if (_e2176 > 0f) {
                                let _e2179 = frostPicture();
                                local_16 = _e2179;
                            } else {
                                local_16 = vec3(0f);
                            }
                            let _e2183 = local_16;
                            frost_2 = _e2183;
                            let _e2185 = deep_2;
                            if (_e2185 < 1f) {
                                let _e2188 = at;
                                let _e2189 = bend_2;
                                let _e2191 = frostBlur;
                                let _e2196 = params.slot[53];
                                let _e2198 = bendEdge;
                                let _e2203 = frosted((_e2188 + _e2189), (_e2191 * mix(1f, _e2196.x, pow(_e2198, 1.3f))));
                                let _e2204 = frost_2;
                                let _e2205 = deep_2;
                                frost_2 = mix(_e2203, _e2204, vec3(_e2205));
                            }
                            let _e2208 = pre;
                            if _e2208 {
                                {
                                    let _e2209 = frost_2;
                                    outColor = vec4<f32>(_e2209.x, _e2209.y, _e2209.z, 1f);
                                    return;
                                }
                            }
                            let _e2218 = params.slot[52];
                            if (_e2218.x < 1f) {
                                let _e2222 = at;
                                let _e2223 = bend_2;
                                let _e2224 = split_3;
                                let _e2225 = lod_6;
                                let _e2226 = bent(_e2222, _e2223, _e2224, _e2225);
                                let _e2227 = frost_2;
                                let _e2231 = params.slot[52];
                                local_17 = mix(_e2226, _e2227, vec3(_e2231.x));
                            } else {
                                let _e2235 = frost_2;
                                local_17 = _e2235;
                            }
                            let _e2237 = local_17;
                            glass = _e2237;
                        }
                    } else {
                        {
                            let _e2238 = at;
                            let _e2239 = bend_2;
                            let _e2240 = split_3;
                            let _e2241 = lod_6;
                            let _e2242 = bent(_e2238, _e2239, _e2240, _e2241);
                            glass = _e2242;
                        }
                    }
                    let _e2246 = params.slot[54];
                    let _e2251 = params.slot[66];
                    let _e2253 = own_1;
                    vivid = mix(_e2246.x, _e2251.w, _e2253);
                    let _e2256 = vivid;
                    if (_e2256 != 1f) {
                        let _e2259 = glass;
                        let _e2266 = glass;
                        let _e2267 = vivid;
                        glass = max(mix(vec3(dot(_e2259, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e2266, vec3(_e2267)), vec3(0f));
                    }
                }
            } else {
                {
                    let _e2276 = params.slot[36];
                    let _e2281 = params.slot[37];
                    let _e2284 = edge;
                    let _e2288 = params.slot[35];
                    glass = mix(_e2276.xyz, _e2281.xyz, vec3((1f - (_e2284 * _e2288.x))));
                }
            }
        }
    }
    let _e2294 = pre;
    if _e2294 {
        {
            outColor = vec4(0f);
            return;
        }
    }
    let _e2301 = ny;
    let _e2305 = nx;
    let _e2313 = params.slot[26];
    let _e2321 = params.slot[27];
    let _e2324 = lit;
    top = ((((((1f - smoothstep(-0.05f, 0.75f, _e2301)) * (1f - (_e2305 * 0.12f))) * _e2313.x) * 0.6f) + _e2321.x) * _e2324);
    let _e2332 = top;
    let _e2336 = dim_1((vec3(1f) - (vec3<f32>(1f, 1f, 0.72f) * _e2332)));
    topDim = _e2336;
    let _e2338 = glass;
    let _e2339 = topDim;
    glass = (_e2338 * _e2339);
    let _e2341 = glass;
    seenThrough = _e2341;
    let _e2343 = glass;
    let _e2347 = params.slot[37];
    let _e2352 = params.slot[66];
    let _e2354 = own_1;
    let _e2357 = frostCover;
    glass = mix(_e2343, mix(_e2347.xyz, _e2352.xyz, vec3(_e2354)), vec3((_e2357 * 1f)));
    if false {
        {
            let _e2369 = glass;
            sumLook = _e2369;
            loop {
                let _e2377 = i_10;
                if !((_e2377 < 4i)) {
                    break;
                }
                {
                    let _e2384 = i_10;
                    if (f32(_e2384) >= 0f) {
                        break;
                    }
                    let _e2389 = i_10;
                    let _e2393 = params.slot[(96i + _e2389)];
                    clearNear = (_e2393.y > 0.5f);
                    let _e2398 = clearNear;
                    if (_e2398 == true) {
                        let _e2403 = i_10;
                        let _e2405 = nearT[_e2403];
                        local_19 = _e2405;
                    } else {
                        let _e2406 = clearNear;
                        if _e2406 {
                            local_18 = 0f;
                        } else {
                            let _e2410 = i_10;
                            let _e2412 = nearT[_e2410];
                            local_18 = min(1f, (2f * _e2412));
                        }
                        let _e2416 = local_18;
                        local_19 = _e2416;
                    }
                    let _e2418 = local_19;
                    t_3 = _e2418;
                    let _e2420 = t_3;
                    let _e2422 = t_3;
                    w_2 = (_e2420 / max((1f - _e2422), 0.0001f));
                    let _e2428 = clearNear;
                    if _e2428 {
                        let _e2429 = seenThrough;
                        let _e2431 = i_10;
                        let _e2435 = params.slot[(88i + _e2431)];
                        let _e2438 = i_10;
                        let _e2442 = params.slot[(88i + _e2438)];
                        local_20 = mix(_e2429, _e2435.xyz, vec3(_e2442.w));
                    } else {
                        let _e2449 = params.slot[36];
                        let _e2452 = i_10;
                        let _e2456 = params.slot[(88i + _e2452)];
                        let _e2459 = edge;
                        let _e2463 = params.slot[35];
                        let _e2469 = topDim;
                        local_20 = (mix(_e2449.xyz, _e2456.xyz, vec3((1f - (_e2459 * _e2463.x)))) * _e2469);
                    }
                    let _e2472 = local_20;
                    look = _e2472;
                    let _e2474 = sumLook;
                    let _e2475 = w_2;
                    let _e2476 = look;
                    sumLook = (_e2474 + (_e2475 * _e2476));
                    let _e2479 = sumW;
                    let _e2480 = w_2;
                    sumW = (_e2479 + _e2480);
                    let _e2482 = sumMirrors;
                    let _e2483 = w_2;
                    let _e2485 = i_10;
                    let _e2489 = params.slot[(104i + _e2485)];
                    sumMirrors = (_e2482 + (_e2483 * _e2489.w));
                }
                continuing {
                    let _e2381 = i_10;
                    i_10 = (_e2381 + 1i);
                }
            }
            let _e2493 = sumLook;
            let _e2494 = sumW;
            glass = (_e2493 / vec3(_e2494));
            let _e2497 = sumMirrors;
            let _e2498 = sumW;
            mirrorShare = (_e2497 / _e2498);
            loop {
                let _e2502 = i_11;
                if !((_e2502 < 4i)) {
                    break;
                }
                {
                    let _e2509 = i_11;
                    if (f32(_e2509) >= 0f) {
                        break;
                    }
                    let _e2513 = mirrorShare;
                    let _e2516 = i_11;
                    let _e2518 = nearT[_e2516];
                    let _e2521 = i_11;
                    let _e2523 = nearT[_e2521];
                    mirrorShare = (_e2513 * (1f - ((4f * _e2518) * (1f - _e2523))));
                }
                continuing {
                    let _e2506 = i_11;
                    i_11 = (_e2506 + 1i);
                }
            }
        }
    }
    let _e2528 = dir;
    up = clamp(-(_e2528.y), 0f, 1f);
    let _e2535 = dir;
    right = clamp(_e2535.x, 0f, 1f);
    let _e2541 = dir;
    left = clamp(-(_e2541.x), 0f, 1f);
    let _e2548 = dir;
    down = clamp(_e2548.y, 0f, 1f);
    let _e2557 = params.slot[25];
    let _e2559 = lit;
    inner = (_e2557.x * _e2559);
    let _e2562 = bevel_2;
    let _e2566 = bevel_2;
    let _e2570 = dist;
    innerBand = smoothstep((_e2562 * -0.19f), (_e2566 * -0.024f), _e2570);
    let _e2573 = glass;
    let _e2575 = innerBand;
    let _e2576 = up;
    let _e2577 = left;
    let _e2581 = right;
    let _e2585 = down;
    let _e2590 = inner;
    let _e2595 = dim((1f - (((_e2575 * (((_e2576 + (_e2577 * 0.6f)) + (_e2581 * 0.3f)) + (_e2585 * 0.15f))) * _e2590) * 2.2f)));
    glass = (_e2573 * _e2595);
    let _e2597 = bevel_2;
    let _e2601 = bevel_2;
    let _e2605 = dist;
    deepBand = smoothstep((_e2597 * -0.73f), (_e2601 * -0.13f), _e2605);
    let _e2608 = glass;
    let _e2610 = deepBand;
    let _e2611 = left;
    let _e2613 = inner;
    let _e2618 = dim((1f - (((_e2610 * _e2611) * _e2613) * 2f)));
    glass = (_e2608 * _e2618);
    let _e2620 = dist;
    let _e2621 = bevel_2;
    let _e2625 = bevel_2;
    hx = ((_e2620 + (_e2621 * 0.45f)) / (_e2625 * 0.26f));
    let _e2630 = hx;
    let _e2632 = hx;
    ring = exp((-(_e2630) * _e2632));
    let _e2636 = glass;
    let _e2638 = ring;
    let _e2639 = right;
    let _e2642 = up;
    let _e2646 = left;
    let _e2650 = down;
    let _e2655 = inner;
    let _e2660 = dim((1f - (((_e2638 * ((((_e2639 * 0.9f) + (_e2642 * 0.5f)) + (_e2646 * 0.4f)) + (_e2650 * 0.3f))) * _e2655) * 1.5f)));
    glass = (_e2636 * _e2660);
    let _e2663 = normal;
    fresnel = pow(clamp((1f - _e2663.z), 0f, 1f), 6f);
    let _e2675 = params.slot[5];
    let _e2679 = scale;
    let _e2684 = params.slot[28];
    rimW = (max((_e2675.x * 1.1f), _e2679) * _e2684.x);
    let _e2690 = rimW;
    let _e2693 = dist;
    let _e2694 = rimW;
    rimLine = (1f - smoothstep(0f, (_e2690 * 1.6f), abs((_e2693 + (_e2694 * 1.8f)))));
    let _e2702 = ly;
    let _e2704 = scale;
    let _e2708 = ly;
    let _e2710 = scale;
    fall = exp((-((_e2702 / (30f * _e2704))) * (_e2708 / (30f * _e2710))));
    let _e2716 = right;
    let _e2717 = right;
    let _e2719 = fall;
    let _e2723 = down;
    let _e2724 = down;
    let _e2729 = left;
    let _e2730 = left;
    studio = (((((_e2716 * _e2717) * _e2719) * 0.9f) + ((_e2723 * _e2724) * 0.2f)) + ((_e2729 * _e2730) * 0.55f));
    let _e2736 = dir;
    let _e2737 = lightDir;
    lightCos = dot(_e2736, _e2737);
    let _e2740 = lightCos;
    facing = clamp(_e2740, 0f, 1f);
    let _e2745 = lightCos;
    away = clamp(-(_e2745), 0f, 1f);
    let _e2751 = facing;
    let _e2752 = facing;
    let _e2756 = away;
    let _e2757 = away;
    aimed = (((_e2751 * _e2752) * 0.9f) + ((_e2756 * _e2757) * 0.55f));
    let _e2766 = params.slot[34];
    lean = (_e2766.x * 0.4f);
    let _e2771 = studio;
    let _e2772 = aimed;
    let _e2773 = lean;
    rimDir = mix(_e2771, _e2772, _e2773);
    let _e2776 = right;
    let _e2777 = facing;
    let _e2778 = lean;
    front = mix(_e2776, _e2777, _e2778);
    let _e2781 = left;
    let _e2782 = away;
    let _e2783 = lean;
    back_1 = mix(_e2781, _e2782, _e2783);
    let _e2786 = dist;
    let _e2788 = mirrorShape;
    into = clamp((-(_e2786) / _e2788.x), 0f, 1f);
    let _e2795 = mirrorShape;
    let _e2798 = into;
    look_1 = (_e2795.y * (1f - _e2798));
    let _e2805 = params.slot[1];
    let _e2807 = local_7;
    let _e2809 = dir;
    let _e2810 = dist;
    rimAt = ((_e2805.xy + _e2807) - (_e2809 * _e2810));
    let _e2814 = dir;
    let _e2817 = dir;
    let _e2820 = mirrorShape;
    across = ((vec2<f32>(-(_e2814.y), _e2817.x) * _e2820.z) * 0.7f);
    let _e2829 = params.slot[73];
    let _e2834 = params.slot[73];
    let _e2839 = into;
    mirrors = (((_e2829.x + _e2834.y) > 0f) && (_e2839 < 1f));
    let _e2847 = params.slot[2];
    let _e2853 = params.slot[2];
    inside = min(_e2847.x, _e2853.y);
    let _e2861 = mirrors;
    if _e2861 {
        local_21 = vec3(0f);
    } else {
        let _e2867 = params.slot[36];
        local_21 = _e2867.xyz;
    }
    let _e2870 = local_21;
    under = _e2870;
    loop {
        let _e2874 = i_12;
        if !((_e2874 < 3i)) {
            break;
        }
        {
            let _e2881 = look_1;
            let _e2884 = i_12;
            ahead = (_e2881 * (0.4f + (0.3f * f32(_e2884))));
            let _e2890 = rimAt;
            let _e2891 = dir;
            let _e2892 = ahead;
            at_1 = (_e2890 + (_e2891 * _e2892));
            let _e2896 = seen;
            let _e2897 = at_1;
            let _e2898 = mirrorShape;
            let _e2900 = around(_e2897, _e2898.z);
            let _e2903 = at_1;
            let _e2904 = across;
            let _e2906 = mirrorShape;
            let _e2908 = around((_e2903 + _e2904), _e2906.z);
            let _e2912 = at_1;
            let _e2913 = across;
            let _e2915 = mirrorShape;
            let _e2917 = around((_e2912 - _e2913), _e2915.z);
            let _e2921 = i_12;
            let _e2926 = params.slot[74][_e2921];
            seen = (_e2896 + ((((_e2900 * 0.4f) + (_e2908 * 0.3f)) + (_e2917 * 0.3f)) * _e2926));
            let _e2929 = mirrors;
            if _e2929 {
                {
                    let _e2930 = rimAt;
                    let _e2931 = dir;
                    let _e2932 = ahead;
                    let _e2933 = inside;
                    below = (_e2930 - (_e2931 * min(_e2932, _e2933)));
                    let _e2938 = under;
                    let _e2939 = below;
                    let _e2940 = mirrorShape;
                    let _e2942 = around(_e2939, _e2940.z);
                    let _e2945 = below;
                    let _e2946 = across;
                    let _e2948 = mirrorShape;
                    let _e2950 = around((_e2945 + _e2946), _e2948.z);
                    let _e2954 = below;
                    let _e2955 = across;
                    let _e2957 = mirrorShape;
                    let _e2959 = around((_e2954 - _e2955), _e2957.z);
                    let _e2963 = i_12;
                    let _e2968 = params.slot[74][_e2963];
                    under = (_e2938 + ((((_e2942 * 0.4f) + (_e2950 * 0.3f)) + (_e2959 * 0.3f)) * _e2968));
                }
            }
        }
        continuing {
            let _e2878 = i_12;
            i_12 = (_e2878 + 1i);
        }
    }
    let _e2971 = under;
    let _e2975 = params.slot[36];
    lies = abs((_e2971 - _e2975.xyz));
    let _e2983 = params.slot[36];
    let _e2985 = under;
    let _e2989 = params.slot[78];
    let _e2995 = params.slot[78];
    let _e2998 = lies;
    let _e3000 = lies;
    let _e3003 = lies;
    under = mix(_e2983.xyz, _e2985, vec3(smoothstep(_e2989.x, _e2995.y, max(max(_e2998.x, _e3000.y), _e3003.z))));
    let _e3009 = seen;
    let _e3011 = seen;
    let _e3014 = seen;
    seenMax = max(max(_e3009.x, _e3011.y), _e3014.z);
    let _e3020 = seen;
    let _e3021 = seenMax;
    let _e3028 = seenMax;
    let _e3033 = params.slot[75];
    bounce = mix(vec3(1f), (_e3020 / vec3(max(_e3021, 0.001f))), vec3((smoothstep(0.08f, 0.5f, _e3028) * _e3033.y)));
    let _e3042 = bounce;
    let _e3043 = down;
    rimCol = mix(vec3(1f), _e3042, vec3((_e3043 * 0.6f)));
    let _e3049 = rimCol;
    let _e3050 = bounce;
    let _e3054 = params.slot[75];
    let _e3058 = back_1;
    rimCol = mix(_e3049, (_e3050 * _e3054.x), vec3((_e3058 * 0.85f)));
    let _e3063 = glass;
    let _e3064 = rimCol;
    let _e3065 = rimLine;
    let _e3066 = rimDir;
    let _e3071 = params.slot[23];
    let _e3074 = fresnel;
    let _e3075 = front;
    let _e3080 = params.slot[29];
    let _e3087 = params.slot[23];
    let _e3093 = lit;
    glass = (_e3063 + ((_e3064 * (((_e3065 * _e3066) * _e3071.x) + (((_e3074 * _e3075) * _e3080.x) * step(0.001f, _e3087.x)))) * _e3093));
    let _e3096 = seen;
    let _e3097 = under;
    let _e3102 = params.slot[74];
    differs = ((_e3096 - _e3097) * _e3102.w);
    let _e3106 = differs;
    let _e3109 = differs;
    let _e3113 = differs;
    much = max(max(abs(_e3106.x), abs(_e3109.y)), abs(_e3113.z));
    let _e3118 = differs;
    let _e3119 = much;
    hue = (_e3118 / vec3(max(_e3119, 0.0001f)));
    let _e3125 = much;
    much = min(_e3125, 1f);
    let _e3129 = into;
    let _e3134 = params.slot[76];
    let _e3140 = params.slot[73];
    let _e3144 = rimW;
    let _e3147 = dist;
    band_1 = ((pow((1f - _e3129), _e3134.x) * _e3140.y) * smoothstep(0f, (_e3144 * 1.8f), -(_e3147)));
    let _e3152 = lit;
    let _e3153 = rimLine;
    let _e3157 = params.slot[73];
    let _e3160 = band_1;
    let _e3165 = much;
    let _e3167 = mirrorShare;
    mirror = ((min((_e3152 * max((_e3153 * _e3157.x), _e3160)), 1f) * _e3165) * _e3167);
    let _e3170 = glass;
    let _e3172 = hue;
    let _e3177 = mirror;
    let _e3182 = params.slot[73];
    glass = (_e3170 * (vec3(1f) - ((max(-(_e3172), vec3(0f)) * _e3177) * _e3182.w)));
    let _e3188 = glass;
    let _e3189 = under;
    let _e3190 = hue;
    let _e3197 = glass;
    let _e3202 = mirror;
    glass = (_e3188 + (max((clamp((_e3189 + _e3190), vec3(0f), vec3(1f)) - _e3197), vec3(0f)) * _e3202));
    let _e3205 = glass;
    glassL = max(dot(_e3205, vec3<f32>(0.2126f, 0.7152f, 0.0722f)), 0.0001f);
    let _e3214 = glowAt;
    let _e3218 = params.slot[62];
    let _e3221 = lit;
    glowHere = (_e3214 * mix(_e3218.x, 1f, _e3221));
    if false {
        let _e3228 = glowHere;
        let _e3229 = ownLight;
        let _e3231 = glowNear;
        glowHere = ((_e3228 * _e3229) + _e3231);
    }
    let _e3233 = glass;
    let _e3234 = glassL;
    let _e3237 = glowHere;
    let _e3241 = glassL;
    glass = (_e3233 * (pow(_e3234, (1f / (1f + _e3237))) / _e3241));
    let _e3247 = params.slot[63];
    if (_e3247.w > 0f) {
        let _e3254 = params.slot[63];
        let _e3257 = local_7;
        let _e3261 = params.slot[63];
        let _e3268 = params.slot[63];
        local_22 = (_e3254.w * max((1f - (length((_e3257 - _e3261.xy)) / max(_e3268.z, 0.001f))), 0f));
    } else {
        local_22 = 0f;
    }
    let _e3279 = local_22;
    white = _e3279;
    if false {
        let _e3284 = white;
        let _e3285 = ownLight;
        let _e3287 = lightNear;
        white = ((_e3284 * _e3285) + _e3287);
    }
    let _e3289 = white;
    if (_e3289 > 0f) {
        let _e3292 = glass;
        let _e3295 = white;
        glass = mix(_e3292, vec3(1f), vec3(min(_e3295, 1f)));
    }
    let _e3300 = glass;
    let _e3307 = depth;
    let _e3310 = down;
    let _e3315 = params.slot[24];
    let _e3318 = lit;
    glass = (_e3300 + ((((vec3<f32>(1f, 0.92f, 0.86f) * smoothstep(0.72f, 0.98f, _e3307)) * _e3310) * _e3315.x) * _e3318));
    let _e3321 = glass;
    let _e3322 = lineColor;
    let _e3323 = lineWidth;
    let _e3325 = aa;
    let _e3327 = lineWidth;
    let _e3329 = aa;
    let _e3331 = dist;
    let _e3333 = lineAlpha;
    glass = mix(_e3321, _e3322, vec3((smoothstep((-(_e3323) - _e3325), (-(_e3327) + _e3329), _e3331) * _e3333)));
    let _e3340 = params.slot[42];
    if (_e3340.x > 0f) {
        let _e3344 = glass;
        let _e3348 = params.slot[41];
        let _e3353 = params.slot[42];
        let _e3356 = aa;
        let _e3361 = params.slot[42];
        let _e3364 = aa;
        let _e3366 = dist;
        let _e3371 = params.slot[41];
        glass = mix(_e3344, _e3348.xyz, vec3((smoothstep((-(_e3353.x) - _e3356), (-(_e3361.x) + _e3364), _e3366) * _e3371.w)));
    }
    let _e3379 = params.slot[59];
    if (_e3379.x > 0f) {
        {
            let _e3383 = dir;
            let _e3385 = dir;
            toLight = abs((_e3383.x + _e3385.y));
            let _e3390 = dist;
            let _e3398 = params.slot[69];
            let _e3402 = toLight;
            along = (max(-(_e3390), 0f) / ((1.22f * _e3398.x) * sqrt(max(1f, _e3402))));
            let _e3408 = along;
            if (_e3408 < 1f) {
                let _e3411 = glass;
                let _e3417 = params.slot[59];
                let _e3420 = toLight;
                let _e3426 = along;
                glass = mix(_e3411, vec3(1f), vec3(((_e3417.x * pow(min(1f, _e3420), 1.5f)) * (1f - pow(_e3426, 1.5f)))));
            }
        }
    }
    let _e3433 = glass;
    let _e3437 = params.slot[65];
    let _e3443 = params.slot[65];
    let _e3446 = aa;
    let _e3451 = params.slot[65];
    let _e3454 = aa;
    let _e3456 = dist;
    let _e3461 = params.slot[65];
    let _e3464 = own_1;
    glass = mix(_e3433, vec3(_e3437.w), vec3(((smoothstep((-(_e3443.x) - _e3446), (-(_e3451.x) + _e3454), _e3456) * _e3461.y) * _e3464)));
    let _e3468 = outsideCol;
    let _e3469 = glass;
    let _e3474 = clamp(_e3469, vec3(0f), vec3(1f));
    let _e3480 = mask;
    let _e3481 = cover_1;
    col = mix(_e3468, vec4<f32>(_e3474.x, _e3474.y, _e3474.z, 1f), vec4((_e3480 * _e3481)));
    let _e3486 = col;
    outColor = _e3486;
    return;
}

@fragment
fn main(@builtin(position) gl_FragCoord: vec4<f32>) -> FragmentOutput {
    gl_FragCoord_1 = gl_FragCoord;
    main_1();
    let _e18 = outColor;
    return FragmentOutput(_e18);
}
