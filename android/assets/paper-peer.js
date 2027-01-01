// Library papers up to this size (the Mac's RemotePacket.paperLimit for paper-v3).
const PAPER_LIMIT=200*1024*1024;
const base64Length=t=>t.length/4*3-(t.endsWith('==')?2:t.endsWith('=')?1:0);
// A download goes straight to Android's private store in pieces. The page holds at
// most one ~1 MB buffer, never the whole file; Java checks size and SHA-256 at the end.
function fileSink(key,size){
  const handle=Phone.beginFile(JSON.stringify({key,size}));
  if(!handle)return null;
  let parts=[],at=0,held=0,done=false,head='';
  const put=(offset,text,length)=>{
    if(done||Phone.writeFile(handle,offset,text)!==length)return false;
    // The first five bytes may arrive split across pieces.
    if(head.length<5&&offset<=head.length)head=(head.slice(0,offset)+atob(text.slice(0,8))).slice(0,5);
    return true;
  };
  function flush(){
    if(!held)return true;
    const joined=new Uint8Array(held);let n=0;
    for(const p of parts){joined.set(p,n);n+=p.length;}
    const text=[];
    for(let i=0;i<held;i+=16383)text.push(String.fromCharCode(...joined.subarray(i,i+16383)));
    const ok=put(at,btoa(text.join('')),held);
    parts=[];held=0;return ok;
  }
  return {
    get head(){return head;},
    flush,
    base64(offset,text){return flush()&&put(offset,text,base64Length(text));},
    bytes(offset,data){
      if(held&&at+held!==offset&&!flush())return false;
      if(!held)at=offset;
      parts.push(new Uint8Array(data));held+=data.byteLength;
      return held<1048576||flush();
    },
    finish(meta){
      if(!flush())return false;
      done=true;return Phone.finishFile(handle,JSON.stringify(meta));
    },
    abort(){if(!done){done=true;parts=[];Phone.abortFile(handle);}}
  };
}
// A Mac-authenticated manifest binds both paths to one immutable PDF. Only the
// paired relay can offer SDP; the WebRTC channel carries ordered binary data.
function receivePaper(id,r,header,{
  transferError,requests,resetTimeout,paperProgress,paperJobs,paperMetadata,localFiles,finishPaper,send
}) {
  if(r.peer||r.size||!Number.isInteger(header.total)||header.total<5||header.total>PAPER_LIMIT||
     !/^[a-zA-Z0-9+/]{43}=$/.test(header.before))return transferError(id,'文献传输头无效');
  const total=header.total, offsets=new Set();
  const meta0=paperMetadata(r.file,header.name||'paper.pdf');
  const sink=fileSink(meta0.key,total);
  if(!sink)return transferError(id,'保存失败，请检查手机可用空间');
  let pc,pipe,bytes=0,viaRelay=false,path='P2P',closed=false;
  function close(){
    closed=true;sink.abort();
    try{pc?.close();}catch{}
  }
  const current=()=>!closed&&requests.get(id)===r;
  const fail=()=>transferError(id,'原件校验失败，请重试');
  function progress(){
    resetTimeout(id,r);
    paperProgress(paperJobs.get(r.file.id),bytes,total);
    if(bytes!==total)return;
    // Android checks SHA-256 before atomic replacement. Never send file data
    // through signalling, or persist a partially received document.
    const meta={...meta0,size:total,saved:Date.now(),
      transport:path,sha256:header.before,elapsed:Date.now()-r.started};
    if(!sink.flush()||sink.head!=='%PDF-'||!sink.finish(meta))return fail();
    clearTimeout(r.timer);requests.delete(id);
    if(!viaRelay&&pipe?.readyState==='open'){
      try{pipe.send('saved');}catch{}
      setTimeout(close,800);
    }else close();
    localFiles.set(meta.key,meta);finishPaper(r.file);
  }
  r.peer={close,block(p){
    if(!current())return;
    if(!viaRelay) {
      viaRelay=true;pc?.close();bytes=0;path='加密中继';
    }
    if(!Number.isInteger(p.n)||p.n<0||p.n>=total||p.n%48000!==0)return fail();
    if(offsets.has(p.n))return;
    const length=Math.min(total-p.n,48000);
    if(typeof p.bytes!=='string'||!/^[A-Za-z0-9+/]*={0,2}$/.test(p.bytes)||p.bytes.length%4||
       base64Length(p.bytes)!==length||!sink.base64(p.n,p.bytes))return fail();
    offsets.add(p.n);
    bytes+=length;progress();
  }};
  resetTimeout(id,r);
  if(!header.text)return;
  async function answer(){
    if(header.text.length>16384)throw Error();
    pc=new RTCPeerConnection({iceServers:[{urls:'stun:stun.l.google.com:19302'}]});
    const c=pc.createDataChannel('paper-v2',{ordered:true,negotiated:true,id:0});
    c.onopen=()=>{
      if(viaRelay||!current()){c.close();return;}
      pipe=c;c.binaryType='arraybuffer';
      pc.getStats().then(stats=>{
        let pair;
        stats.forEach(s=>{if(s.type==='candidate-pair'&&s.state==='succeeded'&&s.nominated)pair=s;});
        if(pair&&[pair.localCandidateId,pair.remoteCandidateId].every(k=>stats.get(k)?.candidateType==='host')&&!viaRelay)
          path='局域网直连';
      }).catch(()=>{});
      c.onmessage=event=>{
        if(!current()||viaRelay)return;
        const b=event.data;
        if(!(b instanceof ArrayBuffer)||!b.byteLength||b.byteLength>16384||bytes+b.byteLength>total){pc.close();return;}
        if(!sink.bytes(bytes,b)){pc.close();return fail();}
        bytes+=b.byteLength;progress();
      };
    };
    await pc.setRemoteDescription({type:'offer',sdp:header.text});
    await pc.setLocalDescription(await pc.createAnswer());
    if(pc.iceGatheringState!=='complete')await new Promise(resolve=>{
      const timer=setTimeout(resolve,720);
      pc.onicecandidate=e=>{if(!e.candidate||e.candidate.type==='srflx'){clearTimeout(timer);resolve();}};
    });
    if(!current()||viaRelay)return;
    const text=pc.localDescription.sdp;
    send('paperAnswer',{id,text:text.length<=16384?text:''});
  }
  answer().catch(()=>{if(current()&&!viaRelay)send('paperAnswer',{id,text:''});});
}
