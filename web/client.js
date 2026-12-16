// Browser adapter: forward buttons, display the authoritative KRun snapshot.
const $ = id => document.getElementById(id)
const factions = ['魏','蜀','吴','群雄'], files = ['wei','shu','wu','qun']
const maps = ['虎牢关','官渡','长坂坡','赤壁']
const names=[],skills=[],extras=[3,7,13,17,20,23,27,33,37]
const endings=['追伤','震慑','回血','护甲','削气','减速','击退','封技']
function combo(n,progress=0){
  const route=String(skillsData[n][5])+'5'
  const keys=['','J','U','前J','↓J','L']
  const touch=['','击','重','前击','↓击','技']
  const labels=matchMedia('(pointer:coarse)').matches?touch:keys
  return Array.from(route,(v,i)=>'<kbd class="'+(i<progress?'done':i===progress?'next':'')+'">'+labels[v]+'</kbd>').join(' › ')
}
const effects = ['震慑 0.45 秒','突进 105，击退 70','击穿防御','远袭并减速 1.5 秒','覆盖整条纵深','封锁绝技 1.75 秒','近身击退 145','瞬移至对手身侧','命中跃起的对手','体力越低，伤害越高']
const bonuses = ['获得 9 点护甲','回复 7 点体力','削减对方 18 点气','加速 2 秒']
const faction = id => Math.floor(id/10)
const pos = i => (i%2)*100+'% '+Math.floor(i/2)*100+'%'
let choice=0, arena=0, slot=0, ready=false, op=1, seq=0, phase=-1, exiting=false
let held=0, taps=0, skillsData, lastEpoch=-1, seen=false, lastTick=-1
let sound
function cue(freq,end,length){
  if(!sound||sound.state!=='running')return
  const tone=sound.createOscillator(),gain=sound.createGain(),start=sound.currentTime
  tone.type='triangle'
  tone.frequency.setValueAtTime(freq,start)
  tone.frequency.exponentialRampToValueAtTime(end,start+length)
  gain.gain.setValueAtTime(.13,start)
  gain.gain.exponentialRampToValueAtTime(.001,start+length)
  tone.connect(gain).connect(sound.destination)
  tone.start();tone.stop(start+length)
}
function enableSound(){
  if(!window.AudioContext)return
  if(!sound)sound=new window.AudioContext()
  if(sound.state==='suspended')sound.resume()
}
document.addEventListener('pointerdown',enableSound)
document.addEventListener('keydown',enableSound)
const id=crypto.getRandomValues(new Uint32Array(1))[0]+1
function portrait(el,n){
  const f=faction(n), extra=extras.indexOf(n), i=extra>=0?extra:n%10-1
  el.style.backgroundImage='url(/'+(extra>=0?'extra':i<0?'heroes':files[f])+'.jpg)'
  const width=el.clientWidth||100, height=el.clientHeight||100
  const ratio=i<0?0.375:1
  const w=Math.max(width,height*ratio), h=w/ratio
  const x=i<0?f:i%3, y=i<0?0:Math.floor(i/3)
  el.style.backgroundSize=w*(i<0?4:3)+'px '+h*(i<0?1:3)+'px'
  el.style.backgroundPosition=(-x*w+(width-w)*.5)+'px '+(-y*h+(height-h)*(i<0?.28:.4))+'px'
}
function select(n){
  if(choice!==n)cue(520,820,.08)
  choice=n
  const f=faction(n), i=n%10
  $('number').textContent=factions[f]+'　 /　武将 '+String(n+1).padStart(2,'0')
  $('name').textContent=names[n]
  const [reach,damage,cost,cd,style,,finish,power,,,finisher]=skillsData[n]
  $('move').textContent=skills[n]+'　·　'+finisher
  const bonus=[power,power/20+'秒',power,power,power,power/10+'秒',power*10,power/10+'秒'][finish]
  $('route').innerHTML=combo(n)+'　'+endings[finish]+' +'+bonus
  $('route').title='前为朝向对手，↓为下方向。前三击连续命中后接绝技。'
  $('effect').textContent=(n===10?'突进后绕至敌后':effects[style])+'。命中后'+bonuses[f]+'。'
  $('stats').innerHTML=['伤害','距离','气','冷却'].map((label,j)=>
    '<span>'+label+' <b>'+[damage,reach,cost,cd/20+'s'][j]+'</b></span>').join('')
  portrait($('art'),n)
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
const keys={KeyA:1,KeyD:2,KeyW:4,KeyS:8,KeyU:512,KeyJ:16,KeyK:32,KeyL:64,KeyI:256,Space:128,
  ArrowLeft:1,ArrowRight:2,ArrowUp:4,ArrowDown:8}
function down(bit){held|=bit;taps|=bit}
function resetInput(){held=0;taps=0}
window.addEventListener('blur',resetInput)
window.addEventListener('keydown',e=>{
  if(!$('lobby').hidden){
    if(e.target.tagName==='BUTTON'&&e.code==='Space')return
    const moves={ArrowLeft:-1,ArrowRight:1,ArrowUp:5,ArrowDown:5,KeyA:-1,KeyD:1,KeyW:5,KeyS:5}
    if(moves[e.code]&&!ready){
      e.preventDefault()
      select(10*faction(choice)+(choice%10+moves[e.code]+10)%10)
    }
    if(!ready&&(e.code==='KeyQ'||e.code==='KeyE'))select((choice+(e.code==='KeyQ'?30:10))%40)
    if(e.code==='Enter'){e.preventDefault();if(!e.repeat)$('ready').click()}
    return
  }
  if(phase===3&&e.code==='Enter'){e.preventDefault();$('again')?.click();return}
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
  Array.from($('roster').children).forEach((b,i)=>{
    const n=faction(choice)*10+i
    b.dataset.seats=[s[5]&&s[6]===n?'1P':'',s[8]&&s[9]===n?'2P':''].filter(Boolean).join(' ')
  })
  $('mapHint').textContent=slot===1?'由你选择战场':'由 P1 选择战场'
  const guide=matchMedia('(pointer:coarse)').matches?'点选武将 · 前指朝对手方向':'方向键选将 · Q / E 换阵营 · 回车准备'
  $('hint').textContent=!slot?'当前为观战席':ready?'已锁定，等待对手准备':guide
  $('ready').textContent=!slot?'加入席位':ready?'取消准备':'准备出战'
  $('ready').disabled=!slot&&s[5]&&s[8]
  for(const b of document.querySelectorAll('#maps button')) b.disabled=slot!==1||ready
}
// Independent artist-authored poses. Each source rectangle is anchored at
// ground level rather than stretching the previous pose into the next.
const sheets={
 guard:[[29,14,336,460],[543,62,357,407],[995,99,536,368],[12,567,493,422],[577,609,344,380],[1024,582,424,407]],
 rider:[[46,17,313,463],[530,66,398,409],[999,114,528,360],[16,561,464,427],[564,597,399,392],[1058,554,390,436]],
 sage:[[111,16,230,465],[542,60,366,412],[1015,92,507,381],[38,536,460,461],[592,624,337,368],[1084,579,378,415]],
 titan:[[92,16,292,470],[544,56,397,425],[985,84,544,397],[44,522,454,475],[609,603,313,395],[1071,575,401,426]],
 veteran:[[70,43,369,434],[528,81,437,386],[1029,122,497,331],[27,560,482,417],[568,575,374,398],[1034,566,449,414]]
}
const art={}
for(const role in sheets){
  const picture=new Image()
  picture.src='/'+role+'.webp'
  art[role]=picture
}
const field=$('field'),ctx=field.getContext('2d')
const accents=['#8af4ff','#ffbb77']
let fighters=[],bursts=[],received=0,shake=0
function hud(el,p,d){
  const [,,hp,spirit,,cd,,,n,,shield,haste,slow,seal,chain,,progress,finish]=d
  const status=[shield?'甲 '+shield:'',haste?'疾行':'',slow?'减速':'',seal?'封技':''].filter(Boolean).join(' · ')
  if(el.dataset.hero!==String(n)){
    el.dataset.hero=n
    el.innerHTML='<div class="icon"></div><div class="gauge"><div class="line"><b>P'+p+'　'+names[n]+'</b><em></em></div><div class="bar"><i></i></div><div class="bar spirit"><i></i></div><small></small><div class="steps"></div></div>'
  }
  const icon=el.querySelector('.icon')
  if(icon.dataset.width!==String(icon.clientWidth)){
    portrait(icon,n);icon.dataset.width=icon.clientWidth
  }
  el.querySelector('em').textContent=status+'　'+hp
  el.querySelector('.bar i').style.width=hp+'%'
  el.querySelector('.spirit i').style.width=spirit+'%'
  el.querySelector('small').textContent=skills[n]+'　'+(cd?(cd/20).toFixed(1)+'s':spirit>=skillsData[n][2]?'就绪':'蓄气')+'　气 '+spirit
  el.querySelector('.steps').innerHTML=finish?'◆ '+skillsData[n][10]:combo(n,progress)
}
function acceptFrame(a,b,reset){
  const now=performance.now()
  if(reset){fighters=[];bursts=[];shake=0}
  fighters=[a,b].map((d,i)=>{
    const prev=fighters[i]?.d||d
    const loss=prev[2]-d[2],opponent=i?a:b
    if(loss>0||d[9]>prev[9]){
      cue(loss>12?225:150,38,loss>12?.24:.11)
      bursts.push({x:d[0],y:d[1]-105,loss,t:now,combo:opponent[14],side:1-i})
      shake=now+(loss>12?140:65)
    }
    return {d,prev,side:i,dir:(d[0]===opponent[0]?i===0:d[0]<opponent[0])?1:-1}
  })
  received=now
}
function caption(text,x,y,size,color){
  ctx.font='900 '+size+'px "Songti SC",serif'
  ctx.textAlign='center';ctx.lineJoin='round'
  ctx.lineWidth=4;ctx.strokeStyle='#21130e';ctx.strokeText(text,x,y)
  ctx.fillStyle=color;ctx.fillText(text,x,y)
}
function drawFighter({d,prev,side,dir},t){
  const [x,y,hp,,lock,,mode,jump,n,,,,,,,,progress,finish]=d
  const role=skillsData[n][11],sprite=art[role]
  const k=Math.min(1,(t-received)/48)
  const xx=prev[0]+(x-prev[0])*k,yy=prev[1]+(y-prev[1])*k
  const air=prev[7]===0||jump===0?jump:prev[7]+(jump-prev[7])*k
  const lift=air*(14-air)*2.16
  const special=mode===3,hit=mode===5,advance=mode===1
  const pose=mode===6?3:mode===0&&jump?1:mode
  const rect=sheets[role][pose],height=role==='titan'?203:190
  const scale=height/sheets[role][0][3]*(.96+(yy-380)/1250)
  const w=rect[2]*scale,h=rect[3]*scale
  const tint=accents[side]
  ctx.save()
  ctx.translate(xx,yy)
  const shadow=ctx.createRadialGradient(0,0,1,0,0,84)
  shadow.addColorStop(0,'#180f0dd9');shadow.addColorStop(1,'#150b0900')
  ctx.save();ctx.scale(1,.21);ctx.fillStyle=shadow;ctx.fillRect(-84,-84,168,168);ctx.restore()
  const bob=advance?Math.abs(Math.sin(t*.018))*7:0
  ctx.translate(0,-lift-bob)
  const offset=Math.min(242,height*scale+23,yy-lift-112)
  caption(finish?skillsData[n][10]:special?skills[n]:'P'+(side+1)+' · '+names[n],0,-offset,finish||special?24:16,finish?'#ffe36b':tint)
  ctx.scale(dir,1)
  if(advance&&!jump){
    ctx.fillStyle='#eac78855'
    for(let j=0;j<5;j++){
      const age=(t*.002+j*.2)%1
      ctx.beginPath();ctx.ellipse(-37-50*age,5-20*age,12*age,6*age,0,0,Math.PI*2);ctx.fill()
    }
  }
  if(!hp)ctx.rotate(-1.25)
  if(d[10]>0||mode===4){
    ctx.strokeStyle='#ffeaab';ctx.lineWidth=3
    ctx.beginPath();ctx.ellipse(24,-83,50,88,-.12,0,Math.PI*2);ctx.stroke()
    ctx.fillStyle='#ffd27822';ctx.fill()
  }
  if(sprite.naturalWidth){
    ctx.save()
    const anchor=[.52,.48,.35,.45,.5,.52][pose]
    if(hit)ctx.filter='brightness(1.55)'
    ctx.drawImage(sprite,...rect,-w*anchor,-h,w,h)
    ctx.restore()
  }
  if(mode===2||mode===6||special){
    const span=special?skillsData[n][0]:128
    const age=(special?10:mode===6?8:5)-lock+k
    const frac=Math.min(1,age/(special?6:3))
    ctx.globalAlpha=1-frac
    ctx.globalCompositeOperation='lighter'
    ctx.translate(0,-92)
    const style=skillsData[n][4]
    ctx.rotate(special?(style%3-1)*.25:mode===6?.27:-.15)
    ctx.fillStyle=special?['#ffa051','#fff0cc','#fd6936','#93dff9','#ff923e','#a1faaf','#ffe890','#86f8ff','#fcefaf','#ff7252'][style]:tint
    ctx.shadowColor=ctx.fillStyle;ctx.shadowBlur=12
    ctx.beginPath();ctx.moveTo(12,-92)
    ctx.quadraticCurveTo(span*1.8,-40+80*frac,40,83)
    ctx.quadraticCurveTo(span*1.48,-34+80*frac,12,-92);ctx.fill()
    if(special){
      ctx.strokeStyle=ctx.fillStyle;ctx.lineWidth=finish?6:3
      for(let j=0;j<3;j++){
        ctx.beginPath()
        if(style===0||style===6){
          ctx.ellipse(0,75-j*14,span*frac,span*.22*frac,0,0,Math.PI*2)
        }else if(style===1||style===7){
          ctx.moveTo(-110,22*j);ctx.lineTo(span,12*j-30)
        }else if(style===3||style===5){
          ctx.ellipse(span*frac,0,18+j*7,38+j*14,-.3,0,Math.PI*2)
        }else if(style===8||style===2){
          ctx.moveTo(0,75);ctx.quadraticCurveTo(span,j*40,span*frac,-175)
        }else{
          ctx.ellipse(span*.55,0,span*.5,18+frac*58,j*.24-.24,0,Math.PI*2)
        }
        ctx.stroke()
      }
    }
  }
  ctx.restore()
}
function paint(t){
  requestAnimationFrame(paint)
  if($('match').hidden||!fighters.length)return
  ctx.setTransform(1.6,0,0,1.6,0,0)
  ctx.clearRect(0,0,960,540)
  if(fighters.some(f=>f.d[17]>6)){
    ctx.fillStyle='#180e13aa';ctx.fillRect(0,0,960,540)
    for(const f of fighters)if(f.d[17]>6){
      caption(skillsData[f.d[8]][10],480,172,41,'#ffe186')
    }
  }
  if(t<shake)ctx.translate(3*Math.sin(t*.15),2*Math.cos(t*.14))
  // Layered ash and drifting leaves give the still scenery depth.
  for(let i=1;i<=36;i++){
    const x=(i*191+t*(.012+i%3*.01))%960
    const y=(i*137+Math.sin(i+t*.002)*13-t*.016%540+540)%540
    ctx.fillStyle=i%2?'#ffe5af88':'#ff9f4c99';ctx.fillRect(x,y,i%3+1,2)
  }
  for(const f of [...fighters].sort((a,b)=>a.d[1]-b.d[1]))drawFighter(f,t)
  bursts=bursts.filter(b=>t-b.t<570)
  for(const b of bursts){
    const age=(t-b.t)/570
    ctx.save();ctx.translate(b.x,b.y);ctx.globalAlpha=1-age
    if(age<.45){
      ctx.save()
      ctx.globalCompositeOperation='lighter'
      for(let i=0;i<14;i++){
        ctx.rotate(2.4);ctx.fillStyle=i%3?'#ffba37':'#fff7cb'
        ctx.beginPath();ctx.moveTo(10,-5);ctx.lineTo(65+age*(80+i*8),1);ctx.lineTo(12,6);ctx.fill()
      }
      ctx.restore()
    }
    caption(b.loss?'-'+b.loss:'格挡',0,-43-age*75,33,'#fff3bc')
    ctx.restore()
    if(b.combo>1)caption(b.combo+' 连击',b.side?795:165,173,34,'#ffcd63')
  }
}
function match(s){
  const tick=s[11], winner=s[12], a=s.slice(13,31), b=s.slice(31,49)
  $('arena').style.backgroundPosition=pos(s[3])
  if(tick!==lastTick){
    acceptFrame(a,b,lastTick<0)
    lastTick=tick
    $('place').textContent=maps[s[3]]
    $('clock').textContent=Math.ceil((1200-tick)/20)
    hud($('one'),1,a);hud($('two'),2,b)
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
    if(phase===2)cue(240,740,.3)
    if(phase===3)cue(620,155,.48)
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
fetch('/skills').then(r=>r.json()).then(data=>{skillsData=data;names.push(...data.map(d=>d[8]));skills.push(...data.map(d=>d[9]));menu();poll();requestAnimationFrame(paint)})
