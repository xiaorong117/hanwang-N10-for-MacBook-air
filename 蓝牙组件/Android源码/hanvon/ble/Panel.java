package hanvon.ble;
import android.app.Activity;
import android.os.Bundle;
import android.content.Intent;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

public final class Panel extends Activity {
 public void onCreate(Bundle b) {
  super.onCreate(b);
  String token=getIntent().getStringExtra("token");
  if(token!=null && token.matches("[a-f0-9]{48}")) getSharedPreferences("settings",0).edit().putString("token",token).apply();
  LinearLayout layout=new LinearLayout(this);
  layout.setPadding(35,35,35,35);
  layout.setOrientation(LinearLayout.VERTICAL);
  TextView info=new TextView(this);
  info.setText("汉王手写蓝牙\n开启后可以返回笔记写字。");
  info.setTextSize(20);
  layout.addView(info);
  Button enable=new Button(this);
  enable.setText("开启蓝牙手写");
  enable.setOnClickListener(v->startForegroundService(new Intent(this,PenService.class)));
  layout.addView(enable);
  Button stop=new Button(this);
  stop.setText("停止蓝牙手写");
  stop.setOnClickListener(v->stopService(new Intent(this,PenService.class)));
  layout.addView(stop);
  setContentView(layout);
  if(token!=null) startForegroundService(new Intent(this,PenService.class));
 }
}
