namespace motion;
import examples.arena.domain.duel;

// The host only sends ticks. Poses advance on the render clock, without
// delaying input, adding damage, or pausing the other seat in a LAN match.
struct Track {
    at:i64= -1000,
    move:i64=0,
    chain:i64=0,
    hit:i64= -1000,
    from:i64=0,
    step:i64=0,
    last:i64=0,
    lock:i64=0,
    hp:i64=100,
    armor:i64=0,
    stun:i64=0,
    air:i64=0,
    height:i64=0,
    knock:i64=0,
    x:i64=0,
}

fn sample(a:Track&, d:const i64[:], now:i64, reset:bool)->bool {
    let mode=d[6];
    if reset {a=Track{..};}
    let attack=mode==2||mode==3||mode==6||(mode>=duel::RUSH&&mode<=duel::SWEEP);
    let strike=attack && (a.last!=mode||d[4]>a.lock);
    if d[9]>a.stun || d[2]<a.hp || d[10]<a.armor {
        a.hit=now;
        a.knock=if reset||mode!=5 {0} else {a.x-d[0]};
    }
    a.x=d[0];
    if mode==4||mode==5 {a.move=0;}
    if strike {
        a.at=now;
        a.move=mode;
        a.chain=d[16];
    }
    if mode!=a.last {a.step=now;}
    a.from=a.height;
    a.height=d[7]*(14-d[7])*2;
    if d[7]>a.air||reset {a.from=a.height;}
    a.air=d[7]; a.last=mode; a.lock=d[4];
    a.hp=d[2]; a.armor=d[10]; a.stun=d[9];
    return strike;
}

fn duration(mode:i64)->i64 {
    if mode==3 {return 445;}
    if mode==6 {return 226;}
    if mode==duel::AIR_STRIKE {return 216;}
    if mode==duel::RUSH {return 190;}
    if mode==0 {return 0;}
    return 167;
}

fn hero(n:i64)->bool {return n==10||n==12;}

// Anticipation, first contact, transition, release and recovery.
// The order is cosmetic. Only the domain can confirm a hit or finisher.
let flourish:i64[5][40]=[
    [8,2,9,11,3],[4,2,9,2,5],[1,11,9,2,3],[8,2,3,11,5],[8,11,1,2,3],
    [1,2,9,8,5],[8,2,1,3,8],[4,3,9,11,3],[1,3,9,2,8],[8,9,2,11,8],
    [4,2,9,11,3],[8,11,6,10,3],[1,2,9,11,3],[3,2,9,3,5],[5,2,1,2,3],
    [8,2,9,1,8],[1,2,8,3,5],[4,2,3,2,8],[1,3,9,11,5],[8,11,9,2,3],
    [8,2,1,11,3],[1,3,9,2,5],[3,2,9,11,5],[5,11,1,2,8],[8,3,1,2,5],
    [1,2,9,3,8],[8,2,3,11,8],[4,2,9,3,8],[8,2,9,3,5],[1,11,6,10,8],
    [4,2,9,11,8],[8,2,1,3,5],[8,2,3,2,5],[3,11,9,2,5],[5,2,9,3,8],
    [8,2,9,1,3],[8,11,1,3,8],[4,2,5,2,3],[4,11,9,2,8],[1,11,9,3,8],
];

fn pose(a:const Track&, n:i64, now:i64)->i64 {
    let age=now-a.at;
    let m=a.move;
    if a.last==5 {return 7;}
    if a.last==4 {return 8;}
    if age<duration(m) {
        if m==3 {
            let frames=flourish[n];
            let hold=duel::skill(n).damage*2;
            if age<32 {return frames[0];}
            if age<105+hold {return frames[1];}
            if age<182+hold {return frames[2];}
            if age<305+hold {return frames[3];}
            return frames[4];
        }
        if m==duel::SWEEP {return if age<31 {2} else {3};}
        if m==duel::AIR_STRIKE {return if age<28 {6} else {10};}
        if m==duel::RUSH||m==duel::THRUST {
            if age<22 {return 4;}
            return if age<130 {2} else {3};
        }
        if m==6 {
            if age<36 {return 1;}
            if age<138 {return if a.chain==2 {11} else {2};}
            return if a.chain==3 {3} else {9};
        }
        if age<22 {return if a.chain==2 {3} else {1};}
        if age<108 {return if a.chain==2 {11} else {2};}
        return if a.chain==2 {9} else {3};
    }
    if a.air>0 {return 6;}
    if a.last==1||a.last==duel::RUN {
        let interval=if a.last==1 {124} else {83};
        return 4+(now-a.step)/interval%2;
    }
    return 0;
}


// Hold contact for the first few display frames and ease out over recoil.
// The host has already committed the new position and the damage.
fn offset(a:const Track&,now:i64)->i64 {
    if a.last!=5 || duel::distance(a.knock)<20 {return 0;}
    let t=duel::clamp(170-(now-a.hit),0,132);
    return a.knock*t*t/(132*132);
}
