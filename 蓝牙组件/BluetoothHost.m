#import <Foundation/Foundation.h>
#import <CoreBluetooth/CoreBluetooth.h>
#include <unistd.h>
#include <stdlib.h>
#include <signal.h>

static volatile sig_atomic_t stopping=0;
static void stopHandler(int signalNumber){stopping=1;}

@interface PenBLE : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
@property(nonatomic,strong) CBCentralManager *central;
@property(nonatomic,strong) CBPeripheral *peer;
@property(nonatomic,strong) CBCharacteristic *auth;
@property(nonatomic,strong) CBCharacteristic *ink;
@property(nonatomic,strong) CBUUID *serviceID;
@property(nonatomic,strong) NSData *token;
@property(nonatomic) BOOL done;
@property(nonatomic) BOOL ready;
@property(nonatomic) int code;
-(void)error:(NSString *)message details:(NSError *)error;
@end
@implementation PenBLE
-(void)error:(NSString *)message details:(NSError *)error {
    fprintf(stderr,"%s%s%s\n",message.UTF8String,error?": ":"",error?error.localizedDescription.UTF8String:"");
    self.code=1; self.done=YES;
}
-(void)centralManagerDidUpdateState:(CBCentralManager *)c {
    if(c.state==CBManagerStatePoweredOn) {
        NSArray *connected=[c retrieveConnectedPeripheralsWithServices:@[self.serviceID]];
        if(connected.count>0) { [self use:connected.firstObject]; return; }
        NSString *saved=[[NSUserDefaults standardUserDefaults] stringForKey:@"HanvonPenStablePeer"];
        NSUUID *key=saved?[[NSUUID alloc] initWithUUIDString:saved]:nil;
        if(key) {
            NSArray *known=[c retrievePeripheralsWithIdentifiers:@[key]];
            if(known.count) { [self use:known.firstObject]; return; }
        }
        [c scanForPeripheralsWithServices:@[self.serviceID] options:nil];
    } else if(c.state==CBManagerStateUnauthorized) {
        [self error:@"请在 Mac「隐私与安全性 → 蓝牙」里允许手写启动器使用蓝牙" details:nil];
    } else if(c.state==CBManagerStatePoweredOff || c.state==CBManagerStateUnsupported) {
        [self error:@"Mac 的低功耗蓝牙没有开启或不可用" details:nil];
    }
}
-(void)use:(CBPeripheral *)p {
    if(self.peer) return;
    self.peer=p;
    p.delegate=self;
    [self.central stopScan];
    [self.central connectPeripheral:p options:nil];
}
-(void)centralManager:(CBCentralManager *)c didDiscoverPeripheral:(CBPeripheral *)p advertisementData:(NSDictionary *)ad RSSI:(NSNumber *)rssi {
    [self use:p];
}
-(void)centralManager:(CBCentralManager *)c didConnectPeripheral:(CBPeripheral *)p { [p discoverServices:@[self.serviceID]]; }
-(void)centralManager:(CBCentralManager *)c didFailToConnectPeripheral:(CBPeripheral *)p error:(NSError *)err {
    [self error:@"没能连接汉王的低功耗蓝牙" details:err];
}
-(void)centralManager:(CBCentralManager *)c didDisconnectPeripheral:(CBPeripheral *)p error:(NSError *)err {
    if(err) [self error:@"汉王蓝牙连接已断开" details:err]; else self.done=YES;
}
-(void)peripheral:(CBPeripheral *)p didDiscoverServices:(NSError *)err {
    if(err || p.services.count==0) { [self error:@"没有找到汉王手写蓝牙服务" details:err]; return; }
    for(CBService *s in p.services) if([s.UUID isEqual:self.serviceID]) [p discoverCharacteristics:nil forService:s];
}
-(void)peripheral:(CBPeripheral *)p didDiscoverCharacteristicsForService:(CBService *)s error:(NSError *)err {
    if(err) { [self error:@"不能读取汉王手写蓝牙功能" details:err]; return; }
    for(CBCharacteristic *c in s.characteristics) {
        if([c.UUID.UUIDString hasSuffix:@"6E72"]) self.ink=c;
        if([c.UUID.UUIDString hasSuffix:@"6E73"]) self.auth=c;
    }
    if(!self.ink || !self.auth) { [self error:@"汉王的蓝牙手写功能不完整" details:nil]; return; }
    [p setNotifyValue:YES forCharacteristic:self.ink];
}
-(void)peripheral:(CBPeripheral *)p didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)c error:(NSError *)err {
    if(err || !c.isNotifying) { [self error:@"无法订阅汉王手写信号" details:err]; return; }
    [p writeValue:self.token forCharacteristic:self.auth type:CBCharacteristicWriteWithResponse];
}
-(void)peripheral:(CBPeripheral *)p didWriteValueForCharacteristic:(CBCharacteristic *)c error:(NSError *)err {
    if(err) [self error:@"汉王没有接受蓝牙手写连接确认" details:err];
}
-(void)peripheral:(CBPeripheral *)p didUpdateValueForCharacteristic:(CBCharacteristic *)c error:(NSError *)err {
    if(err) { [self error:@"无法读取汉王手写信号" details:err]; return; }
    NSData *value=c.value;
    if(!self.ready) {
        if([value isEqualToData:[@"HANVON-BT-1\n" dataUsingEncoding:NSASCIIStringEncoding]]) {
            self.ready=YES;
            [[NSUserDefaults standardUserDefaults] setObject:p.identifier.UUIDString forKey:@"HanvonPenStablePeer"];
            [[NSUserDefaults standardUserDefaults] synchronize];
        }
        else return;
    }
    const unsigned char *ptr=value.bytes;
    NSUInteger left=value.length;
    while(left>0) {
        ssize_t sent=write(STDOUT_FILENO,ptr,left);
        if(sent<=0){self.done=YES;return;}
        ptr+=sent;left-=sent;
    }
}
@end

int main(void) {
    @autoreleasepool {
        signal(SIGTERM,stopHandler);
        signal(SIGINT,stopHandler);
        const char *token=getenv("HANVON_BT_TOKEN");
        if(!token || strlen(token)!=48)return 2;
        PenBLE *controller=[PenBLE new];
        controller.serviceID=[CBUUID UUIDWithString:@"360443eb-e7c9-4bf9-a62f-4d860fa76e71"];
        controller.token=[NSData dataWithBytes:token length:48];
        controller.central=[[CBCentralManager alloc] initWithDelegate:controller queue:dispatch_get_main_queue()];
        NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:20];
        while(!controller.done && !stopping) {
            @autoreleasepool {
                if(!controller.ready && [limit timeIntervalSinceNow]<0){
                    fprintf(stderr,"连接汉王蓝牙手写设备超时。\n"); return 1;
                }
                [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
            }
        }
        if(controller.peer){
            [controller.central cancelPeripheralConnection:controller.peer];
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.2]];
        }
        return controller.code;
    }
}
