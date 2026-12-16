namespace sound;
import audio;
import examples.arena.presentation.score;
import examples.arena.domain.duel;

var enabled=true;
var opened=false;
var fx:audio::Sound[score::count]=[audio::Sound{0};score::count];
var tracks:audio::Sound[score::stages]=[audio::Sound{0};score::stages];
var music=true;
var track=audio::Voice{0};
var scene:i64= -1;
var previous:i64[54]=[0;54];
var played:i64=0;

fn init(offline:bool=false){
    opened=if offline {audio::open_offline()} else {audio::open()};
    if !opened {print(audio::error());return;}
    for i in fx.len {fx[i]=score::effect(i);}
    for i in tracks.len {tracks[i]=score::battle(i);}
}

fn cue(i:i64,x:i64,gain:f32,pitch:f32){
    if !enabled || !opened {return;}
    let pan:f32=(x-480)/1100.0;
    let v=audio::play(fx[i],gain,pan,pitch);
    if v.id!=0 {played+=1;} else {print(audio::error());}
}

fn play(i:i64){cue(i,480,0.49,1.0);}

fn silence(){
    if opened {audio::stop_all();}
    scene= -1;
    previous[1]=0;
}

fn close(){
    if opened {silence();audio::close();opened=false;}
}

fn soundtrack(next:i64){
    if next==scene {return;}
    audio::stop(track);
    scene=next;
    if scene>=0 {track=audio::play(tracks[scene],0.19,0.0,1.0,true);}
}

fn combat(s:const i64[:],k:i64,opponent:i64){
    let x=s[k];
    let mode=s[k+6];
    let air=s[k+7];
    let lock=s[k+4];
    let attack=mode==2 || mode==3 || mode==6 || (mode>=duel::RUSH && mode<=duel::SWEEP);
    let entered=mode!=previous[k+6];
    let first=entered || lock>previous[k+4];
    if air>previous[k+7] {cue(score::jump,x,0.29,1.0);}
    if air==0 && previous[k+7]>0 {cue(score::step,x,0.37,0.94);}
    if mode==duel::RUN && entered {cue(score::dash,x,0.30,1.14);}
    if air==0 && (mode==1 || mode==duel::RUN) && s[11]%(if mode==duel::RUN {3} else {5})==0 {
        cue(score::step,x,0.17,if s[11]%2==0 {1.31} else {1.53});
    }
    if attack && first {
        if mode==3 {
            let n=s[k+8];
            let style=if n==25 {4} else {duel::skill(n).style};
            cue(score::skill+style,x,0.34,(0.88+0.03*(n%9)) as! f32);
            if s[k+17]>0 {cue(score::finish,x,0.48,1.0);}
        } else {
            let strong=mode==6 || ((mode==duel::RUSH || mode==duel::AIR_STRIKE) && (lock==4 || lock>=7));
            let pitch:f32=if mode==duel::SWEEP {0.80} else {if mode==duel::RUSH || mode==duel::THRUST {1.27} else {1.0}};
            cue(if strong {7} else {6},x,0.32,pitch);
        }
    }

    // Include hits absorbed entirely by armor. Repeated snapshots must not
    // retrigger the same contact or turn a guard sound into a successful hit.
    let loss=previous[k+2]-s[k+2]+previous[k+10]-s[k+10];
    if s[k+2]<previous[k+2] || s[k+10]<previous[k+10] || s[k+9]>previous[k+9] {
        let count=s[opponent+14];
        let pitch=(1.0+0.065*duel::clamp(count-1,0,4)) as! f32;
        let id=if mode==4 {score::parry} else {if loss>10 {score::heavy} else {score::light}};
        cue(id,x,if s[opponent+6]==3 {0.38} else {0.59},pitch);
    }
}

fn frame(s:const i64[:]){
    if !opened {return;}
    let active=s.len>=54 && s[1]>=1 && s[1]<=3;
    soundtrack(if enabled && music && active && s[1]!=3 && s[3]>=0 && s[3]<tracks.len {s[3]} else {-1});
    if !active {previous[1]=0;return;}
    if previous[1]==s[1] && previous[11]==s[11] {return;}
    if previous[1]>0 && previous[1]!=3 && s[11]>=previous[11] {
        combat(s,13,31);
        combat(s,31,13);
        if s[50]>0 && previous[50]==0 {cue(score::pickup,s[51],0.47,1.0);}
        if s[1]==3 {cue(score::result,480,0.32,1.0);}
    }
    for i in previous.len {previous[i]=s[i];}
}
