using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace HanvonInk {
  public class Receiver {
    [StructLayout(LayoutKind.Sequential)] internal struct Pt { public int x,y; }
    [StructLayout(LayoutKind.Sequential)] internal struct PointerInfo {
      public uint type,id,frame,flags;
      public IntPtr source,target;
      public Pt pixel,metric,pixelRaw,metricRaw;
      public uint time,history;
      public int input;
      public uint keys;
      public ulong counter;
      public uint buttonChange;
    }
    [StructLayout(LayoutKind.Sequential)] internal struct PenInfo {
      public PointerInfo info;
      public uint flags,mask,pressure,rotation;
      public int tiltX,tiltY;
    }
    [StructLayout(LayoutKind.Explicit, Size=152)] internal struct PointerTypeInfo {
      [FieldOffset(0)] public uint type;
      [FieldOffset(8)] public PenInfo pen;
    }
    [DllImport("user32.dll",SetLastError=true)] static extern IntPtr CreateSyntheticPointerDevice(uint type,uint count,uint feedback);
    [DllImport("user32.dll",SetLastError=true)] [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool InjectSyntheticPointerInput(IntPtr device,ref PointerTypeInfo info,uint count);
    [DllImport("user32.dll")] static extern void DestroySyntheticPointerDevice(IntPtr device);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr window,StringBuilder name,int length);
    delegate bool WindowVisitor(IntPtr window,IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(WindowVisitor visitor,IntPtr data);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window,out uint process);
    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr hwnd,int id,uint mods,uint key);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr hwnd,int id);

    const uint Range=2, Contact=4, Down=0x10000, MoveFlag=0x20000, Up=0x40000;
    const uint PenInverted=2, PenEraser=4;
    static readonly IntPtr PerMonitorV2=new IntPtr(-4);
    static int Clip(int n,int min,int max) { return Math.Min(max,Math.Max(min,n)); }
    static double Unit(double n) { return Math.Min(1,Math.Max(0,n)); }
    static Rectangle DefaultArea() {
      Rectangle b=Screen.PrimaryScreen.Bounds;
      // Default to the centered widescreen slide on the primary display.
      int w=Math.Min(b.Width,b.Height*16/9), h=Math.Min(b.Height,b.Width*9/16);
      return new Rectangle(b.X+(b.Width-w)/2,b.Y+(b.Height-h)/2,w,h);
    }

    public static void Run(string host,int port,string token,bool verify,bool automatic=false) {
      Exception error=null;
      Thread ui=new Thread(delegate() {
        try {
          SetProcessDpiAwarenessContext(PerMonitorV2);
          SetThreadDpiAwarenessContext(PerMonitorV2);
          Application.EnableVisualStyles();
          using (Panel panel=new Panel(host,port,token,verify,automatic)) Application.Run(panel);
        } catch(Exception e) { error=e; }
      });
      ui.SetApartmentState(ApartmentState.STA);
      ui.Start(); ui.Join();
      if(error!=null) throw error;
    }

    class Panel : Form {
      volatile bool enabled,closing;
      Point? corner;
      Rectangle area;
      int rotation=1;
      bool preserve=false;
      // 0: device pressure; 1: sensitive response; 2: fixed ink pressure.
      volatile int inkMode=1;
      volatile bool sensitiveEraser=true;
      // 0: PowerPoint; 1: desktop Office; 2: other foreground Windows applications.
      volatile int appScope=1;
      int lastScope=-1;
      static readonly int ownPid=Process.GetCurrentProcess().Id;
      static readonly string SettingsFile=Path.Combine(
         Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"HanvonPptInk-settings.txt");
      readonly object settings=new object();
      readonly Label status=new Label(), bounds=new Label();
      readonly Button toggle=new Button();
      readonly Button settingsButton=new Button();
      TableLayoutPanel details;
      IntPtr device;
      long lastInjection;
      int recovered;
      Rectangle desktop;
      static readonly string LastErrorFile=Path.Combine(
         Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"HanvonPptInk-last-input-error.txt");
      TcpClient socket;
      Thread worker;
      System.Windows.Forms.Timer capture;
      int wait;
      bool first, restoreAfterCapture;
      readonly string host,token;
      readonly int port;
      readonly bool verify, automatic;
      IntPtr lastWin=IntPtr.Zero, verifiedHwnd;
      bool allowed;

      protected override bool ShowWithoutActivation { get { return automatic; } }

      public Panel(string host,int port,string token,bool verify,bool automatic) {
        this.host=host; this.port=port; this.token=token; this.verify=verify; this.automatic=automatic;
        Text="汉王手写";
        Font=new Font("Microsoft YaHei UI",11f);
        AutoScaleMode=AutoScaleMode.Font;
        AutoSize=true; AutoSizeMode=AutoSizeMode.GrowAndShrink;
        StartPosition=FormStartPosition.CenterScreen;
        FormBorderStyle=FormBorderStyle.FixedDialog; MaximizeBox=false;
        if(automatic) WindowState=FormWindowState.Minimized;
        desktop=ScreenBounds(); area=DefaultArea(); LoadSettings();

        var layout=Column();
        int contentWidth=TextRenderer.MeasureText("手写已启用。请在目标应用中选好画笔。",Font).Width+36;
        layout.MinimumSize=new Size(contentWidth+36,0);
        layout.Padding=new Padding(18);
        Controls.Add(layout);

        status.AutoSize=true; status.MaximumSize=new Size(contentWidth,0);
        status.Text="正在连接汉王…";
        AddRow(layout,status,14);
        SetButton(toggle,"启用手写"); toggle.Enabled=false;
        toggle.Click+=(s,e)=>Toggle(true);
        SetButton(settingsButton,"设置");
        settingsButton.Click+=(s,e)=>SetSettingsExpanded(!details.Visible);
        AddRow(layout,Buttons(toggle,settingsButton),0);

        details=Column(); details.Visible=false;
        details.Padding=new Padding(0,20,0,0);
        AddRow(layout,details,0);

        AddRow(details,Heading("书写区域"),8);
        Button a=new Button(), b=new Button(), reset=new Button();
        SetButton(a,"定位左上角"); SetButton(b,"定位右下角"); SetButton(reset,"恢复默认");
        a.Click+=(s,e)=>StartCapture(true); b.Click+=(s,e)=>StartCapture(false);
        reset.Click+=(s,e)=>{ lock(settings){ area=DefaultArea(); corner=null; } ShowArea(); SaveSettings(); };
        AddRow(details,Buttons(a,b,reset),8);
        bounds.AutoSize=true; bounds.MaximumSize=new Size(contentWidth,0);
        ShowArea(); AddRow(details,bounds,12);

        var direction=new ComboBox { DropDownStyle=ComboBoxStyle.DropDownList };
        direction.Items.AddRange(new object[]{"竖放","顺时针横放","逆时针横放"});
        direction.SelectedIndex=rotation;
        direction.SelectedIndexChanged+=(s,e)=>{lock(settings) rotation=direction.SelectedIndex; SaveSettings();};
        AddRow(details,FieldRow("汉王方向",direction),6);
        var shape=new CheckBox { AutoSize=true,Text="保持字形比例",Checked=preserve };
        shape.CheckedChanged+=(s,e)=>{lock(settings) preserve=shape.Checked; SaveSettings();};
        AddRow(details,shape,16);

        AddRow(details,Heading("笔尖与笔尾"),8);
        var boost=new ComboBox { DropDownStyle=ComboBoxStyle.DropDownList };
        boost.Items.AddRange(new object[]{"原始压感","高灵敏（保留压感）","高灵敏（固定线宽）"});
        boost.SelectedIndex=inkMode;
        boost.SelectedIndexChanged+=(s,e)=>{inkMode=boost.SelectedIndex; SaveSettings();};
        AddRow(details,FieldRow("笔尖灵敏度",boost),6);
        var eraserBoost=new CheckBox {AutoSize=true,Text="笔尾轻擦增强",Checked=sensitiveEraser};
        eraserBoost.CheckedChanged+=(s,e)=>{sensitiveEraser=eraserBoost.Checked; SaveSettings();};
        AddRow(details,eraserBoost,16);

        var scopes=new ComboBox { DropDownStyle=ComboBoxStyle.DropDownList };
        scopes.Items.AddRange(new object[]{"仅 PowerPoint","Office（含 Word）","所有前台应用"});
        scopes.SelectedIndex=appScope;
        scopes.SelectedIndexChanged+=(s,e)=>{if(enabled)Toggle(); appScope=scopes.SelectedIndex; SaveSettings();};
        AddRow(details,FieldRow("适用应用",scopes),12);
        AddRow(details,new Label {AutoSize=true,Text="Ctrl + Shift + F10  启用或暂停"},0);
        if(verify) {
          var test=new Button(); SetButton(test,"笔输入检测");
          test.Click+=(s,e)=>Probe();
          AddRow(details,test,0); test.Margin=new Padding(0,12,0,0);
        }
        capture=new System.Windows.Forms.Timer { Interval=1000 };
        capture.Tick+=(s,e)=> {
          if(--wait>0) { status.Text="把鼠标移到书写区域的角点，剩余 "+wait+" 秒"; return; }
          capture.Stop(); CaptureCorner(first);
        };
        Shown+=(s,e)=> {
          RegisterHotKey(Handle,1,0x4006,(uint)Keys.F8);
          RegisterHotKey(Handle,2,0x4006,(uint)Keys.F9);
          RegisterHotKey(Handle,3,0x4006,(uint)Keys.F10);
          worker=new Thread(Read){IsBackground=true,Name="Hanvon pen"};
          worker.Start();
        };
        FormClosing+=(s,e)=> {
          closing=true; enabled=false;
          if(socket!=null) socket.Close();
          if(worker!=null) worker.Join(650);
          for(int i=1;i<=3;i++) UnregisterHotKey(Handle,i);
        };
      }
      static TableLayoutPanel Column() {
        return new TableLayoutPanel {AutoSize=true,AutoSizeMode=AutoSizeMode.GrowAndShrink,
          ColumnCount=1,RowCount=0,Margin=Padding.Empty};
      }
      static void AddRow(TableLayoutPanel column,Control control,int spaceAfter) {
        int row=column.RowCount++;
        column.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        control.Margin=new Padding(0,0,0,spaceAfter);
        column.Controls.Add(control,0,row);
      }
      static void SetButton(Button button,string title) {
        button.Text=title; button.AutoSize=true; button.AutoSizeMode=AutoSizeMode.GrowAndShrink;
        button.Padding=new Padding(10,4,10,4); button.MinimumSize=new Size(100,34);
      }
      static Control Buttons(params Button[] buttons) {
        var row=new FlowLayoutPanel {AutoSize=true,AutoSizeMode=AutoSizeMode.GrowAndShrink,WrapContents=false};
        foreach(Button button in buttons) {
          button.Margin=new Padding(0,0,8,0); row.Controls.Add(button);
        }
        return row;
      }
      Label Heading(string title) {
        return new Label {Text=title,AutoSize=true,Font=new Font(Font,FontStyle.Bold)};
      }
      Control FieldRow(string title,ComboBox field) {
        var row=new TableLayoutPanel {AutoSize=true,AutoSizeMode=AutoSizeMode.GrowAndShrink,
          ColumnCount=2,RowCount=1,Font=Font};
        field.Font=Font;
        int labelWidth=TextRenderer.MeasureText("笔尖灵敏度",Font).Width+14;
        row.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute,labelWidth));
        row.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        row.RowStyles.Add(new RowStyle(SizeType.Absolute,field.PreferredHeight+4));
        row.Controls.Add(new Label {AutoSize=true,Text=title,Anchor=AnchorStyles.Left,Margin=Padding.Empty},0,0);
        field.Width=TextRenderer.MeasureText("高灵敏（固定线宽）",Font).Width+45;
        field.Anchor=AnchorStyles.Left; field.Margin=Padding.Empty;
        row.Controls.Add(field,1,0);
        return row;
      }
      void SetSettingsExpanded(bool expanded) {
        details.Visible=expanded;
        settingsButton.Text=expanded?"收起设置":"设置";
        PerformLayout();
        if(expanded && WindowState==FormWindowState.Normal) {
          Rectangle work=Screen.FromControl(this).WorkingArea;
          Location=new Point(Clip(Left,work.Left,Math.Max(work.Left,work.Right-Width)),
                             Clip(Top,work.Top,Math.Max(work.Top,work.Bottom-Height)));
        }
      }
      void LoadSettings() {
        try {
          string[] fields=File.ReadAllText(SettingsFile).Trim().Split(',');
          if((fields.Length<9 || fields.Length>11) || fields[0]!="1") return;
          int[] v=Array.ConvertAll(fields,int.Parse);
          Rectangle r=new Rectangle(v[3],v[4],v[5],v[6]);
          if(v[1]>=0 && v[1]<=2) rotation=v[1];
          preserve=v[2]!=0;
          if(v[7]>=0 && v[7]<=2) inkMode=v[7];
          if(v.Length>=10) sensitiveEraser=v[9]!=0;
          if(v.Length>=11 && v[10]>=0 && v[10]<=2) appScope=v[10];
          if(v[8]==1 && r.Width>=80 && r.Height>=60 && SystemInformation.VirtualScreen.Contains(r)) area=r;
        } catch(IOException) {} catch(UnauthorizedAccessException) {} catch(FormatException) {} catch(OverflowException) {}
      }
      void SaveSettings() {
        try {
          lock(settings) File.WriteAllText(SettingsFile,String.Format("1,{0},{1},{2},{3},{4},{5},{6},1,{7},{8}",
            rotation,preserve?1:0,area.X,area.Y,area.Width,area.Height,inkMode,sensitiveEraser?1:0,appScope));
        } catch(IOException) {} catch(UnauthorizedAccessException) {}
      }
      int TipPressure(int raw,int mode) {
        int p=Clip(raw,1,1024);
        if(mode==2) return 512;
        // Mode 3 is only used for a real pen-tail contact, leaving hover untouched.
        if(mode==3 && p<640) return 512 + (p * 128 + 320) / 640;
        // Remap only the light half of the device range; all normal and firm ink keeps its pressure.
        if(mode==1 && p<448) return 288 + (p * 160 + 224) / 448;
        return p;
      }
      static double MillisecondsSince(long start) {
        return (Stopwatch.GetTimestamp()-start)*1000.0/Stopwatch.Frequency;
      }
      bool FinishTip(Pt last,bool erase,int mode,long contactStart,int samples,int pressure) {
        if(mode!=0 && contactStart!=0 && GetForegroundWindow()==lastWin && enabled) {
          // A quick tap can otherwise enter and leave before Office processes it.
          if(samples==1) {
            double gap=5-MillisecondsSince(contactStart);
            if(gap>0) Thread.Sleep((int)Math.Ceiling(gap));
            if(GetForegroundWindow()==lastWin && enabled && !Send(last,MoveFlag|Range|Contact,pressure,erase)) return false;
          }
          double remaining=(erase?24:16)-MillisecondsSince(contactStart);
          if(remaining>0) Thread.Sleep((int)Math.Ceiling(remaining));
        }
        return Send(last,Up|Range,0,erase);
      }
      void ShowArea() { bounds.Text=String.Format("书写区域：{0} × {1}，起点 ({2}, {3})",area.Width,area.Height,area.X,area.Y); }
      void Toggle(bool focusPpt=false) {
        if(!toggle.Enabled) return;
        enabled=!enabled;
        toggle.Text=enabled ? "暂停手写" : "启用手写";
        status.Text=enabled ? "手写已启用。请在目标应用中选好画笔。" : "已暂停。";
        if(enabled && focusPpt) Note(delegate {
          if(enabled && FocusTarget()) status.Text="已启用，已返回目标应用。";
        });
      }
      static bool Eligible(IntPtr window,int scope) {
        if(window==IntPtr.Zero || !IsWindowVisible(window) || IsIconic(window)) return false;
        uint pid;
        GetWindowThreadProcessId(window,out pid);
        if(pid==0 || pid==ownPid) return false;
        try {
          using(Process p=Process.GetProcessById((int)pid)) {
            string process=p.ProcessName.ToUpperInvariant();
            if(process=="POWERPNT") return true;
            if(scope==0) return false;
            if(process=="WINWORD" || process=="ONENOTE" || process=="EXCEL") return true;
            if(scope!=2) return false;
            var name=new StringBuilder(128);
            GetClassName(window,name,name.Capacity);
            string cls=name.ToString();
            return cls!="Progman" && cls!="WorkerW" && cls!="Shell_TrayWnd";
          }
        } catch { return false; }
      }
      bool FocusTarget() {
        int scope=appScope;
        if(Eligible(GetForegroundWindow(),scope)) return true;
        // For all-apps mode let the user select their intended window rather than guessing.
        if(scope==2) return false;
        IntPtr preferred=IntPtr.Zero;
        EnumWindows(delegate(IntPtr window,IntPtr unused) {
          if(!Eligible(window,scope))return true;
          var name=new StringBuilder(128);
          GetClassName(window,name,name.Capacity);
          string cls=name.ToString();
          if(cls=="#32770" || cls=="NetUIHWND")return true;
          preferred=window;
          return false;
        },IntPtr.Zero);
        return preferred!=IntPtr.Zero && SetForegroundWindow(preferred);
      }
      void StartCapture(bool p) {
        restoreAfterCapture=automatic && (enabled || restoreAfterCapture);
        if(enabled) Toggle();
        first=p; wait=3;
        status.Text=p?"3 秒内将鼠标移到左上角。":"3 秒内将鼠标移到右下角。"; capture.Start();
      }
      void CaptureCorner(bool left) {
        Point cursor=Cursor.Position;
        lock(settings) {
          if(left) { corner=cursor; status.Text="已定位左上角，请定位右下角。"; }
          else if(corner.HasValue && cursor.X-corner.Value.X>=80 && cursor.Y-corner.Value.Y>=60) {
            area=Rectangle.FromLTRB(corner.Value.X,corner.Value.Y,cursor.X+1,cursor.Y+1);
            status.Text=restoreAfterCapture?"已定位。回到目标应用即可下笔。":"已定位。点「启用手写」，切回目标应用。";
          } else status.Text="请先设左上角，再设右下角。";
        }
        ShowArea(); SaveSettings();
        if(restoreAfterCapture && toggle.Enabled && !closing) {
          enabled=true; toggle.Text="暂停手写";
        }
        restoreAfterCapture=false;
      }
      protected override void WndProc(ref Message msg) {
        if(msg.Msg==0x312) {
          int i=msg.WParam.ToInt32();
          if(i==1||i==2) {
            restoreAfterCapture=automatic && enabled;
            if(enabled) Toggle(); CaptureCorner(i==1);
          }
          if(i==3) Toggle();
        }
        base.WndProc(ref msg);
      }
      void Probe() {
        Form form=new InkProbe();
        form.StartPosition=FormStartPosition.CenterScreen;
        form.ClientSize=new Size(750,475);
        Rectangle old;
        lock(settings) old=area;
        form.Shown+=(s,e)=> {
          verifiedHwnd=form.Handle;
          lock(settings) area=form.RectangleToScreen(form.ClientRectangle);
          if(!enabled) Toggle();
        };
        form.FormClosed+=(s,e)=> { verifiedHwnd=IntPtr.Zero; lock(settings) area=old; if(enabled) Toggle(); };
        form.Show(this);
      }
      bool TargetActive() {
        IntPtr now=GetForegroundWindow();
        int scope=appScope;
        if(now==lastWin && scope==lastScope && now!=verifiedHwnd) return allowed;
        lastWin=now; lastScope=scope;
        if(now==IntPtr.Zero) return allowed=false;
        if(verify && now==verifiedHwnd) return allowed=true;
        return allowed=Eligible(now,scope);
      }
      static Rectangle ScreenBounds() {
        return new Rectangle(GetSystemMetrics(76),GetSystemMetrics(77),GetSystemMetrics(78),GetSystemMetrics(79));
      }
      Pt Map(int rawX,int rawY,out bool inside) {
        Rectangle r, current=ScreenBounds(); int mode; bool keep, changed=false;
        lock(settings) {
          if(current.Width>0 && current.Height>0 && desktop!=current) {
            if(desktop.Width>0 && desktop.Height>0) {
              double sx=(double)current.Width/desktop.Width, sy=(double)current.Height/desktop.Height;
              area=Rectangle.Intersect(current, new Rectangle(
                current.Left+(int)Math.Round((area.X-desktop.X)*sx),
                current.Top+(int)Math.Round((area.Y-desktop.Y)*sy),
                (int)Math.Round(area.Width*sx),(int)Math.Round(area.Height*sy)));
            }
            if(area.Width<80 || area.Height<60) area=DefaultArea();
            desktop=current; corner=null; changed=true;
          }
          r=area; mode=rotation; keep=preserve;
        }
        if(changed) Note(ShowArea);
        double u=rawY/1404.0, v=1-rawX/1872.0, aspect=1872.0/1404.0;
        if(mode==0) aspect=1/aspect;
        else if(mode==1) { double t=u; u=1-v; v=t; }
        else { double t=u; u=v; v=1-t; }
        if(keep) {
          double target=r.Width/(double)r.Height;
          if(target>aspect) v=.5+(v-.5)*target/aspect;
          else u=.5+(u-.5)*aspect/target;
        }
        inside=u>=0 && u<=1 && v>=0 && v<=1;
        return new Pt { x=r.Left+(int)Math.Round(Unit(u)*(r.Width-1)),
                        y=r.Top+(int)Math.Round(Unit(v)*(r.Height-1)) };
      }
      void DropDevice() {
        if(device!=IntPtr.Zero) { DestroySyntheticPointerDevice(device); device=IntPtr.Zero; }
        lastInjection=0;
      }
      int Inject(Pt pt,uint f,int pressure,bool erase) {
        if(device==IntPtr.Zero) {
          device=CreateSyntheticPointerDevice(3,1,3);
          if(device==IntPtr.Zero) return Marshal.GetLastWin32Error();
        }
        Rectangle screen=ScreenBounds();
        if(screen.Width<=0 || screen.Height<=0) return 87;
        Pt pixel=new Pt {
          x=Clip(pt.x-screen.X,0,screen.Width-1),
          y=Clip(pt.y-screen.Y,0,screen.Height-1)
        };
        var info=new PointerTypeInfo { type=3,
          pen=new PenInfo {info=new PointerInfo {type=3,id=1,flags=f,pixel=pixel},
            flags=erase && (f&Range)!=0 ? PenInverted | ((f&Contact)!=0 ? PenEraser : 0u) : 0u,
            mask=1,pressure=(uint)pressure} };
        for(int tries=0; tries<3; tries++) {
          // A wireless batch can arrive all at once; leave a short interval between Win32 calls.
          while(lastInjection!=0 && MillisecondsSince(lastInjection)<.3) Thread.SpinWait(12);
          lastInjection=Stopwatch.GetTimestamp();
          if(InjectSyntheticPointerInput(device,ref info,1)) return 0;
          int error=Marshal.GetLastWin32Error();
          if(error!=21 || tries==2) return error==0?87:error;
          Thread.Sleep(1);
        }
        return 21;
      }
      bool Send(Pt pt,uint f,int pressure,bool erase) {
        int error=Inject(pt,f,pressure,erase);
        if(error==0) return true;
        int original=error;
        if(!closing && (error==87 || error==21)) {
          // Windows may discard the old pointer state after a foreground, display or tip change.
          // Start a clean pointer sequence instead of sending DOWN/UP to the stale device.
          DropDevice();
          if((f&Range)==0) error=0;
          else if(enabled && GetForegroundWindow()==lastWin) {
            error=Inject(pt,MoveFlag|Range,0,erase);
            if(error==0 && (f&Contact)!=0) error=Inject(pt,Down|Range|Contact,pressure,erase);
          } else error=0;
          if(error==0) {
            recovered++;
            if(recovered==1) Note(delegate {status.Text="已自动恢复 Windows 笔输入。";});
          }
        }
        if(!closing) {
          string line=String.Format("{0:o} Windows {1}, after reset {2}, pointer {3:x}, tip {4}, {5} × {6}",
              DateTime.Now,original,error,f,erase?"eraser":"pen",ScreenBounds().Width,ScreenBounds().Height);
          if(verify) Console.WriteLine(line);
          try { File.WriteAllText(LastErrorFile,line+Environment.NewLine); }
          catch(IOException) {} catch(UnauthorizedAccessException) {}
        }
        if(error==0) return true;
        DropDevice();
        enabled=false;
        Note(delegate {toggle.Text="重新启用手写"; status.Text="Windows 笔输入暂不可用（"+error+"）。";});
        return false;
      }
      void Note(Action action) {
        if(closing) return;
        try { BeginInvoke(action); } catch(InvalidOperationException) {}
      }
      void Read() {
        SetThreadDpiAwarenessContext(PerMonitorV2);
        bool inRange=false, touching=false, blocked=false, erase=false, toolSeen=false;
        Pt last=new Pt();
        long contactStart=0;
        int contactSamples=0, lastPressure=0, strokeMode=0;
        int rawMin=1024, rawMax=0, winMin=1024, winMax=0, delivered=0;
        bool reportedEraser=false;
        try {
          using(TcpClient c=new TcpClient()) {
            socket=c;
            if(closing) return;
            c.NoDelay=true;
            c.Connect(host,port);
            NetworkStream net=c.GetStream();
            // Create the Windows pen while the panel opens, before the first physical stroke.
            if(closing) return;
            device=CreateSyntheticPointerDevice(3,1,3);
            if(device==IntPtr.Zero) throw new InvalidOperationException("Windows 不能建立虚拟画笔。");
            enabled=automatic;
            byte[] hello=Encoding.ASCII.GetBytes(token+"\n");
            net.Write(hello,0,hello.Length);
            Note(delegate {
              toggle.Enabled=true;
              if(automatic) {
                toggle.Text="暂停手写";
                status.Text="手写已启用。请在目标应用中选好画笔。";
              } else status.Text="汉王已连接。点「启用手写」开始。";
            });
            byte[] frame=new byte[7];
            while(!closing) {
              int i=0;
              while(i<frame.Length) {
                int n=net.Read(frame,i,frame.Length-i);
                if(n==0) return;
                i+=n;
              }
              int flags=frame[6];
              bool r=(flags&1)!=0, d=(flags&2)!=0;
              bool valid=enabled && TargetActive();
              if(verify && !d && delivered>0) {
                Console.WriteLine("Windows {0}: {1} reports accepted, source {2}-{3}, sent {4}-{5}",
                  reportedEraser?"eraser":"pen",delivered,rawMin,rawMax,winMin,winMax);
                delivered=0; rawMin=winMin=1024; rawMax=winMax=0;
              }
              if(!d) blocked=false;
              bool inside;
              Pt pt=Map(frame[0]|(frame[1]<<8),frame[2]|(frame[3]<<8),out inside);
              if((!valid || !inside) && d) blocked=true;
              if(!valid || blocked || !r || !inside) {
                if(touching) {
                  if(valid && !d && !blocked) FinishTip(last,erase,strokeMode,contactStart,contactSamples,lastPressure);
                  else Send(last,Up|Range,0,erase);
                }
                if(inRange) Send(last,MoveFlag,0,erase);
                inRange=touching=false;
                continue;
              }
              // Retire the old pointer before switching the physical end of the pen.
              bool newEraser=(flags&4)!=0;
              if(toolSeen && newEraser!=erase && (d || !touching)) {
                if(touching) Send(last,Up|Range,0,erase);
                DropDevice();
                inRange=touching=false;
                if(!enabled) {blocked=d; continue;}
              }
              if(!touching) {erase=newEraser; toolSeen=true;}
              if(d && !inRange) {
                if(!Send(pt,MoveFlag|Range,0,erase)) {blocked=true; continue;}
                inRange=true;
              }
              bool releasing=touching && !d;
              uint state=d ? (touching ? MoveFlag : Down)|Range|Contact : (releasing ? Up : MoveFlag)|Range;
              int raw=frame[4]|(frame[5]<<8);
              bool starting=d && !touching;
              if(starting) {
                strokeMode=erase?(sensitiveEraser?3:0):inkMode;
                contactStart=Stopwatch.GetTimestamp(); contactSamples=0;
              }
              int pressure=d ? TipPressure(raw,strokeMode) : 0;
              if(releasing) {
                inRange=FinishTip(last,erase,strokeMode,contactStart,contactSamples,lastPressure) && enabled;
                last=pt; touching=false; continue;
              }
              if(Send(pt,state,pressure,erase)) {
                if(d) { contactSamples++; lastPressure=pressure; }
                if(verify && d) {
                  reportedEraser=erase;
                  delivered++; rawMin=Math.Min(rawMin,raw); rawMax=Math.Max(rawMax,raw);
                  winMin=Math.Min(winMin,pressure); winMax=Math.Max(winMax,pressure);
                }
                last=pt; inRange=true; touching=d;
              } else {
                inRange=touching=false; blocked=d;
              }
            }
          }
        } catch(Exception e) {
          if(!closing) Note(delegate {status.Text="已断开："+e.Message;});
        } finally {
          if(touching) Send(last,Up|Range,0,erase);
          if(inRange && device!=IntPtr.Zero) Send(last,MoveFlag,0,erase);
          DropDevice();
          Note(delegate {
            if(automatic) { Close(); return; }
            if(enabled) Toggle(); toggle.Enabled=false; status.Text="汉王连接已断开。请关闭后，从 Mac 重新启动。";
          });
        }
      }
    }

    internal class InkProbe : Form {
      [DllImport("user32.dll")] static extern bool GetPointerPenInfo(uint id,out PenInfo info);
      int downs=0,updates=0,ups=0, low=1024,high=0;
      Point prev;
      public InkProbe(){
        Text="Windows 原生笔检测：在此画线"; BackColor=Color.White; DoubleBuffered=true;
      }
      protected override void OnPaint(PaintEventArgs e) {
        e.Graphics.FillRectangle(Brushes.White,0,0,Width,42);
        e.Graphics.DrawString(String.Format("Windows 笔：落笔 {0}，移动 {1}，抬笔 {2}，压感 {3}–{4}/1024",downs,updates,ups,high==0?0:low,high),
          Font,Brushes.Black,12,12);
        base.OnPaint(e);
      }
      protected override void WndProc(ref Message m){
        if(m.Msg>=0x245 && m.Msg<=0x247) {
          PenInfo pen;
          if(GetPointerPenInfo((uint)m.WParam.ToInt64()&0xffff,out pen)){
            Point here=PointToClient(new Point(pen.info.pixel.x,pen.info.pixel.y));
            if(m.Msg==0x246) {downs++; prev=here;}
            if(m.Msg==0x247) ups++;
            if((pen.info.flags&Contact)!=0){
              int p=(int)pen.pressure; low=Math.Min(p,low); high=Math.Max(p,high);
              if(m.Msg==0x245) updates++;
              using(Graphics g=CreateGraphics()) using(Pen brush=new Pen(Color.RoyalBlue,1f+7f*p/1024f)){
                g.SmoothingMode=System.Drawing.Drawing2D.SmoothingMode.AntiAlias; g.DrawLine(brush,prev,here);
              }
              prev=here;
            }
            // Redraw the counters without erasing the lines just drawn.
            using(Graphics g=CreateGraphics()){
              g.FillRectangle(Brushes.White,0,0,Width,39);
              g.DrawString(String.Format("Windows 笔：落笔 {0}，移动 {1}，抬笔 {2}，压感 {3}–{4}/1024",downs,updates,ups,high==0?0:low,high),
                Font,Brushes.Black,12,12);
            }
          }
        }
        base.WndProc(ref m);
      }
    }
  }
}
