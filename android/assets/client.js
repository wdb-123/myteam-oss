(() => {
'use strict';
const $ = id => document.getElementById(id);
const {el, markdown} = MTMarkdown;
const field=document.querySelector('textarea'), nav=[...document.querySelectorAll('nav button')];
const sheet=$('sheet'), panel=$('panel'), shade=$('shade');
const titles=['团队群聊','资料','设备'];
let state='pair', demo=false, tab=0, member='', people=[], items=[], more=false, asks=[], routes=[];
let team, providers, devices, usage, list=[], papers=false, search='', listID, notifyTimer, currentMac='';
let viewer, visibleFile, activeMedia, latestPage=0, lastTeam=0;
const targets=new Map(), drafts=new Map(), pending=new Map(), writing=new Map(), requests=new Map();
const online=()=>state==='online' && !demo;
const who=id=>people.find(p=>p.id===id)?.name || (id?'员工':'团队群聊');
function toast(text) {
  $('snack').textContent=text; $('snack').hidden=false;
  clearTimeout(notifyTimer); notifyTimer=setTimeout(()=>$('snack').hidden=true,3500);
}
function send(t,data={}) {
  if(!online()) { toast('请等待 Mac 连接'); return; }
  const packet={t,id:Phone.uuid(),...data};
  Phone.send(JSON.stringify(packet));
  return packet.id;
}
function button(title,action,detail,kind='row') {
  const b=el('button',title); b.className=kind;
  if(detail) b.append(el('small',detail));
  b.onclick=action; return b;
}
function closeSheet() {
  shade.hidden=true; sheet.replaceChildren();
  models.inert=false;
  if(viewer && online()) send('closeScreen',{viewerID:viewer});
  viewer=null;
  if(visibleFile) {
    if(requests.has(visibleFile)&&online()) send('cancelDocument',{id:visibleFile});
    requests.delete(visibleFile); visibleFile=null;
  }
}
function show(title) {
  closeSheet(); field.blur(); sheet.append(el('h3',title));
  models.inert=true;
  shade.hidden=false; sheet.scrollTop=0;
}
shade.onclick=e=>{if(e.target===shade)closeSheet();};
function confirm(title,details,ok,action) {
  show(title);
  sheet.append(el('p',details),button(ok,()=>{closeSheet();action();},null,'primary'),button('取消',closeSheet));
}
function pairInput(){
  $('connect').disabled=state!=='pair'||!/^\d{8}$/.test($('code').value.replace(/\s/g,''));
}
$('code').oninput=pairInput;
$('pair').onsubmit=e=>{
  e.preventDefault(); if(!$('connect').disabled) Phone.claim($('code').value.replace(/\s/g,''));
};
$('scan').onclick=()=>Phone.scanCode();
$('forget').onclick=()=>Phone.forget();
function connection(p) {
  state=p.state; if(p.name)currentMac=p.name;
  if(p.reset){
    closeModels(); closeSheet(); tab=0;member=''; items=[]; people=[]; asks=[]; routes=[];list=[]; more=false;
    pending.clear(); writing.clear(); drafts.clear();requests.clear(); field.value='';
    team=devices=providers=usage=null;latestPage=lastTeam=0;
    return; // The native activity recreates the isolated transcript.
  }
  if(demo) return;
  const paired=state==='online'||state==='offline'||(!$('app').hidden && ['connecting','retry'].includes(state));
  $('welcome').hidden=paired; $('app').hidden=!paired;
  $('setup').hidden=!['pair','claiming'].includes(state); $('confirm').hidden=!$('setup').hidden;
  $('scan').disabled=state!=='pair';$('demo').hidden=state!=='pair';
  $('notice').textContent=p.text||(state==='claiming'?'正在核对配对码…':'');
  $('stage').textContent=({pending:'在 Mac 上确认',retry:'正在重新连接',invalid:'需要重新配对'})[state]||'正在连接 Mac';
  $('instruction').textContent=state==='pending'?'核对两端数字，一致时在 Mac 点击允许。':'';
  $('digits').textContent=state==='pending'?p.check:'';
  if(state!=='pair') $('code').value='';
  pairInput(); header();
  if(state==='online') { send('hello',{live:true}); history(); refreshPanel(); nextMedia(); }
  if(state==='offline'&&tab===2) renderDevices();
  if(!paired){closeModels();closeSheet();}
  if(!models.hidden)refreshModels();
}
function header() {
  $('title').textContent=tab===0?who(member):titles[tab];
  $('status').textContent=demo?'离线示例 · 没有发送消息':online()?'已连接 · '+(currentMac||'Mac'):state==='offline'?'Mac 离线':'正在重连…';
  $('menu').disabled=tab!==0;
  $('menu').setAttribute('aria-label',demo?'退出预览':tab?titles[tab]:'切换对话，当前'+who(member));
  $('refresh').hidden=tab===0;
  updateToolbar();
  $('compose').hidden=tab!==0||demo;
  $('chat').hidden=tab!==0;panel.hidden=tab===0;
  document.querySelector('nav').hidden=demo;
  nav.forEach((b,i)=>b.classList.toggle('on',tab===i));
  field.placeholder=member?'发给'+who(member):'发消息给团队';
  sizeInput(); actions();
}
function sizeInput() {
  field.style.height='auto'; field.style.height=Math.min(118,field.scrollHeight)+'px';
  $('send').disabled=!online()||!field.value.trim();
}
field.oninput=sizeInput;
function updateToolbar() {
  const typing=document.activeElement===field;
  $('modelButton').hidden=demo||tab!==0||typing;
  $('dismissKeys').hidden=!typing||tab!==0;
  $('modelLabel').textContent=team?.label?.split(' · ')[0]||'模型';
  $('modelButton').setAttribute('aria-label','全员模型，当前'+(team?.label||'未同步'));
}
field.onfocus=field.onblur=updateToolbar;
$('dismissKeys').onpointerdown=e=>e.preventDefault();
window.keyboardClosed=()=>field.blur();
$('dismissKeys').onclick=window.keyboardClosed;
new ResizeObserver(([entry])=>{
  document.documentElement.style.setProperty('--foot',entry.target.offsetHeight+'px');
}).observe(document.querySelector('footer'));
function history(before) {
  if(online())send('history',{member,before});
}
function render() {
  if(tab!==0) return;
  const live=[...writing.values()].filter(d=>d.dest===member);
  const echoes=[...pending.values()].filter(q=>q.member===member).map(q=>q.text);
  updateChat({items,recipient:demo?'DEMO':member,more,empty:online()?'暂无消息':'等待 Mac 连接',pending:echoes,active:!document.hidden},live);
}
function choose(id) {
  closeSheet(); drafts.set(member,field.value); member=id;
  field.value=drafts.get(id)||'';items=[];more=false;latestPage=0;
  header();render();history();
}
$('menu').onclick=()=>{
  if(demo) return leaveDemo();
  show('切换对话');
  sheet.append(button('刷新对话',()=>{closeSheet();refreshCurrent();},null,'plain'));
  for(const p of [{id:'',name:'团队群聊',job:'秘书自动分工'},...people]) {
    sheet.append(button(p.name,()=>choose(p.id),(p.busy?'工作中 · ':'')+(p.job||''),member===p.id?'row on':'row'));
  }
};
function submit(text,dest,ask) {
  if(!online()||!text.trim())return;
  const id=Phone.uuid(), packet={id,text,member:dest,ask};
  pending.set(id,packet);targets.set(id,dest);
  send(ask?'answer':'task',packet); render();
  setTimeout(()=>{if(pending.has(id))failed(id,'尚未收到确认，请先核对聊天记录，避免重复派单。');},60000);
}
function failed(id,message) {
  const q=pending.get(id);
  pending.delete(id); targets.delete(id); writing.forEach((v,k)=>{if(v.id===id)writing.delete(k);});
  if(q && !q.ask) {
    if(q.member===member&&!field.value) {field.value=q.text;sizeInput();}
    else if(q.member!==member&&!drafts.get(q.member))drafts.set(q.member,q.text);
    else {show('消息未确认');sheet.append(el('p',q.text),button('复制消息',()=>Phone.copy(q.text)));}
  }
  render();toast(message);
}
$('compose').onsubmit=e=>{
  e.preventDefault();
  if($('send').disabled)return;
  const text=field.value;field.value='';sizeInput();submit(text,member);
};
function actions() {
  const box=$('action');box.replaceChildren();
  for(const q of asks)box.append(button(q.name+' 等你决定',()=>{
    show(q.name);sheet.append(el('p',q.text));
    const answer=t=>{if(t.trim()){closeSheet();submit(t,q.member,q.id);}};
    for(const value of q.options||[])sheet.append(button(value,()=>answer(value)));
    const input=el('input');input.placeholder='写下你的决定';
    sheet.append(input,button('回答',()=>answer(input.value)),button('忽略这个问题',()=>{send('dismissAsk',{ask:q.id});closeSheet();}));
  },null,''));
  for(const route of routes)box.append(button('秘书建议交给'+route.name,()=>{
    show('交给'+route.name+'？');
    const done=()=>{routes=routes.filter(r=>r.id!==route.id);closeSheet();actions();};
    sheet.append(el('p',route.text),button('确认派单',()=>{if(online()){submit(route.text,route.member);done();}}),button('略过',done));
  },null,''));
  box.hidden=!box.childElementCount||tab!==0||demo;
}
function selectTab(index) {
  tab=index;field.blur();closeSheet();header();window.scrollTo(0,0);
  if(!index){render();history();}else refreshPanel();
}
nav.forEach((b,i)=>b.onclick=()=>selectTab(i));
function refreshCurrent() {
  if(!online())return toast('等待 Mac 上线后自动重连');
  send('hello',{live:true});
  if(tab===0)history();else refreshPanel();
}
$('refresh').onclick=refreshCurrent;
function refreshPanel() {
  if(!tab)return;
  panel.replaceChildren(el('p',online()?'正在从 Mac 读取…':'等待 Mac 连接'));
  if(tab===1){library();return;}
  if(tab===2){renderDevices();if(online())send('devices');}
}
function library(after) {
  if(!after)list=[];
  renderLibrary();
  if(online())listID=send('library',{name:papers?'papers':undefined,text:search,before:after});
}
function renderLibrary(hasMore=false) {
  const input=el('input');input.placeholder=papers?'搜索论文标题、编号':'搜索资料';input.type='search';input.value=search;
  input.onchange=()=>{search=input.value;library();};
  input.onkeydown=e=>{if(e.key==='Enter')input.blur();};
  panel.replaceChildren(button('资料',()=>{search='';papers=false;library();},null,papers?'plain':''),
    button('文献库',()=>{search='';papers=true;library();},null,papers?'':'plain'),el('p'),input);
  for(const row of list)panel.append(button(row.x,()=>documentRequest(row.id),[row.paperTopic,row.who,row.r].filter(Boolean).join(' · ')));
  if(hasMore&&list.length)panel.append(button('查看更多',()=>library(list.at(-1).id)));
}
function renderDevices() {
  if(tab!==2)return;
  panel.replaceChildren(el('h3',currentMac||'已配对的 Mac'));
  const enabled=online()&&devices?.desktopAccess;
  panel.append(el('small',enabled?'点设备查看当前画面':'查看画面需要在 Mac 上单独允许此手机查看桌面。'));
  for(const d of [{id:'mac',name:'Mac 主屏幕'},...(devices?.desktops||[])]) {
    const unpaired=d.id.startsWith('unpaired-');
    const b=button(d.name,()=>snapshot(d),unpaired?'请先在 Mac 上配对电脑':enabled?'查看快照　›':'');
    b.disabled=!enabled||unpaired;panel.append(b);
  }
  panel.append(button('清除本机配对',()=>Phone.forget()));
}
const models=$('models'), modelSearch=$('modelSearch'), modelRows=$('modelRows');
let expanded, showUsage=false;
$('modelButton').onclick=()=>{
  models.hidden=false;
  document.body.classList.add('models-open');
  $('app').inert=true;
  refreshModels();
  modelRows.scrollTop=0;
  $('doneModels').focus({preventScroll:true});
};
function closeModels() {
  if(models.hidden)return;
  models.hidden=true;
  document.body.classList.remove('models-open');
  $('app').inert=false;
  modelSearch.value=''; expanded=null; showUsage=false;
  $('modelButton').focus({preventScroll:true});
}
$('doneModels').onclick=closeModels;
models.onclick=e=>{if(e.target===models)closeModels();};
modelSearch.oninput=()=>{renderModels();modelRows.scrollTop=0;};
function refreshModels(manual=false) {
  renderModels();
  if(online())send('providers',{more:manual});
}
function modelChoice(tool,opt) {
  const current=team?.engine===tool.id && (team.modelID||'')===(opt.id||'');
  const b=button((current?'✓  ':'')+opt.name,()=>{
    const snapshot=team;
    modelSearch.blur();
    confirm('切换全员模型？',snapshot.count+' 名在岗员工的后续任务将使用 '+opt.name+'。正在执行的任务不受影响。','确认切换',
      ()=>send('switchTeam',{engine:tool.id,modelID:opt.id,teamModel:snapshot}));
  },null,current?'row on':'row');
  b.disabled=current||!tool.enabled||!team?.count||!online();
  return b;
}
function renderModels() {
  if(models.hidden)return;
  const query=modelSearch.value.trim().toLowerCase();
  const tools=providers||[];
  modelSearch.hidden=!query&&tools.reduce((n,t)=>n+(t.options?.length||0),0)<=8;
  const status=online()?'与 Mac 同步':'上次同步 · Mac 离线';
  modelRows.replaceChildren(el('strong',team?.label||'模型设置'),el('small',team?team.count+' 人 · '+status:online()?'等待 Mac 同步':'Mac 离线'));
  if(team?.pending)modelRows.append(el('small',team.pending+' 人将在当前任务结束后切换'));
  for(const tool of tools) {
    const options=(tool.options||[]).filter(o=>[tool.name,o.name,o.id].join(' ').toLowerCase().includes(query));
    if(!options.length&&!tool.name.toLowerCase().includes(query))continue;
    const card=el('article'), bar=el('div');
    card.classList.toggle('active',team?.engine===tool.id);
    bar.className='bar';
    const details=[tool.status,...(tool.balances||[]),tool.updated].filter(Boolean).join('\n');
    card.append(el('strong',tool.name),el('small',details),bar);
    bar.append(modelChoice(tool,{name:tool.name+' 默认'}));
    const open=query||expanded===tool.id;
    if(options.length&&!query)bar.append(button(open?'收起':'更多模型',()=>{
      expanded=open?null:tool.id;renderModels();
    },null,'plain'));
    if(open)for(const opt of options)card.append(modelChoice(tool,opt));
    modelRows.append(card);
  }
  if(!modelRows.querySelector('article'))modelRows.append(el('p',query?'没有匹配的模型':!online()?'连接 Mac 后可切换模型':providers?'暂无可用工具':'正在读取模型和额度…'));
  const refresh=button('刷新模型与额度',()=>refreshModels(true),null,'plain');
  refresh.disabled=!online(); modelRows.append(refresh);
  if(query)return;
  const stats=button('运营中心 · Token 统计',()=>{
    showUsage=!showUsage;
    if(showUsage&&online())send('tokenUsage');
    renderModels();
    if(showUsage)modelRows.querySelector('[aria-expanded]').scrollIntoView({block:'start'});
  });
  stats.setAttribute('aria-expanded',String(showUsage));modelRows.append(stats);
  if(!showUsage)return;
  if(!usage)modelRows.append(el('small',online()?'正在读取…':'等待 Mac 连接'));
  else for(const row of [usage.usageTotal,...(usage.usageRows||[])].filter(Boolean))
    modelRows.append(el('p',row.name+'　'+((row.input||0)+(row.output||0)).toLocaleString()+' Token · '+row.count+' 次'+(row.unknown?' · '+row.unknown+' 次未上报':'')));
}

const mediaQueue=[], images=new Map();
function transfer(kind,args,key) {
  const id=send(kind,args);
  if(!id)return;
  const request={kind,args,key,parts:[],size:0};
  requests.set(id,request);
  if(kind==='media')activeMedia=id;
  else visibleFile=id;
  resetTimeout(id,request);
}
function resetTimeout(id,r) {
  clearTimeout(r.timer);
  r.timer=setTimeout(()=>{if(requests.has(id))transferError(id,'读取超时，请重试。');},r.args.ev?.startsWith('paper-')?90000:30000);
}
function transferError(id,text) {
  const req=requests.get(id);
  requests.delete(id);
  if(req?.key){mediaState(req.key,text);activeMedia=null;nextMedia();}
  else if(visibleFile===id) { closeSheet();toast(text); }
  else toast(text);
}
function documentRequest(ev,n) {
  if(!online())return;
  show('正在读取资料…');transfer('document',{ev,n});
}
function snapshot(device) {
  show(device.name);viewer=Phone.uuid();
  sheet.append(el('p','正在读取画面…'));
  transfer('screen',{ev:device.id,viewerID:viewer,highResolution:true});
}
function showPicture(key) {
  const uri=images.get(key);
  if(!uri) return;
  show('图片');
  const img=el('img');img.src=uri;
  sheet.append(img,button('关闭',closeSheet));
}
function nextMedia(){
  if(online()&&!activeMedia && mediaQueue.length) {
    const {id,n,open}=mediaQueue.shift();
    transfer('media',{ev:id,n},id+':'+n);
    const r=requests.get(activeMedia); if(r)r.open=open;
  }
}
function chunk(p) {
  const r=requests.get(p.id);
  if(!r)return;
  try {
    if(!Number.isInteger(p.total)||p.total<0||p.total>16777216||p.n!==r.size)throw Error();
    if(!r.size){r.attachments=p.attachments||[];r.total=p.total;}
    if(r.total!==p.total)throw Error();
    const part=atob(p.bytes);
    r.parts.push(part);r.size+=part.length;
    if(r.size>p.total)throw Error();
    if(r.size<p.total) {
      if(visibleFile===p.id)sheet.firstChild.textContent='正在读取 '+Math.round(100*r.size/p.total)+'%';
      resetTimeout(p.id,r);return;
    }
    clearTimeout(r.timer);
    const bytes=r.parts.join('');
    requests.delete(p.id);
    if(r.kind==='media') {
      activeMedia=null;
      if(bytes.startsWith('\xff\xd8')) {
        const uri='data:image/jpeg;base64,'+btoa(bytes);
        images.set(r.key,uri);showMedia(r.key,uri);
        if(r.open)showPicture(r.key);
      } else {mediaState(r.key,'请在 Mac 查看');if(r.open)toast('此类附件请在 Mac 查看');}
      nextMedia();return;
    }
    if(p.id!==visibleFile)return;
    if(bytes.startsWith('%PDF-')) {closeSheet();Phone.pdf(btoa(bytes));return;}
    if(r.kind==='screen'||bytes.startsWith('\xff\xd8')||bytes.startsWith('\x89PNG')) {
      const img=el('img');img.src='data:image/'+(bytes[0]==='\xff'?'jpeg':'png')+';base64,'+btoa(bytes);
      sheet.replaceChildren(img);
      if(r.kind==='screen')sheet.append(button('刷新画面',()=>snapshot({id:r.args.ev,name:'设备快照'})));
    } else {
      const text=new TextDecoder('utf-8',{fatal:true}).decode(Uint8Array.from(bytes,x=>x.charCodeAt(0)));
      sheet.replaceChildren(markdown(text,false));
      for(const [n,name] of r.attachments.entries())sheet.append(button(name,()=>documentRequest(r.args.ev,n)));
    }
    sheet.append(button('关闭',closeSheet));sheet.scrollTop=0;
  } catch(e) { transferError(p.id,'无法显示此内容，请在 Mac 上打开。'); }
}
window.webkit={messageHandlers:{
  copyText:{postMessage:t=>Phone.copy(t)},
  historyPage:{postMessage:()=>history(items[0]?.id)},
  openLink:{postMessage:url=>{
    const paper=/^https?:\/\/arxiv\.org\/(?:abs|pdf|html)\/(\d{4}\.\d{4,5})(?:v\d+)?(?:\.pdf)?(?:[?#].*)?$/.exec(url);
    if(paper)documentRequest('paper-arxiv-'+paper[1]);else Phone.link(url);
  }},
  openDocument:{postMessage:id=>documentRequest(id)},
  media:{postMessage:m=>{
    const key=m.id+':'+m.n;
    if(m.open && images.has(key)){showPicture(key);return;}
    if(items.find(x=>x.id===m.id)?.media?.[m.n]?.k==='video'){toast('视频请在 Mac 查看');return;}
    const waiting=requests.get(activeMedia);
    if(waiting?.key===key){if(m.open)waiting.open=true;return;}
    const queued=mediaQueue.find(x=>x.id===m.id && x.n===m.n);
    if(queued){if(m.open)queued.open=true;return;}
    mediaQueue.push(m);nextMedia();
  }}
}};
function page(p) {
  if(p.member!==member)return;
  const rows=p.items||[];
  if(p.before) {
    if(items[0]?.id!==p.before)return;
    items=rows.concat(items);more=!!p.more;
  } else {
    if(p.ts<latestPage)return;
    latestPage=p.ts;
    const i=rows.length?items.findIndex(x=>x.id===rows[0].id):-1;
    if(i>0)items=items.slice(0,i).concat(rows);
    else {items=rows;more=!!p.more;}
  }
  render();
}
function step(p) {
  if(p.draft==null)return;
  const m=p.member||'',key=p.id+'|'+m;
  if(p.draftAt===0){
    if(!p.draft)writing.delete(key);
    else writing.set(key,{id:p.id,m,who:who(m),x:p.draft,dest:targets.get(p.id)??m});
  }else if(writing.get(key)?.x.length===p.draftAt)writing.get(key).x+=p.draft;
  render();
}
let reloadTimer;
function reload(){clearTimeout(reloadTimer);reloadTimer=setTimeout(()=>history(),300);}
window.receive=p=>{
  if(p.t==='state') {connection(p);return;}
  if(demo)return;
  if(p.teamModel && p.ts>=lastTeam){team=p.teamModel;lastTeam=p.ts;updateToolbar();renderModels();}
  switch(p.t){
    case 'roster':
      people=p.members||[];
      if(member&&!people.some(r=>r.id===member))choose('');
      header();break;
    case 'page':page(p);break;
    case 'changed':reload();break;
    case 'asks':asks=p.asks||[];actions();break;
    case 'dismissedAsk': if(p.text)toast(p.text);break;
    case 'steps':step(p);break;
    case 'accepted':
      pending.delete(p.id);render();reload();break;
    case 'reply':
      pending.delete(p.id);if(!p.n)targets.delete(p.id);
      for(const [k,d] of writing)if(d.id===p.id&&(!p.member||p.member===d.m))writing.delete(k);
      render();reload();break;
    case 'route':
      targets.delete(p.id);pending.delete(p.id);if(!routes.some(q=>q.id===p.id))routes.push(p);
      render();actions();break;
    case 'error':failed(p.id,p.text||'Mac 未执行任务。');break;
    case 'sendFailed':
      if(requests.has(p.id))transferError(p.id,'连接中断');
      else failed(p.id,'未确认发送结果，请检查记录。');break;
    case 'catalog':
      if(listID===p.id){list.push(...(p.items||[]));if(tab===1){renderLibrary(p.more);if(!list.length)panel.append(el('p','暂无匹配资料'));}}
      break;
    case 'screen':case 'chunk':chunk(p);break;
    case 'documentError':transferError(p.id,p.text||'暂时无法读取');break;
    case 'devices':devices=p;if(!p.desktopAccess&&viewer)closeSheet();renderDevices();break;
    case 'providers':providers=p.providers;renderModels();break;
    case 'teamModel':if(p.text)toast(p.text);break;
    case 'tokenUsage':usage=p;renderModels();break;
  }
};
$('demo').onclick=()=>{
  demo=true;$('welcome').hidden=true;$('app').hidden=false;
  items=[{id:'q',r:'u',x:'筹资、投资和经营有什么关系？'},
    {id:'a',r:'a',who:'财务顾问',x:'**三者形成一个循环。**\n\n```text\n筹资（找钱） → 投资（买能力） → 经营（赚钱）\n   ↑                        │\n   └── 赚到的钱还债、分红、再投资 ←──┘\n```\n\n| 环节 | 要回答的问题 |\n| --- | --- |\n| 筹资 | 钱从哪里来？ |\n| 投资 | 钱花在哪里？ |\n| 经营 | 怎样产生现金流？ |'}];
  header();$('title').textContent='对话预览';render();window.scrollTo(0,0);
};
function leaveDemo(){demo=false;items=[];connection({state:'pair'});}
window.back=()=>{
  if(!shade.hidden){closeSheet();return true;}
  if(!models.hidden){closeModels();return true;}
  if(demo){leaveDemo();return true;}
  if(tab){selectTab(0);return true;}
  return false;
};
})();
