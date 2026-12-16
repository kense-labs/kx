import vec;
// Desktop composition root. The host owns time, admission and simulation.
// This process owns the native window, audio and unacknowledged key events.
import gfx;
import audio;
import ui;
import os;
import net;
import examples.arena.interfaces.desktop_link;
import examples.arena.presentation.screen;

import examples.arena.presentation.sound;

fn directions() -> i64 {
    var bits:i64=0;
    if gfx::key_down("A")||gfx::key_down("Left") { bits|=1; }
    if gfx::key_down("D")||gfx::key_down("Right") { bits|=2; }
    if gfx::key_down("W")||gfx::key_down("Up") { bits|=4; }
    if gfx::key_down("S")||gfx::key_down("Down") { bits|=8; }
    if gfx::key_down("Space") {bits|=128;}
    if gfx::key_down("I") {bits|=256;}
    return bits;
}

fn input_events(pending:i64[>..]&, held:i64&) {
    let keys:const u8[:][13]=["A","D","W","S","Left","Right","Up","Down","J","U","L","K","H"];
    let bits:i64[13]=[1,2,4,8,1,2,4,8,16,512,64,32,1024];
    for e in gfx::events() {
        if e.kind!=gfx::EVENT_KEY||e.repeat {continue;}
        for i in 13 {
            if e.scancode!=gfx::scancode(keys[i]) {continue;}
            if i<8 {
                if e.down {held|=bits[i];} else {held &= ~bits[i];}
            } else if e.down && pending.len<4 {pending.push(if i==12 {1024} else {bits[i]|(held&15)});}
        }
    }
    held=directions();
    if !gfx::focused() {held=0;pending.clear();}
}

fn send(client:link::Client&,pending:i64[>..]&,held:i64) -> bool {
    if pending.len==0 {return link::request(client,0,held);}
    if !link::request(client,5,pending[0]) {return false;}
    for i in 1..pending.len {pending[i-1]=pending[i];}
    pending.resize(pending.len-1,0);
    true
}

fn main(){
    let argv=args();
    let smoke=argv.len>1 && argv[1]=="--smoke";
    let alternate=smoke && argv.len>3 && argv[3]=="--alternate";
    let dir=resource_dir();
    assert(chdir(dir));
    assert(setenv("KRUN_KNIX_BIN",str(dir,"knix")));
    if !gfx::open("三国 · 风云再起",960,720){print(gfx::error());return;}
    defer gfx::close();
    screen::init();
    sound::init();
    defer sound::close();
    var client=link::Client {..};
    if smoke {client.port=19865;sound::enabled=argv.len>2&&argv[2]=="--audio";}
    if alternate {client.choice=10;}
    sound::play(4);
    defer link::disconnect(client);
    var local:u8[>..]=[];
    if !net::outbound_ip(local) {local.append("127.0.0.1");}
    var cursor:i64=0;
    var editing=false;
    var help=false;
    var failed=false;
    var result_seen=false;
    var next:i64=0;
    var last:i64=0;
    var tick:i64= -1;
    var pos:i64[4]=[0;4];
    var previous=pos;
    var prior:i64[6]=[0;6];
    var held:i64=0;
    var pending:i64[>..]=[];
    var moved:i64=0;
    var shook:i64=0;
    var spoken:i64= -1;
    var until:i64=0;
    var frame:i64=0;
    var selected:i64=0;
    var shot:i64=0;
    var combo_sent=false;
    var finisher=false;
    var heard=false;
    let begin=clock_ns()/1000000;
    while gfx::frame(){
        let now=clock_ns()/1000000;
        frame+=1;
        if smoke && now-begin>18000 {print("timeout ",shot," ",tick);break;}
        let viewport=gfx::screen_size();
        let scale=if viewport.x*3<viewport.y*4 {viewport.x/960.0} else {viewport.y/720.0};
        if scale<=0.0 {continue;}
        let scale32=scale as! f32;
        screen::ox=(((viewport.x/scale)-960.0)*0.5) as! i64;
        screen::oy=(((viewport.y/scale)-720.0)*0.5) as! i64;
        let mouse=gfx::mouse_pos();
        let mx=(mouse.x/scale32) as! i64-screen::ox;
        let my=(mouse.y/scale32) as! i64-screen::oy;
        if gfx::key_pressed("F1") {help= !help;}
        let click= !help && gfx::mouse_pressed(1);
        let confirm= !help && gfx::key_pressed("Return");
        if gfx::key_pressed("M"){sound::enabled= !sound::enabled;sound::silence();sound::play(0);}
        if gfx::key_pressed("F"){let _=gfx::set_fullscreen(!gfx::fullscreen());}
        if gfx::key_pressed("Escape"){
            if help {help=false;}
            else if editing {editing=false;}
            else if client.state.len!=0 {link::disconnect(client);pending.clear();sound::silence();tick= -1;}
            else {break;}
            failed=false;
        }
        if client.state.len==0 && !help {
            var go=false;
            if editing {
                for e in gfx::events(){
                    if e.kind!=gfx::EVENT_KEY||!e.down {continue;}
                    if ((e.keycode>=48 && e.keycode<=57)||e.keycode==46)&&client.address.len<15 {client.address.push(e.keycode as u8);}
                    if e.scancode==gfx::scancode("Backspace") && client.address.len>0 {client.address.resize(client.address.len-1,0);}
                }
                if gfx::key_pressed("V"){
                    client.address.clear();
                    for b in gfx::clipboard(){if ((b>=48&&b<=57)||b==46)&&client.address.len<15 {client.address.push(b);}}
                }
                go=confirm && client.address.len>0;
            } else {
                if gfx::key_pressed("Up"){cursor=(cursor+2)%3;sound::play(0);}
                if gfx::key_pressed("Down"){cursor=(cursor+1)%3;sound::play(0);}
                let hit=click && mx>=300 && mx<660 && my>=407 && my<584;
                if hit {cursor=(my-407)/59;}
                if confirm||hit||(smoke&&frame==6) {
                    if cursor==2 {editing=true;client.address.clear();}
                    else {go=true;}
                }
            }
            if go {
                failed= !link::enter(client,cursor!=2,cursor==0);
                if !failed {editing=false;next=0;last=now;result_seen=false;selected=now+150;tick= -1;}
            }
        }
        if smoke && frame==12 {assert(link::request(client,6,0));}
        if client.state.len>0 {
            let phase=client.state[1];
            let slot=client.state[0];
            if slot==2 {client.arena=client.state[3];}
            if gfx::key_pressed("T") && slot==1 && client.state[client.state.len-1]>0 {
                let _=link::request(client,6,0);
            }
            if phase==0 && client.state[8]==0 {client.ready=false;}
            if phase==3 && !result_seen && (confirm||click) {result_seen=true;client.ready=false;}
            else if (phase==0||result_seen) && client.state[8]==1 {
                let old=client.choice;
                if !client.ready && !help {
                    var step:i64=0;
                    if gfx::key_pressed("Left")||gfx::key_pressed("A"){step= -1;}
                    if gfx::key_pressed("Right")||gfx::key_pressed("D"){step=1;}
                    if gfx::key_pressed("Down")||gfx::key_pressed("Up")||gfx::key_pressed("W")||gfx::key_pressed("S"){step=5;}
                    client.choice=old/10*10+(old%10+step+10)%10;
                    if gfx::key_pressed("Q"){client.choice=(old+30)%40;}
                    if gfx::key_pressed("E"){client.choice=(old+10)%40;}
                    if click && mx>=261 && mx<673 && my<60 {client.choice=(mx-261)/103*10+old%10;}
                    if click && mx>=0 && mx<960 && my>=60 && my<614 {client.choice=old/10*10+mx/192+(my-60)/277*5;}
                    if slot==1 && (gfx::key_pressed("Tab")||(click&&mx>=340&&mx<620&&my>=614&&my<680)){client.arena=(client.arena+1)%4;}
                    if old!=client.choice {selected=now+210;sound::play(0);next=0;}
                    if selected>0&&selected<=now {sound::say(client.choice);selected=0;}
                }
                if confirm||(click&&mx>=33&&mx<253&&my>=614&&my<710)||(smoke&&frame==28) {
                    client.ready= !client.ready;
                    sound::play(4);next=0;
                }
            }
            if phase==2 {
                if !smoke {input_events(pending,held);}
                if smoke {
                    let gap=duel_distance(client.state[13],client.state[31]);
                    held=0;
                    if !combo_sent && gap>115 {held=2;}
                    else if !combo_sent {
                        if alternate {pending.append([16,16,18,64]);}
                        else {pending.append([16,512,512,64]);}
                        combo_sent=true;
                    } else if finisher {held=256;}
                }
            } else {pending.clear();held=0;}
            if now>=next||pending.len>0 {
                if send(client,pending,held) {
                    last=now;
                    next=now+(if phase==2 {15} else {58});
                    if client.state[0]==0 {link::disconnect(client);failed=true;continue;}
                } else if now-last>2200 {link::disconnect(client);failed=true;continue;}
            }
            if client.state[1]==1||client.state[1]==2 {result_seen=false;client.ready=false;}
        }
        let c=screen::c;
        let _=ui::set_scale(c,scale32);
        ui::input_begin(c);ui::input_end(c);
        if ui::begin(c,"arena",screen::bounds(-5,-5,970,730),ui::WINDOW_NO_SCROLLBAR) {
            let s=client.state[..];
            if s.len==0 {screen::start(cursor,client.address,editing,failed);}
            else if s[8]==0 {screen::wait_room(local);}
            else if s[1]==0||result_seen {
                tick= -1;
                screen::select(s,client.choice,client.arena,client.ready,now);
            } else {
                if tick!=s[11] {
                    let reset=tick<0 || s[11]<tick;
                    tick=s[11];moved=now;previous=pos;
                    if reset {
                        spoken= -1;sound::play(4);
                        if selected>0 {sound::say(client.choice);selected=0;}
                    }
                    for i in 2 {
                        let k=13+18*i;
                        pos[i*2]=s[k];pos[i*2+1]=s[k+1]*4/3;
                        if reset || duel_distance(pos[2*i],previous[2*i])>60 {previous[2*i]=pos[2*i];previous[2*i+1]=pos[2*i+1];}
                        let mode=s[k+6];
                        let n=s[k+8];
                        if !reset && s[k+2]<prior[i*3] {
                            let heavy=prior[i*3]-s[k+2]>10;
                            sound::play(if mode==4 {3} else {if heavy {2} else {1}});
                            shook=now+(if heavy {115} else {55});
                        }
                        let attack=mode==2||mode==3||mode==6;
                        let strike=attack && (mode!=prior[i*3+1]||s[k+4]>prior[i*3+2]);
                        if reset||mode==5||mode==4 {screen::action[i]=0;}
                        if !reset && strike {
                            screen::started[i]=now;
                            screen::action[i]=mode;
                            if mode!=3 {sound::play(if mode==2 {6} else {7});}
                        }
                        prior[i*3+2]=s[k+4];
                        if !reset && strike && mode==3 {
                            sound::play(if s[k+17]>0 {8} else {5});
                            sound::say(40+n);
                            spoken=n;until=now+1100;
                        }
                        prior[i*3]=s[k+2];prior[i*3+1]=mode;
                    }
                    if s[1]==3 && s[12]!=3 {
                        let n=if s[12]==1 {s[21]} else {s[39]};
                        sound::say(80+n);
                    }
                }
                let t=if now-moved>=50 {50} else {now-moved};
                var xy=pos;
                for j in 4 {xy[j]=previous[j]+(pos[j]-previous[j])*t/50;}
                let shake=if now<shook {frame%2*8-4} else {0};
                screen::battle(s,xy[0],xy[1],xy[2],xy[3],now,shake,if now<until {spoken} else {-1});
            }
            if help {
                let fighting=s.len>0&&s[1]==2;
                let base=if fighting&&s[0]==2 {31} else {13};
                screen::guide(if fighting {s[base+8]} else {if s.len>0 {client.choice} else {-1}},if fighting {s[base+16]} else {0});
            }
            if !smoke {screen::audio_status(sound::enabled,sound::opened);}
        }
        ui::end(c);
        gfx::begin_screen(float4 {0.0,0.0,0.0,1.0});gfx::end_pass();
        ui::render(c);ui::clear(c);
        if smoke {
            if sound::enabled && audio::voice_position(sound::voice)>0.05 {heard=true;}
            if tick>=0 && client.state[30]>0 {finisher=true;}
            if frame==4 || frame==23 || (tick>=4&&shot==2) || (finisher&&shot==3&&now-screen::started[0]>=80) || (client.state.len>0&&client.state[1]==3) {
                assert(gfx::screenshot(str("/tmp/kx-screen-",shot,".png")));
                shot+=1;
                if shot==5 {
                    assert(finisher);
                    if sound::enabled {
                        print("Audio effects ",sound::played,", spoken lines ",sound::spoken,", voice advanced ",heard);
                        assert(heard && sound::played>=8 && sound::spoken>=3);
                    }
                    print("desktop smoke passed, buffered ",if alternate {"J J forward-J L"} else {"J U U L"});
                    break;
                }
            }
        }
    }
    if smoke {link::disconnect(client);assert(shot==5);}
}
fn duel_distance(a:i64,b:i64)->i64 {if a<b {return b-a;} a-b}
