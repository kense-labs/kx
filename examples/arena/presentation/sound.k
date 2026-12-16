namespace sound;
import audio;
import os;
import math;

var enabled=true;
var opened=false;
var voice=audio::Voice{0};
var fx:audio::Sound[9]=[audio::Sound{0};9];
var lines:audio::Sound[120]=[audio::Sound{0};120];
var played:i64=0;
var spoken:i64=0;

fn little(bytes:const u8[:],i:i64)->i64 {
    return bytes[i]+256*(bytes[i+1] as i64);
}

// macOS inserts padding chunks before the PCM data.
fn clip(index:i64)->audio::Sound {
    var bytes:u8[>..]=[];
    assert(read_file(str("voices/",index,".wav"),bytes));
    assert(bytes.len>=12 && bytes[..4]=="RIFF" && bytes[8..12]=="WAVE");
    var offset:i64=12;
    var mono=false;
    while offset+8<=bytes.len {
        let size=little(bytes,offset+4)+65536*little(bytes,offset+6);
        let start=offset+8;
        assert(start+size<=bytes.len);
        let tag=bytes[offset..offset+4];
        if tag=="fmt " {
            mono=size>=16 && little(bytes,start)==1 && little(bytes,start+2)==1 &&
                little(bytes,start+4)==22050 && little(bytes,start+6)==0 && little(bytes,start+14)==16;
        }
        if tag=="data" && mono {
            var pcm:f32[>..]=[];
            var peak:i64=0;
            for i in size/2 {
                let raw=little(bytes,start+i*2);
                let sample=if raw>=32768 {raw-65536} else {raw};
                if sample>peak {peak=sample;}
                if -sample>peak {peak= -sample;}
                pcm.push(sample);
            }
            assert(peak>0);
            for i in pcm.len {pcm[i]=pcm[i]*0.89/peak;}
            return audio::create_sound(pcm,22050);
        }
        offset=start+size+size%2;
    }
    return audio::Sound{0};
}

fn init(){
    opened=audio::open();
    if !opened {print(audio::error());return;}
    let pitch:i64[9]=[860,185,135,1200,440,98,530,290,112];
    for i in 9 {
        var pcm:f32[>..]=[];
        let len:i64=if i==8 {27500} else if i==0 {3900} else {if i==5 {19000} else {if i==6 {6600} else {11200}}};
        var seed:i64=31;
        var low=0.0;
        for j in len {
            let t=j/48000.0;
            let f=j*1.0/len;
            seed=seed*48271%2147483647;
            let noise=seed/1073741824.0-1.0;
            low=low*0.74+noise*0.26;
            let hz=pitch[i]*(1.0+(if i==0||i==4 {f*0.5} else {-f*0.45}));
            let hit=if i==0 {0.0} else {if i==3 {0.13} else {0.46}};
            let tone=sin(t*6.283*hz);
            let sample=if i==8 {(tone*0.52+sin(92.0*t*6.283)*0.26+low*0.22)*(1.0-f)} else if i>=6 {(low*0.84+tone*0.15)*sin(f*3.14159)} else {(tone*0.53+noise*hit*(1.0-f))*(1.0-f)*(1.0-f)};
            pcm.push(sample as! f32);
        }
        fx[i]=audio::create_sound(pcm);
        assert(fx[i].id!=0);
    }
    for i in 120 {
        lines[i]=clip(i);
        assert(lines[i].id!=0);
    }
}
fn play(i:i64){
    if enabled&&opened {
        let v=audio::play(fx[i]);
        if v.id!=0 {played+=1;} else {print(audio::error());}
    }
}
fn silence(){
    if opened {audio::stop_all();}
}
fn say(i:i64){
    if !enabled|| !opened {return;}
    audio::stop(voice);
    voice=audio::play(lines[i]);
    if voice.id!=0 {spoken+=1;} else {print(audio::error());}
}
fn close(){
    if opened {audio::close();}
}
