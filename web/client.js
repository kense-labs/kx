// Browser adapter: forward buttons, display the authoritative KRun snapshot.
const factions = ['魏','蜀','吴','群雄']
const maps = ['虎牢关','官渡','长坂坡','赤壁']
const names=[],skills=[]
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
let choice=0, arena=0, slot=0, ready=false, op=0, seq=0, phase=-1, watching=false
let held=0, taps=0, skillsData, lastEpoch=-1, seen=false, lastTick=-1
let freezeUntil=0,subtitleTimer,selectionTimer
function subtitle(n,kind){
  $('subtitle').textContent=names[n]+'　「'+lines[n][kind]+'」'
  $('subtitle').hidden=false
  clearTimeout(subtitleTimer)
  subtitleTimer=setTimeout(()=>$('subtitle').hidden=true,kind===2?4600:1550)
}
const id=crypto.getRandomValues(new Uint32Array(1))[0]+1
const profiles=[
  ["孟德", "官渡袭乌巢，善断战机，以威势震慑敌阵。", 16], // 曹操
  ["子桓", "自述好驰射，取其好胜，以快步突进抢先。", 17], // 曹丕
  ["文远", "合肥率敢死之士出击，迎面破防，震慑敌军。", 18], // 张辽
  ["儁乂", "善处营阵、料地形，远袭牵制敌步。", 19], // 张郃
  ["元让", "伤左目仍领军，亲率军民兴修水利，震慑稳阵。", 0], // 夏侯惇
  ["奉孝", "力主轻兵疾进，善料敌情，封住对方后手。", 1], // 郭嘉
  ["仲康", "体貌雄毅，谨慎宿卫，近身强力击退。", 2], // 许褚
  ["公明", "治军严整，解樊城之围，切入敌侧制胜。", 20], // 徐晃
  ["战法·忠卫", "宛城当门拒敌，忠勇死战，负伤后威力更强。", 21], // 典韦
  ["子孝", "江陵亲出救围，危急之时愈战愈勇。", 3], // 曹仁
  ["子龙", "长坂护幼主脱险，突入敌后，再击退追兵。", 22], // 赵云
  ["伯约", "据险守剑阁，临机拦截跃进之敌。", 23], // 姜维
  ["云长", "美须髯，白马直入敌阵，破防后追加重击。", 4], // 关羽
  ["文长", "镇守汉中，性矜高，出奇兵切入侧翼。", 24], // 魏延
  ["汉升", "定军山推锋必进，突进击退，迟滞敌军。", 25], // 黄忠
  ["孔明", "治军严明，推演八阵，以封技限制敌手。", 7], // 诸葛亮
  ["益德", "当阳据水断桥，瞋目横喝，震慑追兵。", 6], // 张飞
  ["孟起", "潼关率骑出战，取其骁勇，疾冲追击。", 26], // 马超
  ["战法·追击", "奉命追斩魏延，纵深追击，封住退路。", 27], // 马岱
  ["玄德", "宽厚得众，屡败复起，逆境中恢复体力。", 5], // 刘备
  ["文台", "常著赤罽帻，勇挚刚毅，先声夺人。", 28], // 孙坚
  ["伯言", "夷陵持重待机，火攻连营，覆盖纵深。", 11], // 陆逊
  ["兴霸", "少时好锦，敢以少袭众，绕侧骤击。", 29], // 甘宁
  ["子义", "美须髯，善射，远袭截住敌步。", 30], // 太史慈
  ["公覆", "赤壁献诈降火攻之策，纵深覆盖连船。", 31], // 黄盖
  ["公瑾", "长壮有姿貌，雅量高致，截断敌方攻势。", 8], // 周瑜
  ["幼平", "屡受创仍奋身护主，近身击退后回血。", 9], // 周泰
  ["公绩", "合肥突围护主，迅速切入，打断追袭。", 32], // 凌统
  ["子明", "白衣潜行袭取荆州，出敌不意破开防守。", 33], // 吕蒙
  ["伯符", "美姿颜，好笑语，勇于争先，凌空截击。", 10], // 孙策
  ["奉先", "便弓马，随袁绍突张燕军，疾驰追击。", 15], // 吕布
  ["本初", "有威容，合并四州，以大阵覆盖纵深。", 12], // 袁绍
  ["战法·陷阵", "清白有威严，所领号陷阵营，专破坚阵。", 34], // 高顺
  ["战法·奇袭", "宛城降而复袭，突然近身，封锁反击。", 35], // 张绣
  ["文约", "久据凉州，周旋诸军，远程牵制。", 36], // 韩遂
  ["公台", "下邳献分兵之策，封技削气，困敌于阵。", 37], // 陈宫
  ["仲颖", "性情暴烈，胁迫朝廷，震慑并迟滞敌手。", 13], // 董卓
  ["伯珪", "好乘白马，常身先冲突，连续突进。", 38], // 公孙瓒
  ["寿成", "久历西州征战，以骑阵截击，护甲稳势。", 39], // 马腾
  ["公路", "据淮南僭号，势穷孤注，低体力时伤害提高。", 14], // 袁术
]
// Directions are composed individually. Keep asymmetric features (notably
// Xiahou Dun's injured left eye) in their original orientation.
const faceLeft=new Set([1,3,6,8,9,11,13,17,19,21,22,24,28,30,33,35,38])
const officers=new Image()
officers.src='/officers.webp'
function illustration(canvas,n){
  if(canvas.dataset.officer===String(n)||!officers.naturalWidth)return
  const brush=canvas.getContext('2d')
  brush.clearRect(0,0,160,200)
  brush.drawImage(officers,n%10*160,faction(n)*200,160,200,0,0,160,200)
  canvas.dataset.officer=n
}
officers.onload=()=>{illustration($('art'),choice)}
function portrait(el,n){
  const tile=profiles[n][2], cols=tile<16?4:6, i=tile<16?tile:tile-16
  const width=el.clientWidth,height=el.clientHeight
  const size=Math.max(width,height)*1.02
  el.classList.toggle('reverse',faceLeft.has(n))
  el.style.backgroundImage='url(/faces-'+(cols===4?'a':'b')+'.webp)'
  el.style.backgroundSize=size*cols+'px '+size*4+'px'
  el.style.backgroundPosition=(-(i%cols)*size+(width-size)*.5)+'px '+(-Math.floor(i/cols)*size+(height-size)*.36)+'px'
}
function select(n){
  if(choice!==n)cue(520,820,.08)
  $('lineA').textContent='「'+lines[n][0]+'」'
  clearTimeout(selectionTimer)
  if(!$('lobby').hidden)selectionTimer=setTimeout(()=>audio.speak(n,0),280)
  choice=n
  const f=faction(n), i=n%10
  $('number').textContent=(slot||1)+'P　◆　'+factions[f]+'　/　'+profiles[n][0]
  $('bio').textContent=profiles[n][1]
  $('name').textContent=names[n]
  const [reach,damage,cost,cd,style,,finish,power,,,finisher]=skillsData[n]
  $('move').textContent=skills[n]+'　·　'+finisher
  const bonus=[power,power/20+'秒',power,power,power,power/10+'秒',power*10,power/10+'秒'][finish]
  $('route').innerHTML=combo(n)+'　'+endings[finish]+' +'+bonus
  $('route').title='前为朝向对手，↓为下方向。前三击连续命中后接绝技。'
  $('effect').textContent=(n===10?'突进后绕至敌后':effects[style])+'。命中后'+bonuses[f]+'。'
  $('stats').innerHTML=['伤害','距离','气','冷却'].map((label,j)=>
    '<span>'+label+' <b>'+[damage,reach,cost,cd/20+'s'][j]+'</b></span>').join('')
  illustration($('art'),n)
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
  $('train').onclick=()=>{op=4}
  $('create').onclick=()=>{choice=0;arena=0;op=1}
  $('join').onclick=()=>{choice=10;op=3}
  $('watch').onclick=()=>{watching=true;lastTick=-1}
  $('ready').onclick=()=>{if(slot)ready=!ready}
  $('copy').onclick=async()=>{
    $('address').select()
    try{await navigator.clipboard.writeText($('address').value)}
    catch{if(!document.execCommand('copy')){$('copy').textContent='请手动复制';return}}
    $('copy').textContent='已复制'
    setTimeout(()=>$('copy').textContent='复制地址',1800)
  }
  fetch('/room').then(r=>r.text()).then(url=>$('address').value=url)
  for(const [id,role] of [['west','rider'],['east','guard']]){
    art[role].decode().then(()=>{
      const canvas=$(id),rect=sheets[role][0]
      canvas.width=rect[2];canvas.height=rect[3]
      canvas.getContext('2d').drawImage(art[role],...rect,0,0,rect[2],rect[3])
    })
  }
  $('leave').onclick=()=>{ready=false;watching=false;op=slot?2:0;resetInput()}
  window.addEventListener('resize',()=>{if(!$('lobby').hidden) select(choice)})
}
const keys={KeyA:1,KeyD:2,KeyW:4,KeyS:8,KeyU:512,KeyJ:16,KeyK:32,KeyL:64,KeyI:256,Space:128,
  ArrowLeft:1,ArrowRight:2,ArrowUp:4,ArrowDown:8}
function down(bit){
  held|=bit
  taps|=bit
  if(bit&624)taps|=held&15
}
function resetInput(){held=0;taps=0}
window.addEventListener('blur',resetInput)
window.addEventListener('keydown',e=>{
  if(!$('gate').hidden){
    if(e.code==='Enter'&&!e.repeat&&e.target.tagName!=='BUTTON'){
      e.preventDefault()
      if(!$('waiting').hidden)$('copy').click()
      else $('title').querySelector('button:enabled:not([hidden])')?.click()
    }
    return
  }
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
  if(!slot)return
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
  const rival=slot===2?1:2, n=s[rival===1?6:9]
  $('lobby').classList.toggle('right',slot===2)
  $('rivalSide').textContent=(s.at(-1)?'AI':rival+'P')+'　◆　'+factions[faction(n)]+'　/　'+profiles[n][0]
  $('enemy').textContent=names[n]
  $('lineB').textContent='「'+lines[n][0]+'」'
  $('enemyBio').textContent=profiles[n][1]
  $('enemyRoute').innerHTML=combo(n)
  $('enemyMove').textContent=skills[n]+'　·　'+skillsData[n][10]
  $('enemyEffect').textContent=n===10?'突进后绕至敌后':effects[skillsData[n][4]]
  illustration($('enemyArt'),n)
  const seat=(p,k)=>'<div class="seat '+(slot===p?'me':'')+'"><b>'+(p===2&&s.at(-1)?'AI':p+'P')+'</b>'+
    (s[k]?names[s[k+1]]:'等待加入')+'<small>'+(s[k]?(s[k+2]?'已准备':'选将中'):'空席')+'</small></div>'
  $('sides').innerHTML=seat(1,5)+seat(2,8)
  Array.from($('roster').children).forEach((b,i)=>{
    const n=faction(choice)*10+i
    b.dataset.seats=[s[5]&&s[6]===n?'1P':'',s[8]&&s[9]===n?'2P':''].filter(Boolean).join(' ')
  })
  $('mapHint').textContent=slot===1?'由你选择战场':'由 P1 选择战场'
  const guide=matchMedia('(pointer:coarse)').matches?'点选武将 · 前指朝对手方向':'方向键选将 · Q / E 换阵营 · 回车准备'
  $('hint').textContent=!slot?'当前为观战席':ready?'已锁定，等待对手准备':guide
  $('ready').hidden=!slot
  $('ready').textContent=ready?'取消准备':'准备出战'
  $('ready').disabled=!slot
  for(const b of document.querySelectorAll('#maps button')) b.disabled=slot!==1||ready
}
// Independent artist-authored poses. Each source rectangle is anchored at
// ground level rather than stretching the previous pose into the next.
const sheets={
  guard:[[0,0,101,111],[160,0,97,93],[320,0,140,85],[0,160,114,87],[160,160,97,108],[320,160,126,96]],
  rider:[[0,0,90,101],[160,0,101,97],[320,0,140,90],[0,160,134,87],[160,160,97,111],[320,160,105,103]],
  sage:[[0,0,99,104],[160,0,88,99],[320,0,132,95],[0,160,122,86],[160,160,77,90],[320,160,97,99]],
  titan:[[0,0,103,103],[160,0,110,98],[320,0,148,90],[0,160,127,95],[160,160,82,108],[320,160,102,101]],
  veteran:[[0,0,105,112],[160,0,116,96],[320,0,152,87],[0,160,117,84],[160,160,90,111],[320,160,108,96]]
}
const art={}
for(const role in sheets){
  const picture=new Image()
  picture.src='/pixel-'+role+'.webp'
  art[role]=picture
}
const field=$('field'),ctx=field.getContext('2d')
const accents=['#8af4ff','#ffbb77']
const flash=[0,0]
let fighters=[],bursts=[],received=0,shake=0
function hud(el,p,d){
  const [,,hp,spirit,,cd,,,n,,shield,haste,slow,seal,chain,,progress,finish]=d
  const cutin=$(p===1?'leftCut':'rightCut')
  cutin.hidden=d[6]!==3&&!finish
  if(!cutin.hidden){
    if(!cutin.firstChild)cutin.append(document.createElement('i'),document.createElement('b'))
    portrait(cutin.firstChild,n)
    cutin.lastChild.textContent=finish?skillsData[n][10]:skills[n]
  }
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
  if(reset){fighters=[];bursts=[];shake=0;freezeUntil=0}
  fighters=[a,b].map((d,i)=>{
    const prev=fighters[i]?.d||d
    const loss=prev[2]-d[2],opponent=i?a:b
    if(!reset&&[2,3,6].includes(d[6])&&d[4]>prev[4]){
      audio.attack(d[8],d[6])
      if(d[6]===3)subtitle(d[8],1)
    }
    if(loss>0||d[9]>prev[9]||d[6]===4&&d[10]<prev[10]){
      const block=d[6]===4,finish=opponent[17]>0,heavy=opponent[6]===6||loss>=11
      audio.hit(block,heavy,finish,opponent[14])
      freezeUntil=now+(block?18:finish?85:heavy?55:32)
      if(!block&&loss>0)flash[i]=now+76
      bursts.push({ground:d[1],x:d[0],y:d[1]-105,loss,t:now,combo:opponent[14],side:1-i})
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
  const k=Math.abs(x-prev[0])>55?1:t<freezeUntil?0:Math.min(1,Math.max(0,(t-Math.max(received,freezeUntil))/48))
  const xx=prev[0]+(x-prev[0])*k,yy=prev[1]+(y-prev[1])*k
  const air=prev[7]===0||jump===0?jump:prev[7]+(jump-prev[7])*k
  const lift=air*(14-air)*2.16
  const special=mode===3,hit=mode===5,advance=mode===1
  const pose=mode===6?3:mode===0&&jump?1:mode
  const rect=sheets[role][pose],height=role==='titan'?241:222
  const scale=height/sheets[role][0][3]*(.96+(yy-380)/1250)
  const w=rect[2]*scale,h=rect[3]*scale
  const tint=accents[side]
  ctx.save()
  ctx.translate(xx,yy*4/3)
  ctx.fillStyle='#1c1021bd'
  ctx.beginPath();ctx.ellipse(0,0,81,13,0,0,Math.PI*2);ctx.fill()
  const bob=advance?Math.abs(Math.sin(t*.018))*7:0
  ctx.translate(0,-lift-bob)
  const offset=Math.min(264,h+24,yy*4/3-lift-100)
  caption(finish?skillsData[n][10]:special?skills[n]:(side+1)+'P▼',0,-offset,finish||special?32:24,finish?'#ffe36b':tint)
  ctx.scale(dir,1)
  if(advance&&!jump){
    ctx.fillStyle='#eac78855'
    for(let j=0;j<5;j++){
      const age=(t*.002+j*.2)%1
      ctx.beginPath();ctx.ellipse(-37-50*age,5-20*age,12*age,6*age,0,0,Math.PI*2);ctx.fill()
    }
  }
  if(!hp){ctx.translate(-53,-h*.28);ctx.rotate(-1.38)}
  if(d[10]>0||mode===4){
    ctx.strokeStyle='#ffeaab';ctx.lineWidth=3
    ctx.beginPath();ctx.ellipse(24,-83,50,88,-.12,0,Math.PI*2);ctx.stroke()
    ctx.fillStyle='#ffd27822';ctx.fill()
  }
  if(sprite.naturalWidth){
    ctx.save()
    if(role==='guard')ctx.scale(-1,1)
    const anchor=role==='guard'?[.57,.53,.61,.55,.58,.53][pose]:[.5,.5,.37,.41,.52,.53][pose]
    if(t<flash[side])ctx.filter='brightness(3.2) saturate(0)'
    else if(hit)ctx.filter='brightness(1.3)'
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
// Hand-pixelled pickup icons. Kind, claimant and ground coordinates come
// from the authoritative frame so reconnects see the same remaining drop.
const drops=[
  null,
  ['酒葫芦　气 +25','#ffc32e','#dc5518',[
    '    ####    ','    #rr#    ','   #yyyy#   ','   #ywyb#   ',
    '  #ywybyb#  ','   #ybyb#   ','  #rrrrrr#  ',' #yywwyyyb# ',
    '#yywyyyyybb#','#yyyyyyybbb#',' #byyybbbb# ','  ########  ']],
  ['包子　体力 +15','#fff4d1','#da9061',[
    '            ','            ','    ####    ','  ##wwyw##  ',
    ' #wwybybyy# ',' #wywywyyy# ','#wwwwyyyyyy#','#wwyyyyyyyy#',
    '#yyyyyyyybb#',' #byyyybbb# ','  ########  ','            ']],
  ['护符　护甲 +12','#45fbd6','#047abd',[
    '    ####    ','  ##yyyy##  ',' #ywwyybyy# ','#ywybbbbbyy#',
    '#wybyyybyby#','#yybywybyby#',' #ybyyybyb# ',' #yybbbyyb# ',
    '  #yyyyyb#  ','   #bybb#   ','    #rr#    ','    #rr#    ']]
]
let drop=[],pickedAt=0
function drawDrop(t){
  const [kind,owner,x,depth]=drop
  if(!kind)return
  const [label,y,b,rows]=drops[kind]
  if(owner){
    if(t-pickedAt<1000)caption(label,fighters[owner-1].d[0],depth*4/3-258-(t-pickedAt)*.06,27,y)
    return
  }
  const palette={'#':'#140530',y,b,w:'#fff',r:'#ff2121'}
  ctx.save();ctx.translate(x,depth*4/3)
  ctx.fillStyle='#190933a0';ctx.beginPath();ctx.ellipse(0,0,37,8,0,0,Math.PI*2);ctx.fill()
  ctx.translate(-30,-70+Math.round(Math.sin(t/215)*5))
  rows.forEach((row,j)=>Array.from(row,(c,i)=>{
    if(palette[c]){ctx.fillStyle=palette[c];ctx.fillRect(i*5,j*5,5,5)}
  }))
  if(Math.floor(t/350)%2){
    ctx.fillStyle='#fffda1';ctx.fillRect(52,-8,4,20);ctx.fillRect(44,0,20,4)
  }
  ctx.restore()
}
function paint(t){
  requestAnimationFrame(paint)
  if($('match').hidden||!fighters.length)return
  ctx.imageSmoothingEnabled=false
  ctx.setTransform(.5,0,0,.5,0,0)
  ctx.clearRect(0,0,960,720)
  if(fighters.some(f=>f.d[17]>6)){
    ctx.fillStyle='#180e13aa';ctx.fillRect(0,0,960,720)
    for(const f of fighters)if(f.d[17]>6){
      caption(skillsData[f.d[8]][10],480,208,48,'#ffe186')
    }
  }
  if(t<shake){const force=Math.min(8,(shake-t)/12);ctx.translate(force*Math.sin(t*.15),force*.65*Math.cos(t*.14))}
  // Layered ash and drifting leaves give the still scenery depth.
  for(let i=1;i<=36;i++){
    const x=(i*191+t*(.012+i%3*.01))%960
    const y=(i*137+Math.sin(i+t*.002)*13-t*.016%540+540)%540
    ctx.fillStyle=i%2?'#ffe5af88':'#ff9f4c99';ctx.fillRect(x,y,i%3+1,2)
  }
  drawDrop(t)
  for(const f of [...fighters].sort((a,b)=>a.d[1]-b.d[1]))drawFighter(f,t)
  bursts=bursts.filter(b=>t-b.t<570)
  for(const b of bursts){
    const age=(t-b.t)/570
    ctx.save();ctx.translate(b.x,b.y+b.ground/3);ctx.globalAlpha=1-age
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
    if(b.combo>1)caption(b.combo+' HIT',b.side?730:230,204,36,'#ffcd63')
  }
}
function match(s){
  const tick=s[11], winner=s[12], a=s.slice(13,31), b=s.slice(31,49)
  $('arena').style.backgroundPosition=pos(s[3])
  if(tick!==lastTick){
    if(s[50]&&!drop[1]&&lastTick>=0){
      pickedAt=performance.now()
      cue(660,880,.11);cue(880,1320,.18,.14,'sine',.085)
    }
    drop=s.slice(49,53)
    acceptFrame(a,b,lastTick<0)
    lastTick=tick
    $('stageName').textContent=maps[s[3]]
    $('clock').textContent=Math.ceil((1200-tick)/20)
    hud($('one'),1,a);hud($('two'),2,b)
  }
  $('callout').hidden=phase===2
  if(phase===1&&s[4]<1000&&!$('callout').dataset.beep){cue(470,270,.22);$('callout').dataset.beep='1'}
  if(phase===3&&winner&&winner!==3&&!$('callout').dataset.spoken){
    const n=winner===1?a[8]:b[8]
    $('callout').dataset.spoken='1'
    subtitle(n,2);audio.speak(n,2)
  }
  if(phase===3&&!slot)$('callout').textContent=winner===3?'平局':names[winner===1?a[8]:b[8]]+' · 胜'
  if(phase===1)$('callout').textContent=maps[s[3]]+'　'+Math.max(1,Math.ceil(s[4]/1000))
  if(phase===3&&slot&&!$('again')){
    $('callout').textContent=winner===3?'平局':names[winner===1?a[8]:b[8]]+' · 胜'
    button('callout','','返回选将',()=>{seen=true;render(s)}).id='again'
  }
}
function render(s){
  const old=phase,previous=slot
  phase=s[1];slot=s[0]
  if(phase!==old||lastEpoch!==s[2]){
    delete $('callout').dataset.beep
    delete $('callout').dataset.spoken
    clearTimeout(selectionTimer);audio.stop();$('subtitle').hidden=true
    if(phase===2)cue(240,740,.3)
    if(phase===1)cue(380,220,.25)
    if(phase===3)cue(620,155,.48)
    resetInput();ready=false;lastTick=-1;seen=false;lastEpoch=s[2]
    $('callout').replaceChildren()
  }
  if(!s[8]||phase===0)watching=false
  const waiting=slot===1&&!s[8],gate=waiting||(!slot&&!watching)
  $('gate').hidden=!gate
  $('waiting').hidden=!waiting
  $('title').hidden=waiting
  $('leave').hidden=!slot&&!watching
  $('leave').textContent=slot===1?'解散房间':slot?'退出房间':'退出观战'
  $('network').textContent=slot&&s.at(-1)?'AI 切磋':slot?slot+'P　/　'+(slot===1?'房主':'挑战者'):watching?'观战席':'局域网已连接'
  $('note').textContent=gate?(waiting?'双方入场后开始选将':'ENTER　确认　·　每台主机一个房间'):'三国 · 风云再起　/　双人擂台'
  if(gate){
    if(previous!==slot||waiting&&!$('lobby').hidden){clearTimeout(selectionTimer);audio.stop()}
    ready=false
    $('match').hidden=$('lobby').hidden=true
    $('create').disabled=s[5]
    $('join').disabled=!s[5]||s[8]
    $('watch').hidden=!s[8]||phase===0
    $('status').textContent=!s[5]?'擂台空闲　·　创建房间，邀友对战':!s[8]?'房主已就位　·　等待挑战者':phase===0?'双方选将中　·　房间已满':'擂台已满　·　可入场观战'
    return
  }
  const entering=$('lobby').hidden||previous!==slot
  const show=phase===0||(phase===3&&seen)
  $('match').hidden=show;$('lobby').hidden=!show
  if(show){
    if(entering){$('subtitle').hidden=true;audio.stop();select(choice);mapSelect(slot===1?arena:s[3]);$('callout').replaceChildren()}
    lobby(s)
  }
  else match(s)
}
async function poll(){
  const command=op
  // Keep a short tap made in the last recovery frames until it can land.
  const recovery=fighters[slot-1]?.d[4]||0
  const buffer=phase===2&&recovery>1&&recovery<=3&&(taps&624)
  const bits=buffer?held&15:held|taps
  if(!buffer)taps=0
  op=0
  try{
    const response=await fetch('/sync/'+[id,++seq,command,choice,arena,+ready,bits].join(','),{signal:AbortSignal.timeout(1800)})
    if(!response.ok)throw Error()
    const state=await response.json()
    render(state)
  }catch(e){
    $('network').textContent='连接中断 · 正在重试'
    if(command&&op===0)op=command
    resetInput()
  }
  setTimeout(poll,slot||watching?(phase===2?25:130):300)
}
fetch('/skills').then(r=>r.json()).then(data=>{skillsData=data;names.push(...data.map(d=>d[8]));skills.push(...data.map(d=>d[9]));menu();poll();requestAnimationFrame(paint)})
