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
    let _e13 = st_1;
    let _e14 = lod_1;
    let _e18 = params.slot[68];
    let _e23 = textureSampleLevel(texuBack, glassSampler, _e13, max((_e14 - _e18.x), 0f));
    c = _e23;
    let _e25 = c;
    let _e28 = c;
    let _e34 = params.slot[36];
    return (_e25.xyz + ((1f - _e28.w) * _e34.xyz));
}

fn around(d_2: vec2<f32>, spread: f32) -> vec3<f32> {
    var d_3: vec2<f32>;
    var spread_1: f32;
    var st_2: vec2<f32>;
    var c_1: vec4<f32>;

    d_3 = d_2;
    spread_1 = spread;
    let _e13 = d_3;
    let _e17 = params.slot[70];
    let _e23 = params.slot[70];
    st_2 = clamp(((_e13 - _e17.xy) / _e23.zw), vec2(0.002f), vec2(0.998f));
    let _e32 = st_2;
    let _e35 = st_2;
    let _e39 = spread_1;
    let _e43 = params.slot[71];
    let _e49 = textureSampleLevel(texuAround, glassSampler, vec2<f32>(_e32.x, (1f - _e35.y)), log2(max((_e39 * _e43.x), 1f)));
    c_1 = _e49;
    let _e51 = c_1;
    let _e54 = c_1;
    let _e60 = params.slot[36];
    return (_e51.xyz + ((1f - _e54.w) * _e60.xyz));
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
    var k_2: f32;
    var h_1: f32;
    var i_1: i32 = 0i;

    p_9 = p_8;
    let _e11 = p_9;
    let _e15 = params.slot[8];
    let _e23 = params.slot[11];
    let _e24 = bodyRect((_e11 - vec2<f32>(_e15.x, 0f)), _e23);
    body = _e24;
    let _e29 = params.slot[13];
    if (_e29.y > 0f) {
        {
            let _e34 = p_9;
            let _e38 = params.slot[13];
            let _e48 = params.slot[13];
            d_4 = (length((_e34 - vec2<f32>(_e38.x, 0f))) - _e48.y);
            let _e56 = params.slot[13];
            k_2 = max(_e56.z, 0.001f);
            let _e64 = d_4;
            let _e65 = body;
            let _e68 = k_2;
            h_1 = clamp((0.5f + ((0.5f * (_e64 - _e65)) / _e68)), 0f, 1f);
            let _e75 = d_4;
            let _e76 = body;
            let _e77 = h_1;
            let _e79 = k_2;
            let _e80 = h_1;
            let _e83 = h_1;
            body = (mix(_e75, _e76, _e77) - ((_e79 * _e80) * (1f - _e83)));
        }
    }
    loop {
        let _e89 = i_1;
        if !((_e89 < 4i)) {
            break;
        }
        {
            let _e96 = i_1;
            let _e101 = params.slot[18];
            if (f32(_e96) >= _e101.x) {
                break;
            }
            let _e104 = p_9;
            let _e106 = i_1;
            let _e110 = params.slot[(14i + _e106)];
            let _e115 = i_1;
            let _e119 = params.slot[(14i + _e115)];
            let _e122 = body;
            let _e124 = i_1;
            let _e128 = params.slot[(14i + _e124)];
            let _e132 = melt((length((_e104 - _e110.xy)) - _e119.z), _e122, max(_e128.w, 0.001f));
            body = _e132;
        }
        continuing {
            let _e93 = i_1;
            i_1 = (_e93 + 1i);
        }
    }
    let _e133 = body;
    return _e133;
}

fn blobSoft(p_10: vec2<f32>) -> f32 {
    var p_11: vec2<f32>;
    var k_3: f32;
    var n: f32;
    var back: f32;

    p_11 = p_10;
    let _e14 = params.slot[20];
    k_3 = _e14.y;
    let _e21 = params.slot[21];
    if (_e21.y > 0f) {
        {
            let _e26 = p_11;
            let _e31 = params.slot[21];
            let _e38 = params.slot[21];
            n = ((_e26.x - _e31.x) / _e38.y);
            let _e43 = k_3;
            let _e45 = n;
            let _e46 = n;
            k_3 = (_e43 * exp((0.2f - sqrt(((_e45 * _e46) + 0.04f)))));
        }
    }
    let _e57 = params.slot[22];
    if (_e57.x > 0f) {
        {
            let _e65 = params.slot[2];
            let _e72 = params.slot[2];
            let _e80 = params.slot[2];
            let _e87 = params.slot[22];
            let _e94 = p_11;
            let _e99 = params.slot[19];
            back = smoothstep(-(_e65.y), (-(_e72.y) + ((2f * _e80.y) * max(_e87.y, 0.01f))), (_e94.y * sign(_e99.y)));
            let _e105 = k_3;
            let _e107 = back;
            let _e111 = params.slot[22];
            k_3 = (_e105 * mix(1f, _e107, _e111.x));
        }
    }
    let _e116 = k_3;
    return max(_e116, 0.001f);
}

fn selfShape(p_12: vec2<f32>) -> f32 {
    var p_13: vec2<f32>;
    var s: f32;

    p_13 = p_12;
    let _e11 = p_13;
    let _e12 = bodyShape(_e11);
    s = _e12;
    let _e17 = params.slot[20];
    if (_e17.y <= 0f) {
        let _e22 = s;
        return _e22;
    }
    let _e23 = p_13;
    let _e27 = params.slot[19];
    let _e33 = params.slot[19];
    let _e38 = params.slot[20];
    let _e41 = roundRect((_e23 - _e27.xy), _e33.zw, _e38.x);
    let _e42 = s;
    let _e43 = p_13;
    let _e44 = blobSoft(_e43);
    let _e45 = melt(_e41, _e42, _e44);
    return _e45;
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
            let _e28 = params.slot[79];
            if (f32(_e23) >= _e28.x) {
                break;
            }
            let _e31 = i_4;
            let _e32 = p_17;
            let _e33 = nearBox(_e31, _e32);
            let _e34 = s_1;
            let _e36 = i_4;
            let _e40 = params.slot[(84i + _e36)];
            let _e44 = melt(_e33, _e34, max(_e40.z, 0.001f));
            s_1 = _e44;
        }
        continuing {
            let _e20 = i_4;
            i_4 = (_e20 + 1i);
        }
    }
    let _e45 = s_1;
    return _e45;
}

fn caster(p_18: vec2<f32>) -> f32 {
    var p_19: vec2<f32>;
    var local_3: f32;

    p_19 = p_18;
    let _e14 = params.slot[20];
    let _e22 = params.slot[65];
    if ((_e14.y > 0f) && (_e22.z > 0.5f)) {
        let _e27 = p_19;
        let _e28 = bodyShape(_e27);
        local_3 = _e28;
    } else {
        let _e29 = p_19;
        let _e30 = shape(_e29);
        local_3 = _e30;
    }
    let _e32 = local_3;
    return _e32;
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
    let _e29 = params.slot[20];
    if (_e29.y > 0f) {
        let _e34 = p_21;
        let _e38 = params.slot[19];
        let _e44 = params.slot[19];
        let _e49 = params.slot[20];
        let _e52 = roundRect((_e34 - _e38.xy), _e44.zw, _e49.x);
        let _e53 = f_1;
        let _e54 = p_21;
        let _e55 = blobSoft(_e54);
        let _e56 = melt(_e52, _e53, _e55);
        f_1 = _e56;
    }
    loop {
        let _e59 = i_5;
        if !((_e59 < 4i)) {
            break;
        }
        {
            let _e66 = i_5;
            let _e71 = params.slot[79];
            if (f32(_e66) >= _e71.x) {
                break;
            }
            let _e74 = p_21;
            let _e76 = i_5;
            let _e80 = params.slot[(80i + _e76)];
            let _e84 = i_5;
            let _e88 = params.slot[(80i + _e84)];
            let _e91 = i_5;
            let _e95 = params.slot[(84i + _e91)];
            let _e97 = roundRect((_e74 - _e80.xy), _e88.zw, _e95.y);
            let _e98 = f_1;
            let _e100 = i_5;
            let _e104 = params.slot[(84i + _e100)];
            let _e108 = melt(_e97, _e98, max(_e104.z, 0.001f));
            f_1 = _e108;
        }
        continuing {
            let _e63 = i_5;
            i_5 = (_e63 + 1i);
        }
    }
    let _e109 = f_1;
    return _e109;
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
    var c_2: vec2<f32>;
    var k_8: f32;

    q_3 = q_2;
    d_8 = d_7;
    let _e13 = q_3;
    let _e17 = params.slot[8];
    c_2 = (_e13 - vec2<f32>(_e17.x, 0f));
    let _e23 = d_8;
    let _e24 = radialRatio(_e23);
    let _e28 = params.slot[55];
    let _e35 = params.slot[69];
    let _e43 = params.slot[69];
    let _e46 = d_8;
    k_8 = (pow(_e24, _e28.x) * smoothstep((1.5f * _e35.x), (-0.5f * _e43.x), _e46));
    let _e50 = c_2;
    let _e52 = c_2;
    let _e58 = k_8;
    let _e63 = params.slot[57];
    return (((-(_e50) / vec2(max(length(_e52), 0.0001f))) * _e58) * _e63.xy);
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
    let _e14 = params.slot[67];
    if (_e14.x < 1.5f) {
        return 0f;
    }
    let _e23 = params.slot[67];
    let _e29 = params.slot[5];
    band = ((4f * _e23.y) * _e29.x);
    let _e34 = band;
    let _e38 = band;
    let _e40 = d_10;
    return (1f - smoothstep(-(_e34), (-0.5f * _e38), _e40));
}

fn frostPicture() -> vec3<f32> {
    var local_5: f32;

    let _e10 = gl_FragCoord_1;
    let _e15 = params.slot[67];
    if (_e15.x == 1f) {
        let _e19 = gl_FragCoord_1;
        local_5 = _e19.y;
    } else {
        let _e24 = params.slot[0];
        let _e27 = gl_FragCoord_1;
        local_5 = (_e24.y - _e27.y);
    }
    let _e31 = local_5;
    let _e36 = params.slot[67];
    let _e39 = textureSample(texuFrostPic, glassSampler, (vec2<f32>(_e10.x, _e31) * _e36.zw));
    return _e39.xyz;
}

fn main_1() {
    var pre: bool;
    var local_6: f32;
    var local_7: f32;
    var local_8: vec2<f32>;
    var fc: vec2<f32>;
    var local_9: f32;
    var frostReach: f32;
    var px: vec2<f32>;
    var local_10: vec2<f32>;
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
    var local_11: f32;
    var ownNear: f32;
    var local_12: f32;
    var ownFar: f32;
    var ownFade: f32;
    var ownOutside: f32;
    var own: f32;
    var outsideCol: vec4<f32>;
    var glowAt: f32 = 0f;
    var gd_1: vec2<f32>;
    var local_13: f32;
    var edgeDist: f32;
    var halo: f32;
    var pageL: f32;
    var pageMax: f32;
    var cover: f32;
    var aa: f32;
    var mask: f32;
    var cover_1: f32 = 1f;
    var local_14: f32;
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
    var local_15: vec3<f32>;
    var frost: vec3<f32>;
    var local_16: vec3<f32>;
    var here: vec3<f32>;
    var wide: f32;
    var a_5: vec3<f32>;
    var b_4: vec3<f32>;
    var c_3: vec3<f32>;
    var d_12: vec3<f32>;
    var f_3: vec3<f32>;
    var g: vec3<f32>;
    var k_9: vec3<f32>;
    var ratio: f32;
    var sharpLod: f32;
    var deep_1: f32;
    var local_17: vec3<f32>;
    var frost_1: vec3<f32>;
    var local_18: vec3<f32>;
    var bendEdge: f32;
    var bendDir: vec2<f32>;
    var fd_1: f32;
    var magnified: vec2<f32>;
    var bend_2: vec2<f32>;
    var split_3: f32;
    var lod_6: f32;
    var at: vec2<f32>;
    var deep_2: f32;
    var local_19: vec3<f32>;
    var frost_2: vec3<f32>;
    var local_20: vec3<f32>;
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
    var local_21: f32;
    var local_22: f32;
    var t_3: f32;
    var w_2: f32;
    var local_23: vec3<f32>;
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
    var local_24: vec3<f32>;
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
    var local_25: f32;
    var white: f32;
    var toLight: f32;
    var along: f32;
    var col: vec4<f32>;
    var local_26: f32;
    var fg: vec4<f32>;

    let _e13 = params.slot[67];
    let _e20 = params.slot[67];
    pre = ((_e13.x > 0.5f) && (_e20.x < 1.5f));
    let _e26 = pre;
    if _e26 {
        let _e27 = gl_FragCoord_1;
        let _e32 = params.slot[67];
        if (_e32.x == 1f) {
            let _e36 = gl_FragCoord_1;
            local_6 = _e36.y;
        } else {
            let _e41 = params.slot[0];
            let _e44 = gl_FragCoord_1;
            local_6 = (_e41.y - _e44.y);
        }
        let _e48 = local_6;
        let _e53 = params.slot[67];
        local_8 = (vec2<f32>(_e27.x, _e48) * _e53.y);
    } else {
        let _e56 = gl_FragCoord_1;
        let _e61 = params.slot[67];
        if (_e61.x == 1f) {
            let _e65 = gl_FragCoord_1;
            local_7 = _e65.y;
        } else {
            let _e70 = params.slot[0];
            let _e73 = gl_FragCoord_1;
            local_7 = (_e70.y - _e73.y);
        }
        let _e77 = local_7;
        local_8 = vec2<f32>(_e56.x, _e77);
    }
    let _e80 = local_8;
    fc = _e80;
    let _e82 = pre;
    if _e82 {
        let _e88 = params.slot[67];
        let _e94 = params.slot[5];
        local_9 = (1f + ((2f * _e88.y) * _e94.x));
    } else {
        local_9 = 1f;
    }
    let _e100 = local_9;
    frostReach = _e100;
    let _e102 = fc;
    let _e107 = params.slot[0];
    let _e110 = fc;
    px = vec2<f32>(_e102.x, (_e107.y - _e110.y));
    let _e115 = px;
    let _e119 = params.slot[4];
    let _e126 = params.slot[1];
    local_10 = ((_e115 / vec2(_e119.x)) - _e126.xy);
    let _e130 = local_10;
    let _e131 = shape(_e130);
    dist = _e131;
    let _e138 = dist;
    mine = _e138;
    let _e159 = params.slot[7];
    bevel_2 = _e159.x;
    let _e165 = params.slot[44];
    refract = _e165.x;
    let _e171 = params.slot[49];
    blurShift = _e171.x;
    let _e177 = params.slot[30];
    shadowAmount = _e177.x;
    let _e183 = params.slot[31];
    shadowSoft = _e183.x;
    let _e189 = params.slot[32];
    shadowOffset = _e189.x;
    let _e192 = local_10;
    let _e197 = params.slot[2];
    ny = (_e192.y / _e197.y);
    let _e202 = local_10;
    let _e207 = params.slot[8];
    let _e213 = params.slot[2];
    nx = ((_e202.x - _e207.x) / _e213.x);
    let _e218 = local_10;
    ly = _e218.y;
    let _e224 = params.slot[3];
    lightDir = _e224.xy;
    let _e230 = params.slot[38];
    lineColor = _e230.xyz;
    let _e237 = params.slot[39];
    let _e243 = params.slot[40];
    lineAlpha = (step(0.0001f, _e237.x) * _e243.x);
    let _e250 = params.slot[39];
    lineWidth = _e250.x;
    let _e256 = params.slot[73];
    let _e261 = params.slot[72];
    let _e266 = params.slot[77];
    mirrorShape = vec3<f32>(_e256.z, _e261.x, _e266.x);
    let _e279 = params.slot[79];
    if (_e279.x > 0f) {
        {
            let _e283 = local_10;
            let _e284 = selfShape(_e283);
            mine = _e284;
            let _e292 = params.slot[7];
            sumBevel = _e292.x;
            let _e298 = params.slot[44];
            sumRefract = _e298.x;
            let _e304 = params.slot[30];
            let _e309 = params.slot[31];
            let _e314 = params.slot[32];
            sumShadow = vec3<f32>(_e304.x, _e309.x, _e314.x);
            let _e318 = ny;
            let _e319 = nx;
            let _e320 = ly;
            sumPlace = vec3<f32>(_e318, _e319, _e320);
            let _e326 = params.slot[3];
            sumDir = _e326.xy;
            let _e332 = params.slot[38];
            let _e334 = lineAlpha;
            sumLine = (_e332.xyz * _e334);
            let _e337 = lineAlpha;
            sumAlpha = _e337;
            let _e342 = params.slot[39];
            let _e344 = lineAlpha;
            sumWidth = (_e342.x * _e344);
            let _e347 = mirrorShape;
            sumMirror = _e347;
            loop {
                let _e357 = i_7;
                if !((_e357 < 4i)) {
                    break;
                }
                {
                    let _e364 = i_7;
                    let _e369 = params.slot[79];
                    if (f32(_e364) >= _e369.x) {
                        break;
                    }
                    let _e372 = i_7;
                    let _e373 = local_10;
                    let _e374 = nearBox(_e372, _e373);
                    d_11 = _e374;
                    let _e376 = i_7;
                    let _e378 = d_11;
                    nearD[_e376] = _e378;
                    let _e379 = nearest;
                    let _e380 = d_11;
                    nearest = min(_e379, _e380);
                    let _e383 = mine;
                    let _e384 = d_11;
                    let _e387 = i_7;
                    let _e391 = params.slot[(84i + _e387)];
                    t_2 = clamp((0.5f + ((_e383 - _e384) / max(_e391.z, 0.001f))), 0f, 1f);
                    let _e401 = i_7;
                    let _e403 = t_2;
                    nearT[_e401] = _e403;
                    let _e404 = t_2;
                    let _e406 = t_2;
                    r_6 = (_e404 / max((1f - _e406), 0.0001f));
                    let _e412 = nearTotal;
                    let _e413 = r_6;
                    nearTotal = (_e412 + _e413);
                    let _e416 = i_7;
                    let _e420 = params.slot[(80i + _e416)];
                    n_1 = _e420;
                    let _e422 = sumScale;
                    let _e423 = r_6;
                    let _e425 = i_7;
                    let _e429 = params.slot[(100i + _e425)];
                    sumScale = (_e422 + (_e423 * _e429.w));
                    let _e433 = sumBevel;
                    let _e434 = r_6;
                    let _e436 = i_7;
                    let _e440 = params.slot[(84i + _e436)];
                    sumBevel = (_e433 + (_e434 * _e440.w));
                    let _e444 = sumRefract;
                    let _e445 = r_6;
                    let _e447 = i_7;
                    let _e451 = params.slot[(96i + _e447)];
                    sumRefract = (_e444 + (_e445 * _e451.x));
                    let _e455 = sumShadow;
                    let _e456 = r_6;
                    let _e458 = i_7;
                    let _e462 = params.slot[(100i + _e458)];
                    sumShadow = (_e455 + (_e456 * _e462.xyz));
                    let _e466 = sumPlace;
                    let _e467 = r_6;
                    let _e468 = local_10;
                    let _e470 = n_1;
                    let _e473 = n_1;
                    let _e476 = local_10;
                    let _e478 = n_1;
                    let _e481 = n_1;
                    let _e484 = local_10;
                    let _e486 = n_1;
                    sumPlace = (_e466 + (_e467 * vec3<f32>(((_e468.y - _e470.y) / _e473.w), ((_e476.x - _e478.x) / _e481.z), (_e484.y - _e486.y))));
                    let _e492 = sumDir;
                    let _e493 = r_6;
                    let _e495 = i_7;
                    let _e499 = params.slot[(96i + _e495)];
                    let _e503 = i_7;
                    let _e507 = params.slot[(96i + _e503)];
                    sumDir = (_e492 + (_e493 * vec2<f32>(cos(_e499.w), sin(_e507.w))));
                    let _e514 = i_7;
                    let _e518 = params.slot[(92i + _e514)];
                    a_4 = _e518.w;
                    let _e521 = sumLine;
                    let _e522 = r_6;
                    let _e523 = a_4;
                    let _e526 = i_7;
                    let _e530 = params.slot[(92i + _e526)];
                    sumLine = (_e521 + ((_e522 * _e523) * _e530.xyz));
                    let _e534 = sumAlpha;
                    let _e535 = r_6;
                    let _e536 = a_4;
                    sumAlpha = (_e534 + (_e535 * _e536));
                    let _e539 = sumWidth;
                    let _e540 = r_6;
                    let _e541 = a_4;
                    let _e544 = i_7;
                    let _e548 = params.slot[(96i + _e544)];
                    sumWidth = (_e539 + ((_e540 * _e541) * _e548.z));
                    let _e552 = sumMirror;
                    let _e553 = r_6;
                    let _e555 = i_7;
                    let _e559 = params.slot[(104i + _e555)];
                    sumMirror = (_e552 + (_e553 * _e559.xyz));
                    let _e564 = i_7;
                    let _e568 = params.slot[(116i + _e564)];
                    let _e571 = d_11;
                    let _e572 = mine;
                    let _e580 = params.slot[2];
                    let _e586 = params.slot[120];
                    join = (_e568.y * exp((-(max((_e571 - _e572), 0f)) / max((_e580.y * _e586.x), 0.5f))));
                    let _e595 = r_6;
                    let _e597 = join;
                    apart = (_e595 * (1f - _e597));
                    let _e601 = apartAll;
                    let _e602 = apart;
                    apartAll = (_e601 + _e602);
                    let _e604 = local_10;
                    let _e606 = i_7;
                    let _e610 = params.slot[(108i + _e606)];
                    let _e614 = i_7;
                    let _e618 = params.slot[(108i + _e614)];
                    gd = ((_e604 - _e610.xy) / vec2(max(_e618.z, 1f)));
                    let _e626 = i_7;
                    let _e630 = params.slot[(108i + _e626)];
                    let _e632 = gd;
                    let _e633 = gd;
                    glow = (_e630.w * exp(-(dot(_e632, _e633))));
                    let _e640 = i_7;
                    let _e644 = params.slot[(112i + _e640)];
                    let _e647 = local_10;
                    let _e649 = i_7;
                    let _e653 = params.slot[(112i + _e649)];
                    let _e658 = i_7;
                    let _e662 = params.slot[(112i + _e658)];
                    light = (_e644.w * max((1f - (length((_e647 - _e653.xy)) / max(_e662.z, 0.001f))), 0f));
                    let _e672 = glowNear;
                    let _e673 = apart;
                    let _e674 = glow;
                    glowNear = (_e672 + (_e673 * _e674));
                    let _e677 = lightNear;
                    let _e678 = apart;
                    let _e679 = light;
                    lightNear = (_e677 + (_e678 * _e679));
                    let _e682 = glowJoined;
                    let _e683 = join;
                    let _e684 = glow;
                    glowJoined = (_e682 + (_e683 * _e684));
                    let _e687 = lightJoined;
                    let _e688 = join;
                    let _e689 = light;
                    lightJoined = (_e687 + (_e688 * _e689));
                }
                continuing {
                    let _e361 = i_7;
                    i_7 = (_e361 + 1i);
                }
            }
            let _e692 = mine;
            let _e693 = nearest;
            side = (_e692 - _e693);
            let _e696 = side;
            let _e701 = params.slot[5];
            share = clamp((0.5f - (_e696 / (4f * _e701.x))), 0f, 1f);
            let _e709 = sumScale;
            let _e710 = nearTotal;
            scale = (_e709 / _e710);
            let _e712 = sumBevel;
            let _e713 = nearTotal;
            bevel_2 = (_e712 / _e713);
            let _e715 = sumRefract;
            let _e716 = nearTotal;
            refract = (_e715 / _e716);
            let _e721 = params.slot[49];
            let _e723 = scale;
            blurShift = (_e721.x + log2(max(_e723, 0.001f)));
            let _e728 = sumShadow;
            let _e730 = nearTotal;
            shadowAmount = (_e728.x / _e730);
            let _e732 = sumShadow;
            let _e734 = nearTotal;
            shadowSoft = (_e732.y / _e734);
            let _e736 = sumShadow;
            let _e738 = nearTotal;
            shadowOffset = (_e736.z / _e738);
            let _e740 = sumPlace;
            let _e742 = nearTotal;
            ny = (_e740.x / _e742);
            let _e744 = sumPlace;
            let _e746 = nearTotal;
            nx = (_e744.y / _e746);
            let _e748 = sumPlace;
            let _e750 = nearTotal;
            ly = (_e748.z / _e750);
            let _e752 = sumDir;
            let _e753 = sumDir;
            if (dot(_e752, _e753) > 0.000001f) {
                let _e757 = sumDir;
                lightDir = normalize(_e757);
            }
            let _e759 = sumAlpha;
            let _e760 = nearTotal;
            lineAlpha = (_e759 / _e760);
            let _e762 = sumAlpha;
            if (_e762 > 0.0001f) {
                {
                    let _e765 = sumLine;
                    let _e766 = sumAlpha;
                    lineColor = (_e765 / vec3(_e766));
                    let _e769 = sumWidth;
                    let _e770 = sumAlpha;
                    lineWidth = (_e769 / _e770);
                }
            }
            let _e772 = sumMirror;
            let _e773 = nearTotal;
            mirrorShape = (_e772 / vec3(_e773));
            let _e776 = glowNear;
            let _e777 = nearTotal;
            let _e779 = glowJoined;
            glowNear = ((_e776 / _e777) + _e779);
            let _e781 = lightNear;
            let _e782 = nearTotal;
            let _e784 = lightJoined;
            lightNear = ((_e781 / _e782) + _e784);
            let _e787 = apartAll;
            let _e788 = nearTotal;
            ownLight = (1f - (_e787 / _e788));
        }
    }
    let _e794 = ny;
    vFade = ((smoothstep(-0.1f, 0.9f, _e794) * 0.92f) + 0.08f);
    let _e803 = scale;
    let _e806 = scale;
    let _e808 = dist;
    let _e814 = params.slot[33];
    outside = mix(smoothstep((-4f * _e803), (14f * _e806), _e808), 1f, _e814.x);
    let _e821 = scale;
    let _e823 = shadowSoft;
    let _e824 = local_10;
    let _e826 = shadowOffset;
    let _e829 = caster((_e824 - vec2<f32>(0f, _e826)));
    near = (1f - smoothstep((-6f * _e821), _e823, _e829));
    let _e836 = scale;
    let _e838 = shadowSoft;
    let _e841 = local_10;
    let _e843 = shadowOffset;
    let _e848 = caster((_e841 - vec2<f32>(0f, (_e843 * 1.6f))));
    far = (1f - smoothstep((-10f * _e836), (_e838 * 1.5f), _e848));
    let _e852 = px;
    let _e854 = px;
    let _e860 = params.slot[0];
    let _e863 = px;
    let _e869 = params.slot[0];
    let _e872 = px;
    border = min(min(_e852.x, _e854.y), min((_e860.x - _e863.x), (_e869.y - _e872.y)));
    let _e878 = near;
    let _e879 = far;
    let _e881 = shadowAmount;
    let _e883 = vFade;
    let _e885 = outside;
    let _e892 = border;
    sh = (clamp(((((_e878 + _e879) * _e881) * _e883) * _e885), 0f, 0.85f) * smoothstep(0f, 14f, _e892));
    let _e901 = params.slot[79];
    if (_e901.x > 0f) {
        {
            loop {
                let _e907 = i_8;
                if !((_e907 < 4i)) {
                    break;
                }
                {
                    let _e914 = i_8;
                    let _e919 = params.slot[79];
                    if (f32(_e914) >= _e919.x) {
                        break;
                    }
                    let _e923 = i_8;
                    let _e927 = params.slot[(80i + _e923)];
                    n_2 = _e927;
                    let _e929 = n_2;
                    let _e934 = params.slot[8];
                    let _e941 = params.slot[2];
                    let _e945 = n_2;
                    gapX = ((abs((_e929.x - _e934.x)) - _e941.x) - _e945.z);
                    let _e949 = n_2;
                    let _e955 = params.slot[2];
                    let _e959 = n_2;
                    gapY = ((abs(_e949.y) - _e955.y) - _e959.w);
                    let _e963 = stacked;
                    let _e966 = gapY;
                    let _e967 = gapX;
                    let _e972 = params.slot[2];
                    let _e975 = n_2;
                    stacked = max(_e963, smoothstep(0f, 1f, ((_e966 - _e967) / max(min(_e972.y, _e975.w), 0.001f))));
                }
                continuing {
                    let _e911 = i_8;
                    i_8 = (_e911 + 1i);
                }
            }
            let _e983 = stacked;
            if (_e983 > 0f) {
                {
                    let _e989 = params.slot[20];
                    let _e997 = params.slot[65];
                    alone = ((_e989.y > 0f) && (_e997.z > 0.5f));
                    let _e1003 = local_10;
                    let _e1008 = params.slot[32];
                    nearAt = (_e1003 - vec2<f32>(0f, _e1008.x));
                    let _e1013 = local_10;
                    let _e1018 = params.slot[32];
                    farAt = (_e1013 - vec2<f32>(0f, (_e1018.x * 1.6f)));
                    let _e1031 = params.slot[31];
                    let _e1033 = alone;
                    if _e1033 {
                        let _e1034 = nearAt;
                        let _e1035 = bodyShape(_e1034);
                        local_11 = _e1035;
                    } else {
                        let _e1036 = nearAt;
                        let _e1037 = selfShape(_e1036);
                        local_11 = _e1037;
                    }
                    let _e1039 = local_11;
                    ownNear = (1f - smoothstep(-6f, _e1031.x, _e1039));
                    let _e1049 = params.slot[31];
                    let _e1053 = alone;
                    if _e1053 {
                        let _e1054 = farAt;
                        let _e1055 = bodyShape(_e1054);
                        local_12 = _e1055;
                    } else {
                        let _e1056 = farAt;
                        let _e1057 = selfShape(_e1056);
                        local_12 = _e1057;
                    }
                    let _e1059 = local_12;
                    ownFar = (1f - smoothstep(-10f, (_e1049.x * 1.5f), _e1059));
                    let _e1066 = local_10;
                    let _e1071 = params.slot[2];
                    ownFade = ((smoothstep(-0.1f, 0.9f, (_e1066.y / _e1071.y)) * 0.92f) + 0.08f);
                    let _e1084 = mine;
                    let _e1090 = params.slot[33];
                    ownOutside = mix(smoothstep(-4f, 14f, _e1084), 1f, _e1090.x);
                    let _e1094 = ownNear;
                    let _e1095 = ownFar;
                    let _e1100 = params.slot[30];
                    let _e1103 = ownFade;
                    let _e1105 = ownOutside;
                    let _e1112 = border;
                    own = (clamp(((((_e1094 + _e1095) * _e1100.x) * _e1103) * _e1105), 0f, 0.85f) * smoothstep(0f, 14f, _e1112));
                    let _e1116 = sh;
                    let _e1117 = own;
                    let _e1118 = stacked;
                    sh = mix(_e1116, _e1117, _e1118);
                }
            }
        }
    }
    let _e1125 = sh;
    let _e1127 = dim((1f - _e1125));
    outsideCol = vec4<f32>(0f, 0f, 0f, (1f - _e1127));
    let _e1136 = params.slot[60];
    if (_e1136.w > 0f) {
        {
            let _e1140 = local_10;
            let _e1144 = params.slot[60];
            let _e1150 = params.slot[60];
            gd_1 = ((_e1140 - _e1144.xy) / vec2(max(_e1150.z, 1f)));
            let _e1160 = params.slot[60];
            let _e1162 = gd_1;
            let _e1163 = gd_1;
            glowAt = (_e1160.w * exp(-(dot(_e1162, _e1163))));
            let _e1171 = params.slot[61];
            if (_e1171.x > 0.5f) {
                {
                    let _e1179 = params.slot[61];
                    if (_e1179.x > 1.5f) {
                        let _e1184 = local_10;
                        let _e1188 = params.slot[19];
                        let _e1194 = params.slot[19];
                        let _e1199 = params.slot[20];
                        let _e1202 = roundRect((_e1184 - _e1188.xy), _e1194.zw, _e1199.x);
                        local_13 = _e1202;
                    } else {
                        let _e1203 = local_10;
                        let _e1207 = params.slot[8];
                        let _e1215 = params.slot[11];
                        let _e1216 = bodyRect((_e1203 - vec2<f32>(_e1207.x, 0f)), _e1215);
                        local_13 = _e1216;
                    }
                    let _e1218 = local_13;
                    edgeDist = _e1218;
                    let _e1220 = glowAt;
                    let _e1224 = params.slot[61];
                    let _e1228 = edgeDist;
                    let _e1238 = border;
                    halo = (((_e1220 * _e1224.y) * exp((-(max(_e1228, 0f)) / 28f))) * smoothstep(0f, 14f, _e1238));
                    let _e1245 = params.slot[36];
                    pageL = max(dot(_e1245.xyz, vec3<f32>(0.2126f, 0.7152f, 0.0722f)), 0.0001f);
                    let _e1258 = params.slot[36];
                    let _e1264 = params.slot[36];
                    let _e1271 = params.slot[36];
                    pageMax = max(max(_e1258.x, _e1264.y), _e1271.z);
                    let _e1276 = pageL;
                    let _e1279 = halo;
                    let _e1283 = pageL;
                    let _e1287 = pageMax;
                    let _e1290 = pageMax;
                    cover = clamp(((((pow(_e1276, (1f / (1f + _e1279))) / _e1283) - 1f) * _e1287) / max((1f - _e1290), 0.001f)), 0f, 1f);
                    let _e1302 = params.slot[36];
                    let _e1304 = pageMax;
                    let _e1309 = cover;
                    let _e1310 = ((_e1302.xyz / vec3(max(_e1304, 0.001f))) * _e1309);
                    let _e1311 = cover;
                    let _e1312 = outsideCol;
                    let _e1315 = cover;
                    outsideCol = vec4<f32>(_e1310.x, _e1310.y, _e1310.z, (_e1311 + (_e1312.w * (1f - _e1315))));
                }
            }
        }
    }
    let _e1323 = dist;
    let _e1324 = fwidth(_e1323);
    aa = max(_e1324, 0.0001f);
    let _e1329 = aa;
    let _e1331 = aa;
    let _e1332 = dist;
    mask = (1f - smoothstep(-(_e1329), _e1331, _e1332));
    let _e1341 = params.slot[79];
    if (_e1341.x > 0f) {
        {
            let _e1345 = outsideCol;
            let _e1346 = stacked;
            if (_e1346 > 0f) {
                let _e1349 = share;
                let _e1351 = stacked;
                local_14 = mix(_e1349, 1f, _e1351);
            } else {
                let _e1353 = share;
                local_14 = _e1353;
            }
            let _e1355 = local_14;
            outsideCol = (_e1345 * _e1355);
            let _e1361 = params.slot[69];
            fade = (4f * _e1361.x);
            loop {
                let _e1367 = i_9;
                if !((_e1367 < 4i)) {
                    break;
                }
                {
                    let _e1374 = i_9;
                    let _e1379 = params.slot[79];
                    if (f32(_e1374) >= _e1379.x) {
                        break;
                    }
                    let _e1382 = mine;
                    let _e1383 = i_9;
                    let _e1385 = nearD[_e1383];
                    s_2 = (_e1382 - _e1385);
                    let _e1389 = i_9;
                    let _e1393 = params.slot[(116i + _e1389)];
                    if (_e1393.x > 0.5f) {
                        let _e1398 = cover_1;
                        let _e1399 = s_2;
                        let _e1400 = fade;
                        let _e1405 = params.slot[5];
                        cover_1 = (_e1398 * step(_e1399, (_e1400 + (2f * _e1405.x))));
                    } else {
                        let _e1411 = cover_1;
                        let _e1412 = fade;
                        let _e1413 = fade;
                        let _e1415 = s_2;
                        cover_1 = (_e1411 * smoothstep(_e1412, -(_e1413), _e1415));
                    }
                }
                continuing {
                    let _e1371 = i_9;
                    i_9 = (_e1371 + 1i);
                }
            }
            let _e1418 = cover_1;
            let _e1421 = pre;
            if ((_e1418 <= 0f) && !(_e1421)) {
                {
                    let _e1424 = outsideCol;
                    let _e1426 = mask;
                    outColor = (_e1424 * (1f - _e1426));
                    return;
                }
            }
        }
    }
    let _e1429 = mask;
    let _e1432 = pre;
    if ((_e1429 <= 0f) && !(_e1432)) {
        {
            let _e1435 = outsideCol;
            outColor = _e1435;
            return;
        }
    }
    let _e1441 = params.slot[20];
    if (_e1441.y > 0f) {
        let _e1450 = local_10;
        let _e1454 = params.slot[8];
        let _e1462 = params.slot[11];
        let _e1463 = bodyRect((_e1450 - vec2<f32>(_e1454.x, 0f)), _e1462);
        lit = (1f - smoothstep(-2f, 8f, _e1463));
    }
    let _e1467 = lit;
    let _e1472 = params.slot[65];
    own_1 = ((1f - _e1467) * _e1472.z);
    let _e1479 = params.slot[50];
    let _e1484 = params.slot[64];
    let _e1486 = own_1;
    frostCover = mix(_e1479.x, _e1484.x, _e1486);
    let _e1492 = params.slot[51];
    let _e1497 = params.slot[64];
    let _e1499 = own_1;
    frostBlur = mix(_e1492.x, _e1497.y, _e1499);
    let _e1505 = params.slot[55];
    let _e1510 = params.slot[64];
    let _e1512 = own_1;
    bendCurve = mix(_e1505.x, _e1510.z, _e1512);
    let _e1518 = params.slot[56];
    let _e1523 = params.slot[64];
    let _e1525 = own_1;
    edgeBand = mix(_e1518.x, _e1523.w, _e1525);
    let _e1529 = scale;
    e = (1.25f * _e1529);
    let _e1532 = local_10;
    let _e1533 = bevel_2;
    let _e1534 = height(_e1532, _e1533);
    h_2 = _e1534;
    let _e1536 = local_10;
    let _e1537 = e;
    let _e1541 = bevel_2;
    let _e1542 = height((_e1536 + vec2<f32>(_e1537, 0f)), _e1541);
    let _e1543 = h_2;
    let _e1545 = local_10;
    let _e1547 = e;
    let _e1550 = bevel_2;
    let _e1551 = height((_e1545 + vec2<f32>(0f, _e1547)), _e1550);
    let _e1552 = h_2;
    let _e1555 = e;
    grad = (vec2<f32>((_e1542 - _e1543), (_e1551 - _e1552)) / vec2(_e1555));
    let _e1559 = grad;
    let _e1563 = scale;
    let _e1564 = ((-(_e1559) * 42f) * _e1563);
    normal = normalize(vec3<f32>(_e1564.x, _e1564.y, 1f));
    let _e1572 = h_2;
    depth = clamp((1f - _e1572), 0f, 1f);
    let _e1580 = bevel_2;
    let _e1581 = edgeBand;
    let _e1583 = dist;
    edge = (1f - smoothstep(0f, (_e1580 * _e1581), -(_e1583)));
    let _e1588 = local_10;
    let _e1589 = e;
    let _e1593 = shape((_e1588 + vec2<f32>(_e1589, 0f)));
    let _e1594 = dist;
    let _e1596 = local_10;
    let _e1598 = e;
    let _e1601 = shape((_e1596 + vec2<f32>(0f, _e1598)));
    let _e1602 = dist;
    dir = normalize((vec2<f32>((_e1593 - _e1594), (_e1601 - _e1602)) + vec2(0.000001f)));
    let _e1614 = params.slot[43];
    let _e1621 = params.slot[58];
    if ((_e1614.x > 0.5f) && (_e1621.x > 0f)) {
        {
            let _e1626 = local_10;
            let _e1627 = field(_e1626);
            fd = _e1627;
            let _e1629 = local_10;
            let _e1630 = e;
            let _e1634 = field((_e1629 + vec2<f32>(_e1630, 0f)));
            let _e1635 = fd;
            let _e1637 = local_10;
            let _e1639 = e;
            let _e1642 = field((_e1637 + vec2<f32>(0f, _e1639)));
            let _e1643 = fd;
            way = normalize((vec2<f32>((_e1634 - _e1635), (_e1642 - _e1643)) + vec2(0.000001f)));
            let _e1651 = dist;
            let _e1656 = params.slot[58];
            x = clamp((-(_e1651) / _e1656.x), 0f, 1f);
            let _e1666 = params.slot[58];
            let _e1670 = x;
            let _e1672 = x;
            pull = (_e1666.y * (1f - sqrt(((2f - _e1670) * _e1672))));
            let _e1681 = params.slot[1];
            let _e1686 = params.slot[8];
            middle = (_e1681.xy + vec2<f32>(_e1686.x, 0f));
            let _e1692 = middle;
            let _e1693 = local_10;
            let _e1697 = params.slot[8];
            let _e1705 = params.slot[58];
            let _e1710 = way;
            let _e1711 = pull;
            base = ((_e1692 + ((_e1693 - vec2<f32>(_e1697.x, 0f)) / vec2(_e1705.z))) - (_e1710 * _e1711));
            let _e1715 = way;
            let _e1716 = pull;
            let _e1721 = params.slot[58];
            spread_2 = ((_e1715 * _e1716) * _e1721.w);
            let _e1725 = spread_2;
            let _e1726 = spread_2;
            let _e1731 = params.slot[4];
            let _e1737 = params.slot[4];
            split_2 = (((dot(_e1725, _e1726) * _e1731.x) * _e1737.x) >= 0.04f);
            let _e1743 = frostBlur;
            let _e1746 = dist;
            let _e1747 = frostReach;
            if ((_e1743 > 0f) && (_e1746 < _e1747)) {
                {
                    let _e1750 = dist;
                    let _e1751 = frostDeep(_e1750);
                    deep = _e1751;
                    let _e1753 = deep;
                    if (_e1753 > 0f) {
                        let _e1756 = frostPicture();
                        local_15 = _e1756;
                    } else {
                        local_15 = vec3(0f);
                    }
                    let _e1760 = local_15;
                    frost = _e1760;
                    let _e1762 = deep;
                    if (_e1762 < 1f) {
                        {
                            let _e1765 = split_2;
                            if _e1765 {
                                let _e1766 = base;
                                let _e1767 = spread_2;
                                let _e1771 = frostBlur;
                                let _e1772 = frosted((_e1766 + (_e1767 * 0.7778f)), _e1771);
                                let _e1774 = base;
                                let _e1775 = frostBlur;
                                let _e1776 = frosted(_e1774, _e1775);
                                let _e1778 = base;
                                let _e1779 = spread_2;
                                let _e1783 = frostBlur;
                                let _e1784 = frosted((_e1778 - (_e1779 * 0.7778f)), _e1783);
                                local_16 = vec3<f32>(_e1772.x, _e1776.y, _e1784.z);
                            } else {
                                let _e1787 = base;
                                let _e1788 = frostBlur;
                                let _e1789 = frosted(_e1787, _e1788);
                                local_16 = _e1789;
                            }
                            let _e1791 = local_16;
                            here = _e1791;
                            let _e1793 = here;
                            let _e1794 = frost;
                            let _e1795 = deep;
                            frost = mix(_e1793, _e1794, vec3(_e1795));
                        }
                    }
                    let _e1798 = pre;
                    if _e1798 {
                        {
                            let _e1799 = frost;
                            outColor = vec4<f32>(_e1799.x, _e1799.y, _e1799.z, 1f);
                            return;
                        }
                    }
                    let _e1805 = frost;
                    glass = _e1805;
                }
            } else {
                let _e1806 = split_2;
                if _e1806 {
                    {
                        let _e1807 = spread_2;
                        let _e1812 = params.slot[4];
                        wide = max(log2(max(((length(_e1807) * _e1812.x) / 3f), 1f)), 0f);
                        let _e1823 = base;
                        let _e1824 = spread_2;
                        let _e1826 = toUv((_e1823 + _e1824));
                        let _e1827 = wide;
                        let _e1828 = backdrop(_e1826, _e1827);
                        a_5 = _e1828;
                        let _e1830 = base;
                        let _e1831 = spread_2;
                        let _e1835 = toUv((_e1830 + (_e1831 * 0.6667f)));
                        let _e1836 = wide;
                        let _e1837 = backdrop(_e1835, _e1836);
                        b_4 = _e1837;
                        let _e1839 = base;
                        let _e1840 = spread_2;
                        let _e1844 = toUv((_e1839 + (_e1840 * 0.3333f)));
                        let _e1845 = wide;
                        let _e1846 = backdrop(_e1844, _e1845);
                        c_3 = _e1846;
                        let _e1848 = base;
                        let _e1849 = toUv(_e1848);
                        let _e1850 = wide;
                        let _e1851 = backdrop(_e1849, _e1850);
                        d_12 = _e1851;
                        let _e1853 = base;
                        let _e1854 = spread_2;
                        let _e1858 = toUv((_e1853 - (_e1854 * 0.3333f)));
                        let _e1859 = wide;
                        let _e1860 = backdrop(_e1858, _e1859);
                        f_3 = _e1860;
                        let _e1862 = base;
                        let _e1863 = spread_2;
                        let _e1867 = toUv((_e1862 - (_e1863 * 0.6667f)));
                        let _e1868 = wide;
                        let _e1869 = backdrop(_e1867, _e1868);
                        g = _e1869;
                        let _e1871 = base;
                        let _e1872 = spread_2;
                        let _e1874 = toUv((_e1871 - _e1872));
                        let _e1875 = wide;
                        let _e1876 = backdrop(_e1874, _e1875);
                        k_9 = _e1876;
                        let _e1878 = a_5;
                        let _e1880 = b_4;
                        let _e1885 = c_3;
                        let _e1892 = b_4;
                        let _e1896 = c_3;
                        let _e1901 = d_12;
                        let _e1904 = f_3;
                        let _e1909 = g;
                        let _e1916 = f_3;
                        let _e1920 = g;
                        let _e1925 = k_9;
                        glass = vec3<f32>((((_e1878.x + (_e1880.x * 0.6667f)) + (_e1885.x * 0.3333f)) * 0.5f), ((((((_e1892.y * 0.3333f) + (_e1896.y * 0.6667f)) + _e1901.y) + (_e1904.y * 0.6667f)) + (_e1909.y * 0.3333f)) / 3f), ((((_e1916.z * 0.3333f) + (_e1920.z * 0.6667f)) + _e1925.z) * 0.5f));
                    }
                } else {
                    {
                        let _e1931 = base;
                        let _e1932 = toUv(_e1931);
                        let _e1934 = backdrop(_e1932, 0f);
                        glass = _e1934;
                    }
                }
            }
            let _e1938 = params.slot[54];
            if (_e1938.x != 1f) {
                let _e1942 = glass;
                let _e1949 = glass;
                let _e1953 = params.slot[54];
                glass = max(mix(vec3(dot(_e1942, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e1949, vec3(_e1953.x)), vec3(0f));
            }
        }
    } else {
        let _e1963 = params.slot[43];
        let _e1970 = params.slot[57];
        let _e1978 = params.slot[57];
        if ((_e1963.x > 0.5f) && ((_e1970.x > 0f) || (_e1978.y > 0f))) {
            {
                let _e1985 = dist;
                let _e1986 = radialRatio(_e1985);
                ratio = _e1986;
                let _e1991 = params.slot[49];
                sharpLod = max(_e1991.x, 0f);
                let _e1999 = params.slot[51];
                let _e2003 = dist;
                let _e2004 = frostReach;
                if ((_e1999.x > 0f) && (_e2003 < _e2004)) {
                    {
                        let _e2007 = dist;
                        let _e2008 = frostDeep(_e2007);
                        deep_1 = _e2008;
                        let _e2010 = deep_1;
                        if (_e2010 > 0f) {
                            let _e2013 = frostPicture();
                            local_17 = _e2013;
                        } else {
                            local_17 = vec3(0f);
                        }
                        let _e2017 = local_17;
                        frost_1 = _e2017;
                        let _e2019 = deep_1;
                        if (_e2019 < 1f) {
                            let _e2022 = local_10;
                            let _e2023 = dist;
                            let _e2027 = params.slot[51];
                            let _e2033 = params.slot[53];
                            let _e2035 = ratio;
                            let _e2040 = frostedRadial(_e2022, _e2023, (_e2027.x * mix(1f, _e2033.x, pow(_e2035, 1.3f))));
                            let _e2041 = frost_1;
                            let _e2042 = deep_1;
                            frost_1 = mix(_e2040, _e2041, vec3(_e2042));
                        }
                        let _e2045 = pre;
                        if _e2045 {
                            {
                                let _e2046 = frost_1;
                                outColor = vec4<f32>(_e2046.x, _e2046.y, _e2046.z, 1f);
                                return;
                            }
                        }
                        let _e2055 = params.slot[52];
                        if (_e2055.x < 1f) {
                            let _e2062 = params.slot[1];
                            let _e2064 = local_10;
                            let _e2066 = local_10;
                            let _e2067 = dist;
                            let _e2068 = radialBend(_e2066, _e2067);
                            let _e2072 = params.slot[46];
                            let _e2076 = sharpLod;
                            let _e2077 = bent((_e2062.xy + _e2064), _e2068, (_e2072.x * 0.35f), _e2076);
                            let _e2078 = frost_1;
                            let _e2082 = params.slot[52];
                            local_18 = mix(_e2077, _e2078, vec3(_e2082.x));
                        } else {
                            let _e2086 = frost_1;
                            local_18 = _e2086;
                        }
                        let _e2088 = local_18;
                        glass = _e2088;
                    }
                } else {
                    {
                        let _e2092 = params.slot[1];
                        let _e2094 = local_10;
                        let _e2096 = local_10;
                        let _e2097 = dist;
                        let _e2098 = radialBend(_e2096, _e2097);
                        let _e2102 = params.slot[46];
                        let _e2106 = sharpLod;
                        let _e2107 = bent((_e2092.xy + _e2094), _e2098, (_e2102.x * 0.35f), _e2106);
                        glass = _e2107;
                    }
                }
                let _e2111 = params.slot[54];
                if (_e2111.x != 1f) {
                    let _e2115 = glass;
                    let _e2122 = glass;
                    let _e2126 = params.slot[54];
                    glass = max(mix(vec3(dot(_e2115, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e2122, vec3(_e2126.x)), vec3(0f));
                }
            }
        } else {
            let _e2136 = params.slot[43];
            if (_e2136.x > 0.5f) {
                {
                    let _e2140 = edge;
                    bendEdge = _e2140;
                    let _e2142 = dir;
                    bendDir = _e2142;
                    let _e2147 = params.slot[9];
                    if (_e2147.x > 0f) {
                        {
                            let _e2151 = local_10;
                            let _e2152 = field(_e2151);
                            fd_1 = _e2152;
                            let _e2154 = local_10;
                            let _e2155 = e;
                            let _e2159 = field((_e2154 + vec2<f32>(_e2155, 0f)));
                            let _e2160 = fd_1;
                            let _e2162 = local_10;
                            let _e2164 = e;
                            let _e2167 = field((_e2162 + vec2<f32>(0f, _e2164)));
                            let _e2168 = fd_1;
                            bendDir = normalize((vec2<f32>((_e2159 - _e2160), (_e2167 - _e2168)) + vec2(0.000001f)));
                            let _e2180 = params.slot[9];
                            let _e2182 = fd_1;
                            bendEdge = (1f - smoothstep(0f, _e2180.x, -(_e2182)));
                        }
                    }
                    let _e2186 = local_10;
                    let _e2190 = params.slot[45];
                    let _e2192 = h_2;
                    magnified = (_e2186 / vec2(((_e2190.x * _e2192) + 1f)));
                    let _e2199 = bendDir;
                    let _e2201 = refract;
                    let _e2203 = bendEdge;
                    let _e2204 = bendCurve;
                    bend_2 = ((-(_e2199) * _e2201) * pow(_e2203, _e2204));
                    let _e2211 = params.slot[46];
                    let _e2216 = own_1;
                    split_3 = ((_e2211.x * 0.35f) * (1f - _e2216));
                    let _e2223 = params.slot[47];
                    let _e2228 = params.slot[48];
                    let _e2230 = bendEdge;
                    let _e2234 = blurShift;
                    lod_6 = max((mix(_e2223.x, _e2228.x, pow(_e2230, 1.3f)) + _e2234), 0f);
                    let _e2242 = params.slot[1];
                    let _e2244 = magnified;
                    at = (_e2242.xy + _e2244);
                    let _e2247 = frostBlur;
                    let _e2250 = dist;
                    let _e2251 = frostReach;
                    if ((_e2247 > 0f) && (_e2250 < _e2251)) {
                        {
                            let _e2254 = dist;
                            let _e2255 = frostDeep(_e2254);
                            deep_2 = _e2255;
                            let _e2257 = deep_2;
                            if (_e2257 > 0f) {
                                let _e2260 = frostPicture();
                                local_19 = _e2260;
                            } else {
                                local_19 = vec3(0f);
                            }
                            let _e2264 = local_19;
                            frost_2 = _e2264;
                            let _e2266 = deep_2;
                            if (_e2266 < 1f) {
                                let _e2269 = at;
                                let _e2270 = bend_2;
                                let _e2272 = frostBlur;
                                let _e2277 = params.slot[53];
                                let _e2279 = bendEdge;
                                let _e2284 = frosted((_e2269 + _e2270), (_e2272 * mix(1f, _e2277.x, pow(_e2279, 1.3f))));
                                let _e2285 = frost_2;
                                let _e2286 = deep_2;
                                frost_2 = mix(_e2284, _e2285, vec3(_e2286));
                            }
                            let _e2289 = pre;
                            if _e2289 {
                                {
                                    let _e2290 = frost_2;
                                    outColor = vec4<f32>(_e2290.x, _e2290.y, _e2290.z, 1f);
                                    return;
                                }
                            }
                            let _e2299 = params.slot[52];
                            if (_e2299.x < 1f) {
                                let _e2303 = at;
                                let _e2304 = bend_2;
                                let _e2305 = split_3;
                                let _e2306 = lod_6;
                                let _e2307 = bent(_e2303, _e2304, _e2305, _e2306);
                                let _e2308 = frost_2;
                                let _e2312 = params.slot[52];
                                local_20 = mix(_e2307, _e2308, vec3(_e2312.x));
                            } else {
                                let _e2316 = frost_2;
                                local_20 = _e2316;
                            }
                            let _e2318 = local_20;
                            glass = _e2318;
                        }
                    } else {
                        {
                            let _e2319 = at;
                            let _e2320 = bend_2;
                            let _e2321 = split_3;
                            let _e2322 = lod_6;
                            let _e2323 = bent(_e2319, _e2320, _e2321, _e2322);
                            glass = _e2323;
                        }
                    }
                    let _e2327 = params.slot[54];
                    let _e2332 = params.slot[66];
                    let _e2334 = own_1;
                    vivid = mix(_e2327.x, _e2332.w, _e2334);
                    let _e2337 = vivid;
                    if (_e2337 != 1f) {
                        let _e2340 = glass;
                        let _e2347 = glass;
                        let _e2348 = vivid;
                        glass = max(mix(vec3(dot(_e2340, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e2347, vec3(_e2348)), vec3(0f));
                    }
                }
            } else {
                {
                    let _e2357 = params.slot[36];
                    let _e2362 = params.slot[37];
                    let _e2365 = edge;
                    let _e2369 = params.slot[35];
                    glass = mix(_e2357.xyz, _e2362.xyz, vec3((1f - (_e2365 * _e2369.x))));
                }
            }
        }
    }
    let _e2375 = pre;
    if _e2375 {
        {
            outColor = vec4(0f);
            return;
        }
    }
    let _e2382 = ny;
    let _e2386 = nx;
    let _e2394 = params.slot[26];
    let _e2402 = params.slot[27];
    let _e2405 = lit;
    top = ((((((1f - smoothstep(-0.05f, 0.75f, _e2382)) * (1f - (_e2386 * 0.12f))) * _e2394.x) * 0.6f) + _e2402.x) * _e2405);
    let _e2413 = top;
    let _e2417 = dim_1((vec3(1f) - (vec3<f32>(1f, 1f, 0.72f) * _e2413)));
    topDim = _e2417;
    let _e2419 = glass;
    let _e2420 = topDim;
    glass = (_e2419 * _e2420);
    let _e2422 = glass;
    seenThrough = _e2422;
    let _e2424 = glass;
    let _e2428 = params.slot[37];
    let _e2433 = params.slot[66];
    let _e2435 = own_1;
    let _e2438 = frostCover;
    let _e2443 = params.slot[43];
    glass = mix(_e2424, mix(_e2428.xyz, _e2433.xyz, vec3(_e2435)), vec3((_e2438 * step(0.5f, _e2443.x))));
    let _e2454 = params.slot[79];
    if (_e2454.x > 0f) {
        {
            let _e2458 = glass;
            sumLook = _e2458;
            loop {
                let _e2466 = i_10;
                if !((_e2466 < 4i)) {
                    break;
                }
                {
                    let _e2473 = i_10;
                    let _e2478 = params.slot[79];
                    if (f32(_e2473) >= _e2478.x) {
                        break;
                    }
                    let _e2482 = i_10;
                    let _e2486 = params.slot[(96i + _e2482)];
                    clearNear = (_e2486.y > 0.5f);
                    let _e2491 = clearNear;
                    let _e2495 = params.slot[43];
                    if (_e2491 == (_e2495.x > 0.5f)) {
                        let _e2500 = i_10;
                        let _e2502 = nearT[_e2500];
                        local_22 = _e2502;
                    } else {
                        let _e2503 = clearNear;
                        if _e2503 {
                            local_21 = 0f;
                        } else {
                            let _e2507 = i_10;
                            let _e2509 = nearT[_e2507];
                            local_21 = min(1f, (2f * _e2509));
                        }
                        let _e2513 = local_21;
                        local_22 = _e2513;
                    }
                    let _e2515 = local_22;
                    t_3 = _e2515;
                    let _e2517 = t_3;
                    let _e2519 = t_3;
                    w_2 = (_e2517 / max((1f - _e2519), 0.0001f));
                    let _e2525 = clearNear;
                    if _e2525 {
                        let _e2526 = seenThrough;
                        let _e2528 = i_10;
                        let _e2532 = params.slot[(88i + _e2528)];
                        let _e2535 = i_10;
                        let _e2539 = params.slot[(88i + _e2535)];
                        local_23 = mix(_e2526, _e2532.xyz, vec3(_e2539.w));
                    } else {
                        let _e2546 = params.slot[36];
                        let _e2549 = i_10;
                        let _e2553 = params.slot[(88i + _e2549)];
                        let _e2556 = edge;
                        let _e2560 = params.slot[35];
                        let _e2566 = topDim;
                        local_23 = (mix(_e2546.xyz, _e2553.xyz, vec3((1f - (_e2556 * _e2560.x)))) * _e2566);
                    }
                    let _e2569 = local_23;
                    look = _e2569;
                    let _e2571 = sumLook;
                    let _e2572 = w_2;
                    let _e2573 = look;
                    sumLook = (_e2571 + (_e2572 * _e2573));
                    let _e2576 = sumW;
                    let _e2577 = w_2;
                    sumW = (_e2576 + _e2577);
                    let _e2579 = sumMirrors;
                    let _e2580 = w_2;
                    let _e2582 = i_10;
                    let _e2586 = params.slot[(104i + _e2582)];
                    sumMirrors = (_e2579 + (_e2580 * _e2586.w));
                }
                continuing {
                    let _e2470 = i_10;
                    i_10 = (_e2470 + 1i);
                }
            }
            let _e2590 = sumLook;
            let _e2591 = sumW;
            glass = (_e2590 / vec3(_e2591));
            let _e2594 = sumMirrors;
            let _e2595 = sumW;
            mirrorShare = (_e2594 / _e2595);
            loop {
                let _e2599 = i_11;
                if !((_e2599 < 4i)) {
                    break;
                }
                {
                    let _e2606 = i_11;
                    let _e2611 = params.slot[79];
                    if (f32(_e2606) >= _e2611.x) {
                        break;
                    }
                    let _e2614 = mirrorShare;
                    let _e2617 = i_11;
                    let _e2619 = nearT[_e2617];
                    let _e2622 = i_11;
                    let _e2624 = nearT[_e2622];
                    mirrorShare = (_e2614 * (1f - ((4f * _e2619) * (1f - _e2624))));
                }
                continuing {
                    let _e2603 = i_11;
                    i_11 = (_e2603 + 1i);
                }
            }
        }
    }
    let _e2629 = dir;
    up = clamp(-(_e2629.y), 0f, 1f);
    let _e2636 = dir;
    right = clamp(_e2636.x, 0f, 1f);
    let _e2642 = dir;
    left = clamp(-(_e2642.x), 0f, 1f);
    let _e2649 = dir;
    down = clamp(_e2649.y, 0f, 1f);
    let _e2658 = params.slot[25];
    let _e2660 = lit;
    inner = (_e2658.x * _e2660);
    let _e2663 = bevel_2;
    let _e2667 = bevel_2;
    let _e2671 = dist;
    innerBand = smoothstep((_e2663 * -0.19f), (_e2667 * -0.024f), _e2671);
    let _e2674 = glass;
    let _e2676 = innerBand;
    let _e2677 = up;
    let _e2678 = left;
    let _e2682 = right;
    let _e2686 = down;
    let _e2691 = inner;
    let _e2696 = dim((1f - (((_e2676 * (((_e2677 + (_e2678 * 0.6f)) + (_e2682 * 0.3f)) + (_e2686 * 0.15f))) * _e2691) * 2.2f)));
    glass = (_e2674 * _e2696);
    let _e2698 = bevel_2;
    let _e2702 = bevel_2;
    let _e2706 = dist;
    deepBand = smoothstep((_e2698 * -0.73f), (_e2702 * -0.13f), _e2706);
    let _e2709 = glass;
    let _e2711 = deepBand;
    let _e2712 = left;
    let _e2714 = inner;
    let _e2719 = dim((1f - (((_e2711 * _e2712) * _e2714) * 2f)));
    glass = (_e2709 * _e2719);
    let _e2721 = dist;
    let _e2722 = bevel_2;
    let _e2726 = bevel_2;
    hx = ((_e2721 + (_e2722 * 0.45f)) / (_e2726 * 0.26f));
    let _e2731 = hx;
    let _e2733 = hx;
    ring = exp((-(_e2731) * _e2733));
    let _e2737 = glass;
    let _e2739 = ring;
    let _e2740 = right;
    let _e2743 = up;
    let _e2747 = left;
    let _e2751 = down;
    let _e2756 = inner;
    let _e2761 = dim((1f - (((_e2739 * ((((_e2740 * 0.9f) + (_e2743 * 0.5f)) + (_e2747 * 0.4f)) + (_e2751 * 0.3f))) * _e2756) * 1.5f)));
    glass = (_e2737 * _e2761);
    let _e2764 = normal;
    fresnel = pow(clamp((1f - _e2764.z), 0f, 1f), 6f);
    let _e2776 = params.slot[5];
    let _e2780 = scale;
    let _e2785 = params.slot[28];
    rimW = (max((_e2776.x * 1.1f), _e2780) * _e2785.x);
    let _e2791 = rimW;
    let _e2794 = dist;
    let _e2795 = rimW;
    rimLine = (1f - smoothstep(0f, (_e2791 * 1.6f), abs((_e2794 + (_e2795 * 1.8f)))));
    let _e2803 = ly;
    let _e2805 = scale;
    let _e2809 = ly;
    let _e2811 = scale;
    fall = exp((-((_e2803 / (30f * _e2805))) * (_e2809 / (30f * _e2811))));
    let _e2817 = right;
    let _e2818 = right;
    let _e2820 = fall;
    let _e2824 = down;
    let _e2825 = down;
    let _e2830 = left;
    let _e2831 = left;
    studio = (((((_e2817 * _e2818) * _e2820) * 0.9f) + ((_e2824 * _e2825) * 0.2f)) + ((_e2830 * _e2831) * 0.55f));
    let _e2837 = dir;
    let _e2838 = lightDir;
    lightCos = dot(_e2837, _e2838);
    let _e2841 = lightCos;
    facing = clamp(_e2841, 0f, 1f);
    let _e2846 = lightCos;
    away = clamp(-(_e2846), 0f, 1f);
    let _e2852 = facing;
    let _e2853 = facing;
    let _e2857 = away;
    let _e2858 = away;
    aimed = (((_e2852 * _e2853) * 0.9f) + ((_e2857 * _e2858) * 0.55f));
    let _e2867 = params.slot[34];
    lean = (_e2867.x * 0.4f);
    let _e2872 = studio;
    let _e2873 = aimed;
    let _e2874 = lean;
    rimDir = mix(_e2872, _e2873, _e2874);
    let _e2877 = right;
    let _e2878 = facing;
    let _e2879 = lean;
    front = mix(_e2877, _e2878, _e2879);
    let _e2882 = left;
    let _e2883 = away;
    let _e2884 = lean;
    back_1 = mix(_e2882, _e2883, _e2884);
    let _e2887 = dist;
    let _e2889 = mirrorShape;
    into = clamp((-(_e2887) / _e2889.x), 0f, 1f);
    let _e2896 = mirrorShape;
    let _e2899 = into;
    look_1 = (_e2896.y * (1f - _e2899));
    let _e2906 = params.slot[1];
    let _e2908 = local_10;
    let _e2910 = dir;
    let _e2911 = dist;
    rimAt = ((_e2906.xy + _e2908) - (_e2910 * _e2911));
    let _e2915 = dir;
    let _e2918 = dir;
    let _e2921 = mirrorShape;
    across = ((vec2<f32>(-(_e2915.y), _e2918.x) * _e2921.z) * 0.7f);
    let _e2930 = params.slot[73];
    let _e2935 = params.slot[73];
    let _e2940 = into;
    mirrors = (((_e2930.x + _e2935.y) > 0f) && (_e2940 < 1f));
    let _e2948 = params.slot[2];
    let _e2954 = params.slot[2];
    inside = min(_e2948.x, _e2954.y);
    let _e2962 = mirrors;
    if _e2962 {
        local_24 = vec3(0f);
    } else {
        let _e2968 = params.slot[36];
        local_24 = _e2968.xyz;
    }
    let _e2971 = local_24;
    under = _e2971;
    loop {
        let _e2975 = i_12;
        if !((_e2975 < 3i)) {
            break;
        }
        {
            let _e2982 = look_1;
            let _e2985 = i_12;
            ahead = (_e2982 * (0.4f + (0.3f * f32(_e2985))));
            let _e2991 = rimAt;
            let _e2992 = dir;
            let _e2993 = ahead;
            at_1 = (_e2991 + (_e2992 * _e2993));
            let _e2997 = seen;
            let _e2998 = at_1;
            let _e2999 = mirrorShape;
            let _e3001 = around(_e2998, _e2999.z);
            let _e3004 = at_1;
            let _e3005 = across;
            let _e3007 = mirrorShape;
            let _e3009 = around((_e3004 + _e3005), _e3007.z);
            let _e3013 = at_1;
            let _e3014 = across;
            let _e3016 = mirrorShape;
            let _e3018 = around((_e3013 - _e3014), _e3016.z);
            let _e3022 = i_12;
            let _e3027 = params.slot[74][_e3022];
            seen = (_e2997 + ((((_e3001 * 0.4f) + (_e3009 * 0.3f)) + (_e3018 * 0.3f)) * _e3027));
            let _e3030 = mirrors;
            if _e3030 {
                {
                    let _e3031 = rimAt;
                    let _e3032 = dir;
                    let _e3033 = ahead;
                    let _e3034 = inside;
                    below = (_e3031 - (_e3032 * min(_e3033, _e3034)));
                    let _e3039 = under;
                    let _e3040 = below;
                    let _e3041 = mirrorShape;
                    let _e3043 = around(_e3040, _e3041.z);
                    let _e3046 = below;
                    let _e3047 = across;
                    let _e3049 = mirrorShape;
                    let _e3051 = around((_e3046 + _e3047), _e3049.z);
                    let _e3055 = below;
                    let _e3056 = across;
                    let _e3058 = mirrorShape;
                    let _e3060 = around((_e3055 - _e3056), _e3058.z);
                    let _e3064 = i_12;
                    let _e3069 = params.slot[74][_e3064];
                    under = (_e3039 + ((((_e3043 * 0.4f) + (_e3051 * 0.3f)) + (_e3060 * 0.3f)) * _e3069));
                }
            }
        }
        continuing {
            let _e2979 = i_12;
            i_12 = (_e2979 + 1i);
        }
    }
    let _e3072 = under;
    let _e3076 = params.slot[36];
    lies = abs((_e3072 - _e3076.xyz));
    let _e3084 = params.slot[36];
    let _e3086 = under;
    let _e3090 = params.slot[78];
    let _e3096 = params.slot[78];
    let _e3099 = lies;
    let _e3101 = lies;
    let _e3104 = lies;
    under = mix(_e3084.xyz, _e3086, vec3(smoothstep(_e3090.x, _e3096.y, max(max(_e3099.x, _e3101.y), _e3104.z))));
    let _e3110 = seen;
    let _e3112 = seen;
    let _e3115 = seen;
    seenMax = max(max(_e3110.x, _e3112.y), _e3115.z);
    let _e3121 = seen;
    let _e3122 = seenMax;
    let _e3129 = seenMax;
    let _e3134 = params.slot[75];
    bounce = mix(vec3(1f), (_e3121 / vec3(max(_e3122, 0.001f))), vec3((smoothstep(0.08f, 0.5f, _e3129) * _e3134.y)));
    let _e3143 = bounce;
    let _e3144 = down;
    rimCol = mix(vec3(1f), _e3143, vec3((_e3144 * 0.6f)));
    let _e3150 = rimCol;
    let _e3151 = bounce;
    let _e3155 = params.slot[75];
    let _e3159 = back_1;
    rimCol = mix(_e3150, (_e3151 * _e3155.x), vec3((_e3159 * 0.85f)));
    let _e3164 = glass;
    let _e3165 = rimCol;
    let _e3166 = rimLine;
    let _e3167 = rimDir;
    let _e3172 = params.slot[23];
    let _e3175 = fresnel;
    let _e3176 = front;
    let _e3181 = params.slot[29];
    let _e3188 = params.slot[23];
    let _e3194 = lit;
    glass = (_e3164 + ((_e3165 * (((_e3166 * _e3167) * _e3172.x) + (((_e3175 * _e3176) * _e3181.x) * step(0.001f, _e3188.x)))) * _e3194));
    let _e3197 = seen;
    let _e3198 = under;
    let _e3203 = params.slot[74];
    differs = ((_e3197 - _e3198) * _e3203.w);
    let _e3207 = differs;
    let _e3210 = differs;
    let _e3214 = differs;
    much = max(max(abs(_e3207.x), abs(_e3210.y)), abs(_e3214.z));
    let _e3219 = differs;
    let _e3220 = much;
    hue = (_e3219 / vec3(max(_e3220, 0.0001f)));
    let _e3226 = much;
    much = min(_e3226, 1f);
    let _e3230 = into;
    let _e3235 = params.slot[76];
    let _e3241 = params.slot[73];
    let _e3245 = rimW;
    let _e3248 = dist;
    band_1 = ((pow((1f - _e3230), _e3235.x) * _e3241.y) * smoothstep(0f, (_e3245 * 1.8f), -(_e3248)));
    let _e3253 = lit;
    let _e3254 = rimLine;
    let _e3258 = params.slot[73];
    let _e3261 = band_1;
    let _e3266 = much;
    let _e3268 = mirrorShare;
    mirror = ((min((_e3253 * max((_e3254 * _e3258.x), _e3261)), 1f) * _e3266) * _e3268);
    let _e3271 = glass;
    let _e3273 = hue;
    let _e3278 = mirror;
    let _e3283 = params.slot[73];
    glass = (_e3271 * (vec3(1f) - ((max(-(_e3273), vec3(0f)) * _e3278) * _e3283.w)));
    let _e3289 = glass;
    let _e3290 = under;
    let _e3291 = hue;
    let _e3298 = glass;
    let _e3303 = mirror;
    glass = (_e3289 + (max((clamp((_e3290 + _e3291), vec3(0f), vec3(1f)) - _e3298), vec3(0f)) * _e3303));
    let _e3306 = glass;
    glassL = max(dot(_e3306, vec3<f32>(0.2126f, 0.7152f, 0.0722f)), 0.0001f);
    let _e3315 = glowAt;
    let _e3319 = params.slot[62];
    let _e3322 = lit;
    glowHere = (_e3315 * mix(_e3319.x, 1f, _e3322));
    let _e3329 = params.slot[79];
    if (_e3329.x > 0f) {
        let _e3333 = glowHere;
        let _e3334 = ownLight;
        let _e3336 = glowNear;
        glowHere = ((_e3333 * _e3334) + _e3336);
    }
    let _e3338 = glass;
    let _e3339 = glassL;
    let _e3342 = glowHere;
    let _e3346 = glassL;
    glass = (_e3338 * (pow(_e3339, (1f / (1f + _e3342))) / _e3346));
    let _e3352 = params.slot[63];
    if (_e3352.w > 0f) {
        let _e3359 = params.slot[63];
        let _e3362 = local_10;
        let _e3366 = params.slot[63];
        let _e3373 = params.slot[63];
        local_25 = (_e3359.w * max((1f - (length((_e3362 - _e3366.xy)) / max(_e3373.z, 0.001f))), 0f));
    } else {
        local_25 = 0f;
    }
    let _e3384 = local_25;
    white = _e3384;
    let _e3389 = params.slot[79];
    if (_e3389.x > 0f) {
        let _e3393 = white;
        let _e3394 = ownLight;
        let _e3396 = lightNear;
        white = ((_e3393 * _e3394) + _e3396);
    }
    let _e3398 = white;
    if (_e3398 > 0f) {
        let _e3401 = glass;
        let _e3404 = white;
        glass = mix(_e3401, vec3(1f), vec3(min(_e3404, 1f)));
    }
    let _e3409 = glass;
    let _e3416 = depth;
    let _e3419 = down;
    let _e3424 = params.slot[24];
    let _e3427 = lit;
    glass = (_e3409 + ((((vec3<f32>(1f, 0.92f, 0.86f) * smoothstep(0.72f, 0.98f, _e3416)) * _e3419) * _e3424.x) * _e3427));
    let _e3430 = glass;
    let _e3431 = lineColor;
    let _e3432 = lineWidth;
    let _e3434 = aa;
    let _e3436 = lineWidth;
    let _e3438 = aa;
    let _e3440 = dist;
    let _e3442 = lineAlpha;
    glass = mix(_e3430, _e3431, vec3((smoothstep((-(_e3432) - _e3434), (-(_e3436) + _e3438), _e3440) * _e3442)));
    let _e3449 = params.slot[42];
    if (_e3449.x > 0f) {
        let _e3453 = glass;
        let _e3457 = params.slot[41];
        let _e3462 = params.slot[42];
        let _e3465 = aa;
        let _e3470 = params.slot[42];
        let _e3473 = aa;
        let _e3475 = dist;
        let _e3480 = params.slot[41];
        glass = mix(_e3453, _e3457.xyz, vec3((smoothstep((-(_e3462.x) - _e3465), (-(_e3470.x) + _e3473), _e3475) * _e3480.w)));
    }
    let _e3488 = params.slot[59];
    if (_e3488.x > 0f) {
        {
            let _e3492 = dir;
            let _e3494 = dir;
            toLight = abs((_e3492.x + _e3494.y));
            let _e3499 = dist;
            let _e3507 = params.slot[69];
            let _e3511 = toLight;
            along = (max(-(_e3499), 0f) / ((1.22f * _e3507.x) * sqrt(max(1f, _e3511))));
            let _e3517 = along;
            if (_e3517 < 1f) {
                let _e3520 = glass;
                let _e3526 = params.slot[59];
                let _e3529 = toLight;
                let _e3535 = along;
                glass = mix(_e3520, vec3(1f), vec3(((_e3526.x * pow(min(1f, _e3529), 1.5f)) * (1f - pow(_e3535, 1.5f)))));
            }
        }
    }
    let _e3542 = glass;
    let _e3546 = params.slot[65];
    let _e3552 = params.slot[65];
    let _e3555 = aa;
    let _e3560 = params.slot[65];
    let _e3563 = aa;
    let _e3565 = dist;
    let _e3570 = params.slot[65];
    let _e3573 = own_1;
    glass = mix(_e3542, vec3(_e3546.w), vec3(((smoothstep((-(_e3552.x) - _e3555), (-(_e3560.x) + _e3563), _e3565) * _e3570.y) * _e3573)));
    let _e3577 = outsideCol;
    let _e3578 = glass;
    let _e3583 = clamp(_e3578, vec3(0f), vec3(1f));
    let _e3589 = mask;
    let _e3590 = cover_1;
    col = mix(_e3577, vec4<f32>(_e3583.x, _e3583.y, _e3583.z, 1f), vec4((_e3589 * _e3590)));
    let _e3595 = gl_FragCoord_1;
    let _e3600 = params.slot[67];
    if (_e3600.x == 1f) {
        let _e3604 = gl_FragCoord_1;
        local_26 = _e3604.y;
    } else {
        let _e3609 = params.slot[0];
        let _e3612 = gl_FragCoord_1;
        local_26 = (_e3609.y - _e3612.y);
    }
    let _e3616 = local_26;
    let _e3621 = params.slot[0];
    let _e3624 = textureSample(texuFront, glassSampler, (vec2<f32>(_e3595.x, _e3616) / _e3621.xy));
    let _e3625 = mask;
    let _e3627 = cover_1;
    let _e3632 = params.slot[50];
    let _e3639 = params.slot[43];
    fg = ((((_e3624 * _e3625) * _e3627) * _e3632.x) * step(0.5f, _e3639.x));
    let _e3644 = fg;
    let _e3645 = col;
    let _e3647 = fg;
    outColor = (_e3644 + (_e3645 * (1f - _e3647.w)));
    return;
}

@fragment 
fn main(@builtin(position) gl_FragCoord: vec4<f32>) -> FragmentOutput {
    gl_FragCoord_1 = gl_FragCoord;
    main_1();
    let _e18 = outColor;
    return FragmentOutput(_e18);
}
