namespace score;
import math;
import audio;
import games.arena.domain.duel;

// Generate once, then leave real-time resampling and mixing to the audio device.
let rate: i64 = 24000;
let light = 1;
let heavy = 2;
let parry = 3;
let finish = 8;
let jump = 9;
let step = 10;
let dash = 11;
let perfect = 12;
let result = 13;
let skill = 14;
let charge = skill + 10;
let full = charge + 1;
let burst = charge + 2;
let brace = charge + 3;
let fall = charge + 4;
let bell = fall + 1;
let contact_ticks = 10;
let count = bell + 1;
let stages = duel::STAGES;

fn bank(pcm: f32[>..]&) -> audio::Sound {
    var peak: f32 = 0.0;
    for p in pcm {
        if p > peak { peak = p; }
        if -p > peak { peak = -p; }
    }
    assert(peak > 0.0);
    for i in pcm.len { pcm[i] *= 0.92 / peak; }
    let sound = audio::create_sound(pcm, rate);
    assert(sound.id != 0);
    return sound;
}

// Falling pitch, short noisy attack and a separate resonant tail.
fn drum(t: f64, hz: f64, noise: f64) -> f64 {
    let phase = TAU * (hz * t + 2.4 * (1.0 - exp(-98.0 * t)));
    return (sin(phase) + 0.38 * sin(phase * 1.58)) * exp(-16.0 * t) + noise * 0.9 * exp(-165.0 * t);
}

// Each school has a separate contour, including a three-pulse rush, a rising
// seal chime, a flame roar and a sharp second strike for the two-part sweep.
fn technique(style: i64, t: f64, u: f64, wind: f64, noise: f64) -> f64 {
    let wave = sin(PI * u);
    let pulse = 0.5 + 0.5 * cos(6.0 * PI * u);
    let z = TAU * t;
    if style == 0 { return drum(t, 111.0, noise) + 0.48 * sin(z * 174.0 + sin(z * 88.0)) * wave; }
    if style == 1 { return (wind * 4.0 + sin(z * (770.0 - 310.0 * u)) * 0.49) * pulse * wave; }
    if style == 2 { return (wind * 3.0 + 0.5 * sin(z * (490.0 - 200.0 * u))) * sin(TAU * u); }
    if style == 3 { return (noise * 0.3 + sin(z * (1375.0 - 590.0 * u))) * pulse * wave; }
    if style == 4 { return (wind * 3.2 + noise * 0.15 + sin(z * (118.0 - 45.0 * u)) * 0.62) * wave; }
    if style == 5 { return (sin(z * 587.3) + sin(z * 880.0) + sin(z * 1174.6) * 0.5) * wave; }
    if style == 6 { return drum(t, 63.0, noise) + 0.62 * sin(z * 95.0) * wave; }
    if style == 7 { return (wind * 3.0 + 0.46 * sin(z * (320.0 + 240.0 * u))) * wave; }
    if style == 8 { return (wind * 1.7 + sin(z * (160.0 + 450.0 * u))) * wave; }
    return (sin(z * 122.0 + 1.5 * sin(z * 182.0)) + wind) * wave;
}

fn effect(id: i64) -> audio::Sound {
    let ms: i64[count] = [90, 160, 235, 230, 280, 390, 120, 185, 540, 182, 112, 160, 290, 660,
           405, 315, 390, 330, 470, 510, 425, 315, 350, 420, 176, 290, 345, 90, 275, 158];
    let length = rate * ms[id] / 1000;
    var seed: i64 = 109 + id * 137;
    var wind = 0.0;
    var pcm: f32[>..] = [];
    // Offsets align the impact with the strike after the visual windup.
    if id == light || id == heavy || id == parry { pcm.resize(rate / 32, 0.0); }
    if id == finish { pcm.resize(rate / 16, 0.0); }
    // The final snapshot freezes on knockout. Its landing still plays
    // after the same airborne interval as the live animation.
    if id == fall { pcm.resize((duel::DOWN_TICKS - contact_ticks) * rate / 20, 0.0); }
    for i in length {
        let t = i * 1.0 / rate;
        let u = i * 1.0 / length;
        let z = t * TAU;
        seed = seed * 48271 % 2147483647;
        let noise = seed / 1073741824.0 - 1.0;
        wind = wind * 0.87 + noise * 0.13;
        let hiss = noise - wind;
        var sample = 0.0;
        if id == charge {
            let phase = z * (300.0 + 58.0 * u);
            sample = (0.6 * sin(phase) + sin(phase * 1.5) * 0.23 + wind) * sin(PI * u);
        } else if id == full {
            // An octave answer above the last charge pulse.
            sample = (sin(z * 880.0) + 0.38 * sin(z * 1320.0)) * exp(-17.0 * t);
            if t > 0.061 { sample += sin((t - 0.061) * TAU * 1760.0) * exp(-12.0 * (t - 0.061)); }
        } else if id == burst {
            sample = drum(t, 72.0, hiss) + 0.63 * sin(z * 104.0) * exp(-8.0 * t);
            sample += (wind * 2.7 + 0.32 * sin(z * (143.0 + 218.0 * u))) * sin(PI * u);
        } else if id == brace {
            sample = (sin(z * 610.0) + sin(z * 1082.0) * 0.43 + wind * 1.8) * exp(-38.0 * t);
        } else if id == fall {
            sample = drum(t, 83.0, wind) + wind * 1.7 * exp(-15.0 * t);
            // Smaller rebound 150 ms after the first ground contact.
            if t > 0.15 { sample += 0.39 * drum(t - 0.15, 126.0, wind); }
        } else if id == bell {
            // Gan Ning's small bronze bells. A close pair of tones beats
            // briefly under the faster decay of the bright upper partials.
            sample = (sin(z * 1267.0) + 0.42 * sin(z * 1283.0)) * exp(-25.0 * t);
            sample += (0.52 * sin(z * 2227.0) + 0.26 * sin(z * 3275.0)) * exp(-47.0 * t);
            sample += (0.17 * sin(z * 5037.0) + hiss * 0.22) * exp(-188.0 * t);
            sample *= smoothstep(0.0, 0.001, t);
        } else if id >= skill {
            sample = technique(id - skill, t, u, wind, hiss);
        } else if id == light || id == heavy || id == step || id == finish {
            let bass = if id == light { 156.0 } else { if id == finish { 62.0 } else { 97.0 } };
            sample = drum(t, bass, hiss);
            if id != step { sample += (sin(z * 524.0) + hiss) * 0.55 * exp(-57.0 * t); }
            if id == heavy || id == finish {
                // A brief metallic edge followed by the low body of the hit.
                sample += (sin(z * 1831.0) + 0.61 * sin(z * 3217.0) + hiss) * 0.48 * exp(-39.0 * t);
                sample += 0.74 * sin(z * 75.0) * exp(-13.0 * t);
            }
            if id == finish && t > 0.069 { sample += 0.82 * drum(t - 0.069, 89.0, hiss); }
        } else if id == perfect {
            sample = (sin(z * 1432.0) + 0.65 * sin(z * 2192.0) + 0.36 * sin(z * 2876.0)) * exp(-14.0 * t);
            sample += drum(t, 210.0, hiss) * 0.85 + hiss * exp(-55.0 * t);
        } else if id == parry {
            sample = (sin(z * 1060.0) + 0.7 * sin(z * 1728.0) + 0.5 * sin(z * 2590.0)) * exp(-17.0 * t);
            sample += 0.55 * drum(t, 188.0, hiss) + hiss * exp(-77.0 * t);
        } else if id == 6 || id == 7 || id == dash || id == jump {
            let hz = if id == jump { 235.0 + 340.0 * u } else { if id == 6 { 558.0 - 224.0 * u } else { 318.0 - 132.0 * u } };
            sample = (wind * 2.4 + 0.23 * sin(z * hz) + hiss * 0.1) * sin(PI * u) * (1.0 - u);
        } else {
            let base = if id == 0 { 880.0 } else { 293.7 };
            sample = (sin(z * base) + sin(z * base * 2.01) * 0.36) * exp(-14.0 * t);
            if u > 0.22 { sample += sin((t - ms[id] * 0.00022) * TAU * base * 1.5) * (1.0 - u); }
            if id == result && u > 0.45 { sample += sin((t - 0.297) * TAU * base * 2.0) * (1.0 - u); }
        }
        pcm.push((sample * smoothstep(1.0, 0.84, u)) as! f32);
    }
    return bank(pcm);
}

// Original eight-bar pentatonic phrase. The tail wraps into the next bar
// instead of cutting off the final note when the mixer loops the track.
fn battle(stage: i64) -> audio::Sound {
    let notes: f64[9] = [0.0, 293.66, 349.23, 392.0, 440.0, 523.25, 587.33, 698.46, 783.99];
    let lead: i64[64] = [
        1, 0, 3, 4, 5, 0, 4, 3, 4, 0, 0, 1, 2, 3, 0, 0,
        1, 3, 4, 0, 6, 5, 4, 0, 3, 0, 2, 0, 1, 0, 0, 0,
        6, 0, 7, 8, 7, 0, 6, 5, 4, 0, 6, 5, 3, 0, 0, 4,
        5, 4, 3, 0, 1, 0, 3, 2, 1, 0, 0, 0, 0, 0, 0, 0];
    let root: i64[8] = [1, 2, 3, 1, 5, 3, 2, 1];
    // Vary the response phrase and rhythm with the terrain.
    let answer: i64[stages * 8] = [
        4, 0, 6, 5, 3, 0, 0, 4,
        6, 3, 4, 5, 4, 3, 2, 3,
        3, 0, 4, 0, 6, 5, 0, 3,
        6, 0, 3, 4, 0, 3, 1, 4,
        1, 0, 0, 4, 0, 0, 2, 0,
        1, 3, 4, 6, 5, 3, 2, 3];
    let transpose: f64[stages] = [1.0, 0.8909, 1.12246, 0.74915, 0.66742, 0.94387];
    let bpm:       i64[stages] = [118, 128, 106, 136, 98, 124];
    let eighth = rate * 30 / bpm[stage];
    var pcm: f32[>..] = [];
    pcm.resize(eighth * lead.len, 0.0);
    var seed: i64 = 59;
    for note in lead.len {
        let beat = note % 8;
        let key = if note / 8 == 5 { answer[stage * 8 + beat] } else { lead[note] };
        let hz = notes[key] * transpose[stage];
        let bass = notes[root[note / 8]] * transpose[stage] * 0.25;
        let accent = beat == 0 || beat == 4;
        let fill = beat == (if stage % 2 == 1 { 3 } else { 6 }) || note >= 60;
        for j in eighth * 2 {
            let t = j * 1.0 / rate;
            let z = t * TAU;
            seed = seed * 48271 % 2147483647;
            let noise = seed / 1073741824.0 - 1.0;
            var sample = 0.0;
            if hz > 0.0 && (stage != 4 || beat % 2 == 0 || note / 8 == 5) {
                let phase = z * hz + 0.11 * sin(z * 5.5);
                sample = (sin(phase) + 0.3 * sin(phase * 2.008) + 0.13 * sin(phase * 3.01)) * exp(-7.0 * t);
            }
            if accent || (fill && stage != 4) {
                sample += drum(t, if accent { 87.0 } else { 141.0 }, noise) * (if accent { 1.1 } else { 0.63 });
            }
            if beat % 2 == 0 { sample += sin(z * bass) * 0.64 * exp(-5.3 * t); }
            let index = (note * eighth + j) % pcm.len;
            let dry = (sample * smoothstep(1.0, 0.78, j * 0.5 / eighth)) as! f32;
            pcm[index] += dry;
            if stage == 4 {
                // Two short, non-recursive reflections in the brick chamber.
                pcm[(index + rate * 83 / 1000) % pcm.len] += dry * 0.18;
                pcm[(index + rate * 139 / 1000) % pcm.len] += dry * 0.09;
            }
        }
    }
    return bank(pcm);
}
