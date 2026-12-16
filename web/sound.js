const $ = id => document.getElementById(id)
// Original game dialogue, not historical quotations. Selection, special,
// victory, voice pitch and delivery rate in the same order as the K roster.
const lines=[
 ['天下英雄，来会一会！','断其粮道！','这一局，早在我算中。',.79,.96],
 ['文武之道，我皆要争。','看我驰射！','今日，谁还敢争先？',.97,1.05],
 ['合肥城下，谁来破阵？','八百随我，冲！','此地，依旧姓张！',.73,1.13],
 ['且看这地势。','绕其侧翼！','阵随势变，胜负已分。',.88,1.04],
 ['我来督阵！','寸土不让！','可安心归田了。',.71,.95],
 ['这一着，倒有意思。','迟了，一步。','果然不出所料。',1.01,.94],
 ['主公身后，有我。','休近一步！','我还在这儿。',.63,.93],
 ['军令已下，列阵。','长驱直入！','围已解，整军。',.81,.99],
 ['这道门，我来守。','谁敢进来！','门，还守得住！',.65,1.14],
 ['城中袍泽，一个也不能少。','随我救人！','点齐人马，回城。',.78,1],
 ['常山赵云，请战！','随我突围！','人已平安，云幸不辱命。',.95,1.08],
 ['北望中原，志犹在。','剑阁当关！','前路尚远，再行一程。',.89,.97],
 ['关某，领教。','一击，破阵！','承让。',.67,.81],
 ['给我一支奇兵便够了。','从此处杀入！','此路，可通！',.8,1.12],
 ['老夫还赶得上头阵！','定军山，登！','哈哈，脚力尚健！',.72,1.07],
 ['阵有八门，请君择一。','阵合，路绝。','且留一门，送君归去。',.88,.82],
 ['燕人张飞在此！','谁来决死！','哈哈！还有谁来？',.6,1.21],
 ['西凉铁骑，候令！','踏破潼关！','风还没追上我！',.94,1.18],
 ['我去截住归路。','哪里走！','追至此处，足矣。',.85,1.09],
 ['愿与诸君，共赴此难。','同心，向前！','此胜，归于众人。',.82,.86],
 ['江东儿郎，随我起兵！','猛虎出林！','今日可再进一城！',.74,1.09],
 ['莫急，再等一刻。','连营，起火！','这一刻，等得值。',.97,.9],
 ['听见铃响了么？','百骑，劫营！','痛快！回营喝酒！',.84,1.19],
 ['大丈夫，自当立功。','弦响必中！','一诺既出，岂能负人？',.81,.98],
 ['船已备好，只等一声令。','纵火，冲船！','火光照透了江面。',.7,1.01],
 ['且听这江上风声。','破浪，进军！','曲终了，江水依旧。',.98,.9],
 ['有我在，主公安心。','这一下我来挡！','添道伤罢了。',.66,.9],
 ['我来断后，快走！','冲出重围！','回头接应弟兄！',1.03,1.16],
 ['旧日的我，已是旧事。','白衣，渡江！','兵入城中，秋毫无犯。',.86,.98],
 ['好对手，来得好！','先取一城！','哈哈，江东正好！',1,1.18],
 ['赤兔，且陪我一战！','挡我者，退！','这便无人了么？',.7,1.12],
 ['四州之众，听我号令。','旌旗齐举！','河北之威，今可见了。',.79,.88],
 ['整甲，肃列。','陷阵，破垒！','收队，不许扰民。',.75,.94],
 ['宛城的夜，还长着呢。','回身，突袭！','这才是真正的后手。',.88,1.05],
 ['凉州的风，最会变向。','飞沙，蔽目！','且看明日谁占上风。',.77,.91],
 ['城外尚有生路。','分兵合围！','若早听此计，又何至此。',.9,.92],
 ['谁敢拦老夫的路！','都给我退下！','还不低头！',.59,1.05],
 ['白马在前，诸骑跟上！','纵马，破敌！','看我白马如雪！',.86,1.14],
 ['西州的路，我熟。','铁骑截阵！','勒马，收兵。',.73,.96],
 ['这玉玺，合该归我。','孤注一掷！','淮南，仍是我的天下！',.93,1.02]
]

const audio=(()=>{
  let context,bus,noise,muted=false,speech=true,lastSpeech=0
  const synth=window.speechSynthesis
  function enable(){
    if(!window.AudioContext)return
    if(!context){
      context=new AudioContext()
      bus=context.createDynamicsCompressor()
      bus.threshold.value=-14
      bus.connect(context.destination)
      noise=context.createBuffer(1,context.sampleRate,context.sampleRate)
      const samples=noise.getChannelData(0)
      for(let i=0;i<samples.length;i++)samples[i]=Math.random()*2-1
    }
    if(context.state==='suspended')context.resume()
  }
  function tone(from,to,duration,level=.13,type='triangle',delay=0){
    if(!context||muted)return
    const t=context.currentTime+delay,g=context.createGain()
    const hiss=type==='noise'
    const src=hiss?context.createBufferSource():context.createOscillator()
    const filter=hiss?context.createBiquadFilter():src
    if(hiss){
      src.buffer=noise
      filter.type='bandpass'
      src.connect(filter)
    }else src.type=type
    filter.frequency.setValueAtTime(from,t)
    filter.frequency.exponentialRampToValueAtTime(to,t+duration)
    g.gain.setValueAtTime(.001,t)
    g.gain.linearRampToValueAtTime(level,t+.004)
    g.gain.exponentialRampToValueAtTime(.001,t+duration)
    filter.connect(g).connect(bus)
    src.start(t);src.stop(t+duration+.01)
  }
  function speak(n,kind){
    if(!synth||!speech||!navigator.language||document.hidden)return
    const now=performance.now()
    if(kind===1&&now-lastSpeech<600)return
    const voices=synth.getVoices().filter(v=>v.localService&&/^zh[-_]/i.test(v.lang))
    if(!voices.length)return
    const [,,,pitch,rate]=lines[n]
    const men=voices.filter(v=>/eddy|rocko|reed|grandpa|yunxi|kangkang|yunyang/i.test(v.name))
    const pool=men.length?men:voices
    const u=new SpeechSynthesisUtterance(lines[n][kind])
    u.voice=pool[n%pool.length];u.lang=u.voice.lang;u.pitch=pitch;u.rate=rate;u.volume=.83
    synth.cancel();synth.speak(u);lastSpeech=now
  }
  function attack(n,mode){
    const role=skillsData[n][11],pitch=lines[n][3]
    tone(420,mode===2?3800:1900,.17,.35,'noise')
    if(mode!==3)return
    speak(n,1)
    if(role==='sage'){
      for(let i=0;i<4;i++)tone(490*pitch*1.25**i,500*pitch*1.25**i,.38,.16,'sine',.064*i)
    }else if(role==='titan'||role==='veteran'){
      tone(180*pitch,34,.46,.55,'triangle')
      tone(710,58,.45,.52,'noise')
    }else{
      tone(340*pitch,1240*pitch,.24,.12,'sawtooth')
      tone(1800,290,.36,.4,'noise',.07)
    }
  }
  function hit(block,heavy,finish,chain){
    if(block){
      for(const hz of [920,1480,2230])tone(hz,hz*.95,.24,.14,'sine')
      tone(4900,1200,.09,.5,'noise')
      return
    }
    const power=finish?1:heavy?.78:.48
    tone(165+Math.min(6,chain)*14,38,.13+power*.15,power,'sine')
    tone(3600,300,.075,power+.35,'noise')
    tone(770,95,.21,power,'noise',.018)
    if(heavy||finish)tone(98,28,.34,.45,'triangle',.045)
    if(finish)for(let i=1;i<=3;i++)tone(260*i,180*i,.3,.2,'square',i*.075)
  }
  for(const evt of ['pointerdown','keydown'])document.addEventListener(evt,enable)
  $('fx').onclick=()=>{muted=!muted;$('fx').textContent=muted?'音效 关':'音效 开';tone(520,900,.12)}
  $('voice').onclick=()=>{
    speech=!speech
    if(!speech)synth?.cancel()
    else speak(choice,0)
    $('voice').textContent=speech?'语音 开':'语音 关'
  }
  function checkVoice(){
    const local=synth?.getVoices().some(v=>v.localService&&/^zh[-_]/i.test(v.lang))
    $('voice').disabled=!local
    $('voice').textContent=local?(speech?'语音 开':'语音 关'):'仅字幕'
  }
  synth?.addEventListener('voiceschanged',checkVoice)
  checkVoice()
  return {tone,attack,hit,speak,stop:()=>synth?.cancel()}
})()
const cue=audio.tone
