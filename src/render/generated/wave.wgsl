struct Params {
    slot: array<vec4<f32>, 66>,
}

struct Field {
    d: f32,
    n: vec2<f32>,
    q: vec2<f32>,
    raw: vec2<f32>,
    g: f32,
}

struct FragmentOutput {
    @location(0) outColor: vec4<f32>,
}

const coverZone: f32 = 60f;
const PI: f32 = 3.1415927f;
const spectrum: array<vec3<f32>, 5> = array<vec3<f32>, 5>(vec3<f32>(0.571f, 0f, 0f), vec3<f32>(0.343f, 0.206f, 0f), vec3<f32>(0.086f, 0.588f, 0.086f), vec3<f32>(0f, 0.206f, 0.343f), vec3<f32>(0f, 0f, 0.571f));

@group(0) @binding(0)
var<uniform> params: Params;
@group(0) @binding(1)
var glassSampler: sampler;
@group(0) @binding(2)
var texuC0_: texture_2d<f32>;
@group(0) @binding(3)
var texuC1_: texture_2d<f32>;
@group(0) @binding(4)
var texuC2_: texture_2d<f32>;
@group(0) @binding(5)
var texuR0_: texture_2d<f32>;
@group(0) @binding(6)
var texuR1_: texture_2d<f32>;
@group(0) @binding(7)
var texuR2_: texture_2d<f32>;
var<private> outColor: vec4<f32>;
var<private> gl_FragCoord_1: vec4<f32>;

fn heldAt(p: vec2<f32>) -> f32 {
    var p_1: vec2<f32>;

    p_1 = p;
    let _e20 = params.slot[18];
    if (_e20.x <= 0f) {
        return 1f;
    }
    let _e30 = params.slot[18];
    let _e39 = params.slot[18];
    let _e43 = p_1;
    let _e49 = params.slot[2];
    let _e56 = params.slot[3];
    return smoothstep((_e30.x * 0.9f), (_e39.x * 1.8f), length((_e43 - vec2<f32>(_e49.x, _e56.x))));
}

fn fieldAt(p_2: vec2<f32>) -> Field {
    var p_3: vec2<f32>;
    var raw: vec2<f32>;
    var cs: f32;
    var sn: f32;
    var q: vec2<f32>;
    var spine: f32;
    var radius: f32;
    var squash: f32;
    var time: f32;
    var swell: f32;
    var mx: f32;
    var v: vec2<f32>;
    var l: f32;
    var grad: vec2<f32>;
    var g: f32;
    var bend: f32;
    var a: f32;
    var s: f32;
    var n: vec2<f32>;
    var o: Field;

    p_3 = p_2;
    let _e15 = p_3;
    let _e21 = params.slot[2];
    let _e28 = params.slot[3];
    raw = (_e15 - vec2<f32>(_e21.x, _e28.x));
    let _e38 = params.slot[16];
    cs = cos(_e38.x);
    let _e47 = params.slot[16];
    sn = sin(_e47.x);
    let _e51 = cs;
    let _e52 = raw;
    let _e55 = sn;
    let _e56 = raw;
    let _e60 = sn;
    let _e62 = raw;
    let _e65 = cs;
    let _e66 = raw;
    q = vec2<f32>(((_e51 * _e52.x) + (_e55 * _e56.y)), ((-(_e60) * _e62.x) + (_e65 * _e66.y)));
    let _e77 = params.slot[4];
    spine = _e77.x;
    let _e85 = params.slot[5];
    radius = _e85.x;
    let _e93 = params.slot[6];
    squash = _e93.x;
    let _e101 = params.slot[7];
    time = _e101.x;
    let _e109 = params.slot[9];
    swell = _e109.x;
    let _e112 = q;
    let _e114 = squash;
    mx = (_e112.x * _e114);
    let _e117 = mx;
    let _e119 = spine;
    let _e123 = q;
    v = vec2<f32>(max((abs(_e117) - _e119), 0f), _e123.y);
    let _e127 = v;
    l = max(length(_e127), 0.001f);
    let _e132 = v;
    let _e134 = q;
    let _e138 = squash;
    let _e140 = v;
    let _e143 = l;
    grad = (vec2<f32>(((_e132.x * sign(_e134.x)) * _e138), _e140.y) / vec2(_e143));
    let _e147 = grad;
    g = max(length(_e147), 0.001f);
    let _e158 = params.slot[17];
    if (_e158.x > 0.5f) {
        {
            let _e162 = q;
            let _e164 = q;
            a = atan2(_e162.y, _e164.x);
            let _e170 = a;
            let _e172 = time;
            let _e180 = a;
            let _e182 = time;
            bend = ((0.62f * sin(((2f * _e170) + (_e172 * 1.1f)))) + (0.38f * sin((((3f * _e180) - (_e182 * 1.5f)) + 1.7f))));
        }
    } else {
        {
            let _e191 = mx;
            s = (_e191 * 0.0058f);
            let _e196 = s;
            let _e197 = time;
            let _e204 = s;
            let _e207 = time;
            bend = ((0.62f * sin((_e196 + (_e197 * 1.1f)))) + (0.38f * sin((((_e204 * 2.1f) - (_e207 * 1.5f)) + 1.7f))));
        }
    }
    let _e216 = grad;
    let _e217 = g;
    n = (_e216 / vec2(_e217));
    let _e223 = l;
    let _e224 = radius;
    let _e226 = g;
    let _e228 = swell;
    let _e229 = bend;
    o.d = (((_e223 - _e224) / _e226) + (_e228 * _e229));
    let _e233 = cs;
    let _e234 = n;
    let _e237 = sn;
    let _e238 = n;
    let _e242 = sn;
    let _e243 = n;
    let _e246 = cs;
    let _e247 = n;
    o.n = vec2<f32>(((_e233 * _e234.x) - (_e237 * _e238.y)), ((_e242 * _e243.x) + (_e246 * _e247.y)));
    let _e253 = q;
    o.q = _e253;
    let _e255 = raw;
    o.raw = _e255;
    let _e257 = g;
    o.g = _e257;
    let _e258 = o;
    return _e258;
}

fn side(a_1: texture_2d<f32>, b: texture_2d<f32>, c: texture_2d<f32>, s_1: vec2<f32>, tn: f32, tf: f32) -> vec3<f32> {
    var s_2: vec2<f32>;
    var tn_1: f32;
    var tf_1: f32;
    var uv: vec2<f32>;
    var col: vec3<f32>;

    s_2 = s_1;
    tn_1 = tn;
    tf_1 = tf;
    let _e22 = s_2;
    let _e28 = params.slot[0];
    let _e37 = params.slot[0];
    uv = (clamp(_e22, vec2(0.5f), (_e28.xy - vec2(0.5f))) / _e37.xy);
    let _e41 = uv;
    let _e43 = textureSampleLevel(a_1, glassSampler, _e41, 0f);
    col = _e43.xyz;
    let _e46 = tn_1;
    if (_e46 > 0f) {
        let _e49 = col;
        let _e50 = uv;
        let _e52 = textureSampleLevel(b, glassSampler, _e50, 0f);
        let _e54 = tn_1;
        col = mix(_e49, _e52.xyz, vec3(_e54));
    }
    let _e57 = tf_1;
    if (_e57 > 0f) {
        let _e60 = col;
        let _e61 = uv;
        let _e63 = textureSampleLevel(c, glassSampler, _e61, 0f);
        let _e65 = tf_1;
        col = mix(_e60, _e63.xyz, vec3(_e65));
    }
    let _e68 = col;
    return _e68;
}

fn lensed(which: i32, s_3: vec2<f32>, split: vec2<f32>, tn_2: f32, tf_2: f32) -> vec3<f32> {
    var which_1: i32;
    var s_4: vec2<f32>;
    var split_1: vec2<f32>;
    var tn_3: f32;
    var tf_3: f32;
    var local: vec3<f32>;
    var o_1: vec3<f32> = vec3(0f);
    var i: i32 = 0i;
    var along: f32;
    var local_1: vec3<f32>;
    var c_1: vec3<f32>;
    var local_2: array<vec3<f32>, 5> = spectrum;

    which_1 = which;
    s_4 = s_3;
    split_1 = split;
    tn_3 = tn_2;
    tf_3 = tf_2;
    let _e24 = split_1;
    let _e25 = split_1;
    if (dot(_e24, _e25) < 0.0625f) {
        {
            let _e29 = which_1;
            if (_e29 == 0i) {
                let _e32 = s_4;
                let _e33 = tn_3;
                let _e34 = tf_3;
                let _e35 = side(texuC0_, texuC1_, texuC2_, _e32, _e33, _e34);
                local = _e35;
            } else {
                let _e36 = s_4;
                let _e37 = tn_3;
                let _e38 = tf_3;
                let _e39 = side(texuR0_, texuR1_, texuR2_, _e36, _e37, _e38);
                local = _e39;
            }
            let _e41 = local;
            return _e41;
        }
    }
    loop {
        let _e47 = i;
        if !((_e47 < 5i)) {
            break;
        }
        {
            let _e54 = i;
            along = (((f32(_e54) / 4f) * 2f) - 1f);
            let _e63 = which_1;
            if (_e63 == 0i) {
                let _e66 = s_4;
                let _e67 = split_1;
                let _e68 = along;
                let _e71 = tn_3;
                let _e72 = tf_3;
                let _e73 = side(texuC0_, texuC1_, texuC2_, (_e66 + (_e67 * _e68)), _e71, _e72);
                local_1 = _e73;
            } else {
                let _e74 = s_4;
                let _e75 = split_1;
                let _e76 = along;
                let _e79 = tn_3;
                let _e80 = tf_3;
                let _e81 = side(texuR0_, texuR1_, texuR2_, (_e74 + (_e75 * _e76)), _e79, _e80);
                local_1 = _e81;
            }
            let _e83 = local_1;
            c_1 = _e83;
            let _e85 = o_1;
            let _e86 = c_1;
            let _e87 = i;
            let _e91 = local_2[_e87];
            o_1 = (_e85 + (_e86 * _e91));
        }
        continuing {
            let _e51 = i;
            i = (_e51 + 1i);
        }
    }
    let _e94 = o_1;
    return _e94;
}

fn continuousRectSDF(p_4: vec2<f32>, halfSize: vec2<f32>, radius_1: f32) -> f32 {
    var p_5: vec2<f32>;
    var halfSize_1: vec2<f32>;
    var radius_2: f32;
    var a_2: f32;
    var q_1: vec2<f32>;
    var n_1: f32 = 3.26f;
    var u: vec2<f32>;
    var norm: f32;
    var gg: vec2<f32>;

    p_5 = p_4;
    halfSize_1 = halfSize;
    radius_2 = radius_1;
    let _e20 = radius_2;
    let _e23 = halfSize_1;
    let _e25 = halfSize_1;
    a_2 = min((_e20 * 1.528665f), min(_e23.x, _e25.y));
    let _e30 = p_5;
    let _e32 = halfSize_1;
    let _e33 = a_2;
    q_1 = (abs(_e30) - (_e32 - vec2(_e33)));
    let _e38 = q_1;
    let _e42 = q_1;
    if ((_e38.x <= 0f) || (_e42.y <= 0f)) {
        let _e47 = p_5;
        let _e50 = halfSize_1;
        let _e53 = p_5;
        let _e56 = halfSize_1;
        return max((abs(_e47.x) - _e50.x), (abs(_e53.y) - _e56.y));
    }
    let _e62 = q_1;
    let _e63 = a_2;
    u = (_e62 / vec2(_e63));
    let _e67 = u;
    let _e69 = n_1;
    let _e71 = u;
    let _e73 = n_1;
    let _e77 = n_1;
    norm = pow((pow(_e67.x, _e69) + pow(_e71.y, _e73)), (1f / _e77));
    let _e81 = u;
    let _e82 = norm;
    let _e87 = n_1;
    gg = pow((_e81 / vec2(max(_e82, 0.0001f))), vec2((_e87 - 1f)));
    let _e93 = norm;
    let _e96 = a_2;
    let _e98 = gg;
    return (((_e93 - 1f) * _e96) / max(length(_e98), 0.001f));
}

fn edgeSDF(p_6: vec2<f32>, halfSize_2: vec2<f32>, radius_3: f32) -> f32 {
    var p_7: vec2<f32>;
    var halfSize_3: vec2<f32>;
    var radius_4: f32;
    var r: f32;
    var q_2: vec2<f32>;

    p_7 = p_6;
    halfSize_3 = halfSize_2;
    radius_4 = radius_3;
    let _e23 = params.slot[26];
    if (i32(_e23.x) == 0i) {
        let _e28 = p_7;
        let _e29 = halfSize_3;
        let _e30 = radius_4;
        let _e31 = continuousRectSDF(_e28, _e29, _e30);
        return _e31;
    }
    let _e32 = radius_4;
    let _e33 = halfSize_3;
    let _e35 = halfSize_3;
    r = min(_e32, min(_e33.x, _e35.y));
    let _e40 = p_7;
    let _e42 = halfSize_3;
    let _e43 = r;
    q_2 = (abs(_e40) - (_e42 - vec2(_e43)));
    let _e48 = q_2;
    let _e53 = q_2;
    let _e55 = q_2;
    let _e61 = r;
    return ((length(max(_e48, vec2(0f))) + min(max(_e53.x, _e55.y), 0f)) - _e61);
}

fn perimeterAt(p_8: vec2<f32>, halfSize_4: vec2<f32>, r_1: f32) -> vec2<f32> {
    var p_9: vec2<f32>;
    var halfSize_5: vec2<f32>;
    var r_2: f32;
    var ex: f32;
    var ey: f32;
    var arc: f32;
    var P: f32;
    var ax: f32;
    var ay: f32;
    var v_1: vec2<f32>;
    var a_3: f32;
    var base: f32;
    var local_3: bool;
    var local_4: bool;
    var sideHit: bool;
    var local_5: f32;
    var local_6: f32;
    var local_7: f32;

    p_9 = p_8;
    halfSize_5 = halfSize_4;
    r_2 = r_1;
    let _e20 = halfSize_5;
    let _e22 = r_2;
    ex = max((_e20.x - _e22), 0f);
    let _e27 = halfSize_5;
    let _e29 = r_2;
    ey = max((_e27.y - _e29), 0f);
    let _e37 = r_2;
    arc = (1.5707964f * _e37);
    let _e41 = ex;
    let _e42 = ey;
    let _e44 = arc;
    P = (4f * ((_e41 + _e42) + _e44));
    let _e48 = p_9;
    ax = abs(_e48.x);
    let _e52 = p_9;
    ay = abs(_e52.y);
    let _e56 = ax;
    let _e57 = ex;
    let _e59 = ay;
    let _e60 = ey;
    if ((_e56 > _e57) && (_e59 > _e60)) {
        {
            let _e63 = p_9;
            let _e64 = p_9;
            let _e67 = ex;
            let _e69 = p_9;
            let _e72 = ey;
            v_1 = (_e63 - vec2<f32>((sign(_e64.x) * _e67), (sign(_e69.y) * _e72)));
            let _e79 = p_9;
            let _e83 = p_9;
            if ((_e79.x >= 0f) && (_e83.y < 0f)) {
                {
                    let _e88 = v_1;
                    let _e90 = v_1;
                    a_3 = atan2(_e88.x, -(_e90.y));
                    let _e94 = ex;
                    base = _e94;
                }
            } else {
                let _e95 = p_9;
                if (_e95.x >= 0f) {
                    {
                        let _e99 = v_1;
                        let _e101 = v_1;
                        a_3 = atan2(_e99.y, _e101.x);
                        let _e104 = ex;
                        let _e105 = arc;
                        let _e108 = ey;
                        base = ((_e104 + _e105) + (2f * _e108));
                    }
                } else {
                    let _e111 = p_9;
                    if (_e111.y >= 0f) {
                        {
                            let _e115 = v_1;
                            let _e118 = v_1;
                            a_3 = atan2(-(_e115.x), _e118.y);
                            let _e122 = ex;
                            let _e125 = arc;
                            let _e129 = ey;
                            base = (((3f * _e122) + (2f * _e125)) + (2f * _e129));
                        }
                    } else {
                        {
                            let _e132 = v_1;
                            let _e135 = v_1;
                            a_3 = atan2(-(_e132.y), -(_e135.x));
                            let _e140 = ex;
                            let _e143 = arc;
                            let _e147 = ey;
                            base = (((3f * _e140) + (3f * _e143)) + (4f * _e147));
                        }
                    }
                }
            }
            let _e150 = base;
            let _e151 = r_2;
            let _e152 = a_3;
            let _e160 = P;
            return vec2<f32>((_e150 + (_e151 * clamp(_e152, 0f, 1.5707964f))), _e160);
        }
    }
    let _e162 = ax;
    let _e163 = ex;
    if (_e162 > _e163) {
        local_4 = true;
    } else {
        let _e166 = ay;
        let _e167 = ey;
        if (_e166 > _e167) {
            local_3 = false;
        } else {
            let _e170 = halfSize_5;
            let _e172 = ax;
            let _e174 = halfSize_5;
            let _e176 = ay;
            local_3 = ((_e170.x - _e172) < (_e174.y - _e176));
        }
        let _e180 = local_3;
        local_4 = _e180;
    }
    let _e182 = local_4;
    sideHit = _e182;
    let _e184 = sideHit;
    if _e184 {
        let _e185 = p_9;
        if (_e185.x >= 0f) {
            let _e189 = ex;
            let _e190 = arc;
            let _e192 = p_9;
            let _e194 = ey;
            local_5 = ((_e189 + _e190) + (_e192.y + _e194));
        } else {
            let _e198 = ex;
            let _e201 = arc;
            let _e205 = ey;
            let _e208 = ey;
            let _e209 = p_9;
            local_5 = ((((3f * _e198) + (3f * _e201)) + (2f * _e205)) + (_e208 - _e209.y));
        }
        let _e214 = local_5;
        let _e215 = P;
        return vec2<f32>(_e214, _e215);
    }
    let _e217 = p_9;
    if (_e217.y < 0f) {
        let _e221 = p_9;
        if (_e221.x >= 0f) {
            let _e225 = p_9;
            local_6 = _e225.x;
        } else {
            let _e227 = P;
            let _e228 = p_9;
            local_6 = (_e227 + _e228.x);
        }
        let _e232 = local_6;
        local_7 = _e232;
    } else {
        let _e233 = ex;
        let _e235 = arc;
        let _e239 = ey;
        let _e242 = ex;
        let _e243 = p_9;
        local_7 = (((_e233 + (2f * _e235)) + (2f * _e239)) + (_e242 - _e243.x));
    }
    let _e248 = local_7;
    let _e249 = P;
    return vec2<f32>(_e248, _e249);
}

fn rimThickness(s_5: f32, P_1: f32) -> f32 {
    var s_6: f32;
    var P_2: f32;
    var t: f32 = 0.08f;
    var i_1: i32 = 0i;
    var ds: f32;
    var k: f32;

    s_6 = s_5;
    P_2 = P_1;
    loop {
        let _e22 = i_1;
        if !((_e22 < 7i)) {
            break;
        }
        {
            let _e29 = s_6;
            let _e31 = i_1;
            let _e35 = params.slot[(59i + _e31)];
            ds = (_e29 - _e35.x);
            let _e40 = ds;
            let _e41 = P_2;
            let _e42 = ds;
            let _e43 = P_2;
            ds = (_e40 - (_e41 * floor(((_e42 / _e43) + 0.5f))));
            let _e50 = ds;
            let _e52 = i_1;
            let _e56 = params.slot[(59i + _e52)];
            k = (_e50 / _e56.y);
            let _e61 = t;
            let _e63 = i_1;
            let _e67 = params.slot[(59i + _e63)];
            let _e70 = k;
            let _e72 = k;
            t = (_e61 + (_e67.z * exp((-(_e70) * _e72))));
        }
        continuing {
            let _e26 = i_1;
            i_1 = (_e26 + 1i);
        }
    }
    let _e77 = t;
    return (_e77 / 1.0498f);
}

fn dither(p_10: vec2<f32>) -> f32 {
    var p_11: vec2<f32>;

    p_11 = p_10;
    let _e17 = p_11;
    return (fract((52.982918f * fract(dot(_e17, vec2<f32>(0.06711056f, 0.00583715f))))) - 0.5f);
}

fn paletteAt(u_1: f32) -> vec3<f32> {
    var u_2: f32;
    var x: f32;
    var i_2: i32;
    var local_8: i32;
    var j: i32;
    var m: f32;

    u_2 = u_1;
    let _e16 = u_2;
    let _e21 = params.slot[45];
    x = (fract(_e16) * f32(i32(_e21.x)));
    let _e27 = x;
    let _e32 = params.slot[45];
    i_2 = min(i32(_e27), (i32(_e32.x) - 1i));
    let _e39 = i_2;
    let _e45 = params.slot[45];
    if ((_e39 + 1i) == i32(_e45.x)) {
        local_8 = 0i;
    } else {
        let _e50 = i_2;
        local_8 = (_e50 + 1i);
    }
    let _e54 = local_8;
    j = _e54;
    let _e56 = x;
    m = fract(_e56);
    let _e59 = m;
    let _e60 = m;
    let _e64 = m;
    m = ((_e59 * _e60) * (3f - (2f * _e64)));
    let _e69 = i_2;
    let _e73 = params.slot[(36i + _e69)];
    let _e76 = j;
    let _e80 = params.slot[(36i + _e76)];
    let _e82 = m;
    return mix(_e73.xyz, _e80.xyz, vec3(_e82));
}

fn oklabToSRGB(c_2: vec3<f32>) -> vec3<f32> {
    var c_3: vec3<f32>;
    var l_1: f32;
    var m_1: f32;
    var s_7: f32;
    var lin: vec3<f32>;

    c_3 = c_2;
    let _e16 = c_3;
    let _e19 = c_3;
    let _e24 = c_3;
    l_1 = ((_e16.x + (0.39633778f * _e19.y)) + (0.21580376f * _e24.z));
    let _e29 = c_3;
    let _e32 = c_3;
    let _e37 = c_3;
    m_1 = ((_e29.x - (0.105561346f * _e32.y)) - (0.06385417f * _e37.z));
    let _e42 = c_3;
    let _e45 = c_3;
    let _e50 = c_3;
    s_7 = ((_e42.x - (0.08948418f * _e45.y)) - (1.2914855f * _e50.z));
    let _e55 = l_1;
    let _e56 = l_1;
    let _e58 = l_1;
    l_1 = ((_e55 * _e56) * _e58);
    let _e60 = m_1;
    let _e61 = m_1;
    let _e63 = m_1;
    m_1 = ((_e60 * _e61) * _e63);
    let _e65 = s_7;
    let _e66 = s_7;
    let _e68 = s_7;
    s_7 = ((_e65 * _e66) * _e68);
    let _e71 = l_1;
    let _e74 = m_1;
    let _e78 = s_7;
    let _e83 = l_1;
    let _e86 = m_1;
    let _e90 = s_7;
    let _e95 = l_1;
    let _e98 = m_1;
    let _e102 = s_7;
    lin = clamp(vec3<f32>((((4.0767417f * _e71) - (3.3077116f * _e74)) + (0.23096994f * _e78)), (((-1.268438f * _e83) + (2.6097574f * _e86)) - (0.34131938f * _e90)), (((-0.0041960864f * _e95) - (0.7034186f * _e98)) + (1.7076147f * _e102))), vec3(0f), vec3(1f));
    let _e113 = lin;
    let _e116 = lin;
    let _e128 = lin;
    return mix((12.92f * _e113), ((1.055f * pow(_e116, vec3(0.41666666f))) - vec3(0.055f)), step(vec3(0.0031308f), _e128));
}

fn main_1() {
    var p_12: vec2<f32>;
    var local_9: vec3<f32>;
    var w: Field;
    var energy: f32;
    var gravity: f32;
    var held: f32;
    var s_8: vec2<f32>;
    var split_2: vec2<f32> = vec2(0f);
    var local_10: f32;
    var u_3: f32;
    var lift: f32;
    var r_3: f32;
    var swollen: vec2<f32>;
    var inward: vec2<f32>;
    var local_11: f32;
    var bu: f32;
    var radius_5: f32;
    var tn_4: f32;
    var tf_4: f32;
    var cover: f32 = 1f;
    var own: f32;
    var moved: f32;
    var local_12: f32;
    var kept: f32;
    var col_1: vec3<f32> = vec3(0f);
    var showRevealed: bool;
    var d: f32;
    var time_1: f32;
    var glow: f32;
    var rim: f32;
    var c_4: vec2<f32>;
    var inset: f32;
    var nearEdge: bool;
    var ring: bool;
    var turn: f32;
    var along_1: f32;
    var local_13: f32;
    var lobes: f32;
    var bandA: f32 = 0f;
    var k_1: f32;
    var aroundA: f32;
    var rimA: f32 = 0f;
    var hairA: f32 = 0f;
    var shimmer: f32 = 0.5f;
    var edge: vec2<f32>;
    var thickness: f32 = 1f;
    var hk: f32;
    var hug: f32;
    var reached: f32;
    var kept_1: f32;
    var line: f32;
    var hairKept: f32;
    var a_4: f32;
    var total: f32;
    var local_14: f32;
    var local_15: f32;
    var flow: f32;
    var lab: vec3<f32>;
    var rimLab: vec3<f32>;
    var rgb: vec3<f32>;
    var hair: vec3<f32>;
    var noise: f32;
    var over: f32;

    let _e15 = gl_FragCoord_1;
    let _e17 = gl_FragCoord_1;
    let _e23 = params.slot[0];
    let _e29 = params.slot[1];
    p_12 = (vec2<f32>(_e15.x, _e17.y) * (_e23.x / _e29.x));
    let _e38 = params.slot[24];
    if (i32(_e38.x) == 0i) {
        {
            let _e46 = params.slot[22];
            if (i32(_e46.x) == 1i) {
                let _e51 = p_12;
                let _e55 = params.slot[0];
                let _e59 = textureSampleLevel(texuR0_, glassSampler, (_e51 / _e55.xy), 0f);
                local_9 = _e59.xyz;
            } else {
                let _e61 = p_12;
                let _e65 = params.slot[0];
                let _e69 = textureSampleLevel(texuC0_, glassSampler, (_e61 / _e65.xy), 0f);
                local_9 = _e69.xyz;
            }
            let _e72 = local_9;
            outColor = vec4<f32>(_e72.x, _e72.y, _e72.z, 1f);
            return;
        }
    }
    let _e78 = p_12;
    let _e79 = fieldAt(_e78);
    w = _e79;
    let _e86 = params.slot[8];
    energy = _e86.x;
    let _e94 = params.slot[12];
    gravity = _e94.x;
    let _e97 = p_12;
    let _e98 = heldAt(_e97);
    held = _e98;
    let _e100 = p_12;
    s_8 = _e100;
    let _e108 = params.slot[23];
    if (i32(_e108.x) == 1i) {
        {
            let _e113 = w;
            let _e118 = params.slot[30];
            let _e120 = w;
            if (_e120.d > 0f) {
                local_10 = 0.85f;
            } else {
                local_10 = 1.5f;
            }
            let _e127 = local_10;
            u_3 = (_e113.d / (_e118.x * _e127));
            let _e131 = u_3;
            let _e133 = u_3;
            lift = exp((-(_e131) * _e133));
            let _e137 = w;
            r_3 = max(length(_e137.raw), 1f);
            let _e143 = w;
            let _e145 = energy;
            let _e150 = params.slot[29];
            let _e153 = lift;
            let _e155 = held;
            swollen = ((((_e143.n * _e145) * _e150.x) * _e153) * _e155);
            let _e158 = w;
            let _e160 = r_3;
            inward = (_e158.raw / vec2(_e160));
            let _e164 = p_12;
            let _e165 = swollen;
            let _e167 = inward;
            let _e168 = gravity;
            let _e170 = r_3;
            let _e176 = held;
            s_8 = ((_e164 - _e165) + (((_e167 * _e168) * exp((-(_e170) / 900f))) * _e176));
            let _e179 = swollen;
            let _e180 = inward;
            let _e181 = gravity;
            let _e183 = r_3;
            let _e189 = held;
            let _e195 = params.slot[31];
            split_2 = ((_e179 - (((_e180 * _e181) * exp((-(_e183) / 240f))) * _e189)) * _e195.x);
        }
    }
    let _e198 = w;
    let _e200 = w;
    if (_e200.d > 0f) {
        let _e207 = params.slot[33];
        local_11 = _e207.x;
    } else {
        let _e212 = params.slot[34];
        local_11 = _e212.x;
    }
    let _e215 = local_11;
    bu = (_e198.d / _e215);
    let _e218 = energy;
    let _e222 = params.slot[32];
    let _e225 = bu;
    let _e227 = bu;
    let _e231 = held;
    radius_5 = (((_e218 * _e222.x) * exp((-(_e225) * _e227))) * _e231);
    let _e234 = radius_5;
    let _e238 = params.slot[35];
    tn_4 = clamp((_e234 / max(_e238.x, 0.001f)), 0f, 1f);
    let _e247 = tn_4;
    let _e248 = tn_4;
    let _e252 = tn_4;
    tn_4 = ((_e247 * _e248) * (3f - (2f * _e252)));
    let _e256 = radius_5;
    let _e260 = params.slot[35];
    let _e266 = params.slot[32];
    let _e271 = params.slot[35];
    tf_4 = clamp(((_e256 - _e260.x) / max((_e266.x - _e271.x), 0.001f)), 0f, 1f);
    let _e281 = tf_4;
    let _e282 = tf_4;
    let _e286 = tf_4;
    tf_4 = ((_e281 * _e282) * (3f - (2f * _e286)));
    let _e295 = params.slot[21];
    let _e305 = params.slot[19];
    if ((i32(_e295.x) == 1i) && (_e305.x > 0.5f)) {
        let _e312 = w;
        cover = smoothstep(-60f, coverZone, _e312.d);
    }
    let _e318 = params.slot[21];
    if (i32(_e318.x) == 0i) {
        cover = 0f;
    }
    let _e327 = params.slot[27];
    own = _e327.x;
    let _e330 = own;
    if (_e330 < 1f) {
        {
            let _e335 = s_8;
            let _e336 = p_12;
            let _e342 = split_2;
            moved = max(smoothstep(0.03f, 0.4f, length((_e335 - _e336))), smoothstep(0.03f, 0.4f, length(_e342)));
            let _e347 = own;
            let _e348 = moved;
            let _e351 = radius_5;
            own = max(_e347, max(_e348, smoothstep(0f, 0.6f, _e351)));
            let _e358 = params.slot[28];
            if (_e358.x > 0f) {
                let _e365 = params.slot[28];
                let _e373 = params.slot[28];
                let _e376 = w;
                local_12 = smoothstep((-(_e365.x) - 40f), -(_e373.x), _e376.d);
            } else {
                local_12 = 1f;
            }
            let _e381 = local_12;
            kept = _e381;
            let _e386 = params.slot[25];
            let _e394 = params.slot[21];
            if ((i32(_e386.x) == 0i) && (i32(_e394.x) == 1i)) {
                let _e400 = own;
                let _e404 = cover;
                let _e407 = kept;
                own = max(_e400, ((1f - smoothstep(0.9f, 1f, _e404)) * _e407));
            }
        }
    }
    let _e413 = own;
    if (_e413 > 0f) {
        {
            let _e419 = params.slot[25];
            if (i32(_e419.x) == 1i) {
                {
                    let _e425 = s_8;
                    let _e426 = split_2;
                    let _e427 = tn_4;
                    let _e428 = tf_4;
                    let _e429 = lensed(0i, _e425, _e426, _e427, _e428);
                    col_1 = _e429;
                }
            } else {
                {
                    let _e433 = params.slot[22];
                    let _e438 = w;
                    let _e445 = cover;
                    showRevealed = (((i32(_e433.x) == 1i) && (_e438.d <= 66f)) && (_e445 < 1f));
                    let _e450 = showRevealed;
                    if _e450 {
                        let _e452 = s_8;
                        let _e453 = split_2;
                        let _e454 = tn_4;
                        let _e455 = tf_4;
                        let _e456 = lensed(1i, _e452, _e453, _e454, _e455);
                        col_1 = _e456;
                    }
                    let _e457 = cover;
                    if (_e457 > 0f) {
                        let _e460 = col_1;
                        let _e462 = s_8;
                        let _e463 = split_2;
                        let _e464 = tn_4;
                        let _e465 = tf_4;
                        let _e466 = lensed(0i, _e462, _e463, _e464, _e465);
                        let _e467 = cover;
                        col_1 = mix(_e460, _e466, vec3(_e467));
                    }
                }
            }
        }
    }
    let _e470 = w;
    d = _e470.d;
    let _e478 = params.slot[7];
    time_1 = _e478.x;
    let _e486 = params.slot[13];
    glow = _e486.x;
    let _e494 = params.slot[15];
    rim = _e494.x;
    let _e497 = p_12;
    let _e501 = params.slot[0];
    c_4 = (_e497 - (_e501.xy * 0.5f));
    let _e507 = c_4;
    let _e511 = params.slot[0];
    let _e518 = params.slot[53];
    let _e520 = edgeSDF(_e507, (_e511.xy * 0.5f), _e518.x);
    inset = max(-(_e520), 0f);
    let _e525 = rim;
    let _e528 = inset;
    let _e532 = params.slot[51];
    let _e541 = params.slot[54];
    let _e549 = params.slot[56];
    nearEdge = ((_e525 > 0f) && (_e528 < max(((_e532.x * 2.2f) * (1f + (1.9f * _e541.x))), ((_e549.x * 0.5f) + 0.75f))));
    let _e559 = glow;
    let _e562 = nearEdge;
    if ((_e559 <= 0f) && !(_e562)) {
        {
            let _e565 = col_1;
            let _e566 = gl_FragCoord_1;
            let _e568 = dither(_e566.xy);
            let _e573 = own;
            let _e574 = ((_e565 + vec3((_e568 / 255f))) * _e573);
            let _e575 = own;
            outColor = vec4<f32>(_e574.x, _e574.y, _e574.z, _e575);
            return;
        }
    }
    let _e585 = params.slot[17];
    ring = (_e585.x > 0.5f);
    let _e590 = w;
    let _e593 = w;
    turn = atan2(_e590.q.y, _e593.q.x);
    let _e598 = w;
    along_1 = (_e598.q.x * 0.0068f);
    let _e604 = ring;
    if _e604 {
        let _e608 = turn;
        let _e610 = time_1;
        let _e616 = turn;
        let _e617 = time_1;
        local_13 = (0.5f + ((0.5f * sin(((2f * _e608) + (_e610 * 1.4f)))) * cos(((_e616 - (_e617 * 0.7f)) + 1.2f))));
    } else {
        let _e628 = along_1;
        let _e631 = time_1;
        let _e637 = along_1;
        let _e640 = time_1;
        local_13 = (0.5f + ((0.5f * sin(((_e628 * 1.3f) + (_e631 * 1.4f)))) * cos((((_e637 * 0.6f) - (_e640 * 0.7f)) + 1.2f))));
    }
    let _e650 = local_13;
    lobes = _e650;
    let _e654 = glow;
    let _e657 = d;
    let _e661 = params.slot[48];
    if ((_e654 > 0f) && (_e657 < _e661.x)) {
        {
            let _e665 = d;
            if (_e665 >= 0f) {
                {
                    let _e669 = d;
                    let _e673 = params.slot[48];
                    k_1 = (1f - (_e669 / _e673.x));
                    let _e678 = k_1;
                    let _e679 = k_1;
                    let _e681 = k_1;
                    let _e683 = k_1;
                    let _e684 = k_1;
                    bandA = (((_e678 * _e679) * _e681) * ((_e683 * ((_e684 * 6f) - 15f)) + 10f));
                }
            } else {
                {
                    let _e694 = d;
                    let _e699 = params.slot[49];
                    let _e703 = lobes;
                    bandA = pow((1f - clamp((-(_e694) / (_e699.x * mix(0.6f, 1.3f, _e703))), 0f, 1f)), 2.3f);
                }
            }
            let _e713 = bandA;
            let _e714 = glow;
            let _e718 = params.slot[50];
            let _e723 = inset;
            let _e730 = held;
            bandA = (_e713 * (((_e714 * _e718.x) * mix(0.6f, 1f, exp((-(_e723) / 140f)))) * _e730));
        }
    }
    let _e733 = c_4;
    let _e738 = params.slot[0];
    let _e742 = c_4;
    let _e747 = params.slot[0];
    aroundA = atan2((_e733.y / _e738.y), (_e742.x / _e747.x));
    let _e759 = nearEdge;
    if _e759 {
        {
            let _e760 = c_4;
            let _e764 = params.slot[0];
            let _e771 = params.slot[53];
            let _e773 = perimeterAt(_e760, (_e764.xy * 0.5f), _e771.x);
            edge = _e773;
            let _e780 = params.slot[54];
            if (_e780.x > 0f) {
                let _e785 = edge;
                let _e787 = edge;
                let _e789 = rimThickness(_e785.x, _e787.y);
                let _e795 = params.slot[54];
                thickness = max((1f + ((_e789 - 1f) * _e795.x)), 0.04f);
            }
            let _e801 = inset;
            let _e805 = params.slot[51];
            let _e807 = thickness;
            hk = (_e801 / (_e805.x * _e807));
            let _e811 = hk;
            let _e813 = hk;
            hug = exp((-(_e811) * _e813));
            let _e821 = params.slot[48];
            let _e829 = params.slot[48];
            let _e833 = d;
            reached = (1f - smoothstep((-(_e821.x) * 0.7f), (_e829.x * 0.5f), _e833));
            let _e840 = params.slot[52];
            let _e846 = params.slot[52];
            let _e848 = d;
            let _e854 = params.slot[5];
            let _e861 = params.slot[14];
            let _e864 = w;
            kept_1 = smoothstep(-(_e840.x), _e846.x, (_e848 + ((_e854.x - _e861.x) / _e864.g)));
            let _e872 = time_1;
            let _e875 = edge;
            let _e877 = edge;
            shimmer = (0.5f + (0.5f * sin(((_e872 * 3.4f) - (((_e875.x / _e877.y) * 4f) * PI)))));
            let _e887 = hug;
            let _e888 = reached;
            let _e890 = kept_1;
            let _e892 = rim;
            let _e897 = shimmer;
            let _e903 = params.slot[55];
            rimA = ((((_e887 * _e888) * _e890) * _e892) * mix(1f, (0.7f + (0.3f * _e897)), _e903.x));
            let _e910 = params.slot[56];
            if (_e910.x > 0f) {
                {
                    let _e918 = params.slot[56];
                    let _e925 = params.slot[56];
                    let _e931 = inset;
                    line = (1f - smoothstep((_e918.x * 0.5f), ((_e925.x * 0.5f) + 0.75f), _e931));
                    let _e938 = params.slot[52];
                    let _e944 = params.slot[52];
                    let _e946 = d;
                    let _e952 = params.slot[5];
                    let _e959 = params.slot[20];
                    let _e962 = w;
                    hairKept = smoothstep(-(_e938.x), _e944.x, (_e946 + ((_e952.x - _e959.x) / _e962.g)));
                    let _e968 = line;
                    let _e969 = reached;
                    let _e971 = hairKept;
                    let _e973 = rim;
                    let _e978 = params.slot[57];
                    let _e985 = thickness;
                    let _e992 = shimmer;
                    let _e998 = params.slot[55];
                    hairA = ((((((_e968 * _e969) * _e971) * _e973) * _e978.x) * mix(0.5f, 1f, smoothstep(0.1f, 1.5f, _e985))) * mix(1f, (0.55f + (0.45f * _e992)), _e998.x));
                }
            }
        }
    }
    let _e1004 = bandA;
    let _e1007 = rimA;
    a_4 = (1f - ((1f - _e1004) * (1f - _e1007)));
    let _e1014 = a_4;
    let _e1017 = hairA;
    total = (1f - ((1f - _e1014) * (1f - _e1017)));
    let _e1022 = total;
    if (_e1022 <= 0.0005f) {
        {
            let _e1025 = col_1;
            let _e1026 = gl_FragCoord_1;
            let _e1028 = dither(_e1026.xy);
            let _e1033 = own;
            let _e1034 = ((_e1025 + vec3((_e1028 / 255f))) * _e1033);
            let _e1035 = own;
            outColor = vec4<f32>(_e1034.x, _e1034.y, _e1034.z, _e1035);
            return;
        }
    }
    let _e1041 = ring;
    if _e1041 {
        let _e1042 = turn;
        local_14 = (_e1042 / 6.2831855f);
    } else {
        let _e1047 = along_1;
        local_14 = (_e1047 * 0.2f);
    }
    let _e1051 = local_14;
    let _e1053 = time_1;
    let _e1057 = d;
    let _e1061 = ring;
    if _e1061 {
        local_15 = 0f;
    } else {
        let _e1064 = w;
        let _e1069 = time_1;
        local_15 = (0.05f * sin(((_e1064.q.y * 0.009f) + _e1069)));
    }
    let _e1074 = local_15;
    flow = ((((0.62f + _e1051) + (_e1053 * 0.13f)) + (_e1057 * 0.0015f)) + _e1074);
    let _e1077 = flow;
    let _e1078 = paletteAt(_e1077);
    lab = _e1078;
    let _e1080 = lab;
    let _e1084 = params.slot[46];
    let _e1087 = d;
    lab = mix(_e1080, _e1084.xyz, vec3((0.5f * exp(-(pow(abs(((_e1087 - 30f) / 50f)), 2f))))));
    let _e1100 = lab;
    let _e1104 = params.slot[47];
    let _e1107 = d;
    lab = mix(_e1100, _e1104.xyz, vec3((0.5f * exp(-(pow(abs(((_e1107 + 84f) / 72f)), 2f))))));
    let _e1120 = lab;
    let _e1122 = lab;
    let _e1125 = (_e1122.yz * 1.22f);
    lab.y = _e1125.x;
    lab.z = _e1125.y;
    let _e1130 = lab;
    let _e1136 = d;
    lab = mix(_e1130, vec3<f32>(0.99f, 0f, 0f), vec3((0.7f * exp(-(pow(abs(((_e1136 + 8f) / 26f)), 2f))))));
    let _e1149 = aroundA;
    let _e1154 = time_1;
    let _e1160 = params.slot[55];
    let _e1166 = inset;
    let _e1170 = paletteAt((((_e1149 / 6.2831855f) + (_e1154 * (0.12f + (0.25f * _e1160.x)))) + (_e1166 * 0.0012f)));
    rimLab = _e1170;
    let _e1172 = rimLab;
    let _e1174 = rimLab;
    let _e1177 = (_e1174.yz * 1.1f);
    rimLab.y = _e1177.x;
    rimLab.z = _e1177.y;
    let _e1182 = lab;
    let _e1183 = rimLab;
    let _e1184 = rimA;
    let _e1185 = rimA;
    let _e1186 = bandA;
    lab = mix(_e1182, _e1183, vec3((_e1184 / ((_e1185 + _e1186) + 0.0001f))));
    let _e1193 = lab;
    let _e1194 = oklabToSRGB(_e1193);
    rgb = _e1194;
    let _e1196 = hairA;
    if (_e1196 > 0f) {
        {
            let _e1199 = rimLab;
            let _e1200 = oklabToSRGB(_e1199);
            let _e1206 = params.slot[58];
            let _e1210 = shimmer;
            hair = mix(_e1200, vec3(1f), vec3((_e1206.x * (0.5f + (0.5f * _e1210)))));
            let _e1217 = rgb;
            let _e1218 = a_4;
            let _e1221 = hairA;
            let _e1224 = hair;
            let _e1225 = hairA;
            let _e1228 = total;
            rgb = ((((_e1217 * _e1218) * (1f - _e1221)) + (_e1224 * _e1225)) / vec3(_e1228));
        }
    }
    let _e1231 = gl_FragCoord_1;
    let _e1233 = dither(_e1231.xy);
    noise = ((_e1233 * 2f) / 255f);
    let _e1239 = total;
    let _e1240 = noise;
    over = clamp((_e1239 + _e1240), 0f, 1f);
    let _e1246 = col_1;
    let _e1247 = own;
    let _e1250 = over;
    let _e1253 = rgb;
    let _e1254 = noise;
    let _e1262 = over;
    let _e1264 = (((_e1246 * _e1247) * (1f - _e1250)) + (clamp((_e1253 + vec3(_e1254)), vec3(0f), vec3(1f)) * _e1262));
    let _e1267 = own;
    let _e1270 = over;
    outColor = vec4<f32>(_e1264.x, _e1264.y, _e1264.z, (1f - ((1f - _e1267) * (1f - _e1270))));
    return;
}

@fragment
fn main(@builtin(position) gl_FragCoord: vec4<f32>) -> FragmentOutput {
    gl_FragCoord_1 = gl_FragCoord;
    main_1();
    let _e28 = outColor;
    return FragmentOutput(_e28);
}
