#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>
#include <errno.h>

static const int deviceID=9241;
static const int64_t eventTag=0x4e31304d;
static NSTextField *label(NSString *text) {
    NSTextField *f=[NSTextField labelWithString:text];
    f.font=[NSFont systemFontOfSize:13];
    return f;
}
static NSButton *btn(NSString *text,id target,SEL action) {
    return [NSButton buttonWithTitle:text target:target action:action];
}
static CGFloat clamp(CGFloat value) { return MIN(1,MAX(0,value)); }

@interface InkProbe : NSView
@property(nonatomic,strong) NSBezierPath *path;
@property(nonatomic,strong) NSTextField *status;
@property(nonatomic) NSInteger strokes;
@end
@implementation InkProbe
-(BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
-(void)mouseDown:(NSEvent *)event {
    if(!self.path)self.path=[NSBezierPath bezierPath];
    NSPoint pos=[self convertPoint:event.locationInWindow fromView:nil];
    [self.path moveToPoint:pos]; [self.path lineToPoint:NSMakePoint(pos.x+.01,pos.y)];
    self.strokes++;
    [self hit:event];
}
-(void)mouseDragged:(NSEvent *)event {
    if(self.path)[self.path lineToPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    [self hit:event];
}
-(void)hit:(NSEvent *)event {
    self.status.stringValue=[NSString stringWithFormat:@"已接收 %ld 笔 · 当前事件压感 %.2f",self.strokes,event.pressure];
    [self setNeedsDisplay:YES];
}
-(void)drawRect:(NSRect)dirty {
    [[NSColor whiteColor] setFill]; NSRectFill(dirty);
    [[NSColor systemBlueColor] setStroke]; self.path.lineWidth=2; [self.path stroke];
}
@end

@interface PenPanel : NSObject <NSApplicationDelegate,NSWindowDelegate>
@property(nonatomic,strong) NSWindow *window;
@property(nonatomic,strong) NSWindow *probe;
@property(nonatomic,strong) InkProbe *probeCanvas;
@property(nonatomic,strong) NSTextField *status;
@property(nonatomic,strong) NSTextField *bounds;
@property(nonatomic,strong) NSButton *enable;
@property(nonatomic,strong) NSPopUpButton *direction;
@property(nonatomic,strong) NSButton *preserve;
@property(nonatomic,strong) NSButton *tablet;
@property(nonatomic,strong) NSStatusItem *statusItem;
@property(nonatomic,strong) NSMutableData *queue;
@property(nonatomic,strong) dispatch_source_t socketReader;
@property(nonatomic) int fd;
@property(nonatomic) int port;
@property(nonatomic) BOOL askOnLaunch;
@property(nonatomic,copy) NSString *secret;
@property(nonatomic) CGRect area;
@property(nonatomic) CGRect oldArea;
@property(nonatomic) CGPoint lt;
@property(nonatomic) BOOL hasLT;
@property(nonatomic) BOOL enabled;
@property(nonatomic) BOOL contact;
@property(nonatomic) BOOL proximity;
@property(nonatomic) BOOL eraser;
@property(nonatomic) BOOL blocked;
@property(nonatomic) BOOL toolTablet;
@property(nonatomic) pid_t target;
@property(nonatomic) CGPoint last;
@property(nonatomic) CGEventSourceRef eventSource;
@end
@implementation PenPanel
-(void)applicationDidFinishLaunching:(NSNotification *)note {
    self.fd=-1;
    self.eventSource=CGEventSourceCreate(kCGEventSourceStatePrivate);
    self.area=CGDisplayBounds(CGMainDisplayID());
    NSArray *rect=[NSUserDefaults.standardUserDefaults arrayForKey:@"writingArea"];
    if(rect.count==4) {
      CGRect saved=CGRectMake([rect[0] doubleValue],[rect[1] doubleValue],[rect[2] doubleValue],[rect[3] doubleValue]);
      uint32_t count=0;CGDirectDisplayID screens[32];
      if(saved.size.width>=60 && saved.size.height>=60 && CGGetActiveDisplayList(32,screens,&count)==kCGErrorSuccess) {
        CGRect all=CGRectNull;
        for(uint32_t i=0;i<count;i++)all=CGRectUnion(all,CGDisplayBounds(screens[i]));
        if(CGRectContainsRect(all,saved))self.area=saved;
      }
    }
    self.queue=[NSMutableData data];

    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,500,304)
      styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable
      backing:NSBackingStoreBuffered defer:NO];
    self.window.title=@"汉王 N10 → Mac 应用";
    self.window.delegate=self;
    self.window.releasedWhenClosed=NO;
    [self.window center];
    NSStackView *body=[NSStackView stackViewWithViews:@[]];
    body.orientation=NSUserInterfaceLayoutOrientationVertical;
    body.alignment=NSLayoutAttributeLeading; body.spacing=13;
    body.edgeInsets=NSEdgeInsetsMake(17,17,17,17);
    body.translatesAutoresizingMaskIntoConstraints=NO;
    [self.window.contentView addSubview:body];
    [NSLayoutConstraint activateConstraints:@[
      [body.leadingAnchor constraintEqualToAnchor:self.window.contentView.leadingAnchor],
      [body.topAnchor constraintEqualToAnchor:self.window.contentView.topAnchor],
      [body.trailingAnchor constraintEqualToAnchor:self.window.contentView.trailingAnchor]
    ]];
    [body addArrangedSubview:label(@"在要写字的 Mac 应用中选笔或画笔。启用后可以切到该应用。")];
    [body addArrangedSubview:label(@"默认映射主显示器；可把鼠标移到画布两个角来定位。")];
    NSStackView *corners=[NSStackView stackViewWithViews:@[
      btn(@"定位左上角（3 秒）",self,@selector(cornerA:)),
      btn(@"定位右下角（3 秒）",self,@selector(cornerB:)),
      btn(@"恢复主显示器",self,@selector(reset:))
    ]];
    corners.spacing=8; [body addArrangedSubview:corners];
    self.direction=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.direction addItemsWithTitles:@[@"竖放 N10",@"顺时针横放",@"逆时针横放"]];
    NSInteger stored=[NSUserDefaults.standardUserDefaults objectForKey:@"orientation"] ?
      [NSUserDefaults.standardUserDefaults integerForKey:@"orientation"] : 1;
    [self.direction selectItemAtIndex:MAX(0,MIN(2,stored))];
    self.direction.target=self; self.direction.action=@selector(setupChanged:);
    self.preserve=[NSButton checkboxWithTitle:@"保持字形比例" target:self action:@selector(setupChanged:)];
    self.preserve.state=[NSUserDefaults.standardUserDefaults boolForKey:@"proportion"];
    [body addArrangedSubview:[NSStackView stackViewWithViews:@[self.direction,self.preserve]]];
    self.tablet=[NSButton checkboxWithTitle:@"尝试数位笔压感和笔尾（需要应用支持）" target:self action:@selector(setupChanged:)];
    self.tablet.state=[NSUserDefaults.standardUserDefaults boolForKey:@"tabletMode"];
    [body addArrangedSubview:self.tablet];
    self.bounds=label(@""); [body addArrangedSubview:self.bounds]; [self showArea];
    self.enable=btn(@"启用 Mac 手写",self,@selector(toggle:)); self.enable.enabled=NO;
    [body addArrangedSubview:[NSStackView stackViewWithViews:@[
      self.enable,btn(@"检查辅助功能权限",self,@selector(permission:)),
      btn(@"试笔区",self,@selector(openProbe:))
    ]]];
    self.status=label(@"正在连接汉王…"); [body addArrangedSubview:self.status];

    self.statusItem=[NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    self.statusItem.button.title=@"N10";
    NSMenu *menu=[NSMenu new];
    for(NSArray *item in @[
      @[@"打开手写面板",NSStringFromSelector(@selector(showPanel:))],
      @[@"启用／暂停手写",NSStringFromSelector(@selector(toggle:))],
      @[@"退出 Mac 手写",NSStringFromSelector(@selector(quit:))]
    ]) {
      NSMenuItem *entry=[[NSMenuItem alloc] initWithTitle:item[0] action:NSSelectorFromString(item[1]) keyEquivalent:@""];
      entry.target=self; [menu addItem:entry];
    }
    self.statusItem.menu=menu;
    NSMenu *main=[NSMenu new], *appMenu=[NSMenu new];
    NSMenuItem *appItem=[NSMenuItem new]; [appItem setSubmenu:appMenu]; [main addItem:appItem];
    NSMenuItem *quit=[[NSMenuItem alloc] initWithTitle:@"退出汉王 Mac 手写" action:@selector(quit:) keyEquivalent:@"q"];
    quit.target=self; [appMenu addItem:quit]; NSApp.mainMenu=main;
    [self showPanel:nil];
    [self connectPipe];
}
-(void)showPanel:(id)sender { [NSApp activateIgnoringOtherApps:YES]; [self.window makeKeyAndOrderFront:nil]; }
-(BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)flag { [self showPanel:nil]; return YES; }
-(void)quit:(id)sender { [NSApp terminate:nil]; }
-(void)applicationWillTerminate:(NSNotification *)note {
    [self releasePen];
    if(self.socketReader) dispatch_source_cancel(self.socketReader);
    if(self.eventSource)CFRelease(self.eventSource);
}
-(void)connectPipe {
    int fd=socket(AF_INET,SOCK_STREAM,0);
    if(fd<0) { self.status.stringValue=@"不能连接 Mac 手写启动器。"; return; }
    struct sockaddr_in dest={0}; dest.sin_len=sizeof(dest);dest.sin_family=AF_INET;
    dest.sin_port=htons((unsigned short)self.port); inet_pton(AF_INET,"127.0.0.1",&dest.sin_addr);
    int noSig=1;setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&noSig,sizeof(noSig));
    NSData *hello=[[self.secret stringByAppendingString:@"\n"] dataUsingEncoding:NSASCIIStringEncoding];
    if(connect(fd,(struct sockaddr *)&dest,sizeof(dest))!=0 || write(fd,hello.bytes,hello.length)!=(ssize_t)hello.length) {
        close(fd); self.status.stringValue=@"汉王连接未建立，请关闭后重新启动。"; return;
    }
    self.fd=fd;
    self.socketReader=dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,(uintptr_t)fd,0,dispatch_get_main_queue());
    __weak PenPanel *panel=self;
    dispatch_source_set_event_handler(self.socketReader,^{[panel readPipe];});
    dispatch_source_set_cancel_handler(self.socketReader,^{close(fd);});
    dispatch_resume(self.socketReader);
    self.enable.enabled=YES;
    self.status.stringValue=AXIsProcessTrusted()?@"汉王已连接。选择目标画布后即可启用。":@"汉王已连接。首次使用，请开启 Mac 辅助功能权限。";
    if(self.askOnLaunch && !AXIsProcessTrusted()) [self permission:nil];
}
-(void)readPipe {
    uint8_t bytes[4096];
    ssize_t n=read(self.fd,bytes,sizeof(bytes));
    if(n<=0) {
      if(n<0 && errno==EINTR)return;
      [self releasePen]; self.enabled=NO;self.enable.enabled=NO;
      self.enable.title=@"启用 Mac 手写";
      self.status.stringValue=@"已断开。请退出面板后重新运行 n10 ink mac。";
      dispatch_source_cancel(self.socketReader);self.socketReader=nil; self.fd=-1;
      return;
    }
    [self.queue appendBytes:bytes length:(NSUInteger)n];
    const uint8_t *p=self.queue.bytes; NSUInteger end=self.queue.length/7*7;
    for(NSUInteger i=0;i<end;i+=7) {
        [self sampleX:p[i]|(p[i+1]<<8) y:p[i+2]|(p[i+3]<<8) pressure:p[i+4]|(p[i+5]<<8) flags:p[i+6]];
    }
    if(end) [self.queue replaceBytesInRange:NSMakeRange(0,end) withBytes:NULL length:0];
}
-(void)setupChanged:(id)sender {
    [self releasePen]; self.blocked=YES;
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    [d setInteger:self.direction.indexOfSelectedItem forKey:@"orientation"];
    [d setBool:self.preserve.state==NSControlStateValueOn forKey:@"proportion"];
    [d setBool:self.tablet.state==NSControlStateValueOn forKey:@"tabletMode"];
}
-(BOOL)trusted:(BOOL)request {
    if(AXIsProcessTrusted()) return YES;
    if(request) {
      NSDictionary *options=@{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES};
      AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
      self.status.stringValue=@"请允许「汉王 Mac 手写」使用辅助功能，然后再点启用。";
    }
    return NO;
}
-(void)permission:(id)sender {
    if([self trusted:YES])self.status.stringValue=@"Mac 辅助功能权限已开启。";
    else [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}
-(void)toggle:(id)sender {
    if(!self.enable.enabled || (!self.enabled && ![self trusted:YES]))return;
    if(self.enabled){ [self pause]; return; }
    self.enabled=YES;
    self.enable.title=@"暂停 Mac 手写";
    self.status.stringValue=@"已启用。「N10」菜单可以暂停。";
    if(!self.probe.isKeyWindow) [NSApp hide:nil];
}
-(void)pause {
    [self releasePen]; self.enabled=NO;
    self.enable.title=@"启用 Mac 手写"; self.status.stringValue=@"Mac 手写已暂停。";
}
-(void)reset:(id)sender {
    [self pause]; self.area=CGDisplayBounds(CGMainDisplayID());self.hasLT=NO;[self showArea];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"writingArea"];
}
-(void)cornerA:(id)sender { [self capture:YES]; }
-(void)cornerB:(id)sender { [self capture:NO]; }
-(void)capture:(BOOL)first {
    [self pause]; self.status.stringValue=@"3 秒内把鼠标移到画布角点，不用点击。";
    [NSApp hide:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
      CGEventRef e=CGEventCreate(NULL);
      if(!e)return;
      CGPoint point=CGEventGetLocation(e); CFRelease(e);
      if(first){self.lt=point;self.hasLT=YES;self.status.stringValue=@"已定位左上角，请继续定位右下角。";}
      else if(self.hasLT && point.x-self.lt.x>=60 && point.y-self.lt.y>=60) {
         self.area=CGRectMake(self.lt.x,self.lt.y,point.x-self.lt.x+1,point.y-self.lt.y+1);
         self.status.stringValue=@"画布已定位，可以启用手写。"; [self showArea];
         CGRect a=self.area;
         [NSUserDefaults.standardUserDefaults setObject:@[@(a.origin.x),@(a.origin.y),@(a.size.width),@(a.size.height)] forKey:@"writingArea"];
      } else self.status.stringValue=@"请先定位左上角，再定位右下角。";
      [self showPanel:nil];
    });
}
-(void)showArea {
    self.bounds.stringValue=[NSString stringWithFormat:@"书写区域：%.0f × %.0f",self.area.size.width,self.area.size.height];
}
-(CGPoint)mapX:(int)x y:(int)y inside:(BOOL *)inside {
    double u=y/1404.0,v=1-x/1872.0,aspect=1872.0/1404.0;
    NSInteger r=self.direction.indexOfSelectedItem;
    if(r==0) aspect=1/aspect;
    else if(r==1){double old=u;u=1-v;v=old;}
    else { double old=u;u=v;v=1-old;}
    CGRect area=self.area;
    if(self.preserve.state==NSControlStateValueOn) {
      double target=area.size.width/area.size.height;
      if(target>aspect)v=.5+(v-.5)*target/aspect;
      else u=.5+(u-.5)*aspect/target;
    }
    *inside=u>=0&&u<=1&&v>=0&&v<=1;
    return CGPointMake(area.origin.x+round(clamp(u)*(area.size.width-1)),
                       area.origin.y+round(clamp(v)*(area.size.height-1)));
}
-(void)sampleX:(int)x y:(int)y pressure:(int)raw flags:(int)flags {
    NSRunningApplication *front=NSWorkspace.sharedWorkspace.frontmostApplication;
    NSString *bundle=front.bundleIdentifier;
    BOOL probe=self.probe.isKeyWindow && front.processIdentifier==getpid();
    BOOL eligible=front && (probe || (front.processIdentifier!=getpid() &&
       ![@[@"com.apple.finder",@"com.apple.dock",@"com.apple.loginwindow",@"com.apple.systempreferences"] containsObject:bundle?:@""]));
    BOOL contact=(flags&3)==3, erase=(flags&4)!=0;
    BOOL tablet=self.tablet.state==NSControlStateValueOn;
    if(!contact)self.blocked=NO;
    if(self.target!=0 && self.target!=front.processIdentifier){
        [self releasePen]; if(contact) self.blocked=YES;
    }
    if(self.contact && self.eraser!=erase){[self releasePen];}
    BOOL inside;CGPoint pt=[self mapX:x y:y inside:&inside];
    if(!self.enabled || !eligible || !inside || self.blocked || (erase&&!tablet) || !contact) {
       if(self.contact)[self releasePen];
       if(contact && (!self.enabled||!eligible||!inside))self.blocked=YES;
       return;
    }
    if(!self.contact) {
       self.target=front.processIdentifier;self.toolTablet=tablet;self.eraser=erase;
       if(tablet)[self sendProximity:YES at:pt];
       [self sendMouse:kCGEventLeftMouseDown at:pt pressure:raw];
       self.contact=YES;
    } else [self sendMouse:kCGEventLeftMouseDragged at:pt pressure:raw];
    self.last=pt;
}
-(void)releasePen {
    if(self.contact) [self sendMouse:kCGEventLeftMouseUp at:self.last pressure:0];
    if(self.proximity) [self sendProximity:NO at:self.last];
    self.contact=NO; self.target=0;
}
-(void)sendProximity:(BOOL)entering at:(CGPoint)pt {
    CGEventRef ev=CGEventCreate(self.eventSource);
    if(!ev)return;
    CGEventSetType(ev,kCGEventTabletProximity);
    CGEventSetLocation(ev,pt);
    CGEventSetIntegerValueField(ev,kCGTabletProximityEventVendorID,0x2207);
    CGEventSetIntegerValueField(ev,kCGTabletProximityEventTabletID,deviceID);
    CGEventSetIntegerValueField(ev,kCGTabletProximityEventPointerID,self.eraser?2:1);
    CGEventSetIntegerValueField(ev,kCGTabletProximityEventDeviceID,deviceID);
    CGEventSetIntegerValueField(ev,kCGTabletProximityEventSystemTabletID,deviceID);
    CGEventSetIntegerValueField(ev,kCGTabletProximityEventPointerType,self.eraser?3:1);
    CGEventSetIntegerValueField(ev,kCGTabletProximityEventEnterProximity,entering);
    CGEventSetIntegerValueField(ev,kCGEventSourceUserData,eventTag);
    CGEventPost(kCGHIDEventTap,ev);CFRelease(ev);
    self.proximity=entering;
}
-(void)sendMouse:(CGEventType)type at:(CGPoint)pt pressure:(int)raw {
    CGEventRef ev=CGEventCreateMouseEvent(self.eventSource,type,pt,kCGMouseButtonLeft);
    if(!ev)return;
    CGEventSetIntegerValueField(ev,kCGMouseEventClickState,1);
    CGEventSetIntegerValueField(ev,kCGEventSourceUserData,eventTag);
    if(self.toolTablet) {
      double p=clamp(raw/1024.0);
      CGEventSetIntegerValueField(ev,kCGMouseEventSubtype,kCGEventMouseSubtypeTabletPoint);
      CGEventSetDoubleValueField(ev,kCGMouseEventPressure,p);
      CGEventSetDoubleValueField(ev,kCGTabletEventPointPressure,p);
      CGEventSetIntegerValueField(ev,kCGTabletEventDeviceID,deviceID);
      CGEventSetIntegerValueField(ev,kCGTabletEventPointX,(int64_t)pt.x);
      CGEventSetIntegerValueField(ev,kCGTabletEventPointY,(int64_t)pt.y);
    }
    CGEventPost(kCGHIDEventTap,ev);CFRelease(ev);
}
-(void)openProbe:(id)sender {
    if(![self trusted:YES])return;
    if(self.probe) { [self.probe makeKeyAndOrderFront:nil]; return; }
    [self pause];
    self.oldArea=self.area;
    self.probe=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,760,475)
      styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.probe.title=@"Mac 手写试笔区"; self.probe.releasedWhenClosed=NO; self.probe.delegate=self;
    [self.probe center];
    NSTextField *readout=label(@"在汉王上写一笔。这里会显示手写输入是否到达 Mac。");
    readout.frame=NSMakeRect(16,441,725,22);
    self.probeCanvas=[[InkProbe alloc] initWithFrame:NSMakeRect(15,13,730,417)];
    self.probeCanvas.status=readout;
    [self.probe.contentView addSubview:self.probeCanvas];
    [self.probe.contentView addSubview:readout];
    [self.probe makeKeyAndOrderFront:nil];
    NSRect ns=[self.probe convertRectToScreen:self.probeCanvas.frame];
    CGFloat screenTop=NSMaxY(NSScreen.screens.firstObject.frame);
    self.area=CGRectMake(NSMinX(ns),screenTop-NSMaxY(ns),NSWidth(ns),NSHeight(ns));
    self.enabled=YES;self.enable.title=@"暂停 Mac 手写";
}
-(void)windowWillClose:(NSNotification *)note {
    if(note.object==self.probe) { [self pause];self.area=self.oldArea;self.probe=nil;self.probeCanvas=nil; [self showArea]; }
    else if(note.object==self.window) [self pause];
}
@end

int main(int argc,char **argv) {
    @autoreleasepool {
      if(argc!=3 && argc!=4) return 2;
      PenPanel *delegate=[PenPanel new];
      delegate.port=atoi(argv[1]);
      delegate.askOnLaunch=argc==4 && !strcmp(argv[3],"--permissions");
      delegate.secret=[NSString stringWithUTF8String:argv[2]];
      if(delegate.port<1024 || delegate.port>65535 || delegate.secret.length!=32)return 2;
      [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
      NSApp.delegate=delegate; [NSApp run];
    }
    return 0;
}
