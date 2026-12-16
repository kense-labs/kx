// Browser adapter: forward buttons, display the authoritative KRun snapshot.
const $ = id => document.getElementById(id)
const factions = ['魏','蜀','吴','群雄'], files = ['wei','shu','wu','qun']
const maps = ['虎牢关','官渡','长坂坡','赤壁']
const colors = ['#3d73b1','#1b956a','#dc402b','#8b4dba']
const names = [
  '曹嵩岳','夏侯凌','徐朔','甄霜','韩铁山','荀观','典崇','张寒鸦','于拓','曹怀瑾',
  '赵云骁','姜行舟','关岳','柳青鸾','黄松年','诸葛衡','张震川','马绮','廖峰','刘景初',
  '孙凌绯','陆清和','甘烈','乔映雪','程沧海','顾砚','丁魁','凌烟','周骁','孙望舒',
  '吕玄骥','袁彻','高峻','貂月','卢北辰','陈玄机','牛猛','祝丹霞','臧野','公孙曜'
]
const skills = [
 '玄甲镇岳','苍狼突阵','碎垒','霜天落','铁壁横江','绝策','撼城','夜渡','鹰扬','孤城诀',
 '青龙震','流云步','破关','飞岚','山河引','锁星','崩山','逐影','凌霄','背水',
 '凤鸣','踏浪','裂潮','寒汐','赤焰连天','封江','惊涛','掠影','焚空','余烬',
 '霸王啸','奔雷','破军','冷月','卷沙','乱心','蛮王怒','逐日','苍鹰坠','无双'
]
const effects = ['震慑 0.45 秒','突进 105，击退 70','击穿防御','远袭并减速 1.5 秒','覆盖整条纵深','封锁绝技 1.75 秒','近身击退 145','瞬移至对手身侧','命中跃起的对手','体力越低，伤害越高']
const bonuses = ['获得 9 点护甲','回复 7 点体力','削减对方 18 点气','加速 2 秒']
const faction = id => Math.floor(id/10)
const pos = i => (i%2)*100+'% '+Math.floor(i/2)*100+'%'
let choice=0, arena=0, slot=0, ready=false, op=1, seq=0, phase=-1, exiting=false
let held=0, taps=0, skillsData, lastEpoch=-1, seen=false, lastTick=-1
const id=crypto.getRandomValues(new Uint32Array(1))[0]+1
function portrait(el,n,large=false){
  const f=faction(n), i=n%10-1
  el.style.backgroundImage='url(/'+(i<0?'heroes':files[f])+'.jpg)'
  const width=el.clientWidth||100, height=el.clientHeight||100
  const ratio=i<0?0.375:1
  const w=Math.max(width,height*ratio), h=w/ratio
  const x=i<0?f:i%3, y=i<0?0:Math.floor(i/3)
  el.style.backgroundSize=w*(i<0?4:3)+'px '+h*(i<0?1:3)+'px'
  el.style.backgroundPosition=(-x*w+(width-w)*.5)+'px '+(-y*h+(height-h)*(i<0?.28:.4))+'px'
}
function select(n){
  choice=n
  const f=faction(n), i=n%10
  $('number').textContent=factions[f]+'　 /　武将 '+String(n+1).padStart(2,'0')
  $('name').textContent=names[n]
  $('move').textContent='绝技　'+skills[n]
  $('effect').textContent=effects[i]+'。命中后'+bonuses[f]+'。'
  const [reach,damage,cost,cd]=skillsData[n]
  $('stats').innerHTML='伤害 <b>'+damage+'</b> 距离 <b>'+reach+'</b> 气 <b>'+cost+'</b> 冷却 <b>'+cd/20+'s</b>'
  portrait($('art'),n,true)
  factions.forEach((_,j)=>$('factions').children[j].classList.toggle('active',j===f))
  Array.from($('roster').children).forEach((b,j)=>{
    b.classList.toggle('active',i===j)
    b.lastChild.textContent=names[f*10+j]
    portrait(b.firstChild,f*10+j)
  })
}
function mapSelect(n){
  arena=n
  Array.from($('maps').children).forEach((b,i)=>b.classList.toggle('active',n===i))
}
function button(container,cls,html,action){
  const b=document.createElement('button')
  b.className=cls
  b.innerHTML=html
  b.onclick=action
  $(container).append(b)
  return b
}
function menu(){
  factions.forEach((f,i)=>button('factions','',f,()=>{if(!ready)select(i*10)}))
  for(let i=0;i<10;i++) button('roster','pick','<i></i><span></span>',()=>{if(!ready)select(faction(choice)*10+i)})
  maps.forEach((name,i)=>{
    const b=button('maps','map','<i></i><span>'+name+'</span>',()=>{if(slot===1&&!ready)mapSelect(i)})
    b.firstChild.style.backgroundPosition=pos(i)
  })
  select(0);mapSelect(0)
  $('ready').onclick=()=>{if(slot)ready=!ready;else{exiting=false;op=1}}
  $('leave').onclick=()=>{ready=false;exiting=true;op=2;resetInput()}
  window.addEventListener('resize',()=>{if(!$('lobby').hidden) select(choice)})
}
const keys={KeyA:1,KeyD:2,KeyW:4,KeyS:8,KeyJ:16,KeyK:32,KeyL:64,KeyI:256,Space:128,
  ArrowLeft:1,ArrowRight:2,ArrowUp:4,ArrowDown:8}
function down(bit){held|=bit;taps|=bit}
function resetInput(){held=0;taps=0}
window.addEventListener('blur',resetInput)
window.addEventListener('keydown',e=>{
  if(keys[e.code]&&phase===2){e.preventDefault();if(!e.repeat)down(keys[e.code])}
})
window.addEventListener('keyup',e=>{held&=~keys[e.code]})
document.querySelectorAll('[data-bit]').forEach(b=>{
  b.onpointerdown=e=>{b.setPointerCapture(e.pointerId);down(+b.dataset.bit)}
  b.onlostpointercapture=()=>{held&=~b.dataset.bit}
})
function lobby(s){
  if(slot!==1)mapSelect(s[3])
  const seat=(p,k)=>'<div class="seat '+(slot===p?'me':'')+'"><b>P'+p+'</b>'+
    (s[k]?names[s[k+1]]:'等待加入')+'<small>'+(s[k]?(s[k+2]?'已准备':'选将中'):'空席')+'</small></div>'
  $('sides').innerHTML=seat(1,5)+seat(2,8)
  $('mapHint').textContent=slot===1?'由你选择战场':'由 P1 选择战场'
  $('hint').textContent=!slot?'当前为观战席':ready?'已锁定，等待对手准备':'选择武将，然后准备出战'
  $('ready').textContent=!slot?'加入席位':ready?'取消准备':'准备出战'
  $('ready').disabled=!slot&&s[5]&&s[8]
  for(const b of document.querySelectorAll('#maps button')) b.disabled=slot!==1||ready
}
function hud(el,p,d){
  const [,,hp,spirit,,cd,,,n,,shield,haste,slow,seal,chain]=d
  const status=[shield?'甲 '+shield:'',haste?'疾行':'',slow?'减速':'',seal?'封技':'',chain>1?chain+' 连击':''].filter(Boolean).join(' · ')
  el.innerHTML='<b>P'+p+'　'+names[n]+'　'+hp+'</b> <small>'+status+'</small>'+
    '<div class="bar"><i style="width:'+hp+'%"></i></div><div class="bar spirit"><i style="width:'+spirit+'%"></i></div><small>'+
    skills[n]+'　'+(cd?(cd/20).toFixed(1)+'s':spirit>=skillsData[n][2]?'就绪':'蓄气')+'　气 '+spirit+'</small>'
}
// Articulated SVG rig. Simulation positions and poses are supplied by K.
function actor(d,other,p,tick){
  const [x,y,hp,,lock,,mode,jump,n]=d
  const facing=(x===other[0]?p===1:x<other[0])?1:-1
  const stride=mode===1?Math.sin(tick*1.35)*30:0
  const lift=jump?4*jump*(14-jump)*.55:0
  const hit=mode===5, special=mode===3, strike=mode===2||special, guard=mode===4
  const swing=strike?Math.max(0,lock-2)*6-35:0
  const f=faction(n), color=colors[f], heavy=[0,2,4,6,8].includes(n%10)
  const lean=hit?-18:guard?-8:strike?14:3
  const bodyY=guard?9:Math.sin(tick*.32)*1.8
  const arm=guard?-71:strike?swing:10-stride*.5
  const text=special?skills[n]:guard?'御':hit?'受击':'P'+p
  const ornament=heavy?'<path fill="#271b1c" d="M-12 -113L5 -100 18 -104 9 -80-4 -90Z"/>':''
  const crest=f===3?'<path stroke="#c43443" stroke-width="7" fill="none" d="M0 -147Q-26 -213 -99 -155M0 -147Q-57 -200 -89 -122"/>':''
  const flash=hit?'<circle cy="-77" r="53" fill="url(#glow)"/>':''
  const arc=strike?'<path d="M35 -145 Q'+(special?245:150)+' -72 44 -20 Q'+(special?165:110)+' -80 35 -145" fill="'+(special?'#fff1ac':'#f8eee0')+'" opacity=".9"/>':''
  const shield=guard?'<ellipse cx="38" cy="-80" rx="24" ry="70" fill="#65e6fc44" stroke="#b2f3ff" stroke-width="3"/>':''
  return '<g transform="translate('+x+' '+y+')"><ellipse rx="62" ry="12" fill="#130f17" opacity=".45"/>'+
    '<g transform="translate(0 '+(-lift)+')"><text text-anchor="middle" y="-191" font-size="18" font-weight="bold" fill="#fff2c9" stroke="#171420" stroke-width="4" paint-order="stroke">'+text+'</text>'+
    '<g color="'+color+'" transform="scale('+facing+' 1) rotate('+(hp?0:-76)+')">'+
    '<path d="M-14 -102Q-48 -97 -93 '+(-66+stride*.3)+'L-72 -48-104 -19Q-47 -12 2 -70Z" fill="currentColor" stroke="#201a24" stroke-width="3"/>'+
    '<use href="#boot" transform="translate(-12 -54) rotate('+(jump?48:22+stride)+')"/>'+
    '<use href="#boot" transform="translate(12 -54) rotate('+(jump?-43:-18-stride)+')"/>'+
    '<g transform="translate(0 '+bodyY+') rotate('+lean+' 0 -50)">'+
    '<use href="#arm" transform="translate(7 -90) rotate('+(guard?-55:25+stride)+')"/>'+
    '<use href="#chest"/><use href="#face"/>'+ornament+crest+
    '<use href="#arm" transform="translate(-14 -88) rotate('+arm+')"/>'+arc+shield+flash+'</g></g></g></g>'
}
function match(s){
  const tick=s[11], winner=s[12], a=s.slice(13,29), b=s.slice(29,45)
  $('arena').style.backgroundPosition=pos(s[3])
  if(tick!==lastTick){
    lastTick=tick
    $('clock').textContent=Math.ceil((1200-tick)/20)
    hud($('one'),1,a);hud($('two'),2,b)
    const left=actor(a,b,1,tick),right=actor(b,a,2,tick)
    $('actors').innerHTML=a[1]>b[1]?right+left:left+right
  }
  $('callout').hidden=phase===2
  if(phase===1)$('callout').textContent=maps[s[3]]+'　'+Math.max(1,Math.ceil(s[4]/1000))
  if(phase===3&&!$('again')){
    $('callout').textContent=winner===3?'平局':names[winner===1?a[8]:b[8]]+' · 胜'
    button('callout','','返回选将',()=>{seen=true;render(s)}).id='again'
  }
}
function render(s){
  const old=phase
  phase=s[1];slot=s[0]
  if(phase!==old||lastEpoch!==s[2]){
    resetInput();ready=false;lastTick=-1;seen=false;lastEpoch=s[2]
    $('callout').replaceChildren()
  }
  const show=phase===0||(phase===3&&seen)
  $('match').hidden=show;$('lobby').hidden=!show
  $('network').textContent=slot?'已连接　/　P'+slot:'已连接　/　观战'
  $('note').textContent=location.host+'　·　同一局域网的另一台设备打开本页即可加入'
  $('leave').disabled=!slot
  if(show){if(old!==phase||seen&&$('again')){select(choice);$('callout').replaceChildren()}lobby(s)}
  else match(s)
}
async function poll(){
  const command=op, bits=held|taps
  taps=0;op=0
  try{
    const response=await fetch('/sync/'+[id,++seq,command,choice,arena,+ready,bits].join(','),{signal:AbortSignal.timeout(1800)})
    if(!response.ok)throw Error()
    const state=await response.json()
    if(!slot&&state[0]===2&&choice===0)select(10)
    render(state)
    if(!slot&&!exiting&&(!state[5]||!state[8])&&phase===0)op=1
  }catch(e){
    $('network').textContent='连接中断 · 正在重试'
    if(command&&op===0)op=command
    resetInput()
  }
  setTimeout(poll,phase===2?25:130)
}
fetch('/skills').then(r=>r.json()).then(data=>{skillsData=data;menu();poll()})
