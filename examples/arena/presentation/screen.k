namespace screen;
import gfx;
import ui;
import os;
import std;
import math;
import examples.arena.presentation.catalog;
import examples.arena.domain.duel;

let gold = ui::rgb(255,217,72);
let white = ui::rgb(255,249,222);
let jade = ui::rgb(119,255,231);
let red = ui::rgb(255,125,84);
let ink = ui::rgba(7,5,27,221);
let factions: const u8[:][4] = ["魏","蜀","吴","群雄"];
let maps: const u8[:][4] = ["虎牢关","官渡","长坂坡","赤壁"];
let choices: const u8[:][3] = ["单人切磋","创建房间","加入房间"];
var c: ui::Context = ui::Context { 0 };
var fonts: ui::Font[3] = [ui::Font { 0 }; 3];
var art: gfx::Texture[16] = [gfx::Texture { 0 }; 16];

fn init() {
    let atlas = ui::create_font_atlas();
    var bytes:u8[>..]=[];
    assert(read_file("/System/Library/Fonts/STHeiti Medium.ttc",bytes));
    // The first sfnt directory uses absolute offsets into the collection.
    if bytes[..4] == "ttcf" {
        var off:i64=0;
        for i in 12..16 { off=off*256+bytes[i]; }
        let count=(bytes[off+4] as i64)*256+bytes[off+5];
        for j in 12+count*16 { bytes[j]=bytes[off+j]; }
    }
    // Bake only characters used by the interface, including dialogue.
    var ranges:u32[>..]=[32,126];
    var used:bool[65536]=[false;65536];
    var glyphs:u8[>..]=[];
    glyphs.append(embed_file("screen.k"));
    glyphs.append(embed_file("catalog.k"));
    each_utf8(glyphs) {
        if it>=128 && it<65536 { used[it]=true; }
    };
    for i in 128..65536 {
        if used[i] {
            ranges.push(i as u32);
            ranges.push(i as u32);
        }
    }
    fonts[0]=ui::add_font_from_memory(atlas,bytes,20.0,ui::FontConfig {},ranges);
    fonts[1]=ui::add_font_from_memory(atlas,bytes,31.0,ui::FontConfig {},ranges);
    fonts[2]=ui::add_font_from_memory(atlas,bytes,57.0,ui::FontConfig {},[32,126]);
    assert(ui::bake(atlas));
    c=ui::create_context(fonts[0]);
    let files: const u8[:][16] = ["title","clouds","room","stages","guan","guan-r","faces-a","faces-b","fighters-0","fighters-1","fighters-2","fighters-3","fighters-4","fighters-5","fighters-6","fighters-7"];
    for i in 16 {
        art[i]=gfx::load_texture(str("assets/",files[i],".png"),0);
        assert(art[i].id!=0);
    }
}

var ox:i64=0;
var oy:i64=0;
fn bounds(x:i64,y:i64,w:i64,h:i64)->ui::Rect {
    return ui::rect(x+ox,y+oy,w,h);
}
fn box(x:i64,y:i64,w:i64,h:i64,color:ui::Color) {
    if w>0 && h>0 { ui::fill_rect(c,bounds(x,y,w,h),0.0,color); }
}
fn panel(x:i64,y:i64,w:i64,h:i64) {
    box(x,y,w,h,ink);
    ui::stroke_rect(c,bounds(x,y,w,h),0.0,2.0,ui::rgb(205,153,67));
}
fn label(x:i64,y:i64,s:const u8[:],color:ui::Color,size:i64=0) {
    let font=fonts[size];
    let w=(ui::text_width(font,s) as! i64)+8;
    let h=if size==2 {60} else {if size==1 {36} else {24}};
    let clear=ui::rgba(0,0,0,0);
    for i in 3 {
        let d=2-i;
        ui::draw_text(c,bounds(x-w/2+d,y+d,w,h),s,font,clear,if d==0 {color} else {ui::rgb(15,4,20)});
    }
}
fn background(index:i64) {
    ui::draw_image(c,bounds(0,0,960,720),ui::texture_image(art[index]),ui::rgb(255,255,255));
}
fn start(cursor:i64,address:const u8[:],editing:bool,failed:bool) {
    background(0);
    if editing {
        panel(201,390,558,187);
        label(480,408,"输入房主的局域网 IPv4 地址",gold,1);
        label(480,464,str(address,"_"),jade,1);
        label(480,530,"回车加入    Esc 返回",white);
    } else {
        for i in 3 {
            let y=407+i*59;
            if i==cursor {
                box(328,y,304,48,ui::rgba(152,25,10,222));
                box(328,y,304,2,gold); box(328,y+46,304,2,gold);
                label(314,y+5,">",gold,1); label(648,y+5,"<",gold,1);
            }
            label(480,y+5,choices[i],if cursor==i {gold} else {white},1);
        }
    }
    if failed { label(480,604,"连接失败，请检查房间、地址和端口",red); }
    label(480,671,"回车开始    F1 操作",white);
}
fn wait_room(ip:const u8[:]) {
    background(2);
    label(480,148,"局域网对战",gold,1);
    label(480,245,"等待对手加入",white,1);
    label(480,321,ip,jade,1);
    label(480,385,"请对方在游戏中选择「加入房间」",white);
    label(480,425,"输入上方地址即可开始选将",white);
    label(480,534,"Esc 解散房间",gold);
}
fn figure(n:i64,x:i64,foot:i64,h:i64,dir:i64,pose:i64,flashing:bool) {
    let left:bool[40]=[true,false,false,false,false,false,false,false,false,true,
        false,true,false,true,false,true,false,false,false,true,
        true,false,false,false,false,false,false,true,false,true,
        false,true,false,true,false,true,false,false,true,false];
    let mirror=dir<0 || (dir==0 && left[n]);
    let tint=if flashing {ui::rgba(255,164,112,255)} else {ui::rgb(255,255,255)};
    if n==12 {
        let widths:i64[6]=[173,244,285,244,171,231];
        let heights:i64[6]=[202,158,140,173,206,174];
        let w=widths[pose]*h/202;
        let height=heights[pose]*h/202;
        let sx=if mirror {960-pose%3*320-widths[pose]} else {pose%3*320};
        let img=ui::subimage_id(art[if mirror {5} else {4}].id,960,640,ui::rect(sx,pose/3*320,widths[pose],heights[pose]));
        let shift=if pose==2 {dir*w/9} else {0};
        ui::draw_image(c,bounds(x+shift-w/2,foot-height,w,height),img,tint);
    } else {
        let col=if mirror {7-pose} else {pose};
        let img=ui::subimage_id(art[8+n/5].id,2048,960,ui::rect(col*256,n%5*192,256,192));
        let shift=if pose>=2 {dir*24} else {0};
        ui::draw_image(c,bounds(x+shift-h*2/3,foot-h+3,h*4/3,h),img,tint);
    }
}
fn route(x:i64,y:i64,n:i64,progress:i64) {
    let buttons:const u8[:][6]=["","J","U","前J","下J","L"];
    for i in 4 {
        let left=x+i*58;
        let active=i==progress;
        let color=if active {gold} else {if i<progress {jade} else {white}};
        box(left,y,48,28,if active {ui::rgb(162,31,18)} else {ink});
        box(left,y+27,48,2,color);
        label(left+27,y+2,buttons[duel::expected(duel::skill(n),i)],color);
    }
}
fn select(s:const i64[:],choice:i64,map:i64,ready:bool,now:i64) {
    background(1);
    let group=choice/10;
    let other=if s[0]==1 {s[9]} else {s[6]};
    for i in 4 {
        label(312+i*103,14,factions[i],if i==group {gold} else {white},1);
        if group==i {box(285+i*103,52,50,3,gold);}
    }
    for i in 10 {
        let id=group*10+i;
        let x=111+i%5*184;
        let y=264+i/5*277;
        let focus=id==choice;
        let selected=focus||id==other;
        shadow(x,y);
        figure(id,x,y,if selected {188} else {153},0,0,false);
        if selected {
            let marker=if focus&&other==choice {"1P 2P"} else {if focus==(s[0]==1) {"1P"} else {"2P"}};
            label(x,y+6+((sin(now/130.0)*3.0) as! i64),marker,if marker=="2P" {jade} else {gold},1);
        }
    }
    label(143,625,str(s[0],"P  ",catalog::name[choice]),gold,1);
    let arena:u8[>..]=if s[0]==1 {str("<  ",maps[map],"  >")} else {str(maps[map])};
    label(480,625,arena,white,1);
    let opponent=if s[s.len-1]==2 {"木桩"} else {if s[s.len-1]==1 {"AI"} else {if s[0]==1 {"2P"} else {"1P"}}};
    label(817,625,str(opponent,"  ",catalog::name[other]),jade,1);
    if s[s.len-1]==0 && s[if s[0]==1 {10} else {7}]==1 {label(817,669,"已准备",jade);}
    label(143,669,if ready {"取消准备"} else {"回车出战"},white);
}
fn audio_status(enabled:bool,opened:bool) {
    if !opened {label(480,78,"音频不可用",red);}
    else if !enabled {label(480,78,"静音  M",white);}
}
fn guide(n:i64,step:i64) {
    panel(174,110,612,498);
    label(480,138,"操作说明",gold,1);
    label(480,199,"方向键 / WASD  移动     Q / E  换阵营     Tab  换战场",white);
    label(480,239,"J  轻击      U  重击      L  绝技      K  跳跃      空格  防御",white);
    label(480,279,"H  逐段连招      前J  朝对手 + J      下J  S + J",white);
    label(480,319,"T  切换木桩（单人）      I  按住托管",white);
    if n>=0 {
        label(480,377,str(catalog::name[n],"    ",catalog::move[n],"    ",catalog::finish[n]),gold,1);
        route(364,434,n,step);
    }
    label(480,498,"F  全屏      M  声音      Esc  返回",white);
    label(480,548,"F1  关闭说明    对战继续计时",jade);
}

fn shadow(x:i64,y:i64) {
    for i in 7 {
        let r=52-i*i;
        box(x-r,y+i,r*2,1,ui::rgba(8,2,22,155));
        box(x-r,y-i,r*2,1,ui::rgba(8,2,22,155));
    }
}
let faces:i64[40]=[16,17,18,19,0,1,2,20,21,3,22,23,4,24,25,7,6,26,27,5,28,11,29,30,31,8,9,32,33,10,15,12,34,35,36,37,13,38,39,14];
fn hud(d:const i64[:],side:i64) {
    let n=d[8];
    let tint=if side==0 {jade} else {red};
    let face=faces[n];
    let cell=if face<16 {face} else {face-16};
    let cols:i64=if face<16 {4} else {6};
    let src=ui::rect(cell%cols*84+1,cell/cols*84+1,82,82);
    let icon=ui::subimage_id(art[if face<16 {6} else {7}].id,(cols*84) as u16,336,src);
    let ix=if side==0 {14} else {896};
    let left=if side==0 {69} else {639};
    box(ix-2,12,54,54,gold);
    ui::draw_image(c,bounds(ix,14,50,50),icon,white);
    label(left+(if side==0 {15} else {237}),8,if side==0 {"1P"} else {"2P"},tint);
    label(left+(if side==0 {76} else {176}),8,catalog::name[n],gold);
    for j in 2 {
        let y=36+j*18;
        let width=if j==0 {252} else {154};
        let h=if j==0 {10} else {6};
        let origin=if side==0 {left} else {left+252-width};
        let bar=d[2+j]*width/100;
        let edge=if side==0 {origin} else {origin+width-bar};
        box(origin-4,y-4,width+8,h+8,ink);
        box(origin-2,y-2,width+4,h+4,gold);
        box(origin,y,width,h,ui::rgb(116,22,35));
        box(edge,y,bar,h,if j==0 {ui::rgb(68,177,17)} else {ui::rgb(55,137,242)});
        box(edge,y,bar,4,if j==0 {ui::rgb(202,255,87)} else {jade});
        box(edge,y+h-2,bar,2,ui::rgba(11,23,28,120));
    }
}
// Tapered streaks share the arena coordinates and follow the local attack clock.
fn streak(x:i64,y:i64,u:i64,v:i64,width:i64,color:ui::Color) {
    ui::stroke_line(c,ox+x,oy+y,ox+u,oy+v,width+6,color);
    ui::stroke_line(c,ox+x,oy+y,ox+u,oy+v,width,white);
}
fn crescent(x:i64,y:i64,dir:i64,span:i64,progress:i64,reverse:bool,color:ui::Color,weight:i64) {
    var px=x-dir*68;
    var py=if reverse {y-12} else {y-220};
    for i in 1..29 {
        let u=i/28.0;
        let k=1.0-u;
        let nx=x+dir*((span*(1.0-k*k*k)-k*k*68.0) as! i64);
        let dy=(u*u*(145.0+progress)) as! i64;
        let ny=if reverse {y-12-dy} else {y-220+dy};
        let w=(sin(u*3.14159)*weight) as! i64;
        streak(px,py,nx,ny,w+1,color);
        px=nx;py=ny;
    }
}
fn burst(x:i64,y:i64,r:i64,count:i64,color:ui::Color) {
    for i in count {
        let a=i*2.4;
        let reach=r*(6+i%5)/10;
        let dx=(cos(a)*reach) as! i64;
        let dy=(sin(a)*reach) as! i64;
        let px=x+dx*2/3;
        let py=y+dy*2/3;
        let w=if i%3==0 {4} else {2};
        ui::fill_triangle(c,ox+px-w,oy+py+w,ox+px+w,oy+py-w,ox+x+dx,oy+y+dy,color);
        box(x+dx-2,y+dy-2,4,4,white);
    }
}

fn special(n:i64,x:i64,y:i64,dir:i64,age:i64,finish:bool) {
    let s=duel::skill(n);
    let colors:ui::Color[4]=[ui::rgb(84,148,255),ui::rgb(14,221,196),ui::rgb(255,86,26),ui::rgb(201,88,255)];
    let color=if n==10 {ui::rgb(62,197,255)} else {colors[s.faction]};
    let span=s.reach;
    let cx=x+dir*span;
    let cy=y-92;
    let style=if n==25 {4} else {s.style};
    if age<65 {
        burst(x+dir*40,cy,80-age,10,color);
        return;
    }
    let t=age-65;
    let size=if finish {14} else {8};
    if t<245 {
        if style==1||style==3 {
            // A staggered fan of thrusts or a descending volley.
            for i in 5 {
                let k=(i+2)%5-2;
                let offset=if style==1 {k*22} else {k*30-88};
                let start=x+dir*(45+t/5+i*6);
                let end=cx+dir*(t/4+32-i*5);
                streak(start,cy+offset,end,cy+k*9,size/(i+3)+1,color);
            }
        } else if style==4 {
            for i in 11 {
                let px=x+dir*(30+i*(span-30)/10);
                let h=(13+(i*37+t/2)%96)*(245-t)/135;
                let base=y-12-(i*17)%32;
                ui::fill_triangle(c,ox+px-18,oy+base,ox+px+18,oy+base,ox+px+dir*(h/3),oy+base-h,color);
                ui::fill_triangle(c,ox+px-8,oy+base,ox+px+8,oy+base,ox+px+dir*(h/5),oy+base-h*2/3,gold);
                box(px+dir*(h/3),base-h-12,5,8,white);
            }
        } else if style==5||style==0 {
            let r=40+t/4;
            ui::stroke_circle(c,bounds(cx-r,cy-r,r*2,r*2),4.0,color);
            for i in 8 {
                let a=i*0.7854+t/180.0;
                let b=a+(if style==5 {2.3562} else {0.7854});
                let dx=(cos(a)*r) as! i64;
                let dy=(sin(a)*r) as! i64;
                if style==5 {
                    ui::stroke_line(c,ox+cx+dx,oy+cy+dy,ox+cx+((cos(b)*r) as! i64),oy+cy+((sin(b)*r) as! i64),2.0,gold);
                } else {streak(cx+dx,cy+dy,cx+dx*4/3,cy+dy*4/3,3,color);}
            }
        } else if style==6||style==8 {
            let sign=if style==6 {1} else {-1};
            for i in 5 {
                let dx=(i-2)*25;
                let dy=(i-2)*(i-2)*23;
                streak(cx+dx,cy+sign*91,cx+dx+dir*32,cy+sign*(dy-134-t/5),size/2,color);
            }
        } else {
            crescent(x,y,dir,span,t/3,style==7,color,size);
            if finish||style==9 {crescent(x,y,dir,span-22,t/4,style!=7,color,6);}
        }
    }
    if finish && t<330 {
        burst(cx,cy,48+t/2,24,if t<140 {gold} else {color});
        if t<100 {
            for i in 4 {
                let dx=if i%2==0 {1} else {-1};
                let dy=if i<2 {1} else {-1};
                ui::fill_triangle(c,ox+cx-9,oy+cy,ox+cx+9,oy+cy,ox+cx+dx*(68-t/2),oy+cy+dy*(55-t/2),gold);
            }
        }
    }
}

// Use render time between authoritative ticks, including consecutive light hits.
var started:i64[2]=[-1000,-1000];
var action:i64[2]=[0,0];
fn fighter(d:const i64[:],other:const i64[:],side:i64,x:i64,y:i64,t:i64) {
    let n=d[8];
    let dir=if d[0]<other[0] {1} else {-1};
    let mode=d[6];
    let kind=action[side];
    let elapsed=t-started[side];
    let duration=if kind==3 {350} else {if kind==6 {210} else {160}};
    let attack=kind!=0 && elapsed<duration;
    let height=if catalog::role[n]=="titan" {201} else {182};
    let foot=y-d[7]*(14-d[7])*2;
    shadow(x,y);
    var pose:i64=0;
    if attack {
        pose=if elapsed<duration/5 {1} else {if elapsed<duration*2/3 {2} else {3}};
        if n==12 && pose==1 {pose=4;}
    } else if n==12 && (mode==1||mode==4||mode==5) {pose=mode;}
    let lunge=if attack {if pose==2 {dir*13} else {if pose==3 {dir*6} else {-dir*8}}} else {0};
    figure(n,x+lunge,foot,height,dir,pose,mode==5&&d[9]>0);
    if mode==4 {ui::stroke_circle(c,bounds(x-63,foot-149,126,126),3.0,jade);}
    if kind==3 && elapsed<400 {
        special(n,x,foot,dir,elapsed,d[17]>0);
    } else if attack && pose==2 {
        let chain=d[16];
        let span=if n==12 {165} else {132};
        let color=if kind==6 {ui::rgb(255,140,32)} else {ui::rgb(46,190,255)};
        crescent(x,foot,dir,span,elapsed*85/duration,chain==2,color,if kind==6 {10} else {5});
        if chain>=2 {burst(x+dir*span,foot-94,elapsed/2+22,chain*4,color);}
    }
    if mode==5 && d[9]>0 && d[2]>0 {
        for i in 8 {
            let angle=i*0.785+t/200.0;
            let len=if i%2==0 {34} else {19};
            let dx=(cos(angle)*len) as! i64;
            let dy=(sin(angle)*len) as! i64;
            ui::fill_triangle(c,ox+x-6,oy+foot-101,ox+x+6,oy+foot-91,ox+x+dx,oy+foot-96+dy,if i%2==0 {gold} else {white});
        }
        ui::fill_circle(c,bounds(x-12,foot-108,24,24),white);
    }
    if d[14]>1 && d[15]>0 {
        let lift=if d[17]>0 {120} else {84};
        label(duel::clamp(x,82,878),foot-height-lift,str(d[14]," HIT"),gold,if d[17]>0 {2} else {1});
    }
}
fn pickup(s:const i64[:]) {
    let item=s[49];
    if item==0 || s[50]!=0 {return;}
    let x=s[51];
    let y=s[52]*4/3;

    shadow(x,y);
    let tint=if item==1 {gold} else {if item==2 {white} else {jade}};
    ui::fill_circle(c,bounds(x-21,y-48,42,42),ink);
    ui::fill_circle(c,bounds(x-18,y-45,36,36),tint);
    if item==1 {
        ui::fill_circle(c,bounds(x-12,y-62,24,24),gold);
        box(x-10,y-66,20,7,red); box(x-14,y-45,28,6,red);
    }
    if item==3 {label(x+4,y-39,"甲",gold);}
    box(x-10,y-38,5,6,white);

}
fn battle(s:const i64[:],x1:i64,y1:i64,x2:i64,y2:i64,now:i64,shake:i64,line:i64) {
    let a=s[13..31];
    let b=s[31..49];
    let src=ui::rect(s[3]%2*724,s[3]/2*543,724,543);
    ui::draw_image(c,bounds(-6+shake,-5,972,730),ui::subimage_id(art[3].id,1448,1086,src),ui::rgb(255,255,255));
    if a[17]>6||b[17]>6 { box(0,0,960,720,ui::rgba(15,3,27,136)); }
    pickup(s);
    if y1<y2 || (y1==y2 && b[6]!=5) { fighter(a,b,0,x1,y1,now);fighter(b,a,1,x2,y2,now); }
    else { fighter(b,a,1,x2,y2,now);fighter(a,b,0,x1,y1,now); }
    hud(a,0);hud(b,1);
    label(480,8,str((1200-s[11]+19)/20),gold,2);
    if line>=0 && s[1]==2 {
        let finish=(a[8]==line && a[17]>0)||(b[8]==line && b[17]>0);
        label(480,663,if finish {catalog::finish[line]} else {catalog::skill_line[line]},gold,1);
    }
    if s[1]==1 {label(484,284,str((s[4]+999)/1000),gold,2);}
    if s[1]==3 {
        panel(204,222,552,201);
        if s[12]==3 {label(480,260,"平局",gold,1);}
        else {
            let winner=if s[12]==1 {a[8]} else {b[8]};
            label(480,245,str(catalog::name[winner],"  胜"),gold,1);
            label(480,307,catalog::victory[winner],white);
        }
        label(480,367,"回车 再战    Esc 返回主界面",jade);
    }
}
