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
    let _e900 = params.slot[79];
    if (_e900.x > 0f) {
        {
            loop {
                let _e906 = i_8;
                if !((_e906 < 4i)) {
                    break;
                }
                {
                    let _e913 = i_8;
                    let _e918 = params.slot[79];
                    if (f32(_e913) >= _e918.x) {
                        break;
                    }
                    let _e922 = i_8;
                    let _e926 = params.slot[(80i + _e922)];
                    n_2 = _e926;
                    let _e928 = n_2;
                    let _e933 = params.slot[8];
                    let _e940 = params.slot[2];
                    let _e944 = n_2;
                    gapX = ((abs((_e928.x - _e933.x)) - _e940.x) - _e944.z);
                    let _e948 = n_2;
                    let _e954 = params.slot[2];
                    let _e958 = n_2;
                    gapY = ((abs(_e948.y) - _e954.y) - _e958.w);
                    let _e962 = stacked;
                    let _e965 = gapY;
                    let _e966 = gapX;
                    let _e971 = params.slot[2];
                    let _e974 = n_2;
                    stacked = max(_e962, smoothstep(0f, 1f, ((_e965 - _e966) / max(min(_e971.y, _e974.w), 0.001f))));
                }
                continuing {
                    let _e910 = i_8;
                    i_8 = (_e910 + 1i);
                }
            }
            let _e982 = stacked;
            if (_e982 > 0f) {
                {
                    let _e988 = params.slot[20];
                    let _e996 = params.slot[65];
                    alone = ((_e988.y > 0f) && (_e996.z > 0.5f));
                    let _e1002 = local_10;
                    let _e1007 = params.slot[32];
                    nearAt = (_e1002 - vec2<f32>(0f, _e1007.x));
                    let _e1012 = local_10;
                    let _e1017 = params.slot[32];
                    farAt = (_e1012 - vec2<f32>(0f, (_e1017.x * 1.6f)));
                    let _e1030 = params.slot[31];
                    let _e1032 = alone;
                    if _e1032 {
                        let _e1033 = nearAt;
                        let _e1034 = bodyShape(_e1033);
                        local_11 = _e1034;
                    } else {
                        let _e1035 = nearAt;
                        let _e1036 = selfShape(_e1035);
                        local_11 = _e1036;
                    }
                    let _e1038 = local_11;
                    ownNear = (1f - smoothstep(-6f, _e1030.x, _e1038));
                    let _e1048 = params.slot[31];
                    let _e1052 = alone;
                    if _e1052 {
                        let _e1053 = farAt;
                        let _e1054 = bodyShape(_e1053);
                        local_12 = _e1054;
                    } else {
                        let _e1055 = farAt;
                        let _e1056 = selfShape(_e1055);
                        local_12 = _e1056;
                    }
                    let _e1058 = local_12;
                    ownFar = (1f - smoothstep(-10f, (_e1048.x * 1.5f), _e1058));
                    let _e1065 = local_10;
                    let _e1070 = params.slot[2];
                    ownFade = ((smoothstep(-0.1f, 0.9f, (_e1065.y / _e1070.y)) * 0.92f) + 0.08f);
                    let _e1083 = mine;
                    let _e1089 = params.slot[33];
                    ownOutside = mix(smoothstep(-4f, 14f, _e1083), 1f, _e1089.x);
                    let _e1093 = ownNear;
                    let _e1094 = ownFar;
                    let _e1099 = params.slot[30];
                    let _e1102 = ownFade;
                    let _e1104 = ownOutside;
                    let _e1111 = border;
                    own = (clamp(((((_e1093 + _e1094) * _e1099.x) * _e1102) * _e1104), 0f, 0.85f) * smoothstep(0f, 14f, _e1111));
                    let _e1115 = sh;
                    let _e1116 = own;
                    let _e1117 = stacked;
                    sh = mix(_e1115, _e1116, _e1117);
                }
            }
        }
    }
    let _e1124 = sh;
    let _e1126 = dim((1f - _e1124));
    outsideCol = vec4<f32>(0f, 0f, 0f, (1f - _e1126));
    let _e1135 = params.slot[60];
    if (_e1135.w > 0f) {
        {
            let _e1139 = local_10;
            let _e1143 = params.slot[60];
            let _e1149 = params.slot[60];
            gd_1 = ((_e1139 - _e1143.xy) / vec2(max(_e1149.z, 1f)));
            let _e1159 = params.slot[60];
            let _e1161 = gd_1;
            let _e1162 = gd_1;
            glowAt = (_e1159.w * exp(-(dot(_e1161, _e1162))));
            let _e1170 = params.slot[61];
            if (_e1170.x > 0.5f) {
                {
                    let _e1178 = params.slot[61];
                    if (_e1178.x > 1.5f) {
                        let _e1183 = local_10;
                        let _e1187 = params.slot[19];
                        let _e1193 = params.slot[19];
                        let _e1198 = params.slot[20];
                        let _e1201 = roundRect((_e1183 - _e1187.xy), _e1193.zw, _e1198.x);
                        local_13 = _e1201;
                    } else {
                        let _e1202 = local_10;
                        let _e1206 = params.slot[8];
                        let _e1214 = params.slot[11];
                        let _e1215 = bodyRect((_e1202 - vec2<f32>(_e1206.x, 0f)), _e1214);
                        local_13 = _e1215;
                    }
                    let _e1217 = local_13;
                    edgeDist = _e1217;
                    let _e1219 = glowAt;
                    let _e1223 = params.slot[61];
                    let _e1227 = edgeDist;
                    let _e1237 = border;
                    halo = (((_e1219 * _e1223.y) * exp((-(max(_e1227, 0f)) / 28f))) * smoothstep(0f, 14f, _e1237));
                    let _e1244 = params.slot[36];
                    pageL = max(dot(_e1244.xyz, vec3<f32>(0.2126f, 0.7152f, 0.0722f)), 0.0001f);
                    let _e1257 = params.slot[36];
                    let _e1263 = params.slot[36];
                    let _e1270 = params.slot[36];
                    pageMax = max(max(_e1257.x, _e1263.y), _e1270.z);
                    let _e1275 = pageL;
                    let _e1278 = halo;
                    let _e1282 = pageL;
                    let _e1286 = pageMax;
                    let _e1289 = pageMax;
                    cover = clamp(((((pow(_e1275, (1f / (1f + _e1278))) / _e1282) - 1f) * _e1286) / max((1f - _e1289), 0.001f)), 0f, 1f);
                    let _e1301 = params.slot[36];
                    let _e1303 = pageMax;
                    let _e1308 = cover;
                    let _e1309 = ((_e1301.xyz / vec3(max(_e1303, 0.001f))) * _e1308);
                    let _e1310 = cover;
                    let _e1311 = outsideCol;
                    let _e1314 = cover;
                    outsideCol = vec4<f32>(_e1309.x, _e1309.y, _e1309.z, (_e1310 + (_e1311.w * (1f - _e1314))));
                }
            }
        }
    }
    let _e1322 = dist;
    let _e1323 = fwidth(_e1322);
    aa = max(_e1323, 0.0001f);
    let _e1328 = aa;
    let _e1330 = aa;
    let _e1331 = dist;
    mask = (1f - smoothstep(-(_e1328), _e1330, _e1331));
    let _e1340 = params.slot[79];
    if (_e1340.x > 0f) {
        {
            let _e1344 = outsideCol;
            let _e1345 = stacked;
            if (_e1345 > 0f) {
                let _e1348 = share;
                let _e1350 = stacked;
                local_14 = mix(_e1348, 1f, _e1350);
            } else {
                let _e1352 = share;
                local_14 = _e1352;
            }
            let _e1354 = local_14;
            outsideCol = (_e1344 * _e1354);
            let _e1360 = params.slot[69];
            fade = (4f * _e1360.x);
            loop {
                let _e1366 = i_9;
                if !((_e1366 < 4i)) {
                    break;
                }
                {
                    let _e1373 = i_9;
                    let _e1378 = params.slot[79];
                    if (f32(_e1373) >= _e1378.x) {
                        break;
                    }
                    let _e1381 = mine;
                    let _e1382 = i_9;
                    let _e1384 = nearD[_e1382];
                    s_2 = (_e1381 - _e1384);
                    let _e1388 = i_9;
                    let _e1392 = params.slot[(116i + _e1388)];
                    if (_e1392.x > 0.5f) {
                        let _e1396 = cover_1;
                        let _e1397 = s_2;
                        let _e1398 = fade;
                        let _e1403 = params.slot[5];
                        cover_1 = (_e1396 * step(_e1397, (_e1398 + (2f * _e1403.x))));
                    } else {
                        let _e1409 = cover_1;
                        let _e1410 = fade;
                        let _e1411 = fade;
                        let _e1413 = s_2;
                        cover_1 = (_e1409 * smoothstep(_e1410, -(_e1411), _e1413));
                    }
                }
                continuing {
                    let _e1370 = i_9;
                    i_9 = (_e1370 + 1i);
                }
            }
            let _e1416 = cover_1;
            let _e1419 = pre;
            if ((_e1416 <= 0f) && !(_e1419)) {
                {
                    let _e1422 = outsideCol;
                    let _e1424 = mask;
                    outColor = (_e1422 * (1f - _e1424));
                    return;
                }
            }
        }
    }
    let _e1427 = mask;
    let _e1430 = pre;
    if ((_e1427 <= 0f) && !(_e1430)) {
        {
            let _e1433 = outsideCol;
            outColor = _e1433;
            return;
        }
    }
    let _e1439 = params.slot[20];
    if (_e1439.y > 0f) {
        let _e1448 = local_10;
        let _e1452 = params.slot[8];
        let _e1460 = params.slot[11];
        let _e1461 = bodyRect((_e1448 - vec2<f32>(_e1452.x, 0f)), _e1460);
        lit = (1f - smoothstep(-2f, 8f, _e1461));
    }
    let _e1465 = lit;
    let _e1470 = params.slot[65];
    own_1 = ((1f - _e1465) * _e1470.z);
    let _e1477 = params.slot[50];
    let _e1482 = params.slot[64];
    let _e1484 = own_1;
    frostCover = mix(_e1477.x, _e1482.x, _e1484);
    let _e1490 = params.slot[51];
    let _e1495 = params.slot[64];
    let _e1497 = own_1;
    frostBlur = mix(_e1490.x, _e1495.y, _e1497);
    let _e1503 = params.slot[55];
    let _e1508 = params.slot[64];
    let _e1510 = own_1;
    bendCurve = mix(_e1503.x, _e1508.z, _e1510);
    let _e1516 = params.slot[56];
    let _e1521 = params.slot[64];
    let _e1523 = own_1;
    edgeBand = mix(_e1516.x, _e1521.w, _e1523);
    let _e1527 = scale;
    e = (1.25f * _e1527);
    let _e1530 = local_10;
    let _e1531 = bevel_2;
    let _e1532 = height(_e1530, _e1531);
    h_2 = _e1532;
    let _e1534 = local_10;
    let _e1535 = e;
    let _e1539 = bevel_2;
    let _e1540 = height((_e1534 + vec2<f32>(_e1535, 0f)), _e1539);
    let _e1541 = h_2;
    let _e1543 = local_10;
    let _e1545 = e;
    let _e1548 = bevel_2;
    let _e1549 = height((_e1543 + vec2<f32>(0f, _e1545)), _e1548);
    let _e1550 = h_2;
    let _e1553 = e;
    grad = (vec2<f32>((_e1540 - _e1541), (_e1549 - _e1550)) / vec2(_e1553));
    let _e1557 = grad;
    let _e1561 = scale;
    let _e1562 = ((-(_e1557) * 42f) * _e1561);
    normal = normalize(vec3<f32>(_e1562.x, _e1562.y, 1f));
    let _e1570 = h_2;
    depth = clamp((1f - _e1570), 0f, 1f);
    let _e1578 = bevel_2;
    let _e1579 = edgeBand;
    let _e1581 = dist;
    edge = (1f - smoothstep(0f, (_e1578 * _e1579), -(_e1581)));
    let _e1586 = local_10;
    let _e1587 = e;
    let _e1591 = shape((_e1586 + vec2<f32>(_e1587, 0f)));
    let _e1592 = dist;
    let _e1594 = local_10;
    let _e1596 = e;
    let _e1599 = shape((_e1594 + vec2<f32>(0f, _e1596)));
    let _e1600 = dist;
    dir = normalize((vec2<f32>((_e1591 - _e1592), (_e1599 - _e1600)) + vec2(0.000001f)));
    let _e1612 = params.slot[43];
    let _e1619 = params.slot[58];
    if ((_e1612.x > 0.5f) && (_e1619.x > 0f)) {
        {
            let _e1624 = local_10;
            let _e1625 = field(_e1624);
            fd = _e1625;
            let _e1627 = local_10;
            let _e1628 = e;
            let _e1632 = field((_e1627 + vec2<f32>(_e1628, 0f)));
            let _e1633 = fd;
            let _e1635 = local_10;
            let _e1637 = e;
            let _e1640 = field((_e1635 + vec2<f32>(0f, _e1637)));
            let _e1641 = fd;
            way = normalize((vec2<f32>((_e1632 - _e1633), (_e1640 - _e1641)) + vec2(0.000001f)));
            let _e1649 = dist;
            let _e1654 = params.slot[58];
            x = clamp((-(_e1649) / _e1654.x), 0f, 1f);
            let _e1664 = params.slot[58];
            let _e1668 = x;
            let _e1670 = x;
            pull = (_e1664.y * (1f - sqrt(((2f - _e1668) * _e1670))));
            let _e1679 = params.slot[1];
            let _e1684 = params.slot[8];
            middle = (_e1679.xy + vec2<f32>(_e1684.x, 0f));
            let _e1690 = middle;
            let _e1691 = local_10;
            let _e1695 = params.slot[8];
            let _e1703 = params.slot[58];
            let _e1708 = way;
            let _e1709 = pull;
            base = ((_e1690 + ((_e1691 - vec2<f32>(_e1695.x, 0f)) / vec2(_e1703.z))) - (_e1708 * _e1709));
            let _e1713 = way;
            let _e1714 = pull;
            let _e1719 = params.slot[58];
            spread_2 = ((_e1713 * _e1714) * _e1719.w);
            let _e1723 = spread_2;
            let _e1724 = spread_2;
            let _e1729 = params.slot[4];
            let _e1735 = params.slot[4];
            split_2 = (((dot(_e1723, _e1724) * _e1729.x) * _e1735.x) >= 0.04f);
            let _e1741 = frostBlur;
            let _e1744 = dist;
            let _e1745 = frostReach;
            if ((_e1741 > 0f) && (_e1744 < _e1745)) {
                {
                    let _e1748 = dist;
                    let _e1749 = frostDeep(_e1748);
                    deep = _e1749;
                    let _e1751 = deep;
                    if (_e1751 > 0f) {
                        let _e1754 = frostPicture();
                        local_15 = _e1754;
                    } else {
                        local_15 = vec3(0f);
                    }
                    let _e1758 = local_15;
                    frost = _e1758;
                    let _e1760 = deep;
                    if (_e1760 < 1f) {
                        {
                            let _e1763 = split_2;
                            if _e1763 {
                                let _e1764 = base;
                                let _e1765 = spread_2;
                                let _e1769 = frostBlur;
                                let _e1770 = frosted((_e1764 + (_e1765 * 0.7778f)), _e1769);
                                let _e1772 = base;
                                let _e1773 = frostBlur;
                                let _e1774 = frosted(_e1772, _e1773);
                                let _e1776 = base;
                                let _e1777 = spread_2;
                                let _e1781 = frostBlur;
                                let _e1782 = frosted((_e1776 - (_e1777 * 0.7778f)), _e1781);
                                local_16 = vec3<f32>(_e1770.x, _e1774.y, _e1782.z);
                            } else {
                                let _e1785 = base;
                                let _e1786 = frostBlur;
                                let _e1787 = frosted(_e1785, _e1786);
                                local_16 = _e1787;
                            }
                            let _e1789 = local_16;
                            here = _e1789;
                            let _e1791 = here;
                            let _e1792 = frost;
                            let _e1793 = deep;
                            frost = mix(_e1791, _e1792, vec3(_e1793));
                        }
                    }
                    let _e1796 = pre;
                    if _e1796 {
                        {
                            let _e1797 = frost;
                            outColor = vec4<f32>(_e1797.x, _e1797.y, _e1797.z, 1f);
                            return;
                        }
                    }
                    let _e1803 = frost;
                    glass = _e1803;
                }
            } else {
                let _e1804 = split_2;
                if _e1804 {
                    {
                        let _e1805 = spread_2;
                        let _e1810 = params.slot[4];
                        wide = max(log2(max(((length(_e1805) * _e1810.x) / 3f), 1f)), 0f);
                        let _e1821 = base;
                        let _e1822 = spread_2;
                        let _e1824 = toUv((_e1821 + _e1822));
                        let _e1825 = wide;
                        let _e1826 = backdrop(_e1824, _e1825);
                        a_5 = _e1826;
                        let _e1828 = base;
                        let _e1829 = spread_2;
                        let _e1833 = toUv((_e1828 + (_e1829 * 0.6667f)));
                        let _e1834 = wide;
                        let _e1835 = backdrop(_e1833, _e1834);
                        b_4 = _e1835;
                        let _e1837 = base;
                        let _e1838 = spread_2;
                        let _e1842 = toUv((_e1837 + (_e1838 * 0.3333f)));
                        let _e1843 = wide;
                        let _e1844 = backdrop(_e1842, _e1843);
                        c_3 = _e1844;
                        let _e1846 = base;
                        let _e1847 = toUv(_e1846);
                        let _e1848 = wide;
                        let _e1849 = backdrop(_e1847, _e1848);
                        d_12 = _e1849;
                        let _e1851 = base;
                        let _e1852 = spread_2;
                        let _e1856 = toUv((_e1851 - (_e1852 * 0.3333f)));
                        let _e1857 = wide;
                        let _e1858 = backdrop(_e1856, _e1857);
                        f_3 = _e1858;
                        let _e1860 = base;
                        let _e1861 = spread_2;
                        let _e1865 = toUv((_e1860 - (_e1861 * 0.6667f)));
                        let _e1866 = wide;
                        let _e1867 = backdrop(_e1865, _e1866);
                        g = _e1867;
                        let _e1869 = base;
                        let _e1870 = spread_2;
                        let _e1872 = toUv((_e1869 - _e1870));
                        let _e1873 = wide;
                        let _e1874 = backdrop(_e1872, _e1873);
                        k_9 = _e1874;
                        let _e1876 = a_5;
                        let _e1878 = b_4;
                        let _e1883 = c_3;
                        let _e1890 = b_4;
                        let _e1894 = c_3;
                        let _e1899 = d_12;
                        let _e1902 = f_3;
                        let _e1907 = g;
                        let _e1914 = f_3;
                        let _e1918 = g;
                        let _e1923 = k_9;
                        glass = vec3<f32>((((_e1876.x + (_e1878.x * 0.6667f)) + (_e1883.x * 0.3333f)) * 0.5f), ((((((_e1890.y * 0.3333f) + (_e1894.y * 0.6667f)) + _e1899.y) + (_e1902.y * 0.6667f)) + (_e1907.y * 0.3333f)) / 3f), ((((_e1914.z * 0.3333f) + (_e1918.z * 0.6667f)) + _e1923.z) * 0.5f));
                    }
                } else {
                    {
                        let _e1929 = base;
                        let _e1930 = toUv(_e1929);
                        let _e1932 = backdrop(_e1930, 0f);
                        glass = _e1932;
                    }
                }
            }
            let _e1936 = params.slot[54];
            if (_e1936.x != 1f) {
                let _e1940 = glass;
                let _e1947 = glass;
                let _e1951 = params.slot[54];
                glass = max(mix(vec3(dot(_e1940, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e1947, vec3(_e1951.x)), vec3(0f));
            }
        }
    } else {
        let _e1961 = params.slot[43];
        let _e1968 = params.slot[57];
        let _e1976 = params.slot[57];
        if ((_e1961.x > 0.5f) && ((_e1968.x > 0f) || (_e1976.y > 0f))) {
            {
                let _e1983 = dist;
                let _e1984 = radialRatio(_e1983);
                ratio = _e1984;
                let _e1989 = params.slot[49];
                sharpLod = max(_e1989.x, 0f);
                let _e1997 = params.slot[51];
                let _e2001 = dist;
                let _e2002 = frostReach;
                if ((_e1997.x > 0f) && (_e2001 < _e2002)) {
                    {
                        let _e2005 = dist;
                        let _e2006 = frostDeep(_e2005);
                        deep_1 = _e2006;
                        let _e2008 = deep_1;
                        if (_e2008 > 0f) {
                            let _e2011 = frostPicture();
                            local_17 = _e2011;
                        } else {
                            local_17 = vec3(0f);
                        }
                        let _e2015 = local_17;
                        frost_1 = _e2015;
                        let _e2017 = deep_1;
                        if (_e2017 < 1f) {
                            let _e2020 = local_10;
                            let _e2021 = dist;
                            let _e2025 = params.slot[51];
                            let _e2031 = params.slot[53];
                            let _e2033 = ratio;
                            let _e2038 = frostedRadial(_e2020, _e2021, (_e2025.x * mix(1f, _e2031.x, pow(_e2033, 1.3f))));
                            let _e2039 = frost_1;
                            let _e2040 = deep_1;
                            frost_1 = mix(_e2038, _e2039, vec3(_e2040));
                        }
                        let _e2043 = pre;
                        if _e2043 {
                            {
                                let _e2044 = frost_1;
                                outColor = vec4<f32>(_e2044.x, _e2044.y, _e2044.z, 1f);
                                return;
                            }
                        }
                        let _e2053 = params.slot[52];
                        if (_e2053.x < 1f) {
                            let _e2060 = params.slot[1];
                            let _e2062 = local_10;
                            let _e2064 = local_10;
                            let _e2065 = dist;
                            let _e2066 = radialBend(_e2064, _e2065);
                            let _e2070 = params.slot[46];
                            let _e2074 = sharpLod;
                            let _e2075 = bent((_e2060.xy + _e2062), _e2066, (_e2070.x * 0.35f), _e2074);
                            let _e2076 = frost_1;
                            let _e2080 = params.slot[52];
                            local_18 = mix(_e2075, _e2076, vec3(_e2080.x));
                        } else {
                            let _e2084 = frost_1;
                            local_18 = _e2084;
                        }
                        let _e2086 = local_18;
                        glass = _e2086;
                    }
                } else {
                    {
                        let _e2090 = params.slot[1];
                        let _e2092 = local_10;
                        let _e2094 = local_10;
                        let _e2095 = dist;
                        let _e2096 = radialBend(_e2094, _e2095);
                        let _e2100 = params.slot[46];
                        let _e2104 = sharpLod;
                        let _e2105 = bent((_e2090.xy + _e2092), _e2096, (_e2100.x * 0.35f), _e2104);
                        glass = _e2105;
                    }
                }
                let _e2109 = params.slot[54];
                if (_e2109.x != 1f) {
                    let _e2113 = glass;
                    let _e2120 = glass;
                    let _e2124 = params.slot[54];
                    glass = max(mix(vec3(dot(_e2113, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e2120, vec3(_e2124.x)), vec3(0f));
                }
            }
        } else {
            let _e2134 = params.slot[43];
            if (_e2134.x > 0.5f) {
                {
                    let _e2138 = edge;
                    bendEdge = _e2138;
                    let _e2140 = dir;
                    bendDir = _e2140;
                    let _e2145 = params.slot[9];
                    if (_e2145.x > 0f) {
                        {
                            let _e2149 = local_10;
                            let _e2150 = field(_e2149);
                            fd_1 = _e2150;
                            let _e2152 = local_10;
                            let _e2153 = e;
                            let _e2157 = field((_e2152 + vec2<f32>(_e2153, 0f)));
                            let _e2158 = fd_1;
                            let _e2160 = local_10;
                            let _e2162 = e;
                            let _e2165 = field((_e2160 + vec2<f32>(0f, _e2162)));
                            let _e2166 = fd_1;
                            bendDir = normalize((vec2<f32>((_e2157 - _e2158), (_e2165 - _e2166)) + vec2(0.000001f)));
                            let _e2178 = params.slot[9];
                            let _e2180 = fd_1;
                            bendEdge = (1f - smoothstep(0f, _e2178.x, -(_e2180)));
                        }
                    }
                    let _e2184 = local_10;
                    let _e2188 = params.slot[45];
                    let _e2190 = h_2;
                    magnified = (_e2184 / vec2(((_e2188.x * _e2190) + 1f)));
                    let _e2197 = bendDir;
                    let _e2199 = refract;
                    let _e2201 = bendEdge;
                    let _e2202 = bendCurve;
                    bend_2 = ((-(_e2197) * _e2199) * pow(_e2201, _e2202));
                    let _e2209 = params.slot[46];
                    let _e2214 = own_1;
                    split_3 = ((_e2209.x * 0.35f) * (1f - _e2214));
                    let _e2221 = params.slot[47];
                    let _e2226 = params.slot[48];
                    let _e2228 = bendEdge;
                    let _e2232 = blurShift;
                    lod_6 = max((mix(_e2221.x, _e2226.x, pow(_e2228, 1.3f)) + _e2232), 0f);
                    let _e2240 = params.slot[1];
                    let _e2242 = magnified;
                    at = (_e2240.xy + _e2242);
                    let _e2245 = frostBlur;
                    let _e2248 = dist;
                    let _e2249 = frostReach;
                    if ((_e2245 > 0f) && (_e2248 < _e2249)) {
                        {
                            let _e2252 = dist;
                            let _e2253 = frostDeep(_e2252);
                            deep_2 = _e2253;
                            let _e2255 = deep_2;
                            if (_e2255 > 0f) {
                                let _e2258 = frostPicture();
                                local_19 = _e2258;
                            } else {
                                local_19 = vec3(0f);
                            }
                            let _e2262 = local_19;
                            frost_2 = _e2262;
                            let _e2264 = deep_2;
                            if (_e2264 < 1f) {
                                let _e2267 = at;
                                let _e2268 = bend_2;
                                let _e2270 = frostBlur;
                                let _e2275 = params.slot[53];
                                let _e2277 = bendEdge;
                                let _e2282 = frosted((_e2267 + _e2268), (_e2270 * mix(1f, _e2275.x, pow(_e2277, 1.3f))));
                                let _e2283 = frost_2;
                                let _e2284 = deep_2;
                                frost_2 = mix(_e2282, _e2283, vec3(_e2284));
                            }
                            let _e2287 = pre;
                            if _e2287 {
                                {
                                    let _e2288 = frost_2;
                                    outColor = vec4<f32>(_e2288.x, _e2288.y, _e2288.z, 1f);
                                    return;
                                }
                            }
                            let _e2297 = params.slot[52];
                            if (_e2297.x < 1f) {
                                let _e2301 = at;
                                let _e2302 = bend_2;
                                let _e2303 = split_3;
                                let _e2304 = lod_6;
                                let _e2305 = bent(_e2301, _e2302, _e2303, _e2304);
                                let _e2306 = frost_2;
                                let _e2310 = params.slot[52];
                                local_20 = mix(_e2305, _e2306, vec3(_e2310.x));
                            } else {
                                let _e2314 = frost_2;
                                local_20 = _e2314;
                            }
                            let _e2316 = local_20;
                            glass = _e2316;
                        }
                    } else {
                        {
                            let _e2317 = at;
                            let _e2318 = bend_2;
                            let _e2319 = split_3;
                            let _e2320 = lod_6;
                            let _e2321 = bent(_e2317, _e2318, _e2319, _e2320);
                            glass = _e2321;
                        }
                    }
                    let _e2325 = params.slot[54];
                    let _e2330 = params.slot[66];
                    let _e2332 = own_1;
                    vivid = mix(_e2325.x, _e2330.w, _e2332);
                    let _e2335 = vivid;
                    if (_e2335 != 1f) {
                        let _e2338 = glass;
                        let _e2345 = glass;
                        let _e2346 = vivid;
                        glass = max(mix(vec3(dot(_e2338, vec3<f32>(0.2126f, 0.7152f, 0.0722f))), _e2345, vec3(_e2346)), vec3(0f));
                    }
                }
            } else {
                {
                    let _e2355 = params.slot[36];
                    let _e2360 = params.slot[37];
                    let _e2363 = edge;
                    let _e2367 = params.slot[35];
                    glass = mix(_e2355.xyz, _e2360.xyz, vec3((1f - (_e2363 * _e2367.x))));
                }
            }
        }
    }
    let _e2373 = pre;
    if _e2373 {
        {
            outColor = vec4(0f);
            return;
        }
    }
    let _e2380 = ny;
    let _e2384 = nx;
    let _e2392 = params.slot[26];
    let _e2400 = params.slot[27];
    let _e2403 = lit;
    top = ((((((1f - smoothstep(-0.05f, 0.75f, _e2380)) * (1f - (_e2384 * 0.12f))) * _e2392.x) * 0.6f) + _e2400.x) * _e2403);
    let _e2411 = top;
    let _e2415 = dim_1((vec3(1f) - (vec3<f32>(1f, 1f, 0.72f) * _e2411)));
    topDim = _e2415;
    let _e2417 = glass;
    let _e2418 = topDim;
    glass = (_e2417 * _e2418);
    let _e2420 = glass;
    seenThrough = _e2420;
    let _e2422 = glass;
    let _e2426 = params.slot[37];
    let _e2431 = params.slot[66];
    let _e2433 = own_1;
    let _e2436 = frostCover;
    let _e2441 = params.slot[43];
    glass = mix(_e2422, mix(_e2426.xyz, _e2431.xyz, vec3(_e2433)), vec3((_e2436 * step(0.5f, _e2441.x))));
    let _e2452 = params.slot[79];
    if (_e2452.x > 0f) {
        {
            let _e2456 = glass;
            sumLook = _e2456;
            loop {
                let _e2464 = i_10;
                if !((_e2464 < 4i)) {
                    break;
                }
                {
                    let _e2471 = i_10;
                    let _e2476 = params.slot[79];
                    if (f32(_e2471) >= _e2476.x) {
                        break;
                    }
                    let _e2480 = i_10;
                    let _e2484 = params.slot[(96i + _e2480)];
                    clearNear = (_e2484.y > 0.5f);
                    let _e2489 = clearNear;
                    let _e2493 = params.slot[43];
                    if (_e2489 == (_e2493.x > 0.5f)) {
                        let _e2498 = i_10;
                        let _e2500 = nearT[_e2498];
                        local_22 = _e2500;
                    } else {
                        let _e2501 = clearNear;
                        if _e2501 {
                            local_21 = 0f;
                        } else {
                            let _e2505 = i_10;
                            let _e2507 = nearT[_e2505];
                            local_21 = min(1f, (2f * _e2507));
                        }
                        let _e2511 = local_21;
                        local_22 = _e2511;
                    }
                    let _e2513 = local_22;
                    t_3 = _e2513;
                    let _e2515 = t_3;
                    let _e2517 = t_3;
                    w_2 = (_e2515 / max((1f - _e2517), 0.0001f));
                    let _e2523 = clearNear;
                    if _e2523 {
                        let _e2524 = seenThrough;
                        let _e2526 = i_10;
                        let _e2530 = params.slot[(88i + _e2526)];
                        let _e2533 = i_10;
                        let _e2537 = params.slot[(88i + _e2533)];
                        local_23 = mix(_e2524, _e2530.xyz, vec3(_e2537.w));
                    } else {
                        let _e2544 = params.slot[36];
                        let _e2547 = i_10;
                        let _e2551 = params.slot[(88i + _e2547)];
                        let _e2554 = edge;
                        let _e2558 = params.slot[35];
                        let _e2564 = topDim;
                        local_23 = (mix(_e2544.xyz, _e2551.xyz, vec3((1f - (_e2554 * _e2558.x)))) * _e2564);
                    }
                    let _e2567 = local_23;
                    look = _e2567;
                    let _e2569 = sumLook;
                    let _e2570 = w_2;
                    let _e2571 = look;
                    sumLook = (_e2569 + (_e2570 * _e2571));
                    let _e2574 = sumW;
                    let _e2575 = w_2;
                    sumW = (_e2574 + _e2575);
                    let _e2577 = sumMirrors;
                    let _e2578 = w_2;
                    let _e2580 = i_10;
                    let _e2584 = params.slot[(104i + _e2580)];
                    sumMirrors = (_e2577 + (_e2578 * _e2584.w));
                }
                continuing {
                    let _e2468 = i_10;
                    i_10 = (_e2468 + 1i);
                }
            }
            let _e2588 = sumLook;
            let _e2589 = sumW;
            glass = (_e2588 / vec3(_e2589));
            let _e2592 = sumMirrors;
            let _e2593 = sumW;
            mirrorShare = (_e2592 / _e2593);
            loop {
                let _e2597 = i_11;
                if !((_e2597 < 4i)) {
                    break;
                }
                {
                    let _e2604 = i_11;
                    let _e2609 = params.slot[79];
                    if (f32(_e2604) >= _e2609.x) {
                        break;
                    }
                    let _e2612 = mirrorShare;
                    let _e2615 = i_11;
                    let _e2617 = nearT[_e2615];
                    let _e2620 = i_11;
                    let _e2622 = nearT[_e2620];
                    mirrorShare = (_e2612 * (1f - ((4f * _e2617) * (1f - _e2622))));
                }
                continuing {
                    let _e2601 = i_11;
                    i_11 = (_e2601 + 1i);
                }
            }
        }
    }
    let _e2627 = dir;
    up = clamp(-(_e2627.y), 0f, 1f);
    let _e2634 = dir;
    right = clamp(_e2634.x, 0f, 1f);
    let _e2640 = dir;
    left = clamp(-(_e2640.x), 0f, 1f);
    let _e2647 = dir;
    down = clamp(_e2647.y, 0f, 1f);
    let _e2656 = params.slot[25];
    let _e2658 = lit;
    inner = (_e2656.x * _e2658);
    let _e2661 = bevel_2;
    let _e2665 = bevel_2;
    let _e2669 = dist;
    innerBand = smoothstep((_e2661 * -0.19f), (_e2665 * -0.024f), _e2669);
    let _e2672 = glass;
    let _e2674 = innerBand;
    let _e2675 = up;
    let _e2676 = left;
    let _e2680 = right;
    let _e2684 = down;
    let _e2689 = inner;
    let _e2694 = dim((1f - (((_e2674 * (((_e2675 + (_e2676 * 0.6f)) + (_e2680 * 0.3f)) + (_e2684 * 0.15f))) * _e2689) * 2.2f)));
    glass = (_e2672 * _e2694);
    let _e2696 = bevel_2;
    let _e2700 = bevel_2;
    let _e2704 = dist;
    deepBand = smoothstep((_e2696 * -0.73f), (_e2700 * -0.13f), _e2704);
    let _e2707 = glass;
    let _e2709 = deepBand;
    let _e2710 = left;
    let _e2712 = inner;
    let _e2717 = dim((1f - (((_e2709 * _e2710) * _e2712) * 2f)));
    glass = (_e2707 * _e2717);
    let _e2719 = dist;
    let _e2720 = bevel_2;
    let _e2724 = bevel_2;
    hx = ((_e2719 + (_e2720 * 0.45f)) / (_e2724 * 0.26f));
    let _e2729 = hx;
    let _e2731 = hx;
    ring = exp((-(_e2729) * _e2731));
    let _e2735 = glass;
    let _e2737 = ring;
    let _e2738 = right;
    let _e2741 = up;
    let _e2745 = left;
    let _e2749 = down;
    let _e2754 = inner;
    let _e2759 = dim((1f - (((_e2737 * ((((_e2738 * 0.9f) + (_e2741 * 0.5f)) + (_e2745 * 0.4f)) + (_e2749 * 0.3f))) * _e2754) * 1.5f)));
    glass = (_e2735 * _e2759);
    let _e2762 = normal;
    fresnel = pow(clamp((1f - _e2762.z), 0f, 1f), 6f);
    let _e2774 = params.slot[5];
    let _e2778 = scale;
    let _e2783 = params.slot[28];
    rimW = (max((_e2774.x * 1.1f), _e2778) * _e2783.x);
    let _e2789 = rimW;
    let _e2792 = dist;
    let _e2793 = rimW;
    rimLine = (1f - smoothstep(0f, (_e2789 * 1.6f), abs((_e2792 + (_e2793 * 1.8f)))));
    let _e2801 = ly;
    let _e2803 = scale;
    let _e2807 = ly;
    let _e2809 = scale;
    fall = exp((-((_e2801 / (30f * _e2803))) * (_e2807 / (30f * _e2809))));
    let _e2815 = right;
    let _e2816 = right;
    let _e2818 = fall;
    let _e2822 = down;
    let _e2823 = down;
    let _e2828 = left;
    let _e2829 = left;
    studio = (((((_e2815 * _e2816) * _e2818) * 0.9f) + ((_e2822 * _e2823) * 0.2f)) + ((_e2828 * _e2829) * 0.55f));
    let _e2835 = dir;
    let _e2836 = lightDir;
    lightCos = dot(_e2835, _e2836);
    let _e2839 = lightCos;
    facing = clamp(_e2839, 0f, 1f);
    let _e2844 = lightCos;
    away = clamp(-(_e2844), 0f, 1f);
    let _e2850 = facing;
    let _e2851 = facing;
    let _e2855 = away;
    let _e2856 = away;
    aimed = (((_e2850 * _e2851) * 0.9f) + ((_e2855 * _e2856) * 0.55f));
    let _e2865 = params.slot[34];
    lean = (_e2865.x * 0.4f);
    let _e2870 = studio;
    let _e2871 = aimed;
    let _e2872 = lean;
    rimDir = mix(_e2870, _e2871, _e2872);
    let _e2875 = right;
    let _e2876 = facing;
    let _e2877 = lean;
    front = mix(_e2875, _e2876, _e2877);
    let _e2880 = left;
    let _e2881 = away;
    let _e2882 = lean;
    back_1 = mix(_e2880, _e2881, _e2882);
    let _e2885 = dist;
    let _e2887 = mirrorShape;
    into = clamp((-(_e2885) / _e2887.x), 0f, 1f);
    let _e2894 = mirrorShape;
    let _e2897 = into;
    look_1 = (_e2894.y * (1f - _e2897));
    let _e2904 = params.slot[1];
    let _e2906 = local_10;
    let _e2908 = dir;
    let _e2909 = dist;
    rimAt = ((_e2904.xy + _e2906) - (_e2908 * _e2909));
    let _e2913 = dir;
    let _e2916 = dir;
    let _e2919 = mirrorShape;
    across = ((vec2<f32>(-(_e2913.y), _e2916.x) * _e2919.z) * 0.7f);
    let _e2928 = params.slot[73];
    let _e2933 = params.slot[73];
    let _e2938 = into;
    mirrors = (((_e2928.x + _e2933.y) > 0f) && (_e2938 < 1f));
    let _e2946 = params.slot[2];
    let _e2952 = params.slot[2];
    inside = min(_e2946.x, _e2952.y);
    let _e2960 = mirrors;
    if _e2960 {
        local_24 = vec3(0f);
    } else {
        let _e2966 = params.slot[36];
        local_24 = _e2966.xyz;
    }
    let _e2969 = local_24;
    under = _e2969;
    loop {
        let _e2973 = i_12;
        if !((_e2973 < 3i)) {
            break;
        }
        {
            let _e2980 = look_1;
            let _e2983 = i_12;
            ahead = (_e2980 * (0.4f + (0.3f * f32(_e2983))));
            let _e2989 = rimAt;
            let _e2990 = dir;
            let _e2991 = ahead;
            at_1 = (_e2989 + (_e2990 * _e2991));
            let _e2995 = seen;
            let _e2996 = at_1;
            let _e2997 = mirrorShape;
            let _e2999 = around(_e2996, _e2997.z);
            let _e3002 = at_1;
            let _e3003 = across;
            let _e3005 = mirrorShape;
            let _e3007 = around((_e3002 + _e3003), _e3005.z);
            let _e3011 = at_1;
            let _e3012 = across;
            let _e3014 = mirrorShape;
            let _e3016 = around((_e3011 - _e3012), _e3014.z);
            let _e3020 = i_12;
            let _e3025 = params.slot[74][_e3020];
            seen = (_e2995 + ((((_e2999 * 0.4f) + (_e3007 * 0.3f)) + (_e3016 * 0.3f)) * _e3025));
            let _e3028 = mirrors;
            if _e3028 {
                {
                    let _e3029 = rimAt;
                    let _e3030 = dir;
                    let _e3031 = ahead;
                    let _e3032 = inside;
                    below = (_e3029 - (_e3030 * min(_e3031, _e3032)));
                    let _e3037 = under;
                    let _e3038 = below;
                    let _e3039 = mirrorShape;
                    let _e3041 = around(_e3038, _e3039.z);
                    let _e3044 = below;
                    let _e3045 = across;
                    let _e3047 = mirrorShape;
                    let _e3049 = around((_e3044 + _e3045), _e3047.z);
                    let _e3053 = below;
                    let _e3054 = across;
                    let _e3056 = mirrorShape;
                    let _e3058 = around((_e3053 - _e3054), _e3056.z);
                    let _e3062 = i_12;
                    let _e3067 = params.slot[74][_e3062];
                    under = (_e3037 + ((((_e3041 * 0.4f) + (_e3049 * 0.3f)) + (_e3058 * 0.3f)) * _e3067));
                }
            }
        }
        continuing {
            let _e2977 = i_12;
            i_12 = (_e2977 + 1i);
        }
    }
    let _e3070 = under;
    let _e3074 = params.slot[36];
    lies = abs((_e3070 - _e3074.xyz));
    let _e3082 = params.slot[36];
    let _e3084 = under;
    let _e3088 = params.slot[78];
    let _e3094 = params.slot[78];
    let _e3097 = lies;
    let _e3099 = lies;
    let _e3102 = lies;
    under = mix(_e3082.xyz, _e3084, vec3(smoothstep(_e3088.x, _e3094.y, max(max(_e3097.x, _e3099.y), _e3102.z))));
    let _e3108 = seen;
    let _e3110 = seen;
    let _e3113 = seen;
    seenMax = max(max(_e3108.x, _e3110.y), _e3113.z);
    let _e3119 = seen;
    let _e3120 = seenMax;
    let _e3127 = seenMax;
    let _e3132 = params.slot[75];
    bounce = mix(vec3(1f), (_e3119 / vec3(max(_e3120, 0.001f))), vec3((smoothstep(0.08f, 0.5f, _e3127) * _e3132.y)));
    let _e3141 = bounce;
    let _e3142 = down;
    rimCol = mix(vec3(1f), _e3141, vec3((_e3142 * 0.6f)));
    let _e3148 = rimCol;
    let _e3149 = bounce;
    let _e3153 = params.slot[75];
    let _e3157 = back_1;
    rimCol = mix(_e3148, (_e3149 * _e3153.x), vec3((_e3157 * 0.85f)));
    let _e3162 = glass;
    let _e3163 = rimCol;
    let _e3164 = rimLine;
    let _e3165 = rimDir;
    let _e3170 = params.slot[23];
    let _e3173 = fresnel;
    let _e3174 = front;
    let _e3179 = params.slot[29];
    let _e3186 = params.slot[23];
    let _e3192 = lit;
    glass = (_e3162 + ((_e3163 * (((_e3164 * _e3165) * _e3170.x) + (((_e3173 * _e3174) * _e3179.x) * step(0.001f, _e3186.x)))) * _e3192));
    let _e3195 = seen;
    let _e3196 = under;
    let _e3201 = params.slot[74];
    differs = ((_e3195 - _e3196) * _e3201.w);
    let _e3205 = differs;
    let _e3208 = differs;
    let _e3212 = differs;
    much = max(max(abs(_e3205.x), abs(_e3208.y)), abs(_e3212.z));
    let _e3217 = differs;
    let _e3218 = much;
    hue = (_e3217 / vec3(max(_e3218, 0.0001f)));
    let _e3224 = much;
    much = min(_e3224, 1f);
    let _e3228 = into;
    let _e3233 = params.slot[76];
    let _e3239 = params.slot[73];
    let _e3243 = rimW;
    let _e3246 = dist;
    band_1 = ((pow((1f - _e3228), _e3233.x) * _e3239.y) * smoothstep(0f, (_e3243 * 1.8f), -(_e3246)));
    let _e3251 = lit;
    let _e3252 = rimLine;
    let _e3256 = params.slot[73];
    let _e3259 = band_1;
    let _e3264 = much;
    let _e3266 = mirrorShare;
    mirror = ((min((_e3251 * max((_e3252 * _e3256.x), _e3259)), 1f) * _e3264) * _e3266);
    let _e3269 = glass;
    let _e3271 = hue;
    let _e3276 = mirror;
    let _e3281 = params.slot[73];
    glass = (_e3269 * (vec3(1f) - ((max(-(_e3271), vec3(0f)) * _e3276) * _e3281.w)));
    let _e3287 = glass;
    let _e3288 = under;
    let _e3289 = hue;
    let _e3296 = glass;
    let _e3301 = mirror;
    glass = (_e3287 + (max((clamp((_e3288 + _e3289), vec3(0f), vec3(1f)) - _e3296), vec3(0f)) * _e3301));
    let _e3304 = glass;
    glassL = max(dot(_e3304, vec3<f32>(0.2126f, 0.7152f, 0.0722f)), 0.0001f);
    let _e3313 = glowAt;
    let _e3317 = params.slot[62];
    let _e3320 = lit;
    glowHere = (_e3313 * mix(_e3317.x, 1f, _e3320));
    let _e3327 = params.slot[79];
    if (_e3327.x > 0f) {
        let _e3331 = glowHere;
        let _e3332 = ownLight;
        let _e3334 = glowNear;
        glowHere = ((_e3331 * _e3332) + _e3334);
    }
    let _e3336 = glass;
    let _e3337 = glassL;
    let _e3340 = glowHere;
    let _e3344 = glassL;
    glass = (_e3336 * (pow(_e3337, (1f / (1f + _e3340))) / _e3344));
    let _e3350 = params.slot[63];
    if (_e3350.w > 0f) {
        let _e3357 = params.slot[63];
        let _e3360 = local_10;
        let _e3364 = params.slot[63];
        let _e3371 = params.slot[63];
        local_25 = (_e3357.w * max((1f - (length((_e3360 - _e3364.xy)) / max(_e3371.z, 0.001f))), 0f));
    } else {
        local_25 = 0f;
    }
    let _e3382 = local_25;
    white = _e3382;
    let _e3387 = params.slot[79];
    if (_e3387.x > 0f) {
        let _e3391 = white;
        let _e3392 = ownLight;
        let _e3394 = lightNear;
        white = ((_e3391 * _e3392) + _e3394);
    }
    let _e3396 = white;
    if (_e3396 > 0f) {
        let _e3399 = glass;
        let _e3402 = white;
        glass = mix(_e3399, vec3(1f), vec3(min(_e3402, 1f)));
    }
    let _e3407 = glass;
    let _e3414 = depth;
    let _e3417 = down;
    let _e3422 = params.slot[24];
    let _e3425 = lit;
    glass = (_e3407 + ((((vec3<f32>(1f, 0.92f, 0.86f) * smoothstep(0.72f, 0.98f, _e3414)) * _e3417) * _e3422.x) * _e3425));
    let _e3428 = glass;
    let _e3429 = lineColor;
    let _e3430 = lineWidth;
    let _e3432 = aa;
    let _e3434 = lineWidth;
    let _e3436 = aa;
    let _e3438 = dist;
    let _e3440 = lineAlpha;
    glass = mix(_e3428, _e3429, vec3((smoothstep((-(_e3430) - _e3432), (-(_e3434) + _e3436), _e3438) * _e3440)));
    let _e3447 = params.slot[42];
    if (_e3447.x > 0f) {
        let _e3451 = glass;
        let _e3455 = params.slot[41];
        let _e3460 = params.slot[42];
        let _e3463 = aa;
        let _e3468 = params.slot[42];
        let _e3471 = aa;
        let _e3473 = dist;
        let _e3478 = params.slot[41];
        glass = mix(_e3451, _e3455.xyz, vec3((smoothstep((-(_e3460.x) - _e3463), (-(_e3468.x) + _e3471), _e3473) * _e3478.w)));
    }
    let _e3486 = params.slot[59];
    if (_e3486.x > 0f) {
        {
            let _e3490 = dir;
            let _e3492 = dir;
            toLight = abs((_e3490.x + _e3492.y));
            let _e3497 = dist;
            let _e3505 = params.slot[69];
            let _e3509 = toLight;
            along = (max(-(_e3497), 0f) / ((1.22f * _e3505.x) * sqrt(max(1f, _e3509))));
            let _e3515 = along;
            if (_e3515 < 1f) {
                let _e3518 = glass;
                let _e3524 = params.slot[59];
                let _e3527 = toLight;
                let _e3533 = along;
                glass = mix(_e3518, vec3(1f), vec3(((_e3524.x * pow(min(1f, _e3527), 1.5f)) * (1f - pow(_e3533, 1.5f)))));
            }
        }
    }
    let _e3540 = glass;
    let _e3544 = params.slot[65];
    let _e3550 = params.slot[65];
    let _e3553 = aa;
    let _e3558 = params.slot[65];
    let _e3561 = aa;
    let _e3563 = dist;
    let _e3568 = params.slot[65];
    let _e3571 = own_1;
    glass = mix(_e3540, vec3(_e3544.w), vec3(((smoothstep((-(_e3550.x) - _e3553), (-(_e3558.x) + _e3561), _e3563) * _e3568.y) * _e3571)));
    let _e3575 = outsideCol;
    let _e3576 = glass;
    let _e3581 = clamp(_e3576, vec3(0f), vec3(1f));
    let _e3587 = mask;
    let _e3588 = cover_1;
    col = mix(_e3575, vec4<f32>(_e3581.x, _e3581.y, _e3581.z, 1f), vec4((_e3587 * _e3588)));
    let _e3593 = gl_FragCoord_1;
    let _e3598 = params.slot[67];
    if (_e3598.x == 1f) {
        let _e3602 = gl_FragCoord_1;
        local_26 = _e3602.y;
    } else {
        let _e3607 = params.slot[0];
        let _e3610 = gl_FragCoord_1;
        local_26 = (_e3607.y - _e3610.y);
    }
    let _e3614 = local_26;
    let _e3619 = params.slot[0];
    let _e3622 = textureSample(texuFront, glassSampler, (vec2<f32>(_e3593.x, _e3614) / _e3619.xy));
    let _e3623 = mask;
    let _e3625 = cover_1;
    let _e3630 = params.slot[50];
    let _e3637 = params.slot[43];
    fg = ((((_e3622 * _e3623) * _e3625) * _e3630.x) * step(0.5f, _e3637.x));
    let _e3642 = fg;
    let _e3643 = col;
    let _e3645 = fg;
    outColor = (_e3642 + (_e3643 * (1f - _e3645.w)));
    return;
}

@fragment 
fn main(@builtin(position) gl_FragCoord: vec4<f32>) -> FragmentOutput {
    gl_FragCoord_1 = gl_FragCoord;
    main_1();
    let _e18 = outColor;
    return FragmentOutput(_e18);
}
