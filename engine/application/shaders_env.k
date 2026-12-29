// Voyager First-Principles Atmosphere, Real GPU-Baked IBL (BRDF LUT + Env/Irradiance/PMREM Cubemaps),
// and 3D Froxel Volumetric Fog & Crepuscular God-Ray Compute Shaders.
namespace shaders_env;

let FULLSCREEN_VS = """
    layout(location = 0) out vec2 v_uv;
    void main() {
        vec2 p = vec2((gl_VertexIndex == 1) ? 3.0 : -1.0,
                      (gl_VertexIndex == 2) ? 3.0 : -1.0);
        v_uv = vec2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
        gl_Position = vec4(p, 0.0, 1.0);
    }
""";

// --- 1. Split-Sum GGX BRDF Integration LUT (256x256 RG16F, computed once at init) ---
// Stores (A, B) where specular F_scale = F0 * A + B, enabling exact Kulla-Conty multi-scattering!
let BRDF_LUT_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_lut;

    const float PI = 3.14159265;

    float radical_inv(uint bits) {
        bits = (bits << 16u) | (bits >> 16u);
        bits = ((bits & 0x55555555u) << 1u) | ((bits & 0xAAAAAAAAu) >> 1u);
        bits = ((bits & 0x33333333u) << 2u) | ((bits & 0xCCCCCCCCu) >> 2u);
        bits = ((bits & 0x0F0F0F0Fu) << 4u) | ((bits & 0xF0F0F0F0u) >> 4u);
        bits = ((bits & 0x00FF00FFu) << 8u) | ((bits & 0xFF00FF00u) >> 8u);
        return float(bits) * 2.3283064365386963e-10;
    }

    vec2 hammersley(uint i, uint N) {
        return vec2(float(i) / float(N), radical_inv(i));
    }

    vec3 importance_ggx(vec2 Xi, float rough) {
        float a = rough * rough;
        float phi = 2.0 * PI * Xi.x;
        float cos_t = sqrt((1.0 - Xi.y) / max(1.0 + (a * a - 1.0) * Xi.y, 0.0001));
        float sin_t = sqrt(max(0.0, 1.0 - cos_t * cos_t));
        return vec3(cos(phi) * sin_t, sin(phi) * sin_t, cos_t);
    }

    float g_schlick_ibl(float NdotV, float rough) {
        float a = rough;
        float k = (a * a) * 0.5;
        return NdotV / max(NdotV * (1.0 - k) + k, 0.0001);
    }

    void main() {
        float NdotV = max(v_uv.x, 0.002);
        float rough = max(v_uv.y, 0.02);
        vec3 V = vec3(sqrt(max(0.0, 1.0 - NdotV * NdotV)), 0.0, NdotV);
        float A = 0.0;
        float B = 0.0;
        const uint SAMPLES = 128u;
        for (uint i = 0u; i < SAMPLES; i++) {
            vec2 Xi = hammersley(i, SAMPLES);
            vec3 H = importance_ggx(Xi, rough);
            vec3 L = normalize(2.0 * dot(V, H) * H - V);
            float NdotL = max(L.z, 0.0);
            float NdotH = max(H.z, 0.0);
            float VdotH = max(dot(V, H), 0.0);
            if (NdotL > 0.0) {
                float G = g_schlick_ibl(NdotV, rough) * g_schlick_ibl(NdotL, rough);
                float G_vis = (G * VdotH) / max(NdotH * NdotV, 0.0001);
                float Fc = pow(1.0 - VdotH, 5.0);
                A += (1.0 - Fc) * G_vis;
                B += Fc * G_vis;
            }
        }
        out_lut = vec4(A / float(SAMPLES), B / float(SAMPLES), 0.0, 1.0);
    }
""";

// --- 2. Shared Physical Rayleigh + Mie + Ozone Atmosphere + Raymarched Volumetric Clouds ---
// Reference for cross-driver tests. Take the upper 24 bits so both the
// integer and its [0,1) binary fraction are exactly representable in f32.
fn sky_mantissa(word: i64) -> i64
    requires word >= 0 && word <= 4294967295
    ensures result >= 0 && result < 16777216
    ensures result * 256 <= word && word < (result + 1) * 256
{
    return word / 256;
}

fn lattice_value(x: i32, y: i32, seed: u32) -> f32 {
    var v: u32 = ((x as u32) * 1597334677) ^ ((y as u32) * 3812015801);
    v ^= seed;
    v = (v ^ (v >> 16)) * 2246822519;
    v = (v ^ (v >> 13)) * 3266489917;
    v ^= v >> 16;
    return (sky_mantissa(v) as f32) / 16777216.0;
}

fn sky_cell(x: i32, y: i32, secondary: bool) -> f32 {
    return lattice_value(x, y, if secondary { 2246822519 } else { 2654435769 });
}

let LATTICE_LIB = """

    // Mix signed lattice coordinates as wrapping u32. A float hash with
    // fract(dot(...)) amplifies contraction differences into different clouds.
    float lattice_value(ivec2 cell, uint seed) {
        uvec2 p = uvec2(cell);
        uint v = (p.x * 1597334677u) ^ (p.y * 3812015801u) ^ seed;
        v = (v ^ (v >> 16u)) * 2246822519u;
        v = (v ^ (v >> 13u)) * 3266489917u;
        v ^= v >> 16u;
        return float(v >> 8u) * (1.0 / 16777216.0);
    }

""";

let ATMOSPHERE_LIB = """
    const float PI_ATM = 3.14159265;

    float atm_hash21(vec2 p) {
        return lattice_value(ivec2(p), 2654435769u);
    }

    float atm_noise2(vec2 p) {
        vec2 i = floor(p);
        vec2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(atm_hash21(i), atm_hash21(i + vec2(1.0, 0.0)), f.x),
                   mix(atm_hash21(i + vec2(0.0, 1.0)), atm_hash21(i + vec2(1.0, 1.0)), f.x), f.y);
    }

    float atm_fbm(vec2 p) {
        float v = 0.0;
        float a = 0.5;
        mat2 rot = mat2(0.80, -0.60, 0.60, 0.80);
        for (int i = 0; i < 5; i++) {
            v += a * atm_noise2(p);
            p = rot * p * 2.04 + vec2(17.1, 31.7);
            a *= 0.5;
        }
        return v;
    }

    float atm_worley(vec2 p) {
        vec2 i = floor(p);
        vec2 f = fract(p);
        float md = 1.0;
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                vec2 g = vec2(float(dx), float(dy));
                vec2 o = vec2(atm_hash21(i + g), lattice_value(ivec2(i + g), 2246822519u));
                vec2 r = g + o - f;
                md = min(md, dot(r, r));
            }
        }
        return 1.0 - sqrt(clamp(md, 0.0, 1.0));
    }

    float hg_phase(float mu, float g) {
        float g2 = g * g;
        return (1.0 - g2) / (4.0 * PI_ATM * pow(max(1.0 + g2 - 2.0 * g * mu, 0.001), 1.5));
    }

    // Physical multi-scattering Rayleigh + Mie + Ozone sky radiance + 12-step jittered volumetric clouds.
    // weather: 0=Golden, 1=Storm, 2=Dusk, 3=WetForest, 4=SunnyTown, 5=Studio
    vec3 eval_physical_sky(vec3 rd, vec3 L, float t, int weather, float cloud_cov, bool include_mountains, bool include_sun_disk, float cloud_jitter) {
        if (weather == 5) {
            // Clean architectural / product studio cyclorama with soft overhead softboxes!
            float ey = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
            vec3 studio = mix(vec3(0.08, 0.09, 0.11), vec3(0.32, 0.35, 0.40), smoothstep(0.35, 0.72, ey));
            float key_box = smoothstep(0.65, 0.85, dot(rd, normalize(vec3(0.6, 0.7, 0.35))));
            float rim_box = smoothstep(0.70, 0.90, dot(rd, normalize(vec3(-0.7, 0.5, -0.45))));
            studio += vec3(3.2, 3.0, 2.8) * key_box + vec3(1.6, 2.0, 2.6) * rim_box;
            return studio;
        }

        float mu = dot(rd, L);
        float sun_y = clamp(L.y, 0.04, 1.0);
        float golden = clamp(1.0 - (sun_y - 0.12) * 1.65, 0.0, 1.0);
        float twilight = clamp(1.0 - sun_y * 4.5, 0.0, 1.0);

        // Optical airmass approximation along view ray (Kasten-Young inspired)
        float vy = max(rd.y, 0.0);
        float airmass = 1.0 / (vy + 0.14 * pow(vy + 0.06, -1.25) * 0.14 + 0.06);
        float sun_airmass = 1.0 / (sun_y + 0.09);

        // Wavelength-dependent Rayleigh + Ozone + Mie extinction calibrated for AgX dynamic range!
        vec3 beta_r = vec3(5.8e-3, 13.5e-3, 33.1e-3);
        vec3 beta_o = vec3(2.0e-3, 1.8e-3, 0.12e-3);
        vec3 beta_m = vec3(4.5e-3);
        float mie_mult = (weather == 1) ? 2.4 : ((weather == 3) ? 1.5 : ((weather == 4) ? 0.75 : 1.1));

        vec3 sun_trans = exp(-(beta_r * 1.1 + beta_o * 1.4 + beta_m * mie_mult) * sun_airmass * 10.0);
        float r_phase = 0.75 * (1.0 + mu * mu);
        float m_phase = min(0.72 * hg_phase(mu, 0.72) + 0.28 * hg_phase(mu, -0.22), 2.2);

        vec3 zenith_col = mix(vec3(0.06, 0.20, 0.62), vec3(0.045, 0.13, 0.38), golden);
        zenith_col = mix(zenith_col, vec3(0.025, 0.045, 0.14), twilight);
        vec3 horizon_col = mix(vec3(0.42, 0.60, 0.84), vec3(0.86, 0.48, 0.26), golden);
        horizon_col = mix(horizon_col, vec3(0.68, 0.26, 0.20), twilight * 0.75);

        vec3 sky = mix(horizon_col, zenith_col, pow(clamp(vy, 0.0, 1.0), 0.42));
        sky *= (0.78 + 0.22 * r_phase);

        // Forward Mie solar aureole & crisp limb-darkened sun disc (keeps sky rich, NEVER blows out clouds!)
        float sun_vis = (weather == 1) ? 0.12 : ((weather == 3) ? 0.72 : 1.0);
        vec3 sun_radiance = mix(vec3(1.05, 0.98, 0.88), vec3(1.35, 0.70, 0.32), golden) * (0.55 + 0.45 * sun_trans);
        if (weather == 2) sun_radiance = vec3(1.45, 0.44, 0.16);
        sky += sun_radiance * m_phase * (0.20 + 0.26 * golden) * sun_vis;
        sky += sun_radiance * pow(max(mu, 0.0), 128.0) * 0.85 * sun_vis;

        if (weather == 1) {
            vec3 st_z = vec3(0.06, 0.09, 0.14);
            vec3 st_h = vec3(0.22, 0.28, 0.35);
            sky = mix(st_h, st_z, pow(vy, 0.48));
        } else if (weather == 2) {
            vec3 dk_z = vec3(0.022, 0.040, 0.12);
            vec3 dk_h = vec3(0.64, 0.24, 0.16);
            sky = mix(sky * 0.50, mix(dk_h, dk_z, pow(vy, 0.38)), 0.65);
        } else if (weather == 3) {
            // Wet Alpine Forest: moody Pacific Northwest post-rain golden-silver cloud break (rich directional contrast!)
            vec3 wf_z = vec3(0.045, 0.11, 0.24);
            vec3 wf_h = mix(vec3(0.24, 0.34, 0.44), vec3(0.95, 0.64, 0.36), pow(max(mu, 0.0), 2.4) * 0.72);
            sky = mix(wf_h, wf_z, pow(vy, 0.42)) + sun_radiance * m_phase * 0.32;
        } else if (weather == 4) {
            // Sunny Mediterranean / Tuscan Town: crisp vivid cobalt-azure Riviera afternoon sky!
            vec3 tn_z = vec3(0.025, 0.16, 0.80);
            vec3 tn_h = vec3(0.16, 0.46, 0.90);
            sky = mix(tn_h, tn_z, pow(vy, 0.40)) + sun_radiance * m_phase * 0.09;
        }

        if (include_sun_disk && mu > 0.9988) {
            float disk = smoothstep(0.9990, 0.9997, mu);
            sky += sun_radiance * 18.0 * disk * sun_vis;
        }

        // 18-step IGN-Jittered Worley-Eroded Volumetric Cumulus Clouds + High-Altitude Cirrus Wisps!
        if (rd.y > 0.012 && cloud_cov > 0.02) {
            float wind_s = (weather == 1) ? 0.028 : 0.010;
            float cov = clamp(cloud_cov + ((weather == 1) ? 0.30 : 0.0), 0.08, 0.92);
            float thresh = mix(0.60, 0.28, cov);
            vec3 cloud_acc = vec3(0.0);
            float trans = 1.0;
            float hg = min(0.70 * hg_phase(mu, 0.72) + 0.30 * hg_phase(mu, -0.22), 1.85);
            vec3 c_dark = (weather == 1) ? vec3(0.09, 0.12, 0.16)
                        : (weather == 2) ? vec3(0.06, 0.05, 0.13)
                        : (weather == 3) ? vec3(0.16, 0.22, 0.30)
                        : mix(vec3(0.28, 0.38, 0.56), vec3(0.28, 0.26, 0.38), golden);
            vec3 c_lit  = (weather == 1) ? vec3(0.42, 0.48, 0.56)
                        : (weather == 2) ? vec3(1.15, 0.44, 0.22)
                        : (weather == 3) ? vec3(0.96, 0.88, 0.78)
                        : mix(vec3(1.24, 1.20, 1.12), vec3(1.46, 0.96, 0.62), golden);

            // Real 3D-sculpted flat-base billowy cumulus clouds (compact slab thickness + 3D altitude phase shift -> ZERO vertical streaking!)
            float proj_y = max(rd.y, 0.0) + 0.24;
            for (int step_i = 0; step_i < 16; step_i++) {
                float h_frac = (float(step_i) + cloud_jitter) / 16.0;
                float alt = 1.0 + h_frac * 0.14;
                vec2 p = rd.xz / proj_y * (1.22 * alt) + vec2(t * wind_s, t * wind_s * 0.38);
                vec2 p3 = p + vec2(h_frac * 0.32, -h_frac * 0.22);
                float base_n = atm_fbm(p * 0.95);
                float billow = atm_worley(p3 * 2.15 + vec2(3.7, -5.1));
                float fine_e = atm_worley(p3 * 4.6 - vec2(2.1, 4.3));
                // Flat cumulus bottom condensing into rounded puffy cauliflower dome top!
                float h_env = smoothstep(0.0, 0.14, h_frac) * (1.0 - smoothstep(0.45, 1.0, h_frac));
                float raw_d = base_n * 0.62 + billow * 0.34 + fine_e * 0.12 - h_frac * 0.22;
                float dens = smoothstep(thresh, thresh + 0.14, raw_d) * h_env;
                if (dens > 0.002) {
                    vec2 l_step = L.xz / (max(L.y, 0.22) + 0.28);
                    vec2 sp1 = p + l_step * (0.08 + h_frac * 0.05);
                    vec2 sp2 = p + l_step * (0.20 + h_frac * 0.10);
                    float sd1 = smoothstep(thresh, thresh + 0.15, atm_fbm(sp1 * 0.95) * 0.64 + atm_worley(sp1 * 2.15) * 0.36);
                    float sd2 = smoothstep(thresh, thresh + 0.15, atm_fbm(sp2 * 0.95) * 0.64 + atm_worley(sp2 * 2.15) * 0.36);
                    float opt_d = sd1 * 1.7 + sd2 * 1.5;
                    float beer = exp(-opt_d * 1.15) + 0.34 * exp(-opt_d * 0.35);
                    float powder = 1.0 - exp(-dens * 4.5);
                    float light_e = mix(beer, beer * (0.36 + 0.64 * powder), 0.55) * (0.24 + 0.76 * pow(h_frac, 0.80));
                    vec3 col = mix(c_dark, c_lit, clamp(light_e, 0.0, 1.0));
                    col += sun_radiance * hg * exp(-opt_d * 0.80) * 0.52 * sun_vis;
                    float alpha = 1.0 - exp(-dens * 0.72);
                    cloud_acc += col * alpha * trans;
                    trans *= (1.0 - alpha);
                    if (trans < 0.02) break;
                }
            }
            // High-altitude wispy cirrus veil for sunny/golden skies
            if (weather == 4 || weather == 0) {
                vec2 cp = rd.xz / (max(rd.y, 0.0) + 0.34) * 2.4 + vec2(t * 0.004, 0.0);
                float cir = smoothstep(0.60, 0.86, atm_fbm(vec2(cp.x * 0.65, cp.y * 2.2))) * 0.18;
                cloud_acc += c_lit * cir * trans * smoothstep(0.10, 0.38, rd.y);
            }
            float hor_fade = smoothstep(0.012, 0.12, rd.y);
            sky = mix(sky, cloud_acc + sky * trans, hor_fade);
        }

        // Distant atmospheric mountain / 3-layer sunlit Tuscan hillside panorama (olive groves, sunlit ridges & azure Apennine haze!)
        if (include_mountains) {
            float az = atan(rd.z, rd.x);
            float ridge_f = 1.0 - abs(atm_fbm(vec2(az * 3.0 + 1.1, 0.7)) * 2.0 - 1.0);
            float far_peak  = (weather == 4)
                            ? (0.145 + ridge_f * 0.085 + atm_fbm(vec2(az * 5.2, 1.8)) * 0.022)
                            : (0.048 + ridge_f * 0.088 + atm_fbm(vec2(az * 6.2, 1.8)) * 0.028);
            float mid_hill  = (weather == 4)
                            ? (0.095 + atm_fbm(vec2(az * 3.8 + 2.1, 1.4)) * 0.068)
                            : -1.0;
            float near_hill = (weather == 4)
                            ? (0.052 + atm_fbm(vec2(az * 5.2 - 3.7, 2.4)) * 0.054)
                            : (0.022 + atm_fbm(vec2(az * 5.6 - 3.7, 2.4)) * 0.048);
            vec3 aerial_hor = mix(horizon_col, vec3(0.28, 0.38, 0.52), 0.35);
            if (weather == 1) aerial_hor = vec3(0.22, 0.28, 0.35);
            else if (weather == 2) aerial_hor = vec3(0.32, 0.16, 0.20);
            else if (weather == 3) aerial_hor = vec3(0.28, 0.36, 0.42);
            else if (weather == 4) aerial_hor = vec3(0.40, 0.60, 0.86);

            if (rd.y < far_peak) {
                float ridge = atm_fbm(vec2(az * 18.0, rd.y * 52.0));
                if (weather == 4) {
                    // Warm sunlit Chianti distant Apennine ridges (rich golden-olive contrast, zero washed-out grey bands!)
                    vec3 tuscan_far = mix(vec3(0.14, 0.24, 0.14), vec3(0.48, 0.42, 0.24), ridge);
                    vec3 warm_haze = mix(aerial_hor, vec3(0.82, 0.80, 0.74), 0.44);
                    vec3 peak_col = mix(tuscan_far, warm_haze * 0.84, 0.36);
                    sky = mix(sky, peak_col, 1.0 - smoothstep(far_peak - 0.0028, far_peak, rd.y));
                } else {
                    float snow = smoothstep(0.088, 0.128, rd.y + (ridge - 0.5) * 0.022);
                    vec3 rock_col = mix(vec3(0.08, 0.12, 0.20), vec3(0.18, 0.21, 0.28), ridge);
                    vec3 peak_col = mix(rock_col, vec3(0.86, 0.84, 0.82), snow * 0.55);
                    peak_col = mix(peak_col, aerial_hor * 0.72, 0.58);
                    sky = mix(sky, peak_col, 1.0 - smoothstep(far_peak - 0.0022, far_peak, rd.y));
                }
            }
            if (weather == 4 && rd.y < mid_hill) {
                float slope_t = atm_fbm(vec2(az * 26.0 + 4.1, rd.y * 64.0));
                float vine_row = 0.5 + 0.5 * sin(az * 84.0 + rd.y * 145.0);
                // Sunlit rolling Chianti olive & golden wheat hills with crisp ridge cypress silhouettes!
                float cyp_sp = smoothstep(0.74, 0.92, atm_fbm(vec2(az * 68.0, 2.3))) * smoothstep(mid_hill - 0.014, mid_hill - 0.002, rd.y);
                vec3 mid_c = mix(vec3(0.11, 0.22, 0.08), vec3(0.46, 0.39, 0.19), slope_t * 0.65 + vine_row * 0.35);
                mid_c = mix(mid_c, vec3(0.045, 0.095, 0.042), cyp_sp * 0.78);
                mid_c = mix(mid_c, mix(aerial_hor, vec3(0.76, 0.78, 0.80), 0.30) * 0.82, 0.34);
                sky = mix(sky, mid_c, 1.0 - smoothstep(mid_hill - 0.0024, mid_hill, rd.y));
            }
            if (rd.y < near_hill) {
                float tree_tex = atm_fbm(vec2(az * 34.0, rd.y * 78.0));
                float vine_s = 0.5 + 0.5 * sin(az * 96.0 + rd.y * 190.0);
                float cyp_n = smoothstep(0.70, 0.90, atm_fbm(vec2(az * 82.0 + 1.4, rd.y * 12.0)));
                vec3 tuscan_near = mix(vec3(0.08, 0.19, 0.06), vec3(0.42, 0.36, 0.16), tree_tex * 0.65 + vine_s * 0.35);
                tuscan_near = mix(tuscan_near, vec3(0.038, 0.092, 0.038), cyp_n * 0.72);
                vec3 near_col = (weather == 4)
                              ? tuscan_near
                              : mix(vec3(0.04, 0.08, 0.07), vec3(0.10, 0.13, 0.09), tree_tex);
                vec3 flank_n = normalize(vec3(-cos(az), 0.42, -sin(az)));
                near_col += sun_radiance * 0.28 * max(dot(flank_n, L), 0.0) * sun_vis;
                near_col = mix(near_col, aerial_hor * 0.66, 0.18);
                sky = mix(sky, near_col, 1.0 - smoothstep(near_hill - 0.002, near_hill, rd.y));
            }
        }
        if (rd.y < 0.0) {
            // Realistic sunlit warm Tuscan valley / meadow below horizon (seamless sunlit olive/vineyard vista through hilltop arches!)
            float az_g = atan(rd.z, rd.x);
            float val_f = atm_fbm(vec2(az_g * 18.0, -rd.y * 28.0));
            float val_r = 0.5 + 0.5 * sin(az_g * 74.0 - rd.y * 140.0);
            vec3 tuscan_val = mix(vec3(0.10, 0.21, 0.07), vec3(0.44, 0.37, 0.17), val_f * 0.68 + val_r * 0.32);
            vec3 gnd = (weather == 2) ? vec3(0.05, 0.045, 0.07)
                     : (weather == 1) ? vec3(0.11, 0.13, 0.15)
                     : (weather == 3) ? vec3(0.14, 0.19, 0.11)
                     : (weather == 4) ? tuscan_val
                     : vec3(0.24, 0.21, 0.16);
            sky = mix(sky, gnd, smoothstep(0.0, (weather == 4) ? 0.14 : 0.08, -rd.y));
        }
        return sky;
    }
""";

// --- 3. Main Pass Sky Dome Shader (writes all 4 MRT targets cleanly!) ---
let SKY_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_hdr;
    layout(location = 1) out vec4 out_norm_rough;
    layout(location = 2) out vec4 out_albedo_metal;
    layout(location = 3) out vec4 out_vel_extra;
    layout(set = 3, binding = 0) uniform Sky {
        vec4 cam_fwd;   // xyz: fwd, w: tan_half_fov
        vec4 cam_right; // xyz: right, w: aspect
        vec4 cam_up;    // xyz: up, w: time_sec
        vec4 sun_dir;   // xyz: sun, w: debug_mode
        vec4 eye_pos;   // xyz: eye, w: weather
        vec4 atm_extra; // x: cloud_cov, y: mountains_flag, z: sun_intensity, w: aurora_strength (Wave 19 AE1)
    };

    float sky_hash3(vec3 p) {
        p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3));
        p *= 17.0;
        return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
    }

    void main() {
        out_norm_rough = vec4(0.0, 1.0, 0.0, 1.0);
        out_albedo_metal = vec4(0.0, 0.0, 0.0, 0.0);
        out_vel_extra = vec4(0.0, 0.0, 0.0, 1.0);
        int dbg = int(sun_dir.w + 0.5);
        if (dbg != 0 && dbg != 9 && dbg != 10) {
            out_hdr = vec4(0.08, 0.09, 0.11, 1.0);
            return;
        }
        vec2 ndc = vec2(v_uv.x * 2.0 - 1.0, 1.0 - v_uv.y * 2.0);
        vec3 rd = normalize(cam_fwd.xyz
                          + cam_right.xyz * (ndc.x * cam_right.w * cam_fwd.w)
                          + cam_up.xyz    * (ndc.y * cam_fwd.w));
        vec3 L = normalize(sun_dir.xyz);
        int weather = int(eye_pos.w + 0.5);
        float cj = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
        vec3 sky = eval_physical_sky(rd, L, cam_up.w, weather, atm_extra.x, atm_extra.y > 0.5, true, cj);
        // Wave 19 AE1: Zero-handle, zero-byte Celestial Night Sky (3D Starfield + Moon Disc + Dual-Band Aurora)
        if (atm_extra.w > 0.001 && rd.y > 0.005) {
            float aur_s = atm_extra.w;
            float t_a = cam_up.w;
            // Crisp 3D spherical starfield
            vec3 scell = floor(rd * 160.0);
            float sh = sky_hash3(scell);
            float star = step(0.992, sh) * (0.6 + 0.4 * sin(t_a * 2.5 + sh * 40.0)) * smoothstep(0.02, 0.25, rd.y);
            sky += vec3(0.85, 0.92, 1.0) * star * 1.4 * aur_s;
            // Physical anti-sun lunar disc & atmospheric halo
            vec3 moon_d = normalize(vec3(-L.x * 0.6, max(0.32, abs(L.y) * 0.55 + 0.25), -L.z * 0.6));
            float md = dot(rd, moon_d);
            float m_disc = smoothstep(0.9985, 0.9993, md);
            float m_halo = pow(max(md, 0.0), 48.0) * 0.28;
            sky += vec3(0.82, 0.88, 1.0) * (m_disc * 3.2 + m_halo) * aur_s;
            // Multi-layer undulating Aurora Borealis curtains (557.7nm green -> 630.0nm violet)
            vec2 ap = rd.xz / max(rd.y + 0.14, 0.14);
            float w1 = sin(ap.x * 2.1 + t_a * 0.45 + sin(ap.y * 1.7 - t_a * 0.3));
            float w2 = cos(ap.y * 2.4 - t_a * 0.35 + sin(ap.x * 1.5 + t_a * 0.25));
            float curtain = pow(clamp(0.5 + 0.5 * w1 * w2, 0.0, 1.0), 1.6) * smoothstep(0.005, 0.10, rd.y) * (1.0 - smoothstep(0.65, 0.98, rd.y));
            vec3 aur_col = mix(vec3(0.10, 2.40, 0.85), vec3(1.10, 0.28, 1.80), clamp(rd.y * 1.8, 0.0, 1.0));
            sky += aur_col * curtain * 2.2 * aur_s;
        }
        out_hdr = vec4(sky * max(atm_extra.z, 0.25), 1.0);
    }
""";

// --- 4. Environment Cubemap Face Baker (renders real sky+clouds+ground into 6 faces!) ---
let SKY_CUBE_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_cube;
    layout(set = 3, binding = 0) uniform CubeBake {
        vec4 sun_dir;   // xyz: sun, w: face_index (0..5)
        vec4 env_info;  // x: weather, y: cloud_cov, z: roughness/mip, w: time_sec
    };

    vec3 cube_dir(int face, vec2 uv) {
        vec2 p = uv * 2.0 - 1.0;
        if (face == 0) return normalize(vec3( 1.0, -p.y, -p.x)); // +X
        if (face == 1) return normalize(vec3(-1.0, -p.y,  p.x)); // -X
        if (face == 2) return normalize(vec3( p.x,  1.0,  p.y)); // +Y
        if (face == 3) return normalize(vec3( p.x, -1.0, -p.y)); // -Y
        if (face == 4) return normalize(vec3( p.x, -p.y,  1.0)); // +Z
        return normalize(vec3(-p.x, -p.y, -1.0));                // -Z
    }

    void main() {
        int face = int(sun_dir.w + 0.5);
        vec3 rd = cube_dir(face, v_uv);
        vec3 L = normalize(sun_dir.xyz);
        int weather = int(env_info.x + 0.5);
        vec3 c = eval_physical_sky(rd, L, env_info.w, weather, env_info.y, true, true, 0.5);
        if (weather == 3) {
            // Balanced Pacific Northwest Misty Forest Reflection Probe: soft overcast sky + organic distant treeline (ZERO 100:1 knife-edge cliff or nuclear white corridor!)
            if (rd.y < 0.0) {
                vec3 wet_gnd = mix(vec3(0.022, 0.028, 0.024), vec3(0.012, 0.016, 0.015), smoothstep(0.0, 0.25, -rd.y));
                c = mix(c, wet_gnd, smoothstep(0.0, 0.06, -rd.y));
            } else {
                float az = atan(rd.z, rd.x);
                float cloud_hi = smoothstep(0.32, 0.72, atm_fbm(rd.xz / (rd.y + 0.45) * 1.6 + vec2(0.8, -1.2)));
                // True physical HDR misty forest sky radiance (1.6..3.4 linear) contrasting against dark 0.02..0.06 captured 3D spruce crowns!
                vec3 hdr_sky = c * 1.45 + mix(vec3(0.45, 0.65, 0.85), vec3(2.25, 2.55, 2.85), cloud_hi) * smoothstep(0.10, 0.58, rd.y);
                // Soft organic distant spruce skyline hugging lower horizon behind captured near 3D trees
                float side_f = smoothstep(0.18, 0.88, abs(rd.x));
                float bough_j = atm_fbm(vec2(az * 14.0, rd.y * 6.0)) * 0.14 + atm_noise2(vec2(az * 36.0, rd.y * 16.0)) * 0.06;
                float canopy_edge = 0.08 + side_f * 0.34 + (bough_j - 0.08) * 0.65;
                float in_tree = 1.0 - smoothstep(canopy_edge - 0.12, canopy_edge + 0.14, rd.y);
                float leaf_var = atm_fbm(vec2(az * 24.0, rd.y * 28.0));
                vec3 pine_wall = mix(vec3(0.010, 0.028, 0.018), vec3(0.032, 0.068, 0.040), leaf_var);
                c = mix(hdr_sky, pine_wall, in_tree * 0.88);
            }
        }
        // Clamp extreme solar disk peak slightly for smooth artifact-free PMREM convolution
        c = min(c, vec3(24.0));
        out_cube = vec4(c, 1.0);
    }
""";

// --- 5. Diffuse Irradiance Cubemap Convolution (32x32x6 RGBA16F) ---
let IRRADIANCE_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_irr;
    layout(set = 2, binding = 0) uniform samplerCube env_cube;
    layout(set = 3, binding = 0) uniform CubeBake {
        vec4 sun_dir;  // w: face_index
        vec4 env_info;
    };

    const float PI = 3.14159265;

    vec3 cube_dir(int face, vec2 uv) {
        vec2 p = uv * 2.0 - 1.0;
        if (face == 0) return normalize(vec3( 1.0, -p.y, -p.x));
        if (face == 1) return normalize(vec3(-1.0, -p.y,  p.x));
        if (face == 2) return normalize(vec3( p.x,  1.0,  p.y));
        if (face == 3) return normalize(vec3( p.x, -1.0, -p.y));
        if (face == 4) return normalize(vec3( p.x, -p.y,  1.0));
        return normalize(vec3(-p.x, -p.y, -1.0));
    }

    void main() {
        vec3 N = cube_dir(int(sun_dir.w + 0.5), v_uv);
        vec3 up = (abs(N.y) < 0.99) ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
        vec3 right = normalize(cross(up, N));
        up = cross(N, right);

        // Uniform angular cells over the full hemisphere. Floating loop
        // endpoints can change the number of rings across shader compilers.
        // The lighting pass expects diffuse irradiance divided by pi, so
        // normalize the discrete cosine integral by its actual weight.
        const int RINGS = 8;
        const int SECTORS = 20;
        // Sum differences from a real tap. Factoring out constant radiance
        // keeps it exact even when the backend uses an approximate reciprocal.
        vec3 reference = vec3(0.0);
        vec3 irr = vec3(0.0);
        float weight_sum = 0.0;
        for (int ring = 0; ring < RINGS; ++ring) {
            float theta = (float(ring) + 0.5) * (0.5 * PI / float(RINGS));
            float st = sin(theta), ct = cos(theta);
            float weight = st * ct;
            for (int sector = 0; sector < SECTORS; ++sector) {
                float phi = (float(sector) + 0.5) * (2.0 * PI / float(SECTORS));
                vec3 sv = (cos(phi) * right + sin(phi) * up) * st + ct * N;
                vec3 radiance = textureLod(env_cube, sv, 2.0).rgb;
                if (ring == 0 && sector == 0) reference = radiance;
                irr += (radiance - reference) * weight;
                weight_sum += weight;
            }
        }
        out_irr = vec4(max(reference + irr / weight_sum, vec3(0.0)), 1.0);
    }
""";

// --- 6. PMREM GGX Specular Prefilter Cubemap (128x128x6, 5 mip levels for roughness 0..1) ---
let PMREM_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_pref;
    layout(set = 2, binding = 0) uniform samplerCube env_cube;
    layout(set = 3, binding = 0) uniform CubeBake {
        vec4 sun_dir;  // w: face_index
        vec4 env_info; // z: roughness
    };

    const float PI = 3.14159265;

    vec3 cube_dir(int face, vec2 uv) {
        vec2 p = uv * 2.0 - 1.0;
        if (face == 0) return normalize(vec3( 1.0, -p.y, -p.x));
        if (face == 1) return normalize(vec3(-1.0, -p.y,  p.x));
        if (face == 2) return normalize(vec3( p.x,  1.0,  p.y));
        if (face == 3) return normalize(vec3( p.x, -1.0, -p.y));
        if (face == 4) return normalize(vec3( p.x, -p.y,  1.0));
        return normalize(vec3(-p.x, -p.y, -1.0));
    }

    float radical_inv(uint bits) {
        bits = (bits << 16u) | (bits >> 16u);
        bits = ((bits & 0x55555555u) << 1u) | ((bits & 0xAAAAAAAAu) >> 1u);
        bits = ((bits & 0x33333333u) << 2u) | ((bits & 0xCCCCCCCCu) >> 2u);
        bits = ((bits & 0x0F0F0F0Fu) << 4u) | ((bits & 0xF0F0F0F0u) >> 4u);
        bits = ((bits & 0x00FF00FFu) << 8u) | ((bits & 0xFF00FF00u) >> 8u);
        return float(bits) * 2.3283064365386963e-10;
    }

    vec3 importance_ggx(vec2 Xi, vec3 N, float rough) {
        float a = rough * rough;
        float phi = 2.0 * PI * Xi.x;
        float cos_t = sqrt((1.0 - Xi.y) / max(1.0 + (a * a - 1.0) * Xi.y, 0.0001));
        float sin_t = sqrt(max(0.0, 1.0 - cos_t * cos_t));
        vec3 H = vec3(cos(phi) * sin_t, sin(phi) * sin_t, cos_t);
        vec3 up = (abs(N.y) < 0.99) ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
        vec3 tan_x = normalize(cross(up, N));
        vec3 tan_y = cross(N, tan_x);
        return normalize(tan_x * H.x + tan_y * H.y + N * H.z);
    }

    void main() {
        vec3 N = cube_dir(int(sun_dir.w + 0.5), v_uv);
        vec3 R = N;
        vec3 V = R;
        float rough = clamp(env_info.z, 0.0, 1.0);
        if (rough < 0.02) {
            out_pref = vec4(textureLod(env_cube, R, 0.0).rgb, 1.0);
            return;
        }
        vec3 pref = vec3(0.0);
        float total_w = 0.0;
        const uint SAMPLES = 64u;
        float a = rough * rough;
        float a2 = a * a;
        for (uint i = 0u; i < SAMPLES; i++) {
            vec2 Xi = vec2(float(i) / float(SAMPLES), radical_inv(i));
            vec3 H = importance_ggx(Xi, N, rough);
            vec3 L = normalize(2.0 * dot(V, H) * H - V);
            float NdotL = max(dot(N, L), 0.0);
            if (NdotL > 0.0) {
                float NdotH = max(dot(N, H), 0.0);
                float denom = NdotH * NdotH * (a2 - 1.0) + 1.0;
                float D = a2 / max(PI * denom * denom, 0.0001);
                float pdf = max(D * 0.25, 0.0001);
                float sa_texel = 4.0 * PI / (6.0 * 128.0 * 128.0);
                float sa_sample = 1.0 / (float(SAMPLES) * pdf + 0.0001);
                float mip = clamp(0.5 * log2(sa_sample / sa_texel), 0.0, 5.0);
                pref += textureLod(env_cube, L, mip).rgb * NdotL;
                total_w += NdotL;
            }
        }
        out_pref = vec4(pref / max(total_w, 0.001), 1.0);
    }
""";

// --- 7. 3D Froxel Volumetric Fog & True 3D God-Rays (2 Compute Shaders on 8x6 Slice-Atlas image2D!) ---
// Grid: 96 x 54 x 48 exponential depth froxels packed into a 768 x 324 (8x6 tiles) RGBA16F 2D volume atlas.
let FROXEL_INJECT_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 4) in;

    layout(set = 0, binding = 0) uniform sampler2D csm_c0;
    layout(set = 0, binding = 1) uniform sampler2D csm_c1;
    layout(set = 0, binding = 2) uniform sampler2D csm_c2;
    layout(set = 0, binding = 3) uniform sampler2D spot_shadow;
    layout(set = 0, binding = 4) uniform samplerCube irrad_cube;
    layout(set = 0, binding = 5) uniform sampler2D prev_scatter;
    layout(set = 0, binding = 6) readonly buffer LightList {
        vec4 light_data[];
    };

    layout(set = 1, binding = 0, rgba16f) uniform writeonly image2D out_scatter;

    layout(set = 2, binding = 0) uniform FroxelUBO {
        mat4 light_vp0;
        mat4 light_vp1;
        mat4 light_vp2;
        mat4 spot_vp;
        mat4 prev_vp;
        vec4 cam_fwd;    // xyz: fwd, w: tan_half_fov
        vec4 cam_right;  // xyz: right, w: aspect
        vec4 cam_up;     // xyz: up, w: time_sec
        vec4 eye_pos;    // xyz: eye, w: near_z (0.25)
        vec4 sun_dir;    // xyz: sun, w: far_z (160.0)
        vec4 fog_params; // x: base_dens, y: height_falloff, z: vol_strength, w: weather
        vec4 light_info; // x: light_count, y: spot_shadow_idx, z: sun_intensity, w: grid_z (48)
        vec4 temp_cfg;   // x: temporal_reproject_alpha (0.0..0.82), yzw: unused
    };

    float hash31(vec3 p) {
        p = fract(p * 0.1031);
        p += dot(p, p.yzx + 33.33);
        return fract((p.x + p.y) * p.z);
    }

    float noise3(vec3 p) {
        vec3 i = floor(p);
        vec3 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float a = mix(mix(hash31(i), hash31(i + vec3(1,0,0)), f.x),
                      mix(hash31(i + vec3(0,1,0)), hash31(i + vec3(1,1,0)), f.x), f.y);
        float b = mix(mix(hash31(i + vec3(0,0,1)), hash31(i + vec3(1,0,1)), f.x),
                      mix(hash31(i + vec3(0,1,1)), hash31(i + vec3(1,1,1)), f.x), f.y);
        return mix(a, b, f.z);
    }

    float hg_vol(float mu, float g) {
        float g2 = g * g;
        return (1.0 - g2) / (12.56637 * pow(max(1.0 + g2 - 2.0 * g * mu, 0.01), 1.5));
    }

    float sample_csm_vol(vec3 wpos) {
        vec4 p0 = light_vp0 * vec4(wpos, 1.0);
        vec2 uv0 = vec2(p0.x * 0.5 + 0.5, 0.5 - p0.y * 0.5);
        if (uv0.x > 0.02 && uv0.x < 0.98 && uv0.y > 0.02 && uv0.y < 0.98 && p0.z > 0.0 && p0.z < 1.0) {
            return (p0.z - 0.003 <= textureLod(csm_c0, uv0, 0.0).r) ? 1.0 : 0.0;
        }
        vec4 p1 = light_vp1 * vec4(wpos, 1.0);
        vec2 uv1 = vec2(p1.x * 0.5 + 0.5, 0.5 - p1.y * 0.5);
        if (uv1.x > 0.02 && uv1.x < 0.98 && uv1.y > 0.02 && uv1.y < 0.98 && p1.z > 0.0 && p1.z < 1.0) {
            return (p1.z - 0.004 <= textureLod(csm_c1, uv1, 0.0).r) ? 1.0 : 0.0;
        }
        vec4 p2 = light_vp2 * vec4(wpos, 1.0);
        vec2 uv2 = vec2(p2.x * 0.5 + 0.5, 0.5 - p2.y * 0.5);
        if (uv2.x > 0.02 && uv2.x < 0.98 && uv2.y > 0.02 && uv2.y < 0.98 && p2.z > 0.0 && p2.z < 1.0) {
            return (p2.z - 0.005 <= textureLod(csm_c2, uv2, 0.0).r) ? 1.0 : 0.0;
        }
        return 1.0;
    }

    void main() {
        ivec3 gid = ivec3(gl_GlobalInvocationID.xyz);
        if (gid.x >= 96 || gid.y >= 54 || gid.z >= 48) return;

        vec2 uv = (vec2(gid.xy) + 0.5) / vec2(96.0, 54.0);
        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        float z_near = eye_pos.w;
        float z_far  = sun_dir.w;
        float z_frac = (float(gid.z) + 0.5) / 48.0;
        float z_lin  = z_near * pow(z_far / z_near, z_frac);

        vec3 ray = cam_fwd.xyz
                 + cam_right.xyz * (ndc.x * cam_right.w * cam_fwd.w)
                 + cam_up.xyz    * (ndc.y * cam_fwd.w);
        vec3 wpos = eye_pos.xyz + ray * z_lin;
        vec3 rd = normalize(ray);

        int weather = int(fog_params.w + 0.5);
        float base_d = fog_params.x;
        float h_fall = fog_params.y;
        float vol_str = fog_params.z;

        // Height-stratified exponential mist + subtle drifting 3D wisps (keeps near/midground trees crisp & un-smeared!)
        float t = cam_up.w;
        float h_fac = exp(-max(0.0, wpos.y + 0.5) * h_fall);
        float wisp = 0.72 + 0.56 * noise3(wpos * 0.075 + vec3(t * 0.14, 0.0, t * 0.08));
        float near_clear = (weather == 3) ? smoothstep(5.5, 18.0, z_lin) : smoothstep(0.8, 5.5, z_lin);
        float density = base_d * (0.28 + 0.72 * h_fac) * wisp * near_clear;
        if (weather == 5) density = 0.0; // Studio preset stays crystal clear!

        vec3 L = normalize(sun_dir.xyz);
        float golden = clamp(1.0 - (clamp(L.y, 0.08, 1.0) - 0.14) * 1.5, 0.0, 1.0);
        float sun_vis = (weather == 1) ? 0.18 : 1.0;
        vec3 sun_col = mix(vec3(3.4, 3.1, 2.7), vec3(4.6, 2.7, 1.35), golden) * light_info.z * sun_vis;
        if (weather == 2) sun_col = vec3(1.5, 0.48, 0.18) * light_info.z;
        else if (weather == 3) sun_col = vec3(1.85, 1.82, 1.76) * min(light_info.z, 1.6);

        // Directional sunlit crepuscular shafts shadowed by 3-cascade CSM (cool silvery PNW mist — zero muddy brown streaks!)
        float sh = sample_csm_vol(wpos);
        float phase = min(0.68 * hg_vol(dot(rd, L), 0.62) + 0.32 * hg_vol(dot(rd, L), 0.12), (weather == 3) ? 0.68 : 1.45);
        vec3 sky_amb = textureLod(irrad_cube, vec3(0.0, 1.0, 0.0), 0.0).rgb * 0.18;
        if (weather == 3) sky_amb = mix(sky_amb, vec3(0.14, 0.20, 0.26), 0.52);
        float shaft_gain = (weather == 3) ? 0.68 : 1.15;
        vec3 scatter = (sky_amb + sun_col * sh * phase * shaft_gain * vol_str) * density;

        // Dynamic local lights & crisp volumetric spotlight beams (rally headlights cutting through mist!)
        int lcount = min(int(light_info.x + 0.5), 64);
        int spot_sh_idx = int(light_info.y + 0.5);
        float loc_dens = max(density * 0.95, 0.0022 * vol_str * ((weather == 5) ? 0.0 : 1.0)) * smoothstep(1.2, 4.6, z_lin);
        for (int i = 0; i < lcount; i++) {
            vec4 l_pr = light_data[i * 3 + 0];
            vec4 l_ck = light_data[i * 3 + 1];
            vec4 l_dc = light_data[i * 3 + 2];
            if (l_ck.w < 0.5) continue;
            vec3 to_p = wpos - l_pr.xyz;
            float d = length(to_p);
            float rad = max(l_pr.w, 1.0);
            if (d < 1.05 || d >= rad) continue;
            vec3 ld = to_p / d;
            float att = pow(1.0 - d / rad, 2.2) / (1.0 + d * d * 0.22);
            float l_sh = 1.0;
            if (l_ck.w > 1.5) {
                float c_dot = dot(ld, normalize(l_dc.xyz));
                float cone = smoothstep(l_dc.w, min(0.997, l_dc.w + 0.065), c_dot);
                att *= pow(cone, 4.2);
                if (att > 0.001 && i == spot_sh_idx) {
                    vec4 sp = spot_vp * vec4(wpos, 1.0);
                    if (sp.w > 0.05) {
                        vec3 spn = sp.xyz / sp.w;
                        vec2 suv = vec2(spn.x * 0.5 + 0.5, 0.5 - spn.y * 0.5);
                        if (suv.x > 0.01 && suv.x < 0.99 && suv.y > 0.01 && suv.y < 0.99 && spn.z > 0.0 && spn.z < 1.0) {
                            l_sh = (spn.z - 0.004 <= textureLod(spot_shadow, suv, 0.0).r) ? 1.0 : 0.0;
                        }
                    }
                }
            }
            if (att * l_sh > 0.0005) {
                // Controlled directional volumetric mist shaft (zero low-res milky grey blob in front of bumper!)
                float lp = min(0.65 * hg_vol(dot(rd, -ld), 0.48) + 0.35 * 0.08, 0.44);
                float spot_boost = (l_ck.w > 1.5) ? 4.2 : 2.8;
                vec3 ls = l_ck.rgb * att * l_sh * lp * loc_dens * spot_boost * smoothstep(0.10, 0.70, vol_str);
                scatter += ls / (1.0 + max(max(ls.r, ls.g), ls.b) * 0.95);
            }
        }

        vec4 cur_vol = vec4(min(scatter, vec3(1.8)), density);
        // 3D Temporal Froxel Reprojection (eliminates volumetric god-ray shimmering on static & moving cameras!)
        if (temp_cfg.x > 0.01) {
            vec4 pclip = prev_vp * vec4(wpos, 1.0);
            if (pclip.w > z_near && pclip.w < z_far) {
                vec2 puv = vec2(pclip.x / pclip.w * 0.5 + 0.5, 0.5 - pclip.y / pclip.w * 0.5);
                if (puv.x > 0.01 && puv.x < 0.99 && puv.y > 0.01 && puv.y < 0.99) {
                    float pz_slice = log(max(pclip.w, z_near) / z_near) / log(z_far / z_near) * (light_info.w - 1.0);
                    int s0 = clamp(int(floor(pz_slice)), 0, 47);
                    vec2 a_uv = (vec2(float(s0 & 7) + puv.x, float(s0 >> 3) + puv.y)) / vec2(8.0, 6.0);
                    vec4 prev_vol = textureLod(prev_scatter, clamp(a_uv, vec2(0.001), vec2(0.999)), 0.0);
                    cur_vol = mix(cur_vol, prev_vol, clamp(temp_cfg.x, 0.0, 0.82));
                }
            }
        }
        ivec2 atlas_xy = ivec2((gid.z & 7) * 96 + gid.x, (gid.z >> 3) * 54 + gid.y);
        imageStore(out_scatter, atlas_xy, cur_vol);
    }
""";

let FROXEL_ACCUM_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D in_scatter;
    layout(set = 1, binding = 0, rgba16f) uniform writeonly image2D out_accum;

    layout(set = 2, binding = 0) uniform AccumUBO {
        vec4 z_params; // x: near_z, y: far_z, z: grid_z, w: unused
    };

    void main() {
        ivec2 xy = ivec2(gl_GlobalInvocationID.xy);
        if (xy.x >= 96 || xy.y >= 54) return;

        float z_near = z_params.x;
        float z_far  = z_params.y;
        vec3 accum_l = vec3(0.0);
        float trans  = 1.0;
        float prev_z = z_near;

        for (int iz = 0; iz < 48; iz++) {
            float z_next = z_near * pow(z_far / z_near, float(iz + 1) / 48.0);
            float dz = max(z_next - prev_z, 0.01);
            prev_z = z_next;

            ivec2 axy = ivec2((iz & 7) * 96 + xy.x, (iz >> 3) * 54 + xy.y);
            vec2 auv = (vec2(axy) + 0.5) / vec2(768.0, 324.0);
            vec4 s = textureLod(in_scatter, auv, 0.0);
            float sigma = max(s.a, 0.0);
            float slice_t = exp(-sigma * dz);
            vec3 slice_l = (sigma > 0.00001) ? (s.rgb * (1.0 - slice_t) / sigma) : (s.rgb * dz);
            accum_l += trans * slice_l;
            trans *= slice_t;
            imageStore(out_accum, axy, vec4(accum_l, trans));
        }
    }
""";

// --- UE5 Hillaire (2020) 4-LUT Physical Atmosphere + Raymarched Volumetric Clouds ---

let SKY_TRANSMITTANCE_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_trans_lut;
    layout(set = 2, binding = 0) uniform SkyLutUBO {
        vec4 rayleigh_h;   // xyz: rayleigh scatter, w: rayleigh scale H
        vec4 mie_cfg;      // x: mie_s, y: mie_e, z: mie_h, w: mie_g
        vec4 ozone_alt;    // xyz: ozone absorb, w: cam_alt_km
        vec4 sun_cov;      // xyz: sun_dir, w: cloud_coverage
        vec4 cloud_time;   // x: base_km, y: top_km, z: sun_illum, w: time_sec
    };

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        if (px.x >= 256 || px.y >= 64) return;
        vec2 uv = (vec2(px) + 0.5) / vec2(256.0, 64.0);
        float cos_z = uv.x * 2.0 - 1.0;
        float h = uv.y * 100.0;
        vec3 origin = vec3(0.0, 6360.0 + h, 0.0);
        vec3 dir = vec3(sqrt(max(0.0, 1.0 - cos_z * cos_z)), cos_z, 0.0);
        float r0 = length(origin);
        float b = dot(origin, dir);
        float c_top = r0 * r0 - 6460.0 * 6460.0;
        float disc = max(0.0, b * b - c_top);
        float t_max = max(0.01, -b + sqrt(disc));
        vec3 od = vec3(0.0);
        const int STEPS = 24;
        float dt = t_max / float(STEPS);
        for (int i = 0; i < STEPS; i++) {
            vec3 p = origin + dir * ((float(i) + 0.5) * dt);
            float alt = max(0.0, length(p) - 6360.0);
            float dr = exp(-alt / max(0.5, rayleigh_h.w));
            float dm = exp(-alt / max(0.2, mie_cfg.z));
            float doz = max(0.0, 1.0 - abs(alt - 25.0) / 15.0);
            od += (rayleigh_h.xyz * dr + vec3(mie_cfg.y) * dm + ozone_alt.xyz * doz) * dt;
        }
        imageStore(u_trans_lut, px, vec4(exp(-od), 1.0));
    }
""";

let SKY_MULTISCATTER_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
    layout(set = 0, binding = 0) uniform sampler2D u_trans_lut;
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_ms_lut;
    layout(set = 2, binding = 0) uniform SkyLutUBO {
        vec4 rayleigh_h;
        vec4 mie_cfg;
        vec4 ozone_alt;
        vec4 sun_cov;
        vec4 cloud_time;
    };

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        if (px.x >= 32 || px.y >= 32) return;
        vec2 uv = (vec2(px) + 0.5) / 32.0;
        vec3 t_sun = textureLod(u_trans_lut, vec2(uv.x, uv.y), 0.0).rgb;
        float alt = uv.y * 100.0;
        vec3 sc = rayleigh_h.xyz * exp(-alt / max(0.5, rayleigh_h.w)) + vec3(mie_cfg.x) * exp(-alt / max(0.2, mie_cfg.z));
        vec3 f_ms = clamp(sc * 18.0, vec3(0.0), vec3(0.75));
        vec3 psi = (t_sun * sc * 8.0) / max(vec3(0.15), vec3(1.0) - f_ms);
        imageStore(u_ms_lut, px, vec4(psi, 1.0));
    }
""";

let SKY_VIEW_CLOUD_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
    layout(set = 0, binding = 0) uniform sampler2D u_trans_lut;
    layout(set = 0, binding = 1) uniform sampler2D u_ms_lut;
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_skyview_lut;
    layout(set = 2, binding = 0) uniform SkyLutUBO {
        vec4 rayleigh_h;
        vec4 mie_cfg;
        vec4 ozone_alt;
        vec4 sun_cov;
        vec4 cloud_time;
    };

    float hash31(vec3 p) {
        p = fract(p * 0.1031);
        p += dot(p, p.yzx + 33.33);
        return fract((p.x + p.y) * p.z);
    }

    float vnoise(vec3 p) {
        vec3 i = floor(p);
        vec3 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float a = mix(hash31(i), hash31(i + vec3(1, 0, 0)), f.x);
        float b = mix(hash31(i + vec3(0, 1, 0)), hash31(i + vec3(1, 1, 0)), f.x);
        float c = mix(hash31(i + vec3(0, 0, 1)), hash31(i + vec3(1, 0, 1)), f.x);
        float d = mix(hash31(i + vec3(0, 1, 1)), hash31(i + vec3(1, 1, 1)), f.x);
        return mix(mix(a, b, f.y), mix(c, d, f.y), f.z);
    }

    float cloud_fbm(vec3 p) {
        return 0.55 * vnoise(p) + 0.30 * vnoise(p * 2.13 + vec3(7.1, 1.7, 3.3)) + 0.15 * vnoise(p * 4.3);
    }

    float hg(float c, float g) {
        float g2 = g * g;
        float d = max(0.001, 1.0 + g2 - 2.0 * g * c);
        return (1.0 - g2) / (12.5663706 * d * sqrt(d));
    }

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        if (px.x >= 192 || px.y >= 108) return;
        vec2 uv = (vec2(px) + 0.5) / vec2(192.0, 108.0);
        float azim = uv.x * 6.2831853;
        float elev = (uv.y - 0.5) * 3.1415926;
        vec3 rd = normalize(vec3(cos(elev) * cos(azim), sin(elev), cos(elev) * sin(azim)));
        vec3 sun = normalize(sun_cov.xyz);
        float cos_t = dot(rd, sun);
        float alt = clamp(ozone_alt.w, 0.01, 50.0);

        vec3 t_view = textureLod(u_trans_lut, vec2(clamp(rd.y * 0.5 + 0.5, 0.01, 0.99), clamp(alt / 100.0, 0.01, 0.99)), 0.0).rgb;
        vec3 t_sun  = textureLod(u_trans_lut, vec2(clamp(sun.y * 0.5 + 0.5, 0.01, 0.99), clamp(alt / 100.0, 0.01, 0.99)), 0.0).rgb;
        vec3 ms_val = textureLod(u_ms_lut, vec2(clamp(sun.y * 0.5 + 0.5, 0.01, 0.99), clamp(alt / 100.0, 0.01, 0.99)), 0.0).rgb;

        float pr = 0.0596831 * (1.0 + cos_t * cos_t);
        float pm = hg(cos_t, mie_cfg.w);
        vec3 sky = (rayleigh_h.xyz * pr + vec3(mie_cfg.x) * pm) * t_sun * cloud_time.z * 22.0 * (vec3(1.0) - t_view)
                 + ms_val * cloud_time.z * 0.85;

        // Raymarched Volumetric Clouds with Beer-Powder silver lining in upper hemisphere!
        float c_trans = 1.0;
        vec3 c_scat = vec3(0.0);
        float cov = clamp(sun_cov.w, 0.0, 1.0);
        if (rd.y > 0.04 && cov > 0.02) {
            float t0 = (cloud_time.x - alt) / rd.y;
            float t1 = (cloud_time.y - alt) / rd.y;
            float dt = max(0.05, (t1 - t0) / 12.0);
            float phase = 0.72 * hg(cos_t, 0.78) + 0.28 * hg(cos_t, -0.25);
            for (int i = 0; i < 12; i++) {
                float t = t0 + (float(i) + 0.5) * dt;
                vec3 p = rd * t + vec3(cloud_time.w * 0.08, 0.0, cloud_time.w * 0.04);
                float n = cloud_fbm(p * 0.45);
                float dens = max(0.0, (n - (1.0 - cov * 0.75)) * 2.8);
                if (dens > 0.001) {
                    float step_t = exp(-dens * dt * 1.6);
                    float powder = 1.0 - exp(-dens * 2.2);
                    vec3 lit = t_sun * cloud_time.z * (0.35 + 1.8 * phase) * (0.5 + 0.5 * powder) + sky * 0.25;
                    c_scat += c_trans * lit * (1.0 - step_t);
                    c_trans *= step_t;
                    if (c_trans < 0.03) break;
                }
            }
        }
        vec3 final_col = sky * c_trans + c_scat;
        imageStore(u_skyview_lut, px, vec4(final_col, c_trans));
    }
""";
