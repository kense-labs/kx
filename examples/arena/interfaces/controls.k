namespace controls;
import gfx;
import examples.arena.domain.duel;

var tap:i64=0;
var stamp:i64= -500;
var running:i64=0;

fn reset(){tap=0;stamp= -500;running=0;}

fn directions() -> i64 {
    var bits:i64=0;
    if gfx::key_down("A")||gfx::key_down("Left") { bits|=1; }
    if gfx::key_down("D")||gfx::key_down("Right") { bits|=2; }
    if gfx::key_down("W")||gfx::key_down("Up") { bits|=4; }
    if gfx::key_down("S")||gfx::key_down("Down") { bits|=8; }
    if gfx::key_down("Space") {bits|=128;}
    if gfx::key_down("I") {bits|=256;}
    if (bits&running)==0 {running=0;}
    if running!=0||gfx::key_down("Left Shift")||gfx::key_down("Right Shift") {bits|=duel::DASH;}
    return bits;
}

fn input_events(pending:i64[>..]&, held:i64&,now:i64) {
    let keys:const u8[:][13]=["A","D","W","S","Left","Right","Up","Down","J","U","L","K","H"];
    let bits:i64[13]=[1,2,4,8,1,2,4,8,16,512,64,32,1024];
    let shift=gfx::key_down("Left Shift")||gfx::key_down("Right Shift");
    for e in gfx::events() {
        if e.kind!=gfx::EVENT_KEY||e.repeat {continue;}
        for i in 13 {
            if e.scancode!=gfx::scancode(keys[i]) {continue;}
            if i<8 {
                if e.down {
                    if bits[i]<=2 && (held&bits[i])==0 {
                        running=if tap==bits[i]&&now-stamp<=245 {bits[i]} else {0};
                        tap=bits[i];stamp=now;
                    }
                    held|=bits[i];
                } else {
                    held &= ~bits[i];
                    if running==bits[i] {running=0;}
                }
            } else if e.down && pending.len<4 {
                let dash=if shift||running!=0 {duel::DASH} else {0};
                pending.push(if i==12 {1024} else {bits[i]|(held&15)|dash});
            }
        }
    }
    held=directions();
    if !gfx::focused() {reset();held=0;pending.clear();}
}
