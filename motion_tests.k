import examples.arena.presentation.motion;
import examples.arena.domain.duel;

fn main() {
    for n in 40 {
        var a=motion::Track{..};
        var d:i64[18]=[0;18];
        d[2]=100;d[8]=n;
        assert(!motion::sample(a,d,0,true));
        assert(motion::pose(a,n,0)==0);
        d[6]=duel::RUN;
        assert(!motion::sample(a,d,50,false));
        assert(motion::pose(a,n,50)==4&&motion::pose(a,n,134)==5);
        d[6]=4;
        let _=motion::sample(a,d,200,false);
        assert(motion::pose(a,n,200)==8);
        d[6]=0;d[7]=12;
        let _=motion::sample(a,d,250,false);
        assert(motion::pose(a,n,250)==6);
        d[7]=0;
        let actions:i64[7]=[2,6,duel::RUSH,duel::THRUST,duel::SWEEP,duel::AIR_STRIKE,3];
        for i in actions.len {
            d[6]=actions[i];d[4]=3;
            let t=500+i*500;
            assert(motion::sample(a,d,t,false));
            let start=motion::pose(a,n,t);
            d[4]=2;
            assert(!motion::sample(a,d,t+50,false));
            assert(motion::pose(a,n,t+60)!=start);
            for j in 50 {
                let pose=motion::pose(a,n,t+j*10);
                assert(pose>=0&&pose<12);
            }
            assert(motion::pose(a,n,t+499)==0);
        }
        d[6]=2;d[4]=3;
        assert(motion::sample(a,d,4000,false));
        d[4]=1;
        assert(!motion::sample(a,d,4100,false));
        d[4]=3;d[16]=2;
        assert(motion::sample(a,d,4150,false));
        assert(motion::pose(a,n,4200)==11);
        d[6]=5;d[9]=2;d[0]=128;
        let _=motion::sample(a,d,4220,false);
        assert(motion::pose(a,n,4220)==7 && a.move==0);
        assert(motion::offset(a,4220)== -128);
        assert(motion::offset(a,4310)> -128&&motion::offset(a,4310)<0);
        assert(motion::offset(a,4390)==0);
        for other in n {
            var unique=false;
            for k in 5 {
                if motion::flourish[other][k]!=motion::flourish[n][k] {unique=true;}
            }
            assert(unique);
        }
    }
    print("ok 40 animation tracks, 7 attack types, interrupted and repeated strikes");
}
