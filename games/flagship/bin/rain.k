// Project-owned camera, time and scene pack. Only KX touches GPU objects.
import std;
import os;
import math;
import vec;
import kx;

fn main() {
    let a = args();
    if a.len != 9 {
        print("rain WIDTH HEIGHT FRAMES show|record|profile|check START_FRAME WET_PERCENT ASSET_DIR OUTPUT_PREFIX");
        exit(2);
    }
    let w, wok = parse_int(a[1]);
    let h, hok = parse_int(a[2]);
    let count, cok = parse_int(a[3]);
    let start, sok = parse_int(a[5]);
    let wet, rok = parse_int(a[6]);
    let show = a[4] == "show";
    let check = a[4] == "check";
    if !wok || !hok || !cok || !sok || !rok || w<128 || h<128 || w>8192 || h>8192 ||
       count<1 || count>100000 || start<0 || start>100000 || wet<0 || wet>100 ||
       (!show && !check && a[4]!="record" && a[4]!="profile") { exit(2); }
    var geometry: u8[>..] = [];
    var lights: u8[>..] = [];
    var text: u8[>..] = [];
    if !read_file(str(a[7],"/triangles.bin"),geometry) || !read_file(str(a[7],"/lights.bin"),lights) ||
       !read_file(str(a[7],"/glyphs.bin"),text) { print("rain scene pack missing"); exit(1); }
    let cfg = kx::WetShot { width: w as i32, height: h as i32, wetness: wet * 0.01,
                            exposure: 1.0, focal: 1.76, show: show, record: check || a[4]=="record",
                            diagnostics: check };
    var path: float4[>..] = [];
    for i in count {
        let t: f32 = (i+start) / 30.0;
        path.push(float4 { -0.28 + 0.26*sin(t*0.49), 1.19 + 0.042*sin(t*0.82),
                           2.85*(1.0-cos(t*0.36)),t });
    }
    var timing: i64[>..] = [];
    var aux: u8[>..] = [];
    var hdr: u8[>..] = [];
    if !kx::render_wet(cfg,path[..],geometry[..],lights[..],text[..],a[8],timing,aux,hdr) {
        print("rain render failed"); exit(1);
    }
    if check && (!write_file(str(a[8],"depth-motion.rgba16f"),aux[..]) ||
                 !write_file(str(a[8],"hdr.rgba16f"),hdr[..])) { exit(1); }
    if show { print("rain preview closed"); return; }
    for i in timing.len { print("kx_wet_frame index=",i," elapsed_us=",timing[i]); }
    print("kx_wet_end frames=",timing.len);
}
