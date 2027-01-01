package sale.myteam.android;

import java.io.*;
import java.nio.file.Files;
import java.util.*;
import static java.nio.charset.StandardCharsets.US_ASCII;

public final class PaperFetchTest {
    static LocalLibrary store;
    private static void reject(byte[] bytes,long length,PaperFetch fetch) throws Exception {
        int before=store.entries().size();
        try {fetch.read(new ByteArrayInputStream(bytes),length,store,"rejected",s->"{}",(s,t)->{});}
        catch(IOException expected){
            if(store.entries().size()!=before)throw new AssertionError("partial file kept");
            return;
        }
        throw new AssertionError("bad transfer accepted");
    }
    public static void main(String[] args) throws Exception {
        File root=Files.createTempDirectory("myteam-fetch-").toFile();
        store=new LocalLibrary(root);
        try {
            long start=System.nanoTime();
            PaperFetch fetch=new PaperFetch();
            if(args.length>0){
                long size=fetch.fetch(args[0],store,"arxiv",s->"{}",(s,t)->{});
                double seconds=(System.nanoTime()-start)/1e9;
                System.out.printf("Direct PDF %,d bytes %.2fs%n",size,seconds);
                return;
            }
            byte[] pdf="%PDF-1.7\nfixture\n%%EOF\n".getBytes(US_ASCII);
            List<Long> progress=new ArrayList<>();
            long size=fetch.read(new ByteArrayInputStream(pdf),-1,store,"small",s->"{\"size\":"+s+"}",(s,t)->progress.add(s));
            if(size!=pdf.length||!Arrays.equals(store.read("small"),pdf)||progress.isEmpty())throw new AssertionError("progress");
            // Over the old 16 MB cap, with and without a Content-Length: streamed to disk.
            byte[] big=new byte[LocalLibrary.LEGACY_LIMIT+3_000_000];
            Arrays.fill(big,(byte)'x');
            System.arraycopy(pdf,0,big,0,9);
            System.arraycopy("\n%%EOF\n".getBytes(US_ASCII),0,big,big.length-7,7);
            for(long declared:new long[]{big.length,-1}) {
                fetch.read(new ByteArrayInputStream(big),declared,store,"big",s->"{}",(s,t)->{});
                if(!Arrays.equals(Files.readAllBytes(store.body("big").toPath()),big))throw new AssertionError("big paper");
            }
            reject(pdf,pdf.length+1,fetch);
            reject(pdf,LocalLibrary.LIMIT+1L,fetch);
            reject(Arrays.copyOf(pdf,12),-1,fetch);
            reject("not a PDF%%EOF".getBytes(US_ASCII),-1,fetch);
            try {fetch.fetch("1234.12345/foo",store,"x",s->"{}",(s,t)->{});throw new AssertionError("path not rejected");}
            catch(IOException expected){}
            fetch.cancel();
            reject(pdf,pdf.length,fetch);
            System.out.println("PASS: paper progress, missing length, >16 MB streamed to disk, truncation, invalid PDF, size cap, ID and cancellation");
        } finally {store.clear();root.delete();}
    }
}
