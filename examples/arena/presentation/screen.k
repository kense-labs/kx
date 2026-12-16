namespace screen;
import gfx;
import ui;
import os;
import std;
import math;
import examples.arena.presentation.catalog;
import examples.arena.domain.duel;
import examples.arena.presentation.motion;

let gold = ui::rgb(255,217,72);
let white = ui::rgb(255,249,222);
let jade = ui::rgb(119,255,231);
let red = ui::rgb(255,125,84);
let ink = ui::rgba(7,5,27,221);
let factions: const u8[:][4] = ["魏","蜀","吴","群雄"];
let maps: const u8[:][duel::STAGES] = ["虎牢关","官渡","长坂坡","赤壁","青砖地牢","铜雀台"];
let choices: const u8[:][3] = ["单人切磋","创建房间","加入房间"];
var c: ui::Context = ui::Context { 0 };
var fonts: ui::Font[3] = [ui::Font { 0 }; 3];
var art: gfx::Texture[36] = [gfx::Texture { 0 }; 36];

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
    // Bake only characters used by the interface, including move names.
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
    assert(ui::bake(atlas,2.0));
    c=ui::create_context(fonts[0]);
    let files:const u8[:][36]=[
        "title","clouds","room","supplies","azure","emerald","faces-a","faces-b",
        "cast-0","cast-1","cast-2","cast-3","cast-4","cast-5","cast-6","cast-7",
        "cast-8","cast-9","cast-10","cast-11","cast-12","cast-13","cast-14","cast-15",
        "cast-16","cast-17","cast-18",
        "stage0","stage1","stage2","stage3","stage4","stage5","azure-face","brush","impact",
    ];
    for i in files.len {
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
// Three rows per fighter, with the left-facing frames in reverse order.
// Two larger characters have dedicated sheets outside the paired roster.
fn figure(n:i64,x:i64,foot:i64,h:i64,dir:i64,pose:i64,tint:ui::Color) {
    let left:bool[40]=[false,true,false,true,true,false,false,true,false,true,
        false,true,false,true,true,false,true,false,true,true,
        false,false,true,false,true,true,false,true,false,true,
        false,true,false,true,true,false,false,true,false,true];
    let mirror=dir<0 || (dir==0 && left[n]);
    let col=if mirror {7-pose%4} else {pose%4};
    let offset:i64[12]=[0,-5,28,12,5,3,0,-8,0,5,12,6];
    let cx=x+dir*offset[pose];
    if n==10||n==12 {
        let w=h*512/298;
        let height=h*416/298;
        let img=ui::subimage_id(art[if n==10 {4} else {5}].id,4096,1248,ui::rect(col*512,pose/4*416,512,416));
        ui::draw_image(c,bounds(cx-w/2,foot-height+2,w,height),img,tint);
    } else {
        let index=if n<10 {n} else {if n==11 {10} else {n-2}};
        let row=index%2*3+pose/4;
        let img=ui::subimage_id(art[8+index/2].id,2752,1584,ui::rect(col*344,row*264,344,264));
        let w=h*344/220;
        let height=h*264/220;
        ui::draw_image(c,bounds(cx-w/2,foot-height+3,w,height),img,tint);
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
        let idle=if focus&&ready {8} else {0};
        let size=if selected {if motion::hero(id) {160} else {173}} else {141};
        figure(id,x,y,size,0,idle,ui::rgb(255,255,255));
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
    label(480,317,"双击左右或按住 Shift 疾跑      跑动或跳起后按 J / U",white);
    label(480,352,"T  切换木桩（单人）      I  按住托管",white);
    if n>=0 {
        label(480,396,str(catalog::name[n],"    ",catalog::move[n],"    ",catalog::finish[n]),gold,1);
        route(364,447,n,step);
    }
    label(480,498,"F  全屏     B  配乐     M  总声音     Esc  返回",white);
    label(480,548,"F1  关闭说明    对战继续计时",jade);
}

fn shadow(x:i64,y:i64) {
    for i in 19 {
        let t=i-9;
        let w=(sqrt(100.0-t*t)*6.4) as! i64;
        box(x-w,y+t,w*2,1,ui::rgba(6,2,10,111));
        if i>2&&i<17 {box(x-w+9,y+t,w*2-18,1,ui::rgba(6,2,10,89));}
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
    ui::draw_image(c,bounds(ix,14,50,50),if n==10 {ui::texture_image(art[33])} else {icon},white);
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
        let ready=d[5]==0&&d[13]==0&&d[3]>=duel::skill(n).cost;
        box(origin-2,y-2,width+4,h+4,if j==1&&ready {jade} else {gold});
        box(origin,y,width,h,ui::rgb(116,22,35));
        box(edge,y,bar,h,if j==0 {ui::rgb(68,177,17)} else {ui::rgb(55,137,242)});
        box(edge,y,bar,4,if j==0 {ui::rgb(202,255,87)} else {jade});
        box(edge,y+h-2,bar,2,ui::rgba(11,23,28,120));
        if j==1 {
            let cost=duel::skill(n).cost*width/100;
            box(origin+(if side==0 {cost} else {width-cost}),y-1,2,h+2,white);
            if d[5]>0 {
                let locked=width*d[5]/duel::skill(n).cooldown;
                box(if side==0 {origin} else {origin+width-locked},y,locked,h,ui::rgba(14,15,38,181));
            }
        }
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

// Local timing deliberately leaves the center of a hit visible.
fn effect(row:i64,frame:i64,x:i64,y:i64,w:i64,h:i64,mirror:bool,tint:ui::Color) {
    if frame<0||frame>3 {return;}
    let col=if mirror {7-frame} else {frame};
    let img=ui::subimage_id(art[35].id,2496,1248,ui::rect(col*312,row*312,312,312));
    ui::draw_image(c,bounds(x-w/2,y-h/2,w,h),img,tint);
}

fn special(n:i64,x:i64,y:i64,dir:i64,age:i64,finish:bool) {
    let s=duel::skill(n);
    let colors:ui::Color[4]=[ui::rgb(84,148,255),ui::rgb(14,221,196),ui::rgb(255,86,26),ui::rgb(201,88,255)];
    let color=if n==10 {ui::rgb(62,197,255)} else {colors[s.faction]};
    let span=s.reach;
    let cx=x+dir*span;
    let cy=y-92;
    let style=if n==25 {4} else {s.style};
    if age<35 {
        burst(x+dir*40,cy,60-age,10,color);
        return;
    }
    let t=age-35;
    let size=if finish {11} else {6};
    if style==4 && n>=20 && n<30 {
        // Huang Gai starts close, Lu Xun starts behind the target, and
        // Zhou Yu rolls the front across the whole lane.
        for i in 4 {
            let slot=if n==21 {3-i} else {i};
            let elapsed=t-i*(if n==25 {36} else {26});
            let px=x+dir*(52+slot*(span-52)/3);
            let h=if n==24 {152} else {120+slot*24};
            if elapsed>=0 {effect(0,elapsed/57,px,y-h/2,112,h,dir<0,white);}
        }
    } else if style==8 || n==17 || n==30 || n==36 {
        effect(2,t/62,cx,y-156,181,289,dir<0,white);
        if finish && t>81 {effect(2,(t-81)/61,cx-dir*62,y-114,116,221,dir>0,white);}
    }
    if t<245 {
        if style==1||style==3||style==4&&(n<20||n>=30) {
            // Stagger the points in the fan. A volley descends across lanes.
            for i in 5 {
                let elapsed=t-i*21;
                if elapsed<0||elapsed>150 {continue;}
                let k=(i+2)%5-2;
                let offset=if style==1 {k*23} else {k*30-124};
                let start=x+dir*(56+elapsed/3+i*3);
                let end=cx+dir*(elapsed/4+27-i*5);
                if dir*(end-start)>0 {streak(start,cy+offset,end,cy+k*9,size/(i+4)+1,color);}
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
        } else if style==6 {
            for i in 5 {
                let dx=(i-2)*25;
                let dy=(i-2)*(i-2)*23;
                streak(cx+dx,cy+91,cx+dx+dir*32,cy+dy-134-t/5,size/2,color);
            }
        } else if style==2||style==7||style==9 {
            let reverse=style==7;
            effect(1,t/62,x+dir*(span-84),y-119,227,233,dir>0,white);
            if finish && t>62 {
                crescent(x,y,dir,span-14,(t-62)/3,!reverse,color,5);
            }
        }
    }
    if finish && t<265 {
        burst(cx,cy,41+t/2,14,if t<125 {gold} else {color});
    }
}

// The approach trail is behind the body. It disappears at contact.
fn trail(n:i64,x:i64,y:i64,h:i64,dir:i64,pose:i64,step:i64) {
    for i in 2 {
        let d=2-i;
        figure(n,x-dir*d*step,y,h,dir,pose,if d==1 {ui::rgba(133,235,255,72)} else {ui::rgba(111,187,255,38)});
    }
}

fn fighter(d:const i64[:],other:const i64[:],a:const motion::Track&,x:i64,y:i64,now:i64,blend:i64) {
    let n=d[8];
    let dir=if d[0]<other[0] {1} else {-1};
    let mode=d[6];
    let kind=a.move;
    let age=now-a.at;
    let active=age<motion::duration(kind)&&mode!=5;
    let role=catalog::role[n];
    let height=(if role=="titan" {190} else {if role=="sage" {165} else {176}})+(y-560)/14;
    let jump=a.from+(a.height-a.from)*blend/50;
    let foot=y-jump;
    let pose=motion::pose(a,n,now);
    let hit=now-a.hit;
    let flash=hit<82 && mode==5;
    let running=mode==duel::RUN;
    let lunging=active&&(kind==duel::RUSH||kind==duel::THRUST||kind==3);
    let reach=if active && pose==2 {10} else {0};
    let recoil=if mode==5 {duel::clamp(100-hit,0,100)/7} else {0};
    let center=x+dir*(reach-recoil);
    if running|| (lunging&&age<120) {
        trail(n,center,foot,height,dir,pose,if running {14} else {25});
        for i in 5 {
            let u=(now/4+31*i)%70;
            let px=x-dir*(44+u);
            let py=y-3-(i+3)*u/22;
            box(px,py,5+i,3,ui::rgba(246,219,158,122));
        }
    }
    figure(n,center,foot,height,dir,pose,if flash {ui::rgb(255,161,111)} else {ui::rgb(255,255,255)});
    if mode==4 && hit<165 {
        burst(x+dir*54,foot-98,29+hit/4,10,jade);
    }
    if kind==3 && age<405 {
        special(n,x,foot,dir,age,d[17]>0);
    } else if active && age>=25 && age<130 {
        let color=if kind==6 {ui::rgb(255,152,40)} else {ui::rgb(68,204,255)};
        let span=if n==12 {160} else {134};
        if kind==duel::SWEEP {
            for i in 2 {
                streak(x+dir*26,foot-16-i*13,x+dir*(116+age/3),foot-28+i*6,2,color);
            }
        } else if kind==duel::AIR_STRIKE {
            streak(x+dir*55,foot-143,x+dir*(96+age/4),foot+6,3,color);
        } else if kind==duel::THRUST||kind==duel::RUSH||role=="rider"&&kind==2 {
            for i in 3 {
                streak(x+dir*(52+age/4),foot-77-i*15,x+dir*(span+age/5-i*7),foot-91,2,color);
            }
        } else if kind==6 {
            effect(1,(age-25)/29,x+dir*70,foot-111,205,212,dir>0,white);
        } else {
            crescent(x,foot,dir,span,age*2/3,a.chain==2,color,4);
        }
    }
    if d[14]>1 && d[15]>0 {
        let lift=if d[17]>0 {116} else {79};
        label(duel::clamp(x-dir*26,82,878),foot-height-lift,str(d[14]," HIT"),gold,if d[17]>0 {2} else {1});
    }
}

fn spark(x:i64,y:i64,age:i64,heavy:bool) {
    let size=if heavy {140} else {99};
    effect(3,age/38,x,y,size,size,false,white);
}

fn pickup(s:const i64[:],now:i64) {
    let item=s[49];
    if item==0 || s[50]!=0 {return;}
    let x=s[51];
    let y=s[52]*4/3;
    let bob=(sin(now/193.0)*4.0) as! i64;
    for i in 7 {
        let w=21-(3-i)*(3-i);
        box(x-w,y-3+i,2*w,1,ui::rgba(4,3,7,133));
    }
    let icon=ui::subimage_id(art[3].id,480,160,ui::rect((item-1)*160,0,160,160));
    ui::draw_image(c,bounds(x-26,y-62+bob,52,52),icon,white);
}

// Sparse, stage-specific weather. Keep motion behind the fighters.
fn weather(map:i64,t:i64) {
    if map==2 {
        for i in 61 {
            let x=(i*379+994-(t/6)%994)%994;
            let y=(i*i*83+t)%722;
            ui::stroke_line(c,ox+x,oy+y,ox+x-3,oy+y+14,1.0,ui::rgba(185,230,255,77));
        }
        for i in 9 {
            let u=(t/31+i*13)%38;
            ui::stroke_circle(c,bounds(39+i*101-u/2,447+i*53%244,u,2+u/5),1.0,ui::rgba(159,209,243,74));
        }
    } else if map==4||map==5 {
        for i in 21 {
            let x=if map==4 {176+(i*137+t/36)%235} else {(i*37+t/22)%955};
            let y=111+(i*i*17+t/41)%298;
            box(x,y,2,2,ui::rgba(254,245,172,122));
        }
    } else if map==3 {
        for i in 39 {
            let x=(i*233+t/11)%960;
            let y=416-(i*i*31+t/(8+i%5))%417;
            box(x,y,2,3+i%3,ui::rgba(255,138,47,185));
        }
    } else {
        for i in 12 {
            let x=(i*257+t/(10+i))%974;
            let y=(i*i*47+t/(23+i))%603;
            let bend=(sin(t/175.0+i)*6.0) as! i64;
            ui::fill_triangle(c,ox+x,oy+y,ox+x+11,oy+y+bend,ox+x+6,oy+y+4,if map==1 {ui::rgba(255,173,38,186)} else {ui::rgba(201,70,32,189)});
        }
    }
}

fn battle(s:const i64[:],actors:const motion::Track[:],xy:const i64[:],now:i64,blend:i64,shake:i64,line:i64,endAge:i64,finishing:bool) {
    let a=s[13..31];
    let b=s[31..49];
    let pan=(960-xy[0]-xy[2])/42;
    ui::draw_image(c,bounds(-28+pan+shake,-15,1016,762),ui::texture_image(art[27+s[3]]),ui::rgb(235,234,244));
    weather(s[3],now);
    let finish=if a[17]>b[17] {a[17]} else {b[17]};
    if finish>6 {box(0,0,960,720,ui::rgba(13,6,34,((finish-6)*14) as! u8));}
    shadow(xy[0],xy[1]);shadow(xy[2],xy[3]);
    pickup(s,now);
    let front=if xy[1]>xy[3] || (xy[1]==xy[3] && b[6]==5) {0} else {1};
    for i in 2 {
        let side=if i==0 {1-front} else {front};
        fighter(if side==0 {a} else {b},if side==0 {b} else {a},actors[side],xy[side*2],xy[side*2+1],now,blend);
    }
    for i in 2 {
        let age=now-actors[i].hit;
        if age<152 && actors[i].last==5 {
            let other=actors[1-i].move;
            let level=if other==duel::SWEEP {44} else {92};
            let dx=if xy[2*i]<xy[2-2*i] {19} else {-19};
            spark(xy[2*i]+dx,xy[2*i+1]-level-actors[i].height,age,other==6||other==3);
        }
    }
    hud(a,0);hud(b,1);
    let seconds=(duel::LIMIT-s[11]+19)/20;
    label(480,8,str(seconds),if seconds>10 {gold} else {red},2);
    if s[1]==2 && seconds==10 {
        ui::draw_image(c,bounds(401,110,158,75),ui::subimage_id(art[34].id,1672,941,ui::rect(360,484,960,456)),white);
    }
    if line>=0 && s[1]==2 {
        label(480,663,if finishing {catalog::finish[line]} else {catalog::move[line]},gold,1);
    }
    if s[1]==1 {
        ui::draw_image(c,bounds(287,141,386,111),ui::subimage_id(art[34].id,1672,941,ui::rect(0,0,1672,483)),white);
        label(480,263,maps[s[3]],white,1);
        label(480,303,str((s[4]+999)/1000),gold,2);
    }
    if s[1]==3 {
        if endAge<590 {label(480,226,if a[2]==0||b[2]==0 {"K.O."} else {"TIME UP"},gold,2);return;}
        panel(204,244,552,153);
        if s[12]==3 {label(480,270,"平局",gold,1);}
        else {
            let winner=if s[12]==1 {a[8]} else {b[8]};
            label(480,270,str(catalog::name[winner],"  胜"),gold,1);
        }
        label(480,341,"回车 再战    Esc 返回主界面",jade);
    }
}
