// Render the actual desktop view with fixed fixtures at gameplay resolution.
// This runs without spawning a match or opening a visible window.
import gfx;
import ui;
import examples.arena.domain.duel;
import examples.arena.presentation.screen;
import examples.arena.presentation.motion;

fn main(){
    assert(gfx::open_headless(1440,1080,0));
    defer gfx::close();
    screen::init();
    let c=screen::c;
    assert(ui::set_scale(c,1.5));
    var s:i64[54]=[0;54];
    s[0]=1;s[1]=2;s[8]=1;s[53]=1;
    var tracks:motion::Track[2]=[motion::Track{..};2];
    for frame in 4+duel::STAGES+3+40 {
        assert(gfx::frame());
        ui::input_begin(c);ui::input_end(c);
        assert(ui::begin(c,"arena",screen::bounds(-5,-5,970,730),ui::WINDOW_NO_SCROLLBAR));
        if frame<4 {
            s[9]=(frame*10+13)%40;
            screen::select(s,frame*10+2,frame,false,1000);
        } else if frame==10 {
            screen::wait_room("192.168.1.100");
        } else if frame==11 {
            screen::start(0,"",false,false);
            screen::guide(12,1);
        } else {
            let preview=frame<10;
            s[3]=if preview {frame-4} else {frame%duel::STAGES};
            s[1]=if frame==9 {1} else {2};s[4]=1350;
            s[11]=if frame==8 {1003} else {28};
            s[49]=if preview {frame%3+1} else {0};s[51]=445;s[52]=464;
            let n=if frame==12 {10} else {if preview {frame*3} else {frame-13}};
            let rival=if frame==12 {12} else {(n+17)%40};
            let x=if preview {251} else {370};
            let xy:i64[4]=[x,553,if preview {699} else {545},566];
            for side in 2 {
                let k=13+18*side;
                s[k]=xy[side*2];s[k+1]=420;
                s[k+2]=if side==1 {68} else {100};
                s[k+3]=56;s[k+8]=if side==0 {n} else {rival};
                s[k+6]=if preview||frame==12 {0} else {if side==0 {3} else {5}};
                s[k+14]=if s[k+6]==3 {4} else {0};
                s[k+15]=s[k+14]*3;s[k+17]=s[k+15];
                let _=motion::sample(tracks[side],s[k..k+18],1000,true);
            }
            screen::battle(s,tracks,xy,1090,50,0,if frame>12 {n} else {-1},0,frame>12);
        }
        ui::end(c);
        gfx::begin_screen(float4{0.0,0.0,0.0,1.0});gfx::end_pass();
        ui::render(c);ui::clear(c);
        assert(gfx::screenshot(str("build/view-",frame,".png")));
    }
    print("ok rendered 40 finishers, 6 arenas, selection, room and controls");
}
