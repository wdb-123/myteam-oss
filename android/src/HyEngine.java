package sale.myteam.android;

import android.content.Context;
import android.os.Build;
import android.util.Log;
import java.io.*;
import java.nio.*;
import java.nio.channels.FileChannel;
import java.nio.file.*;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.atomic.AtomicBoolean;
import static java.nio.charset.StandardCharsets.UTF_8;

/** STQ model preparation and a single shared decoder. Owned by the paper queue. */
final class HyEngine implements AutoCloseable {
    static final String TAG="MyteamMT", FILE="Hy-MT3-1.8B-1.25bit.gguf";
    static final long SIZE=461860960L;
    static final String HASH="ee49647762285b7febad4cfa91b00ad0dcce08de7adc4e4645acb2740cf326cf";
    private static final String Q4_HASH="2400962a6e06c19b50a7746cc535dc1393baba1a8f8dcb5184ff2b07cfc5ad49";
    private static final String READY="hy3-"+Q4_HASH+".gguf";
    private static native boolean beginPack(String program);
    private static native void endPack();
    private static native boolean convert(ByteBuffer in,ByteBuffer out,int blocks,boolean gpu,boolean gate);
    private static native long open(String model,String libDir,boolean htp);
    private static native byte[][] infer(long handle,byte[][] src,AtomicBoolean stop);
    private static native void release(long handle);
    static File prepared(Context ctx){return new File(ctx.getCacheDir(),READY);}
    private long handle;
    private boolean npu;
    private final String path,libs;
    String backend(){return npu?"NPU":"CPU";}
    static boolean supported(){return Build.VERSION.SDK_INT>=31&&"SM8650".equalsIgnoreCase(Build.SOC_MODEL);}
    HyEngine(Context ctx,File source,AtomicBoolean stop)throws Exception{
        System.loadLibrary("hyjni");
        File file=prepared(ctx);
        if(file.length()!=1076850784L){
            if(!matches(source,HASH))throw new IOException("模型文件已损坏，请重新下载");
            if(file.getParentFile().getUsableSpace()<1200000000L)throw new IOException("加速模型需要约 1.2 GB 可用空间");
            File tmp=new File(file+".part");
            try{
                try(InputStream input=ctx.getAssets().open("hy.cl")){
                    ByteArrayOutputStream bytes=new ByteArrayOutputStream();byte[] buf=new byte[4096];
                    for(int n;(n=input.read(buf))!=-1;)bytes.write(buf,0,n);
                    boolean gpu=beginPack(new String(bytes.toByteArray(),UTF_8));
                    writeModel(source,tmp,gpu,stop);
                }finally{endPack();}
                if(!matches(tmp,Q4_HASH))throw new IOException("加速权重校验失败");
                Files.move(tmp.toPath(),file.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
            }finally{tmp.delete();}
        }
        path=file.getAbsolutePath();libs=ctx.getApplicationInfo().nativeLibraryDir;
        if(stop.get())throw new InterruptedIOException();
        handle=open(path,libs,true);
        npu=handle!=0;
        if(!npu)cpu();
    }
    private void cpu()throws IOException{
        close();npu=false;handle=open(path,libs,false);
        if(handle==0)throw new IOException("本机模型加载失败");
    }
    private static boolean matches(File f,String hash)throws Exception{
        MessageDigest md=MessageDigest.getInstance("SHA-256");
        try(InputStream in=new FileInputStream(f)){
            byte[] buf=new byte[262144];
            for(int n;(n=in.read(buf))!=-1;)md.update(buf,0,n);
        }
        StringBuilder s=new StringBuilder();
        for(byte b:md.digest())s.append(String.format(Locale.ROOT,"%02x",b&255));
        return hash.contentEquals(s);
    }
    // Offsets are specific to the immutable, digest-checked AngelSlim GGUF above.
    private static void writeModel(File source,File dest,boolean gpu,AtomicBoolean stop)throws IOException{
        final int headerSize=5090368,maxBlocks=49152;
        try(RandomAccessFile in=new RandomAccessFile(source,"r");RandomAccessFile out=new RandomAccessFile(dest,"rw")){
            byte[] bytes=new byte[headerSize];in.readFully(bytes);
            ByteBuffer h=ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN);
            h.putInt(5069476,2);h.position(5069480);
            ByteBuffer input=ByteBuffer.allocateDirect(maxBlocks*42),output=ByteBuffer.allocateDirect(maxBlocks*144);
            out.setLength(0);out.seek(headerSize);
            FileChannel from=in.getChannel(),to=out.getChannel();
            int checked=0;
            for(int i=0;i<354;i++){
                if(stop.get())throw new InterruptedIOException();
                int length=(int)h.getLong();byte[] name=new byte[length];h.get(name);
                int dim=h.getInt(),count=1;
                for(int j=0;j<dim;j++)count=Math.multiplyExact(count,(int)h.getLong());
                int pos=h.position(),type=h.getInt();long offset=h.getLong();
                long next=(out.getFilePointer()+31)&~31L;
                out.seek(next);in.seek(headerSize+offset);
                h.putLong(pos+4,next-headerSize);
                if(type==44){
                    int blocks=count/256;h.putInt(pos,2);
                    input.clear();input.limit(blocks*42);
                    while(input.hasRemaining())if(from.read(input)<=0)throw new EOFException();
                    input.flip();output.clear();output.limit(blocks*144);
                    boolean test="blk.0.ffn_gate.weight".equals(new String(name,UTF_8));
                    if(!convert(input,output,blocks,gpu,test)){
                        gpu=false;
                        if(!convert(input,output,blocks,false,false))throw new IOException("权重打包失败");
                    }
                    if(gpu)checked++;
                    while(output.hasRemaining())to.write(output);
                }else{
                    int remaining=type==14?count/256*210:count*4;
                    while(remaining>0){
                        if(stop.get())throw new InterruptedIOException();
                        int n=Math.min(remaining,input.capacity());input.clear();input.limit(n);
                        int got=from.read(input);if(got<=0)throw new EOFException();
                        input.flip();while(input.hasRemaining())to.write(input);remaining-=got;
                    }
                }
            }
            out.seek(0);out.write(bytes);out.getFD().sync();
            Log.i(TAG,"OpenCL tensors="+checked+"/224");
        }
    }
    String[] translate(List<PocketPage.Block> rows,int start,int n,AtomicBoolean stop)throws IOException{
        byte[][] prompts=new byte[n][];
        for(int i=0;i<n;i++)prompts[i]=PaperTerms.prompt(rows.get(start+i).text).getBytes(UTF_8);
        byte[][] answer=infer(handle,prompts,stop);
        if(stop.get())throw new InterruptedIOException();
        if(answer==null&&npu){cpu();answer=infer(handle,prompts,stop);}
        if(stop.get())throw new InterruptedIOException();
        if(answer==null)throw new IOException("本页有超长段落，无法完成翻译");
        String[] result=new String[n];
        for(int i=0;i<n;i++){
            String src=rows.get(start+i).text;
            String text=answer[i]==null?"":new String(answer[i],UTF_8).trim();
            result[i]=PaperTerms.restore(src,text);
            if(result[i].isEmpty()){
                byte[][] plain={PaperTerms.plain(src).getBytes(UTF_8)};
                byte[][] retry=infer(handle,plain,stop);
                if(stop.get())throw new InterruptedIOException();
                if(retry!=null&&retry[0]!=null)
                    result[i]=PaperTerms.restore(src,new String(retry[0],UTF_8).trim());
                Log.i(TAG,"plain retry accepted="+!result[i].isEmpty());
            }
        }
        return result;
    }
    public void close(){if(handle!=0){release(handle);handle=0;}}
}
