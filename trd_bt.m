// trd-bt: clean Bluetooth A2DP + AVRCP (0x8 | 0x10) helper for Toyota Prius CAR MULTIMEDIA
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>
#include <spawn.h>

extern char **environ;
#ifndef MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK
#define MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK 5
#define MEMORYSTATUS_CMD_SET_PRIORITY_PROPERTIES 2
typedef struct memorystatus_priority_properties {
 int32_t priority;
 uint64_t user_data;
} memorystatus_priority_properties_t;
extern int memorystatus_control(uint32_t command, int32_t pid, uint32_t flags, void *buffer, size_t buffersize);
#endif

@interface BluetoothManager : NSObject
+(id)sharedInstance;
-(BOOL)available;-(BOOL)enabled;-(BOOL)powered;-(BOOL)setEnabled:(BOOL)e;-(BOOL)setPowered:(BOOL)p;
-(void)connectDevice:(id)dev;
-(NSArray *)pairedDevices;-(NSArray *)connectedDevices;
@end
@interface BluetoothDevice : NSObject
-(NSString *)name;-(NSString *)address;-(BOOL)connected;-(void)connect;-(void)disconnect;
-(void)connectWithServices:(unsigned)s;
-(unsigned)connectedServices;-(void)setConnectingServicemask:(unsigned)m;-(unsigned)getConnectingServiceMask;
@end

static void spin(double s){[[NSRunLoop currentRunLoop]runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]];}
static NSString *routeDesc(void){
 NSMutableArray *a=[NSMutableArray array];
 for(AVAudioSessionPortDescription *p in [AVAudioSession sharedInstance].currentRoute.outputs)[a addObject:[NSString stringWithFormat:@"%@(%@)",p.portType,p.portName]];
 return [a componentsJoinedByString:@","];
}
static void logline(NSString *s){
 NSString *l=[NSString stringWithFormat:@"%@ %@\n",[NSDate date],s];printf("%s",l.UTF8String);fflush(stdout);
}
static void hardenDaemonPID(pid_t pid){
 if(pid <= 1) return;
 memorystatus_priority_properties_t props = { .priority = 18, .user_data = 0 };
 memorystatus_control(MEMORYSTATUS_CMD_SET_PRIORITY_PROPERTIES, pid, 0, &props, sizeof(props));
 memorystatus_control(MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK, pid, 64, NULL, 0);
}
static void pinMediaAndBluetoothJetsamPriority(void){
 // NOTE: Do NOT force-spawn BTAvrcp manually via launchctl kickstart!
 // bluetoothd spawns com.apple.BTServer.avrcp on-demand via Mach IPC when AVRCP (0x8) connects.
 FILE *fp = popen("/bin/ps -eo pid,comm | /bin/grep -E 'BTAvrcp|mediaremoted|bluetoothd|LegacyMusic|YTNine|CarDash' | /bin/grep -v grep", "r");
 if(fp){
  char line[256];
  while(fgets(line, sizeof(line), fp)){
   int pid = atoi(line);
   if(pid > 1) hardenDaemonPID((pid_t)pid);
  }
  pclose(fp);
 }
}
static BluetoothDevice *findCar(BluetoothManager *m,NSString *want){
 for(BluetoothDevice *d in [m pairedDevices]){NSString *n=[[d name]lowercaseString]?:@"";
  if([n isEqual:want.lowercaseString]||[n rangeOfString:@"car multimedia"].location!=NSNotFound)return d;}
 return nil;
}
static void status(BluetoothManager *m){
 logline([NSString stringWithFormat:@"available=%d enabled=%d powered=%d route=%@",[m available],[m enabled],[m powered],routeDesc()]);
 for(BluetoothDevice *d in [m pairedDevices]){
  unsigned cs=[d respondsToSelector:@selector(connectedServices)]?[d connectedServices]:0;
  unsigned cm=[d respondsToSelector:@selector(getConnectingServiceMask)]?[d getConnectingServiceMask]:0;
  logline([NSString stringWithFormat:@"paired '%@' %@ connected=%d services=0x%x mask=0x%x",[d name],[d address],[d connected],cs,cm]);
 }
 logline([NSString stringWithFormat:@"connectedDevices=%lu",(unsigned long)[[m connectedDevices]count]]);
}
int main(int argc,char **argv){@autoreleasepool{
 dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager",RTLD_NOW);
 Class C=NSClassFromString(@"BluetoothManager");if(!C){logline(@"no BluetoothManager");return 2;}
 BluetoothManager *m=[C sharedInstance];
 for(int i=0;i<20&&![m available];i++)spin(.25);
 NSString *cmd=argc>1?[NSString stringWithUTF8String:argv[1]]:@"status";
 if([cmd isEqual:@"harden"]){
  pinMediaAndBluetoothJetsamPriority();
  // Also ensure AVRCP ServiceRemote (0x8) is brought up if connected on A2DP-only (0x10 / 0x11)!
  BluetoothDevice *d=findCar(m,@"CAR MULTIMEDIA");
  if(d && [d connected]){
   unsigned cs=[d respondsToSelector:@selector(connectedServices)]?[d connectedServices]:0;
   if((cs & 0x10) && ((cs & 0x08) == 0) && [d respondsToSelector:@selector(connectWithServices:)]){
    logline([NSString stringWithFormat:@"upgrading connected services 0x%x -> +AVRCP(0x8)...", cs]);
    [d connectWithServices:0x10|0x08];
    spin(1.5);
   }
  }
  return 0;
 }
 if([cmd isEqual:@"status"]){status(m);return 0;}
 if([cmd isEqual:@"connect"]){
  pinMediaAndBluetoothJetsamPriority();
  NSString *want=argc>2?[NSString stringWithUTF8String:argv[2]]:@"CAR MULTIMEDIA";
  double timeout=argc>3?atof(argv[3]):45;
  NSDate *end=[NSDate dateWithTimeIntervalSinceNow:timeout];
  if(![m enabled]||![m powered]){[m setPowered:YES];[m setEnabled:YES];spin(1.5);}
  BluetoothDevice *d=findCar(m,want);
  if(!d){logline(@"car not paired");return 4;}
  if([d respondsToSelector:@selector(setConnectingServicemask:)])[d setConnectingServicemask:0];
  int attempt=0;
  while([end timeIntervalSinceNow]>0){
   if(![m enabled]||![m powered]){[m setPowered:YES];[m setEnabled:YES];spin(1.5);continue;}
   d=findCar(m,want);
   if(!d){logline(@"car not paired");return 4;}
   if([d connected]){
    unsigned cs=[d respondsToSelector:@selector(connectedServices)]?[d connectedServices]:0;
    logline([NSString stringWithFormat:@"connected services=0x%x route=%@",cs,routeDesc()]);
    BOOL hasA2dpRoute = ([routeDesc() rangeOfString:@"BluetoothA2DP"].location != NSNotFound);
    // Bit 0x10 = ServiceA2DP, Bit 0x08 = ServiceRemote (AVRCP Target + Controller)
    if((cs & 0x10) && (cs & 0x08) && hasA2dpRoute){
     logline(@"A2DP (0x10) + AVRCP ServiceRemote (0x8) both active!");
     pinMediaAndBluetoothJetsamPriority();
     return 0;
    }
    if(attempt < 6 && [d respondsToSelector:@selector(connectWithServices:)]){
     logline(@"requesting A2DP + AVRCP ServiceRemote (0x18)...");
     [d connectWithServices:0x10|0x08];
    }
    attempt++;
    spin(2.5);
    cs=[d respondsToSelector:@selector(connectedServices)]?[d connectedServices]:0;
    if((cs & 0x10) && ([routeDesc() rangeOfString:@"BluetoothA2DP"].location != NSNotFound) && attempt >= 4){
     pinMediaAndBluetoothJetsamPriority();
     return 0;
    }
    continue;
   }
   attempt++;
   logline([NSString stringWithFormat:@"connect attempt %d",attempt]);
   if([d respondsToSelector:@selector(connectWithServices:)]){
    [d connectWithServices:0x19]; // 0x1 (Handsfree) | 0x08 (AVRCP ServiceRemote) | 0x10 (A2DP)
   } else if([d respondsToSelector:@selector(connect)]){
    [d connect];
   } else if([m respondsToSelector:@selector(connectDevice:)]){
    [m connectDevice:d];
   }
   spin(4.0);
  }
  logline(@"timeout");return 1;
 }
 return 0;
}}
