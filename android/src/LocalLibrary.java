package sale.myteam.android;

import java.io.*;
import java.nio.file.*;
import java.security.MessageDigest;
import java.util.*;
import static java.nio.charset.StandardCharsets.UTF_8;

// The index travels with the content. Only a fully received file is visible after a restart.
// An item is "<id>.item": the info, then either the body inline (files saved before 0.1.27,
// at most 16 MB) or a marker, the length and the name of its own "<random>.body" file.
// A body is never rewritten in place: a new download gets a new body, the item is swapped
// atomically, then the old body is removed. A reader that still has the old one open keeps it.
final class LocalLibrary {
    private final File dir;
    static final int LIMIT = 200 * 1024 * 1024;
    /** Inline bodies from earlier versions were at most this size. */
    static final int LEGACY_LIMIT = 16 * 1024 * 1024;
    private static final int SEPARATE = -1;
    LocalLibrary(File root) {
        dir=new File(root,"library");
        File[] partial=dir.listFiles((f,n)->n.endsWith(".part"));
        if(partial!=null) for(File f:partial) f.delete();
        sweep();
    }
    private File file(String id) throws IOException {
        if(id==null||id.isEmpty()||id.length()>1024)throw new IOException("Invalid key");
        try {
            byte[] digest=MessageDigest.getInstance("SHA-256").digest(id.getBytes(UTF_8));
            return new File(dir,Base64.getUrlEncoder().withoutPadding().encodeToString(digest)+".item");
        } catch(java.security.NoSuchAlgorithmException error){throw new IOException(error);}
    }

    /** What an item points at: an inline body (legacy) or a separate file. */
    private static final class Item {
        String info; long length; long offset; File body;
    }
    private Item item(File f) throws IOException {
        try(DataInputStream in=new DataInputStream(new BufferedInputStream(new FileInputStream(f)))) {
            Item it=new Item();
            it.info=in.readUTF();
            int marker=in.readInt();
            if(marker==SEPARATE) {
                it.length=in.readLong();
                String name=in.readUTF();
                if(!name.matches("[A-Za-z0-9_-]{1,80}\\.body"))throw new IOException("Invalid body");
                it.body=new File(dir,name);
                if(it.length<0||it.length>LIMIT||it.body.length()!=it.length)throw new IOException("Incomplete file");
            } else {
                if(marker<0||marker>LEGACY_LIMIT)throw new IOException("Incomplete file");
                it.length=marker;
                if(in.available()!=marker)throw new IOException("Incomplete file");
                it.offset=f.length()-marker;
            }
            return it;
        }
    }

    /** A download in progress: a preallocated ".part" file written at any offset. */
    final class Pending implements Closeable {
        final String key; final long size;
        private final File part;
        private final RandomAccessFile out;
        private boolean closed;
        private Pending(String key,long size) throws IOException {
            this.key=key;this.size=size;
            part=File.createTempFile("pull-",".part",dir);
            out=new RandomAccessFile(part,"rw");
            out.setLength(size);
        }
        synchronized void write(long offset,byte[] data,int from,int length) throws IOException {
            if(closed)throw new IOException("Closed");
            if(offset<0||length<0||offset+length>size)throw new IOException("Out of range");
            out.seek(offset);out.write(data,from,length);
        }
        /** The first bytes of the file, to check a PDF header once everything has arrived. */
        synchronized byte[] head(int n) throws IOException {
            byte[] b=new byte[(int)Math.min(n,size)];
            out.seek(0);out.readFully(b);return b;
        }
        synchronized byte[] tail(int n) throws IOException {
            byte[] b=new byte[(int)Math.min(n,size)];
            out.seek(size-b.length);out.readFully(b);return b;
        }
        /** Standard Base64 of the SHA-256 of what was written. */
        synchronized String sha256() throws IOException {
            try {
                MessageDigest digest=MessageDigest.getInstance("SHA-256");
                byte[] buf=new byte[262144];
                out.seek(0);
                for(int n;(n=out.read(buf))!=-1;)digest.update(buf,0,n);
                return Base64.getEncoder().encodeToString(digest.digest());
            } catch(java.security.NoSuchAlgorithmException e){throw new IOException(e);}
        }
        @Override public synchronized void close() {
            if(closed)return;
            closed=true;
            try{out.close();}catch(IOException ignored){}
            part.delete();
        }
    }
    synchronized Pending begin(String key,long size) throws IOException {
        file(key);
        if(size<0||size>LIMIT)throw new IOException("Too large");
        if(!dir.isDirectory()&&!dir.mkdirs())throw new IOException("No storage");
        return new Pending(key,size);
    }
    /** Makes a complete download visible under its key. On failure nothing changes. */
    void commit(Pending p,String info,String sha256) throws IOException {
        synchronized(p) {
            if(p.closed)throw new IOException("Closed");
            if(sha256!=null&&!sha256.equals(p.sha256()))throw new IOException("Checksum mismatch");
            p.out.getFD().sync();
        }
        synchronized(this) {
            File target=file(p.key);
            Item old=null;
            try{if(target.isFile())old=item(target);}catch(IOException ignored){}
            String name=UUID.randomUUID().toString().replace("-","")+".body";
            File body=new File(dir,name);
            synchronized(p) {
                p.out.close();p.closed=true;
                Files.move(p.part.toPath(),body.toPath(),StandardCopyOption.ATOMIC_MOVE);
            }
            try {
                writeItem(target,info,p.size,name);
            } catch(IOException failed){body.delete();throw failed;}
            if(old!=null&&old.body!=null&&!old.body.equals(body))old.body.delete();
        }
    }
    private void writeItem(File target,String info,long length,String bodyName) throws IOException {
        File tmp=File.createTempFile("item-",".part",dir);
        try {
            try(FileOutputStream stream=new FileOutputStream(tmp);
                DataOutputStream out=new DataOutputStream(new BufferedOutputStream(stream))) {
                out.writeUTF(info);out.writeInt(SEPARATE);out.writeLong(length);out.writeUTF(bodyName);
                out.flush();stream.getFD().sync();
            }
            Files.move(tmp.toPath(),target.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
        } finally {tmp.delete();}
    }
    void save(String key,String info,byte[] data) throws IOException {
        Pending p=begin(key,data.length);
        try {p.write(0,data,0,data.length);commit(p,info,null);}
        finally {p.close();}
    }
    synchronized List<String> entries() {
        List<String> rows=new ArrayList<>();
        File[] files=dir.listFiles((f,n)->n.endsWith(".item"));
        if(files==null)return rows;
        for(File f:files)try{rows.add(item(f).info);}catch(IOException ignored){}
        return rows;
    }
    /**
     * The stored file on its own, for PdfRenderer, hashing and export. An inline body from
     * an earlier version is moved into its own file the first time it is asked for.
     */
    synchronized File body(String key) throws IOException {
        File target=file(key);
        Item it=item(target);
        if(it.body!=null)return it.body;
        String name=UUID.randomUUID().toString().replace("-","")+".body";
        File body=new File(dir,name), tmp=File.createTempFile("pull-",".part",dir);
        try {
            try(InputStream in=new FileInputStream(target);FileOutputStream out=new FileOutputStream(tmp)) {
                long skip=it.offset;
                while(skip>0){long n=in.skip(skip);if(n<=0)throw new EOFException();skip-=n;}
                copy(in,out,it.length);
                out.getFD().sync();
            }
            Files.move(tmp.toPath(),body.toPath(),StandardCopyOption.ATOMIC_MOVE);
            try{writeItem(target,it.info,it.length,name);}catch(IOException failed){body.delete();throw failed;}
            return body;
        } finally {tmp.delete();}
    }
    static void copy(InputStream in,OutputStream out,long length) throws IOException {
        byte[] buf=new byte[262144];
        long left=length;
        while(left>0){
            int n=in.read(buf,0,(int)Math.min(buf.length,left));
            if(n<0)throw new EOFException();
            out.write(buf,0,n);left-=n;
        }
    }
    /** Whole file in memory: only for small files. Large files go through body(). */
    byte[] read(String key,int max) throws IOException {
        File body=body(key);
        if(body.length()>max)throw new IOException("Too large");
        return Files.readAllBytes(body.toPath());
    }
    byte[] read(String key) throws IOException {return read(key,LEGACY_LIMIT);}
    synchronized boolean remove(String key) throws IOException {
        File target=file(key);
        Item it=null;
        try{if(target.isFile())it=item(target);}catch(IOException ignored){}
        boolean removed=Files.deleteIfExists(target.toPath());
        if(it!=null&&it.body!=null)it.body.delete();
        return removed;
    }
    /** Bodies no item points at: left by a crash between the two renames of a commit. */
    private synchronized void sweep() {
        File[] bodies=dir.listFiles((f,n)->n.endsWith(".body"));
        if(bodies==null||bodies.length==0)return;
        Set<File> used=new HashSet<>();
        File[] items=dir.listFiles((f,n)->n.endsWith(".item"));
        if(items!=null)for(File f:items)try{Item it=item(f);if(it.body!=null)used.add(it.body);}catch(IOException ignored){}
        for(File b:bodies)if(!used.contains(b))b.delete();
    }
    synchronized boolean clear() {
        File[] files=dir.listFiles();
        if(files!=null)for(File f:files)if(!f.delete())return false;
        return !dir.exists()||dir.delete();
    }
}
