// Build local Mandarin clips once so combat never starts a speech process.
import os;
import examples.arena.presentation.catalog;

fn main(){
    let casts:const u8[:][4]=["Reed","Eddy","Rocko","Grandpa"];
    let cast:i64[40]=[0,1,2,1,2,0,2,0,2,0,1,1,0,2,3,0,2,1,1,0,2,1,2,0,3,1,0,1,0,2,2,0,2,1,0,0,3,1,0,1];
    for i in 120 {
        let n=i%40;
        let line=if i<40 {catalog::select_line[n]} else {if i<80 {catalog::skill_line[n]} else {catalog::victory[n]}};
        let path=str("build/voices/",i,".wav");
        for retry in 2 {
            let voice=if retry==0 {str(casts[cast[n]]," (中文（中国大陆）)")} else {str("Tingting")};
            let cmd=str("/usr/bin/say\0-v\0",voice,"\0-r\0",catalog::rate[n],"\0-o\0",path,"\0--data-format=LEI16@22050\0",line,"\0");
            let pid=proc_spawn_ex(cmd,"","",true,"",true,false);
            assert(pid>=0);
            let status=proc_wait(pid);
            proc_close(pid);
            if status==0 {break;}
            assert(retry==0);
        }
    }
}
