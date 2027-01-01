package sale.myteam.android;

import java.io.*;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.*;

public final class LocalLibraryTest {
    static void check(boolean ok,String what){if(!ok)throw new AssertionError(what);}
    static String sha(byte[] b) throws Exception {return Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(b));}
    static String sha(File f) throws Exception {return sha(Files.readAllBytes(f.toPath()));}
    public static void main(String[] args) throws Exception {
        File root=Files.createTempDirectory("myteam-local-").toFile();
        File dir=new File(root,"library");
        LocalLibrary store=new LocalLibrary(root);
        try {
            byte[] original="%PDF-1.7 Test".getBytes("UTF-8");
            store.save("../../report", "原始文件", original);
            store.save("attachment","附件",new byte[0]);
            File partial=new File(dir,"download.part");
            Files.write(partial.toPath(),new byte[]{0});
            LocalLibrary reopened=new LocalLibrary(root);
            check(!partial.exists()&&reopened.entries().size()==2&&Arrays.equals(original,reopened.read("../../report")),"persist");
            reopened.save("../../report","新版", new byte[]{1,2,3});
            check(reopened.entries().size()==2&&reopened.entries().contains("新版"),"replace");
            check(dir.listFiles((f,n)->n.endsWith(".body")).length==2,"old body removed on replace");
            check(reopened.remove("attachment")&&reopened.entries().size()==1,"remove");

            // A paper over 16 MB, streamed in 48000-byte blocks out of order, as the relay delivers it.
            int size=LocalLibrary.LEGACY_LIMIT+5_000_123;
            byte[] big=new byte[size];
            new Random(7).nextBytes(big);
            System.arraycopy("%PDF-".getBytes("US-ASCII"),0,big,0,5);
            String digest=sha(big);
            long started=System.nanoTime();
            LocalLibrary.Pending part=reopened.begin("paper-big",size);
            List<Integer> offsets=new ArrayList<>();
            for(int n=0;n<size;n+=48000)offsets.add(n);
            Collections.shuffle(offsets,new Random(3));
            for(int n:offsets)part.write(n,big,n,Math.min(48000,size-n));
            reopened.commit(part,"{\"key\":\"paper-big\"}",digest);
            part.close();
            double seconds=(System.nanoTime()-started)/1e9;
            LocalLibrary again=new LocalLibrary(root);
            File body=again.body("paper-big");
            check(body.length()==size&&digest.equals(sha(body)),"big paper reads back");
            check(again.entries().contains("{\"key\":\"paper-big\"}"),"big paper listed");
            check(Arrays.equals(big,again.read("paper-big",LocalLibrary.LIMIT)),"big paper bytes");
            try{again.read("paper-big");throw new AssertionError("whole-file read of a big paper must be refused");}catch(IOException expected){}

            // A failed checksum keeps the previous version and leaves no temporary files.
            LocalLibrary.Pending bad=again.begin("paper-big",size);
            bad.write(0,big,0,size-1);
            try{again.commit(bad,"{\"key\":\"paper-big\",\"v\":2}",digest);throw new AssertionError("bad checksum accepted");}
            catch(IOException expected){}
            bad.close();
            check(digest.equals(sha(again.body("paper-big")))&&dir.listFiles((f,n)->n.endsWith(".part")).length==0,"old version kept");
            try{again.begin("paper-huge",LocalLibrary.LIMIT+1L);throw new AssertionError("over limit");}catch(IOException expected){}
            LocalLibrary.Pending edge=again.begin("paper-edge",10);
            try{edge.write(5,big,0,6);throw new AssertionError("write past end");}catch(IOException expected){}
            edge.close();

            // An item saved by 0.1.26 and earlier: info, int length, then the body inline.
            File legacy=null;
            for(File f:dir.listFiles((f,n)->n.endsWith(".item"))) {
                try(DataInputStream in=new DataInputStream(new FileInputStream(f))){if(in.readUTF().equals("新版"))legacy=f;}
            }
            byte[] old="%PDF-1.4 legacy 😀".getBytes("UTF-8");
            try(DataOutputStream out=new DataOutputStream(new FileOutputStream(legacy))){out.writeUTF("旧版 😀");out.writeInt(old.length);out.write(old);}
            // A body that no item points at (crash between the two renames) is removed on start.
            File orphan=new File(dir,"0123abcd.body");
            Files.write(orphan.toPath(),new byte[]{1});
            LocalLibrary upgraded=new LocalLibrary(root);
            check(!orphan.exists(),"orphan swept");
            check(upgraded.entries().contains("旧版 😀"),"legacy listed");
            File moved=upgraded.body("../../report");
            check(Arrays.equals(old,Files.readAllBytes(moved.toPath()))&&legacy.length()<200,"legacy moved to its own file");
            check(upgraded.entries().contains("旧版 😀")&&Arrays.equals(old,new LocalLibrary(root).read("../../report")),"legacy still readable");
            check(upgraded.remove("paper-big")&&!body.exists(),"remove deletes body");
            check(upgraded.clear()&&upgraded.entries().isEmpty(),"clear");
            System.out.printf("PASS local store: %,d-byte paper streamed out of order (%.2fs), SHA-256 check, replace, legacy items, interruption, deletion%n",size,seconds);
        } finally {store.clear();root.delete();}
    }
}
