import gfx;
import examples.arena.interfaces.controls;
import examples.arena.domain.duel;

fn key(name:const u8[:],down:bool){
    assert(gfx::inject_key(name,down));
}

fn main(){
    assert(gfx::open_headless(64,64,0));
    defer gfx::close();
    assert(gfx::inject_focus(true));
    var held:i64=0;
    var pending:i64[>..]=[];
    key("D",true);key("D",false);
    assert(gfx::frame());
    controls::input_events(pending,held,2000);
    key("D",true);key("J",true);key("J",false);
    assert(gfx::frame());
    controls::input_events(pending,held,2190);
    assert(held==(2|duel::DASH));
    assert(pending.len==1 && pending[0]==(18|duel::DASH));
    pending.clear();
    key("D",false);
    key("J",true);key("J",false);
    key("U",true);key("U",false);
    key("U",true);key("U",false);
    key("L",true);key("L",false);
    assert(gfx::frame());
    controls::input_events(pending,held,2220);
    assert(pending.len==4&&pending[0]==16&&pending[1]==512&&pending[2]==512&&pending[3]==64);
    pending.clear();
    key("Left Shift",true);key("Left",true);key("U",true);
    assert(gfx::frame());
    controls::input_events(pending,held,2600);
    assert(pending.len==1 && pending[0]==(513|duel::DASH));
    assert(gfx::inject_focus(false));
    assert(gfx::frame());
    controls::input_events(pending,held,2700);
    assert(pending.len==0 && held==0);
    print("ok simulated desktop inputs, double tap, held sprint, fast combo, focus loss");
}
