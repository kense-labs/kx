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
var art: gfx::Texture[10] = [gfx::Texture { 0 }; 10];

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
    let files: const u8[:][10] = ["title","clouds","room","stages","officers","officers-r","guan","guan-r","faces-a","faces-b"];
    for i in 10 {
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
    label(480,671,"方向键选择    回车确认    F 全屏    M 声音    Esc 返回",white);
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
    let mirror=dir!=0 && ((dir<0)!=left[n]);
    let tint=if flashing {ui::rgba(255,164,112,255)} else {ui::rgb(255,255,255)};
    if n==12 {
        let widths:i64[6]=[173,244,285,244,171,231];
        let heights:i64[6]=[202,158,140,173,206,174];
        let w=widths[pose]*h/202;
        let height=heights[pose]*h/202;
        let sx=if mirror {960-pose%3*320-widths[pose]} else {pose%3*320};
        let img=ui::subimage_id(art[if mirror {7} else {6}].id,960,640,ui::rect(sx,pose/3*320,widths[pose],heights[pose]));
        let shift=if pose==2 {dir*w/9} else {0};
        ui::draw_image(c,bounds(x+shift-w/2,foot-height,w,height),img,tint);
    } else {
        let col=if mirror {9-n%10} else {n%10};
        let img=ui::subimage_id(art[if mirror {5} else {4}].id,1600,800,ui::rect(col*160,n/10*200,160,200));
        ui::draw_image(c,bounds(x-h*2/5,foot-h,h*4/5,h),img,tint);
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
    let mine=if s[0]==1 {jade} else {red};
    box(0,0,960,60,ink);
    label(111,13,"武将选择",gold,1);
    for i in 4 {
        if group==i { box(261+i*103,51,96,4,gold); }
        label(312+i*103,12,factions[i],if i==group {gold} else {white},1);
    }
    label(814,18,"Q / E   切换阵营",jade);
    for i in 10 {
        let id=group*10+i;
        let x=96+i%5*192;
        let y=242+i/5*237;
        let focus=id==choice;
        let selected=focus||id==other;
        shadow(x,y);
        figure(id,x,y,if selected {180} else {153},0,0,false);
        label(x,y+5,catalog::name[id],if selected {gold} else {white});
        let bob=(sin(now/130.0)*3.0) as! i64;
        if selected {
            let marker=if focus&&other==choice {"1P 2P"} else {if focus==(s[0]==1) {"1P"} else {"2P"}};
            label(x,y+28+bob,marker,if focus {mine} else {gold},1);
        }
    }
    box(0,545,960,175,ink);box(0,545,960,2,gold);
    label(135,557,str(s[0],"P  ",catalog::name[choice]),mine,1);
    label(135,602,catalog::move[choice],gold);
    route(24,633,choice,0);
    label(480,557,str("「",catalog::select_line[choice],"」"),gold);
    label(480,595,str("<  ",maps[map],"  >"),white,1);
    label(480,636,if s[0]==1 {"Tab  切换战场"} else {"由房主选择战场"},jade);
    label(818,557,str(if s[s.len-1]==2 {"木桩"} else {if s[s.len-1]==1 {"AI"} else {if s[0]==1 {"2P"} else {"1P"}}},"  ",catalog::name[other]),white,1);
    label(818,601,if s[if s[0]==1 {10} else {7}]==1 {"已准备"} else {"选将中"},jade);
    panel(703,630,224,44);
    label(818,640,if ready {"取消准备"} else {"回车  准备出战"},gold);
    label(480,686,if s[s.len-1]>0 {"T 切换木桩    H 逐段连招    前J = 朝对手 + J    下J = S + J    Esc 返回"} else {"方向键选将    H 逐段连招    前J = 朝对手 + J    下J = S + J    Esc 返回"},white);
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
    let x=if side==0 {20} else {548};
    let n=d[8];
    let tint=if side==0 {jade} else {red};
    let face=faces[n];
    let cell=if face<16 {face} else {face-16};
    let cols:i64=if face<16 {4} else {6};
    let src=ui::rect(cell%cols*84+1,cell/cols*84+1,82,82);
    let icon=ui::subimage_id(art[if face<16 {8} else {9}].id,(cols*84) as u16,336,src);
    let ix=if side==0 {x} else {x+321};
    let left=if side==0 {x+76} else {x};
    panel(ix-3,12,74,74);
    ui::draw_image(c,bounds(ix,15,68,68),icon,white);
    box(left-3,10,319,42,ui::rgba(12,6,20,131));
    label(left+23,11,if side==0 {"1P"} else {"2P"},tint,1);
    label(left+108,11,catalog::name[n],gold,1);
    label(left+219,18,catalog::move[n],white);
    label(left+297,18,str(d[2]),white);
    for j in 2 {
        let y=50+j*22;
        let width=if j==0 {313} else {195};
        let h=if j==0 {14} else {9};
        let origin=if side==0 {left} else {left+313-width};
        let bar=d[2+j]*width/100;
        let edge=if side==0 {origin} else {origin+width-bar};
        box(origin-4,y-4,width+8,h+8,ink);
        box(origin-2,y-2,width+4,h+4,gold);
        box(origin,y,width,h,ui::rgb(116,22,35));
        box(edge,y,bar,h,if j==0 {ui::rgb(68,177,17)} else {ui::rgb(55,137,242)});
        box(edge,y,bar,4,if j==0 {ui::rgb(202,255,87)} else {jade});
        box(edge,y+h-2,bar,2,ui::rgba(11,23,28,120));
    }
    route(x,96,n,d[16]);
    let info:u8[>..]=if d[13]>0 {"封技"} else {if d[5]>0 {str("冷却 ",(d[5]+19)/20,"s")} else {if d[3]<duel::skill(n).cost {"气力不足"} else {"绝技就绪"}}};
    box(x+230,96,159,28,ink);
    label(x+314,98,info,gold);
    label(if side==0 {left+262} else {left+60},67,str("气",d[3]," 甲",d[10]),white);
    if d[16]>0 {label(x+113,128,str("连招 ",d[16]," / 4"),gold);}
}
fn arc(x:i64,y:i64,dir:i64,span:i64,progress:i64,hot:bool) {
    // Taper the trail at both ends. Segments follow the leading edge.
    for i in 23 {
        let u=i/22.0;
        let k=1.0-u;
        let px=ox+x+dir*((span*(1.0-k*k*k)-k*k*72.0) as! i64);
        let py=oy+y-260+((u*u*206.0+progress*u) as! i64);
        let width=(sin(u*3.14159)*14.0) as! i64;
        let v=(i+1)/22.0;
        let q=1.0-v;
        let nx=ox+x+dir*((span*(1.0-q*q*q)-q*q*72.0) as! i64);
        let ny=oy+y-260+((v*v*206.0+progress*v) as! i64);
        ui::stroke_line(c,px,py,nx,ny,width+5,if hot {ui::rgba(255,99,22,150)} else {ui::rgba(39,199,255,158)});
        ui::stroke_line(c,px,py,nx,ny,width+1,if hot {gold} else {jade});
        ui::stroke_line(c,px,py,nx,ny,4.0,white);
    }
}
fn fighter(d:const i64[:],other:const i64[:],side:i64,x:i64,y:i64,t:i64) {
    let n=d[8];
    let dir=if d[0]<other[0] {1} else {-1};
    let mode=d[6];
    let attack=mode==2 || mode==3 || mode==6;
    let height=if catalog::role[n]=="titan" {244} else {228};
    let jump=d[7]*(14-d[7])*2;
    let foot=y-jump;
    shadow(x,y);
    let pose=if mode==6 {3} else {mode};
    let lunge=if attack {dir*duel::clamp(d[4]*4,5,27)} else {0};
    if mode==1 {
        for i in 4 {box(x-dir*(44+i*8),y-3-(t/25+3*i)%16,7,4,ui::rgba(255,221,167,145));}
    }
    figure(n,x+lunge,foot,height,dir,pose,mode==5&&d[9]>0);
    if mode==4 {ui::stroke_circle(c,bounds(x-76,foot-182,152,152),4.0,jade);}
    if attack {
        let span=if mode==3 {duel::skill(n).reach} else {if n==12 {170} else {132}};
        arc(x,foot,dir,span,d[4]*4,mode==3);
    }
    if mode==5 && d[9]>0 && d[2]>0 {
        for i in 12 {
            let angle=i*0.524+t/200.0;
            let len=if i%2==0 {61} else {34};
            let dx=(cos(angle)*len) as! i64;
            let dy=(sin(angle)*len) as! i64;
            ui::fill_triangle(c,ox+x-6,oy+foot-101,ox+x+6,oy+foot-91,ox+x+dx,oy+foot-96+dy,if i%2==0 {gold} else {white});
        }
        ui::fill_circle(c,bounds(x-12,foot-108,24,24),white);
    }
    if d[2]>0 {
        label(duel::clamp(x,60,900),foot-height-38,if side==0 {"1P"} else {"2P"},if side==0 {jade} else {red});
    }
    if d[14]>1 && d[15]>0 {label(if side==0 {110} else {850},180,str(d[14]," HIT"),gold,1);}
}
fn pickup(s:const i64[:]) {
    let item=s[49];
    if item==0 || s[50]!=0 {return;}
    let x=s[51];
    let y=s[52]*4/3;
    let names:const u8[:][4]=["","酒葫芦","包子","护符"];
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
    label(x,y+4,names[item],tint);
}
fn battle(s:const i64[:],local:i64,x1:i64,y1:i64,x2:i64,y2:i64,now:i64,shake:i64,line:i64) {
    let a=s[13..31];
    let b=s[31..49];
    let src=ui::rect(s[3]%2*724,s[3]/2*543,724,543);
    ui::draw_image(c,bounds(-6+shake,-5,972,730),ui::subimage_id(art[3].id,1448,1086,src),ui::rgb(255,255,255));
    if a[17]>6||b[17]>6 { box(0,0,960,720,ui::rgba(15,3,27,136)); }
    pickup(s);
    if y1<y2 || (y1==y2 && b[6]!=5) { fighter(a,b,0,x1,y1,now);fighter(b,a,1,x2,y2,now); }
    else { fighter(b,a,1,x2,y2,now);fighter(a,b,0,x1,y1,now); }
    hud(a,0);hud(b,1);
    label(482,12,"TIME",jade);
    label(484,39,str((1200-s[11]+19)/20),gold,2);
    label(484,109,maps[s[3]],white);
    if line>=0 {
        panel(262,165,436,52);label(480,174,str(catalog::name[line],"  ",catalog::skill_line[line]),gold,1);
    }
    let me=if local==1 {a} else {b};
    let gap=duel::distance(a[0]-b[0]);
    let depth=duel::distance(a[1]-b[1]);
    let hint=if depth>42 {"上下移动，靠近同一条线"} else {if gap>134 {"靠近对手"} else {"可连招"}};
    box(0,680,960,40,ink);
    label(146,688,if me[9]>0 {"受击中"} else {hint},if gap<=134&&depth<=42 {jade} else {gold});
    label(594,688,"J 轻击   U 重击   L 绝技   H 连招   K 跳   空格 防御   I 托管   Esc 返回",white);
    if s[s.len-1]>0 {label(480,137,if s[s.len-1]==2 {"T 木桩"} else {"T 练习"},gold);}
    for side in 2 {
        let d=if side==0 {a} else {b};
        if d[17]>0 {
            panel(344,242+side*48,272,46);
            label(482,247+side*48,catalog::finish[d[8]],gold,1);
        }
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
