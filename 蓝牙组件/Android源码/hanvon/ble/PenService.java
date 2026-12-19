package hanvon.ble;

import android.app.*;
import android.bluetooth.*;
import android.bluetooth.le.*;
import android.content.Intent;
import android.os.*;
import java.io.*;
import java.net.*;
import java.security.MessageDigest;
import java.nio.charset.StandardCharsets;
import java.util.*;

public final class PenService extends Service {
 static final UUID SERVICE = UUID.fromString("360443eb-e7c9-4bf9-a62f-4d860fa76e71");
 static final UUID DATA= UUID.fromString("360443eb-e7c9-4bf9-a62f-4d860fa76e72");
 static final UUID AUTH= UUID.fromString("360443eb-e7c9-4bf9-a62f-4d860fa76e73");
 static final UUID DESC= UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
 static final byte[] ACK="HANVON-BT-1\n".getBytes(StandardCharsets.US_ASCII);
 static final int PORT=47321;
 Handler h=new Handler(Looper.getMainLooper());
 ArrayDeque<byte[]> queue=new ArrayDeque<>();
 final ArrayDeque<byte[]> arriving=new ArrayDeque<>();
 boolean drainPosted;
 int lastSent=-1;
 boolean fastPhy;
 BluetoothGattServer gatt;
 BluetoothLeAdvertiser advertiser;
 BluetoothGattCharacteristic data;
 BluetoothDevice peer;
 byte[] token;
 boolean waiting, subscribed, greeted, started;
 volatile boolean verified, stop, localReady;
 volatile ServerSocket localServer;
 volatile Socket localSocket;
 int maxData=20;

 public IBinder onBind(Intent intent){return null;}
 public int onStartCommand(Intent intent,int flags,int id) {
  if(started) return START_NOT_STICKY;
  started=true;
  NotificationManager nm=getSystemService(NotificationManager.class);
  nm.createNotificationChannel(new NotificationChannel("pen","汉王手写蓝牙",NotificationManager.IMPORTANCE_LOW));
  startForeground(21,new Notification.Builder(this,"pen").setContentTitle("汉王蓝牙手写已开启").setSmallIcon(android.R.drawable.ic_menu_edit).build());
  token=getSharedPreferences("settings",0).getString("token","").getBytes(StandardCharsets.US_ASCII);
  if(token.length!=48){failed("Missing setup token");return START_NOT_STICKY;}
  BluetoothManager manager=getSystemService(BluetoothManager.class);
  BluetoothAdapter adapter=manager.getAdapter();
  if(adapter==null||!adapter.isEnabled()){failed("Bluetooth is off");return START_NOT_STICKY;}
  fastPhy=adapter.isLe2MPhySupported();
  advertiser=adapter.getBluetoothLeAdvertiser();
  if(advertiser==null){failed("This tablet cannot advertise a BLE service");return START_NOT_STICKY;}
  gatt=manager.openGattServer(this,callback);
  if(gatt==null){failed("Cannot open secure BLE GATT server");return START_NOT_STICKY;}
  data=new BluetoothGattCharacteristic(DATA,BluetoothGattCharacteristic.PROPERTY_NOTIFY,0);
  data.addDescriptor(new BluetoothGattDescriptor(DESC,BluetoothGattDescriptor.PERMISSION_WRITE_ENCRYPTED));
  BluetoothGattCharacteristic auth=new BluetoothGattCharacteristic(AUTH,BluetoothGattCharacteristic.PROPERTY_WRITE,BluetoothGattCharacteristic.PERMISSION_WRITE_ENCRYPTED);
  BluetoothGattService service=new BluetoothGattService(SERVICE,BluetoothGattService.SERVICE_TYPE_PRIMARY);
  service.addCharacteristic(data);service.addCharacteristic(auth);
  if(!gatt.addService(service)) failed("Cannot register GATT service");
  Thread t=new Thread(this::local,"hanvon-btle-pen");t.setDaemon(true);t.start();
  return START_NOT_STICKY;
 }
 final AdvertiseCallback advertising=new AdvertiseCallback() {
  public void onStartSuccess(AdvertiseSettings settings){android.util.Log.i("HanvonBLE","BLE advertising ready");}
  public void onStartFailure(int error){failed("Cannot advertise GATT: "+error);}
 };
 final BluetoothGattServerCallback callback=new BluetoothGattServerCallback(){
  public void onServiceAdded(int status,BluetoothGattService service){
   if(status!=BluetoothGatt.GATT_SUCCESS){failed("Service error "+status);return;}
   h.post(()->advertise(false));
  }
  public void onConnectionStateChange(BluetoothDevice d,int s,int state){
   h.post(()->{ if(state==BluetoothProfile.STATE_CONNECTED&&peer==null){peer=d;maxData=20;}
    else if(state==BluetoothProfile.STATE_DISCONNECTED&&d.equals(peer)){
      peer=null;subscribed=verified=waiting=greeted=false;lastSent=-1;queue.clear();closeLocal();advertise(true);
    } });
  }
  public void onMtuChanged(BluetoothDevice d,int mtu){h.post(()->{if(d.equals(peer))maxData=Math.max(20,mtu-3);});}
  public void onDescriptorWriteRequest(BluetoothDevice d,int req,BluetoothGattDescriptor desc,boolean prepared,boolean resp,int offset,byte[] val){
   h.post(()->{boolean ok=d.equals(peer)&&DESC.equals(desc.getUuid())&&!prepared&&offset==0;
    if(ok) {
      subscribed=Arrays.equals(val,BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE);
      if(!subscribed){verified=waiting=greeted=false;lastSent=-1;queue.clear();closeLocal();}
    }
    if(resp) gatt.sendResponse(d,req,ok?BluetoothGatt.GATT_SUCCESS:BluetoothGatt.GATT_FAILURE,0,null);
   });
  }
  public void onCharacteristicWriteRequest(BluetoothDevice d,int req,BluetoothGattCharacteristic c,boolean prepared,boolean resp,int offset,byte[] val){
   h.post(()->{boolean ok=d.equals(peer)&&AUTH.equals(c.getUuid())&&subscribed&&!prepared&&offset==0&&MessageDigest.isEqual(token,val);
    if(resp) gatt.sendResponse(d,req,ok?BluetoothGatt.GATT_SUCCESS:BluetoothGatt.GATT_FAILURE,0,null);
    if(ok){android.util.Log.i("HanvonBLE","BLE pen subscriber verified");verified=true;greeted=waiting=false;lastSent=-1;queue.clear();
      if(fastPhy) gatt.setPreferredPhy(d,BluetoothDevice.PHY_LE_2M_MASK,BluetoothDevice.PHY_LE_2M_MASK,BluetoothDevice.PHY_OPTION_NO_PREFERRED);
      greet();}
   });
  }
  public void onNotificationSent(BluetoothDevice d,int status){h.post(()->{if(d.equals(peer)){waiting=false;send();}});}
 };
 void advertise(boolean restart) {
  if(stop||advertiser==null)return;
  if(restart)advertiser.stopAdvertising(advertising);
  advertiser.startAdvertising(new AdvertiseSettings.Builder().setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
   .setConnectable(true).setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM).build(),
   new AdvertiseData.Builder().addServiceUuid(new ParcelUuid(SERVICE)).build(),advertising);
 }
 void greet() {
  if(!greeted && verified && localReady && peer!=null && subscribed){
   greeted=true;queue.add(ACK);send();
  }
 }
 void closeLocal() {
  try{if(localSocket!=null)localSocket.close();}catch(IOException ignored){}
 }
 // Keep the first sample of every new physical state plus its latest position.
 // Old intermediate moves are replaceable; down, up and tip-to-eraser changes are not.
 static void appendRecent(ArrayDeque<byte[]> q,byte[] frame,int lastDelivered) {
  byte[] tail=q.peekLast(); int flag=frame[6]&7;
  if(tail!=null && tail.length==7 && (tail[6]&7)==flag){
   Iterator<byte[]> back=q.descendingIterator();back.next();
   byte[] earlier=back.hasNext()?back.next():null;
   if((earlier!=null&&earlier.length==7&&(earlier[6]&7)==flag) ||
      (earlier==null&&lastDelivered==flag))q.removeLast();
  }
  q.addLast(frame);
 }
 void offer(byte[] frame) {
  synchronized(arriving){
   appendRecent(arriving,frame,-1);
   if(drainPosted)return;
   drainPosted=true;
  }
  h.post(()-> {
   synchronized(arriving){
    while(!arriving.isEmpty()){
     byte[] f=arriving.removeFirst();
     if(greeted&&verified&&peer!=null&&subscribed)appendRecent(queue,f,lastSent);
    }
    drainPosted=false;
   }
   send();
  });
 }
 void send(){
  if(waiting||peer==null||!verified||queue.isEmpty()||gatt==null)return;
  byte[] first=queue.removeFirst(), packet;
  if(first.length==7){
   ByteArrayOutputStream out=new ByteArrayOutputStream(maxData);
   out.write(first,0,first.length);
   while(!queue.isEmpty()&&queue.peekFirst().length==7&&out.size()+7<=maxData){byte[] f=queue.removeFirst();out.write(f,0,7);}
   packet=out.toByteArray();
  } else packet=first;
  data.setValue(packet);
  waiting=gatt.notifyCharacteristicChanged(peer,data,false);
  if(waiting && packet.length%7==0) lastSent=packet[packet.length-1]&7;
  if(!waiting)h.postDelayed(this::send,4);
 }
 void local(){
  try(ServerSocket s=new ServerSocket()){
   localServer=s;s.bind(new InetSocketAddress(InetAddress.getByName("127.0.0.1"),PORT));
   while(!stop)try(Socket c=s.accept()){
    localSocket=c; c.setSoTimeout(2000);
    DataInputStream in=new DataInputStream(c.getInputStream());
    byte[] key=new byte[48];in.readFully(key);
    if(!MessageDigest.isEqual(token,key)) continue;
    localReady=true;
    h.post(this::greet);
    while(!stop && !verified && !c.isClosed()){try{Thread.sleep(70);}catch(InterruptedException ignored){}}
    if(stop || c.isClosed()) continue;
    c.getOutputStream().write(1);
    c.setSoTimeout(0);
    while(!stop){byte[] frame=new byte[7];in.readFully(frame);offer(frame);}
   }catch(IOException ignored){}finally{localReady=false;}
  }catch(IOException e){if(!stop)failed("Cannot read local pen: "+e);}
 }
 void failed(String msg){android.util.Log.e("HanvonBLE",msg);stopSelf();}
 public void onDestroy(){
  stop=true;
  try{if(localSocket!=null)localSocket.close();if(localServer!=null)localServer.close();}catch(IOException ignored){}
  if(advertiser!=null)advertiser.stopAdvertising(advertising);
  if(gatt!=null){gatt.close();gatt=null;}
  super.onDestroy();
 }
}
