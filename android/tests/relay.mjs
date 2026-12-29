// Use the repository's local relay and simulated Mac. Never connects to a real account.
import {spawn,execFileSync} from 'node:child_process';
import {createInterface} from 'node:readline';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
const dir=mkdtempSync(join(tmpdir(),'android-check-'));
const port=String(20000+Math.floor(Math.random()*25000));
const java=process.env.JAVA_HOME+'/bin/java';
const next=async lines=>{
  const value=await lines.next();
  assert.ok(!value.done,'peer exited');
  return value.value;
};
let mac,phone,auth='';
const lines=proc=>createInterface({input:proc.stdout})[Symbol.asyncIterator]();
async function call(path,body) {
 const res=await fetch('http://127.0.0.1:'+port+'/api/remote/'+path,{
   method:body?'POST':'GET',headers:{'Content-Type':'application/json',...(auth?{Authorization:'Bearer '+auth}:{})},
   body:body&&JSON.stringify(body),signal:AbortSignal.timeout(6000)
 });
 assert.equal(res.status,200);
 return res.json();
}
try{
 execFileSync(java+'c',['-d',dir,'android/src/Channel.java','android/tests/Peer.java']);
 mac=spawn(process.execPath,['scripts/remote-mock-mac.mjs',port],{stdio:['ignore','pipe','inherit']});
 const events=lines(mac);
 let code;
 while(!code)code=(await next(events)).match(/配对码 (\d{8})/)?.[1];
 phone=spawn(java,['-cp',dir,'sale.myteam.android.Peer'],{stdio:['pipe','pipe','inherit']});
 const packets=lines(phone),publicKey=await next(packets);
 const invite=await call('claim',{code,publicKey});
 auth=invite.token;
 const {device}=await call('devices',{kind:'phone',name:'Myteam · Android',publicKey});
 phone.stdin.write([invite.publicKey,invite.mac,device.id,''].join('\n'));
 const check=await next(packets);
 let verified=false,ready=false,after=0;
 const seen=new Set();
 async function send(t,attrs){
   phone.stdin.write(JSON.stringify({v:1,ts:Date.now(),t,id:randomUUID(),...attrs})+'\n');
   await call('messages',{to:invite.mac,body:await next(packets)});
 }
 const start=Date.now();
 while(Date.now()-start<33000){
   const {devices,messages}=await call('poll?after='+after+'&wait=2');
   if(!verified) {let line; do {line=await next(events);} while(!line.includes("确认码")); assert.equal(line.match(/确认码 ([0-9]{6})/)[1],check); verified=true;}
   if(!ready&&devices.some(d=>d.id===invite.mac&&d.link==='approved')){
     ready=true;await send('hello',{live:true});await send('history',{member:'dev'});await send('task',{member:'dev',text:'Android offline smoke'});
   }
   for(const m of messages){
     assert.equal(m.from,invite.mac);
     phone.stdin.write(m.body+'\n');
     const packet=JSON.parse(await next(packets));seen.add(packet.t);after=m.id;
     if(packet.t==='page')assert.ok(packet.items.length);
     if(packet.t==='reply')assert.match(packet.text,/Android offline smoke/);
   }
   if(seen.has('reply'))break;
 }
 for(const t of ['roster','page','accepted','steps','reply'])assert.ok(seen.has(t),t);
 console.log('PASS: local Android Java ↔ mock Mac pairing, confirmation, history, task, steps, encrypted reply');
} finally {
 phone?.kill();mac?.kill('SIGINT');rmSync(dir,{force:true,recursive:true});
}
