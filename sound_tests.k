// Exercise the real mixer without opening a device.
import audio;
import examples.arena.domain.duel;
import examples.arena.presentation.sound;

fn render()->f32 {
    var samples:f32[4800]=[0.0;4800];
    assert(audio::render(samples));
    var peak:f32=0.0;
    for v in samples {
        if v>peak {peak=v;}
        if -v>peak {peak= -v;}
    }
    return peak;
}

fn main(){
    sound::init(true);
    assert(sound::opened);
    defer sound::close();
    var s:i64[54]=[0;54];
    s[1]=2;
    s[13]=180;s[15]=100;s[21]=12;
    s[31]=310;s[33]=100;s[39]=10;
    for stage in duel::STAGES {
        s[3]=stage;
        sound::frame(s);
        assert(audio::playing(sound::track));
        assert(render()>0.01);
    }
    sound::music=false;
    sound::frame(s);
    assert(render()==0.0);

    // A light swing panned left, then a blocked attack and an armored hit.
    s[11]=1;s[19]=2;s[17]=5;
    sound::frame(s);
    assert(sound::played==1 && render()>0.01);
    sound::frame(s);
    assert(sound::played==1);
    s[11]=6;s[37]=4;s[33]=99;s[41]=12;s[17]=0;s[19]=0;
    sound::frame(s);
    assert(sound::played==2 && render()>0.01);
    s[11]=7;s[37]=5;s[41]=5;
    sound::frame(s);
    assert(sound::played==3 && render()>0.01);

    // Running, a rushing strike, a jump attack and touchdown.
    let movement=sound::played;
    s[11]=8;s[19]=7;
    sound::frame(s);
    s[11]=9;s[19]=8;s[17]=8;
    sound::frame(s);
    s[11]=17;s[19]=9;s[20]=14;
    sound::frame(s);
    s[11]=31;s[19]=0;s[20]=0;
    sound::frame(s);
    assert(sound::played==movement+5);
    for i in 8 {let _=render();}

    s[11]=32;s[19]=6;s[17]=4;s[27]=2;s[33]=89;
    sound::frame(s);
    assert(render()>0.01);
    s[11]=36;s[33]=78;
    sound::frame(s);
    assert(render()>0.01);
    for i in 24 {let _=render();}

    // Specials, finisher layers and music mix simultaneously.
    sound::music=true;
    for n in 40 {
        s[11]+=10;s[21]=n;s[19]=3;s[17]=10;s[30]=14;s[27]=4;
        s[40]=4;
        let before=sound::played;
        sound::frame(s);
        assert(sound::played==before+3);
        var peak:f32=0.0;
        var advanced=false;
        for i in 10 {
            let p=render();
            if p>peak {peak=p;}
            if audio::voice_position(sound::track)>0.05 {advanced=true;}
        }
        assert(peak>0.08 && peak<1.0);
        assert(advanced);
        s[11]+=1;s[19]=0;s[17]=0;s[40]=0;
        sound::frame(s);
    }
    let count=sound::played;
    s[11]+=1;s[50]=1;
    sound::frame(s);
    assert(sound::played==count+1);
    s[1]=3;
    sound::frame(s);
    assert(sound::played==count+2 && !audio::playing(sound::track));
    sound::silence();
    assert(render()==0.0);
    print("ok offline effects, guards, armor, 40 finishers, all stage loops, mute");
}
