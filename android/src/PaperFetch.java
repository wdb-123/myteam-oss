package sale.myteam.android;

import java.io.*;
import java.net.*;
import java.util.Arrays;
import static java.nio.charset.StandardCharsets.US_ASCII;

/** Only public identifiers. Never send a relay token, a document path or a title. */
final class PaperFetch {
    interface Progress { void update(long received,long total); }
    private volatile boolean cancelled;
    private volatile HttpURLConnection connection;
    void cancel() {
        cancelled=true;
        HttpURLConnection c=connection;
        if(c!=null)new Thread(c::disconnect,"paper-cancel").start();
    }
    /** Streams the PDF into the library and commits it under key. Returns its size. */
    long fetch(String number,LocalLibrary store,String key,Info info,Progress progress) throws IOException {
        if(!number.matches("[0-9]{4}\\.[0-9]{4,5}(v[0-9]+)?"))throw new IOException("Invalid arXiv ID");
        HttpURLConnection c=(HttpURLConnection)new URL("https://arxiv.org/pdf/"+number).openConnection();
        connection=c;
        try {
            if(cancelled)throw new InterruptedIOException();
            c.setConnectTimeout(4500);
            c.setReadTimeout(6500);
            c.setInstanceFollowRedirects(false);
            c.setUseCaches(false);
            c.setRequestProperty("Accept","application/pdf");
            c.setRequestProperty("Accept-Encoding","identity");
            c.setRequestProperty("User-Agent","Myteam-Android/0.1 (https://myteam.sale)");
            if(c.getResponseCode()!=200)throw new IOException("Unavailable");
            long total=c.getContentLengthLong();
            if(total>LocalLibrary.LIMIT)throw new IOException("Too large");
            try(InputStream in=c.getInputStream()){return read(in,total,store,key,info,progress);}
        } finally {connection=null;c.disconnect();}
    }
    interface Info { String of(long size) throws Exception; }
    /**
     * Without a Content-Length the size is unknown until the end: the body goes to a
     * temporary file first, then into the library. Neither path keeps the PDF in memory.
     */
    long read(InputStream stream,long total,LocalLibrary store,String key,Info info,Progress progress) throws IOException {
        if(total>LocalLibrary.LIMIT)throw new IOException("Too large");
        byte[] buffer=new byte[65536];
        if(total<0) {
            File spill=File.createTempFile("arxiv-",".tmp");
            try {
                long size=0;
                try(OutputStream out=new FileOutputStream(spill)) {
                    long reported=0;
                    for(int n;(n=stream.read(buffer))!=-1;) {
                        if(cancelled||Thread.currentThread().isInterrupted())throw new InterruptedIOException();
                        if(size+n>LocalLibrary.LIMIT)throw new IOException("Too large");
                        out.write(buffer,0,n);size+=n;
                        long now=System.nanoTime();
                        if(now-reported>100000000L){progress.update(size,-1);reported=now;}
                    }
                }
                progress.update(size,-1);
                try(InputStream in=new FileInputStream(spill)){return read(in,size,store,key,info,progress);}
            } finally {spill.delete();}
        }
        try(LocalLibrary.Pending part=store.begin(key,total)) {
            long size=0,reported=0;
            for(int n;(n=stream.read(buffer))!=-1;) {
                if(cancelled||Thread.currentThread().isInterrupted())throw new InterruptedIOException();
                if(size+n>total)throw new IOException("Too large");
                part.write(size,buffer,0,n);size+=n;
                long now=System.nanoTime();
                if(now-reported>100000000L){progress.update(size,total);reported=now;}
            }
            if(size!=total||size<10||!Arrays.equals(part.head(5),"%PDF-".getBytes(US_ASCII))||
               !new String(part.tail(1024),US_ASCII).contains("%%EOF"))
                throw new IOException("Incomplete PDF");
            if(cancelled)throw new InterruptedIOException();
            String row;
            try{row=info.of(size);}catch(Exception e){throw new IOException(e);}
            store.commit(part,row,null);
            return size;
        }
    }
}
