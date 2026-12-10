struct Params {
    slot: array<vec4<f32>, 121>,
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
    var outsideCol: vec4<f32>;
    var glowAt: f32 = 0f;
    var gd_1: vec2<f32>;
    var local_11: f32;
    var edgeDist: f32;
    var halo: f32;
    var pageL: f32;
    var pageMax: f32;
    var cover: f32;
    var aa: f32;
    var mask: f32;
    var cover_1: f32 = 1f;
    var fade: f32;
    var i_8: i32 = 0i;
    var s_2: f32;
    var lit: f32 = 1f;
    var own: f32;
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
    var c_3: vec3<f32>;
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
    var i_9: i32 = 0i;
    var clearNear: bool;
    var local_18: f32;
    var local_19: f32;
    var t_3: f32;
    var w_2: f32;
    var local_20: vec3<f32>;
    var look: vec3<f32>;
    var i_10: i32 = 0i;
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
    var i_11: i32 = 0i;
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
    var local_23: f32;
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
                    let _e570 = d_11;
                    let _e571 = mine;
                    let _e579 = params.slot[2];
                    let _e585 = params.slot[120];
                    join = (_e568.y * exp((-(max((_e570 - _e571), 0f)) / max((_e579.y * _e585.x), 0.5f))));
                    let _e594 = r_6;
                    let _e596 = join;
                    apart = (_e594 * (1f - _e596));
                    let _e600 = apartAll;
                    let _e601 = apart;
                    apartAll = (_e600 + _e601);
                    let _e603 = local_10;
                    let _e605 = i_7;
                    let _e609 = params.slot[(108i + _e605)];
                    let _e613 = i_7;
                    let _e617 = params.slot[(108i + _e613)];
                    gd = ((_e603 - _e609.xy) / vec2(max(_e617.z, 1f)));
                    let _e625 = i_7;
                    let _e629 = params.slot[(108i + _e625)];
                    let _e631 = gd;
                    let _e632 = gd;
                    glow = (_e629.w * exp(-(dot(_e631, _e632))));
                    let _e639 = i_7;
                    let _e643 = params.slot[(112i + _e639)];
                    let _e646 = local_10;
                    let _e648 = i_7;
                    let _e652 = params.slot[(112i + _e648)];
                    let _e657 = i_7;
                    let _e661 = params.slot[(112i + _e657)];
                    light = (_e643.w * max((1f - (length((_e646 - _e652.xy)) / max(_e661.z, 0.001f))), 0f));
                    let _e671 = glowNear;
                    let _e672 = apart;
                    let _e673 = glow;
                    glowNear = (_e671 + (_e672 * _e673));
                    let _e676 = lightNear;
                    let _e677 = apart;
                    let _e678 = light;
                    lightNear = (_e676 + (_e677 * _e678));
                    let _e681 = glowJoined;
                    let _e682 = join;
                    let _e683 = glow;
                    glowJoined = (_e681 + (_e682 * _e683));
                    let _e686 = lightJoined;
                    let _e687 = join;
                    let _e688 = light;
                    lightJoined = (_e686 + (_e687 * _e688));
                }
                continuing {
                    let _e361 = i_7;
                    i_7 = (_e361 + 1i);
                }
            }
            let _e691 = mine;
            let _e692 = nearest;
            side = (_e691 - _e692);
            let _e695 = side;
            let _e700 = params.slot[5];
            share = clamp((0.5f - (_e695 / (4f * _e700.x))), 0f, 1f);
            let _e708 = sumScale;
            let _e709 = nearTotal;
            scale = (_e708 / _e709);
            let _e711 = sumBevel;
            let _e712 = nearTotal;
            bevel_2 = (_e711 / _e712);
            let _e714 = sumRefract;
            let _e715 = nearTotal;
            refract = (_e714 / _e715);
            let _e720 = params.slot[49];
            let _e722 = scale;
            blurShift = (_e720.x + log2(max(_e722, 0.001f)));
            let _e727 = sumShadow;
            let _e729 = nearTotal;
            shadowAmount = (_e727.x / _e729);
            let _e731 = sumShadow;
            let _e733 = nearTotal;
            shadowSoft = (_e731.y / _e733);
            let _e735 = sumShadow;
            let _e737 = nearTotal;
            shadowOffset = (_e735.z / _e737);
            let _e739 = sumPlace;
            let _e741 = nearTotal;
            ny = (_e739.x / _e741);
            let _e743 = sumPlace;
            let _e745 = nearTotal;
            nx = (_e743.y / _e745);
            let _e747 = sumPlace;
            let _e749 = nearTotal;
            ly = (_e747.z / _e749);
            let _e751 = sumDir;
            let _e752 = sumDir;
            if (dot(_e751, _e752) > 0.000001f) {
                let _e756 = sumDir;
                lightDir = normalize(_e756);
            }
            let _e758 = sumAlpha;
            let _e759 = nearTotal;
            lineAlpha = (_e758 / _e759);
            let _e761 = sumAlpha;
            if (_e761 > 0.0001f) {
                {
                    let _e764 = sumLine;
                    let _e765 = sumAlpha;
                    lineColor = (_e764 / vec3(_e765));
                    let _e768 = sumWidth;
                    let _e769 = sumAlpha;
                    lineWidth = (_e768 / _e769);
                }
            }
            let _e771 = sumMirror;
            let _e772 = nearTotal;
            mirrorShape = (_e771 / vec3(_e772));
            let _e775 = glowNear;
            let _e776 = nearTotal;
            let _e778 = glowJoined;
            glowNear = ((_e775 / _e776) + _e778);
            let _e780 = lightNear;
            let _e781 = nearTotal;
            let _e783 = lightJoined;
            lightNear = ((_e780 / _e781) + _e783);
            let _e786 = apartAll;
            let _e787 = nearTotal;
            ownLight = (1f - (_e786 / _e787));
        }
    }
    let _e793 = ny;
    vFade = ((smoothstep(-0.1f, 0.9f, _e793) * 0.92f) + 0.08f);
    let _e802 = scale;
    let _e805 = scale;
    let _e807 = dist;
    let _e813 = params.slot[33];
    outside = mix(smoothstep((-4f * _e802), (14f * _e805), _e807), 1f, _e813.x);
    let _e820 = scale;
    let _e822 = shadowSoft;
    let _e823 = local_10;
    let _e825 = shadowOffset;
    let _e828 = caster((_e823 - vec2<f32>(0f, _e825)));
    near = (1f - smoothstep((-6f * _e820), _e822, _e828));
    let _e835 = scale;
    let _e837 = shadowSoft;
    let _e840 = local_10;
    let _e842 = shadowOffset;
    let _e847 = caster((_e840 - vec2<f32>(0f, (_e842 * 1.6f))));
    far = (1f - smoothstep((-10f * _e835), (_e837 * 1.5f), _e847));
    let _e851 = px;
    let _e853 = px;
    let _e859 = params.slot[0];
    let _e862 = px;
    let _e868 = params.slot[0];
    let _e871 = px;
    border = min(min(_e851.x, _e853.y), min((_e859.x - _e862.x), (_e868.y - _e871.y)));
    let _e877 = near;
    let _e878 = far;
    let _e880 = shadowAmount;
    let _e882 = vFade;
    let _e884 = outside;
    let _e891 = border;
    sh = (clamp(((((_e877 + _e878) * _e880) * _e882) * _e884), 0f, 0.85f) * smoothstep(0f, 14f, _e891));
    let _e900 = sh;
    let _e902 = dim((1f - _e900));
    outsideCol = vec4<f32>(0f, 0f, 0f, (1f - _e902));
    let _e911 = params.slot[60];
    if (_e911.w > 0f) {
        {
            let _e915 = local_10;
            let _e919 = params.slot[60];
            let _e925 = params.slot[60];
            gd_1 = ((_e915 - _e919.xy) / vec2(max(_e925.z, 1f)));
            let _e935 = params.slot[60];
            let _e937 = gd_1;
            let _e938 = gd_1;
            glowAt = (_e935.w * exp(-(dot(_e937, _e938))));
            let _e946 = params.slot[61];
            if (_e946.x > 0.5f) {
                {
                    let _e954 = params.slot[61];
                    if (_e954.x > 1.5f) {
                        let _e959 = local_10;
                        let _e963 = params.slot[19];
                        let _e969 = params.slot[19];
                        let _e974 = params.slot[20];
                        let _e977 = roundRect((_e959 - _e963.xy), _e969.zw, _e974.x);
                        local_11 = _e977;
                    } else {
                        let _e978 = local_10;
                        let _e982 = params.slot[8];
                        let _e990 = params.slot[11];
                        let _e991 = bodyRect((_e978 - vec2<f32>(_e982.x, 0f)), _e990);
                        local_11 = _e991;
                    }
                    let _e993 = local_11;
                    edgeDist = _e993;
                    let _e995 = glowAt;
                    let _e999 = params.slot[61];
                    let _e1003 = edgeDist;
                    let _e1013 = border;
                    halo = (((_e995 * _e999.y) * exp((-(max(_e1003, 0f)) / 28f))) * smoothstep(0f, 14f, _e1013));
                    let _e1020 = params.slot[36];
                    pageL = max(dot(_e1020.xyz, vec3<f32>(0.2126f, 0.7152f, 0.0722f)), 0.0001f);
                    let _e1033 = params.slot[36];
                    let _e1039 = params.slot[36];
                    let _e1046 = params.slot[36];
                    pageMax = max(max(_e1033.x, _e1039.y), _e1046.z);
                    let _e1051 = pageL;
                    let _e1054 = halo;
                    let _e1058 = pageL;
                    let _e1062 = pageMax;
                    let _e1065 = pageMax;
                    cover = clamp(((((pow(_e1051, (1f / (1f + _e1054))) / _e1058) - 1f) * _e1062) / max((1f - _e1065), 0.001f)), 0f, 1f);
                    let _e1077 = params.slot[36];
                    let _e1079 = pageMax;
                    let _e1084 = cover;
                    let _e1085 = ((_e1077.xyz / vec3(max(_e1079, 0.001f))) * _e1084);
                    let _e1086 = cover;
                    let _e1087 = outsideCol;
                    let _e1090 = cover;
                    outsideCol = vec4<f32>(_e1085.x, _e1085.y, _e1085.z, (_e1086 + (_e1087.w * (1f - _e1090))));
                }
            }
        }
    }
    let _e1098 = dist;
    let _e1099 = fwidth(_e1098);
    aa = max(_e1099, 0.0001f);
    let _e1104 = aa;
    let _e1106 = aa;
    let _e1107 = dist;
    mask = (1f - smoothstep(-(_e1104), _e1106, _e1107));
    let _e1116 = params.slot[79];
    if (_e1116.x > 0f) {
        {
            let _e1120 = outsideCol;
            let _e1121 = share;
            outsideCol = (_e1120 * _e1121);
            let _e1127 = params.slot[69];
            fade = (4f * _e1127.x);
            loop {
                let _e1133 = i_8;
                if !((_e1133 < 4i)) {
                    break;
                }
                {
                    let _e1140 = i_8;
                    let _e1145 = params.slot[79];
                    if (f32(_e1140) >= _e1145.x) {
                        break;
                    }
                    let _e1148 = mine;
                    let _e1149 = i_8;
                    let _e1151 = nearD[_e1149];
                    s_2 = (_e1148 - _e1151);
                    let _e1155 = i_8;
                    let _e1159 = params.slot[(116i + _e1155)];
                    if (_e1159.x > 0.5f) {
                        let _e1163 = cover_1;
                        let _e1164 = s_2;
                        let _e1165 = fade;
                        let _e1170 = params.slot[5];
                        cover_1 = (_e1163 * step(_e1164, (_e1165 + (2f * _e1170.x))));
                    } else {
                        let _e1176 = cover_1;
                        let _e1177 = fade;
                        let _e1178 = fade;
                        let _e1180 = s_2;
                        cover_1 = (_e1176 * smoothstep(_e1177, -(_e1178), _e1180));
                    }
                }
                continuing {
                    let _e1137 = i_8;
                    i_8 = (_e1137 + 1i);
                }
            }
            let _e1183 = cover_1;
            let _e1186 = pre;
            if ((_e1183 <= 0f) && !(_e1186)) {
                {
                    let _e1189 = outsideCol;
                    let _e1191 = mask;
                    outColor = (_e1189 * (1f - _e1191));
                    return;
                }
            }
        }
    }
    let _e1194 = mask;
    let _e1197 = pre;
    if ((_e1194 <= 0f) && !(_e1197)) {
        {
            let _e1200 = outsideCol;
            outColor = _e1200;
            return;
        }
    }
    let _e1206 = params.slot[20];
    if (_e1206.y > 0f) {
        let _e1215 = local_10;
        let _e1219 = params.slot[8];
        let _e1227 = params.slot[11];
        let _e1228 = bodyRect((_e1215 - vec2<f32>(_e1219.x, 0f)), _e1227);
        lit = (1f - smoothstep(-2f, 8f, _e1228));
    }
    let _e1232 = lit;
    let _e1237 = params.slot[65];
    own = ((1f - _e1232) * _e1237.z);
    let _e1244 = params.slot[50];
    let _e1249 = params.slot[64];
    let _e1251 = own;
    frostCover = mix(_e1244.x, _e1249.x, _e1251);
    let _e1257 = params.slot[51];
    let _e1262 = params.slot[64];
    let _e1264 = own;
    frostBlur = mix(_e1257.x, _e1262.y, _e1264);
    let _e1270 = params.slot[55];
    let _e1275 = params.slot[64];
    let _e1277 = own;
    bendCurve = mix(_e1270.x, _e1275.z, _e1277);
    let _e1283 = params.slot[56];
    let _e1288 = params.slot[64];
    let _e1290 = own;
    edgeBand = mix(_e1283.x, _e1288.w, _e1290);
    let _e1294 = scale;
    e = (1.25f * _e1294);
    let _e1297 = local_10;
    let _e1298 = bevel_2;
    let _e1299 = height(_e1297, _e1298);
    h_2 = _e1299;
    let _e1301 = local_10;
    let _e1302 = e;
    let _e1306 = bevel_2;
    let _e1307 = height((_e1301 + vec2<f32>(_e1302, 0f)), _e1306);
    let _e1308 = h_2;
    let _e1310 = local_10;
    let _e1312 = e;
    let _e1315 = bevel_2;
    let _e1316 = height((_e1310 + vec2<f32>(0f, _e1312)), _e1315);
    let _e1317 = h_2;
    let _e1320 = e;
    grad = (vec2<f32>((_e1307 - _e1308), (_e1316 - _e1317)) / vec2(_e1320));
    let _e1324 = grad;
    let _e1328 = scale;
    let _e1329 = ((-(_e1324) * 42f) * _e1328);
    normal = normalize(vec3<f32>(_e1329.x, _e1329.y, 1f));
    let _e1337 = h_2;
    depth = clamp((1f - _e1337), 0f, 1f);
    let _e1345 = bevel_2;
    let _e1346 = edgeBand;
    let _e1348 = dist;
    edge = (1f - smoothstep(0f, (_e1345 * _e1346), -(_e1348)));
    let _e1353 = local_10;
    let _e1354 = e;
    let _e1358 = shape((_e1353 + vec2<f32>(_e1354, 0f)));
    let _e1359 = dist;
    let _e1361 = local_10;
    let _e1363 = e;
    let _e1366 = shape((_e1361 + vec2<f32>(0f, _e1363)));
    let _e1367 = dist;
    dir = normalize((vec2<f32>((_e1358 - _e1359), (_e1366 - _e1367)) + vec2(0.000001f)));
    let _e1379 = params.slot[43];
    let _e1386 = params.slot[58];
    if ((_e1379.x > 0.5f) && (_e1386.x > 0f)) {
        {
            let _e1391 = local_10;
            let _e1392 = field(_e1391);
            fd = _e1392;
            let _e1394 = local_10;
            let _e1395 = e;
            let _e1399 = field((_e1394 + vec2<f32>(_e1395, 0f)));
            let _e1400 = fd;
            let _e1402 = local_10;
            let _e1404 = e;
            let _e1407 = field((_e1402 + vec2<f32>(0f, _e1404)));
            let _e1408 = fd;
            way = normalize((vec2<f32>((_e1399 - _e1400), (_e1407 - _e1408)) + vec2(0.000001f)));
            let _e1416 = dist;
            let _e1421 = params.slot[58];
            x = clamp((-(_e1416) / _e1421.x), 0f, 1f);
            let _e1431 = params.slot[58];
            let _e1435 = x;
            let _e1437 = x;
            pull = (_e1431.y * (1f - sqrt(((2f - _e1435) * _e1437))));
            let _e1446 = params.slot[1];
            let _e1451 = params.slot[8];
            middle = (_e1446.xy + vec2<f32>(_e1451.x, 0f));
            let _e1457 = middle;
            let _e1458 = local_10;
            let _e1462 = params.slot[8];
            let _e1470 = params.slot[58];
            let _e1475 = way;
            let _e1476 = pull;
            base = ((_e1457 + ((_e1458 - vec2<f32>(_e1462.x, 0f)) / vec2(_e1470.z))) - (_e1475 * _e1476));
            let _e1480 = way;
            let _e1481 = pull;
            let _e1486 = params.slot[58];
            spread_2 = ((_e1480 * _e1481) * _e1486.w);
            let _e1490 = spread_2;
            let _e1491 = spread_2;
            let _e1496 = params.slot[4];
            let _e1502 = params.slot[4];
            split_2 = (((dot(_e1490, _e1491) * _e1496.x) * _e1502.x) >= 0.04f);
            let _e1508 = frostBlur;
            let _e1511 = dist;
            let _e1512 = frostReach;
            if ((_e1508 > 0f) && (_e1511 < _e1512)) {
                {
                    let _e1515 = dist;
                    let _e1516 = frostDeep(_e1515);
                    deep = _e1516;
                    let _e1518 = deep;
                    if (_e1518 > 0f) {
                        let _e1521 = frostPicture();
                        local_12 = _e1521;
                    } else {
                        local_12 = vec3(0f);
                    }
                    let _e1525 = local_12;
                    frost = _e1525;
                    let _e1527 = deep;
                    if (_e1527 < 1f) {
                        {
                            let _e1530 = split_2;
                            if _e1530 {
                                let _e1531 = base;
                                let _e1532 = spread_2;
                                let _e1536 = frostBlur;
                                let _e1537 = frosted((_e1531 + (_e1532 * 0.7778f)), _e1536);
                                let _e1539 = base;
                                let _e1540 = frostBlur;
                                let _e1541 = frosted(_e1539, _e1540);
                                let _e1543 = base;
                                let _e1544 = spread_2;
                                let _e1548 = frostBlur;
                                let _e1549 = frosted((_e1543 - (_e1544 * 0.7778f)), _e1548);
                                local_13 = vec3<f32>(_e1537.x, _e1541.y, _e1549.z);
                            } else {
                                let _e1552 = base;
                                let _e1553 = frostBlur;
                                let _e1554 = frosted(_e1552, _e1553);
                                local_13 = _e1554;
                            }
                            let _e1556 = local_13;
                            here = _e1556;
                            let _e1558 = here;
                            let _e1559 = frost;
                            let _e1560 = deep;
                            frost = mix(_e1558, _e1559, vec3(_e1560));
                        }
                    }
                    let _e1563 = pre;
                    if _e1563 {
                        {
                            let _e1564 = frost;
                            outColor = vec4<f32>(_e1564.x, _e1564.y, _e1564.z, 1f);
                            return;
                        }
                    }
                    let _e1570 = frost;
                    glass = _e1570;
                }
            } else {
                let _e1571 = split_2;
                if _e1571 {
                    {
                        let _e1572 = spread_2;
                        let _e1577 = params.slot[4];
                        wide = max(log2(max(((length(_e1572) * _e1577.x) / 3f), 1f)), 0f);
                        let _e1588 = base;
                        let _e1589 = spread_2;
                        let _e1591 = toUv((_e1588 + _e1589));
                        let _e1592 = wide;
                        let _e1593 = backdrop(_e1591, _e1592);
                        a_5 = _e1593;
                        let _e1595 = base;
                        let _e1596 = spread_2;
                        let _e1600 = toUv((_e1595 + (_e1596 * 0.6667f)));
                        let _e1601 = wide;
                        let _e1602 = backdrop(_e1600, _e1601);
                        b_4 = _e1602;
                        let _e1604 = base;
                        let _e1605 = spread_2;
                        let _e1609 = toUv((_e1604 + (_e1605 * 0.3333f)));
                        let _e1610 = wide;
                        let _e1611 = backdrop(_e1609, _e1610);
                        c_3 = _e1611;
                        let _e1613 = base;
                        let _e1614 = toUv(_e1613);
                        let _e1615 = wide;
                        let _e1616 = backdrop(_e1614, _e1615);
                        d_12 = _e1616;
                        let _e1618 = base;
                        let _e1619 = spread_2;
                        let _e1623 = toUv((_e1618 - (_e1619 * 0.3333f)));
                        let _e1624 = wide;
                        let _e1625 = backdrop(_e1623, _e1624);
                        f_3 = _e1625;
                        let _e1627 = base;
                        let _e1628 = spread_2;
                        let _e1632 = toUv((_e1627 - (_e1628 * 0.6667f)));
                        let _e1633 = wide;
                        let _e1634 = backdrop(_e1632, _e1633);
                        g = _e1634;
                        let _e1636 = base;
                        let _e1637 = spread_2;
                        let _e1639 = toUv((_e1636 - _e1637));
                        let _e1640 = wide;
                        let _e1641 = backdrop(_e1639, _e1640);
                        k_9 = _e1641;
                        let _e1643 = a_5;
                        let _e1645 = b_4;
                        let _e1650 = c_3;
                        let _e1657 = b_4;
                        let _e1661 = c_3;
                        let _e1666 = d_12;
                        let _e1669 = f_3;
                        let _e1674 = g;
                        let _e1681 = f_3;
                        let _e1685 = g;
                        let _e1690 = k_9;
                        glass = vec3<f32>((((_e1643.x + (_e1645.x * 0.6667f)) + (_e1650.x * 0.3333f)) * 0.5f), ((((((_e1657.y * 0.3333f) + (_e1661.y * 0.6667f)) + _e1666.y) + (_e1669.y * 0.6667f)) + (_e1674.y * 0.3333f)) / 3f), ((((_e1681.z * 0.3333f) + (_e1685.z * 0.6667f)) + _e1690.z) * 0.5f));
                    }
                } else {
                    {
                        let _e1696 = base;
                        let _e1697 = toUv(_e1696);
                        let _e1699 = backdrop(_e1697, 0f);
                        glass = _e1699;
                    }
                }
            }
            let _e1703 = params.slot[54];
            if (_e1703.x != 1f) {
                let _e1707 = glass;
                let _e1714 = glass;
                let _e1718 = params.slot[54];
                glass = max(mix(vec3(dot(_e1707, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e1714, vec3(_e1718.x)), vec3(0f));
            }
        }
    } else {
        let _e1728 = params.slot[43];
        let _e1735 = params.slot[57];
        let _e1743 = params.slot[57];
        if ((_e1728.x > 0.5f) && ((_e1735.x > 0f) || (_e1743.y > 0f))) {
            {
                let _e1750 = dist;
                let _e1751 = radialRatio(_e1750);
                ratio = _e1751;
                let _e1756 = params.slot[49];
                sharpLod = max(_e1756.x, 0f);
                let _e1764 = params.slot[51];
                let _e1768 = dist;
                let _e1769 = frostReach;
                if ((_e1764.x > 0f) && (_e1768 < _e1769)) {
                    {
                        let _e1772 = dist;
                        let _e1773 = frostDeep(_e1772);
                        deep_1 = _e1773;
                        let _e1775 = deep_1;
                        if (_e1775 > 0f) {
                            let _e1778 = frostPicture();
                            local_14 = _e1778;
                        } else {
                            local_14 = vec3(0f);
                        }
                        let _e1782 = local_14;
                        frost_1 = _e1782;
                        let _e1784 = deep_1;
                        if (_e1784 < 1f) {
                            let _e1787 = local_10;
                            let _e1788 = dist;
                            let _e1792 = params.slot[51];
                            let _e1798 = params.slot[53];
                            let _e1800 = ratio;
                            let _e1805 = frostedRadial(_e1787, _e1788, (_e1792.x * mix(1f, _e1798.x, pow(_e1800, 1.3f))));
                            let _e1806 = frost_1;
                            let _e1807 = deep_1;
                            frost_1 = mix(_e1805, _e1806, vec3(_e1807));
                        }
                        let _e1810 = pre;
                        if _e1810 {
                            {
                                let _e1811 = frost_1;
                                outColor = vec4<f32>(_e1811.x, _e1811.y, _e1811.z, 1f);
                                return;
                            }
                        }
                        let _e1820 = params.slot[52];
                        if (_e1820.x < 1f) {
                            let _e1827 = params.slot[1];
                            let _e1829 = local_10;
                            let _e1831 = local_10;
                            let _e1832 = dist;
                            let _e1833 = radialBend(_e1831, _e1832);
                            let _e1837 = params.slot[46];
                            let _e1841 = sharpLod;
                            let _e1842 = bent((_e1827.xy + _e1829), _e1833, (_e1837.x * 0.35f), _e1841);
                            let _e1843 = frost_1;
                            let _e1847 = params.slot[52];
                            local_15 = mix(_e1842, _e1843, vec3(_e1847.x));
                        } else {
                            let _e1851 = frost_1;
                            local_15 = _e1851;
                        }
                        let _e1853 = local_15;
                        glass = _e1853;
                    }
                } else {
                    {
                        let _e1857 = params.slot[1];
                        let _e1859 = local_10;
                        let _e1861 = local_10;
                        let _e1862 = dist;
                        let _e1863 = radialBend(_e1861, _e1862);
                        let _e1867 = params.slot[46];
                        let _e1871 = sharpLod;
                        let _e1872 = bent((_e1857.xy + _e1859), _e1863, (_e1867.x * 0.35f), _e1871);
                        glass = _e1872;
                    }
                }
                let _e1876 = params.slot[54];
                if (_e1876.x != 1f) {
                    let _e1880 = glass;
                    let _e1887 = glass;
                    let _e1891 = params.slot[54];
                    glass = max(mix(vec3(dot(_e1880, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e1887, vec3(_e1891.x)), vec3(0f));
                }
            }
        } else {
            let _e1901 = params.slot[43];
            if (_e1901.x > 0.5f) {
                {
                    let _e1905 = edge;
                    bendEdge = _e1905;
                    let _e1907 = dir;
                    bendDir = _e1907;
                    let _e1912 = params.slot[9];
                    if (_e1912.x > 0f) {
                        {
                            let _e1916 = local_10;
                            let _e1917 = field(_e1916);
                            fd_1 = _e1917;
                            let _e1919 = local_10;
                            let _e1920 = e;
                            let _e1924 = field((_e1919 + vec2<f32>(_e1920, 0f)));
                            let _e1925 = fd_1;
                            let _e1927 = local_10;
                            let _e1929 = e;
                            let _e1932 = field((_e1927 + vec2<f32>(0f, _e1929)));
                            let _e1933 = fd_1;
                            bendDir = normalize((vec2<f32>((_e1924 - _e1925), (_e1932 - _e1933)) + vec2(0.000001f)));
                            let _e1945 = params.slot[9];
                            let _e1947 = fd_1;
                            bendEdge = (1f - smoothstep(0f, _e1945.x, -(_e1947)));
                        }
                    }
                    let _e1951 = local_10;
                    let _e1955 = params.slot[45];
                    let _e1957 = h_2;
                    magnified = (_e1951 / vec2(((_e1955.x * _e1957) + 1f)));
                    let _e1964 = bendDir;
                    let _e1966 = refract;
                    let _e1968 = bendEdge;
                    let _e1969 = bendCurve;
                    bend_2 = ((-(_e1964) * _e1966) * pow(_e1968, _e1969));
                    let _e1976 = params.slot[46];
                    let _e1981 = own;
                    split_3 = ((_e1976.x * 0.35f) * (1f - _e1981));
                    let _e1988 = params.slot[47];
                    let _e1993 = params.slot[48];
                    let _e1995 = bendEdge;
                    let _e1999 = blurShift;
                    lod_6 = max((mix(_e1988.x, _e1993.x, pow(_e1995, 1.3f)) + _e1999), 0f);
                    let _e2007 = params.slot[1];
                    let _e2009 = magnified;
                    at = (_e2007.xy + _e2009);
                    let _e2012 = frostBlur;
                    let _e2015 = dist;
                    let _e2016 = frostReach;
                    if ((_e2012 > 0f) && (_e2015 < _e2016)) {
                        {
                            let _e2019 = dist;
                            let _e2020 = frostDeep(_e2019);
                            deep_2 = _e2020;
                            let _e2022 = deep_2;
                            if (_e2022 > 0f) {
                                let _e2025 = frostPicture();
                                local_16 = _e2025;
                            } else {
                                local_16 = vec3(0f);
                            }
                            let _e2029 = local_16;
                            frost_2 = _e2029;
                            let _e2031 = deep_2;
                            if (_e2031 < 1f) {
                                let _e2034 = at;
                                let _e2035 = bend_2;
                                let _e2037 = frostBlur;
                                let _e2042 = params.slot[53];
                                let _e2044 = bendEdge;
                                let _e2049 = frosted((_e2034 + _e2035), (_e2037 * mix(1f, _e2042.x, pow(_e2044, 1.3f))));
                                let _e2050 = frost_2;
                                let _e2051 = deep_2;
                                frost_2 = mix(_e2049, _e2050, vec3(_e2051));
                            }
                            let _e2054 = pre;
                            if _e2054 {
                                {
                                    let _e2055 = frost_2;
                                    outColor = vec4<f32>(_e2055.x, _e2055.y, _e2055.z, 1f);
                                    return;
                                }
                            }
                            let _e2064 = params.slot[52];
                            if (_e2064.x < 1f) {
                                let _e2068 = at;
                                let _e2069 = bend_2;
                                let _e2070 = split_3;
                                let _e2071 = lod_6;
                                let _e2072 = bent(_e2068, _e2069, _e2070, _e2071);
                                let _e2073 = frost_2;
                                let _e2077 = params.slot[52];
                                local_17 = mix(_e2072, _e2073, vec3(_e2077.x));
                            } else {
                                let _e2081 = frost_2;
                                local_17 = _e2081;
                            }
                            let _e2083 = local_17;
                            glass = _e2083;
                        }
                    } else {
                        {
                            let _e2084 = at;
                            let _e2085 = bend_2;
                            let _e2086 = split_3;
                            let _e2087 = lod_6;
                            let _e2088 = bent(_e2084, _e2085, _e2086, _e2087);
                            glass = _e2088;
                        }
                    }
                    let _e2092 = params.slot[54];
                    let _e2097 = params.slot[66];
                    let _e2099 = own;
                    vivid = mix(_e2092.x, _e2097.w, _e2099);
                    let _e2102 = vivid;
                    if (_e2102 != 1f) {
                        let _e2105 = glass;
                        let _e2112 = glass;
                        let _e2113 = vivid;
                        glass = max(mix(vec3(dot(_e2105, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e2112, vec3(_e2113)), vec3(0f));
                    }
                }
            } else {
                {
                    let _e2122 = params.slot[36];
                    let _e2127 = params.slot[37];
                    let _e2130 = edge;
                    let _e2134 = params.slot[35];
                    glass = mix(_e2122.xyz, _e2127.xyz, vec3((1f - (_e2130 * _e2134.x))));
                }
            }
        }
    }
    let _e2140 = pre;
    if _e2140 {
        {
            outColor = vec4(0f);
            return;
        }
    }
    let _e2147 = ny;
    let _e2151 = nx;
    let _e2159 = params.slot[26];
    let _e2167 = params.slot[27];
    let _e2170 = lit;
    top = ((((((1f - smoothstep(-0.05f, 0.75f, _e2147)) * (1f - (_e2151 * 0.12f))) * _e2159.x) * 0.6f) + _e2167.x) * _e2170);
    let _e2178 = top;
    let _e2182 = dim_1((vec3(1f) - (vec3<f32>(1f, 1f, 0.72f) * _e2178)));
    topDim = _e2182;
    let _e2184 = glass;
    let _e2185 = topDim;
    glass = (_e2184 * _e2185);
    let _e2187 = glass;
    seenThrough = _e2187;
    let _e2189 = glass;
    let _e2193 = params.slot[37];
    let _e2198 = params.slot[66];
    let _e2200 = own;
    let _e2203 = frostCover;
    let _e2208 = params.slot[43];
    glass = mix(_e2189, mix(_e2193.xyz, _e2198.xyz, vec3(_e2200)), vec3((_e2203 * step(0.5f, _e2208.x))));
    let _e2219 = params.slot[79];
    if (_e2219.x > 0f) {
        {
            let _e2223 = glass;
            sumLook = _e2223;
            loop {
                let _e2231 = i_9;
                if !((_e2231 < 4i)) {
                    break;
                }
                {
                    let _e2238 = i_9;
                    let _e2243 = params.slot[79];
                    if (f32(_e2238) >= _e2243.x) {
                        break;
                    }
                    let _e2247 = i_9;
                    let _e2251 = params.slot[(96i + _e2247)];
                    clearNear = (_e2251.y > 0.5f);
                    let _e2256 = clearNear;
                    let _e2260 = params.slot[43];
                    if (_e2256 == (_e2260.x > 0.5f)) {
                        let _e2265 = i_9;
                        let _e2267 = nearT[_e2265];
                        local_19 = _e2267;
                    } else {
                        let _e2268 = clearNear;
                        if _e2268 {
                            local_18 = 0f;
                        } else {
                            let _e2272 = i_9;
                            let _e2274 = nearT[_e2272];
                            local_18 = min(1f, (2f * _e2274));
                        }
                        let _e2278 = local_18;
                        local_19 = _e2278;
                    }
                    let _e2280 = local_19;
                    t_3 = _e2280;
                    let _e2282 = t_3;
                    let _e2284 = t_3;
                    w_2 = (_e2282 / max((1f - _e2284), 0.0001f));
                    let _e2290 = clearNear;
                    if _e2290 {
                        let _e2291 = seenThrough;
                        let _e2293 = i_9;
                        let _e2297 = params.slot[(88i + _e2293)];
                        let _e2300 = i_9;
                        let _e2304 = params.slot[(88i + _e2300)];
                        local_20 = mix(_e2291, _e2297.xyz, vec3(_e2304.w));
                    } else {
                        let _e2311 = params.slot[36];
                        let _e2314 = i_9;
                        let _e2318 = params.slot[(88i + _e2314)];
                        let _e2321 = edge;
                        let _e2325 = params.slot[35];
                        let _e2331 = topDim;
                        local_20 = (mix(_e2311.xyz, _e2318.xyz, vec3((1f - (_e2321 * _e2325.x)))) * _e2331);
                    }
                    let _e2334 = local_20;
                    look = _e2334;
                    let _e2336 = sumLook;
                    let _e2337 = w_2;
                    let _e2338 = look;
                    sumLook = (_e2336 + (_e2337 * _e2338));
                    let _e2341 = sumW;
                    let _e2342 = w_2;
                    sumW = (_e2341 + _e2342);
                    let _e2344 = sumMirrors;
                    let _e2345 = w_2;
                    let _e2347 = i_9;
                    let _e2351 = params.slot[(104i + _e2347)];
                    sumMirrors = (_e2344 + (_e2345 * _e2351.w));
                }
                continuing {
                    let _e2235 = i_9;
                    i_9 = (_e2235 + 1i);
                }
            }
            let _e2355 = sumLook;
            let _e2356 = sumW;
            glass = (_e2355 / vec3(_e2356));
            let _e2359 = sumMirrors;
            let _e2360 = sumW;
            mirrorShare = (_e2359 / _e2360);
            loop {
                let _e2364 = i_10;
                if !((_e2364 < 4i)) {
                    break;
                }
                {
                    let _e2371 = i_10;
                    let _e2376 = params.slot[79];
                    if (f32(_e2371) >= _e2376.x) {
                        break;
                    }
                    let _e2379 = mirrorShare;
                    let _e2382 = i_10;
                    let _e2384 = nearT[_e2382];
                    let _e2387 = i_10;
                    let _e2389 = nearT[_e2387];
                    mirrorShare = (_e2379 * (1f - ((4f * _e2384) * (1f - _e2389))));
                }
                continuing {
                    let _e2368 = i_10;
                    i_10 = (_e2368 + 1i);
                }
            }
        }
    }
    let _e2394 = dir;
    up = clamp(-(_e2394.y), 0f, 1f);
    let _e2401 = dir;
    right = clamp(_e2401.x, 0f, 1f);
    let _e2407 = dir;
    left = clamp(-(_e2407.x), 0f, 1f);
    let _e2414 = dir;
    down = clamp(_e2414.y, 0f, 1f);
    let _e2423 = params.slot[25];
    let _e2425 = lit;
    inner = (_e2423.x * _e2425);
    let _e2428 = bevel_2;
    let _e2432 = bevel_2;
    let _e2436 = dist;
    innerBand = smoothstep((_e2428 * -0.19f), (_e2432 * -0.024f), _e2436);
    let _e2439 = glass;
    let _e2441 = innerBand;
    let _e2442 = up;
    let _e2443 = left;
    let _e2447 = right;
    let _e2451 = down;
    let _e2456 = inner;
    let _e2461 = dim((1f - (((_e2441 * (((_e2442 + (_e2443 * 0.6f)) + (_e2447 * 0.3f)) + (_e2451 * 0.15f))) * _e2456) * 2.2f)));
    glass = (_e2439 * _e2461);
    let _e2463 = bevel_2;
    let _e2467 = bevel_2;
    let _e2471 = dist;
    deepBand = smoothstep((_e2463 * -0.73f), (_e2467 * -0.13f), _e2471);
    let _e2474 = glass;
    let _e2476 = deepBand;
    let _e2477 = left;
    let _e2479 = inner;
    let _e2484 = dim((1f - (((_e2476 * _e2477) * _e2479) * 2f)));
    glass = (_e2474 * _e2484);
    let _e2486 = dist;
    let _e2487 = bevel_2;
    let _e2491 = bevel_2;
    hx = ((_e2486 + (_e2487 * 0.45f)) / (_e2491 * 0.26f));
    let _e2496 = hx;
    let _e2498 = hx;
    ring = exp((-(_e2496) * _e2498));
    let _e2502 = glass;
    let _e2504 = ring;
    let _e2505 = right;
    let _e2508 = up;
    let _e2512 = left;
    let _e2516 = down;
    let _e2521 = inner;
    let _e2526 = dim((1f - (((_e2504 * ((((_e2505 * 0.9f) + (_e2508 * 0.5f)) + (_e2512 * 0.4f)) + (_e2516 * 0.3f))) * _e2521) * 1.5f)));
    glass = (_e2502 * _e2526);
    let _e2529 = normal;
    fresnel = pow(clamp((1f - _e2529.z), 0f, 1f), 6f);
    let _e2541 = params.slot[5];
    let _e2545 = scale;
    let _e2550 = params.slot[28];
    rimW = (max((_e2541.x * 1.1f), _e2545) * _e2550.x);
    let _e2556 = rimW;
    let _e2559 = dist;
    let _e2560 = rimW;
    rimLine = (1f - smoothstep(0f, (_e2556 * 1.6f), abs((_e2559 + (_e2560 * 1.8f)))));
    let _e2568 = ly;
    let _e2570 = scale;
    let _e2574 = ly;
    let _e2576 = scale;
    fall = exp((-((_e2568 / (30f * _e2570))) * (_e2574 / (30f * _e2576))));
    let _e2582 = right;
    let _e2583 = right;
    let _e2585 = fall;
    let _e2589 = down;
    let _e2590 = down;
    let _e2595 = left;
    let _e2596 = left;
    studio = (((((_e2582 * _e2583) * _e2585) * 0.9f) + ((_e2589 * _e2590) * 0.2f)) + ((_e2595 * _e2596) * 0.55f));
    let _e2602 = dir;
    let _e2603 = lightDir;
    lightCos = dot(_e2602, _e2603);
    let _e2606 = lightCos;
    facing = clamp(_e2606, 0f, 1f);
    let _e2611 = lightCos;
    away = clamp(-(_e2611), 0f, 1f);
    let _e2617 = facing;
    let _e2618 = facing;
    let _e2622 = away;
    let _e2623 = away;
    aimed = (((_e2617 * _e2618) * 0.9f) + ((_e2622 * _e2623) * 0.55f));
    let _e2632 = params.slot[34];
    lean = (_e2632.x * 0.4f);
    let _e2637 = studio;
    let _e2638 = aimed;
    let _e2639 = lean;
    rimDir = mix(_e2637, _e2638, _e2639);
    let _e2642 = right;
    let _e2643 = facing;
    let _e2644 = lean;
    front = mix(_e2642, _e2643, _e2644);
    let _e2647 = left;
    let _e2648 = away;
    let _e2649 = lean;
    back_1 = mix(_e2647, _e2648, _e2649);
    let _e2652 = dist;
    let _e2654 = mirrorShape;
    into = clamp((-(_e2652) / _e2654.x), 0f, 1f);
    let _e2661 = mirrorShape;
    let _e2664 = into;
    look_1 = (_e2661.y * (1f - _e2664));
    let _e2671 = params.slot[1];
    let _e2673 = local_10;
    let _e2675 = dir;
    let _e2676 = dist;
    rimAt = ((_e2671.xy + _e2673) - (_e2675 * _e2676));
    let _e2680 = dir;
    let _e2683 = dir;
    let _e2686 = mirrorShape;
    across = ((vec2<f32>(-(_e2680.y), _e2683.x) * _e2686.z) * 0.7f);
    let _e2695 = params.slot[73];
    let _e2700 = params.slot[73];
    let _e2705 = into;
    mirrors = (((_e2695.x + _e2700.y) > 0f) && (_e2705 < 1f));
    let _e2713 = params.slot[2];
    let _e2719 = params.slot[2];
    inside = min(_e2713.x, _e2719.y);
    let _e2727 = mirrors;
    if _e2727 {
        local_21 = vec3(0f);
    } else {
        let _e2733 = params.slot[36];
        local_21 = _e2733.xyz;
    }
    let _e2736 = local_21;
    under = _e2736;
    loop {
        let _e2740 = i_11;
        if !((_e2740 < 3i)) {
            break;
        }
        {
            let _e2747 = look_1;
            let _e2750 = i_11;
            ahead = (_e2747 * (0.4f + (0.3f * f32(_e2750))));
            let _e2756 = rimAt;
            let _e2757 = dir;
            let _e2758 = ahead;
            at_1 = (_e2756 + (_e2757 * _e2758));
            let _e2762 = seen;
            let _e2763 = at_1;
            let _e2764 = mirrorShape;
            let _e2766 = around(_e2763, _e2764.z);
            let _e2769 = at_1;
            let _e2770 = across;
            let _e2772 = mirrorShape;
            let _e2774 = around((_e2769 + _e2770), _e2772.z);
            let _e2778 = at_1;
            let _e2779 = across;
            let _e2781 = mirrorShape;
            let _e2783 = around((_e2778 - _e2779), _e2781.z);
            let _e2787 = i_11;
            let _e2792 = params.slot[74][_e2787];
            seen = (_e2762 + ((((_e2766 * 0.4f) + (_e2774 * 0.3f)) + (_e2783 * 0.3f)) * _e2792));
            let _e2795 = mirrors;
            if _e2795 {
                {
                    let _e2796 = rimAt;
                    let _e2797 = dir;
                    let _e2798 = ahead;
                    let _e2799 = inside;
                    below = (_e2796 - (_e2797 * min(_e2798, _e2799)));
                    let _e2804 = under;
                    let _e2805 = below;
                    let _e2806 = mirrorShape;
                    let _e2808 = around(_e2805, _e2806.z);
                    let _e2811 = below;
                    let _e2812 = across;
                    let _e2814 = mirrorShape;
                    let _e2816 = around((_e2811 + _e2812), _e2814.z);
                    let _e2820 = below;
                    let _e2821 = across;
                    let _e2823 = mirrorShape;
                    let _e2825 = around((_e2820 - _e2821), _e2823.z);
                    let _e2829 = i_11;
                    let _e2834 = params.slot[74][_e2829];
                    under = (_e2804 + ((((_e2808 * 0.4f) + (_e2816 * 0.3f)) + (_e2825 * 0.3f)) * _e2834));
                }
            }
        }
        continuing {
            let _e2744 = i_11;
            i_11 = (_e2744 + 1i);
        }
    }
    let _e2837 = under;
    let _e2841 = params.slot[36];
    lies = abs((_e2837 - _e2841.xyz));
    let _e2849 = params.slot[36];
    let _e2851 = under;
    let _e2855 = params.slot[78];
    let _e2861 = params.slot[78];
    let _e2864 = lies;
    let _e2866 = lies;
    let _e2869 = lies;
    under = mix(_e2849.xyz, _e2851, vec3(smoothstep(_e2855.x, _e2861.y, max(max(_e2864.x, _e2866.y), _e2869.z))));
    let _e2875 = seen;
    let _e2877 = seen;
    let _e2880 = seen;
    seenMax = max(max(_e2875.x, _e2877.y), _e2880.z);
    let _e2886 = seen;
    let _e2887 = seenMax;
    let _e2894 = seenMax;
    let _e2899 = params.slot[75];
    bounce = mix(vec3(1f), (_e2886 / vec3(max(_e2887, 0.001f))), vec3((smoothstep(0.08f, 0.5f, _e2894) * _e2899.y)));
    let _e2908 = bounce;
    let _e2909 = down;
    rimCol = mix(vec3(1f), _e2908, vec3((_e2909 * 0.6f)));
    let _e2915 = rimCol;
    let _e2916 = bounce;
    let _e2920 = params.slot[75];
    let _e2924 = back_1;
    rimCol = mix(_e2915, (_e2916 * _e2920.x), vec3((_e2924 * 0.85f)));
    let _e2929 = glass;
    let _e2930 = rimCol;
    let _e2931 = rimLine;
    let _e2932 = rimDir;
    let _e2937 = params.slot[23];
    let _e2940 = fresnel;
    let _e2941 = front;
    let _e2946 = params.slot[29];
    let _e2953 = params.slot[23];
    let _e2959 = lit;
    glass = (_e2929 + ((_e2930 * (((_e2931 * _e2932) * _e2937.x) + (((_e2940 * _e2941) * _e2946.x) * step(0.001f, _e2953.x)))) * _e2959));
    let _e2962 = seen;
    let _e2963 = under;
    let _e2968 = params.slot[74];
    differs = ((_e2962 - _e2963) * _e2968.w);
    let _e2972 = differs;
    let _e2975 = differs;
    let _e2979 = differs;
    much = max(max(abs(_e2972.x), abs(_e2975.y)), abs(_e2979.z));
    let _e2984 = differs;
    let _e2985 = much;
    hue = (_e2984 / vec3(max(_e2985, 0.0001f)));
    let _e2991 = much;
    much = min(_e2991, 1f);
    let _e2995 = into;
    let _e3000 = params.slot[76];
    let _e3006 = params.slot[73];
    let _e3010 = rimW;
    let _e3013 = dist;
    band_1 = ((pow((1f - _e2995), _e3000.x) * _e3006.y) * smoothstep(0f, (_e3010 * 1.8f), -(_e3013)));
    let _e3018 = lit;
    let _e3019 = rimLine;
    let _e3023 = params.slot[73];
    let _e3026 = band_1;
    let _e3031 = much;
    let _e3033 = mirrorShare;
    mirror = ((min((_e3018 * max((_e3019 * _e3023.x), _e3026)), 1f) * _e3031) * _e3033);
    let _e3036 = glass;
    let _e3038 = hue;
    let _e3043 = mirror;
    let _e3048 = params.slot[73];
    glass = (_e3036 * (vec3(1f) - ((max(-(_e3038), vec3(0f)) * _e3043) * _e3048.w)));
    let _e3054 = glass;
    let _e3055 = under;
    let _e3056 = hue;
    let _e3063 = glass;
    let _e3068 = mirror;
    glass = (_e3054 + (max((clamp((_e3055 + _e3056), vec3(0f), vec3(1f)) - _e3063), vec3(0f)) * _e3068));
    let _e3071 = glass;
    glassL = max(dot(_e3071, vec3<f32>(0.2126f, 0.7152f, 0.0722f)), 0.0001f);
    let _e3080 = glowAt;
    let _e3084 = params.slot[62];
    let _e3087 = lit;
    glowHere = (_e3080 * mix(_e3084.x, 1f, _e3087));
    let _e3094 = params.slot[79];
    if (_e3094.x > 0f) {
        let _e3098 = glowHere;
        let _e3099 = ownLight;
        let _e3101 = glowNear;
        glowHere = ((_e3098 * _e3099) + _e3101);
    }
    let _e3103 = glass;
    let _e3104 = glassL;
    let _e3107 = glowHere;
    let _e3111 = glassL;
    glass = (_e3103 * (pow(_e3104, (1f / (1f + _e3107))) / _e3111));
    let _e3117 = params.slot[63];
    if (_e3117.w > 0f) {
        let _e3124 = params.slot[63];
        let _e3127 = local_10;
        let _e3131 = params.slot[63];
        let _e3138 = params.slot[63];
        local_22 = (_e3124.w * max((1f - (length((_e3127 - _e3131.xy)) / max(_e3138.z, 0.001f))), 0f));
    } else {
        local_22 = 0f;
    }
    let _e3149 = local_22;
    white = _e3149;
    let _e3154 = params.slot[79];
    if (_e3154.x > 0f) {
        let _e3158 = white;
        let _e3159 = ownLight;
        let _e3161 = lightNear;
        white = ((_e3158 * _e3159) + _e3161);
    }
    let _e3163 = white;
    if (_e3163 > 0f) {
        let _e3166 = glass;
        let _e3169 = white;
        glass = mix(_e3166, vec3(1f), vec3(min(_e3169, 1f)));
    }
    let _e3174 = glass;
    let _e3181 = depth;
    let _e3184 = down;
    let _e3189 = params.slot[24];
    let _e3192 = lit;
    glass = (_e3174 + ((((vec3<f32>(1f, 0.92f, 0.86f) * smoothstep(0.72f, 0.98f, _e3181)) * _e3184) * _e3189.x) * _e3192));
    let _e3195 = glass;
    let _e3196 = lineColor;
    let _e3197 = lineWidth;
    let _e3199 = aa;
    let _e3201 = lineWidth;
    let _e3203 = aa;
    let _e3205 = dist;
    let _e3207 = lineAlpha;
    glass = mix(_e3195, _e3196, vec3((smoothstep((-(_e3197) - _e3199), (-(_e3201) + _e3203), _e3205) * _e3207)));
    let _e3214 = params.slot[42];
    if (_e3214.x > 0f) {
        let _e3218 = glass;
        let _e3222 = params.slot[41];
        let _e3227 = params.slot[42];
        let _e3230 = aa;
        let _e3235 = params.slot[42];
        let _e3238 = aa;
        let _e3240 = dist;
        let _e3245 = params.slot[41];
        glass = mix(_e3218, _e3222.xyz, vec3((smoothstep((-(_e3227.x) - _e3230), (-(_e3235.x) + _e3238), _e3240) * _e3245.w)));
    }
    let _e3253 = params.slot[59];
    if (_e3253.x > 0f) {
        {
            let _e3257 = dir;
            let _e3259 = dir;
            toLight = abs((_e3257.x + _e3259.y));
            let _e3264 = dist;
            let _e3272 = params.slot[69];
            let _e3276 = toLight;
            along = (max(-(_e3264), 0f) / ((1.22f * _e3272.x) * sqrt(max(1f, _e3276))));
            let _e3282 = along;
            if (_e3282 < 1f) {
                let _e3285 = glass;
                let _e3291 = params.slot[59];
                let _e3294 = toLight;
                let _e3300 = along;
                glass = mix(_e3285, vec3(1f), vec3(((_e3291.x * pow(min(1f, _e3294), 1.5f)) * (1f - pow(_e3300, 1.5f)))));
            }
        }
    }
    let _e3307 = glass;
    let _e3311 = params.slot[65];
    let _e3317 = params.slot[65];
    let _e3320 = aa;
    let _e3325 = params.slot[65];
    let _e3328 = aa;
    let _e3330 = dist;
    let _e3335 = params.slot[65];
    let _e3338 = own;
    glass = mix(_e3307, vec3(_e3311.w), vec3(((smoothstep((-(_e3317.x) - _e3320), (-(_e3325.x) + _e3328), _e3330) * _e3335.y) * _e3338)));
    let _e3342 = outsideCol;
    let _e3343 = glass;
    let _e3348 = clamp(_e3343, vec3(0f), vec3(1f));
    let _e3354 = mask;
    let _e3355 = cover_1;
    col = mix(_e3342, vec4<f32>(_e3348.x, _e3348.y, _e3348.z, 1f), vec4((_e3354 * _e3355)));
    let _e3360 = gl_FragCoord_1;
    let _e3365 = params.slot[67];
    if (_e3365.x == 1f) {
        let _e3369 = gl_FragCoord_1;
        local_23 = _e3369.y;
    } else {
        let _e3374 = params.slot[0];
        let _e3377 = gl_FragCoord_1;
        local_23 = (_e3374.y - _e3377.y);
    }
    let _e3381 = local_23;
    let _e3386 = params.slot[0];
    let _e3389 = textureSample(texuFront, glassSampler, (vec2<f32>(_e3360.x, _e3381) / _e3386.xy));
    let _e3390 = mask;
    let _e3392 = cover_1;
    let _e3397 = params.slot[50];
    let _e3404 = params.slot[43];
    fg = ((((_e3389 * _e3390) * _e3392) * _e3397.x) * step(0.5f, _e3404.x));
    let _e3409 = fg;
    let _e3410 = col;
    let _e3412 = fg;
    outColor = (_e3409 + (_e3410 * (1f - _e3412.w)));
    return;
}

@fragment 
fn main(@builtin(position) gl_FragCoord: vec4<f32>) -> FragmentOutput {
    gl_FragCoord_1 = gl_FragCoord;
    main_1();
    let _e18 = outColor;
    return FragmentOutput(_e18);
}
