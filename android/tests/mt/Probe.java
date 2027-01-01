package sale.myteam.android;

import java.io.*;
import java.util.concurrent.atomic.AtomicBoolean;
import android.os.SystemClock;

public final class Probe {
    public static void main(String[] args)throws Exception {
        long t=SystemClock.elapsedRealtime();
        try(PocketMT mt=new PocketMT(new File(args[0]))){
            System.out.println("load ms "+(SystemClock.elapsedRealtime()-t));
            for(String s:new String[]{
                "A policy maps each observation to an action.",
                "Similar current observations can require different actions depending on interaction history.",
                "The loss is defined as L = 2x + 3. We evaluate the model on 12 tasks using 4 independent seeds."
            }){
                long before=SystemClock.elapsedRealtime();
                String answer=mt.translate(s,new AtomicBoolean());
                System.out.println("ms "+(SystemClock.elapsedRealtime()-before)+" "+answer);
                if(!answer.matches("(?s).*[一-龥].*"))throw new AssertionError();
            }
            try(BufferedReader status=new BufferedReader(new FileReader("/proc/self/status"))){
                String line;
                while((line=status.readLine())!=null)if(line.startsWith("VmHWM:"))System.out.println(line);
            }
        }
    }
}
