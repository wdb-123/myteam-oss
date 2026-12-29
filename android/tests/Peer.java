package sale.myteam.android;

import java.security.KeyPair;
import java.nio.charset.StandardCharsets;
import java.io.*;

public class Peer {
    public static void main(String[] args) throws Exception {
        BufferedReader input=new BufferedReader(new InputStreamReader(System.in,StandardCharsets.UTF_8));
        KeyPair pair=Channel.generate();
        String pub=Channel.encode(Channel.point(pair));
        System.out.println(pub);
        String key=input.readLine(),mac=input.readLine(),phone=input.readLine();
        Channel channel=new Channel(pair.getPrivate(),key,mac,phone);
        System.out.println(Channel.confirmation(key,pub));
        for(String line;(line=input.readLine())!=null;) {
            System.out.println(line.startsWith("{")?channel.seal(line):channel.open(line));
        }
    }
}
