package sale.myteam.android;

import java.io.*;
import java.util.concurrent.atomic.AtomicBoolean;
import static java.nio.charset.StandardCharsets.UTF_8;

/** Native resources are confined to the paper translation worker. */
final class PocketMT implements AutoCloseable {
    static { System.loadLibrary("pdfium"); System.loadLibrary("papermt"); }
    static native boolean supported();
    private static native long open(String path);
    private static native void close(long handle);
    private static native byte[] run(long handle, byte[] text, AtomicBoolean cancel);
    static native float[] glyphs(byte[] pdf, int page);
    private long handle;
    PocketMT(File file) throws IOException {
        if(!supported())throw new IOException("本机不支持 ARM 点积加速");
        handle=open(file.getAbsolutePath());
        if(handle==0)throw new IOException("模型未能加载，请检查手机内存或重新下载");
    }
    String translate(String text,AtomicBoolean cancel)throws IOException {
        if(handle==0||cancel.get())throw new InterruptedIOException();
        String source=PaperTerms.prompt(text);
        byte[] bytes=run(handle,source.getBytes(UTF_8),cancel);
        if(cancel.get())throw new InterruptedIOException();
        String answer=bytes==null?"":new String(bytes,UTF_8).trim();
        if(answer.isEmpty())throw new IOException("译文不完整，保留原文");
        if(PaperTerms.restore(text,answer).isEmpty()){
            bytes=run(handle,PaperTerms.plain(text).getBytes(UTF_8),cancel);
            if(cancel.get())throw new InterruptedIOException();
            answer=bytes==null?"":new String(bytes,UTF_8).trim();
        }
        return answer;
    }
    public void close(){if(handle!=0){close(handle);handle=0;}}
}
