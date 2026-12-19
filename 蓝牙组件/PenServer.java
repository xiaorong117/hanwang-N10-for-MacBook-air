package hanvon.bt;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Arrays;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public final class PenServer {
    private static final String DIR="/data/local/tmp/hanvon-ppt-bt";
    private static final Pattern DEVICE=Pattern.compile("/dev/input/event[0-9]+");
    private static final Pattern SPACE=Pattern.compile("\\s+");
    private static final Pattern AXIS=Pattern.compile("\\bABS_([XY])\\s*: value (-?[0-9]+)");
    public static void main(String[] args) throws Exception {
        byte[] token=new String(Files.readAllBytes(Paths.get(DIR,"token")),StandardCharsets.US_ASCII)
            .trim().getBytes(StandardCharsets.US_ASCII);
        if(token.length!=48) throw new IllegalStateException("Missing setup token");
        while(true){
            try(Socket socket=new Socket()){
                socket.connect(new InetSocketAddress(InetAddress.getByName("127.0.0.1"),47321),1000);
                socket.setTcpNoDelay(true);
                OutputStream out=socket.getOutputStream();
                out.write(token);
                if(socket.getInputStream().read()==1) {
                    String path=penDevice();
                    Process process=new ProcessBuilder("/system/bin/sh","-c",
                        "getevent -lp "+path+"; exec getevent -lt "+path).start();
                    Thread closeWatcher=new Thread(()->{
                        try {while(socket.getInputStream().read()!=-1) {}}
                        catch(IOException ignored) {}
                        process.destroy();
                    },"pen-reader-end");
                    closeWatcher.setDaemon(true);
                    closeWatcher.start();
                    try(BufferedReader in=new BufferedReader(new InputStreamReader(process.getInputStream()))){
                        stream(in,out);
                    } finally {process.destroy();}
                }
            }catch(IOException e){}
            Thread.sleep(1500);
        }
    }

    private static String penDevice() throws Exception {
        Process p=new ProcessBuilder("/system/bin/getevent","-lp").start();
        String path=null;
        try(BufferedReader rd=new BufferedReader(new InputStreamReader(p.getInputStream()))) {
            for(String line; (line=rd.readLine())!=null;) {
                Matcher match=DEVICE.matcher(line);
                if(match.find()) path=match.group();
                if(path!=null && line.trim().equals("name:     \"pen_touch\"")) return path;
            }
        } finally { p.destroy(); }
        throw new java.io.IOException("No pen digitizer");
    }

    private static void stream(BufferedReader in,OutputStream out) throws Exception {
        byte[] frame=new byte[7], last=new byte[7];
        int x=0,y=0,p=0, axes=0, previous=0;
        boolean tip=false,pen=false,eraser=false,finger=false;
        for(String line;(line=in.readLine())!=null;) {
            if(line.contains(": value ")) {
                Matcher axis=AXIS.matcher(line);
                if(axis.find()) {
                    int value=Integer.parseInt(axis.group(2));
                    if(axis.group(1).equals("X")) { x=value; axes|=1; }
                    else { y=value; axes|=2; }
                }
            }
            String[] fields=SPACE.split(line.trim());
            int n=fields.length;
            if(n<4) continue;
            String k=fields[n-3], name=fields[n-2], val=fields[n-1];
            if(k.equals("EV_ABS")) {
                if(name.equals("ABS_X")) {x=Integer.parseInt(val,16); axes|=1;}
                if(name.equals("ABS_Y")) {y=Integer.parseInt(val,16); axes|=2;}
                if(name.equals("ABS_PRESSURE")) p=clip(Integer.parseInt(val,16),1024);
            } else if(k.equals("EV_KEY")) {
                boolean on=val.equals("DOWN");
                switch(name) {
                    case "BTN_DIGI": case "BTN_TOOL_PEN": pen=on; break;
                    case "BTN_TOOL_RUBBER": eraser=on; break;
                    case "BTN_TOOL_FINGER": finger=on; break;
                    case "BTN_TOUCH": tip=on; break;
                }
            } else if(k.equals("EV_SYN") && name.equals("SYN_REPORT") && axes==3) {
                boolean active=(pen||eraser)&&!finger;
                int flags=(active?1:0)|(active&&tip?2:0)|(active&&eraser?4:0);
                set16(frame,0,clip(x,1872)); set16(frame,2,clip(y,1404)); set16(frame,4,(flags&2)!=0?p:0);
                frame[6]=(byte)flags;
                if((flags!=0 || previous!=0) && !Arrays.equals(frame,last)) {
                    out.write(frame);
                    System.arraycopy(frame,0,last,0,frame.length);
                }
                previous=flags;
            }
        }
    }

    private static int clip(int v,int max) { return Math.min(max,Math.max(0,v)); }
    private static void set16(byte[] out,int i,int v) { out[i]=(byte)v; out[i+1]=(byte)(v>>>8); }
}
