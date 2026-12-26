// Range noise is a pure function of the experiment, sensor, tick and beam.
// Observing again, requesting a different camera or recording a movie must
// not advance a random stream, perturb dynamics or resample a missing pixel.
namespace sensing;

import std;

struct Options {
    limited: bool = false,
    seed: i64 = 0,
    amplitude: f32 = 0,
    dropout: f32 = 0,
}

// Integer mixing on 31-bit values keeps intermediates within signed i64.
fn mix(x: i64) -> i64 {
    var y = x & 2147483647;
    y = ((y ^ (y >> 16)) * 73244475) & 2147483647;
    y = ((y ^ (y >> 16)) * 73244475) & 2147483647;
    return y ^ (y >> 16);
}

fn frame(options: const Options&, tick: i64, sensor: i64) -> i64 {
    return mix(mix(mix(options.seed + 1) + tick % 2147483648) + sensor);
}

fn uniform(x: i64) -> f32 {
    return (mix(x) >> 7) / 16777216.0;
}

// Formal beam quantization coordinate bounds (native K compiler + SMT verified).
fn normalized_beam_coord(coord: i64, extent: i64) -> i64
    requires extent >= 1 && extent <= 16384 && coord >= 0 && coord < extent
    ensures result >= 0 && result < 16384
{
    let q = (2 * coord + 1) * 8192 / extent;
    if q < 0 { return 0; }
    if q >= 16384 { return 16383; }
    return q;
}

// A negative value encodes a missing return at the API boundary. Choose
// the same key for the same normalized pixel centre at
// different resolutions, including the central beam of an odd-sized scan.
fn measure(options: const Options&, key: i64, x: i64, y: i64,
           width: i64, height: i64, value: f32, range: f32) -> f32 {
    if options.dropout == 0 && options.amplitude == 0 { return value; }
    if width <= 0 || height <= 0 { return value; }
    let u = if width <= 16384 && x >= 0 && x < width { normalized_beam_coord(x, width) } else { (2 * x + 1) * 8192 / width };
    let v = if height <= 16384 && y >= 0 && y < height { normalized_beam_coord(y, height) } else { (2 * y + 1) * 8192 / height };
    let beam = mix(key ^ (u + 16384 * v));
    if uniform(beam) < options.dropout { return -1.0; }
    let error = (2.0 * uniform(beam ^ 1618033989) - 1.0) * options.amplitude;
    return clamp(value + error, 0.0, range);
}
