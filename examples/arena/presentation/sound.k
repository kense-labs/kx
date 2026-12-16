namespace sound;
import audio;
import os;
import math;
import examples.arena.presentation.catalog;

var enabled=true;
var opened=false;
var voice:i64 = -1;
var fx:audio::Sound[6]=[audio::Sound{0};6];

fn init(){
    opened=audio::open();
    if !opened {return;}
    let pitch:i64[6]=[860,185,135,1200,440,98];
    for i in 6 {
        var pcm:f32[>..]=[];
        let len=if i==0 {3900} else {if i==5 {19000} else {11200}};
        var seed:i64=31;
        for j in len {
            let t=j/48000.0;
            let f=j*1.0/len;
            seed=seed*48271%2147483647;
            let noise=seed/1073741824.0-1.0;
            let hz=pitch[i]*(1.0+(if i==0||i==4 {f*0.5} else {-f*0.45}));
            let hit=if i==0 {0.0} else {if i==3 {0.13} else {0.55}};
            pcm.push(((sin(t*6.283*hz)*0.53+noise*hit*(1.0-f))*(1.0-f)*(1.0-f)) as! f32);
        }
        fx[i]=audio::create_sound(pcm);
    }
}
fn play(i:i64){
    if enabled&&opened {let _=audio::play(fx[i]);}
}
fn silence(){
    if voice>=0 {
        if (proc_poll(voice,0)&4)==0 {let _=proc_kill(voice,15);}
        proc_close(voice);
        voice= -1;
    }
}
fn say(n:i64,text:const u8[:]){
    if !enabled {return;}
    silence();
    let cmd=str("/usr/bin/say\0-v\0Reed (中文（中国大陆）)\0-r\0",catalog::rate[n],"\0",text,"\0");
    voice=proc_spawn_ex(cmd,"","",true,"",false,false);
}
fn close(){
    silence();
    if opened {audio::close();}
}
