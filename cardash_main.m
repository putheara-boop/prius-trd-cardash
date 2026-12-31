#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <MediaPlayer/MediaPlayer.h>
#import <AudioToolbox/AudioToolbox.h>
#import <Speech/Speech.h>
#import "TRDAutoplayModel.h"
#import "TRDDriveStatus.h"
#import "TRDOBDClient.m"
#import "TRDWelcomeGate.h"
#import <CoreLocation/CoreLocation.h>
#import <MapKit/MapKit.h>
#import <QuartzCore/QuartzCore.h>
#import <SystemConfiguration/CaptiveNetwork.h>
#import <CommonCrypto/CommonDigest.h>
#include <spawn.h>
#include <sys/wait.h>
#include <dlfcn.h>
#import <objc/message.h>
#include "MeterShared.h"
#include <sys/mman.h>
#include <fcntl.h>
#include <unistd.h>
#include <notify.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
static inline double TRDCurrentRAMMegabytes(void){
 struct mach_task_basic_info info;
 mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
 if(task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS){
  return (double)info.resident_size / (1024.0 * 1024.0);
 }
 return 0.0;
}
static inline double TRDCurrentIPadBatteryTempC(void){
 static double sCachedTempC = 0.0;
 static CFAbsoluteTime sLastTempAt = 0.0;
 CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
 if((now - sLastTempAt) < 5.0) return sCachedTempC;
 sLastTempAt = now;
 typedef CFMutableDictionaryRef (*IOServiceMatchingFn)(const char *);
 typedef mach_port_t (*IOServiceGetMatchingServiceFn)(mach_port_t, CFDictionaryRef);
 typedef kern_return_t (*IORegistryEntryCreateCFPropertiesFn)(mach_port_t, CFMutableDictionaryRef *, CFAllocatorRef, uint32_t);
 typedef kern_return_t (*IOObjectReleaseFn)(mach_port_t);
 static IOServiceMatchingFn fnMatch = NULL;
 static IOServiceGetMatchingServiceFn fnGet = NULL;
 static IORegistryEntryCreateCFPropertiesFn fnProps = NULL;
 static IOObjectReleaseFn fnRel = NULL;
 static dispatch_once_t once;
 dispatch_once(&once, ^{
  void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
  if(iokit){
   fnMatch = (IOServiceMatchingFn)dlsym(iokit, "IOServiceMatching");
   fnGet = (IOServiceGetMatchingServiceFn)dlsym(iokit, "IOServiceGetMatchingService");
   fnProps = (IORegistryEntryCreateCFPropertiesFn)dlsym(iokit, "IORegistryEntryCreateCFProperties");
   fnRel = (IOObjectReleaseFn)dlsym(iokit, "IOObjectRelease");
  }
 });
 if(fnMatch && fnGet && fnProps && fnRel){
  mach_port_t entry = fnGet(0, fnMatch("AppleARMPMUCharger"));
  if(!entry) entry = fnGet(0, fnMatch("IOPMPowerSource"));
  if(entry){
   CFMutableDictionaryRef cfProps = NULL;
   if(fnProps(entry, &cfProps, kCFAllocatorDefault, 0) == KERN_SUCCESS && cfProps){
    NSDictionary *p = CFBridgingRelease(cfProps);
    double raw = [p[@"Temperature"] doubleValue];
    if(raw > 100.0) sCachedTempC = raw / 100.0;
   }
   fnRel(entry);
  }
 }
 return sCachedTempC;
}
extern char **environ;
static inline void trd_run_bg(const char *cmd){
 if(!cmd)return;
 pid_t pid=0;
 char *argv[]={(char *)"/bin/sh",(char *)"-c",(char *)cmd,NULL};
 posix_spawn(&pid,"/bin/sh",NULL,NULL,argv,environ);
}
static NSString *TRDDailyTripLogPath(void){
 NSString *dir=@"/var/mobile/codex-car";
 NSFileManager *fm=[NSFileManager defaultManager];
 if([fm isWritableFileAtPath:dir] || [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]){
  return [dir stringByAppendingPathComponent:@"trip-daily-history.plist"];
 }
 NSString *docs=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject;
 return [docs stringByAppendingPathComponent:@"trip-daily-history.plist"];
}
static NSDateFormatter *TRDGregorianDayFormatter(NSString *fmt){
 NSDateFormatter *df=[[NSDateFormatter alloc]init];
 df.calendar=[[NSCalendar alloc]initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
 df.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
 df.dateFormat=fmt;
 return df;
}
static NSString *TRDDateKeyForDate(NSDate *dt){
 return [TRDGregorianDayFormatter(@"yyyy-MM-dd") stringFromDate:dt?:[NSDate date]] ?: @"1970-01-01";
}
static NSString *TRDFormatThaiDayLabel(NSString *ymd){
 NSDate *d=[TRDGregorianDayFormatter(@"yyyy-MM-dd") dateFromString:ymd];
 if(!d) return ymd ?: @"";
 NSDateFormatter *df=[[NSDateFormatter alloc]init];
 df.locale=[NSLocale localeWithLocaleIdentifier:@"th_TH"];
 df.calendar=[[NSCalendar alloc]initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
 df.dateFormat=@"EEE d MMM yy";
 return [df stringFromDate:d] ?: ymd;
}
#import "CarExtras.h"
#import "TRDSettingsMenu.h"
#import "TRDTrip.h"
#import <ImageIO/ImageIO.h>
#import "TRDProcess.h"
typedef void (*NowPlayingReader)(dispatch_queue_t,void (^)(CFDictionaryRef));
@interface NSObject(CarBluetooth)
-(BOOL)enabled;
-(NSArray *)pairedDevices;
-(NSString *)name;
-(BOOL)connected;
-(unsigned)connectedServices;
-(void)connectWithServices:(unsigned)s;
@end
@interface SportPanel:UIView
@property CGPoint gaugeCenter;
@property CGFloat gaugeRadius;
@property CGFloat heroBottom;
@property BOOL clockOnly;
@end
@implementation SportPanel
-(void)drawRect:(CGRect)rect{
 CGFloat w=self.bounds.size.width,h=self.bounds.size.height;CGContextRef ctx=UIGraphicsGetCurrentContext();
 [[UIColor colorWithWhite:.028 alpha:1]setFill];UIRectFill(self.bounds);
 CGContextSetLineWidth(ctx,1);CGContextSetStrokeColorWithColor(ctx,[UIColor colorWithWhite:.065 alpha:1].CGColor);
 for(CGFloat x=-h;x<w;x+=14){CGContextMoveToPoint(ctx,x,0);CGContextAddLineToPoint(ctx,x+h,h);}CGContextStrokePath(ctx);
 UIColor *red=TRDAccent();
 [red setFill];UIRectFill(CGRectMake(28,64,60,3));[[UIColor colorWithWhite:.18 alpha:1]setFill];UIRectFill(CGRectMake(92,64,w-120,1));

 if(self.clockOnly)return;
 CGPoint c=self.gaugeCenter;CGFloat r=self.gaugeRadius;
 for(int i=0;i<=36;i++){CGFloat a=M_PI*.85+(M_PI*1.3)*i/36;BOOL major=i%6==0;CGFloat inner=r-14,outer=inner-(major?12:6);CGContextSetStrokeColorWithColor(ctx,(i>=30?red:[UIColor colorWithWhite:major?.8:.28 alpha:1]).CGColor);CGContextSetLineWidth(ctx,major?2:1);CGContextMoveToPoint(ctx,c.x+cos(a)*inner,c.y+sin(a)*inner);CGContextAddLineToPoint(ctx,c.x+cos(a)*outer,c.y+sin(a)*outer);CGContextStrokePath(ctx);
 if(major){NSString *n=[NSString stringWithFormat:@"%d",i*5];NSDictionary *attrs=@{NSFontAttributeName:[UIFont boldSystemFontOfSize:11],NSForegroundColorAttributeName:i>=30?red:[UIColor lightGrayColor]};CGSize size=[n sizeWithAttributes:attrs];CGFloat nr=r+15;[n drawAtPoint:CGPointMake(c.x+cos(a)*nr-size.width/2,c.y+sin(a)*nr-size.height/2) withAttributes:attrs];}}
 [red setFill];UIRectFill(CGRectMake(w*.38,self.heroBottom-43,w*.24,2));

}
@end
@interface DashIcon:UIView
@property NSInteger kind;
@end
@implementation DashIcon
-(void)drawRect:(CGRect)rect{
 CGContextRef c=UIGraphicsGetCurrentContext();CGContextSaveGState(c);CGContextScaleCTM(c,self.bounds.size.width/48,self.bounds.size.height/48);
 UIColor *white=[UIColor colorWithWhite:.94 alpha:1],*red=TRDAccent();[white setStroke];[white setFill];CGContextSetLineCap(c,kCGLineCapRound);CGContextSetLineJoin(c,kCGLineJoinRound);CGContextSetLineWidth(c,2.4);
 UIBezierPath *p=[UIBezierPath bezierPath];p.lineWidth=2.4;p.lineCapStyle=kCGLineCapRound;p.lineJoinStyle=kCGLineJoinRound;
 switch(self.kind){
 case 1:{[white setStroke];UIBezierPath *body=[UIBezierPath bezierPathWithRoundedRect:CGRectMake(3,9,42,30) cornerRadius:8];body.lineWidth=2.4;[body stroke];[white setFill];[p moveToPoint:CGPointMake(20,17)];[p addLineToPoint:CGPointMake(32,24)];[p addLineToPoint:CGPointMake(20,31)];[p closePath];[p fill];break;}
 case 2:{[p moveToPoint:CGPointMake(18,34)];[p addLineToPoint:CGPointMake(18,11)];[p addLineToPoint:CGPointMake(37,7)];[p addLineToPoint:CGPointMake(37,30)];[p moveToPoint:CGPointMake(18,18)];[p addLineToPoint:CGPointMake(37,14)];[p stroke];[[UIBezierPath bezierPathWithOvalInRect:CGRectMake(7,30,11,8)]fill];[[UIBezierPath bezierPathWithOvalInRect:CGRectMake(26,26,11,8)]fill];break;}
 case 3:{[p moveToPoint:CGPointMake(24,44)];[p addCurveToPoint:CGPointMake(9,19) controlPoint1:CGPointMake(19,37) controlPoint2:CGPointMake(9,29)];[p addCurveToPoint:CGPointMake(39,19) controlPoint1:CGPointMake(9,-1) controlPoint2:CGPointMake(39,-1)];[p addCurveToPoint:CGPointMake(24,44) controlPoint1:CGPointMake(39,29) controlPoint2:CGPointMake(29,37)];[p closePath];[p stroke];UIBezierPath *ring=[UIBezierPath bezierPathWithOvalInRect:CGRectMake(18,13,12,12)];ring.lineWidth=2.4;[ring stroke];break;}
 case 4:{[p moveToPoint:CGPointMake(7,14)];[p addLineToPoint:CGPointMake(15,14)];[p addLineToPoint:CGPointMake(18,9)];[p addLineToPoint:CGPointMake(30,9)];[p addLineToPoint:CGPointMake(33,14)];[p addLineToPoint:CGPointMake(41,14)];[p addQuadCurveToPoint:CGPointMake(44,17) controlPoint:CGPointMake(44,14)];[p addLineToPoint:CGPointMake(44,36)];[p addQuadCurveToPoint:CGPointMake(41,39) controlPoint:CGPointMake(44,39)];[p addLineToPoint:CGPointMake(7,39)];[p addQuadCurveToPoint:CGPointMake(4,36) controlPoint:CGPointMake(4,39)];[p addLineToPoint:CGPointMake(4,17)];[p closePath];[p stroke];UIBezierPath *lens=[UIBezierPath bezierPathWithOvalInRect:CGRectMake(15,18,18,18)];lens.lineWidth=2.4;[lens stroke];break;}
 case 5:{for(int i=0;i<8;i++){CGFloat a=i*M_PI/4;[p moveToPoint:CGPointMake(24+cos(a)*16,24+sin(a)*16)];[p addLineToPoint:CGPointMake(24+cos(a)*21,24+sin(a)*21)];}[p stroke];UIBezierPath *outer=[UIBezierPath bezierPathWithOvalInRect:CGRectMake(9,9,30,30)];outer.lineWidth=2.4;[outer stroke];UIBezierPath *inner=[UIBezierPath bezierPathWithOvalInRect:CGRectMake(18,18,12,12)];inner.lineWidth=2.4;[inner stroke];break;}
 case 6:{UIBezierPath *face=[UIBezierPath bezierPathWithOvalInRect:CGRectMake(5,5,38,38)];face.lineWidth=2.4;[face stroke];[p moveToPoint:CGPointMake(24,13)];[p addLineToPoint:CGPointMake(24,24)];[p addLineToPoint:CGPointMake(33,29)];[p stroke];break;}
 case 12:{[p addArcWithCenter:CGPointMake(24,25) radius:17 startAngle:-M_PI*.28 endAngle:M_PI*1.28 clockwise:YES];[p stroke];[p removeAllPoints];[p moveToPoint:CGPointMake(24,5)];[p addLineToPoint:CGPointMake(24,25)];[p stroke];break;}
 case 10:{[p moveToPoint:CGPointMake(5,23)];[p addLineToPoint:CGPointMake(24,7)];[p addLineToPoint:CGPointMake(43,23)];[p moveToPoint:CGPointMake(10,20)];[p addLineToPoint:CGPointMake(10,41)];[p addLineToPoint:CGPointMake(20,41)];[p addLineToPoint:CGPointMake(20,29)];[p addLineToPoint:CGPointMake(29,29)];[p addLineToPoint:CGPointMake(29,41)];[p addLineToPoint:CGPointMake(38,41)];[p addLineToPoint:CGPointMake(38,20)];[p stroke];break;}
 case 11:{for(int i=0;i<3;i++){CGFloat x=12+i*12;[p moveToPoint:CGPointMake(x,6)];[p addLineToPoint:CGPointMake(x,42)];}[p stroke];for(int i=0;i<3;i++){CGFloat x=12+i*12,y=i==1?29:17;[[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x-5,y-4,10,8) cornerRadius:2]fill];}break;}
 case 7:case 9:{[red setFill];BOOL next=self.kind==9;CGFloat left=next?10:36,right=next?34:14;[p moveToPoint:CGPointMake(left,10)];[p addLineToPoint:CGPointMake(right,24)];[p addLineToPoint:CGPointMake(left,38)];[p closePath];[p fill];UIRectFill(CGRectMake(next?36:8,10,4,28));break;}
 case 8:{[[UIColor lightGrayColor]setFill];for(int i=0;i<3;i++)[[UIBezierPath bezierPathWithOvalInRect:CGRectMake(8+i*13,21,6,6)]fill];break;}
 case 13:{[red setFill];[p moveToPoint:CGPointMake(12,8)];[p addLineToPoint:CGPointMake(38,24)];[p addLineToPoint:CGPointMake(12,40)];[p closePath];[p fill];break;}
 case 14:{[red setFill];UIRectFill(CGRectMake(12,9,8,30));UIRectFill(CGRectMake(28,9,8,30));break;}
  case 15:{[[UIColor whiteColor]setFill];for(int r=0;r<2;r++)for(int cl=0;cl<2;cl++){[[UIBezierPath bezierPathWithRoundedRect:CGRectMake(11+cl*15,11+r*15,11,11) cornerRadius:3]fill];}break;}

 }
 CGContextRestoreGState(c);
}
@end
#import "TRDMini.h"
#import "TRDTripView.h"
#import "TRDMusicDeck.h"
#import "TRDHybridHealthDeck.h"
@interface AudioBars:UIView
@property BOOL multicolor;
@property NSTimer *refreshTimer;
@property NSString *state;
@property float rms;
@property (nonatomic, strong) UIColor *accentGlowColor;
@property (nonatomic, assign) double animPhase;
@property (nonatomic, assign) BOOL activePlayback;
-(void)start;
-(void)stop;
@end
@implementation AudioBars
-(instancetype)init{if((self=[super init])){self.backgroundColor=[UIColor clearColor];self.userInteractionEnabled=NO;self.state=@"";self.multicolor=YES;}return self;}
-(void)start{
 if(self.refreshTimer && [self.refreshTimer isValid]) return;
 self.refreshTimer=[NSTimer scheduledTimerWithTimeInterval:0.09 target:self selector:@selector(step) userInfo:nil repeats:YES];
}
-(void)stop{
 [self.refreshTimer invalidate];self.refreshTimer=nil;self.rms=0;self.state=@"";[self setNeedsDisplay];
}
-(void)step{
 if(self.hidden || !self.window) return;
 self.animPhase += self.activePlayback ? 0.34 : 0.06;
 [self setNeedsDisplay];
}
-(void)drawRect:(CGRect)rect{
 CGFloat w=self.bounds.size.width,h=self.bounds.size.height;
 if(w<=0||h<=0)return;
 CGContextRef c=UIGraphicsGetCurrentContext();
 CGFloat gap=2.5;
 int bars=18;
 CGFloat bw=MAX(2.0,(w-gap*(bars-1))/bars);
 UIColor *base=self.accentGlowColor ?: [UIColor colorWithRed:0.15 green:0.88 blue:1.0 alpha:1.0];
 CGFloat h0=0.52,s0=0.85,b0=1.0,a0=1.0;
 [base getHue:&h0 saturation:&s0 brightness:&b0 alpha:&a0];
 double ph=self.animPhase;
 for(int i=0;i<bars;i++){
  double norm=(double)i/(double)(bars-1);
  double centerWeight=1.0 - fabs(norm - 0.5)*1.15;
  double wave=self.activePlayback ? (0.28 + 0.72*fabs(sin(ph + i*0.62)*cos(ph*0.53 - i*0.37))*MAX(0.35,centerWeight)) : (0.14 + 0.10*fabs(sin(ph + i*0.4)));
  CGFloat bh=MAX(3.0, (CGFloat)(wave*(h-2.0)));
  CGFloat hue=fmod(h0 + (norm-0.5)*0.14 + 1.0, 1.0);
  UIColor *tint=[UIColor colorWithHue:hue saturation:MIN(1.0,s0+0.08) brightness:MIN(1.0,b0+0.05) alpha:(self.activePlayback ? 0.92 : 0.38)];
  CGRect barR=CGRectMake(i*(bw+gap), h-bh, bw, bh);
  UIBezierPath *bp=[UIBezierPath bezierPathWithRoundedRect:barR cornerRadius:bw*0.48];
  CGContextSetFillColorWithColor(c, tint.CGColor);
  [bp fill];
 }
}
@end
@interface PriusWheel:UIView
@property(nonatomic) CGFloat angle;
@property(nonatomic,strong) UIImage *rim;
@property CALayer *rimLayer;
@end
@implementation PriusWheel
-(instancetype)init{if((self=[super init])){self.opaque=NO;self.userInteractionEnabled=NO;}return self;}
-(void)setRim:(UIImage *)rim{_rim=rim;}
-(void)setAngle:(CGFloat)angle{_angle=angle;}
@end
@interface TRDCarLightBeamsView : UIView
@property (nonatomic, assign) BOOL showHeadlights;
@property (nonatomic, assign) BOOL highBeam;
@property (nonatomic, assign) BOOL showTaillights;
@property (nonatomic, assign) BOOL showBrakeLights;
@end

static UIImage *TRDAutoVectorIcon(NSInteger kind, CGFloat ptSize, UIColor *tint) {
  static NSMutableDictionary *cache = nil;
  if (!cache) cache = [NSMutableDictionary dictionary];
  CGFloat r = 1, g = 1, b = 1, a = 1;
  [tint getRed:&r green:&g blue:&b alpha:&a];
  NSString *key = [NSString stringWithFormat:@"%ld_%.0f_%.2f_%.2f_%.2f", (long)kind, ptSize, r, g, b];
  UIImage *hit = cache[key];
  if (hit) return hit;

  UIGraphicsBeginImageContextWithOptions(CGSizeMake(ptSize, ptSize), NO, 0.0);
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  [tint setStroke];
  [tint setFill];
  CGFloat s = ptSize;
  CGContextSetLineWidth(ctx, MAX(1.3, s * 0.095));
  CGContextSetLineCap(ctx, kCGLineCapRound);
  CGContextSetLineJoin(ctx, kCGLineJoinRound);

  if (kind == 1) {
    // OBD-II J1962 16-pin trapezoidal connector
    UIBezierPath *trap = [UIBezierPath bezierPath];
    [trap moveToPoint:CGPointMake(s * 0.14, s * 0.28)];
    [trap addLineToPoint:CGPointMake(s * 0.86, s * 0.28)];
    [trap addLineToPoint:CGPointMake(s * 0.76, s * 0.74)];
    [trap addLineToPoint:CGPointMake(s * 0.24, s * 0.74)];
    [trap closePath];
    trap.lineWidth = MAX(1.3, s * 0.09);
    [trap stroke];
    for (int col = 0; col < 4; col++) {
      CGFloat px = s * (0.31 + col * 0.125);
      CGContextFillEllipseInRect(ctx, CGRectMake(px - s * 0.035, s * 0.40, s * 0.07, s * 0.07));
      CGContextFillEllipseInRect(ctx, CGRectMake(px - s * 0.035, s * 0.56, s * 0.07, s * 0.07));
    }
  } else if (kind == 2) {
    // Automotive Rear-View Camera + wide-angle guideline cone
    UIBezierPath *body = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(s * 0.10, s * 0.26, s * 0.46, s * 0.48) cornerRadius:s * 0.10];
    body.lineWidth = MAX(1.3, s * 0.095);
    [body stroke];
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.25, s * 0.42, s * 0.16, s * 0.16));
    UIBezierPath *fov = [UIBezierPath bezierPath];
    [fov moveToPoint:CGPointMake(s * 0.60, s * 0.42)];
    [fov addLineToPoint:CGPointMake(s * 0.90, s * 0.26)];
    [fov addLineToPoint:CGPointMake(s * 0.90, s * 0.74)];
    [fov addLineToPoint:CGPointMake(s * 0.60, s * 0.58)];
    [fov closePath];
    fov.lineWidth = MAX(1.2, s * 0.085);
    [fov stroke];
  } else if (kind == 3) {
    // Automotive Front Car Door silhouette (angled A-pillar, mirror nub, inner window cutout, flush car handle)
    CGFloat lw = MAX(1.2, s * 0.085);
    UIBezierPath *door = [UIBezierPath bezierPath];
    [door moveToPoint:CGPointMake(s * 0.20, s * 0.84)];
    [door addLineToPoint:CGPointMake(s * 0.14, s * 0.60)];
    [door addLineToPoint:CGPointMake(s * 0.18, s * 0.44)];
    [door addLineToPoint:CGPointMake(s * 0.44, s * 0.16)];
    [door addLineToPoint:CGPointMake(s * 0.84, s * 0.16)];
    [door addLineToPoint:CGPointMake(s * 0.84, s * 0.84)];
    [door closePath];
    door.lineWidth = lw;
    [door stroke];

    // Window pane cutout (angled auto glass)
    UIBezierPath *win = [UIBezierPath bezierPath];
    [win moveToPoint:CGPointMake(s * 0.27, s * 0.44)];
    [win addLineToPoint:CGPointMake(s * 0.47, s * 0.24)];
    [win addLineToPoint:CGPointMake(s * 0.76, s * 0.24)];
    [win addLineToPoint:CGPointMake(s * 0.76, s * 0.44)];
    [win closePath];
    win.lineWidth = MAX(1.0, s * 0.068);
    [win stroke];

    // Wing mirror nub on A-pillar + flush car door handle
    UIBezierPath *mirror = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(s * 0.07, s * 0.38, s * 0.12, s * 0.09) cornerRadius:s * 0.03];
    [mirror fill];
    CGContextSetLineWidth(ctx, MAX(1.5, s * 0.105));
    CGContextMoveToPoint(ctx, s * 0.56, s * 0.56);
    CGContextAddLineToPoint(ctx, s * 0.74, s * 0.56);
    CGContextStrokePath(ctx);
  } else if (kind == 4) {
    // Minimalist Fuel Pump glyph
    UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(s * 0.20, s * 0.20, s * 0.44, s * 0.62) cornerRadius:s * 0.07];
    p.lineWidth = MAX(1.3, s * 0.09);
    [p stroke];
    UIRectFill(CGRectMake(s * 0.28, s * 0.28, s * 0.28, s * 0.16));
    CGContextMoveToPoint(ctx, s * 0.64, s * 0.34);
    CGContextAddLineToPoint(ctx, s * 0.78, s * 0.44);
    CGContextAddLineToPoint(ctx, s * 0.78, s * 0.72);
    CGContextStrokePath(ctx);
  } else {
    // Coolant Temp Gauge glyph
    CGContextMoveToPoint(ctx, s * 0.50, s * 0.18);
    CGContextAddLineToPoint(ctx, s * 0.50, s * 0.62);
    CGContextStrokePath(ctx);
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.35, s * 0.58, s * 0.30, s * 0.30));
    CGContextMoveToPoint(ctx, s * 0.62, s * 0.30);
    CGContextAddLineToPoint(ctx, s * 0.78, s * 0.30);
    CGContextMoveToPoint(ctx, s * 0.62, s * 0.45);
    CGContextAddLineToPoint(ctx, s * 0.74, s * 0.45);
    CGContextStrokePath(ctx);
  }
  UIImage *img = [UIGraphicsGetImageFromCurrentImageContext() imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
  UIGraphicsEndImageContext();
  if (img) cache[key] = img;
  return img;
}

// 2026 Liquid Glass Frosted Crystal Icon Renderer (cached per kind/size/tint — zero runtime overhead)
// Kinds: 10=Mic, 11=Stop, 12=Sun(Day), 13=Moon(Night), 14=Help, 15=Settings, 16=Radio,
//        17=Search, 18=EQ, 19=Home, 20=Maps, 21=YouTube, 22=DriveMode, 23=Battery12V,
//        24=Weather, 25=Camera, 26=OBD2
static UIImage *TRDGlassIcon(NSInteger kind, CGFloat ptSize, UIColor *tint) {
  static NSMutableDictionary *gCache = nil;
  if (!gCache) gCache = [NSMutableDictionary dictionary];
  CGFloat r = 1, g = 1, b = 1, a = 1;
  [tint getRed:&r green:&g blue:&b alpha:&a];
  NSString *key = [NSString stringWithFormat:@"gl_%ld_%.0f_%.2f_%.2f_%.2f", (long)kind, ptSize, r, g, b];
  UIImage *hit = gCache[key];
  if (hit) return hit;

  UIGraphicsBeginImageContextWithOptions(CGSizeMake(ptSize, ptSize), NO, 0.0);
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGFloat s = ptSize;
  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();

  BOOL isOrb = (kind == 10 || kind == 11 || kind == 29);
  CGRect lensR = CGRectInset(CGRectMake(0, 0, s, s), 0.75, 0.75);
  UIBezierPath *lens = isOrb
    ? [UIBezierPath bezierPathWithOvalInRect:lensR]
    : [UIBezierPath bezierPathWithRoundedRect:lensR cornerRadius:s * 0.28];

  // 1. Translucent Frosted Glass Body Gradient
  CGContextSaveGState(ctx);
  [lens addClip];
  CGFloat bgCols[] = {
    MIN(1.0, r * 0.85 + 0.15), MIN(1.0, g * 0.85 + 0.15), MIN(1.0, b * 0.85 + 0.15), isOrb ? 0.42 : 0.30,
    r * 0.55, g * 0.55, b * 0.55, isOrb ? 0.22 : 0.14,
    r * 0.25, g * 0.25, b * 0.25, isOrb ? 0.32 : 0.22
  };
  CGFloat bgLocs[] = { 0.0, 0.55, 1.0 };
  CGGradientRef bgGrad = CGGradientCreateWithColorComponents(cs, bgCols, bgLocs, 3);
  if (bgGrad) {
    CGContextDrawLinearGradient(ctx, bgGrad, CGPointMake(0, 0), CGPointMake(s, s), 0);
    CGGradientRelease(bgGrad);
  }
  // 2. Curved Liquid Glass Specular Sheen on upper half
  CGFloat shCols[] = { 1.0, 1.0, 1.0, 0.38, 1.0, 1.0, 1.0, 0.0 };
  CGFloat shLocs[] = { 0.0, 1.0 };
  CGGradientRef shGrad = CGGradientCreateWithColorComponents(cs, shCols, shLocs, 2);
  if (shGrad) {
    UIBezierPath *dome = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(-s * 0.15, -s * 0.28, s * 1.30, s * 0.78)];
    [dome addClip];
    CGContextDrawLinearGradient(ctx, shGrad, CGPointMake(s * 0.5, 0), CGPointMake(s * 0.5, s * 0.50), 0);
    CGGradientRelease(shGrad);
  }
  CGContextRestoreGState(ctx);

  // 3. Crisp Luminous Glass Rim
  [[UIColor colorWithRed:MIN(1.0, r * 0.55 + 0.45) green:MIN(1.0, g * 0.55 + 0.45) blue:MIN(1.0, b * 0.55 + 0.45) alpha:0.55] setStroke];
  lens.lineWidth = isOrb ? 1.15 : 0.85;
  [lens stroke];

  // 4. Luminous Vector Glyph inside Glass Lens
  UIColor *glyphCol = isOrb ? [UIColor whiteColor]
    : [UIColor colorWithRed:MIN(1.0, r * 0.65 + 0.35) green:MIN(1.0, g * 0.65 + 0.35) blue:MIN(1.0, b * 0.65 + 0.35) alpha:1.0];
  CGContextSaveGState(ctx);
  CGContextSetShadowWithColor(ctx, CGSizeZero, s * 0.08, [tint colorWithAlphaComponent:0.55].CGColor);
  [glyphCol setStroke];
  [glyphCol setFill];
  CGFloat lw = MAX(1.25, s * 0.075);
  CGContextSetLineWidth(ctx, lw);
  CGContextSetLineCap(ctx, kCGLineCapRound);
  CGContextSetLineJoin(ctx, kCGLineJoinRound);

  if (kind == 10) {
    // Sleek Modern Microphone
    UIBezierPath *cap = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(s * 0.37, s * 0.19, s * 0.26, s * 0.38) cornerRadius:s * 0.13];
    [cap fill];
    UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:CGPointMake(s * 0.50, s * 0.46) radius:s * 0.22 startAngle:0.12 endAngle:M_PI - 0.12 clockwise:YES];
    arc.lineWidth = MAX(1.8, s * 0.068);
    [arc stroke];
    CGContextSetLineWidth(ctx, MAX(1.8, s * 0.068));
    CGContextMoveToPoint(ctx, s * 0.50, s * 0.68);
    CGContextAddLineToPoint(ctx, s * 0.50, s * 0.80);
    CGContextMoveToPoint(ctx, s * 0.36, s * 0.80);
    CGContextAddLineToPoint(ctx, s * 0.64, s * 0.80);
    CGContextStrokePath(ctx);
  } else if (kind == 11) {
    // Stop Listening Jewel
    UIBezierPath *sq = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(s * 0.31, s * 0.31, s * 0.38, s * 0.38) cornerRadius:s * 0.09];
    [sq fill];
  } else if (kind == 12) {
    // Sun (DAY)
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.35, s * 0.35, s * 0.30, s * 0.30));
    for (int i = 0; i < 8; i++) {
      CGFloat ang = i * (M_PI / 4.0);
      CGContextMoveToPoint(ctx, s * 0.50 + cos(ang) * s * 0.22, s * 0.50 + sin(ang) * s * 0.22);
      CGContextAddLineToPoint(ctx, s * 0.50 + cos(ang) * s * 0.32, s * 0.50 + sin(ang) * s * 0.32);
    }
    CGContextStrokePath(ctx);
  } else if (kind == 13) {
    // Crescent Moon (NIGHT)
    UIBezierPath *moon = [UIBezierPath bezierPath];
    [moon addArcWithCenter:CGPointMake(s * 0.50, s * 0.50) radius:s * 0.26 startAngle:-M_PI * 0.42 endAngle:M_PI * 0.82 clockwise:YES];
    [moon addQuadCurveToPoint:CGPointMake(s * 0.50 + cos(-M_PI * 0.42) * s * 0.26, s * 0.50 + sin(-M_PI * 0.42) * s * 0.26)
                 controlPoint:CGPointMake(s * 0.52, s * 0.46)];
    [moon closePath];
    [moon fill];
  } else if (kind == 14) {
    // Help Spark / Question Crystal
    UIBezierPath *q = [UIBezierPath bezierPath];
    [q addArcWithCenter:CGPointMake(s * 0.50, s * 0.36) radius:s * 0.13 startAngle:M_PI * 1.05 endAngle:M_PI * 0.25 clockwise:YES];
    [q addQuadCurveToPoint:CGPointMake(s * 0.50, s * 0.59) controlPoint:CGPointMake(s * 0.50, s * 0.52)];
    q.lineWidth = MAX(1.5, s * 0.085);
    [q stroke];
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.455, s * 0.68, s * 0.09, s * 0.09));
  } else if (kind == 15) {
    // Precision Gear (SETTINGS)
    UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(s * 0.32, s * 0.32, s * 0.36, s * 0.36)];
    ring.lineWidth = MAX(1.4, s * 0.085);
    [ring stroke];
    for (int i = 0; i < 6; i++) {
      CGFloat ang = i * (M_PI / 3.0);
      CGContextMoveToPoint(ctx, s * 0.50 + cos(ang) * s * 0.21, s * 0.50 + sin(ang) * s * 0.21);
      CGContextAddLineToPoint(ctx, s * 0.50 + cos(ang) * s * 0.31, s * 0.50 + sin(ang) * s * 0.31);
    }
    CGContextStrokePath(ctx);
  } else if (kind == 16) {
    // Radio Broadcast Waves
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.43, s * 0.44, s * 0.14, s * 0.14));
    for (int i = 0; i < 2; i++) {
      CGFloat rad = s * (0.19 + i * 0.11);
      UIBezierPath *la = [UIBezierPath bezierPathWithArcCenter:CGPointMake(s * 0.50, s * 0.51) radius:rad startAngle:M_PI * 0.72 endAngle:M_PI * 1.28 clockwise:YES];
      UIBezierPath *ra = [UIBezierPath bezierPathWithArcCenter:CGPointMake(s * 0.50, s * 0.51) radius:rad startAngle:-M_PI * 0.28 endAngle:M_PI * 0.28 clockwise:YES];
      la.lineWidth = lw; ra.lineWidth = lw;
      [la stroke]; [ra stroke];
    }
  } else if (kind == 17) {
    // Search Magnifying Glass
    UIBezierPath *circ = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(s * 0.24, s * 0.24, s * 0.38, s * 0.38)];
    circ.lineWidth = MAX(1.5, s * 0.085);
    [circ stroke];
    CGContextMoveToPoint(ctx, s * 0.57, s * 0.57);
    CGContextAddLineToPoint(ctx, s * 0.76, s * 0.76);
    CGContextStrokePath(ctx);
  } else if (kind == 18) {
    // 3-Band Glass Equalizer
    CGFloat xs[3] = { 0.30, 0.50, 0.70 };
    CGFloat knobs[3] = { 0.36, 0.62, 0.44 };
    for (int i = 0; i < 3; i++) {
      CGContextMoveToPoint(ctx, s * xs[i], s * 0.24);
      CGContextAddLineToPoint(ctx, s * xs[i], s * 0.76);
      CGContextStrokePath(ctx);
      CGContextFillEllipseInRect(ctx, CGRectMake(s * xs[i] - s * 0.07, s * knobs[i] - s * 0.07, s * 0.14, s * 0.14));
    }
  } else if (kind == 19) {
    // Home Prism
    UIBezierPath *hm = [UIBezierPath bezierPath];
    [hm moveToPoint:CGPointMake(s * 0.22, s * 0.50)];
    [hm addLineToPoint:CGPointMake(s * 0.50, s * 0.24)];
    [hm addLineToPoint:CGPointMake(s * 0.78, s * 0.50)];
    hm.lineWidth = MAX(1.5, s * 0.085);
    [hm stroke];
    UIBezierPath *base = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(s * 0.30, s * 0.48, s * 0.40, s * 0.28) cornerRadius:s * 0.04];
    base.lineWidth = MAX(1.3, s * 0.075);
    [base stroke];
  } else if (kind == 20) {
    // Maps Navigation Arrow
    UIBezierPath *nav = [UIBezierPath bezierPath];
    [nav moveToPoint:CGPointMake(s * 0.75, s * 0.25)];
    [nav addLineToPoint:CGPointMake(s * 0.23, s * 0.48)];
    [nav addLineToPoint:CGPointMake(s * 0.48, s * 0.53)];
    [nav addLineToPoint:CGPointMake(s * 0.53, s * 0.77)];
    [nav closePath];
    [nav fill];
  } else if (kind == 21) {
    // YouTube / Video Play Prism
    UIBezierPath *tri = [UIBezierPath bezierPath];
    [tri moveToPoint:CGPointMake(s * 0.36, s * 0.28)];
    [tri addLineToPoint:CGPointMake(s * 0.73, s * 0.50)];
    [tri addLineToPoint:CGPointMake(s * 0.36, s * 0.72)];
    [tri closePath];
    [tri fill];
  } else if (kind == 22) {
    // Drive Mode Crystal Gauge
    UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:CGPointMake(s * 0.50, s * 0.58) radius:s * 0.26 startAngle:M_PI * 0.92 endAngle:M_PI * 2.08 clockwise:YES];
    arc.lineWidth = MAX(1.5, s * 0.085);
    [arc stroke];
    CGContextMoveToPoint(ctx, s * 0.50, s * 0.58);
    CGContextAddLineToPoint(ctx, s * 0.66, s * 0.40);
    CGContextStrokePath(ctx);
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.44, s * 0.52, s * 0.12, s * 0.12));
  } else if (kind == 23) {
    // 12V Battery Crystal
    UIBezierPath *bat = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(s * 0.20, s * 0.33, s * 0.54, s * 0.34) cornerRadius:s * 0.07];
    bat.lineWidth = lw;
    [bat stroke];
    UIRectFill(CGRectMake(s * 0.76, s * 0.42, s * 0.07, s * 0.16));
    UIRectFill(CGRectMake(s * 0.27, s * 0.40, s * 0.36, s * 0.20));
  } else if (kind == 24) {
    // Weather Cloud + Sun Glow
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.48, s * 0.24, s * 0.24, s * 0.24));
    UIBezierPath *cl = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(s * 0.22, s * 0.48, s * 0.54, s * 0.24) cornerRadius:s * 0.12];
    [cl fill];
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.30, s * 0.36, s * 0.28, s * 0.28));
  } else if (kind == 25) {
    // Rear Camera Lens
    UIBezierPath *body = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(s * 0.18, s * 0.32, s * 0.42, s * 0.36) cornerRadius:s * 0.08];
    body.lineWidth = lw;
    [body stroke];
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.32, s * 0.43, s * 0.14, s * 0.14));
    UIBezierPath *fov = [UIBezierPath bezierPath];
    [fov moveToPoint:CGPointMake(s * 0.63, s * 0.44)];
    [fov addLineToPoint:CGPointMake(s * 0.83, s * 0.32)];
    [fov addLineToPoint:CGPointMake(s * 0.83, s * 0.68)];
    [fov addLineToPoint:CGPointMake(s * 0.63, s * 0.56)];
    [fov closePath];
    fov.lineWidth = lw;
    [fov stroke];
  } else if (kind == 26) {
    // OBD2 Connector Glass
    UIBezierPath *trap = [UIBezierPath bezierPath];
    [trap moveToPoint:CGPointMake(s * 0.20, s * 0.32)];
    [trap addLineToPoint:CGPointMake(s * 0.80, s * 0.32)];
    [trap addLineToPoint:CGPointMake(s * 0.72, s * 0.68)];
    [trap addLineToPoint:CGPointMake(s * 0.28, s * 0.68)];
    [trap closePath];
    trap.lineWidth = lw;
    [trap stroke];
    for (int col = 0; col < 3; col++) {
      CGFloat px = s * (0.36 + col * 0.14);
      CGContextFillEllipseInRect(ctx, CGRectMake(px - s * 0.032, s * 0.42, s * 0.064, s * 0.064));
      CGContextFillEllipseInRect(ctx, CGRectMake(px - s * 0.032, s * 0.54, s * 0.064, s * 0.064));
    }
  } else if (kind == 27) {
    // CarPlay 2x2 Crystal Grid
    CGFloat bx = s * 0.25, by = s * 0.25, bw = s * 0.21, gap = s * 0.08;
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(bx, by, bw, bw) cornerRadius:s * 0.05] fill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(bx + bw + gap, by, bw, bw) cornerRadius:s * 0.05] fill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(bx, by + bw + gap, bw, bw) cornerRadius:s * 0.05] fill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(bx + bw + gap, by + bw + gap, bw, bw) cornerRadius:s * 0.05] fill];
  } else if (kind == 28) {
    // audioNINJA / Music Beamed Eighth Notes
    CGContextSetLineWidth(ctx, MAX(1.5, s * 0.08));
    CGContextMoveToPoint(ctx, s * 0.38, s * 0.65);
    CGContextAddLineToPoint(ctx, s * 0.38, s * 0.30);
    CGContextAddLineToPoint(ctx, s * 0.72, s * 0.24);
    CGContextAddLineToPoint(ctx, s * 0.72, s * 0.58);
    CGContextStrokePath(ctx);
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.25, s * 0.59, s * 0.17, s * 0.14));
    CGContextFillEllipseInRect(ctx, CGRectMake(s * 0.59, s * 0.53, s * 0.17, s * 0.14));
  } else if (kind == 29) {
    // Clear Cache Clean Sparkles (4-point hero star + micro star)
    UIBezierPath *star = [UIBezierPath bezierPath];
    CGFloat cx = s * 0.46, cy = s * 0.52, rOut = s * 0.27, rIn = s * 0.08;
    [star moveToPoint:CGPointMake(cx, cy - rOut)];
    [star addQuadCurveToPoint:CGPointMake(cx + rOut, cy) controlPoint:CGPointMake(cx + rIn, cy - rIn)];
    [star addQuadCurveToPoint:CGPointMake(cx, cy + rOut) controlPoint:CGPointMake(cx + rIn, cy + rIn)];
    [star addQuadCurveToPoint:CGPointMake(cx - rOut, cy) controlPoint:CGPointMake(cx - rIn, cy + rIn)];
    [star addQuadCurveToPoint:CGPointMake(cx, cy - rOut) controlPoint:CGPointMake(cx - rIn, cy - rIn)];
    [star closePath];
    [star fill];
    UIBezierPath *s2 = [UIBezierPath bezierPath];
    CGFloat x2 = s * 0.72, y2 = s * 0.30, ro2 = s * 0.11, ri2 = s * 0.032;
    [s2 moveToPoint:CGPointMake(x2, y2 - ro2)];
    [s2 addQuadCurveToPoint:CGPointMake(x2 + ro2, y2) controlPoint:CGPointMake(x2 + ri2, y2 - ri2)];
    [s2 addQuadCurveToPoint:CGPointMake(x2, y2 + ro2) controlPoint:CGPointMake(x2 + ri2, y2 + ri2)];
    [s2 addQuadCurveToPoint:CGPointMake(x2 - ro2, y2) controlPoint:CGPointMake(x2 - ri2, y2 + ri2)];
    [s2 addQuadCurveToPoint:CGPointMake(x2, y2 - ro2) controlPoint:CGPointMake(x2 - ri2, y2 - ri2)];
    [s2 closePath];
    [s2 fill];
  }
  CGContextRestoreGState(ctx);
  CGColorSpaceRelease(cs);

  UIImage *img = [UIGraphicsGetImageFromCurrentImageContext() imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
  UIGraphicsEndImageContext();
  if (img) gCache[key] = img;
  return img;
}

// 2026 Flagship Ambient Luxury Glass Card (3D smoked gradient surface + mode-tinted glowing top ambient light bar)
static void TRDApplyGlassRim(UIView *v) {
  if (!v || v.bounds.size.width < 48.0 || v.bounds.size.height < 40.0) return;
  UIColor *accent = TRDAccent();
  CGFloat ar = 0.0, ag = 0.85, ab = 1.0, aa = 1.0;
  [accent getRed:&ar green:&ag blue:&ab alpha:&aa];

  // 1. 3D Smoked Glass Surface Gradient (subtle top light catch fading into deep obsidian)
  CAGradientLayer *surf = nil;
  CAGradientLayer *glow = nil;
  CAGradientLayer *rim = nil;
  for (CALayer *sub in v.layer.sublayers) {
    if ([sub.name isEqualToString:@"TRDGlassSurface"] && [sub isKindOfClass:[CAGradientLayer class]]) surf = (CAGradientLayer *)sub;
    else if ([sub.name isEqualToString:@"TRDTopAmbientGlow"] && [sub isKindOfClass:[CAGradientLayer class]]) glow = (CAGradientLayer *)sub;
    else if ([sub.name isEqualToString:@"TRDTopGlassRim"] && [sub isKindOfClass:[CAGradientLayer class]]) rim = (CAGradientLayer *)sub;
  }

  [CATransaction begin];
  [CATransaction setDisableActions:YES];

  if (!surf) {
    surf = [CAGradientLayer layer];
    surf.name = @"TRDGlassSurface";
    surf.startPoint = CGPointMake(0.5, 0.0);
    surf.endPoint = CGPointMake(0.5, 1.0);
    surf.zPosition = -10;
    [v.layer insertSublayer:surf atIndex:0];
  }
  surf.frame = v.bounds;
  surf.cornerRadius = v.layer.cornerRadius;
  surf.masksToBounds = YES;
  surf.colors = @[
    (id)[UIColor colorWithRed:0.065 + ar * 0.045 green:0.085 + ag * 0.045 blue:0.120 + ab * 0.045 alpha:0.96].CGColor,
    (id)[UIColor colorWithRed:0.040 green:0.052 blue:0.075 alpha:0.96].CGColor,
    (id)[UIColor colorWithRed:0.022 green:0.030 blue:0.046 alpha:0.98].CGColor
  ];
  surf.locations = @[@0.0, @0.32, @1.0];

  // 2. Soft Top Ambient Light Wash (Mercedes/Lexus 2026 cabin ambient light strip)
  if (!glow) {
    glow = [CAGradientLayer layer];
    glow.name = @"TRDTopAmbientGlow";
    glow.startPoint = CGPointMake(0.5, 0.0);
    glow.endPoint = CGPointMake(0.5, 1.0);
    glow.zPosition = -5;
    [v.layer insertSublayer:glow atIndex:1];
  }
  glow.frame = CGRectMake(0, 0, v.bounds.size.width, MIN(36.0, v.bounds.size.height * 0.25));
  glow.cornerRadius = v.layer.cornerRadius;
  glow.masksToBounds = YES;
  glow.colors = @[
    (id)[UIColor colorWithRed:ar green:ag blue:ab alpha:0.18].CGColor,
    (id)[UIColor colorWithRed:ar green:ag blue:ab alpha:0.0].CGColor
  ];

  // 3. Crisp Luminous Top Specular Rim Bar (2px glowing accent + platinum center)
  if (!rim) {
    rim = [CAGradientLayer layer];
    rim.name = @"TRDTopGlassRim";
    rim.startPoint = CGPointMake(0.0, 0.5);
    rim.endPoint = CGPointMake(1.0, 0.5);
    rim.zPosition = 500;
    [v.layer addSublayer:rim];
  }
  CGFloat inset = MIN(20.0, v.bounds.size.width * 0.10);
  rim.frame = CGRectMake(inset, 0.5, MAX(10.0, v.bounds.size.width - inset * 2.0), 2.0);
  rim.cornerRadius = 1.0;
  rim.colors = @[
    (id)[UIColor colorWithRed:ar green:ag blue:ab alpha:0.0].CGColor,
    (id)[UIColor colorWithRed:ar green:ag blue:ab alpha:0.65].CGColor,
    (id)[UIColor colorWithRed:MIN(1.0, ar * 0.45 + 0.55) green:MIN(1.0, ag * 0.45 + 0.55) blue:MIN(1.0, ab * 0.45 + 0.55) alpha:0.95].CGColor,
    (id)[UIColor colorWithRed:ar green:ag blue:ab alpha:0.65].CGColor,
    (id)[UIColor colorWithRed:ar green:ag blue:ab alpha:0.0].CGColor
  ];
  rim.locations = @[@0.0, @0.22, @0.50, @0.78, @1.0];
  rim.shadowColor = accent.CGColor;
  rim.shadowOpacity = 0.85;
  rim.shadowRadius = 5.0;
  rim.shadowOffset = CGSizeMake(0, 1.5);

  // 4. Subtle 3D Card Elevation Border
  v.layer.borderWidth = 1.0;
  v.layer.borderColor = [UIColor colorWithRed:ar * 0.35 + 0.65 green:ag * 0.35 + 0.65 blue:ab * 0.35 + 0.65 alpha:0.18].CGColor;

  [CATransaction commit];
}
static NSString *TRDFuelShortCode(NSInteger idx) {
  switch (idx) {
    case 1: return @"GSH91";
    case 2: return @"E20";
    case 3: return @"PREM95";
    default: return @"GSH95";
  }
}

@interface TRDMarqueeLabel : UILabel
@property (nonatomic, strong) UILabel *innerLabel;
@property (nonatomic, copy) NSString *lastAnimKey;
- (void)refreshMarquee;
@end

@implementation TRDMarqueeLabel
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.clipsToBounds = YES;
    self.innerLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.innerLabel.backgroundColor = [UIColor clearColor];
    self.innerLabel.numberOfLines = 1;
    self.innerLabel.lineBreakMode = NSLineBreakByClipping;
    [self addSubview:self.innerLabel];
  }
  return self;
}
- (void)drawTextInRect:(CGRect)rect {
  // Rendered via GPU-animated innerLabel to avoid double-drawing
}
- (void)setText:(NSString *)text {
  [super setText:text];
  self.innerLabel.text = text;
  [self refreshMarquee];
}
- (void)setFont:(UIFont *)font {
  [super setFont:font];
  self.innerLabel.font = font;
  [self refreshMarquee];
}
- (void)setTextColor:(UIColor *)textColor {
  [super setTextColor:textColor];
  self.innerLabel.textColor = textColor;
}
- (void)setTextAlignment:(NSTextAlignment)textAlignment {
  [super setTextAlignment:textAlignment];
  self.innerLabel.textAlignment = textAlignment;
}
- (void)setHidden:(BOOL)hidden {
  BOOL wasHidden = self.hidden;
  [super setHidden:hidden];
  if (wasHidden && !hidden) {
    self.lastAnimKey = nil;
    [self refreshMarquee];
  } else if (hidden) {
    [self.innerLabel.layer removeAnimationForKey:@"trdMarquee"];
    self.lastAnimKey = nil;
  }
}
- (void)layoutSubviews {
  [super layoutSubviews];
  [self refreshMarquee];
}
- (void)didMoveToWindow {
  [super didMoveToWindow];
  if (self.window) {
    self.lastAnimKey = nil;
    [self refreshMarquee];
  }
}
- (void)refreshMarquee {
  CGFloat boxW = self.bounds.size.width;
  CGFloat boxH = self.bounds.size.height;
  if (boxW <= 4.0 || boxH <= 4.0 || self.hidden) return;
  NSString *txt = self.text ?: @"";
  UIFont *f = self.font ?: [UIFont boldSystemFontOfSize:17.0];
  CGSize sz = [txt sizeWithAttributes:@{NSFontAttributeName: f}];
  CGFloat textW = ceil(sz.width) + 2.0;
  NSString *key = [NSString stringWithFormat:@"%@_%.0f_%.1f", txt, boxW, f.pointSize];
  if ([self.lastAnimKey isEqualToString:key] &&
      (textW <= boxW || [self.innerLabel.layer animationForKey:@"trdMarquee"] != nil)) {
    return;
  }
  self.lastAnimKey = key;
  [self.innerLabel.layer removeAnimationForKey:@"trdMarquee"];
  if (textW <= boxW) {
    self.innerLabel.frame = CGRectMake(0, 0, boxW, boxH);
    return;
  }
  self.innerLabel.frame = CGRectMake(0, 0, textW, boxH);
  CGFloat travel = textW - boxW + 16.0;
  CFTimeInterval scrollSec = MAX(2.8, MIN(12.0, travel / 38.0));
  CFTimeInterval pauseSec = 1.4;
  CFTimeInterval total = pauseSec + scrollSec + pauseSec + 1.2;
  CAKeyframeAnimation *anim = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
  anim.values = @[@(0.0), @(0.0), @(-travel), @(-travel), @(0.0)];
  anim.keyTimes = @[
    @(0.0),
    @(pauseSec / total),
    @((pauseSec + scrollSec) / total),
    @((pauseSec + scrollSec + pauseSec) / total),
    @(1.0)
  ];
  anim.duration = total;
  anim.repeatCount = HUGE_VALF;
  anim.removedOnCompletion = NO;
  anim.timingFunctions = @[
    [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
    [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut],
    [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
    [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]
  ];
  [self.innerLabel.layer addAnimation:anim forKey:@"trdMarquee"];
}
@end
@interface TRDDoorDiagramView : UIControl
@property (nonatomic, assign) BOOL doorsLive;
@property (nonatomic, assign) BOOL flOpen;
@property (nonatomic, assign) BOOL frOpen;
@property (nonatomic, assign) BOOL rlOpen;
@property (nonatomic, assign) BOOL rrOpen;
@property (nonatomic, assign) BOOL trunkOpen;
@end
static NSString *TRDOpenDoorsSummary(BOOL live, BOOL fl, BOOL fr, BOOL rl, BOOL rr, BOOL trunk) {
  if (!live) return nil;
  NSMutableArray *parts = [NSMutableArray array];
  if (fr) [parts addObject:@"หน้าขวา (คนขับ)"];
  if (fl) [parts addObject:@"หน้าซ้าย"];
  if (rr) [parts addObject:@"หลังขวา"];
  if (rl) [parts addObject:@"หลังซ้าย"];
  if (trunk) [parts addObject:@"ฝาท้าย"];
  if (parts.count == 0) return @"";
  return [parts componentsJoinedByString:@", "];
}
@implementation TRDDoorDiagramView
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor clearColor];
    self.contentMode = UIViewContentModeRedraw;
    self.clipsToBounds = YES;
  }
  return self;
}
- (void)drawDoorLeafFrom:(CGPoint)hinge length:(CGFloat)len swingX:(CGFloat)swingX thickness:(CGFloat)lw open:(BOOL)isOpen live:(BOOL)live ctx:(CGContextRef)ctx {
  UIColor *col = !live ? [UIColor colorWithWhite:0.70 alpha:0.28]
    : (isOpen ? [UIColor colorWithRed:1.0 green:0.28 blue:0.26 alpha:1.0]
              : [UIColor colorWithRed:0.22 green:0.94 blue:0.58 alpha:0.78]);
  CGContextSaveGState(ctx);
  if (isOpen) {
    // Luminous warning sweep wedge + glowing door leaf
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:1.0 green:0.24 blue:0.22 alpha:0.26].CGColor);
    CGContextMoveToPoint(ctx, hinge.x, hinge.y);
    CGContextAddLineToPoint(ctx, hinge.x + swingX, hinge.y + len * 0.88);
    CGContextAddLineToPoint(ctx, hinge.x, hinge.y + len);
    CGContextClosePath(ctx);
    CGContextFillPath(ctx);
    CGContextSetShadowWithColor(ctx, CGSizeZero, 6.5, [UIColor colorWithRed:1.0 green:0.24 blue:0.22 alpha:0.95].CGColor);
  }
  CGContextSetStrokeColorWithColor(ctx, col.CGColor);
  CGContextSetLineWidth(ctx, isOpen ? (lw + 0.6) : MAX(1.8, lw - 0.9));
  CGContextSetLineCap(ctx, kCGLineCapRound);
  CGContextMoveToPoint(ctx, hinge.x, hinge.y);
  CGContextAddLineToPoint(ctx, hinge.x + (isOpen ? swingX : 0.0), hinge.y + (isOpen ? len * 0.88 : len));
  CGContextStrokePath(ctx);
  CGContextRestoreGState(ctx);
}
- (void)drawRect:(CGRect)rect {
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGFloat w = self.bounds.size.width;
  CGFloat h = self.bounds.size.height;
  if (w <= 0 || h <= 0) return;

  BOOL anyOpen = self.doorsLive && (self.flOpen || self.frOpen || self.rlOpen || self.rrOpen || self.trunkOpen);

  // 1. 2026 Luxury Smoked Glass Container
  UIBezierPath *bg = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, 0.75, 0.75) cornerRadius:12];
  UIColor *fillCol = anyOpen
    ? [UIColor colorWithRed:0.16 green:0.035 blue:0.045 alpha:0.95]
    : [UIColor colorWithRed:0.062 green:0.080 blue:0.114 alpha:0.94];
  [fillCol setFill];
  [bg fill];
  UIColor *borderCol = anyOpen
    ? [UIColor colorWithRed:1.0 green:0.30 blue:0.30 alpha:0.88]
    : (self.doorsLive ? [UIColor colorWithRed:0.20 green:0.92 blue:0.58 alpha:0.38]
                      : [UIColor colorWithWhite:1.0 alpha:0.11]);
  [borderCol setStroke];
  bg.lineWidth = anyOpen ? 1.4 : 0.85;
  [bg stroke];

  BOOL largeLabels = (w >= 128.0);
  // Top title
  NSMutableParagraphStyle *hdrPs = [[NSMutableParagraphStyle alloc] init];
  hdrPs.alignment = NSTextAlignmentCenter;
  NSDictionary *hdrAttr = @{
    NSFontAttributeName: [UIFont systemFontOfSize:(largeLabels ? 10.5 : 9.0) weight:UIFontWeightBold],
    NSForegroundColorAttributeName: anyOpen ? [UIColor colorWithRed:1.0 green:0.48 blue:0.46 alpha:1] : [UIColor colorWithWhite:0.74 alpha:0.95],
    NSParagraphStyleAttributeName: hdrPs
  };
  [@"5-DOOR (RHD)" drawInRect:CGRectMake(4, 5, w - 8, largeLabels ? 15 : 13) withAttributes:hdrAttr];

  // Sculpted top-down Prius fastback geometry
  CGFloat carW = largeLabels ? MAX(52.0, w * 0.42) : MAX(36.0, w * 0.36);
  CGFloat carH = largeLabels ? MAX(106.0, h * 0.62) : MAX(74.0, h * 0.56);
  CGFloat carX = (w - carW) * 0.5;
  CGFloat carY = largeLabels ? 24.0 : (20.0 + MAX(0.0, (h - 44.0 - carH) * 0.42));
  CGFloat midX = carX + carW * 0.5;

  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();

  // 2. Soft 3D Showroom Ambient Shadow & Aura beneath the top-down car
  CGFloat auraR = anyOpen ? 1.0 : (self.doorsLive ? 0.16 : 0.35);
  CGFloat auraG = anyOpen ? 0.25 : (self.doorsLive ? 0.88 : 0.72);
  CGFloat auraB = anyOpen ? 0.25 : (self.doorsLive ? 0.58 : 1.0);
  CGFloat auraCols[] = { auraR, auraG, auraB, (anyOpen ? 0.20 : 0.10), auraR, auraG, auraB, 0.0 };
  CGFloat auraLocs[] = { 0.0, 1.0 };
  CGGradientRef auraGrad = CGGradientCreateWithColorComponents(cs, auraCols, auraLocs, 2);
  if (auraGrad) {
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, midX, carY + carH * 0.52);
    CGContextScaleCTM(ctx, 0.72, 1.0);
    CGContextDrawRadialGradient(ctx, auraGrad, CGPointZero, 0, CGPointZero, carH * 0.62, 0);
    CGContextRestoreGState(ctx);
    CGGradientRelease(auraGrad);
  }

  // Sculpted Prius Fastback Silhouette Path
  UIBezierPath *carBody = [UIBezierPath bezierPath];
  CGFloat noseInset = carW * 0.14;
  CGFloat tailInset = carW * 0.12;
  [carBody moveToPoint:CGPointMake(midX, carY)];
  // Front-right hood curve
  [carBody addCurveToPoint:CGPointMake(carX + carW - noseInset * 0.25, carY + carH * 0.13)
             controlPoint1:CGPointMake(carX + carW - noseInset * 1.15, carY)
             controlPoint2:CGPointMake(carX + carW - noseInset * 0.20, carY + carH * 0.04)];
  // Right flank (subtle waist)
  [carBody addCurveToPoint:CGPointMake(carX + carW - tailInset * 0.35, carY + carH * 0.88)
             controlPoint1:CGPointMake(carX + carW + 1.0, carY + carH * 0.38)
             controlPoint2:CGPointMake(carX + carW + 0.6, carY + carH * 0.68)];
  // Rear-right fastback tail
  [carBody addCurveToPoint:CGPointMake(midX, carY + carH)
             controlPoint1:CGPointMake(carX + carW - tailInset * 0.5, carY + carH * 0.97)
             controlPoint2:CGPointMake(carX + carW - tailInset * 1.2, carY + carH)];
  // Rear-left fastback tail
  [carBody addCurveToPoint:CGPointMake(carX + tailInset * 0.35, carY + carH * 0.88)
             controlPoint1:CGPointMake(carX + tailInset * 1.2, carY + carH)
             controlPoint2:CGPointMake(carX + tailInset * 0.5, carY + carH * 0.97)];
  // Left flank
  [carBody addCurveToPoint:CGPointMake(carX + noseInset * 0.25, carY + carH * 0.13)
             controlPoint1:CGPointMake(carX - 0.6, carY + carH * 0.68)
             controlPoint2:CGPointMake(carX - 1.0, carY + carH * 0.38)];
  // Front-left hood curve
  [carBody addCurveToPoint:CGPointMake(midX, carY)
             controlPoint1:CGPointMake(carX + noseInset * 0.20, carY + carH * 0.04)
             controlPoint2:CGPointMake(carX + noseInset * 1.15, carY)];
  [carBody closePath];

  // 3. Swept-back Aerodynamic Wing Mirrors (drawn just behind body edge)
  CGFloat mirW = largeLabels ? 6.2 : 5.0;
  CGFloat mirH = largeLabels ? 5.2 : 4.2;
  CGFloat mirY = carY + carH * 0.27;
  UIBezierPath *lMir = [UIBezierPath bezierPath];
  [lMir moveToPoint:CGPointMake(carX + 0.5, mirY)];
  [lMir addQuadCurveToPoint:CGPointMake(carX - mirW, mirY + mirH * 0.65) controlPoint:CGPointMake(carX - mirW * 0.7, mirY - 0.5)];
  [lMir addQuadCurveToPoint:CGPointMake(carX + 0.5, mirY + mirH) controlPoint:CGPointMake(carX - mirW * 0.5, mirY + mirH * 1.05)];
  [lMir closePath];
  UIBezierPath *rMir = [UIBezierPath bezierPath];
  [rMir moveToPoint:CGPointMake(carX + carW - 0.5, mirY)];
  [rMir addQuadCurveToPoint:CGPointMake(carX + carW + mirW, mirY + mirH * 0.65) controlPoint:CGPointMake(carX + carW + mirW * 0.7, mirY - 0.5)];
  [rMir addQuadCurveToPoint:CGPointMake(carX + carW - 0.5, mirY + mirH) controlPoint:CGPointMake(carX + carW + mirW * 0.5, mirY + mirH * 1.05)];
  [rMir closePath];
  [[UIColor colorWithRed:0.20 green:0.25 blue:0.33 alpha:0.95] setFill];
  [lMir fill]; [rMir fill];
  [[UIColor colorWithWhite:0.75 alpha:0.35] setStroke];
  lMir.lineWidth = 0.7; rMir.lineWidth = 0.7;
  [lMir stroke]; [rMir stroke];

  // 4. Metallic Obsidian-Graphite Body Fill + Drop Shadow + Platinum Contour
  CGContextSaveGState(ctx);
  CGContextSetShadowWithColor(ctx, CGSizeMake(0, 3.0), 6.0, [UIColor colorWithWhite:0.0 alpha:0.65].CGColor);
  [[UIColor colorWithRed:0.09 green:0.12 blue:0.17 alpha:1.0] setFill];
  [carBody fill];
  CGContextRestoreGState(ctx);

  CGContextSaveGState(ctx);
  [carBody addClip];
  CGFloat bodyCols[] = {
    0.20, 0.25, 0.33, 1.0,
    0.11, 0.14, 0.20, 1.0,
    0.06, 0.08, 0.12, 1.0
  };
  CGFloat bodyLocs[] = { 0.0, 0.45, 1.0 };
  CGGradientRef bodyGrad = CGGradientCreateWithColorComponents(cs, bodyCols, bodyLocs, 3);
  if (bodyGrad) {
    CGContextDrawLinearGradient(ctx, bodyGrad, CGPointMake(carX, carY), CGPointMake(carX + carW, carY + carH), 0);
    CGGradientRelease(bodyGrad);
  }
  // Subtle metallic hood character creases
  CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.10].CGColor);
  CGContextSetLineWidth(ctx, 0.75);
  CGContextMoveToPoint(ctx, carX + carW * 0.28, carY + carH * 0.05);
  CGContextAddLineToPoint(ctx, carX + carW * 0.22, carY + carH * 0.22);
  CGContextMoveToPoint(ctx, carX + carW * 0.72, carY + carH * 0.05);
  CGContextAddLineToPoint(ctx, carX + carW * 0.78, carY + carH * 0.22);
  CGContextStrokePath(ctx);
  CGContextRestoreGState(ctx);

  [[UIColor colorWithWhite:0.86 alpha:0.42] setStroke];
  carBody.lineWidth = largeLabels ? 1.2 : 1.0;
  [carBody stroke];

  // 5. Signature Prius Swept LED DRL Headlights (Front) & Ruby LED Taillights (Rear)
  CGContextSaveGState(ctx);
  CGContextSetShadowWithColor(ctx, CGSizeZero, 3.0, [UIColor colorWithRed:0.75 green:0.94 blue:1.0 alpha:0.85].CGColor);
  CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.88 green:0.97 blue:1.0 alpha:0.92].CGColor);
  CGContextSetLineWidth(ctx, 1.5);
  CGContextSetLineCap(ctx, kCGLineCapRound);
  CGContextMoveToPoint(ctx, carX + carW * 0.14, carY + carH * 0.065);
  CGContextAddQuadCurveToPoint(ctx, carX + carW * 0.26, carY + carH * 0.03, carX + carW * 0.35, carY + carH * 0.035);
  CGContextMoveToPoint(ctx, carX + carW * 0.86, carY + carH * 0.065);
  CGContextAddQuadCurveToPoint(ctx, carX + carW * 0.74, carY + carH * 0.03, carX + carW * 0.65, carY + carH * 0.035);
  CGContextStrokePath(ctx);
  CGContextRestoreGState(ctx);

  CGContextSaveGState(ctx);
  CGContextSetShadowWithColor(ctx, CGSizeZero, 3.0, [UIColor colorWithRed:1.0 green:0.20 blue:0.24 alpha:0.80].CGColor);
  CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:1.0 green:0.26 blue:0.28 alpha:0.92].CGColor);
  CGContextSetLineWidth(ctx, 1.6);
  CGContextSetLineCap(ctx, kCGLineCapRound);
  CGContextMoveToPoint(ctx, carX + carW * 0.15, carY + carH * 0.945);
  CGContextAddQuadCurveToPoint(ctx, carX + carW * 0.25, carY + carH * 0.975, carX + carW * 0.36, carY + carH * 0.97);
  CGContextMoveToPoint(ctx, carX + carW * 0.85, carY + carH * 0.945);
  CGContextAddQuadCurveToPoint(ctx, carX + carW * 0.75, carY + carH * 0.975, carX + carW * 0.64, carY + carH * 0.97);
  CGContextStrokePath(ctx);
  CGContextRestoreGState(ctx);

  // 6. Panoramic Smoked-Glass Canopy (Contoured Windshield + Tinted Glass Roof + Fastback Rear Glass)
  UIBezierPath *canopy = [UIBezierPath bezierPath];
  [canopy moveToPoint:CGPointMake(carX + carW * 0.17, carY + carH * 0.23)];
  [canopy addQuadCurveToPoint:CGPointMake(carX + carW * 0.83, carY + carH * 0.23) controlPoint:CGPointMake(midX, carY + carH * 0.17)];
  [canopy addCurveToPoint:CGPointMake(carX + carW * 0.79, carY + carH * 0.86)
            controlPoint1:CGPointMake(carX + carW * 0.87, carY + carH * 0.45)
            controlPoint2:CGPointMake(carX + carW * 0.84, carY + carH * 0.70)];
  [canopy addQuadCurveToPoint:CGPointMake(carX + carW * 0.21, carY + carH * 0.86) controlPoint:CGPointMake(midX, carY + carH * 0.90)];
  [canopy addCurveToPoint:CGPointMake(carX + carW * 0.17, carY + carH * 0.23)
            controlPoint1:CGPointMake(carX + carW * 0.16, carY + carH * 0.70)
            controlPoint2:CGPointMake(carX + carW * 0.13, carY + carH * 0.45)];
  [canopy closePath];

  CGContextSaveGState(ctx);
  [canopy addClip];
  CGFloat glassCols[] = {
    0.08, 0.20, 0.30, 0.96,
    0.03, 0.06, 0.10, 0.98,
    0.06, 0.16, 0.25, 0.95
  };
  CGFloat glassLocs[] = { 0.0, 0.52, 1.0 };
  CGGradientRef glassGrad = CGGradientCreateWithColorComponents(cs, glassCols, glassLocs, 3);
  if (glassGrad) {
    CGContextDrawLinearGradient(ctx, glassGrad, CGPointMake(midX, carY + carH * 0.18), CGPointMake(midX, carY + carH * 0.90), 0);
    CGGradientRelease(glassGrad);
  }
  // Diagonal luxury glass specular sheen across windshield
  CGFloat sheenCols[] = { 1.0, 1.0, 1.0, 0.18, 1.0, 1.0, 1.0, 0.0 };
  CGFloat sheenLocs[] = { 0.0, 1.0 };
  CGGradientRef sheenGrad = CGGradientCreateWithColorComponents(cs, sheenCols, sheenLocs, 2);
  if (sheenGrad) {
    CGContextDrawLinearGradient(ctx, sheenGrad, CGPointMake(carX + carW * 0.15, carY + carH * 0.20), CGPointMake(carX + carW * 0.75, carY + carH * 0.42), 0);
    CGGradientRelease(sheenGrad);
  }
  // Subtle dark roof pillars separating windshield / panoramic roof / rear hatch glass
  [[UIColor colorWithRed:0.12 green:0.16 blue:0.22 alpha:0.88] setFill];
  CGContextFillRect(ctx, CGRectMake(carX, carY + carH * 0.41, carW, 2.0));
  CGContextFillRect(ctx, CGRectMake(carX, carY + carH * 0.65, carW, 2.0));
  CGContextRestoreGState(ctx);

  [[UIColor colorWithWhite:1.0 alpha:0.16] setStroke];
  canopy.lineWidth = 0.75;
  [canopy stroke];

  // Minimalist RHD cockpit indicator arc on right front dash
  CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.45 green:0.92 blue:1.0 alpha:0.62].CGColor);
  CGContextSetLineWidth(ctx, 1.6);
  CGContextSetLineCap(ctx, kCGLineCapRound);
  CGContextMoveToPoint(ctx, carX + carW * 0.58, carY + carH * 0.34);
  CGContextAddLineToPoint(ctx, carX + carW * 0.76, carY + carH * 0.34);
  CGContextStrokePath(ctx);

  CGColorSpaceRelease(cs);

  // Side L / R labels
  NSDictionary *lrAttr = @{
    NSFontAttributeName: [UIFont systemFontOfSize:9.0 weight:UIFontWeightBold],
    NSForegroundColorAttributeName: [UIColor colorWithWhite:0.58 alpha:0.88]
  };
  if(largeLabels){
    NSDictionary *positionAttr = @{NSFontAttributeName:[UIFont systemFontOfSize:11.5 weight:UIFontWeightBold], NSForegroundColorAttributeName:[UIColor colorWithWhite:0.82 alpha:1]};
    [@"FL" drawAtPoint:CGPointMake(5, carY + carH * 0.27) withAttributes:positionAttr];
    [@"FR" drawAtPoint:CGPointMake(w - 22, carY + carH * 0.27) withAttributes:positionAttr];
    [@"RL" drawAtPoint:CGPointMake(5, carY + carH * 0.59) withAttributes:positionAttr];
    [@"RR" drawAtPoint:CGPointMake(w - 22, carY + carH * 0.59) withAttributes:positionAttr];
  }else{
    [@"L" drawAtPoint:CGPointMake(6, carY + carH * 0.44) withAttributes:lrAttr];
    [@"R" drawAtPoint:CGPointMake(w - 13, carY + carH * 0.44) withAttributes:lrAttr];
  }

  // Draw 4 side doors (FL/FR top, RL/RR lower)
  CGFloat fLen = carH * 0.26, rLen = carH * 0.24;
  CGFloat fSwing = largeLabels ? 15.0 : 12.5;
  CGFloat rSwing = largeLabels ? 14.0 : 11.5;
  CGFloat dThick = largeLabels ? 3.2 : 2.8;
  [self drawDoorLeafFrom:CGPointMake(carX + 0.5, carY + carH * 0.25) length:fLen swingX:-fSwing thickness:dThick open:self.flOpen live:self.doorsLive ctx:ctx];
  [self drawDoorLeafFrom:CGPointMake(carX + carW - 0.5, carY + carH * 0.25) length:fLen swingX:fSwing thickness:dThick open:self.frOpen live:self.doorsLive ctx:ctx];
  [self drawDoorLeafFrom:CGPointMake(carX + 0.5, carY + carH * 0.55) length:rLen swingX:-rSwing thickness:dThick open:self.rlOpen live:self.doorsLive ctx:ctx];
  [self drawDoorLeafFrom:CGPointMake(carX + carW - 0.5, carY + carH * 0.55) length:rLen swingX:rSwing thickness:dThick open:self.rrOpen live:self.doorsLive ctx:ctx];

  // Rear Trunk / Hatch bar
  UIColor *tCol = !self.doorsLive ? [UIColor colorWithWhite:0.70 alpha:0.28]
    : (self.trunkOpen ? [UIColor colorWithRed:1.0 green:0.28 blue:0.26 alpha:1.0]
                      : [UIColor colorWithRed:0.22 green:0.94 blue:0.58 alpha:0.78]);
  CGContextSaveGState(ctx);
  if (self.trunkOpen) {
    CGContextSetShadowWithColor(ctx, CGSizeZero, 6.0, [UIColor colorWithRed:1.0 green:0.24 blue:0.22 alpha:0.95].CGColor);
  }
  CGContextSetStrokeColorWithColor(ctx, tCol.CGColor);
  CGContextSetLineWidth(ctx, self.trunkOpen ? (largeLabels ? 4.0 : 3.4) : (largeLabels ? 2.4 : 2.0));
  CGContextSetLineCap(ctx, kCGLineCapRound);
  CGFloat hatchY = self.trunkOpen ? (carY + carH + (largeLabels ? 7.0 : 6.0)) : (carY + carH + 1.0);
  CGContextMoveToPoint(ctx, carX + carW * 0.24, hatchY);
  CGContextAddLineToPoint(ctx, carX + carW * 0.76, hatchY);
  CGContextStrokePath(ctx);
  CGContextRestoreGState(ctx);

  // Bottom status line
  NSString *summary = TRDOpenDoorsSummary(self.doorsLive, self.flOpen, self.frOpen, self.rlOpen, self.rrOpen, self.trunkOpen);
  NSString *statusText = !self.doorsLive ? @"รอ CAN 0x620" : (summary.length > 0 ? [NSString stringWithFormat:@"เปิด: %@", summary] : @"ปิดครบ 5 บาน");
  if(largeLabels && anyOpen){
    NSMutableArray *positions = [NSMutableArray array];
    if(self.flOpen)[positions addObject:@"FL"];
    if(self.frOpen)[positions addObject:@"FR"];
    if(self.rlOpen)[positions addObject:@"RL"];
    if(self.rrOpen)[positions addObject:@"RR"];
    if(self.trunkOpen)[positions addObject:@"ฝาท้าย"];
    statusText = [@"เปิด: " stringByAppendingString:[positions componentsJoinedByString:@" "]];
  }
  NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
  ps.alignment = NSTextAlignmentCenter;
  ps.lineBreakMode = largeLabels ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
  NSDictionary *stAttr = @{
    NSFontAttributeName: [UIFont systemFontOfSize:(largeLabels ? 12.0 : 10.5) weight:UIFontWeightBold],
    NSForegroundColorAttributeName: !self.doorsLive ? [UIColor colorWithWhite:0.65 alpha:1]
      : (anyOpen ? [UIColor colorWithRed:1.0 green:0.42 blue:0.42 alpha:1]
                 : [UIColor colorWithRed:0.25 green:0.96 blue:0.54 alpha:1]),
    NSParagraphStyleAttributeName: ps
  };
  [statusText drawInRect:CGRectMake(4, h - (largeLabels ? 34 : 22), w - 8, largeLabels ? 30 : 18) withAttributes:stAttr];
}
@end
@implementation TRDCarLightBeamsView
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor clearColor];
    self.userInteractionEnabled = NO;
    self.clipsToBounds = NO;
    self.contentMode = UIViewContentModeRedraw;
  }
  return self;
}
- (void)drawRect:(CGRect)rect {
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGFloat w = self.bounds.size.width;
  CGFloat h = self.bounds.size.height;
  if (w <= 0 || h <= 0) return;

  // 1. Sleek OEM LED Headlight projection (only when Low Beam / High Beam ON — fades smoothly to 0 before bounds edge)
  if (self.showHeadlights) {
    CGPoint lamp = CGPointMake(w * 0.072, h * 0.455);
    CGFloat beamTipX = 1.0;
    CGFloat spreadTop = self.highBeam ? 0.34 : 0.38;
    CGFloat spreadBot = self.highBeam ? 0.59 : 0.55;
    CGMutablePathRef cone = CGPathCreateMutable();
    CGPathMoveToPoint(cone, NULL, lamp.x, lamp.y - 2.2);
    CGPathAddLineToPoint(cone, NULL, beamTipX, h * spreadTop);
    CGPathAddLineToPoint(cone, NULL, beamTipX, h * spreadBot);
    CGPathAddLineToPoint(cone, NULL, lamp.x, lamp.y + 3.2);
    CGPathCloseSubpath(cone);

    CGContextSaveGState(ctx);
    CGContextAddPath(ctx, cone);
    CGContextClip(ctx);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGFloat a0 = self.highBeam ? 0.85 : 0.66;
    CGFloat a1 = self.highBeam ? 0.40 : 0.26;
    CGFloat colors[] = {
      0.90, 0.99, 1.0, a0,
      0.28, 0.90, 1.0, a1,
      0.0,  0.72, 1.0, 0.0
    };
    CGFloat locs[] = {0.0, 0.50, 1.0};
    CGGradientRef grad = CGGradientCreateWithColorComponents(cs, colors, locs, 3);
    CGContextDrawLinearGradient(ctx, grad, lamp, CGPointMake(beamTipX, lamp.y + 5), 0);
    CGGradientRelease(grad);
    CGColorSpaceRelease(cs);
    CGContextRestoreGState(ctx);
    CGPathRelease(cone);

    // Subtle headlight lens glint matching housing contour
    [[UIColor colorWithRed:0.78 green:0.98 blue:1.0 alpha:(self.highBeam ? 0.85 : 0.65)] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(lamp.x - 5.5, lamp.y - 2.8, 11, 5.6) cornerRadius:2.8] fill];
    [[UIColor whiteColor] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(lamp.x - 3, lamp.y - 1.5, 6, 3) cornerRadius:1.5] fill];
  } else if (self.showTaillights) {
    // Parking / DRL subtle front marker glint when only tail/parking lights are on
    CGPoint lamp = CGPointMake(w * 0.056, h * 0.45);
    [[UIColor colorWithRed:0.75 green:0.96 blue:1.0 alpha:0.45] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(lamp.x - 4, lamp.y - 2, 8, 4) cornerRadius:2.0] fill];
  }

  // 2. Rear LED Taillight & Intense Ruby Brake Light + 3rd Spoiler Brake Strip
  if (self.showTaillights || self.showBrakeLights) {
    CGPoint tail = CGPointMake(w * 0.916, h * 0.39);
    CGFloat glowR = self.showBrakeLights ? 32.0 : 18.0;
    CGFloat glowA = self.showBrakeLights ? 0.92 : 0.48;
    CGColorSpaceRef tcs = CGColorSpaceCreateDeviceRGB();
    CGFloat tCols[] = { 1.0, 0.08, 0.14, glowA, 1.0, 0.04, 0.08, 0.0 };
    CGFloat tLocs[] = { 0.0, 1.0 };
    CGGradientRef tGrad = CGGradientCreateWithColorComponents(tcs, tCols, tLocs, 2);
    if (tGrad) {
      CGContextDrawRadialGradient(ctx, tGrad, tail, 1.5, tail, glowR, 0);
      CGGradientRelease(tGrad);
    }
    if (self.showBrakeLights) {
      // High-mount 3rd brake light glow on Prius rear spoiler!
      CGPoint third = CGPointMake(w * 0.875, h * 0.255);
      CGFloat sCols[] = { 1.0, 0.12, 0.18, 0.85, 1.0, 0.05, 0.10, 0.0 };
      CGGradientRef sGrad = CGGradientCreateWithColorComponents(tcs, sCols, tLocs, 2);
      if (sGrad) {
        CGContextDrawRadialGradient(ctx, sGrad, third, 1.0, third, 14.0, 0);
        CGGradientRelease(sGrad);
      }
      [[UIColor colorWithRed:1.0 green:0.22 blue:0.26 alpha:0.95] setFill];
      [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(third.x - 7, third.y - 1.8, 14, 3.6) cornerRadius:1.8] fill];
    }
    CGColorSpaceRelease(tcs);

    [[UIColor colorWithRed:1.0 green:0.12 blue:0.18 alpha:(self.showBrakeLights ? 0.96 : 0.62)] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(tail.x - 5.5, tail.y - 8, 10, 16) cornerRadius:4.0] fill];
    [[UIColor colorWithRed:1.0 green:(self.showBrakeLights ? 0.72 : 0.55) blue:(self.showBrakeLights ? 0.72 : 0.55) alpha:0.96] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(tail.x - 2.5, tail.y - 5, 5, 10) cornerRadius:2.2] fill];
  }
}
@end

@interface TRDEnergyFlowXRayView : UIView
@property (nonatomic, assign) CGFloat kmh;
@property (nonatomic, assign) CGFloat wheelAngle;
@property (nonatomic, assign) CGFloat flowPhase;
@property (nonatomic, assign) NSInteger engineRPM;
@property (nonatomic, assign) double hvCurrent;
@property (nonatomic, assign) double hvSOC;
@property (nonatomic, assign) BOOL isBraking;
@end

@implementation TRDEnergyFlowXRayView
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor clearColor];
    self.userInteractionEnabled = NO;
    self.clipsToBounds = NO;
    self.contentMode = UIViewContentModeRedraw;
    self.hvSOC = 60.0;
  }
  return self;
}
- (void)drawFlowSegmentFrom:(CGPoint)p1 to:(CGPoint)p2 color:(UIColor *)col active:(BOOL)active ctx:(CGContextRef)ctx {
  CGFloat dx = p2.x - p1.x, dy = p2.y - p1.y;
  CGFloat len = hypot(dx, dy);
  if (len < 6.0) return;
  CGFloat ux = dx / len, uy = dy / len;
  CGFloat px = -uy, py = ux;

  CGContextSetLineCap(ctx, kCGLineCapRound);
  if (active) {
    // Sleek OEM Toyota/Lexus fiber-optic conduit + 2 smooth gliding chevrons
    CGContextSetStrokeColorWithColor(ctx, [col colorWithAlphaComponent:0.22].CGColor);
    CGContextSetLineWidth(ctx, 4.6);
    CGContextMoveToPoint(ctx, p1.x, p1.y);
    CGContextAddLineToPoint(ctx, p2.x, p2.y);
    CGContextStrokePath(ctx);

    CGContextSetStrokeColorWithColor(ctx, [col colorWithAlphaComponent:0.86].CGColor);
    CGContextSetLineWidth(ctx, 1.8);
    CGContextMoveToPoint(ctx, p1.x, p1.y);
    CGContextAddLineToPoint(ctx, p2.x, p2.y);
    CGContextStrokePath(ctx);

    // Two smooth animated chevrons gliding from p1 -> p2 with soft edge fade
    CGFloat phase = self.flowPhase - floor(self.flowPhase);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    for (int i = 0; i < 2; i++) {
      CGFloat t = fmod(phase + i * 0.5, 1.0);
      CGFloat fade = sin(t * M_PI);
      if (fade < 0.12) continue;
      CGFloat cx = p1.x + dx * t;
      CGFloat cy = p1.y + dy * t;
      CGFloat head = 4.0, wing = 3.2;
      CGContextSetStrokeColorWithColor(ctx, [[UIColor whiteColor] colorWithAlphaComponent:0.92 * fade].CGColor);
      CGContextSetLineWidth(ctx, 1.7);
      CGContextMoveToPoint(ctx, cx - ux * head + px * wing, cy - uy * head + py * wing);
      CGContextAddLineToPoint(ctx, cx + ux * (head * 0.55), cy + uy * (head * 0.55));
      CGContextAddLineToPoint(ctx, cx - ux * head - px * wing, cy - uy * head - py * wing);
      CGContextStrokePath(ctx);
    }
  } else {
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.10].CGColor);
    CGContextSetLineWidth(ctx, 0.9);
    CGContextMoveToPoint(ctx, p1.x, p1.y);
    CGContextAddLineToPoint(ctx, p2.x, p2.y);
    CGContextStrokePath(ctx);
  }
}
- (void)drawSpinningRimAt:(CGPoint)c r:(CGFloat)r angle:(CGFloat)ang glow:(UIColor *)glow ctx:(CGContextRef)ctx {
  (void)c; (void)r; (void)ang; (void)glow; (void)ctx;
}
- (void)drawRect:(CGRect)rect {
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGFloat w = self.bounds.size.width;
  CGFloat h = self.bounds.size.height;
  if (w <= 0 || h <= 0) return;

  // Compute exact AspectFit rect of TRDRealPrius.png (1440x497) inside self.bounds
  CGFloat imgAspect = 1440.0 / 497.0;
  CGFloat boxAspect = w / h;
  CGRect imgR;
  if (boxAspect > imgAspect) {
    CGFloat fitH = h;
    CGFloat fitW = fitH * imgAspect;
    imgR = CGRectMake((w - fitW) * 0.5, 0, fitW, fitH);
  } else {
    CGFloat fitW = w;
    CGFloat fitH = fitW / imgAspect;
    imgR = CGRectMake(0, (h - fitH) * 0.5, fitW, fitH);
  }

  // Compact 2026 Liquid Glass Micro-Nodes (25% smaller, translucent glass domes, ZERO clutter over Prius)
  CGRect iceR = CGRectMake(imgR.origin.x + imgR.size.width * 0.145, imgR.origin.y + imgR.size.height * 0.355, 22, 22);
  CGPoint iceOut = CGPointMake(CGRectGetMaxX(iceR) + 2, CGRectGetMidY(iceR) + 1.0);

  CGRect pcuR = CGRectMake(imgR.origin.x + imgR.size.width * 0.450, imgR.origin.y + imgR.size.height * 0.535, 22, 22);
  CGPoint pcuLeft  = CGPointMake(CGRectGetMinX(pcuR) - 2, CGRectGetMidY(pcuR));
  CGPoint pcuRight = CGPointMake(CGRectGetMaxX(pcuR) + 2, CGRectGetMidY(pcuR));

  CGFloat batW = MAX(28.0, imgR.size.width * 0.098);
  CGFloat batH = 13.0;
  CGRect batR = CGRectMake(imgR.origin.x + imgR.size.width * 0.768, imgR.origin.y + imgR.size.height * 0.355, batW, batH);
  CGPoint batIn = CGPointMake(CGRectGetMinX(batR) - 2, CGRectGetMidY(batR) + 1.0);

  // Authentic Toyota THS-II Prius Gen 3 energy flow logic
  BOOL iceActive = (self.engineRPM > 100);
  BOOL regen = (self.kmh > 1.0 && (self.isBraking || (self.hvCurrent < -1.0 && self.engineRPM < 1350)));
  BOOL hvCharging = (self.hvCurrent < -0.6) || (iceActive && self.hvSOC > 0 && self.hvSOC < 42.0);
  BOOL hvDischarging = !regen && !hvCharging && ((self.hvCurrent > 0.8) || (!iceActive && self.kmh > 1.5));

  UIColor *iceCol = [UIColor colorWithRed:1.0 green:0.62 blue:0.14 alpha:1.0];
  UIColor *evCol  = [UIColor colorWithRed:0.14 green:0.88 blue:1.0 alpha:1.0];
  UIColor *chgCol = [UIColor colorWithRed:0.18 green:0.96 blue:0.52 alpha:1.0];
  UIColor *idleCol = [UIColor colorWithRed:0.55 green:0.64 blue:0.74 alpha:0.75];

  // 0. Subtle Real-Time Brake Tail Light Glow (activates when braking or strong regen, daytime & nighttime)
  if (self.isBraking || (self.hvCurrent < -12.0 && self.kmh > 2.0)) {
    CGPoint tailPt = CGPointMake(imgR.origin.x + imgR.size.width * 0.908, imgR.origin.y + imgR.size.height * 0.365);
    CGContextSaveGState(ctx);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    NSArray *bCols = @[(id)[UIColor colorWithRed:1.0 green:0.12 blue:0.16 alpha:0.75].CGColor,
                       (id)[UIColor colorWithRed:1.0 green:0.06 blue:0.10 alpha:0.0].CGColor];
    CGFloat bLocs[] = {0.0, 1.0};
    CGGradientRef bg = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)bCols, bLocs);
    CGContextDrawRadialGradient(ctx, bg, tailPt, 1.5, tailPt, 16.0, 0);
    CGGradientRelease(bg);
    CGColorSpaceRelease(cs);
    [[UIColor colorWithRed:1.0 green:0.22 blue:0.25 alpha:0.95] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(tailPt.x - 3.5, tailPt.y - 5.5, 7.0, 11.0) cornerRadius:2.5] fill];
    CGContextRestoreGState(ctx);
  }

  // 1. Clean Animated Fiber-Optic Conduits (Engine <-> Motor/PCU <-> HV Battery)
  [self drawFlowSegmentFrom:iceOut to:pcuLeft color:iceCol active:iceActive ctx:ctx];
  if (regen || hvCharging) {
    [self drawFlowSegmentFrom:pcuRight to:batIn color:chgCol active:YES ctx:ctx];
  } else if (hvDischarging) {
    [self drawFlowSegmentFrom:batIn to:pcuRight color:evCol active:YES ctx:ctx];
  } else {
    [self drawFlowSegmentFrom:pcuRight to:batIn color:evCol active:NO ctx:ctx];
  }

  // Helper block for 2026 Liquid Glass Micro-Lens fill + specular dome + luminous rim
  CGColorSpaceRef glassCS = CGColorSpaceCreateDeviceRGB();
  void (^drawGlassLens)(UIBezierPath *, CGRect, UIColor *, BOOL) = ^(UIBezierPath *path, CGRect r, UIColor *tint, BOOL glowing) {
    CGFloat tr = 0.7, tg = 0.8, tb = 0.9, ta = 1.0;
    [tint getRed:&tr green:&tg blue:&tb alpha:&ta];
    CGContextSaveGState(ctx);
    if (glowing) {
      CGContextSetShadowWithColor(ctx, CGSizeZero, 5.5, [tint colorWithAlphaComponent:0.65].CGColor);
    }
    [[UIColor colorWithRed:0.04 green:0.06 blue:0.10 alpha:0.78] setFill];
    [path fill];
    CGContextRestoreGState(ctx);

    CGContextSaveGState(ctx);
    [path addClip];
    CGFloat cols[] = { tr, tg, tb, glowing ? 0.34 : 0.14, tr * 0.3, tg * 0.3, tb * 0.3, 0.08 };
    CGFloat locs[] = { 0.0, 1.0 };
    CGGradientRef g = CGGradientCreateWithColorComponents(glassCS, cols, locs, 2);
    if (g) {
      CGContextDrawLinearGradient(ctx, g, CGPointMake(r.origin.x, r.origin.y), CGPointMake(CGRectGetMaxX(r), CGRectGetMaxY(r)), 0);
      CGGradientRelease(g);
    }
    // Curved top specular glass highlight
    UIBezierPath *sheen = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(r.origin.x - r.size.width * 0.15, r.origin.y - r.size.height * 0.35, r.size.width * 1.3, r.size.height * 0.78)];
    [[UIColor colorWithWhite:1.0 alpha:glowing ? 0.24 : 0.16] setFill];
    [sheen fill];
    CGContextRestoreGState(ctx);

    [[tint colorWithAlphaComponent:glowing ? 0.82 : 0.36] setStroke];
    path.lineWidth = 0.85;
    [path stroke];
  };

  // 2. Engine Core (ICE) — 2026 Liquid Glass Orb with minimalist vector engine glyph
  UIColor *iceTint = iceActive ? iceCol : [UIColor colorWithWhite:0.78 alpha:1.0];
  UIBezierPath *iceOrb = [UIBezierPath bezierPathWithOvalInRect:iceR];
  drawGlassLens(iceOrb, iceR, iceTint, iceActive);
  CGFloat ix = CGRectGetMidX(iceR), iy = CGRectGetMidY(iceR);
  UIBezierPath *engGlyph = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(ix - 5.2, iy - 2.6, 10.4, 6.2) cornerRadius:1.6];
  [[iceTint colorWithAlphaComponent:iceActive ? 0.98 : 0.62] setStroke];
  engGlyph.lineWidth = 1.15;
  [engGlyph stroke];
  CGContextSetStrokeColorWithColor(ctx, [iceTint colorWithAlphaComponent:iceActive ? 0.98 : 0.62].CGColor);
  CGContextSetLineWidth(ctx, 1.2);
  CGContextMoveToPoint(ctx, ix - 3.0, iy - 4.4);
  CGContextAddLineToPoint(ctx, ix + 3.0, iy - 4.4);
  CGContextMoveToPoint(ctx, ix, iy - 4.4);
  CGContextAddLineToPoint(ctx, ix, iy - 2.6);
  CGContextStrokePath(ctx);

  // 3. Electric Motor / PCU / Charger Node (MG2) — 2026 Liquid Glass Orb with glowing lightning bolt
  BOOL pcuActive = (regen || hvCharging || hvDischarging);
  UIColor *pcuCol = regen ? chgCol : (hvCharging ? chgCol : (hvDischarging ? evCol : (iceActive ? iceCol : [UIColor colorWithWhite:0.80 alpha:1.0])));
  UIBezierPath *pcuOrb = [UIBezierPath bezierPathWithOvalInRect:pcuR];
  drawGlassLens(pcuOrb, pcuR, pcuCol, pcuActive);
  CGFloat mx = CGRectGetMidX(pcuR), my = CGRectGetMidY(pcuR);
  CGContextSetFillColorWithColor(ctx, [pcuCol colorWithAlphaComponent:pcuActive ? 1.0 : 0.72].CGColor);
  CGContextMoveToPoint(ctx, mx + 1.0, my - 5.0);
  CGContextAddLineToPoint(ctx, mx - 3.4, my + 0.5);
  CGContextAddLineToPoint(ctx, mx - 0.3, my + 0.5);
  CGContextAddLineToPoint(ctx, mx - 1.2, my + 5.0);
  CGContextAddLineToPoint(ctx, mx + 3.4, my - 0.5);
  CGContextAddLineToPoint(ctx, mx + 0.3, my - 0.5);
  CGContextClosePath(ctx);
  CGContextFillPath(ctx);

  // 4. HV Traction Battery — Sleek 2026 Liquid Glass Capsule with 5 luminous SOC micro-cells
  // Map Prius Gen 3 usable NiMH window (Raw OBD 40%..75% -> Dashboard 0%..100% matching 8-bar gauge!)
  BOOL hasLiveSOC = (self.hvSOC > 0.5);
  double usableSOC = hasLiveSOC ? MAX(0.0, MIN(100.0, ((self.hvSOC - 40.0) / 35.0) * 100.0)) : 60.0;
  UIColor *batCol = (hasLiveSOC && usableSOC < 22.0)
    ? [UIColor colorWithRed:1.0 green:0.62 blue:0.14 alpha:0.95]
    : ((regen || hvCharging) ? chgCol : evCol);
  BOOL batGlowing = (regen || hvCharging || hvDischarging);
  UIBezierPath *term = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(CGRectGetMaxX(batR) - 0.3, CGRectGetMidY(batR) - 2.4, 2.2, 4.8) cornerRadius:0.9];
  [[batCol colorWithAlphaComponent:batGlowing ? 0.85 : 0.45] setFill];
  [term fill];
  UIBezierPath *batBox = [UIBezierPath bezierPathWithRoundedRect:batR cornerRadius:4.2];
  drawGlassLens(batBox, batR, batCol, batGlowing);
  NSInteger bars = 5;
  NSInteger lit = (NSInteger)ceil(MAX(15.0, MIN(100.0, usableSOC)) / (100.0 / bars));
  CGFloat bw = (batR.size.width - 6.0) / bars;
  for (NSInteger b = 0; b < bars; b++) {
    CGRect cell = CGRectMake(batR.origin.x + 3.0 + b * bw + 0.6, batR.origin.y + 3.0, MAX(1.8, bw - 1.2), batR.size.height - 6.0);
    [(b < lit ? [batCol colorWithAlphaComponent:batGlowing ? 0.96 : 0.74] : [UIColor colorWithWhite:1.0 alpha:0.14]) setFill];
    [[UIBezierPath bezierPathWithRoundedRect:cell cornerRadius:1.0] fill];
  }
  // Crisp micro SOC % readout cleanly ABOVE the rear battery capsule (clear of rear wheel & roofline)
  NSString *socPctTxt = hasLiveSOC ? [NSString stringWithFormat:@"%.0f%%", usableSOC] : @"--%";
  NSDictionary *socAttrs = @{
    NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:8.5 weight:UIFontWeightBold],
    NSForegroundColorAttributeName: [batCol colorWithAlphaComponent:0.95]
  };
  CGSize socSz = [socPctTxt sizeWithAttributes:socAttrs];
  CGRect socPill = CGRectMake(CGRectGetMidX(batR) - (socSz.width + 6.0) * 0.5, CGRectGetMinY(batR) - (socSz.height + 1.5) - 2.5, socSz.width + 6.0, socSz.height + 1.5);
  [[UIColor colorWithRed:0.03 green:0.05 blue:0.08 alpha:0.78] setFill];
  [[UIBezierPath bezierPathWithRoundedRect:socPill cornerRadius:3.5] fill];
  [socPctTxt drawAtPoint:CGPointMake(socPill.origin.x + 3.0, socPill.origin.y + 0.5) withAttributes:socAttrs];
  CGColorSpaceRelease(glassCS);
  // SOC is displayed cleanly in the HV SOC card; omit tiny roofline overlay that clips the Prius silhouette.

  // 5. Ultra-clean single-line hybrid state pill in empty space ABOVE roofline (never covers car)
  NSString *modeText = @"READY • IDLE";
  UIColor *modeCol = idleCol;
  if (regen) {
    modeText = @"REGEN CHARGE";
    modeCol = chgCol;
  } else if (iceActive && hvDischarging) {
    modeText = @"HYBRID POWER";
    modeCol = iceCol;
  } else if (iceActive && hvCharging) {
    modeText = @"ENGINE + CHARGE";
    modeCol = chgCol;
  } else if (iceActive) {
    modeText = @"ENGINE DRIVE";
    modeCol = iceCol;
  } else if (hvDischarging) {
    modeText = @"EV ELECTRIC";
    modeCol = evCol;
  }
  NSDictionary *mAttrs = @{NSFontAttributeName:[UIFont systemFontOfSize:10.5 weight:UIFontWeightBold],
                           NSForegroundColorAttributeName:[modeCol colorWithAlphaComponent:0.98]};
  CGSize ms = [modeText sizeWithAttributes:mAttrs];
  CGFloat pillW = ms.width + 25.5;
  CGFloat pillH = 20.0;
  CGFloat pillY = MAX(6.0, (imgR.origin.y - pillH) * 0.42);
  if (pillY + pillH < imgR.origin.y + 4.0) {
    CGRect pRect = CGRectMake((w - pillW) * 0.5, pillY, pillW, pillH);
    [[UIColor colorWithRed:0.03 green:0.06 blue:0.10 alpha:0.84] setFill];
    UIBezierPath *mp = [UIBezierPath bezierPathWithRoundedRect:pRect cornerRadius:pillH * 0.5];
    [mp fill];
    [[modeCol colorWithAlphaComponent:0.55] setStroke];
    mp.lineWidth = 1.0;
    [mp stroke];
    [modeCol setFill];
    CGContextFillEllipseInRect(ctx, CGRectMake(pRect.origin.x + 8.0, CGRectGetMidY(pRect) - 3.0, 6.0, 6.0));
    [modeText drawAtPoint:CGPointMake(pRect.origin.x + 17.5, CGRectGetMidY(pRect) - ms.height * 0.5) withAttributes:mAttrs];
  }
}
@end

@interface DrivePrius:UIView
@property UIImageView *body;
@property UIImageView *frontRimView,*rearRimView;
@property TRDCarLightBeamsView *lightBeams;
@property TRDEnergyFlowXRayView *xrayOverlay;
@property PriusWheel *front,*rear;
@property NSTimer *wheelTimer;
@property CGFloat kmh,angle;
@property CFTimeInterval lastTick;
@property NSUInteger flowTickCount;
-(void)setSpeed:(CGFloat)speed;
-(void)updateEnergyWithSpeed:(CGFloat)speed engineRPM:(NSInteger)rpm hvCurrent:(double)hvCurrent hvSOC:(double)hvSOC isBraking:(BOOL)isBraking dt:(NSTimeInterval)dt;
-(void)stop;
@end
@implementation DrivePrius
static UIImage *TRDCropRealWheelFromPrius(UIImage *carImg, CGFloat normX, CGFloat normY, CGFloat normR) {
  if (!carImg || !carImg.CGImage) return nil;
  CGImageRef cg = carImg.CGImage;
  CGFloat iw = (CGFloat)CGImageGetWidth(cg);
  CGFloat ih = (CGFloat)CGImageGetHeight(cg);
  CGFloat cx = normX * iw;
  CGFloat cy = normY * ih;
  CGFloat r = normR * ih;
  CGRect crop = CGRectMake(MAX(0, cx - r), MAX(0, cy - r), r * 2.0, r * 2.0);
  CGImageRef sub = CGImageCreateWithImageInRect(cg, crop);
  if (!sub) return nil;
  UIImage *out = [UIImage imageWithCGImage:sub scale:carImg.scale orientation:UIImageOrientationUp];
  CGImageRelease(sub);
  return out;
}
-(instancetype)init{
  if((self=[super init])){
    self.userInteractionEnabled=NO;
    self.clipsToBounds=NO;
    UIImage *carImg=[UIImage imageNamed:@"TRDRealPrius.png"];
    self.body=[[UIImageView alloc]initWithImage:carImg];
    self.body.contentMode=UIViewContentModeScaleAspectFit;
    self.body.alpha=0.86;
    [self addSubview:self.body];
    // Crop the exact real gunmetal TRD alloy wheels directly from TRDRealPrius.png (measured red TRD cap centers)
    self.frontRimView=[[UIImageView alloc]initWithImage:TRDCropRealWheelFromPrius(carImg, 0.1683, 0.7559, 0.173)];
    self.frontRimView.contentMode=UIViewContentModeScaleAspectFill;
    self.frontRimView.clipsToBounds=YES;
    [self.body addSubview:self.frontRimView];
    self.rearRimView=[[UIImageView alloc]initWithImage:TRDCropRealWheelFromPrius(carImg, 0.7937, 0.7554, 0.173)];
    self.rearRimView.contentMode=UIViewContentModeScaleAspectFill;
    self.rearRimView.clipsToBounds=YES;
    [self.body addSubview:self.rearRimView];
    self.xrayOverlay=[[TRDEnergyFlowXRayView alloc]initWithFrame:CGRectZero];
    self.xrayOverlay.layer.drawsAsynchronously=YES;
    [self addSubview:self.xrayOverlay];
    self.lightBeams=[[TRDCarLightBeamsView alloc]initWithFrame:CGRectZero];
    self.lightBeams.layer.drawsAsynchronously=YES;
    self.lightBeams.hidden=YES;
    [self addSubview:self.lightBeams];
  }
  return self;
}
-(void)layoutSubviews{
  [super layoutSubviews];
  self.body.frame=self.bounds;
  self.xrayOverlay.frame=self.bounds;
  self.lightBeams.frame=self.bounds;
  CGFloat w=self.bounds.size.width, h=self.bounds.size.height;
  if(w>4 && h>4){
    CGFloat imgAspect=1440.0/497.0;
    CGRect imgR=((w/h)>imgAspect)
      ? CGRectMake((w-h*imgAspect)*0.5, 0, h*imgAspect, h)
      : CGRectMake(0, (h-w/imgAspect)*0.5, w, w/imgAspect);
    CGFloat rimDia=imgR.size.height*(0.173*2.0);
    self.frontRimView.transform=CGAffineTransformIdentity;
    self.frontRimView.frame=CGRectMake(imgR.origin.x+imgR.size.width*0.1683-rimDia*0.5, imgR.origin.y+imgR.size.height*0.7559-rimDia*0.5, rimDia, rimDia);
    self.frontRimView.layer.cornerRadius=rimDia*0.5;
    self.frontRimView.transform=CGAffineTransformMakeRotation(-self.angle);
    self.rearRimView.transform=CGAffineTransformIdentity;
    self.rearRimView.frame=CGRectMake(imgR.origin.x+imgR.size.width*0.7937-rimDia*0.5, imgR.origin.y+imgR.size.height*0.7554-rimDia*0.5, rimDia, rimDia);
    self.rearRimView.layer.cornerRadius=rimDia*0.5;
    self.rearRimView.transform=CGAffineTransformMakeRotation(-self.angle);
  }
  [self.lightBeams setNeedsDisplay];
  [self.xrayOverlay setNeedsDisplay];
}
-(void)setSpeed:(CGFloat)speed{
 self.kmh=MAX(0,speed);
 self.xrayOverlay.kmh=self.kmh;
 BOOL visible=(!self.hidden && self.window!=nil && (!self.superview || !self.superview.hidden));
 BOOL ecoThrottle=[[NSUserDefaults standardUserDefaults] boolForKey:@"TRDA7EcoPowerSave"];
 if(!ecoThrottle && [[NSProcessInfo processInfo] respondsToSelector:@selector(thermalState)]){
  ecoThrottle=([[NSProcessInfo processInfo] thermalState] >= NSProcessInfoThermalStateFair);
 }
 NSTimeInterval targetInterval=ecoThrottle?0.125:0.067; // 8 FPS in Eco/Warm mode, 15 FPS normal (cuts A7 GPU load ~35%)
 if(self.kmh>1.0&&!self.wheelTimer&&visible&&[UIApplication sharedApplication].applicationState==UIApplicationStateActive){
  self.lastTick=CACurrentMediaTime();
  self.wheelTimer=[NSTimer scheduledTimerWithTimeInterval:targetInterval target:self selector:@selector(spin) userInfo:nil repeats:YES];
  self.wheelTimer.tolerance=0.016;
 }else if((self.kmh<=1.0||!visible)&&self.wheelTimer){
  [self.wheelTimer invalidate];
  self.wheelTimer=nil;
 }
}
-(void)updateEnergyWithSpeed:(CGFloat)speed engineRPM:(NSInteger)rpm hvCurrent:(double)hvCurrent hvSOC:(double)hvSOC isBraking:(BOOL)isBraking dt:(NSTimeInterval)dt{
 [self setSpeed:speed];
 self.xrayOverlay.engineRPM=rpm;
 self.xrayOverlay.hvCurrent=hvCurrent;
 self.xrayOverlay.hvSOC=hvSOC;
 self.xrayOverlay.isBraking=isBraking;
 if(self.kmh<=1.0 && (rpm>100 || fabs(hvCurrent)>0.8)){
  double step = MAX(0.05, MIN(0.40, dt)) * 0.72;
  self.xrayOverlay.flowPhase = fmod(self.xrayOverlay.flowPhase + step, 1.0);
  [self.xrayOverlay setNeedsDisplay];
 }else if(self.kmh>1.0){
  [self.xrayOverlay setNeedsDisplay];
 }else{
  // Parked & idle: only redraw X-ray overlay when telemetry actually changes to save A7 CPU/heat
  static NSInteger sLastIdleRpm=-1, sLastIdleSoc10=-1;
  static BOOL sLastIdleBrake=NO;
  NSInteger soc10=(NSInteger)llround(hvSOC*10.0);
  if(rpm!=sLastIdleRpm || soc10!=sLastIdleSoc10 || isBraking!=sLastIdleBrake){
   sLastIdleRpm=rpm; sLastIdleSoc10=soc10; sLastIdleBrake=isBraking;
   [self.xrayOverlay setNeedsDisplay];
  }
 }
}
-(void)startRotation{}
-(void)spin{
 if(self.hidden||!self.window||(self.superview&&self.superview.hidden)||[UIApplication sharedApplication].applicationState!=UIApplicationStateActive){[self stop];return;}
 CFTimeInterval now=CACurrentMediaTime();
 double dt=MAX(0.016,MIN(0.20,now-self.lastTick));
 self.lastTick=now;
 if(self.kmh>1.0){
  // Realistic forward wheel angular velocity (Prius 17" wheel radius ~0.315m: v(m/s)/r = kmh * 0.88 rad/s)
  self.angle=fmod(self.angle+(self.kmh*0.32*dt),M_PI*2.0);
  CGAffineTransform rot=CGAffineTransformMakeRotation(-self.angle);
  self.frontRimView.transform=rot;
  self.rearRimView.transform=rot;
  self.flowTickCount++;
  if((self.flowTickCount % 2) == 0){
   self.xrayOverlay.flowPhase = fmod(self.xrayOverlay.flowPhase + (dt * 2.0 * 0.72), 1.0);
   [self.xrayOverlay setNeedsDisplay];
  }
 }
}
-(void)stop{self.kmh=0;self.xrayOverlay.kmh=0;[self.wheelTimer invalidate];self.wheelTimer=nil;[self.xrayOverlay setNeedsDisplay];}
@end
@interface TRDHybridEcoBar:UIView
@property UILabel *evPowerLabel;
@property UILabel *evPowerRangeLabel;
@property UIView *track;
@property UIView *fillBar;
@property UIView *zeroTick;
@property UIView *pwrTick;
@property double throttleRatio;
-(void)updateWithSpeed:(double)speed isBraking:(BOOL)isBraking isAccelerating:(BOOL)isAccel;
-(void)updateWithOBDPowerKW:(double)kw hasOBD:(BOOL)hasOBD engineRPM:(NSInteger)rpm speed:(double)speed isBraking:(BOOL)isBraking isAccelerating:(BOOL)isAccel;
@end

@implementation TRDHybridEcoBar
-(instancetype)init{
  if((self=[super init])){
    self.backgroundColor=[UIColor clearColor];
    self.evPowerLabel=[[UILabel alloc]init];
    self.evPowerLabel.font=[UIFont boldSystemFontOfSize:12.5];
    self.evPowerLabel.adjustsFontSizeToFitWidth=YES;
    self.evPowerLabel.minimumScaleFactor=0.85;
    self.evPowerLabel.textColor=[UIColor colorWithRed:0.0 green:0.92 blue:0.50 alpha:1];
    self.evPowerLabel.text=@"⚡ EV READY: +0.0 kW";
    [self addSubview:self.evPowerLabel];
    
    self.evPowerRangeLabel=[[UILabel alloc]init];
    self.evPowerRangeLabel.font=[UIFont boldSystemFontOfSize:11.5];
    self.evPowerRangeLabel.adjustsFontSizeToFitWidth=YES;
    self.evPowerRangeLabel.minimumScaleFactor=0.85;
    self.evPowerRangeLabel.textAlignment=NSTextAlignmentRight;
    self.evPowerRangeLabel.textColor=[UIColor colorWithWhite:0.92 alpha:1];
    self.evPowerRangeLabel.text=@"CHG | ECO | PWR";
    [self addSubview:self.evPowerRangeLabel];
    
    self.track=[[UIView alloc]init];
    self.track.backgroundColor=[UIColor colorWithWhite:0.12 alpha:1];
    self.track.layer.cornerRadius=3.5;
    self.track.clipsToBounds=YES;
    [self addSubview:self.track];
    
    self.fillBar=[[UIView alloc]init];
    self.fillBar.backgroundColor=[UIColor colorWithRed:0.0 green:0.88 blue:0.45 alpha:1];
    self.fillBar.layer.cornerRadius=3.0;
    [self.track addSubview:self.fillBar];

    // Authentic Prius HSI zone ticks: 0-line (CHG|ECO at 28%) and PWR threshold (ECO|PWR at 72%)
    self.zeroTick=[[UIView alloc]init];
    self.zeroTick.backgroundColor=[UIColor colorWithWhite:1.0 alpha:0.65];
    [self.track addSubview:self.zeroTick];

    self.pwrTick=[[UIView alloc]init];
    self.pwrTick.backgroundColor=[UIColor colorWithRed:1.0 green:0.42 blue:0.38 alpha:0.50];
    [self.track addSubview:self.pwrTick];
  }
  return self;
}
-(void)layoutSubviews{
  [super layoutSubviews];
  CGFloat w=self.bounds.size.width;
  self.evPowerLabel.frame=CGRectMake(0,0,w-105,16);
  self.evPowerRangeLabel.frame=CGRectMake(w-100,0,100,16);
  self.track.frame=CGRectMake(0,18,w,7);
  CGFloat zeroX=w*0.28;
  CGFloat pwrX=w*0.72;
  self.zeroTick.frame=CGRectMake(zeroX-0.75, 0, 1.5, 7);
  self.pwrTick.frame=CGRectMake(pwrX-0.5, 0, 1.0, 7);
  if(self.throttleRatio < -0.01){
    // Authentic Prius CHG: bar grows LEFTWARD from the 0-line (zeroX)
    CGFloat mag=MIN(1.0, fabs(self.throttleRatio));
    CGFloat barW=MAX(4.0, mag*zeroX);
    self.fillBar.frame=CGRectMake(MAX(0, zeroX-barW), 0, barW, 7);
  }else if(self.throttleRatio > 0.01){
    // Authentic Prius ECO (0..0.60 -> zeroX..pwrX) & PWR (0.60..1.0 -> pwrX..w) growing RIGHTWARD from zeroX
    CGFloat r=MIN(1.0, self.throttleRatio);
    CGFloat barW;
    if(r <= 0.60){
      barW=(r/0.60)*(pwrX-zeroX);
    }else{
      barW=(pwrX-zeroX)+((r-0.60)/0.40)*(w-pwrX);
    }
    barW=MAX(4.0, MIN(w-zeroX, barW));
    self.fillBar.frame=CGRectMake(zeroX, 0, barW, 7);
  }else{
    // Idle / EV READY: crisp neutral marker right at the 0-line
    self.fillBar.frame=CGRectMake(zeroX-2.0, 0, 4.0, 7);
  }
}
-(void)updateWithSpeed:(double)speed isBraking:(BOOL)isBraking isAccelerating:(BOOL)isAccel{
  [self updateWithOBDPowerKW:0.0 hasOBD:NO engineRPM:0 speed:speed isBraking:isBraking isAccelerating:isAccel];
}
-(void)updateWithOBDPowerKW:(double)kw hasOBD:(BOOL)hasOBD engineRPM:(NSInteger)rpm speed:(double)speed isBraking:(BOOL)isBraking isAccelerating:(BOOL)isAccel{
  if(hasOBD){
    double engineKW = (rpm > 950) ? ((rpm - 950) / 85.0) : 0.0;
    double totalDemandKW = MAX(0.0, kw) + engineKW;
    BOOL activePWR = (totalDemandKW > 17.5 || rpm > 2150 || kw > 14.0 || (isAccel && rpm > 1600));
    BOOL iceCharging = !activePWR && (rpm > 400 && kw < -0.6 && speed < 8.0);
    BOOL activeRegen = !activePWR && !iceCharging && ((isBraking && speed > 1.0) || (kw < -0.6 && speed > 1.0 && rpm < 1500));
    if(iceCharging){
      double chgKW = fabs(kw);
      self.throttleRatio = -MAX(0.14, MIN(0.95, chgKW / 18.0));
      self.evPowerLabel.text=[NSString stringWithFormat:@"⚡ ICE CHG: -%.1f kW", chgKW];
      self.evPowerLabel.textColor=[UIColor colorWithRed:0.20 green:0.88 blue:1.0 alpha:1];
      self.fillBar.backgroundColor=[UIColor colorWithRed:0.20 green:0.88 blue:1.0 alpha:1];
    }else if(activeRegen){
      double regenKW = (kw < -0.4) ? fabs(kw) : 4.5;
      self.throttleRatio = -MAX(0.15, MIN(1.0, regenKW / 22.0));
      self.evPowerLabel.text=[NSString stringWithFormat:@"⚡ CHG REGEN: -%.1f kW", regenKW];
      self.evPowerLabel.textColor=[UIColor colorWithRed:0.0 green:0.85 blue:1.0 alpha:1];
      self.fillBar.backgroundColor=[UIColor colorWithRed:0.0 green:0.85 blue:1.0 alpha:1];
    }else if(activePWR){
      double pwrKW = MAX(totalDemandKW, 18.0);
      self.throttleRatio = MIN(1.0, MAX(0.62, 0.60 + ((pwrKW - 17.5) / 28.0) * 0.40));
      self.evPowerLabel.text=[NSString stringWithFormat:@"🔥 PWR: +%.1f kW%@", pwrKW, rpm>0?[NSString stringWithFormat:@" (%ld RPM)",(long)rpm]:@""];
      self.evPowerLabel.textColor=[UIColor colorWithRed:1.0 green:0.32 blue:0.32 alpha:1];
      self.fillBar.backgroundColor=[UIColor colorWithRed:1.0 green:0.26 blue:0.26 alpha:1];
    }else if(speed <= 0.8 && fabs(kw) < 0.8 && rpm < 100){
      self.throttleRatio = 0.0;
      self.evPowerLabel.text=@"⚡ EV READY: +0.0 kW";
      self.evPowerLabel.textColor=[UIColor colorWithRed:0.0 green:0.88 blue:0.45 alpha:1];
      self.fillBar.backgroundColor=[UIColor colorWithRed:0.0 green:0.88 blue:0.45 alpha:1];
    }else{
      self.throttleRatio = MAX(0.05, MIN(0.59, (totalDemandKW / 17.5) * 0.59));
      self.evPowerLabel.text=[NSString stringWithFormat:@"🍃 ECO %@: +%.1f kW", (rpm<100?@"EV":@"HV"), MAX(0.0, totalDemandKW)];
      self.evPowerLabel.textColor=[UIColor colorWithRed:0.0 green:0.90 blue:0.48 alpha:1];
      self.fillBar.backgroundColor=[UIColor colorWithRed:0.0 green:0.90 blue:0.48 alpha:1];
    }
  }else if(isBraking && speed > 1.0){
    self.throttleRatio = -0.55;
    self.evPowerLabel.text=@"⚡ CHG REGEN: -12.0 kW";
    self.evPowerLabel.textColor=[UIColor colorWithRed:0.0 green:0.85 blue:1.0 alpha:1];
    self.fillBar.backgroundColor=[UIColor colorWithRed:0.0 green:0.85 blue:1.0 alpha:1];
  }else if(speed<=0.8){
    self.throttleRatio = 0.0;
    self.evPowerLabel.text=@"⚡ EV READY: +0.0 kW";
    self.evPowerLabel.textColor=[UIColor colorWithRed:0.0 green:0.88 blue:0.45 alpha:1];
    self.fillBar.backgroundColor=[UIColor colorWithRed:0.0 green:0.88 blue:0.45 alpha:1];
  }else if(isAccel || speed>115.0){
    self.throttleRatio = 0.78;
    self.evPowerLabel.text=[NSString stringWithFormat:@"🔥 PWR BOOST: +%.1f kW", 18.0+speed*0.18];
    self.evPowerLabel.textColor=[UIColor colorWithRed:1.0 green:0.32 blue:0.32 alpha:1];
    self.fillBar.backgroundColor=[UIColor colorWithRed:1.0 green:0.26 blue:0.26 alpha:1];
  }else{
    self.throttleRatio = MAX(0.08, MIN(0.56, (speed / 110.0) * 0.56));
    self.evPowerLabel.text=[NSString stringWithFormat:@"🍃 ECO EV: +%.1f kW", 1.5+speed*0.11];
    self.evPowerLabel.textColor=[UIColor colorWithRed:0.0 green:0.90 blue:0.48 alpha:1];
    self.fillBar.backgroundColor=[UIColor colorWithRed:0.0 green:0.90 blue:0.48 alpha:1];
  }
  [UIView animateWithDuration:0.2 animations:^{
    [self layoutSubviews];
  }];
}
@end

@interface TRDFuelBarView : UIView
@property (nonatomic, assign) double fuelLiters;
@end
@implementation TRDFuelBarView
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.opaque = NO;
    self.backgroundColor = [UIColor clearColor];
    self.userInteractionEnabled = NO;
    self.fuelLiters = 22.5;
  }
  return self;
}
- (void)drawRect:(CGRect)rect {
  CGFloat w = rect.size.width, h = rect.size.height;
  if (w < 40 || h < 14) return;
  double pct = MAX(0.0, MIN(1.0, self.fuelLiters / 45.0));
  BOOL critical = (self.fuelLiters > 0.05 && self.fuelLiters <= 7.0);
  BOOL warn = (!critical && self.fuelLiters > 0.05 && self.fuelLiters <= 12.5);
  NSInteger litBars = (self.fuelLiters > 0.2) ? MAX(1, MIN(10, (NSInteger)llround(pct * 10.0))) : 0;
  UIColor *col = critical ? [UIColor colorWithRed:1.0 green:0.26 blue:0.26 alpha:1.0]
               : (warn ? [UIColor colorWithRed:1.0 green:0.74 blue:0.18 alpha:1.0]
                       : [UIColor colorWithRed:0.24 green:0.92 blue:0.98 alpha:1.0]);

  NSString *leftTxt = critical ? @"LOW" : @"FUEL";
  UIFont *lblF = [UIFont boldSystemFontOfSize:11.0];
  UIFont *efF = [UIFont boldSystemFontOfSize:11.5];
  [leftTxt drawInRect:CGRectMake(10, (h - 14) * 0.5, 36, 14)
       withAttributes:@{NSFontAttributeName:lblF,
                        NSForegroundColorAttributeName:(critical ? col : [UIColor colorWithWhite:0.78 alpha:1.0])}];
  [@"E" drawInRect:CGRectMake(48, (h - 14) * 0.5, 12, 14)
    withAttributes:@{NSFontAttributeName:efF,
                     NSForegroundColorAttributeName:(critical ? col : [UIColor colorWithWhite:0.75 alpha:1.0])}];

  NSString *pctTxt = [NSString stringWithFormat:@"%.0f%%", pct * 100.0];
  NSMutableParagraphStyle *rPs = [[NSMutableParagraphStyle alloc] init];
  rPs.alignment = NSTextAlignmentRight;
  [pctTxt drawInRect:CGRectMake(w - 46, (h - 14) * 0.5, 36, 14)
      withAttributes:@{NSFontAttributeName:[UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightBold],
                       NSForegroundColorAttributeName:col,
                       NSParagraphStyleAttributeName:rPs}];
  [@"F" drawInRect:CGRectMake(w - 59, (h - 14) * 0.5, 12, 14)
    withAttributes:@{NSFontAttributeName:efF,
                     NSForegroundColorAttributeName:[UIColor colorWithWhite:0.88 alpha:1.0]}];

  CGFloat barsX = 63.0;
  CGFloat barsW = MAX(40.0, (w - 64.0) - barsX);
  CGFloat gap = 4.0;
  CGFloat segW = (barsW - gap * 9.0) / 10.0;
  CGFloat segH = 10.0;
  CGFloat segY = (h - segH) * 0.5;
  for (NSInteger b = 0; b < 10; b++) {
    CGRect sr = CGRectMake(barsX + b * (segW + gap), segY, segW, segH);
    UIBezierPath *sp = [UIBezierPath bezierPathWithRoundedRect:sr cornerRadius:2.6];
    if (b < litBars) {
      [col setFill];
      [sp fill];
    } else {
      [[UIColor colorWithWhite:1.0 alpha:0.12] setFill];
      [sp fill];
    }
  }
  CGFloat midX = barsX + 5.0 * (segW + gap) - gap * 0.5;
  [[UIColor colorWithWhite:1.0 alpha:0.60] setFill];
  UIRectFill(CGRectMake(midX - 0.6, segY - 3.0, 1.2, segH + 6.0));
}
@end


// ============================================================================
// PRIUS TRD MASTERPIECE UI COMPONENTS (Pure CoreGraphics / iOS 9.3.6 Compatible)
// ============================================================================

@interface TRDAnalogSpeedoDial : UIView
@property (nonatomic, assign) BOOL driveStyle;
@property (nonatomic, assign) CGFloat speed;
@property (nonatomic, assign) CGFloat powerRatio;
@property (nonatomic, assign) CGFloat fuelRatio;
@property (nonatomic, assign) BOOL hasFuel;
@property (nonatomic, assign) BOOL evActive;
@property (nonatomic, assign) BOOL turnLeftOn;
@property (nonatomic, assign) BOOL turnRightOn;
@property (nonatomic, assign) BOOL hazardOn;
@property (nonatomic, assign) BOOL turnBlinkPhase;
@property (nonatomic, copy) NSString *gear;
@property (nonatomic, strong) UILabel *speedLabel;
@property (nonatomic, strong) UIView *gearBadge;
@property (nonatomic, strong) UILabel *unitLabel;
@property (nonatomic, strong) UIButton *speedLimitBadge;
@end

@implementation TRDAnalogSpeedoDial
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor clearColor];
    self.userInteractionEnabled = YES;
    self.clipsToBounds = NO;
    self.contentMode = UIViewContentModeRedraw;
    self.powerRatio = -0.46;
    self.fuelRatio = 0.55;
    self.evActive = YES;
    
    self.speedLabel = [[UILabel alloc] init];
    self.speedLabel.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:52] ?: [UIFont boldSystemFontOfSize:52];
    self.speedLabel.textColor = [UIColor whiteColor];
    self.speedLabel.textAlignment = NSTextAlignmentCenter;
    self.speedLabel.text = @"0";
    [self addSubview:self.speedLabel];
    
    self.unitLabel = [[UILabel alloc] init];
    self.unitLabel.font = [UIFont boldSystemFontOfSize:12.0];
    self.unitLabel.textColor = [UIColor colorWithRed:0.0 green:0.88 blue:1.0 alpha:1];
    self.unitLabel.textAlignment = NSTextAlignmentCenter;
    self.unitLabel.text = @"KM / H • DYNAMICS";
    [self addSubview:self.unitLabel];
    
    self.gearBadge = [[UIView alloc] init];
    self.gearBadge.backgroundColor = [UIColor colorWithRed:0.02 green:0.18 blue:0.10 alpha:0.95];
    self.gearBadge.layer.cornerRadius = 6;
    self.gearBadge.layer.borderWidth = 1.2;
    self.gearBadge.layer.borderColor = [UIColor colorWithRed:0.2 green:0.85 blue:0.45 alpha:0.8].CGColor;
    UILabel *gl = [[UILabel alloc] initWithFrame:CGRectMake(5, 1, 20, 20)];
    gl.tag = 101;
    gl.font = [UIFont boldSystemFontOfSize:14.5];
    gl.textAlignment = NSTextAlignmentCenter;
    gl.textColor = [UIColor whiteColor];
    gl.text = @"P";
    [self.gearBadge addSubview:gl];
    UILabel *gw = [[UILabel alloc] initWithFrame:CGRectMake(25, 2, 62, 18)];
    gw.tag = 102;
    gw.font = [UIFont boldSystemFontOfSize:11.5];
    gw.adjustsFontSizeToFitWidth = YES;
    gw.minimumScaleFactor = 0.70;
    gw.textAlignment = NSTextAlignmentCenter;
    gw.textColor = [UIColor colorWithRed:0.35 green:0.98 blue:0.55 alpha:1];
    gw.text = @"PARK";
    [self.gearBadge addSubview:gw];
    [self addSubview:self.gearBadge];
    
    self.speedLimitBadge = [UIButton buttonWithType:UIButtonTypeCustom];
    self.speedLimitBadge.backgroundColor = [UIColor colorWithRed:0.85 green:0.05 blue:0.10 alpha:0.18];
    self.speedLimitBadge.layer.cornerRadius = 12;
    self.speedLimitBadge.layer.borderWidth = 1.8;
    self.speedLimitBadge.layer.borderColor = [UIColor colorWithRed:0.95 green:0.10 blue:0.15 alpha:0.9].CGColor;
    [self.speedLimitBadge setTitle:@"90" forState:UIControlStateNormal];
    [self.speedLimitBadge setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.speedLimitBadge.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [self addSubview:self.speedLimitBadge];
  }
  return self;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  CGFloat w = self.bounds.size.width;
  CGFloat h = self.bounds.size.height;
  self.speedLabel.adjustsFontSizeToFitWidth = YES;
  self.speedLabel.minimumScaleFactor = 0.72;
  if (self.driveStyle) {
    self.speedLimitBadge.layer.cornerRadius = 15;
    self.speedLimitBadge.frame = CGRectMake(w - 36, 4, 30, 30);
    self.speedLabel.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:76] ?: [UIFont boldSystemFontOfSize:76];
    self.speedLabel.frame = CGRectMake(24, 56, w - 58, 76);
    self.gearBadge.hidden = YES;
    self.unitLabel.hidden = NO;
    self.unitLabel.frame = CGRectMake(24, 135, w - 58, 20);
    self.unitLabel.font = [UIFont boldSystemFontOfSize:12.0];
    self.unitLabel.text = @"km/h  •  GPS";
  } else {
    self.speedLimitBadge.layer.cornerRadius = 12;
    self.speedLimitBadge.frame = CGRectMake(w - 28, 2, 24, 24);
    self.speedLabel.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:78] ?: [UIFont boldSystemFontOfSize:78];
    self.speedLabel.frame = CGRectMake(28, 48, w - 56, 74);
    self.unitLabel.hidden = YES;
    self.gearBadge.hidden = YES;
  }
}

- (void)setSpeed:(CGFloat)speed {
  if (fabs(_speed - speed) < 0.25 && self.speedLabel.text.length > 0) return;
  _speed = speed;
  NSString *txt = (speed <= 0.5) ? @"0" : [NSString stringWithFormat:@"%.0f", speed];
  if (![self.speedLabel.text isEqualToString:txt]) self.speedLabel.text = txt;
  UIColor *spdCol = (speed >= 120.0)
    ? [UIColor colorWithRed:1.0 green:0.28 blue:0.26 alpha:1.0]
    : ((speed >= 91.0)
        ? [UIColor colorWithRed:1.0 green:0.78 blue:0.22 alpha:1.0]
        : [UIColor whiteColor]);
  self.speedLabel.textColor = spdCol;
  [self setNeedsDisplay];
}

- (void)setGear:(NSString *)gear {
  if ((_gear == gear) || (gear && [_gear isEqualToString:gear])) return;
  _gear = [gear copy];
  UILabel *gl = (UILabel *)[self.gearBadge viewWithTag:101];
  UILabel *gw = (UILabel *)[self.gearBadge viewWithTag:102];
  if (gl) gl.text = gear ?: @"D";
  UIColor *accentCol = [UIColor colorWithRed:0.25 green:0.92 blue:1.0 alpha:1.0];
  UIColor *bgCol = [UIColor colorWithRed:0.02 green:0.14 blue:0.20 alpha:0.95];
  if ([gear isEqualToString:@"P"]) {
    if (gw) gw.text = @"PARK";
    accentCol = [UIColor colorWithRed:0.30 green:0.95 blue:0.52 alpha:1.0];
    bgCol = [UIColor colorWithRed:0.02 green:0.18 blue:0.10 alpha:0.95];
  } else if ([gear isEqualToString:@"R"]) {
    if (gw) gw.text = @"REVERSE";
    accentCol = [UIColor colorWithRed:1.0 green:0.36 blue:0.36 alpha:1.0];
    bgCol = [UIColor colorWithRed:0.22 green:0.04 blue:0.05 alpha:0.95];
  } else if ([gear isEqualToString:@"N"]) {
    if (gw) gw.text = @"NEUTRAL";
    accentCol = [UIColor colorWithRed:1.0 green:0.82 blue:0.28 alpha:1.0];
    bgCol = [UIColor colorWithRed:0.18 green:0.14 blue:0.03 alpha:0.95];
  } else if ([gear isEqualToString:@"B"]) {
    if (gw) gw.text = @"BRAKE";
    accentCol = [UIColor colorWithRed:0.65 green:0.78 blue:1.0 alpha:1.0];
    bgCol = [UIColor colorWithRed:0.06 green:0.10 blue:0.22 alpha:0.95];
  } else {
    if (gw) gw.text = @"DRIVE";
  }
  if (gw) gw.textColor = accentCol;
  self.gearBadge.backgroundColor = bgCol;
  self.gearBadge.layer.borderColor = [accentCol colorWithAlphaComponent:0.80].CGColor;
}

- (void)drawRect:(CGRect)rect {
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGFloat w = self.bounds.size.width;
  CGFloat h = self.bounds.size.height;
  
  if (self.driveStyle) {
    // Prius 2026 Minimal HSI Circular Halo Ring (CHG cyan | ECO green | PWR crimson + right Fuel Arc + EV pill)
    CGPoint center = CGPointMake(w / 2.0 - 6.0, h / 2.0 + 10.0);
    CGFloat radius = MIN(w / 2.0 - 18.0, h / 2.0 - 6.0);
    CGFloat hsiStart = M_PI * 0.78;
    CGFloat hsiEnd = M_PI * 1.92;
    CGFloat hsiSpan = hsiEnd - hsiStart;

    // Matte obsidian inner disc glow for high contrast in daylight
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.015 green:0.025 blue:0.04 alpha:0.85].CGColor);
    CGContextFillEllipseInRect(ctx, CGRectMake(center.x - radius + 5, center.y - radius + 5, (radius - 5) * 2, (radius - 5) * 2));

    // Faint CHG / ECO / PWR halo background tracks
    CGContextSetLineWidth(ctx, 4.5);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.0 green:0.75 blue:0.95 alpha:0.25].CGColor);
    CGContextAddArc(ctx, center.x, center.y, radius, hsiStart, hsiStart + hsiSpan * 0.27, 0);
    CGContextStrokePath(ctx);
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.15 green:0.88 blue:0.50 alpha:0.28].CGColor);
    CGContextAddArc(ctx, center.x, center.y, radius, hsiStart + hsiSpan * 0.29, hsiStart + hsiSpan * 0.68, 0);
    CGContextStrokePath(ctx);
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:1.0 green:0.24 blue:0.26 alpha:0.26].CGColor);
    CGContextAddArc(ctx, center.x, center.y, radius, hsiStart + hsiSpan * 0.70, hsiEnd, 0);
    CGContextStrokePath(ctx);

    // Active illuminated HSI arc from CHG-ECO baseline (-0.46) to current powerRatio
    CGFloat clamped = MAX(-1.0, MIN(1.0, self.powerRatio));
    CGFloat norm = (clamped + 1.0) * 0.5;
    CGFloat baseNorm = (-0.46 + 1.0) * 0.5; // 0.27
    CGFloat baseAngle = hsiStart + hsiSpan * baseNorm;
    CGFloat tipAngle = hsiStart + hsiSpan * norm;
    UIColor *hsiCol = (clamped < -0.48)
      ? [UIColor colorWithRed:0.0 green:0.90 blue:1.0 alpha:1.0]
      : (clamped > 0.36 ? [UIColor colorWithRed:1.0 green:0.28 blue:0.28 alpha:1.0]
                        : [UIColor colorWithRed:0.22 green:0.96 blue:0.55 alpha:1.0]);
    CGContextSetStrokeColorWithColor(ctx, hsiCol.CGColor);
    CGContextSetLineWidth(ctx, 6.0);
    if (norm < baseNorm) {
      CGContextAddArc(ctx, center.x, center.y, radius, tipAngle, baseAngle, 0);
    } else {
      CGContextAddArc(ctx, center.x, center.y, radius, baseAngle, MAX(baseAngle + 0.04, tipAngle), 0);
    }
    CGContextStrokePath(ctx);

    // Bright marker tip dot on ring
    CGFloat tx = center.x + radius * cos(tipAngle);
    CGFloat ty = center.y + radius * sin(tipAngle);
    CGContextSetFillColorWithColor(ctx, [UIColor whiteColor].CGColor);
    CGContextFillEllipseInRect(ctx, CGRectMake(tx - 4.0, ty - 4.0, 8.0, 8.0));

    // Prius 2026 Micro Arc Labels (CHG / ECO / PWR)
    UIFont *mf = [UIFont boldSystemFontOfSize:8.5];
    [@"CHG" drawAtPoint:CGPointMake(center.x - radius * 0.96, center.y + radius * 0.42) withAttributes:@{NSFontAttributeName:mf, NSForegroundColorAttributeName:[UIColor colorWithRed:0.15 green:0.88 blue:1.0 alpha:0.95]}];
    [@"ECO" drawAtPoint:CGPointMake(center.x - radius * 0.82, center.y - radius * 0.72) withAttributes:@{NSFontAttributeName:mf, NSForegroundColorAttributeName:[UIColor colorWithRed:0.35 green:0.95 blue:0.65 alpha:0.95]}];
    [@"PWR" drawAtPoint:CGPointMake(center.x - 10.0, center.y - radius - 9.0) withAttributes:@{NSFontAttributeName:mf, NSForegroundColorAttributeName:[UIColor colorWithRed:1.0 green:0.40 blue:0.40 alpha:0.95]}];

    // Top EV badge inside dial (bright green pill like Gen 5 cluster)
    if (self.evActive) {
      CGRect evR = CGRectMake(center.x - 13.0, center.y - radius + 12.0, 26.0, 14.0);
      [[UIColor colorWithRed:0.12 green:0.78 blue:0.36 alpha:0.95] setFill];
      [[UIBezierPath bezierPathWithRoundedRect:evR cornerRadius:4.0] fill];
      [@"EV" drawInRect:CGRectMake(evR.origin.x, evR.origin.y + 1.5, 26.0, 12.0) withAttributes:@{NSFontAttributeName:[UIFont boldSystemFontOfSize:9.5], NSForegroundColorAttributeName:[UIColor whiteColor], NSParagraphStyleAttributeName:({NSMutableParagraphStyle *p=[NSMutableParagraphStyle new];p.alignment=NSTextAlignmentCenter;p;})}];
    }

    // Right Inner Segmented Fuel Gauge Arc (E -> F) matching Prius 2026 right cluster edge
    CGFloat fStart = M_PI * 0.28;
    CGFloat fEnd = -M_PI * 0.04; // goes upward counter-clockwise on right rim
    CGFloat fFrac = self.hasFuel ? MAX(0.05, MIN(1.0, self.fuelRatio)) : 0.55;
    NSInteger segs = 8;
    NSInteger litSegs = (NSInteger)llround(fFrac * segs);
    for (NSInteger s = 0; s < segs; s++) {
      CGFloat t0 = (CGFloat)s / (CGFloat)segs;
      CGFloat a0 = fStart + (fEnd - fStart) * t0;
      CGFloat a1 = fStart + (fEnd - fStart) * (t0 + 0.085);
      UIColor *sc = (s < litSegs) ? ((fFrac < 0.18) ? [UIColor colorWithRed:1.0 green:0.55 blue:0.15 alpha:1.0] : [UIColor colorWithWhite:0.95 alpha:0.95]) : [UIColor colorWithWhite:0.25 alpha:0.50];
      CGContextSetStrokeColorWithColor(ctx, sc.CGColor);
      CGContextSetLineWidth(ctx, 4.5);
      CGContextAddArc(ctx, center.x, center.y, radius, a0, a1, 1);
      CGContextStrokePath(ctx);
    }
    [@"⛽" drawAtPoint:CGPointMake(center.x + radius - 6.0, center.y + radius * 0.42) withAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:9.5]}];
  } else {
    CGPoint center = CGPointMake(w / 2.0, h - 14.0);
    CGFloat radius = MIN(w / 2.0 - 24.0, h - 32.0);
    CGFloat startAngle = M_PI * 0.98;
    CGFloat endAngle = M_PI * 2.02;
    CGFloat totalAngle = endAngle - startAngle;
    CGFloat maxDialKmh = 160.0;

    // Subtle dark inner dome for crisp contrast around digital speed
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.018 green:0.032 blue:0.052 alpha:0.65].CGColor);
    CGContextAddArc(ctx, center.x, center.y, radius - 4.0, startAngle, endAngle, 0);
    CGContextClosePath(ctx);
    CGContextFillPath(ctx);

    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.10 green:0.18 blue:0.26 alpha:0.90].CGColor);
    CGContextSetLineWidth(ctx, 4.5);
    CGContextAddArc(ctx, center.x, center.y, radius, startAngle, endAngle, 0);
    CGContextStrokePath(ctx);
    
    CGFloat ratio = MIN(MAX(self.speed / maxDialKmh, 0.0), 1.0);
    if (ratio > 0.008) {
      CGFloat currentAngle = startAngle + totalAngle * ratio;
      CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.0 green:0.88 blue:1.0 alpha:0.98].CGColor);
      CGContextSetLineWidth(ctx, 5.5);
      CGContextAddArc(ctx, center.x, center.y, radius, startAngle, currentAngle, 0);
      CGContextStrokePath(ctx);
    }
    
    UIFont *font = [UIFont boldSystemFontOfSize:10.0];
    NSDictionary *textAttrs = @{NSFontAttributeName: font, NSForegroundColorAttributeName: [UIColor colorWithWhite:0.88 alpha:0.96]};
    
    for (NSInteger valInt = 0; valInt <= 160; valInt += 20) {
      CGFloat val = (CGFloat)valInt;
      CGFloat tRatio = val / maxDialKmh;
      CGFloat angle = startAngle + totalAngle * tRatio;
      BOOL isMajor = (valInt % 40 == 0);
      
      CGFloat tickInner = radius - (isMajor ? 6.5 : 4.0);
      CGFloat tickOuter = radius + (isMajor ? 2.0 : 1.0);
      CGFloat x1 = center.x + tickInner * cos(angle);
      CGFloat y1 = center.y + tickInner * sin(angle);
      CGFloat x2 = center.x + tickOuter * cos(angle);
      CGFloat y2 = center.y + tickOuter * sin(angle);
      
      CGContextSetStrokeColorWithColor(ctx, isMajor
        ? [UIColor colorWithRed:0.38 green:0.68 blue:0.88 alpha:0.82].CGColor
        : [UIColor colorWithRed:0.24 green:0.44 blue:0.60 alpha:0.50].CGColor);
      CGContextSetLineWidth(ctx, isMajor ? 1.6 : 1.1);
      CGContextMoveToPoint(ctx, x1, y1);
      CGContextAddLineToPoint(ctx, x2, y2);
      CGContextStrokePath(ctx);
      
      if (isMajor) {
        NSString *str = [NSString stringWithFormat:@"%ld", (long)valInt];
        CGSize sz = [str sizeWithAttributes:textAttrs];
        CGFloat labelR = radius + 12.0;
        CGFloat lx = center.x + labelR * cos(angle) - sz.width / 2.0;
        CGFloat ly = center.y + labelR * sin(angle) - sz.height / 2.0;
        if (valInt == 0) {
          lx -= 3.0;
          ly -= 3.0;
        } else if (valInt == 160) {
          lx += 3.0;
          ly -= 3.0;
        } else if (valInt == 80) {
          ly -= 1.0;
        }
        [str drawAtPoint:CGPointMake(lx, ly) withAttributes:textAttrs];
      }
    }
  }
}
@end

@interface TRDVerticalShifterView : UIView
@property (nonatomic, copy) NSString *gear;
@end

@implementation TRDVerticalShifterView
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor colorWithRed:0.02 green:0.05 blue:0.08 alpha:0.85];
    self.layer.cornerRadius = 14;
    self.layer.borderWidth = 1.0;
    self.layer.borderColor = [UIColor colorWithWhite:0.22 alpha:1].CGColor;
    self.gear = @"P";
    self.contentMode = UIViewContentModeRedraw;
  }
  return self;
}

- (void)drawRect:(CGRect)rect {
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGFloat w = self.bounds.size.width;
  CGFloat h = self.bounds.size.height;
  
  NSArray *gears = @[@"P", @"R", @"N", @"D", @"B"];
  CGFloat rowH = (h - 8) / 5.0;
  
  NSInteger activeIdx = [gears indexOfObject:self.gear ?: @"D"];
  if (activeIdx == NSNotFound) activeIdx = 3;
  
  CGFloat sliderY = 4 + activeIdx * rowH;
  CGRect sliderRect = CGRectMake(4, sliderY + 1, w - 8, rowH - 2);
  UIBezierPath *sliderPath = [UIBezierPath bezierPathWithRoundedRect:sliderRect cornerRadius:6];
  [[UIColor colorWithRed:0.0 green:0.85 blue:1.0 alpha:0.35] setFill];
  [sliderPath fill];
  [[UIColor colorWithRed:0.2 green:0.95 blue:1.0 alpha:0.9] setStroke];
  sliderPath.lineWidth = 1.5;
  [sliderPath stroke];
  
  UIFont *font = [UIFont boldSystemFontOfSize:13];
  for (NSInteger i = 0; i < gears.count; i++) {
    NSString *g = gears[i];
    BOOL isActive = (i == activeIdx);
    UIColor *col = isActive ? [UIColor whiteColor] : [UIColor colorWithWhite:0.45 alpha:1];
    NSDictionary *attrs = @{NSFontAttributeName: font, NSForegroundColorAttributeName: col};
    CGSize sz = [g sizeWithAttributes:attrs];
    CGFloat gy = 4 + i * rowH + (rowH - sz.height) / 2.0;
    CGFloat gx = (w - sz.width) / 2.0;
    [g drawAtPoint:CGPointMake(gx, gy) withAttributes:attrs];
  }
}
@end

@interface TRDHybridPowerMeterView : UIView
@property (nonatomic, assign) CGFloat powerRatio;
@property (nonatomic, strong) UIView *coachPill;
@property (nonatomic, assign) NSInteger engineRPM;
@property (nonatomic, assign) NSInteger mg2RPM;
@property (nonatomic, assign) double coolantC;
@property (nonatomic, assign) double hvKW;
@property (nonatomic, assign) double rangeKm;
@property (nonatomic, assign) double fuelLiters;
@property (nonatomic, assign) double avgKmL;
@property (nonatomic, assign) BOOL obdLive;
@end

@implementation TRDHybridPowerMeterView
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor clearColor];
    self.powerRatio = -0.46;
    self.rangeKm = 398.0;
    self.fuelLiters = 22.5;
    self.avgKmL = 17.7;
    self.contentMode = UIViewContentModeRedraw;
    // Hidden legacy pill handle preserved cleanly without rendering "ECO AI ECO COACH"
    self.coachPill = [[UIView alloc] initWithFrame:CGRectZero];
    self.coachPill.hidden = YES;
  }
  return self;
}

- (void)layoutSubviews {
  [super layoutSubviews];
}

- (void)drawRect:(CGRect)rect {
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGFloat w = self.bounds.size.width;
  CGFloat h = self.bounds.size.height;
  if (w <= 0 || h <= 0) return;

  // Matte Prius 2026 Engine / Motor / Range Telemetry Pod (no duplicate needle or ECO AI text)
  CGRect card = CGRectMake(6, 4, w - 12, h - 10);
  UIBezierPath *bg = [UIBezierPath bezierPathWithRoundedRect:card cornerRadius:12];
  [[UIColor colorWithRed:0.02 green:0.035 blue:0.055 alpha:0.92] setFill];
  [bg fill];
  [[UIColor colorWithWhite:0.18 alpha:0.9] setStroke];
  bg.lineWidth = 1.0;
  [bg stroke];

  BOOL isRegen = (self.powerRatio < -0.48);
  BOOL isPWR = (self.powerRatio > 0.36);
  BOOL iceOn = (self.engineRPM > 100);
  UIColor *dotCol = isRegen ? [UIColor colorWithRed:0.0 green:0.90 blue:1.0 alpha:1.0]
                   : (isPWR ? [UIColor colorWithRed:1.0 green:0.30 blue:0.30 alpha:1.0]
                   : (iceOn ? [UIColor colorWithRed:1.0 green:0.75 blue:0.20 alpha:1.0]
                            : [UIColor colorWithRed:0.20 green:0.95 blue:0.55 alpha:1.0]));

  // 1. Minimal Powertrain Status Dot & Mode Pill (EV / HYBRID / PWR / REGEN) — centered
  CGFloat cx = card.origin.x + 12.0;
  NSMutableParagraphStyle *centerPs = [[NSMutableParagraphStyle alloc] init];
  centerPs.alignment = NSTextAlignmentCenter;

  NSString *modeTxt = isRegen ? @"REGEN CHARGE"
                     : (isPWR ? [NSString stringWithFormat:@"HYBRID PWR • %ld RPM", (long)self.engineRPM]
                     : (iceOn ? [NSString stringWithFormat:@"ICE %ld RPM", (long)self.engineRPM]
                              : @"EV DRIVE READY"));
  NSDictionary *modeAttr = @{NSFontAttributeName:[UIFont boldSystemFontOfSize:12.0], NSForegroundColorAttributeName:dotCol};
  CGSize modeSz = [modeTxt sizeWithAttributes:modeAttr];
  CGFloat hdrTotalW = MIN(card.size.width - 20.0, 9.0 + 6.0 + modeSz.width);
  CGFloat hdrX = card.origin.x + (card.size.width - hdrTotalW) * 0.5;
  CGContextSetFillColorWithColor(ctx, dotCol.CGColor);
  CGContextFillEllipseInRect(ctx, CGRectMake(hdrX, 18, 9, 9));
  [modeTxt drawInRect:CGRectMake(hdrX + 15, 14, hdrTotalW - 15, 18) withAttributes:modeAttr];

  // Hairline divider
  [[UIColor colorWithWhite:0.16 alpha:1.0] setFill];
  UIRectFill(CGRectMake(card.origin.x + 12, 36, card.size.width - 24, 1));

  // 2. Prius 2026 Remaining Driving Range + 10-Bar E — ½ — F Digital Fuel Gauge
  [@"EST. RANGE" drawInRect:CGRectMake(card.origin.x + 8, 40, card.size.width - 16, 13)
            withAttributes:@{NSFontAttributeName:[UIFont boldSystemFontOfSize:10.0],
                             NSForegroundColorAttributeName:[UIColor colorWithWhite:0.78 alpha:1.0],
                             NSParagraphStyleAttributeName:centerPs}];

  NSString *rngVal = [NSString stringWithFormat:@"%.0f", MAX(0.0, self.rangeKm)];
  NSDictionary *rngAttr = @{NSFontAttributeName:([UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:40] ?: [UIFont boldSystemFontOfSize:40]),
                            NSForegroundColorAttributeName:[UIColor whiteColor]};
  NSDictionary *kmAttr = @{NSFontAttributeName:[UIFont boldSystemFontOfSize:14.5],
                           NSForegroundColorAttributeName:[UIColor colorWithRed:0.30 green:0.90 blue:1.0 alpha:1.0]};
  CGSize rSz = [rngVal sizeWithAttributes:rngAttr];
  CGSize kmSz = [@"km" sizeWithAttributes:kmAttr];
  CGFloat pairX = card.origin.x + (card.size.width - (rSz.width + 6.0 + kmSz.width)) * 0.5;
  [rngVal drawAtPoint:CGPointMake(pairX, 51) withAttributes:rngAttr];
  [@"km" drawAtPoint:CGPointMake(pairX + rSz.width + 6.0, 71) withAttributes:kmAttr];

  // Authentic Prius 10-Segment Fuel Gauge (E — ½ — F)
  double fuelPct = MAX(0.0, MIN(1.0, self.fuelLiters / 45.0));
  BOOL fuelCritical = (self.fuelLiters > 0.05 && self.fuelLiters <= 7.0);
  BOOL fuelWarn = (!fuelCritical && self.fuelLiters > 0.05 && self.fuelLiters <= 12.5);
  NSInteger litBars = (self.fuelLiters > 0.2) ? MAX(1, MIN(10, (NSInteger)llround(fuelPct * 10.0))) : 0;
  UIColor *fuelCol = fuelCritical ? [UIColor colorWithRed:1.0 green:0.26 blue:0.26 alpha:1.0]
                   : (fuelWarn ? [UIColor colorWithRed:1.0 green:0.74 blue:0.18 alpha:1.0]
                               : [UIColor colorWithRed:0.24 green:0.92 blue:0.98 alpha:1.0]);
  CGFloat fgY = 98.0;
  CGFloat fgPadX = card.origin.x + 12.0;
  CGFloat fgTotalW = card.size.width - 24.0;
  UIFont *efFont = [UIFont boldSystemFontOfSize:10.5];
  [@"E" drawInRect:CGRectMake(fgPadX, fgY - 2.0, 12.0, 13.0)
    withAttributes:@{NSFontAttributeName:efFont,
                     NSForegroundColorAttributeName:(fuelCritical ? fuelCol : [UIColor colorWithWhite:0.72 alpha:1.0])}];
  [@"F" drawInRect:CGRectMake(fgPadX + fgTotalW - 11.0, fgY - 2.0, 11.0, 13.0)
    withAttributes:@{NSFontAttributeName:efFont,
                     NSForegroundColorAttributeName:[UIColor colorWithWhite:0.86 alpha:1.0]}];
  CGFloat barsX = fgPadX + 14.0;
  CGFloat barsW = fgTotalW - 28.0;
  CGFloat segGap = 2.5;
  CGFloat segW = (barsW - segGap * 9.0) / 10.0;
  CGFloat segH = 9.0;
  for (NSInteger b = 0; b < 10; b++) {
    CGRect segR = CGRectMake(barsX + b * (segW + segGap), fgY, segW, segH);
    UIBezierPath *sp = [UIBezierPath bezierPathWithRoundedRect:segR cornerRadius:2.2];
    if (b < litBars) {
      [fuelCol setFill];
      [sp fill];
    } else {
      [[UIColor colorWithWhite:1.0 alpha:0.12] setFill];
      [sp fill];
    }
  }
  // Subtle center ½ mark right between segment 5 and 6
  CGFloat midTickX = barsX + 5.0 * (segW + segGap) - segGap * 0.5;
  [[UIColor colorWithWhite:1.0 alpha:0.55] setFill];
  UIRectFill(CGRectMake(midTickX - 0.5, fgY - 2.0, 1.0, segH + 4.0));
  [@"½" drawInRect:CGRectMake(midTickX - 8.0, fgY + segH + 1.0, 16.0, 11.0)
    withAttributes:@{NSFontAttributeName:[UIFont boldSystemFontOfSize:8.5],
                     NSForegroundColorAttributeName:[UIColor colorWithWhite:0.65 alpha:1.0],
                     NSParagraphStyleAttributeName:centerPs}];

  NSString *fuelSub = fuelCritical
    ? [NSString stringWithFormat:@"⚠️ LOW FUEL • %.1f L left", self.fuelLiters]
    : [NSString stringWithFormat:@"⛽ %.1f L left • %.1f km/L", self.fuelLiters, self.avgKmL];
  [fuelSub drawInRect:CGRectMake(card.origin.x + 6, 121, card.size.width - 12, 16)
       withAttributes:@{NSFontAttributeName:[UIFont boldSystemFontOfSize:11.0],
                        NSForegroundColorAttributeName:(fuelCritical ? fuelCol : [UIColor colorWithWhite:0.88 alpha:1.0]),
                        NSParagraphStyleAttributeName:centerPs}];

  // Hairline divider 2
  [[UIColor colorWithWhite:0.16 alpha:1.0] setFill];
  UIRectFill(CGRectMake(card.origin.x + 12, 141, card.size.width - 24, 1));

  // 3. Clean 3-column Engine / Motor / HV kW readout — centered per column
  CGFloat colW = (card.size.width - 16.0) / 3.0;
  CGFloat colStartX = card.origin.x + 8.0;
  NSArray *titles = @[@"MG2 MOTOR", @"ENG ECT", @"HV POWER"];
  NSArray *vals = @[
    [NSString stringWithFormat:@"%ld", (long)self.mg2RPM],
    [NSString stringWithFormat:@"%.0f", self.coolantC],
    [NSString stringWithFormat:@"%+.1f", self.hvKW]
  ];
  NSArray *units = @[@"rpm", @"°C", @"kW"];
  for (NSInteger i = 0; i < 3; i++) {
    CGFloat x0 = colStartX + i * colW;
    [titles[i] drawInRect:CGRectMake(x0, 148, colW, 14)
           withAttributes:@{NSFontAttributeName:[UIFont boldSystemFontOfSize:9.5],
                            NSForegroundColorAttributeName:[UIColor colorWithWhite:0.82 alpha:1.0],
                            NSParagraphStyleAttributeName:centerPs}];
    UIColor *vc = (i == 2) ? dotCol : [UIColor whiteColor];
    CGFloat valueSize = 22.0;
    UIFont *valueFont = [UIFont monospacedDigitSystemFontOfSize:valueSize weight:UIFontWeightBold];
    while(valueSize > 16.0 && [vals[i] sizeWithAttributes:@{NSFontAttributeName:valueFont}].width > colW - 4){
      valueSize -= 0.5;
      valueFont = [UIFont monospacedDigitSystemFontOfSize:valueSize weight:UIFontWeightBold];
    }
    [vals[i] drawInRect:CGRectMake(x0, 164, colW, 28)
         withAttributes:@{NSFontAttributeName:valueFont,
                          NSForegroundColorAttributeName:vc,
                          NSParagraphStyleAttributeName:centerPs}];
    [units[i] drawInRect:CGRectMake(x0, 194, colW, 15)
         withAttributes:@{NSFontAttributeName:[UIFont boldSystemFontOfSize:11.5],
                          NSForegroundColorAttributeName:[UIColor colorWithWhite:0.86 alpha:1.0],
                          NSParagraphStyleAttributeName:centerPs}];
  }

  // 4. Ultra-lightweight Regen Efficiency & EV/ICE Torque Split Bar (pure 2D CoreGraphics, zero extra timers)
  if (card.size.height >= 224.0) {
    CGFloat barY = 196.0;
    CGFloat barW = card.size.width - 24.0;
    BOOL isRegenNow = (self.hvKW < -0.2);
    NSInteger regenPct = isRegenNow ? (NSInteger)MIN(100, MAX(5, fabs(self.hvKW) * 5.0)) : 0;
    NSInteger evShare = (self.engineRPM > 150) ? (self.hvKW > 1.0 ? 45 : 20) : 100;
    NSInteger iceShare = 100 - evShare;
    NSString *splitLabel = isRegenNow
      ? [NSString stringWithFormat:@"REGEN EFF. %ld%%  •  RECOVERING", (long)regenPct]
      : [NSString stringWithFormat:@"TORQUE SPLIT  EV %ld%% / ICE %ld%%", (long)evShare, (long)iceShare];
    [splitLabel drawInRect:CGRectMake(cx, barY, barW, 13)
            withAttributes:@{NSFontAttributeName:[UIFont boldSystemFontOfSize:9.0],
                             NSForegroundColorAttributeName:isRegenNow ? [UIColor colorWithRed:0.22 green:0.98 blue:0.55 alpha:1.0] : [UIColor colorWithWhite:0.78 alpha:1.0]}];

    CGRect trackR = CGRectMake(cx, barY + 15.0, barW, 6.0);
    [[UIColor colorWithWhite:0.14 alpha:1.0] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:trackR cornerRadius:3.0] fill];

    if (isRegenNow) {
      CGFloat rw = MAX(8.0, barW * (regenPct / 100.0));
      [[UIColor colorWithRed:0.20 green:0.96 blue:0.55 alpha:1.0] setFill];
      [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx, barY + 15.0, rw, 6.0) cornerRadius:3.0] fill];
    } else {
      CGFloat ew = barW * (evShare / 100.0);
      [[UIColor colorWithRed:0.15 green:0.88 blue:1.0 alpha:0.95] setFill];
      [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx, barY + 15.0, ew, 6.0) cornerRadius:3.0] fill];
      if (iceShare > 0) {
        [[UIColor colorWithRed:1.0 green:0.68 blue:0.18 alpha:0.95] setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx + ew + 2.0, barY + 15.0, MAX(4.0, barW - ew - 2.0), 6.0) cornerRadius:3.0] fill];
      }
    }
  }
}
@end

@interface TRD3DPerspectiveGridView : UIView
@property (nonatomic, assign) CGFloat powerRatio;
@property (nonatomic, assign) CGFloat flowPhase;
@property (nonatomic, assign) BOOL isMoving;
@end

@implementation TRD3DPerspectiveGridView
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor clearColor];
    self.userInteractionEnabled = NO;
    self.contentMode = UIViewContentModeRedraw;
    self.powerRatio = -0.46;
  }
  return self;
}

- (void)drawRect:(CGRect)rect {
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGFloat w = self.bounds.size.width;
  CGFloat h = self.bounds.size.height;
  if (w <= 0 || h <= 0) return;

  CGFloat clamped = MAX(-1.0, MIN(1.0, self.powerRatio));
  BOOL isCHG = (clamped < -0.48);
  BOOL isPWR = (clamped > 0.36);
  CGFloat rCol = isPWR ? 1.00 : (isCHG ? 0.12 : 0.10);
  CGFloat gCol = isPWR ? 0.32 : (isCHG ? 0.78 : 0.90);
  CGFloat bCol = isPWR ? 0.28 : (isCHG ? 1.00 : 0.70);

  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();

  // 1. 2026 Luxury Showroom Radial Ambient Floor Glow directly beneath the Prius
  CGPoint glowCenter = CGPointMake(w * 0.50, h * 0.78);
  CGFloat glowRadius = w * 0.46;
  CGFloat glowColors[] = {
    rCol, gCol, bCol, (self.isMoving ? 0.22 : 0.15),
    rCol, gCol, bCol, (self.isMoving ? 0.08 : 0.05),
    rCol, gCol, bCol, 0.0
  };
  CGFloat glowLocs[] = {0.0, 0.48, 1.0};
  CGGradientRef floorGrad = CGGradientCreateWithColorComponents(cs, glowColors, glowLocs, 3);
  if (floorGrad) {
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, glowCenter.x, glowCenter.y);
    CGContextScaleCTM(ctx, 1.0, 0.30);
    CGContextDrawRadialGradient(ctx, floorGrad, CGPointZero, 0, CGPointZero, glowRadius, 0);
    CGContextRestoreGState(ctx);
    CGGradientRelease(floorGrad);
  }

  // 2. Subtle Horizon Light Line behind vehicle silhouette
  CGFloat horizonY = h * 0.56;
  CGFloat hColors[] = {
    rCol, gCol, bCol, 0.0,
    rCol, gCol, bCol, 0.22,
    rCol, gCol, bCol, 0.0
  };
  CGFloat hLocs[] = {0.0, 0.45, 1.0};
  CGGradientRef hGrad = CGGradientCreateWithColorComponents(cs, hColors, hLocs, 3);
  if (hGrad) {
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx, CGRectMake(w * 0.04, horizonY, w * 0.84, 1.2));
    CGContextDrawLinearGradient(ctx, hGrad, CGPointMake(w * 0.04, horizonY), CGPointMake(w * 0.88, horizonY), 0);
    CGContextRestoreGState(ctx);
    CGGradientRelease(hGrad);
  }

  // 3. Whisper-subtle luxury floor reflection arcs (animated softly only when moving)
  CGFloat span = MAX(1.0, h - horizonY);
  NSInteger numHoriz = 4;
  CGFloat phase = self.isMoving ? fmod(fabs(self.flowPhase), 1.0) : 0.0;
  for (NSInteger i = 0; i < numHoriz; i++) {
    CGFloat rawT = ((CGFloat)i + phase) / (CGFloat)numHoriz;
    if (rawT > 1.0) rawT -= 1.0;
    CGFloat t = rawT * rawT;
    CGFloat y = horizonY + 8.0 + span * 0.85 * t;
    CGFloat hw = (w * 0.36) * t + (w * 0.16);
    CGFloat alpha = (self.isMoving ? 0.10 : 0.04) + (isPWR ? 0.16 : 0.09) * t;
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:rCol green:gCol blue:bCol alpha:alpha].CGColor);
    CGContextSetLineWidth(ctx, 0.85);
    CGContextMoveToPoint(ctx, w * 0.42 - hw, y);
    CGContextAddLineToPoint(ctx, w * 0.42 + hw, y);
    CGContextStrokePath(ctx);
  }

  CGColorSpaceRelease(cs);
}
@end


@interface TRD14BlockGraphView : UIView
@property (nonatomic, copy) NSArray *voltages;
@end
@implementation TRD14BlockGraphView
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor colorWithRed:.01 green:.03 blue:.05 alpha:0.95];
    self.layer.cornerRadius = 6;
    self.layer.borderWidth = 1.0;
    self.layer.borderColor = [UIColor colorWithWhite:0.18 alpha:1].CGColor;
    self.clipsToBounds = YES;
    self.contentMode = UIViewContentModeRedraw;
  }
  return self;
}
- (void)drawRect:(CGRect)rect {
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGFloat w = self.bounds.size.width;
  CGFloat h = self.bounds.size.height;
  NSInteger count = 14;
  CGFloat gap = 2.0;
  CGFloat barW = (w - 8 - (count - 1) * gap) / count;
  CGFloat baselineY = h - 5.0;
  
  CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:0.25 alpha:1].CGColor);
  CGContextSetLineWidth(ctx, 1.0);
  CGContextMoveToPoint(ctx, 4, baselineY);
  CGContextAddLineToPoint(ctx, w - 4, baselineY);
  CGContextStrokePath(ctx);
  
  double minV = 99.0, maxV = 0.0;
  for (NSNumber *n in self.voltages) {
    double v = [n doubleValue];
    if (v > 5.0 && v < minV) minV = v;
    if (v > 5.0 && v > maxV) maxV = v;
  }
  double floorV = (minV < 50.0) ? (minV - 0.15) : 15.0;
  double spanV = MAX(0.35, (maxV > minV ? (maxV - minV) : 0.0) + 0.30);

  for (NSInteger i = 0; i < count; i++) {
    CGFloat x = 4 + i * (barW + gap);
    CGFloat barH = 18.0;
    BOOL lowCell = NO;
    if (self.voltages && i < self.voltages.count) {
      double v = [self.voltages[i] doubleValue];
      double ratio = (v - floorV) / spanV;
      if (ratio < 0.12) ratio = 0.12;
      if (ratio > 1.0) ratio = 1.0;
      barH = 6.0 + ratio * (baselineY - 10.0);
      lowCell = ((maxV - v) >= 0.20);
    }
    CGFloat y = baselineY - barH;
    CGRect barRect = CGRectMake(x, y, barW, barH);
    
    UIColor *fillColor = lowCell
      ? [UIColor colorWithRed:0.95 green:0.55 blue:0.10 alpha:0.90]
      : [UIColor colorWithRed:0.0 green:0.85 blue:0.55 alpha:0.85];
    [fillColor setFill];
    UIRectFill(barRect);
    
    [(lowCell ? [UIColor colorWithRed:1.0 green:0.75 blue:0.25 alpha:1] : [UIColor colorWithRed:0.35 green:1.0 blue:0.80 alpha:1]) setFill];
    UIRectFill(CGRectMake(x, y, barW, 2));
  }
}
@end


// ============================================================================
// APPLE CARPLAY MASTERPIECE WIDGETS FOR IPAD MINI (iOS 9.3.6 Compatible)
// ============================================================================

@interface TRDCarPlayMediaWidget : UIView
@property (nonatomic, strong) UIImageView *backdropArtView;
@property (nonatomic, strong) UIImageView *artworkView;
@property (nonatomic, strong) UILabel *artPlaceholder;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *artistLabel;
@property (nonatomic, strong) UILabel *sourceBadge;
@property (nonatomic, strong) UIProgressView *progressBar;
@property (nonatomic, strong) UILabel *timeCurLabel, *timeTotalLabel;
@property (nonatomic, strong) UIButton *btnPrev, *btnPlay, *btnNext;
@property (nonatomic, strong) UIButton *btnEQ, *btnRadio;
@property (nonatomic, strong) UIButton *btnChooseMusic;
@end

@implementation TRDCarPlayMediaWidget
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor colorWithRed:0.043 green:0.055 blue:0.078 alpha:0.96];
    self.layer.cornerRadius = 22;
    self.layer.borderWidth = 0.9;
    self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    self.clipsToBounds = YES;

    // Luxury OS 2027 Blurred Album Art Glass Backdrop
    self.backdropArtView = [[UIImageView alloc] initWithFrame:self.bounds];
    self.backdropArtView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backdropArtView.contentMode = UIViewContentModeScaleAspectFill;
    self.backdropArtView.alpha = 0.28;
    [self addSubview:self.backdropArtView];

    UIView *frost = [[UIView alloc] initWithFrame:self.bounds];
    frost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    frost.backgroundColor = [UIColor colorWithRed:0.035 green:0.045 blue:0.070 alpha:0.72];
    frost.userInteractionEnabled = NO;
    [self addSubview:frost];

    // Header label
    UILabel *head = [[UILabel alloc] initWithFrame:CGRectMake(20, 12, 200, 16)];
    head.font = [UIFont boldSystemFontOfSize:11];
    head.textColor = [UIColor colorWithRed:0 green:.85 blue:1 alpha:1];
    head.text = @"NOW PLAYING \u2022 CARPLAY";
    [self addSubview:head];

    // Source badge
    self.sourceBadge = [[UILabel alloc] initWithFrame:CGRectMake(230, 10, 120, 20)];
    self.sourceBadge.font = [UIFont boldSystemFontOfSize:10];
    self.sourceBadge.textColor = [UIColor colorWithRed:0 green:.85 blue:1 alpha:1];
    self.sourceBadge.textAlignment = NSTextAlignmentRight;
    self.sourceBadge.text = @"audioNINJA";
    [self addSubview:self.sourceBadge];

    // Album Artwork
    self.artworkView = [[UIImageView alloc] initWithFrame:CGRectMake(20, 36, 100, 100)];
    self.artworkView.contentMode = UIViewContentModeScaleAspectFill;
    self.artworkView.layer.cornerRadius = 14;
    self.artworkView.layer.borderWidth = 0.9;
    self.artworkView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    self.artworkView.clipsToBounds = YES;
    [self addSubview:self.artworkView];

    self.artPlaceholder = [[UILabel alloc] initWithFrame:self.artworkView.frame];
    self.artPlaceholder.font = [UIFont systemFontOfSize:40];
    self.artPlaceholder.textColor = [UIColor colorWithRed:0 green:.85 blue:1 alpha:.8];
    self.artPlaceholder.textAlignment = NSTextAlignmentCenter;
    self.artPlaceholder.backgroundColor = [UIColor colorWithRed:.04 green:.06 blue:.09 alpha:.9];
    self.artPlaceholder.layer.cornerRadius = 14;
    self.artPlaceholder.clipsToBounds = YES;
    self.artPlaceholder.text = @"\u266b";
    [self addSubview:self.artPlaceholder];

    // Song Title
    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(132, 40, 220, 52)];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    self.titleLabel.textColor = [UIColor whiteColor];
    self.titleLabel.numberOfLines = 2;
    self.titleLabel.text = @"\u0e2a\u0e31\u0e0d\u0e0d\u0e32\u0e25\u0e21\u0e1b\u0e32\u0e01 (Part Time)";
    [self addSubview:self.titleLabel];

    // Artist
    self.artistLabel = [[UILabel alloc] initWithFrame:CGRectMake(132, 94, 220, 22)];
    self.artistLabel.font = [UIFont systemFontOfSize:13];
    self.artistLabel.textColor = [UIColor colorWithWhite:0.7 alpha:1];
    self.artistLabel.text = @"\u0e01\u0e2d\u0e25\u0e4c\u0e1f \u0e40\u0e1a\u0e0d\u0e08\u0e1e\u0e25";
    [self addSubview:self.artistLabel];

    // Progress bar
    self.progressBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressBar.frame = CGRectMake(20, 150, 334, 4);
    self.progressBar.progressTintColor = [UIColor colorWithRed:0 green:.85 blue:1 alpha:1];
    self.progressBar.trackTintColor = [UIColor colorWithWhite:0.18 alpha:1];
    self.progressBar.progress = 0.35;
    [self addSubview:self.progressBar];

    // Time labels
    self.timeCurLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 156, 334, 18)];
    self.timeCurLabel.font = [UIFont boldSystemFontOfSize:11.5];
    self.timeCurLabel.adjustsFontSizeToFitWidth = YES;
    self.timeCurLabel.minimumScaleFactor = 0.80;
    self.timeCurLabel.textColor = [UIColor colorWithRed:0.15 green:0.95 blue:1.0 alpha:1];
    self.timeCurLabel.text = @"TRACK TIME: 0:00 / --:-- (-0:00 LEFT)";
    [self addSubview:self.timeCurLabel];

    self.timeTotalLabel = [[UILabel alloc] initWithFrame:CGRectMake(254, 158, 100, 16)];
    self.timeTotalLabel.hidden = YES;
    [self addSubview:self.timeTotalLabel];

    // Transport buttons (Prev, Play, Next)
    self.btnPrev = [UIButton buttonWithType:UIButtonTypeCustom];
    self.btnPrev.frame = CGRectMake(20, 184, 86, 52);
    self.btnPrev.backgroundColor = [UIColor colorWithWhite:.12 alpha:1];
    self.btnPrev.layer.cornerRadius = 12;
    self.btnPrev.layer.borderWidth = 1.0;
    self.btnPrev.layer.borderColor = [UIColor colorWithWhite:.22 alpha:1].CGColor;
    [self.btnPrev setTitle:@"⏮ PREV" forState:UIControlStateNormal];
    self.btnPrev.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [self.btnPrev setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [self addSubview:self.btnPrev];

    self.btnPlay = [UIButton buttonWithType:UIButtonTypeCustom];
    self.btnPlay.frame = CGRectMake(118, 184, 138, 52);
    self.btnPlay.backgroundColor = [UIColor colorWithRed:.0 green:.72 blue:.40 alpha:1];
    self.btnPlay.layer.cornerRadius = 12;
    self.btnPlay.layer.borderWidth = 1.2;
    self.btnPlay.layer.borderColor = [UIColor colorWithRed:.2 green:.9 blue:.5 alpha:1].CGColor;
    [self.btnPlay setTitle:@"▶  PLAY" forState:UIControlStateNormal];
    self.btnPlay.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    [self.btnPlay setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [self addSubview:self.btnPlay];

    self.btnNext = [UIButton buttonWithType:UIButtonTypeCustom];
    self.btnNext.frame = CGRectMake(268, 184, 86, 52);
    self.btnNext.backgroundColor = [UIColor colorWithWhite:.12 alpha:1];
    self.btnNext.layer.cornerRadius = 12;
    self.btnNext.layer.borderWidth = 1.0;
    self.btnNext.layer.borderColor = [UIColor colorWithWhite:.22 alpha:1].CGColor;
    [self.btnNext setTitle:@"NEXT ⏭" forState:UIControlStateNormal];
    self.btnNext.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [self.btnNext setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [self addSubview:self.btnNext];

    // Quick Audio buttons (2026 Liquid Glass)
    self.btnEQ = [UIButton buttonWithType:UIButtonTypeCustom];
    self.btnEQ.frame = CGRectMake(20, 250, 160, 44);
    self.btnEQ.backgroundColor = [UIColor colorWithRed:0.072 green:0.092 blue:0.130 alpha:0.95];
    self.btnEQ.layer.cornerRadius = 11;
    self.btnEQ.layer.borderWidth = 0.9;
    self.btnEQ.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    [self.btnEQ setImage:TRDGlassIcon(18, 22.0, [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
    self.btnEQ.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 7);
    [self.btnEQ setTitle:@"JBL EQ" forState:UIControlStateNormal];
    self.btnEQ.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
    [self.btnEQ setTitleColor:[UIColor colorWithWhite:0.96 alpha:1.0] forState:UIControlStateNormal];
    [self addSubview:self.btnEQ];

    self.btnRadio = [UIButton buttonWithType:UIButtonTypeCustom];
    self.btnRadio.frame = CGRectMake(194, 250, 160, 44);
    self.btnRadio.backgroundColor = [UIColor colorWithRed:0.072 green:0.092 blue:0.130 alpha:0.95];
    self.btnRadio.layer.cornerRadius = 11;
    self.btnRadio.layer.borderWidth = 0.9;
    self.btnRadio.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    [self.btnRadio setImage:TRDGlassIcon(16, 22.0, [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
    self.btnRadio.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 7);
    [self.btnRadio setTitle:@"RADIO" forState:UIControlStateNormal];
    self.btnRadio.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
    [self.btnRadio setTitleColor:[UIColor colorWithWhite:0.96 alpha:1.0] forState:UIControlStateNormal];
    [self addSubview:self.btnRadio];

    // Transparent tap target across artwork + song title + source badge to choose music
    self.btnChooseMusic = [UIButton buttonWithType:UIButtonTypeCustom];
    self.btnChooseMusic.frame = CGRectMake(12, 8, 346, 136);
    self.btnChooseMusic.backgroundColor = [UIColor clearColor];
    self.btnChooseMusic.layer.cornerRadius = 14;
    self.btnChooseMusic.showsTouchWhenHighlighted = YES;
    self.btnChooseMusic.accessibilityLabel = @"Choose your music";
    [self addSubview:self.btnChooseMusic];
  }
  return self;
}
@end

@interface TRDCarPlayTelemetryWidget : UIView
@property (nonatomic, strong) UILabel *speedLabel;
@property (nonatomic, strong) UILabel *speedUnitLabel;
@property (nonatomic, strong) UIButton *speedLimitBadge;
@property (nonatomic, strong) UILabel *compassLabel;
@property (nonatomic, strong) UILabel *batteryHeaderLabel;
@property (nonatomic, strong) UIView *batteryBarTrack;
@property (nonatomic, strong) UIView *batteryBarFill;
@property (nonatomic, strong) UIView *hvPowerTrack;
@property (nonatomic, strong) UIView *hvPowerFill;
@property (nonatomic, strong) UILabel *hvPowerLabel;
@property (nonatomic, strong) UILabel *batteryStatusLabel;
@property (nonatomic, strong) UILabel *thermalsRowLabel;
@property (nonatomic, strong) UILabel *tripMetricsLabel;
@property (nonatomic, strong) UIButton *rearCamBtn;
@property (nonatomic, strong) UIButton *exitBtn;
@end

@implementation TRDCarPlayTelemetryWidget
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor colorWithRed:0.043 green:0.055 blue:0.078 alpha:0.96];
    self.layer.cornerRadius = 22;
    self.layer.borderWidth = 0.9;
    self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    self.clipsToBounds = YES;

    // Header
    UILabel *head = [[UILabel alloc] initWithFrame:CGRectMake(20, 12, 334, 16)];
    head.font = [UIFont boldSystemFontOfSize:11];
    head.textColor = [UIColor colorWithRed:.35 green:.92 blue:.45 alpha:1];
    head.text = @"PRIUS DYNAMICS \u2022 SAFETY ASSIST";
    [self addSubview:head];

    // Digital Speed Display
    self.speedLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 32, 120, 60)];
    self.speedLabel.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:62] ?: [UIFont boldSystemFontOfSize:62];
    self.speedLabel.textColor = [UIColor whiteColor];
    self.speedLabel.text = @"0";
    [self addSubview:self.speedLabel];

    self.speedUnitLabel = [[UILabel alloc] initWithFrame:CGRectMake(144, 44, 140, 20)];
    self.speedUnitLabel.font = [UIFont boldSystemFontOfSize:13];
    self.speedUnitLabel.textColor = [UIColor colorWithRed:0 green:.85 blue:1 alpha:1];
    self.speedUnitLabel.text = @"km/h \u2022 GPS LIVE";
    [self addSubview:self.speedUnitLabel];

    self.compassLabel = [[UILabel alloc] initWithFrame:CGRectMake(144, 66, 130, 22)];
    self.compassLabel.font = [UIFont boldSystemFontOfSize:10.5];
    self.compassLabel.textColor = [UIColor colorWithWhite:.8 alpha:1];
    self.compassLabel.backgroundColor = [UIColor colorWithWhite:.15 alpha:1];
    self.compassLabel.layer.cornerRadius = 6;
    self.compassLabel.clipsToBounds = YES;
    self.compassLabel.textAlignment = NSTextAlignmentCenter;
    self.compassLabel.text = @"N 018\u00b0 \u2022 GPS 3D LOCK";
    [self addSubview:self.compassLabel];

    self.speedLimitBadge = [UIButton buttonWithType:UIButtonTypeCustom];
    self.speedLimitBadge.frame = CGRectMake(314, 40, 36, 36);
    self.speedLimitBadge.backgroundColor = [UIColor colorWithRed:.85 green:.05 blue:.10 alpha:.18];
    self.speedLimitBadge.layer.cornerRadius = 18;
    self.speedLimitBadge.layer.borderWidth = 2.5;
    self.speedLimitBadge.layer.borderColor = [UIColor colorWithRed:.95 green:.10 blue:.15 alpha:.9].CGColor;
    [self.speedLimitBadge setTitle:@"90" forState:UIControlStateNormal];
    [self.speedLimitBadge setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.speedLimitBadge.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [self addSubview:self.speedLimitBadge];

    // Hybrid Battery Section
    self.batteryHeaderLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 102, 220, 16)];
    self.batteryHeaderLabel.font = [UIFont boldSystemFontOfSize:10.5];
    self.batteryHeaderLabel.textColor = [UIColor colorWithWhite:.6 alpha:1];
    self.batteryHeaderLabel.text = @"HYBRID BATTERY TRACTION";
    [self addSubview:self.batteryHeaderLabel];

    self.batteryStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(230, 100, 124, 18)];
    self.batteryStatusLabel.font = [UIFont boldSystemFontOfSize:12];
    self.batteryStatusLabel.textColor = [UIColor colorWithRed:.2 green:.95 blue:.5 alpha:1];
    self.batteryStatusLabel.textAlignment = NSTextAlignmentRight;
    self.batteryStatusLabel.text = @"76% (EV READY)";
    [self addSubview:self.batteryStatusLabel];

    self.batteryBarTrack = [[UIView alloc] initWithFrame:CGRectMake(20, 122, 334, 12)];
    self.batteryBarTrack.backgroundColor = [UIColor colorWithWhite:.12 alpha:1];
    self.batteryBarTrack.layer.cornerRadius = 6;
    self.batteryBarTrack.clipsToBounds = YES;
    [self addSubview:self.batteryBarTrack];

    self.batteryBarFill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 334 * 0.76, 12)];
    self.batteryBarFill.backgroundColor = [UIColor colorWithRed:.0 green:.85 blue:.45 alpha:1];
    [self.batteryBarTrack addSubview:self.batteryBarFill];

    // Luxury OS 2027 Live HV Power Bar (CHG Green <-> EV Cyan <-> PWR Red)
    self.hvPowerTrack = [[UIView alloc] initWithFrame:CGRectMake(20, 91, 244, 6)];
    self.hvPowerTrack.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    self.hvPowerTrack.layer.cornerRadius = 3;
    self.hvPowerTrack.clipsToBounds = YES;
    [self addSubview:self.hvPowerTrack];

    UIView *hvMid = [[UIView alloc] initWithFrame:CGRectMake(121, 0, 2, 6)];
    hvMid.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    [self.hvPowerTrack addSubview:hvMid];

    self.hvPowerFill = [[UIView alloc] initWithFrame:CGRectMake(122, 0, 0, 6)];
    self.hvPowerFill.backgroundColor = [UIColor colorWithRed:0.15 green:0.90 blue:1.0 alpha:1.0];
    [self.hvPowerTrack addSubview:self.hvPowerFill];

    self.hvPowerLabel = [[UILabel alloc] initWithFrame:CGRectMake(268, 86, 86, 14)];
    self.hvPowerLabel.font = [UIFont boldSystemFontOfSize:10.0];
    self.hvPowerLabel.textAlignment = NSTextAlignmentRight;
    self.hvPowerLabel.textColor = [UIColor colorWithRed:0.20 green:0.90 blue:1.0 alpha:1.0];
    self.hvPowerLabel.text = @"EV 0.0 kW";
    [self addSubview:self.hvPowerLabel];

    // Thermals row
    self.thermalsRowLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 142, 334, 22)];
    self.thermalsRowLabel.font = [UIFont boldSystemFontOfSize:10.5];
    self.thermalsRowLabel.textColor = [UIColor colorWithWhite:0.8 alpha:1];
    self.thermalsRowLabel.text = @"Coolant: 88\u00b0C  \u2022  A/C: 24.5\u00b0C  \u2022  12V: 13.8V";
    [self addSubview:self.thermalsRowLabel];

    // Trip Metrics
    self.tripMetricsLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 168, 334, 54)];
    self.tripMetricsLabel.numberOfLines = 2;
    self.tripMetricsLabel.font = [UIFont boldSystemFontOfSize:13.5];
    self.tripMetricsLabel.adjustsFontSizeToFitWidth = YES;
    self.tripMetricsLabel.minimumScaleFactor = 0.85;
    self.tripMetricsLabel.textColor = [UIColor whiteColor];
    self.tripMetricsLabel.text = @"\U0001F4CD \u0e23\u0e30\u0e22\u0e30\u0e17\u0e32\u0e07\u0e17\u0e23\u0e34\u0e1b: 24.6 km  \u2022  \u0e2d\u0e31\u0e15\u0e23\u0e32\u0e2a\u0e34\u0e49\u0e19\u0e40\u0e1b\u0e25\u0e37\u0e2d\u0e07: 24.2 km/L\n\u0e04\u0e48\u0e32\u0e19\u0e49\u0e33\u0e21\u0e31\u0e19 (GSH95): \u0e3f 38.50  \u2022  \u0e27\u0e34\u0e48\u0e07\u0e15\u0e48\u0e2d\u0e44\u0e14\u0e49: ~520 km";
    [self addSubview:self.tripMetricsLabel];

    // Rear Camera Button (2026 Liquid Glass)
    self.rearCamBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.rearCamBtn.frame = CGRectMake(20, 230, 334, 54);
    self.rearCamBtn.backgroundColor = [UIColor colorWithRed:0.072 green:0.092 blue:0.130 alpha:0.95];
    self.rearCamBtn.layer.cornerRadius = 14;
    self.rearCamBtn.layer.borderWidth = 0.9;
    self.rearCamBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
    [self.rearCamBtn setImage:TRDGlassIcon(25, 26.0, [UIColor colorWithRed:0.35 green:0.88 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
    self.rearCamBtn.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 9);
    [self.rearCamBtn setTitle:@"REAR / BLIND CAM" forState:UIControlStateNormal];
    self.rearCamBtn.titleLabel.font = [UIFont boldSystemFontOfSize:14.5];
    [self.rearCamBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [self addSubview:self.rearCamBtn];

    // Return to Cockpit Button (2026 Liquid Glass)
    self.exitBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.exitBtn.frame = CGRectMake(20, 294, 334, 46);
    self.exitBtn.backgroundColor = [UIColor colorWithRed:0.18 green:0.05 blue:0.07 alpha:0.95];
    self.exitBtn.layer.cornerRadius = 12;
    self.exitBtn.layer.borderWidth = 0.9;
    self.exitBtn.layer.borderColor = [UIColor colorWithRed:0.95 green:0.30 blue:0.34 alpha:0.50].CGColor;
    [self.exitBtn setImage:TRDGlassIcon(19, 22.0, [UIColor colorWithRed:1.0 green:0.44 blue:0.46 alpha:1.0]) forState:UIControlStateNormal];
    self.exitBtn.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 8);
    [self.exitBtn setTitle:@"RETURN TO COCKPIT" forState:UIControlStateNormal];
    self.exitBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    [self.exitBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.85 blue:0.85 alpha:1.0] forState:UIControlStateNormal];
    [self addSubview:self.exitBtn];
  }
  return self;
}
@end

static void TRDSendMediaRemoteExternal(int cmd, void (^fallback)(void)){
 static Boolean (*mrSend)(int,id);
 static void (*mrOwner)(dispatch_queue_t,void (^)(int));
 static dispatch_once_t once;
 dispatch_once(&once,^{
  mrSend=dlsym(RTLD_DEFAULT,"MRMediaRemoteSendCommand");
  mrOwner=dlsym(RTLD_DEFAULT,"MRMediaRemoteGetNowPlayingApplicationPID");
 });
 if(!mrSend){if(fallback)fallback();return;}
 if(!mrOwner){if(!mrSend(cmd,nil)&&fallback)fallback();return;}
 pid_t selfPid=getpid();
 mrOwner(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(int pid){
  if(pid<=0||pid==selfPid)return;
  if(!mrSend(cmd,nil)&&fallback)dispatch_async(dispatch_get_main_queue(),fallback);
 });
}

@interface TRDFrontGestureEngine : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate> {
 float _baseLuma[96];
 float _prevLuma[96];
 BOOL _hasPrev;
 int _warmupFrames;
 BOOL _mustUncoverFirst;
 int _uncoveredFrames;
 CFAbsoluteTime _waveStartAt;
 int _peakMotion;
 CFAbsoluteTime _holdStartAt;
 BOOL _holdFired;
 float _startCX;
 float _lastCX;
 CFAbsoluteTime _leftPeakAt;
 CFAbsoluteTime _rightPeakAt;
 CFAbsoluteTime _lastSampleAt;
 CFAbsoluteTime _cooldownUntil;
 NSUInteger _frameIdx;
 float _smoothAmbient;
 float _prevMeanLuma;
}
@property (nonatomic, strong) AVCaptureSession *session;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) void (^onWaveNext)(void);
@property (nonatomic, copy) void (^onWavePrev)(void);
@property (nonatomic, copy) void (^onPlayPause)(void);
@property (nonatomic, copy) void (^onHoldVoiceSearch)(void);
+(instancetype)sharedEngine;
+(BOOL)isEnabledByUser;
-(void)startIfEnabled;
-(void)ensureRunning;
-(void)cooldownFor:(NSTimeInterval)seconds;
-(void)stop;
@end

@implementation TRDFrontGestureEngine
+(instancetype)sharedEngine{
 static TRDFrontGestureEngine *s=nil;
 static dispatch_once_t once;
 dispatch_once(&once,^{ s=[[TRDFrontGestureEngine alloc]init]; });
 return s;
}
// Enabled by default; user can toggle OFF anytime in CAR SETTINGS ("TRDFrontGestureDisabled")
+(BOOL)isEnabledByUser{
 return ![[NSUserDefaults standardUserDefaults] boolForKey:@"TRDFrontGestureDisabled"];
}
-(instancetype)init{
 if((self=[super init])){
  _queue=dispatch_queue_create("com.codex.cardash.frontgesture",DISPATCH_QUEUE_SERIAL);
  _smoothAmbient=-1.0f;
  _warmupFrames=16;
  _mustUncoverFirst=YES;
  [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(handleSessionEvent:) name:AVCaptureSessionInterruptionEndedNotification object:nil];
  [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(handleSessionEvent:) name:AVCaptureSessionRuntimeErrorNotification object:nil];
 }
 return self;
}
-(void)cooldownFor:(NSTimeInterval)seconds{
 dispatch_async(_queue,^{
  CFAbsoluteTime target = CFAbsoluteTimeGetCurrent() + seconds;
  if(target > _cooldownUntil) _cooldownUntil = target;
  _mustUncoverFirst = YES;
  _uncoveredFrames = 0;
  _holdStartAt = 0;
  _holdFired = NO;
  _waveStartAt = 0;
 });
}
-(void)handleSessionEvent:(NSNotification *)note{
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.35*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
  if([UIApplication sharedApplication].applicationState==UIApplicationStateActive && [TRDFrontGestureEngine isEnabledByUser]){
   [self ensureRunning];
  }
 });
}
-(void)ensureRunning{
 if(![TRDFrontGestureEngine isEnabledByUser])return;
 UIInterfaceOrientation uiOri=[NSThread isMainThread]?[UIApplication sharedApplication].statusBarOrientation:UIInterfaceOrientationLandscapeRight;
 dispatch_async(_queue,^{
  CFAbsoluteTime now=CFAbsoluteTimeGetCurrent();
  if(!self.session){
   dispatch_async(dispatch_get_main_queue(),^{ [self startIfEnabled]; });
   return;
  }
  if(!self.session.isRunning || (_lastSampleAt > 0 && (now - _lastSampleAt) > 3.0)){
   if(self.session.isRunning)[self.session stopRunning];
   AVCaptureVideoDataOutput *out=self.session.outputs.firstObject;
   AVCaptureConnection *conn=[out isKindOfClass:[AVCaptureVideoDataOutput class]]?[out connectionWithMediaType:AVMediaTypeVideo]:nil;
   if(conn && conn.isVideoOrientationSupported){
    conn.videoOrientation=(uiOri==UIInterfaceOrientationLandscapeLeft)?AVCaptureVideoOrientationLandscapeLeft:AVCaptureVideoOrientationLandscapeRight;
   }
   _hasPrev=NO;
   _warmupFrames=16;
   _mustUncoverFirst=YES;
   _uncoveredFrames=0;
   _waveStartAt=0;
   _holdStartAt=0;
   _holdFired=NO;
   _lastSampleAt=now;
   [self.session startRunning];
  }
 });
}
-(void)startIfEnabled{
 if(![TRDFrontGestureEngine isEnabledByUser]){
  [self stop];
  return;
 }
 UIInterfaceOrientation uiOri=[NSThread isMainThread]?[UIApplication sharedApplication].statusBarOrientation:UIInterfaceOrientationLandscapeRight;
 dispatch_async(_queue,^{
  if(self.session){
   if(!self.session.isRunning){
    _hasPrev=NO;
    _warmupFrames=16;
    _mustUncoverFirst=YES;
    _uncoveredFrames=0;
    _holdStartAt=0;
    _holdFired=NO;
    [self.session startRunning];
   }
   return;
  }
  AVCaptureDevice *front=nil;
  for(AVCaptureDevice *d in [AVCaptureDevice devicesWithMediaType:AVMediaTypeVideo]){
   if(d.position==AVCaptureDevicePositionFront){front=d;break;}
  }
  if(!front)return;
  NSError *err=nil;
  AVCaptureDeviceInput *input=[AVCaptureDeviceInput deviceInputWithDevice:front error:&err];
  if(!input||err)return;
  AVCaptureSession *sess=[[AVCaptureSession alloc]init];
  if([sess respondsToSelector:@selector(setAutomaticallyConfiguresApplicationAudioSession:)]){
   sess.automaticallyConfiguresApplicationAudioSession=NO;
  }
  [sess beginConfiguration];
  if([sess canSetSessionPreset:AVCaptureSessionPresetLow]){
   sess.sessionPreset=AVCaptureSessionPresetLow;
  }
  if([sess canAddInput:input])[sess addInput:input];
  AVCaptureVideoDataOutput *out=[[AVCaptureVideoDataOutput alloc]init];
  out.alwaysDiscardsLateVideoFrames=YES;
  out.videoSettings=@{(id)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)};
  [out setSampleBufferDelegate:self queue:self.queue];
  if([sess canAddOutput:out])[sess addOutput:out];
  AVCaptureConnection *conn=[out connectionWithMediaType:AVMediaTypeVideo];
  if(conn){
   if(conn.isVideoOrientationSupported){
    conn.videoOrientation=(uiOri==UIInterfaceOrientationLandscapeLeft)?AVCaptureVideoOrientationLandscapeLeft:AVCaptureVideoOrientationLandscapeRight;
   }
   if(conn.isVideoMirroringSupported){
    conn.automaticallyAdjustsVideoMirroring=NO;
    conn.videoMirrored=YES;
   }
  }
  [sess commitConfiguration];
  // Set exposure ONCE at creation — NEVER call lockForConfiguration inside captureOutput (prevents mediaserverd hang!)
  if([front lockForConfiguration:nil]){
   if([front isExposureModeSupported:AVCaptureExposureModeContinuousAutoExposure]){
    front.exposureMode=AVCaptureExposureModeContinuousAutoExposure;
   }
   front.activeVideoMinFrameDuration=CMTimeMake(1,15);
   front.activeVideoMaxFrameDuration=CMTimeMake(1,10);
   [front unlockForConfiguration];
  }
  _hasPrev=NO;
  _warmupFrames=16;
  _mustUncoverFirst=YES;
  _uncoveredFrames=0;
  _waveStartAt=0;
  _holdStartAt=0;
  _holdFired=NO;
  _lastSampleAt=CFAbsoluteTimeGetCurrent();
  self.session=sess;
  [sess startRunning];
 });
}
-(void)stop{
 dispatch_async(_queue,^{
  if(self.session && self.session.isRunning){
   [self.session stopRunning];
  }
  self.session=nil; // Release AVCaptureSession & mediaserverd buffers completely when stopped!
  _hasPrev=NO;
  _warmupFrames=16;
  _mustUncoverFirst=YES;
  _uncoveredFrames=0;
  _waveStartAt=0;
  _holdStartAt=0;
  _holdFired=NO;
 });
}
-(void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer fromConnection:(AVCaptureConnection *)connection{
 CVImageBufferRef pix=CMSampleBufferGetImageBuffer(sampleBuffer);
 if(!pix)return;
 if(CVPixelBufferLockBaseAddress(pix,kCVPixelBufferLock_ReadOnly)!=kCVReturnSuccess)return;
 size_t w=CVPixelBufferGetWidthOfPlane(pix,0);
 size_t h=CVPixelBufferGetHeightOfPlane(pix,0);
 size_t bpr=CVPixelBufferGetBytesPerRowOfPlane(pix,0);
 const uint8_t *base=(const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pix,0);
 if(!base||w<24||h<16){CVPixelBufferUnlockBaseAddress(pix,kCVPixelBufferLock_ReadOnly);return;}

 float cur[96];
 float sumLuma=0;
 int idx=0;
 for(int gy=0;gy<8;gy++){
  size_t py=(h*(gy*2+1))/16;
  const uint8_t *row=base+py*bpr;
  for(int gx=0;gx<12;gx++){
   size_t px=(w*(gx*2+1))/24;
   float v=(float)row[px];
   cur[idx++]=v;
   sumLuma+=v;
  }
 }
 CVPixelBufferUnlockBaseAddress(pix,kCVPixelBufferLock_ReadOnly);

 float meanLuma=sumLuma/96.0f;
 _lastSampleAt=CFAbsoluteTimeGetCurrent();
 _frameIdx++;
 if(!_hasPrev || _warmupFrames > 0){
  if(_warmupFrames > 0) _warmupFrames--;
  for(int i=0;i<96;i++){_prevLuma[i]=cur[i];_baseLuma[i]=cur[i];}
  _hasPrev=YES;
  _smoothAmbient=meanLuma;
  _prevMeanLuma=meanLuma;
  return;
 }

 float globalShift = meanLuma - _prevMeanLuma;
 _prevMeanLuma = meanLuma;
 float ambEst = (_smoothAmbient > 0.0f) ? _smoothAmbient : meanLuma;
 BOOL isNightCabin = (ambEst < 30.0f);
 // Responsive near-field driver-zone thresholds (gx >= 3 masks out left passenger seat!)
 float dmThresh = isNightCabin ? MAX(8.0f, 5.0f + ambEst * 0.28f) : 17.0f;
 float totalWThresh = isNightCabin ? MAX(95.0f, ambEst * 4.5f) : 185.0f;
 int minStartCells = isNightCabin ? 8 : 10;
 int minWavePeak = isNightCabin ? 14 : 18;
 int edgeHitMin = 3;

 int motionCells=0;
 int rowHitMask=0;
 int leftEdgeHits=0, rightEdgeHits=0;
 int darkCells=0;
 float ambRef = (_smoothAmbient > 8.0f) ? _smoothAmbient : meanLuma;
 float darkCellCut = MAX(20.0f, ambRef * 0.62f);
 float spatialVarSum = 0.0f;
 float weightedX=0.0f, totalW=0.0f;
 for(int i=0;i<96;i++){
  int gx = i % 12;
  int gy = i / 12;
  spatialVarSum += fabsf(cur[i] - meanLuma);
  if(cur[i] <= darkCellCut) darkCells++;
  // Illumination-invariant motion: subtract global brightness shift so passing streetlights / shadows NEVER trigger swipes!
  float dm=fabsf((cur[i]-_prevLuma[i]) - globalShift);
  _prevLuma[i]=cur[i];
  // RHD Prius (steering wheel Right, Lightning port Right -> front lens on Left bezel):
  // Columns gx = 0..2 look straight into the Left Passenger Seat — ignore them for swipe motion!
  if(gx < 3) continue;
  if(dm>=dmThresh){
   motionCells++;
   rowHitMask |= (1 << gy);
   float normDriverX = (float)(gx - 3) / 8.0f; // 0.0 = center-inner, 1.0 = driver right side
   weightedX += normDriverX * dm;
   totalW += dm;
   if(gx <= 5) leftEdgeHits++;
   else if(gx >= 8) rightEdgeHits++;
  }
 }
 int activeRows = __builtin_popcount((unsigned int)rowHitMask);

 if(motionCells <= 2 && _holdStartAt == 0){
  for(int i=0;i<96;i++) _baseLuma[i]=_baseLuma[i]*0.88f + cur[i]*0.12f;
  if(!_mustUncoverFirst){
   _smoothAmbient=(_smoothAmbient<0)?meanLuma:(_smoothAmbient*0.88f + meanLuma*0.12f);
  }
 }

 CFAbsoluteTime now=CFAbsoluteTimeGetCurrent();
 if(now < _cooldownUntil){
  _waveStartAt=0;
  _holdStartAt=0;
  _holdFired=NO;
  return;
 }

 // Close palm cover (~1-6 cm directly over camera lens):
 // Works even when Auto-Exposure boosts gain on skin because an out-of-focus palm has low spatial contrast!
 float avgContrast = spatialVarSum / 96.0f;
 BOOL flatClosePalm = (avgContrast < 14.0f && (meanLuma < ambRef * 0.95f || darkCells >= 24));
 BOOL darkDrop = (ambRef >= 12.0f && darkCells >= 38 && meanLuma < ambRef * 0.68f) || (darkCells >= 50 && meanLuma < 20.0f && ambRef > 12.0f);
 BOOL darkCover = (darkDrop || flatClosePalm);

 if(_mustUncoverFirst){
  if(!darkCover && darkCells < 34){
   if(++_uncoveredFrames >= 3) _mustUncoverFirst = NO;
  } else {
   _uncoveredFrames = 0;
  }
 }

 // 1) Close Hand Cover (~1-6 cm over front camera) -> Play/Pause ONLY (NEVER fall through into swipe!)
 if(!_mustUncoverFirst && darkCover){
  _waveStartAt = 0;
  _peakMotion = 0;
  _leftPeakAt = 0;
  _rightPeakAt = 0;
  if(_holdStartAt == 0){
   _holdStartAt = now;
   _holdFired = NO;
  } else if(!_holdFired && (now - _holdStartAt) >= 0.26){
   _holdFired = YES;
   _mustUncoverFirst = YES;
   _uncoveredFrames = 0;
   _cooldownUntil = now + 1.5;
   void (^cb)(void) = self.onPlayPause;
   if(cb) dispatch_async(dispatch_get_main_queue(), cb);
  }
  return;
 } else if(_holdStartAt > 0){
  _holdStartAt = 0;
  _holdFired = NO;
 }

 // 2) Near-Field Driver-Side Hand Swipe (gx=3..11) -> Prev / Next Track ONLY!
 if(motionCells >= minStartCells && activeRows >= 3 && totalW > totalWThresh){
  float cx = weightedX / totalW;
  if(_waveStartAt==0){
   _waveStartAt=now;
   _peakMotion=motionCells;
   _startCX=cx;
   _lastCX=cx;
   _leftPeakAt=(leftEdgeHits>=edgeHitMin)?now:0;
   _rightPeakAt=(rightEdgeHits>=edgeHitMin)?now:0;
  } else {
   if(motionCells>_peakMotion)_peakMotion=motionCells;
   _lastCX=cx;
   if(leftEdgeHits>=edgeHitMin && _leftPeakAt==0)_leftPeakAt=now;
   if(rightEdgeHits>=edgeHitMin && _rightPeakAt==0)_rightPeakAt=now;
  }
  if((now-_waveStartAt)>0.68){_waveStartAt=0;_peakMotion=0;_leftPeakAt=0;_rightPeakAt=0;}
 }else if(_waveStartAt>0 && motionCells<=5){
  double dur=now-_waveStartAt;
  int peak=_peakMotion;
  float deltaX=_lastCX - _startCX;
  CFAbsoluteTime lAt=_leftPeakAt, rAt=_rightPeakAt;
  _waveStartAt=0;
  _peakMotion=0;
  _leftPeakAt=0;
  _rightPeakAt=0;
  BOOL crossedFullSpan = (lAt > 0 && rAt > 0 && fabs(rAt - lAt) >= 0.018);
  if(dur>=0.05 && dur<=0.65 && peak>=minWavePeak && (crossedFullSpan || fabsf(deltaX)>=0.28f)){
   BOOL goNext = crossedFullSpan ? (rAt > lAt) : (deltaX > 0);
   _cooldownUntil=now+1.55;
   if(goNext){
    void (^cb)(void)=self.onWaveNext;
    if(cb)dispatch_async(dispatch_get_main_queue(),cb);
   } else {
    void (^cb)(void)=self.onWavePrev;
    if(cb)dispatch_async(dispatch_get_main_queue(),cb);
   }
  }
 }
}
@end

@interface Dashboard:UIViewController<CLLocationManagerDelegate,UIGestureRecognizerDelegate,UIWebViewDelegate>
@property (nonatomic, strong) TRDCarPlayMediaWidget *carplayMediaWidget;
@property (nonatomic, strong) TRDCarPlayTelemetryWidget *carplayTelemetryWidget;
-(void)showGestureToast:(NSString *)msg;
-(void)voiceMusicTapped;


@property (nonatomic, strong) TRDAnalogSpeedoDial *homeSpeedoDial, *driveSpeedoDial;
@property (nonatomic, strong) TRDVerticalShifterView *driveShifter;
@property (nonatomic, strong) TRDHybridPowerMeterView *drivePowerMeter;
@property (nonatomic, strong) TRD3DPerspectiveGridView *drive3DGrid;
@property (nonatomic, strong) UIView *homeAiEcoCard, *homeThermalsCard;
@property (nonatomic, strong) UIView *driveClockCard, *driveBatteryCard, *driveTripCard;
@property (nonatomic, strong) UIButton *driveEqBtn, *driveExitBtn;
@property (nonatomic, assign) NSInteger activeTripSlot;
@property (nonatomic, assign) double lastSlotMeters, lastSlotSeconds, lastSlotFuel, lastSlotCost;
@property (nonatomic, strong) NSMutableDictionary *dailyHistoryCache;
@property (nonatomic, strong) NSDate *lastDailyHistoryWriteAt;
@property (nonatomic, assign) BOOL sessionLoggedToday;
@property (nonatomic, assign) NSInteger activeSummaryTab;
@property (nonatomic, assign) BOOL lowFuelStage1Alerted, lowFuelStage2Alerted;
@property (nonatomic, assign) NSInteger lowFuelConfirmTicks;
@property (nonatomic, strong) UIView *lowFuelBanner;
@property (nonatomic, strong) AVAudioPlayer *alarmAudioPlayer;
@property (nonatomic, copy) NSString *nearestStationName, *nearestStationAddress;
@property (nonatomic, assign) double nearestStationKm, nearestStationLat, nearestStationLon;
@property (nonatomic, copy) NSString *pendingMapJS;
-(void)homeTripSlotTapped:(UIButton *)btn;
-(void)selectTripSlot:(UIButton *)btn;
-(void)refreshDriveTripDisplay;
-(void)syncTripSlotsDelta:(BOOL)forceDiskFlush;
-(NSDictionary *)loadTripSlot:(NSInteger)slot;
-(void)resetTripSlot:(NSInteger)slot;
-(double)effectiveFuelKmPerL;
-(double)estimatedRangeKmForFuelLiters:(double)fuelL;
-(void)updateHeadlightBeamsUI:(TRDOBDClient *)obd;


@property (nonatomic, strong) UILabel *topClockLabel;
@property (nonatomic, strong) UIButton *obdStatusPill, *dayNightPill, *thaiVoicePill, *settingsPill, *helpPill, *voicePill, *cachePill;
-(void)layoutFloatingMicInBounds:(CGRect)b;
-(void)dragFloatingMic:(UIPanGestureRecognizer *)pan;
-(void)layoutFloatingCacheInBounds:(CGRect)b;
-(void)dragFloatingCache:(UIPanGestureRecognizer *)pan;
-(void)clearAppCacheTapped;
@property (nonatomic, strong) UILabel *voiceBanner;
@property (nonatomic, strong) AVAudioEngine *voiceEngine;
@property (nonatomic, strong) SFSpeechRecognizer *speechRecognizer;
@property (nonatomic, strong) SFSpeechAudioBufferRecognitionRequest *speechRequest;
@property (nonatomic, strong) SFSpeechRecognitionTask *speechTask;
@property (nonatomic, copy) NSString *voiceLastTranscript;
@property (nonatomic, assign) BOOL voiceListening;
@property (nonatomic, assign) NSUInteger voiceSessionGen;
@property (nonatomic, strong) UIView *readyPill, *gearBadge;
@property (nonatomic, strong) NSMutableArray *gearButtons, *driveModePills;
@property (nonatomic, strong) TRD14BlockGraphView *blockGraphView;
@property (nonatomic, strong) UIView *frontMotorBox, *rearBatteryBox, *flowBeamLine;
@property (nonatomic, strong) UIView *featureExplanationBanner;
@property (nonatomic, strong) NSTimer *featureExplanationTimer;
@property (nonatomic, strong) TRDCarLightBeamsView *homeCarLightBeams;
@property (nonatomic, strong) TRDDoorDiagramView *doorDiagramView;
-(void)gearButtonTapped:(UIButton *)btn;
-(void)driveModePillTapped:(UIButton *)btn;
-(void)openFeatureHelpMenu;
-(void)showFeatureExplanation:(NSString *)title body:(NSString *)body;
-(void)hideFeatureExplanation;

@property NSString *audioOutput,*audioOutputShort,*audioDevice;
@property float outputVolume;
-(void)refreshAudioRoute;
-(void)audioOutputSettings;
@property NSInteger displayMode;
@property TRDTrip *trip;
@property NSDate *lastTripSavedAt;
@property TRDTripView *tripView;
@property TRDMini *miniPlayer;
@property UIButton *tripButton,*radioButton,*driveTripButton,*driveCameraButton,*offlineMusicBtn,*searchMusicBtn;
-(void)openSearchMusic;
-(void)openOfflineMusicMenu;
@property BOOL hadGPSSpeed;
@property BOOL tripMode;
@property BOOL mapMode;
@property UIView *mapContainer;
@property UIWebView *mapWebView;
-(void)openMap;
-(void)updateMapCar;
-(void)updateMapCarForce:(BOOL)force;
-(void)executeOrQueueMapJS:(NSString *)js;
-(void)openMapToLat:(double)lat lon:(double)lon name:(NSString *)name address:(NSString *)address autoStart:(BOOL)autoStart;
-(void)openCarPlayToLat:(double)lat lon:(double)lon name:(NSString *)name address:(NSString *)address autoStart:(BOOL)autoStart;
-(void)openMapWithSearchQuery:(NSString *)query;
-(void)loadMapHTML;
-(UIWebView *)ensureMapWebView;
-(void)teardownMapWebView;
-(void)openTrip;
-(void)toggleTrip;
-(void)resetTripMenu;
-(void)refreshTrip;
-(void)refreshMini;
-(void)saveTrip;
-(void)miniPlay;
-(void)miniOpen;
-(void)quickPages;
-(void)musicHold:(UILongPressGestureRecognizer *)gesture;
-(void)homeHold:(UILongPressGestureRecognizer *)gesture;
@property BOOL calmDrive,gpsLive;
@property NSArray *statusChips;
@property UIView *statusStrip;
@property NSString *statusWiFi,*statusCar,*statusPower;
-(void)openCamera;
-(void)prepareForExternalAppLaunch;
-(BOOL)launchBundleApp:(NSString *)identifier;
-(void)captureLifecycle;
-(void)applyMotionPolicy;
-(void)refreshStatusStrip;
-(void)toggleCalmDrive;

@property TRDSettingsMenu *settingsSheet;
@property BOOL hasPlaybackRate;
@property BOOL youtubeSource;
@property NSData *artworkData;
@property NSUInteger artworkLen,artworkSig;
@property NSUInteger artworkDecodes,metadataGeneration,commandsPending;
@property BOOL metadataPending;
@property double metadataRequestedAt;
@property NSUInteger memoryWarnings;
-(void)releaseArtwork;

-(void)refreshNowPlaying;
-(void)refreshTransportState;
@property CarWelcome *welcome;
@property BOOL didShowWelcome;
@property BOOL isCarSessionActive;
@property (nonatomic, assign) NSTimeInterval carSessionStartTs;
@property (nonatomic, assign) NSTimeInterval powerOnCandidateTs;
@property (nonatomic, assign) NSTimeInterval lastCarClockTickTs;
@property (nonatomic, assign) BOOL carSessionConfirmed;
-(NSString *)carStartClockString;
-(void)showWelcome;
-(void)previewWelcome;
-(void)showWelcomeWaitingForCar:(BOOL)waitForCar;
-(void)hideWelcome;
-(void)applyDisplaySchedule;
-(void)applyTheme;
-(void)carSettings;
-(void)displaySettings;
-(void)themeSettings;
-(void)soundProfileSettings;
-(void)chooseProfile:(NSString *)bundle title:(NSString *)title;
-(void)screenOff;
-(void)releaseTransientSpeechAudio:(BOOL)stopSpeaking;
-(void)confirmSettingsActionTitle:(NSString *)title message:(NSString *)message confirmTitle:(NSString *)confirmTitle onConfirm:(void(^)(void))onConfirm;
-(void)restoreDisplayBrightness;
@property (nonatomic, strong) UILabel *obdAlertBanner;
@property (nonatomic, strong) NSDate *lastOBDWarnDate;
@property (nonatomic, assign) BOOL pausedMusicForReverse;
@property (nonatomic, assign) NSUInteger reverseAudioGen;
@property (nonatomic, assign) NSInteger reverseAudioSource;
@property (nonatomic, copy) NSString *reverseResumeRadioURL;
@property (nonatomic, copy) NSString *reverseResumeRadioName;
@property (nonatomic, assign) NSTimeInterval lastMapVisibleAt;
@property (nonatomic, assign) BOOL ownsSpeechAudioSession;

@property UIView *navigation;
@property NSArray *navButtons;
@property BOOL musicMode;
@property UIButton *browseMusic;
@property UILabel *musicHeading;
-(void)openMusic;
-(void)browseSource:(NSString *)bundle;
-(void)browseSource:(NSString *)bundle target:(NSString *)target;
-(void)cancelBrowseReturn;
-(void)homePage;
-(void)showMusicSources:(UIButton *)anchor;

@property UIButton *driveEQ;
-(void)openDriveEQ;
-(void)applyEQPreset:(NSString *)presetName;
@property DrivePrius *driveCar;
@property UILabel *trackTime;
@property UIProgressView *trackProgress;
@property double mediaElapsed,mediaDuration,mediaRate;
@property BOOL hasElapsed;
@property NSDate *mediaTimestamp;
@property BOOL driveMode;
@property BOOL manualDriveActive;
@property UIView *driveLeftCard,*driveRightCard;
@property BOOL autoDriveSuppressed;
@property BOOL carplayMode,carplayGridMode;
@property UIView *carplayDock,*carplayMediaCard,*carplayTelemetryCard,*carplayAppGrid,*carplayTurnBanner;
@property UIButton *carplayHomeBtn,*carplayRearCamBtn,*carplayEQBtn;
@property NSMutableArray *carplayDockButtons,*carplayGridButtons;
@property UILabel *carplayClock,*carplayBattery,*carplayWifi;
@property UILabel *carplaySpeedVal,*carplaySpeedUnit,*carplaySpeedLimit,*carplayCompass,*carplayTrip;
@property UILabel *carplayTurnDist,*carplayTurnStreet;
-(void)openCarPlay;
-(void)toggleCarPlayGrid;
-(void)carplayTapMap;
-(void)carplayTapMusic;
-(void)carplayGridMusic;
-(void)carplayGridMap;
-(void)carplayGridTrip;
-(void)carplayGridSettings;
-(void)handleEdgePan:(UIScreenEdgePanGestureRecognizer *)gesture;
@property UISwipeGestureRecognizer *swL,*swR;
@property UIScreenEdgePanGestureRecognizer *edgeR;
-(void)openYouTubeSource;
@property NSDate *movingSince,*stationarySince,*parkedSince;
@property UIButton *driveButton;
@property UIButton *modeButton;
@property UILabel *compassLabel;
@property UIButton *speedLimitBtn;
@property UILabel *energyFlowLabel;
@property NSInteger speedLimit;
-(void)toggleSpeedLimit;
-(void)cycleDriveMode;
@property AudioBars *audioBars;
@property UIImageView *artwork;
@property UILabel *artPlaceholder,*artist,*carStatus;
@property UIView *nowPanel;
@property (nonatomic, strong) UIColor *musicGlowColor;
@property (nonatomic, strong) CAGradientLayer *nowAmbientGlow;
@property (nonatomic, strong) UIView *trackScrubOverlay;
@property (nonatomic, strong) UIButton *queueBtn;
@property (nonatomic, strong) UIView *trackHudBanner;
@property (nonatomic, copy) NSString *lastHudBannerSong;
@property (nonatomic, assign) NSUInteger hudBannerGen;
@property (nonatomic, strong) UIButton *lyricsBtn;
@property (nonatomic, strong) UILabel *lyricsLabel;
@property (nonatomic, assign) BOOL liveLyricsEnabled;
@property (nonatomic, copy) NSString *lyricsTrackKey;
@property (nonatomic, strong) NSArray<NSDictionary *> *syncedLyricsLines;
@property (nonatomic, assign) NSUInteger lyricsFetchGen;
@property (nonatomic, strong) TRDMusicDeckView *musicDeck;
@property (nonatomic, strong) TRDHybridHealthDeckView *hybridHealthDeck;
@property (nonatomic, strong) UIButton *favHeartBtn;
-(void)toggleFavoriteCurrentTrack;
-(void)openFavoritesDeck;
-(void)openMusicDeckAtTab:(NSInteger)tab;
-(void)refreshFavoriteHeartState;
-(void)toggleLiveLyrics;
-(void)fetchLiveLyricsForTitle:(NSString *)title artist:(NSString *)artist;
-(void)updateLiveLyricAtTime:(double)elapsed;
-(void)openUpNextQueue;
-(void)handleTrackScrub:(UIGestureRecognizer *)g;
-(void)applyMusicAmbientGlow:(UIColor *)glow animated:(BOOL)animated;
-(void)showFloatingTrackBanner:(NSString *)title artist:(NSString *)artist artwork:(UIImage *)art badge:(NSString *)badge;
-(void)showVoiceToast:(NSString *)text color:(UIColor *)col autoHide:(NSTimeInterval)delay;
@property UIButton *nightButton;
@property BOOL nightMode;
@property CGFloat dayBrightness;
@property SportPanel *panel;
@property UIImageView *carImage;
@property UIView *carGlow;
@property CLLocationManager *gps;
@property CLLocation *fix;
@property NSString *gpsError;
@property NSUInteger gpsUpdates;
-(void)captureGPSState;
@property UILabel *speed,*unit,*gpsStatus;
@property CAShapeLayer *arc,*progress;
@property UILabel *owner;
@property UILabel *heading,*clock,*date,*network,*song,*hint;
@property NSMutableArray *cards;
@property UIView *controls;
@property NSTimer *timer;
@property BOOL focused;
@property NSTimeInterval navTouchDownAt;
@property NSInteger navTouchDownTag;
@property (nonatomic, weak) UITouch *navTrackingTouch;
@property CGPoint navTouchDownPoint;
@property NSTimeInterval lastNavigationAcceptedAt;
@property NSTimeInterval lastNavigationRejectAt;
@property (nonatomic, copy) NSString *lastNavigationRejectReason;
@property BOOL mapNavigationAuthorized;
@property NSUInteger mapConfirmationGeneration;
@property NSUInteger mapURLRequestGeneration;
@property NSUInteger unplugCheckGeneration;
@property NSTimeInterval lastOBDUIRefreshAt;
@property BOOL obdUIRefreshPending;
@property NSTimeInterval navGuardUntil;
-(void)ensureActiveRunLoopHealth;
-(void)confirmOpenMapDestination:(BOOL)isCarPlay;
-(void)card:(UIButton *)button;
@property UILabel *sourceBadge;
-(void)openActiveSourceApp;
@property UIView *clockHud;
-(void)refreshClockHud;
@property UITapGestureRecognizer *returnTap;
@property NSDateFormatter *clockFormat,*dateFormat;
@property id bluetooth;
@property NSString *notice;
@property NSDate *noticeUntil;
@property NSUInteger ticks;
@property NSString *lastAction;
@property NSDate *lastSpeedWarnDate;
@property UIView *tripSummaryCard;
@property AVPlayer *radioPlayer;
@property NSUInteger radioGeneration;
@property NSString *currentRadioStation;
@property NSString *currentRadioURL;
@property (nonatomic, copy) NSArray *offlineTracks;
@property (nonatomic, assign) NSInteger offlineTrackIndex;
@property (nonatomic, assign) BOOL offlinePlaybackActive;
@property (nonatomic, copy) NSString *currentOfflineArtist;
-(void)playOfflineTrackAtIndex:(NSInteger)index;
-(void)nextOfflineTrack;
-(void)prevOfflineTrack;
-(void)offlineTrackDidFinish:(NSNotification *)note;
-(void)showTripSummary;
-(void)showTripSummaryWithTab:(NSInteger)tabIndex;
-(void)checkLowFuelWarning;
-(void)testLowFuelWarning;
-(void)dismissLowFuelBanner;
-(void)navigateToFoundGasStation;
-(void)batteryStateChanged:(NSNotification *)note;
-(void)hideTripSummary;
-(void)immediateSleepFromTripSummary;
-(void)openRadioStationsMenu;
-(void)playRadio:(NSString *)url name:(NSString *)name;
-(void)openPhoneMenu;
-(void)promptCustomCall;
-(void)callNumber:(NSString *)num;
-(void)showPhoneContinuityGuide;
-(void)speakGoodbyeMessage;
-(void)voiceLanguageSettings;
-(void)topAuxPillTapped;
-(void)updateDrive12VPill;
-(void)openFuelPriceSettings;
@property UIButton *brakeStatusCard;
-(void)openBrakeDiagnosticsMenu;
-(void)refreshBrakeStatus;
@property UIButton *hybridSocCard;
@property TRDHybridEcoBar *hybridEcoBar;
-(void)openHybridDiagnosticsMenu;
-(void)sendHVHealthReportToTelegram;
-(void)openDTCScannerMenu;
-(void)openReverseBeepMenu;
-(void)openMobileCompanionMenu;
-(void)handleMobileCommandPlist;
-(void)handleMobileGPSPlist;
-(void)resolveAndNavigateMobileInput:(NSString *)rawInput autoStart:(BOOL)autoStart;
-(void)openHVThermalHistoryMenu;
-(void)refreshHybridStatus;
-(void)toggleTestHybridSOC;
-(void)obdDataUpdated:(NSNotification *)note;
@property float currentTemperature;
@property NSInteger currentWeatherCode;
@property float currentRainMm;
@property BOOL rainDetected;
@property BOOL hasFetchedWeather;
@property BOOL hotCarSaverEnabled;
@property double serviceIntervalKm;
-(void)fetchWeatherForCoordinate:(CLLocationCoordinate2D)coord;
-(void)trackOdometerUpdates;
-(void)serviceSettings;
-(void)weatherSettings;
@property NSInteger ecoScore;
@property double lastSpeedSample;
@property NSDate *lastSpeedSampleTime;
@property NSInteger harshAccelCount;
@property NSInteger harshBrakeCount;
@property NSDate *lastCameraAlertDate;
@property BOOL hasAlertedBattery80;
-(void)checkSpeedCamerasNearLocation:(CLLocation *)location;
-(void)checkBatteryHealthGuard;
-(void)speakQuickAlert:(NSString *)phrase;
-(void)navigateToNearestGasStation;
-(void)navigateToNearestRestArea;
-(void)openSpeedDial;
-(void)promptSetSpeedDial;
-(void)updateEcoScoreForSpeed:(double)curKmh valid:(BOOL)valid;
@property BOOL isReverseActive;
@property NSTimer *reverseBeepTimer;
-(void)obdGearChanged:(NSNotification *)note;
-(void)handleReverseEngaged;
-(void)handleReverseDisengaged;
-(void)playReverseBeep;
@end

static BOOL TRDExtractLatLonFromText(NSString *text, double *outLat, double *outLon, NSString **outPlaceName);

@interface TRDFastRedirectDelegate : NSObject <NSURLSessionTaskDelegate>
@property (nonatomic, copy) NSString *interceptedURL;
@end
@implementation TRDFastRedirectDelegate
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler {
 double lat = 0, lon = 0;
 NSString *nm = nil;
 NSString *uStr = request.URL.absoluteString ?: @"";
 if (TRDExtractLatLonFromText(uStr, &lat, &lon, &nm)) {
  self.interceptedURL = uStr;
  completionHandler(nil);
  return;
 }
 completionHandler(request);
}
@end

static BOOL TRDExtractLatLonFromText(NSString *text, double *outLat, double *outLon, NSString **outPlaceName) {
 if(!text.length) return NO;
 NSArray *patterns = @[
  @"!3d(-?\\d+\\.\\d+)!4d(-?\\d+\\.\\d+)",
  @"[?&](?:q|query|ll|daddr|destination|center|viewpoint)=(-?\\d+\\.\\d+)(?:,|%2C|\\s)+(-?\\d+\\.\\d+)",
  @"/search/(-?\\d+\\.\\d+)(?:,|%2C|\\+|\\s)+(-?\\d+\\.\\d+)",
  @"@(-?\\d+\\.\\d+),(-?\\d+\\.\\d+)",
  @"(?:^|[\\s(])(-?\\d{1,2}\\.\\d{4,})\\s*,\\s*(-?\\d{1,3}\\.\\d{4,})(?:$|[\\s)])"
 ];
 if(outPlaceName && (!*outPlaceName || (*outPlaceName).length == 0)){
  NSRegularExpression *placeRe = [NSRegularExpression regularExpressionWithPattern:@"/maps/place/([^/@?&]+)" options:NSRegularExpressionCaseInsensitive error:nil];
  NSTextCheckingResult *pm = [placeRe firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
  if(pm && pm.numberOfRanges >= 2){
   NSString *rawP = [text substringWithRange:[pm rangeAtIndex:1]];
   rawP = [[rawP stringByReplacingOccurrencesOfString:@"+" withString:@" "] stringByRemovingPercentEncoding] ?: rawP;
   rawP = [rawP stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
   if(rawP.length > 0 && ![rawP hasPrefix:@"http"]) *outPlaceName = rawP;
  }
 }
 for(NSString *pat in patterns){
  NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pat options:NSRegularExpressionCaseInsensitive error:nil];
  NSTextCheckingResult *m = [re firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
  if(m && m.numberOfRanges >= 3){
   double lat = [[text substringWithRange:[m rangeAtIndex:1]] doubleValue];
   double lon = [[text substringWithRange:[m rangeAtIndex:2]] doubleValue];
   if(fabs(lat) >= 0.5 && fabs(lat) <= 90.0 && fabs(lon) >= 0.5 && fabs(lon) <= 180.0){
    if(outLat) *outLat = lat;
    if(outLon) *outLon = lon;
    return YES;
   }
  }
 }
 return NO;
}

static NSString *TRDExtractYouTubeVideoID(NSString *input) {
 NSString *s = [input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
 if(!s.length) return nil;
 if(s.length == 11){
  NSRegularExpression *idOnly = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9_-]{11}$" options:0 error:nil];
  if([idOnly numberOfMatchesInString:s options:0 range:NSMakeRange(0, s.length)] == 1) return s;
 }
 NSArray *pats = @[
  @"(?:youtu\\.be/|youtube\\.com/(?:shorts/|embed/|live/|v/))([A-Za-z0-9_-]{11})",
  @"[?&]v=([A-Za-z0-9_-]{11})"
 ];
 for(NSString *p in pats){
  NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:p options:NSRegularExpressionCaseInsensitive error:nil];
  NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
  if(m && m.numberOfRanges >= 2) return [s substringWithRange:[m rangeAtIndex:1]];
 }
 return nil;
}

static NSTimeInterval gTRDReverseDisengagedAt = 0;
static NSInteger gTRDReversePendingSrc = 0;

@implementation Dashboard

-(void)homeTripSlotTapped:(UIButton *)btn{
  NSInteger slot = btn.tag - 740;
  if(slot < 0 || slot > 2) slot = 0;
  self.activeTripSlot = slot;
  [[NSUserDefaults standardUserDefaults] setInteger:slot forKey:@"TRDActiveTripSlot"];
  [[NSUserDefaults standardUserDefaults] synchronize];
  [self refreshDriveTripDisplay];
}
-(void)selectTripSlot:(UIButton *)btn{
  NSInteger slot = btn.tag - 840;
  if(slot < 0 || slot > 2) slot = 0;
  self.activeTripSlot = slot;
  [[NSUserDefaults standardUserDefaults] setInteger:slot forKey:@"TRDActiveTripSlot"];
  [[NSUserDefaults standardUserDefaults] synchronize];
  [self refreshDriveTripDisplay];
}
-(NSDictionary *)loadTripSlot:(NSInteger)slot{
  if(slot < 0 || slot > 2) slot = 0;
  NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
  NSString *key = [NSString stringWithFormat:@"TRDTripSlot_%ld", (long)slot];
  NSDictionary *d = [ud dictionaryForKey:key];
  if([d isKindOfClass:[NSDictionary class]]) return d;
  // First-time non-destructive migration: preserve ongoing Trip A & cumulative Odometer in Trip C
  if(slot == 0 && self.trip){
    TRDOBDClient *obd = [TRDOBDClient sharedClient];
    double km = self.trip.meters / 1000.0;
    double fuel = obd.tripFuelUsedLiters;
    double price = (obd.fuelPricePerLiter > 0) ? obd.fuelPricePerLiter : 38.50;
    double cost = (obd.tripFuelCostTHB > 0) ? obd.tripFuelCostTHB : (fuel * price);
    NSDictionary *initA = @{@"km":@(km), @"sec":@(self.trip.seconds), @"fuel":@(fuel), @"cost":@(cost), @"maf":@(obd.isConnected)};
    [ud setObject:initA forKey:key];
    return initA;
  }
  if(slot == 2){
    double odo = [ud doubleForKey:@"TRDTotalOdometer"];
    if(odo > 0.01){
      NSDictionary *initC = @{@"km":@(odo), @"sec":@(0.0), @"fuel":@(0.0), @"cost":@(0.0), @"maf":@(NO)};
      [ud setObject:initC forKey:key];
      return initC;
    }
  }
  return @{@"km":@(0.0), @"sec":@(0.0), @"fuel":@(0.0), @"cost":@(0.0), @"maf":@(NO)};
}

-(NSMutableDictionary *)ensureDailyHistoryLoaded{
  if(!self.dailyHistoryCache){
    NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:TRDDailyTripLogPath()];
    if([disk isKindOfClass:[NSDictionary class]] && [disk[@"days"] isKindOfClass:[NSDictionary class]]){
      self.dailyHistoryCache = [disk mutableCopy];
      self.dailyHistoryCache[@"days"] = [disk[@"days"] mutableCopy];
    }else{
      self.dailyHistoryCache = [@{@"version":@(1), @"days":[NSMutableDictionary dictionary]} mutableCopy];
    }
  }
  NSMutableDictionary *days = self.dailyHistoryCache[@"days"];
  NSString *todayKey = TRDDateKeyForDate([NSDate date]);
  if(![days[todayKey] isKindOfClass:[NSDictionary class]]){
    days[todayKey] = [@{@"date":todayKey, @"km":@(0.0), @"fuelL":@(0.0), @"cost":@(0.0), @"sec":@(0.0), @"trips":@(self.sessionLoggedToday ? 1 : 0), @"maf":@(NO)} mutableCopy];
  }
  return days;
}

-(void)flushDailyHistoryToPlist{
  if(!self.dailyHistoryCache) return;
  [self.dailyHistoryCache writeToFile:TRDDailyTripLogPath() atomically:YES];
  self.lastDailyHistoryWriteAt = [NSDate date];
}

-(void)syncTripSlotsDelta:(BOOL)forceDiskFlush{
  NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
  TRDOBDClient *obd = [TRDOBDClient sharedClient];
  double curM = self.trip ? self.trip.meters : 0.0;
  double curS = self.trip ? self.trip.seconds : 0.0;
  double curF = obd.tripFuelUsedLiters;
  double price = (obd.fuelPricePerLiter > 0) ? obd.fuelPricePerLiter : 38.50;
  double curC = (obd.tripFuelCostTHB > 0.001) ? obd.tripFuelCostTHB : (curF * price);

  if(curM < self.lastSlotMeters) self.lastSlotMeters = 0.0;
  if(curS < self.lastSlotSeconds) self.lastSlotSeconds = 0.0;
  if(curF < self.lastSlotFuel) self.lastSlotFuel = 0.0;
  if(curC < self.lastSlotCost) self.lastSlotCost = 0.0;

  double dKm = MAX(0.0, (curM - self.lastSlotMeters) / 1000.0);
  double dSec = MAX(0.0, curS - self.lastSlotSeconds);
  double dFuel = MAX(0.0, curF - self.lastSlotFuel);
  double dCost = MAX(0.0, curC - self.lastSlotCost);

  // Ensure initial migration seeds Trip A / C / Today cleanly without losing prior state
  NSMutableDictionary *days = [self ensureDailyHistoryLoaded];

  BOOL changed = (dKm > 0.0001 || dSec >= 1.0 || dFuel > 0.0001 || dCost > 0.001);
  if(changed){
    for(NSInteger i = 0; i < 3; i++){
      NSMutableDictionary *slotDict = [[self loadTripSlot:i] mutableCopy];
      slotDict[@"km"] = @([slotDict[@"km"] doubleValue] + dKm);
      slotDict[@"sec"] = @([slotDict[@"sec"] doubleValue] + dSec);
      slotDict[@"fuel"] = @([slotDict[@"fuel"] doubleValue] + dFuel);
      slotDict[@"cost"] = @([slotDict[@"cost"] doubleValue] + dCost);
      if(obd.isConnected) slotDict[@"maf"] = @(YES);
      [ud setObject:slotDict forKey:[NSString stringWithFormat:@"TRDTripSlot_%ld", (long)i]];
    }

    NSString *todayKey = TRDDateKeyForDate([NSDate date]);
    NSMutableDictionary *dayRec = [days[todayKey] mutableCopy] ?: [@{@"date":todayKey, @"km":@(0.0), @"fuelL":@(0.0), @"cost":@(0.0), @"sec":@(0.0), @"trips":@(0), @"maf":@(NO)} mutableCopy];
    dayRec[@"km"] = @([dayRec[@"km"] doubleValue] + dKm);
    dayRec[@"sec"] = @([dayRec[@"sec"] doubleValue] + dSec);
    dayRec[@"fuelL"] = @([dayRec[@"fuelL"] doubleValue] + dFuel);
    dayRec[@"cost"] = @([dayRec[@"cost"] doubleValue] + dCost);
    if(obd.isConnected) dayRec[@"maf"] = @(YES);
    if(!self.sessionLoggedToday && curM > 20.0){
      dayRec[@"trips"] = @([dayRec[@"trips"] integerValue] + 1);
      self.sessionLoggedToday = YES;
    }
    days[todayKey] = dayRec;

    self.lastSlotMeters = curM;
    self.lastSlotSeconds = curS;
    self.lastSlotFuel = curF;
    self.lastSlotCost = curC;
    [ud setDouble:curM forKey:@"TRDLastSyncedTripMeters"];
    [ud setDouble:curS forKey:@"TRDLastSyncedTripSeconds"];
    [ud setDouble:curF forKey:@"TRDLastSyncedTripFuel"];
    [ud setDouble:curC forKey:@"TRDLastSyncedTripCost"];
  }

  BOOL dueForDisk = forceDiskFlush || !self.lastDailyHistoryWriteAt || (-[self.lastDailyHistoryWriteAt timeIntervalSinceNow] >= 8.0);
  if((changed || forceDiskFlush) && dueForDisk){
    [self flushDailyHistoryToPlist];
    [ud synchronize];
  }
}

-(double)effectiveFuelKmPerL{
  TRDOBDClient *obd = [TRDOBDClient sharedClient];
  double tripKm = self.trip ? (self.trip.meters / 1000.0) : 0.0;
  [obd updateRealConsumptionWithDistanceKm:tripKm];

  double sessionKmL = 0.0;
  if(tripKm >= 1.5 && obd.tripFuelUsedLiters >= 0.08){
    sessionKmL = MAX(6.0, MIN(38.0, tripKm / obd.tripFuelUsedLiters));
  }

  NSDictionary *slotB = [self loadTripSlot:1];
  double bKm = [slotB[@"km"] doubleValue];
  double bFuel = [slotB[@"fuel"] doubleValue];
  double slotBKmL = 0.0;
  if(bKm >= 2.0 && bFuel >= 0.12){
    slotBKmL = MAX(6.0, MIN(38.0, bKm / bFuel));
  }

  double dailyKmL = 0.0;
  NSMutableDictionary *days = [self ensureDailyHistoryLoaded];
  NSString *todayKey = TRDDateKeyForDate([NSDate date]);
  NSDictionary *todayRec = days[todayKey];
  if([todayRec isKindOfClass:[NSDictionary class]]){
    double dKm = [todayRec[@"km"] doubleValue];
    double dFuel = [todayRec[@"fuelL"] doubleValue];
    if(dKm >= 2.0 && dFuel >= 0.12){
      dailyKmL = MAX(6.0, MIN(38.0, dKm / dFuel));
    }
  }

  if(sessionKmL > 0.0 && slotBKmL > 0.0){
    double w = MIN(0.65, tripKm / 25.0);
    return w * sessionKmL + (1.0 - w) * slotBKmL;
  }
  if(slotBKmL > 0.0) return slotBKmL;
  if(dailyKmL > 0.0) return dailyKmL;
  if(sessionKmL > 0.0) return sessionKmL;
  if(obd.hasLiveMAFFuel && obd.tripAverageKmPerL > 1.0){
    return MAX(6.0, MIN(35.0, obd.tripAverageKmPerL));
  }
  if(!obd.isConnected && obd.tripAverageKmPerL > 1.0){
    return MAX(6.0, MIN(35.0, obd.tripAverageKmPerL));
  }
  return 17.5;
}

-(double)estimatedRangeKmForFuelLiters:(double)fuelL{
  // Calibrated to match real Toyota Prius Gen 3 MFD Cruising Range (~3.2L safety reserve sump)
  double usableL = MAX(0.0, fuelL - 3.2);
  return MAX(0.0, usableL * [self effectiveFuelKmPerL]);
}

static NSInteger gTRDLightShowStage = 0;

-(void)runLightShowTest{
  [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
  gTRDLightShowStage = 1;
  [self updateHeadlightBeamsUI:[TRDOBDClient sharedClient]];
  [self showVoiceToast:@"💡 LIGHT TEST 1/3 • LOW BEAM + TAILLIGHTS" color:[UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:1.0] autoHide:2.1];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if(gTRDLightShowStage != 1) return;
    gTRDLightShowStage = 2;
    [self updateHeadlightBeamsUI:[TRDOBDClient sharedClient]];
    [self showVoiceToast:@"🚨 LIGHT TEST 2/3 • HIGH BEAM + BRAKE + 3RD SPOILER" color:[UIColor colorWithRed:1.0 green:0.32 blue:0.36 alpha:1.0] autoHide:2.1];
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if(gTRDLightShowStage != 2) return;
    gTRDLightShowStage = 3;
    [self updateHeadlightBeamsUI:[TRDOBDClient sharedClient]];
    [self showVoiceToast:@"🔴 LIGHT TEST 3/3 • DAYTIME BRAKE ONLY" color:[UIColor colorWithRed:1.0 green:0.25 blue:0.30 alpha:1.0] autoHide:2.1];
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    gTRDLightShowStage = 0;
    [self updateHeadlightBeamsUI:[TRDOBDClient sharedClient]];
  });
}

-(void)updateHeadlightBeamsUI:(TRDOBDClient *)obd{
  BOOL tailOn = (obd.headlightSensorsLive && (obd.tailLightsOn || obd.headlightsOn || obd.highBeamOn));
  BOOL headOn = (obd.headlightSensorsLive && (obd.headlightsOn || obd.highBeamOn));
  BOOL highOn = (obd.headlightSensorsLive && obd.highBeamOn);
  BOOL brakeOn = (obd.brakeSensorLive && obd.brakePedalPressed) || (obd.isConnected && obd.hvPackCurrent < -10.0 && obd.currentSpeedKmh > 2.0);
  if(gTRDLightShowStage == 1){ headOn = YES; highOn = NO; tailOn = YES; brakeOn = NO; }
  else if(gTRDLightShowStage == 2){ headOn = YES; highOn = YES; tailOn = YES; brakeOn = YES; }
  else if(gTRDLightShowStage == 3){ headOn = NO; highOn = NO; tailOn = NO; brakeOn = YES; }
  BOOL anyLight = (tailOn || headOn || brakeOn);
  NSArray *beamViews = @[self.driveCar.lightBeams ?: [NSNull null], self.homeCarLightBeams ?: [NSNull null]];
  for (id obj in beamViews) {
    if (![obj isKindOfClass:[TRDCarLightBeamsView class]]) continue;
    TRDCarLightBeamsView *bv = (TRDCarLightBeamsView *)obj;
    BOOL changed = (bv.showHeadlights != headOn || bv.highBeam != highOn || bv.showTaillights != tailOn || bv.showBrakeLights != brakeOn);
    bv.showHeadlights = headOn;
    bv.highBeam = highOn;
    bv.showTaillights = tailOn;
    bv.showBrakeLights = brakeOn;
    bv.hidden = !anyLight;
    bv.alpha = 1.0;
    if (changed && anyLight) [bv setNeedsDisplay];
  }
}

-(NSString *)carStartClockString{
  if(self.carSessionStartTs <= 1000000.0) return @"";
  static NSDateFormatter *sStartFmt = nil;
  static dispatch_once_t onceTok;
  dispatch_once(&onceTok, ^{
    sStartFmt = [[NSDateFormatter alloc] init];
    sStartFmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    sStartFmt.dateFormat = @"HH:mm";
  });
  return [sStartFmt stringFromDate:[NSDate dateWithTimeIntervalSince1970:self.carSessionStartTs]] ?: @"";
}

-(void)resetTripSlot:(NSInteger)slot{
  if(slot < 0 || slot > 2) slot = 0;
  // Always flush pending live trip deltas to all other slots & daily history BEFORE clearing the chosen slot!
  [self syncTripSlotsDelta:YES];
  NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
  [ud setObject:@{@"km":@(0.0), @"sec":@(0.0), @"fuel":@(0.0), @"cost":@(0.0), @"maf":@(NO)}
         forKey:[NSString stringWithFormat:@"TRDTripSlot_%ld", (long)slot]];
  if(slot == 0){
    self.trip = [TRDTrip new];
    [self saveTrip];
    [[TRDOBDClient sharedClient] resetTripFuel];
    self.lastSlotMeters = 0.0;
    self.lastSlotSeconds = 0.0;
    self.lastSlotFuel = 0.0;
    self.lastSlotCost = 0.0;
    [ud setDouble:0.0 forKey:@"TRDLastSyncedTripMeters"];
    [ud setDouble:0.0 forKey:@"TRDLastSyncedTripSeconds"];
    [ud setDouble:0.0 forKey:@"TRDLastSyncedTripFuel"];
    [ud setDouble:0.0 forKey:@"TRDLastSyncedTripCost"];
    self.sessionLoggedToday = NO;
    NSTimeInterval resetNow = [[NSDate date] timeIntervalSince1970];
    if(self.carSessionConfirmed){
      self.carSessionStartTs = resetNow;
      self.lastCarClockTickTs = resetNow;
      [ud setDouble:resetNow forKey:@"TRDCarSessionStartTs"];
    }
  }
  [ud synchronize];
  [self refreshTrip];
  [self refreshDriveTripDisplay];
}

-(void)refreshDriveTripDisplay{
  [self syncTripSlotsDelta:NO];
  double liveKm = self.trip ? (self.trip.meters / 1000.0) : 0.0;
  long liveSec = self.trip ? (long)self.trip.seconds : 0;
  TRDOBDClient *obd = [TRDOBDClient sharedClient];
  double price = (obd.fuelPricePerLiter > 0) ? obd.fuelPricePerLiter : 38.50;
  double liveLiters = obd.tripFuelUsedLiters;
  double liveCost = (obd.tripFuelCostTHB > 0.001) ? obd.tripFuelCostTHB : (liveLiters * price);
  NSString *liveTimeMin = (liveSec >= 3600)
    ? [NSString stringWithFormat:@"%02ld:%02ld hr", liveSec / 3600, (liveSec / 60) % 60]
    : [NSString stringWithFormat:@"%02ld:%02ld min", (liveSec / 60) % 60, liveSec % 60];

  UIView *abPod = [self.view viewWithTag:895];
  if (abPod) {
    UILabel *abState = (UILabel *)[abPod viewWithTag:899];
    UILabel *abTimeLbl = (UILabel *)[abPod viewWithTag:897];
    UILabel *abFuelLbl = (UILabel *)[abPod viewWithTag:893];
    UILabel *abCostLbl = (UILabel *)[abPod viewWithTag:894];
    UILabel *abVal = (UILabel *)[abPod viewWithTag:898];
    double curSpd = (self.fix && self.fix.speed >= 0 && self.gpsLive) ? (self.fix.speed * 3.6) : 0.0;
    BOOL isMoving = (curSpd >= 2.0);
    if (abState) {
      abState.text = isMoving ? @"🟢 DRIVING • GPS" : @"⏸️ PARKED";
      abState.textColor = isMoving ? [UIColor colorWithRed:0.25 green:1.0 blue:0.65 alpha:1.0] : [UIColor colorWithRed:1.0 green:0.84 blue:0.32 alpha:1.0];
      abState.backgroundColor = isMoving ? [UIColor colorWithRed:0.04 green:0.22 blue:0.14 alpha:0.92] : [UIColor colorWithRed:0.22 green:0.16 blue:0.04 alpha:0.92];
      abState.layer.borderColor = (isMoving ? [UIColor colorWithRed:0.25 green:1.0 blue:0.65 alpha:0.55] : [UIColor colorWithRed:1.0 green:0.82 blue:0.28 alpha:0.50]).CGColor;
    }
    if (abTimeLbl) {
      abTimeLbl.text = [NSString stringWithFormat:@"⏱️ %@", liveTimeMin];
    }
    if (abFuelLbl) {
      abFuelLbl.text = [NSString stringWithFormat:@"⛽ %.2f L", liveLiters];
    }
    if (abCostLbl) {
      abCostLbl.text = [NSString stringWithFormat:@"฿ %.1f", liveCost];
    }
    if (abVal) {
      abVal.text = (liveKm < 100.0) ? [NSString stringWithFormat:@"%.2f km", liveKm] : [NSString stringWithFormat:@"%.1f km", liveKm];
    }
  }
  UILabel *lMaxL = (UILabel *)[self.view viewWithTag:906];
  if (lMaxL) {
    double maxSpd = self.trip ? self.trip.maximum : 0.0;
    NSString *cvtMode = @"⚙️ e-CVT READY";
    if (obd.engineRPM > 900 && obd.mg1RPM < -80) cvtMode = @"🔒 e-CVT LOCK";
    else if (obd.engineRPM > 900) cvtMode = @"⚡ PWR SPLIT";
    else if (obd.hvPackCurrent < -1.2 && obd.mg2RPM > 80) cvtMode = @"♻️ e-CVT REGEN";
    else if (obd.mg2RPM > 60 || obd.currentSpeedKmh >= 2.0) cvtMode = @"🍃 EV DIRECT";
    lMaxL.text = [NSString stringWithFormat:@"%@ • MAX %.0f", cvtMode, maxSpd];
  }
  UIButton *lModeB = (UIButton *)[self.view viewWithTag:905];
  if (lModeB) {
    NSString *mText = (TRDTheme == 0) ? @"🔥 SPORT MODE" : (TRDTheme == 1) ? @"❄️ NORMAL MODE" : @"🌱 ECO MODE";
    [lModeB setTitle:mText forState:UIControlStateNormal];
  }

  NSInteger slot = self.activeTripSlot;
  if(slot < 0 || slot > 2) slot = 0;
  NSDictionary *slotData = [self loadTripSlot:slot];
  double dist = [slotData[@"km"] doubleValue];
  long slotSec = (long)[slotData[@"sec"] doubleValue];
  double fuelL = [slotData[@"fuel"] doubleValue];
  double cost = [slotData[@"cost"] doubleValue];
  BOOL usedMAF = [slotData[@"maf"] boolValue] || obd.isConnected;
  double avgSpd = (slotSec > 5 && dist > 0.001) ? ((dist * 1000.0) / slotSec * 3.6) : 0.0;
  NSString *timeStr = (slotSec >= 3600)
    ? [NSString stringWithFormat:@"%02ld:%02ld hr", slotSec / 3600, (slotSec / 60) % 60]
    : [NSString stringWithFormat:@"%02ld:%02ld min", (slotSec / 60) % 60, slotSec % 60];

  BOOL hasRealFuel = (dist > 0.05 && fuelL > 0.005);
  double kml = hasRealFuel ? MAX(3.0, MIN(99.9, dist / fuelL)) : 0.0;
  NSString *kmlDisplay = hasRealFuel
    ? [NSString stringWithFormat:@"%.1f km/L", kml]
    : ((dist > 0.05 && usedMAF) ? @"EV 0.0 L" : @"--.- km/L");
  NSString *kmlNote = hasRealFuel
    ? (usedMAF ? (kml >= 18.0 ? @"MAF จริง • ประหยัด" : @"MAF จริง • เรียลไทม์") : @"GPS คำนวณจริงตามความเร็ว")
    : ((dist > 0.05 && usedMAF) ? @"วิ่งไฟฟ้าล้วน (EV)" : @"รอรถเคลื่อนที่");

  if(self.driveTripCard){
    for(int i=0; i<3; i++){
      UIButton *tb = (UIButton *)[self.driveTripCard viewWithTag:840+i];
      if(tb){
        if(i == slot){
          tb.backgroundColor = [UIColor colorWithRed:0.0 green:0.75 blue:0.95 alpha:0.30];
          tb.layer.borderColor = [UIColor colorWithRed:0.0 green:0.90 blue:1.0 alpha:0.95].CGColor;
          [tb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        }else{
          tb.backgroundColor = [UIColor colorWithWhite:0.10 alpha:1.0];
          tb.layer.borderColor = [UIColor colorWithWhite:0.26 alpha:1.0].CGColor;
          [tb setTitleColor:[UIColor colorWithWhite:0.75 alpha:1.0] forState:UIControlStateNormal];
        }
      }
    }
    UILabel *subL = (UILabel *)[self.driveTripCard viewWithTag:823];
    if(subL){
      subL.adjustsFontSizeToFitWidth = YES;
      subL.minimumScaleFactor = 0.80;
      NSString *startStr = (slot == 0) ? [self carStartClockString] : @"";
      if(slot == 0) subL.text = startStr.length ? [NSString stringWithFormat:@"📍 TRIP A • START %@", startStr] : @"📍 TRIP A • CURRENT";
      else if(slot == 1) subL.text = @"⛽ TRIP B • THIS TANK";
      else subL.text = @"🏁 TRIP C • LONG TERM";
      subL.accessibilityHint = (@[@"ทริปนี้ A ไป B คำนวณแยกอิสระ", @"ทริปถังน้ำมันนี้ B สะสมต่อเนื่อง", @"ทริประยะยาว C สะสมต่อเนื่อง"])[slot];
    }
    UILabel *lCostTitle = (UILabel *)[self.driveTripCard viewWithTag:873];
    if(lCostTitle){
      NSString *fuelTag = TRDFuelShortCode(obd.selectedFuelTypeIndex);
      NSString *costTitle = [NSString stringWithFormat:@"FUEL COST (%@)", fuelTag];
      if(![lCostTitle.text isEqualToString:costTitle]) lCostTitle.text = costTitle;
    }
    UILabel *vDist = (UILabel *)[self.driveTripCard viewWithTag:851];
    UILabel *vKml  = (UILabel *)[self.driveTripCard viewWithTag:852];
    UILabel *vCost = (UILabel *)[self.driveTripCard viewWithTag:853];
    UILabel *vTime = (UILabel *)[self.driveTripCard viewWithTag:854];
    if(vDist){
      vDist.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:26.0] ?: [UIFont boldSystemFontOfSize:26.0];
      vDist.textColor = [UIColor colorWithRed:0.20 green:1.0 blue:0.65 alpha:1.0];
      vDist.text = (dist < 100.0) ? [NSString stringWithFormat:@"%.2f km", dist] : [NSString stringWithFormat:@"%.1f km", dist];
    }
    if(vKml)  vKml.text  = kmlDisplay;
    if(vCost) vCost.text = [NSString stringWithFormat:@"฿ %.2f", cost];
    if(vTime){
      NSString *compactTime = (slotSec >= 3600)
        ? [NSString stringWithFormat:@"%02ld:%02ld hr", slotSec / 3600, (slotSec / 60) % 60]
        : [NSString stringWithFormat:@"%02ld:%02ld min", (slotSec / 60) % 60, slotSec % 60];
      vTime.text = [NSString stringWithFormat:@"%@\n%.0f km/h", compactTime, avgSpd];
    }
  }

  UIView *hTripCard = [self.view viewWithTag:711];
  if(hTripCard){
    for(int i=0; i<3; i++){
      UIButton *htb = (UIButton *)[hTripCard viewWithTag:740+i];
      if(htb){
        if(i == slot){
          htb.backgroundColor = [UIColor colorWithRed:0.95 green:0.20 blue:0.25 alpha:0.35];
          htb.layer.borderColor = [UIColor colorWithRed:1.0 green:0.35 blue:0.35 alpha:0.95].CGColor;
          [htb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        }else{
          htb.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
          htb.layer.borderColor = [UIColor colorWithWhite:0.28 alpha:1.0].CGColor;
          [htb setTitleColor:[UIColor colorWithWhite:0.78 alpha:1.0] forState:UIControlStateNormal];
        }
      }
    }
    UILabel *htbL = (UILabel *)[hTripCard viewWithTag:713];
    if(htbL){
      NSString *hStartStr = (slot == 0) ? [self carStartClockString] : @"";
      NSString *slotTitle = (slot == 0) ? (hStartStr.length ? [NSString stringWithFormat:@"📍 TRIP A • START %@", hStartStr] : @"📍 TRIP A • CURRENT") : (slot == 1) ? @"⛽ TRIP B • THIS TANK" : @"🏁 TRIP C • LONG TERM";
      NSString *distFmt = (dist < 100.0) ? [NSString stringWithFormat:@"%.2f km", dist] : [NSString stringWithFormat:@"%.1f km", dist];
      NSString *fuelTag = TRDFuelShortCode(obd.selectedFuelTypeIndex);
      NSString *kmlShort = hasRealFuel
        ? [NSString stringWithFormat:@"%@ (%@)", kmlDisplay, usedMAF ? @"MAF" : @"GPS"]
        : kmlDisplay;
      NSString *tripTxt = [NSString stringWithFormat:@"%@\nระยะทาง: %@ • %.2f L\nสิ้นเปลือง: %@\nค่าน้ำมัน (%@): ฿ %.2f\nความเร็วเฉลี่ย: %.1f km/h\nเวลาขับขี่: %@",
                           slotTitle, distFmt, fuelL, kmlShort, fuelTag, cost, avgSpd, timeStr];
      // Keep the original summary for accessibility; render the same values in columns.
      htbL.text = nil;
      htbL.accessibilityLabel = tripTxt;
      UILabel *tripHeading = (UILabel *)[htbL viewWithTag:7130];
      if(!tripHeading){
        tripHeading = [[UILabel alloc] init];
        tripHeading.tag = 7130;
        tripHeading.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
        tripHeading.textColor = [UIColor colorWithWhite:0.86 alpha:1];
        tripHeading.adjustsFontSizeToFitWidth = YES;
        tripHeading.minimumScaleFactor = 0.85;
        [htbL addSubview:tripHeading];
      }
      tripHeading.frame = CGRectMake(0, 0, htbL.bounds.size.width, 18);
      if(![tripHeading.text isEqualToString:slotTitle]) tripHeading.text = slotTitle;
      NSArray *names = @[@"DISTANCE", @"FUEL USED", @"AVG FUEL",
                         [NSString stringWithFormat:@"COST (%@)", fuelTag],
                         @"AVG SPEED", @"DRIVE TIME"];
      NSArray *values = @[distFmt, [NSString stringWithFormat:@"%.2f L", fuelL],
                          kmlShort, [NSString stringWithFormat:@"฿ %.2f", cost],
                          [NSString stringWithFormat:@"%.1f km/h", avgSpd], timeStr];
      for(NSInteger row=0; row<6; row++){
        UILabel *name = (UILabel *)[htbL viewWithTag:7131+row];
        UILabel *value = (UILabel *)[htbL viewWithTag:7141+row];
        if(!name){
          name = [[UILabel alloc] init];
          name.tag = 7131+row;
          name.textColor = [UIColor colorWithWhite:0.88 alpha:1];
          name.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
          name.adjustsFontSizeToFitWidth = YES;
          name.minimumScaleFactor = 0.85;
          [htbL addSubview:name];
          value = [[UILabel alloc] init];
          value.tag = 7141+row;
          value.textAlignment = NSTextAlignmentRight;
          value.font = [UIFont monospacedDigitSystemFontOfSize:(row==0 ? 25.0 : 13.0) weight:(row==0 ? UIFontWeightBold : UIFontWeightSemibold)];
          value.textColor = row==0 ? [UIColor colorWithRed:0.25 green:0.98 blue:0.65 alpha:1] : [UIColor whiteColor];
          value.adjustsFontSizeToFitWidth = YES;
          value.minimumScaleFactor = 0.75;
          [htbL addSubview:value];
        }
        CGFloat y = row==0 ? 18.0 : 49.0+(row-1)*18.0;
        CGFloat height = row==0 ? 30.0 : 18.0;
        CGFloat nameWidth = row==0 ? 64.0 : 94.0;
        name.frame = CGRectMake(0, y, nameWidth, height);
        value.frame = CGRectMake(nameWidth+4, y, MAX(1.0,htbL.bounds.size.width-nameWidth-4), height);
        if(![name.text isEqualToString:names[row]]) name.text = names[row];
        if(![value.text isEqualToString:values[row]]) value.text = values[row];
      }
    }
  }
}
-(void)driveShifterTapped:(UITapGestureRecognizer *)tap{
  CGPoint pt = [tap locationInView:self.driveShifter];
  CGFloat h = self.driveShifter.bounds.size.height;
  if(h <= 8) return;
  NSInteger idx = (NSInteger)((pt.y - 4.0) / ((h - 8.0) / 5.0));
  if(idx < 0) idx = 0;
  if(idx > 4) idx = 4;
  if(idx < self.gearButtons.count){
    [self gearButtonTapped:self.gearButtons[idx]];
  }
}
-(void)applyGearToUI:(NSString *)g{
  if(!g.length) return;
  UILabel *curL = (UILabel *)[self.gearBadge viewWithTag:801];
  if([self.driveShifter.gear isEqualToString:g] && [self.homeSpeedoDial.gear isEqualToString:g] &&
     curL && [curL.text isEqualToString:g] && self.gearButtons.count > 0){
    return;
  }
  NSArray *names = @[@"P", @"R", @"N", @"D", @"B"];
  NSInteger idx = [names indexOfObject:g];
  self.homeSpeedoDial.gear = g;
  self.driveSpeedoDial.gear = g;
  self.driveShifter.gear = g;
  [self.driveShifter setNeedsDisplay];

  UILabel *l = (UILabel *)[self.gearBadge viewWithTag:801];
  UILabel *w = (UILabel *)[self.gearBadge viewWithTag:802];
  NSString *gearCode = g ?: @"P";
  if(l) l.text = gearCode;
  UIColor *gColor = [UIColor colorWithRed:.35 green:.95 blue:.50 alpha:1];
  UIColor *gBg = [UIColor colorWithRed:.03 green:.14 blue:.08 alpha:.94];
  NSString *gWordStr = @"PARK";
  if([gearCode isEqualToString:@"P"]){
    gWordStr = @"PARK";
    gColor = [UIColor colorWithRed:.30 green:.98 blue:.58 alpha:1];
    gBg = [UIColor colorWithRed:.03 green:.14 blue:.08 alpha:.94];
  }else if([gearCode isEqualToString:@"R"]){
    gWordStr = @"REVERSE";
    gColor = [UIColor colorWithRed:1.0 green:.32 blue:.38 alpha:1];
    gBg = [UIColor colorWithRed:.20 green:.03 blue:.05 alpha:.95];
  }else if([gearCode isEqualToString:@"N"]){
    gWordStr = @"NEUTRAL";
    gColor = [UIColor colorWithRed:1.0 green:.80 blue:.22 alpha:1];
    gBg = [UIColor colorWithRed:.18 green:.12 blue:.02 alpha:.95];
  }else if([gearCode isEqualToString:@"B"]){
    gWordStr = @"BRAKE";
    gColor = [UIColor colorWithRed:1.0 green:.56 blue:.18 alpha:1];
    gBg = [UIColor colorWithRed:.19 green:.08 blue:.02 alpha:.95];
  }else{
    gWordStr = @"DRIVE";
    gColor = [UIColor colorWithRed:.20 green:.92 blue:1.0 alpha:1];
    gBg = [UIColor colorWithRed:.02 green:.10 blue:.16 alpha:.95];
  }
  if(w){
    w.text = gWordStr;
    w.textColor = gColor;
  }
  if(l) l.textColor = [UIColor whiteColor];
  self.gearBadge.backgroundColor = gBg;
  self.gearBadge.layer.borderColor = [gColor colorWithAlphaComponent:.75].CGColor;
  for(int i=0; i<self.gearButtons.count; i++){
    UIButton *b = self.gearButtons[i];
    if(i == idx){
      b.backgroundColor = [UIColor colorWithRed:.05 green:.45 blue:.22 alpha:1];
      b.layer.borderColor = [UIColor colorWithRed:.25 green:.90 blue:.48 alpha:1].CGColor;
      [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }else{
      b.backgroundColor = [UIColor colorWithWhite:.13 alpha:1];
      b.layer.borderColor = [UIColor colorWithWhite:.34 alpha:1].CGColor;
      [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }
  }
}
-(void)gearButtonTapped:(UIButton *)btn{
  NSInteger idx = btn.tag - 810;
  NSArray *names = @[@"P", @"R", @"N", @"D", @"B"];
  if(idx >= 0 && idx < names.count){
    NSString *g = names[idx];
    [[TRDOBDClient sharedClient] simulateGear:g];
    [self applyGearToUI:g];
  }
}
-(void)driveModePillTapped:(UIButton *)btn{
  NSInteger idx = btn.tag - 820;
  if(idx == 0){ [self setThemeNumber:@(2)]; }
  else if(idx == 1){ [self cycleDriveMode]; }
  else if(idx == 2){ [self setThemeNumber:@(0)]; }
  for(int i=0; i<self.driveModePills.count; i++){
    UIButton *b = self.driveModePills[i];
    if(i == idx){
      BOOL isSport = (idx == 2) || (idx == 1 && TRDTheme == 0);
      b.backgroundColor = isSport ? [UIColor colorWithRed:.35 green:.06 blue:.10 alpha:1] : [UIColor colorWithRed:.04 green:.22 blue:.12 alpha:.95];
      b.layer.borderColor = isSport ? [UIColor colorWithRed:1 green:.25 blue:.25 alpha:1].CGColor : [UIColor colorWithRed:.25 green:.85 blue:.45 alpha:.9].CGColor;
      [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }else{
      b.backgroundColor = [UIColor colorWithWhite:.13 alpha:1];
      b.layer.borderColor = [UIColor colorWithWhite:.34 alpha:1].CGColor;
      [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }
  }
}

#import "CarExtrasMethods.h"
#import "TRDTripMethods.h"
-(UILabel *)label:(CGFloat)size color:(UIColor *)color{UILabel *l=[UILabel new];l.font=[UIFont systemFontOfSize:size];l.textColor=color;[self.view addSubview:l];return l;}
-(void)viewDidLoad{
 [super viewDidLoad];[[TRDOBDClient sharedClient] startScanning];[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(obdGearChanged:) name:TRDOBDGearChangedNotification object:nil];[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(obdDataUpdated:) name:TRDOBDDataDidUpdateNotification object:nil];self.trip=[TRDTrip new];[self.trip restore:[[NSUserDefaults standardUserDefaults]dictionaryForKey:@"TRDTripSummary"]];self.activeTripSlot=[[NSUserDefaults standardUserDefaults]integerForKey:@"TRDActiveTripSlot"];NSUserDefaults *syncUd=[NSUserDefaults standardUserDefaults];if([syncUd objectForKey:@"TRDLastSyncedTripMeters"]){self.lastSlotMeters=[syncUd doubleForKey:@"TRDLastSyncedTripMeters"];self.lastSlotSeconds=[syncUd doubleForKey:@"TRDLastSyncedTripSeconds"];self.lastSlotFuel=[syncUd doubleForKey:@"TRDLastSyncedTripFuel"];self.lastSlotCost=[syncUd doubleForKey:@"TRDLastSyncedTripCost"];}else{self.lastSlotMeters=self.trip.meters;self.lastSlotSeconds=self.trip.seconds;self.lastSlotFuel=[TRDOBDClient sharedClient].tripFuelUsedLiters;self.lastSlotCost=[TRDOBDClient sharedClient].tripFuelCostTHB;[self loadTripSlot:0];[self loadTripSlot:2];}[self ensureDailyHistoryLoaded];[self flushDailyHistoryToPlist];TRDTheme=MAX(0,MIN(2,[[NSUserDefaults standardUserDefaults]integerForKey:@"TRDTheme"]));self.displayMode=MAX(0,MIN(2,[[NSUserDefaults standardUserDefaults]integerForKey:@"TRDDisplayMode"]));self.panel=[[SportPanel alloc]initWithFrame:self.view.bounds];self.panel.userInteractionEnabled=NO;self.panel.opaque=YES;self.panel.clockOnly=YES;[self.view addSubview:self.panel];self.view.backgroundColor=[UIColor colorWithRed:.025 green:.025 blue:.03 alpha:1];UIColor *blue=TRDAccent();self.heading=[self label:18 color:blue];self.heading.text=@"PRIUS TRD SPORTIVO";self.heading.font=[UIFont boldSystemFontOfSize:16];self.owner=[self label:10.5 color:[UIColor colorWithRed:0 green:.85 blue:1 alpha:1]];self.owner.text=@"LUXURY EV SMART COCKPIT • FULLSCREEN KIOSK READY";self.owner.font=[UIFont boldSystemFontOfSize:10];
 NSUserDefaults *wheelPrefs=[NSUserDefaults standardUserDefaults];if(![wheelPrefs boolForKey:@"TRDOptimizedWheelEnabledV1"]){[wheelPrefs setBool:NO forKey:@"TRDCalmDrive"];[wheelPrefs setBool:YES forKey:@"TRDOptimizedWheelEnabledV1"];[wheelPrefs synchronize];}self.calmDrive=[wheelPrefs boolForKey:@"TRDCalmDrive"];self.nightMode=[[NSUserDefaults standardUserDefaults]boolForKey:@"nightMode"];TRDLowLight=self.nightMode;self.dayBrightness=[[NSUserDefaults standardUserDefaults]objectForKey:@"dayBrightness"]?[[NSUserDefaults standardUserDefaults]doubleForKey:@"dayBrightness"]:.6;if(self.dayBrightness<.15)self.dayBrightness=.6;
 NSUserDefaults *p=[NSUserDefaults standardUserDefaults];
  self.hotCarSaverEnabled=[p objectForKey:@"TRDHotCarSaver"]?[p boolForKey:@"TRDHotCarSaver"]:YES;
  self.serviceIntervalKm=[p doubleForKey:@"TRDServiceInterval"]?:10000.0;
  self.nightButton=[UIButton buttonWithType:UIButtonTypeSystem];self.nightButton.backgroundColor=[UIColor colorWithRed:.13 green:.045 blue:.06 alpha:1];self.nightButton.layer.cornerRadius=6;self.nightButton.layer.borderWidth=1;self.nightButton.layer.borderColor=blue.CGColor;[self.nightButton setTitleColor:blue forState:UIControlStateNormal];self.nightButton.titleLabel.font=[UIFont boldSystemFontOfSize:14];[self.nightButton setTitle:self.nightMode?@"DAY MODE":@"NIGHT MODE" forState:UIControlStateNormal];[self.nightButton addTarget:self action:@selector(carSettings) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.nightButton];
 self.modeButton=[UIButton buttonWithType:UIButtonTypeSystem];self.modeButton.backgroundColor=[UIColor colorWithWhite:.10 alpha:1];self.modeButton.layer.cornerRadius=6;self.modeButton.layer.borderWidth=1;self.modeButton.layer.borderColor=blue.CGColor;[self.modeButton setTitle:[NSString stringWithFormat:@"[ %@ ]",TRDDriveModeName(TRDTheme)] forState:UIControlStateNormal];[self.modeButton setTitleColor:blue forState:UIControlStateNormal];self.modeButton.titleLabel.font=[UIFont boldSystemFontOfSize:12];[self.modeButton addTarget:self action:@selector(cycleDriveMode) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.modeButton];
 self.driveButton=[UIButton buttonWithType:UIButtonTypeSystem];self.driveButton.backgroundColor=[UIColor colorWithWhite:.10 alpha:1];self.driveButton.layer.cornerRadius=6;self.driveButton.layer.borderWidth=1;self.driveButton.layer.borderColor=[UIColor colorWithWhite:.30 alpha:1].CGColor;[self.driveButton setTitle:@"DRIVE MODE" forState:UIControlStateNormal];[self.driveButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];self.driveButton.titleLabel.font=[UIFont boldSystemFontOfSize:12];[self.driveButton addTarget:self action:@selector(toggleDrive) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.driveButton];
 self.driveEQ=[UIButton buttonWithType:UIButtonTypeCustom];[self.driveEQ setTitle:@"EQ  /  SOUND" forState:UIControlStateNormal];[self.driveEQ setTitleColor:blue forState:UIControlStateNormal];self.driveEQ.titleLabel.font=[UIFont boldSystemFontOfSize:16];self.driveEQ.backgroundColor=[UIColor colorWithRed:.12 green:.04 blue:.06 alpha:1];self.driveEQ.layer.cornerRadius=6;self.driveEQ.layer.borderWidth=1;self.driveEQ.layer.borderColor=[UIColor colorWithRed:.35 green:.10 blue:.13 alpha:1].CGColor;self.driveEQ.accessibilityLabel=@"Open Equalizer";[self.driveEQ addTarget:self action:@selector(openDriveEQ) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.driveEQ];
 self.driveCar=[[DrivePrius alloc]init];self.driveCar.hidden=YES;[self.view addSubview:self.driveCar];
 self.hybridEcoBar=[[TRDHybridEcoBar alloc]init];self.hybridEcoBar.hidden=YES;[self.view addSubview:self.hybridEcoBar];

  self.topClockLabel = [UILabel new];
  self.topClockLabel.font = [UIFont boldSystemFontOfSize:17];
  self.topClockLabel.textColor = [UIColor whiteColor];
  self.topClockLabel.textAlignment = NSTextAlignmentCenter;
  self.topClockLabel.text = @"00:00";
  [self.view addSubview:self.topClockLabel];

  self.obdStatusPill = [UIButton buttonWithType:UIButtonTypeCustom];
  self.obdStatusPill.backgroundColor = [UIColor colorWithRed:.03 green:.12 blue:.07 alpha:.9];
  self.obdStatusPill.layer.cornerRadius = 6;
  self.obdStatusPill.layer.borderWidth = 1.0;
  self.obdStatusPill.layer.borderColor = [UIColor colorWithRed:.25 green:.75 blue:.40 alpha:.5].CGColor;
  [self.obdStatusPill setTitle:@"● OBD-II: DEMO SIM" forState:UIControlStateNormal];
  [self.obdStatusPill setTitleColor:[UIColor colorWithRed:.35 green:.92 blue:.45 alpha:1] forState:UIControlStateNormal];
  self.obdStatusPill.titleLabel.font = [UIFont boldSystemFontOfSize:13];
  [self.obdStatusPill addTarget:self action:@selector(openFuelPriceSettings) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:self.obdStatusPill];

  self.dayNightPill = [UIButton buttonWithType:UIButtonTypeCustom];
  self.dayNightPill.backgroundColor = [UIColor colorWithWhite:.08 alpha:1];
  self.dayNightPill.layer.cornerRadius = 6;
  self.dayNightPill.layer.borderWidth = 1.0;
  self.dayNightPill.layer.borderColor = [UIColor colorWithWhite:.22 alpha:1].CGColor;
  [self.dayNightPill setTitle:self.nightMode?@"NIGHT":@"DAY" forState:UIControlStateNormal];
  [self.dayNightPill setTitleColor:[UIColor colorWithRed:1.0 green:.82 blue:.25 alpha:1] forState:UIControlStateNormal];
  self.dayNightPill.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
  [self.dayNightPill addTarget:self action:@selector(toggleNight) forControlEvents:UIControlEventTouchUpInside];
  UILongPressGestureRecognizer *dnHold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleDayNightLongPress:)];
  dnHold.minimumPressDuration = 0.45;
  [self.dayNightPill addGestureRecognizer:dnHold];
  [self.view addSubview:self.dayNightPill];

  self.thaiVoicePill = [UIButton buttonWithType:UIButtonTypeCustom];
  self.thaiVoicePill.backgroundColor = [UIColor colorWithWhite:.08 alpha:1];
  self.thaiVoicePill.layer.cornerRadius = 6;
  self.thaiVoicePill.layer.borderWidth = 1.0;
  self.thaiVoicePill.layer.borderColor = [UIColor colorWithWhite:.22 alpha:1].CGColor;
  [self.thaiVoicePill setTitle:@"🔊 THAI VOICE" forState:UIControlStateNormal];
  [self.thaiVoicePill setTitleColor:[UIColor colorWithRed:0 green:.85 blue:1 alpha:1] forState:UIControlStateNormal];
  self.thaiVoicePill.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
  [self.thaiVoicePill addTarget:self action:@selector(topAuxPillTapped) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:self.thaiVoicePill];

  self.settingsPill = [UIButton buttonWithType:UIButtonTypeCustom];
  self.settingsPill.backgroundColor = [UIColor colorWithWhite:.08 alpha:1];
  self.settingsPill.layer.cornerRadius = 6;
  self.settingsPill.layer.borderWidth = 1.0;
  self.settingsPill.layer.borderColor = [UIColor colorWithWhite:.22 alpha:1].CGColor;
  [self.settingsPill setTitle:@"⚙️ SETTINGS" forState:UIControlStateNormal];
  [self.settingsPill setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
  self.settingsPill.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
  [self.settingsPill addTarget:self action:@selector(carSettings) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:self.settingsPill];

  self.helpPill = [UIButton buttonWithType:UIButtonTypeCustom];
  self.helpPill.backgroundColor = [UIColor colorWithRed:0.02 green:0.16 blue:0.24 alpha:0.95];
  self.helpPill.layer.cornerRadius = 6;
  self.helpPill.layer.borderWidth = 1.0;
  self.helpPill.layer.borderColor = [UIColor colorWithRed:0.0 green:0.85 blue:1.0 alpha:0.75].CGColor;
  [self.helpPill setTitle:@"💡 HELP" forState:UIControlStateNormal];
  [self.helpPill setTitleColor:[UIColor colorWithRed:0.2 green:0.95 blue:1.0 alpha:1] forState:UIControlStateNormal];
  self.helpPill.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
  [self.helpPill addTarget:self action:@selector(openFeatureHelpMenu) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:self.helpPill];

  self.voicePill = [UIButton buttonWithType:UIButtonTypeCustom];
  self.voicePill.backgroundColor = [UIColor colorWithRed:0.55 green:0.06 blue:0.14 alpha:0.88];
  self.voicePill.layer.cornerRadius = 30;
  self.voicePill.layer.borderWidth = 1.1;
  self.voicePill.layer.borderColor = [UIColor colorWithRed:1.0 green:0.55 blue:0.60 alpha:0.65].CGColor;
  self.voicePill.layer.shadowColor = [UIColor colorWithRed:1.0 green:0.16 blue:0.26 alpha:1.0].CGColor;
  self.voicePill.layer.shadowOpacity = 0.58;
  self.voicePill.layer.shadowRadius = 11;
  self.voicePill.layer.shadowOffset = CGSizeMake(0, 3);
  self.voicePill.layer.zPosition = 9999;
  [self.voicePill setTitle:@"" forState:UIControlStateNormal];
  [self.voicePill setImage:TRDGlassIcon(10, 56.0, [UIColor colorWithRed:1.0 green:0.24 blue:0.32 alpha:1.0]) forState:UIControlStateNormal];
  [self.voicePill addTarget:self action:@selector(toggleVoiceCommand) forControlEvents:UIControlEventTouchUpInside];
  UIPanGestureRecognizer *micPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFloatingMic:)];
  micPan.cancelsTouchesInView = YES;
  [self.voicePill addGestureRecognizer:micPan];
  [self.view addSubview:self.voicePill];

  self.cachePill = [UIButton buttonWithType:UIButtonTypeCustom];
  self.cachePill.backgroundColor = [UIColor colorWithRed:0.06 green:0.20 blue:0.32 alpha:0.88];
  self.cachePill.layer.cornerRadius = 30;
  self.cachePill.layer.borderWidth = 1.0;
  self.cachePill.layer.borderColor = [UIColor colorWithRed:0.42 green:0.90 blue:1.0 alpha:0.55].CGColor;
  self.cachePill.layer.shadowColor = [UIColor colorWithRed:0.15 green:0.78 blue:1.0 alpha:1.0].CGColor;
  self.cachePill.layer.shadowOpacity = 0.48;
  self.cachePill.layer.shadowRadius = 9;
  self.cachePill.layer.shadowOffset = CGSizeMake(0, 3);
  self.cachePill.layer.zPosition = 9998;
  self.cachePill.accessibilityLabel = @"Clear Cache";
  [self.cachePill setTitle:@"" forState:UIControlStateNormal];
  [self.cachePill setImage:TRDGlassIcon(29, 42.0, [UIColor colorWithRed:0.28 green:0.88 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
  [self.cachePill addTarget:self action:@selector(clearAppCacheTapped) forControlEvents:UIControlEventTouchUpInside];
  UIPanGestureRecognizer *cachePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFloatingCache:)];
  cachePan.cancelsTouchesInView = YES;
  [self.cachePill addGestureRecognizer:cachePan];
  [self.view addSubview:self.cachePill];

  self.homeCarLightBeams = [[TRDCarLightBeamsView alloc] initWithFrame:CGRectZero];
  self.homeCarLightBeams.hidden = YES;
  [self.view addSubview:self.homeCarLightBeams];

  self.doorDiagramView = [[TRDDoorDiagramView alloc] initWithFrame:CGRectZero];
  self.doorDiagramView.hidden = YES;
  self.doorDiagramView.clipsToBounds = NO;
  self.doorDiagramView.layer.shadowColor = [UIColor colorWithRed:1.0 green:0.16 blue:0.20 alpha:1.0].CGColor;
  self.doorDiagramView.layer.shadowOpacity = 0.68;
  self.doorDiagramView.layer.shadowRadius = 18.0;
  self.doorDiagramView.layer.shadowOffset = CGSizeMake(0, 6);
  self.doorDiagramView.layer.zPosition = 9990;
  [self.doorDiagramView addTarget:self action:@selector(carStatusTapped) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:self.doorDiagramView];

  self.readyPill = [[UIView alloc]init];
  self.readyPill.userInteractionEnabled = YES;
  [self.readyPill addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggleDrive)]];
  self.readyPill.backgroundColor = [UIColor colorWithRed:.03 green:.12 blue:.07 alpha:.92];
  self.readyPill.layer.cornerRadius = 8;
  self.readyPill.layer.borderWidth = 0.85;
  self.readyPill.layer.borderColor = [UIColor colorWithRed:.25 green:.90 blue:.50 alpha:.45].CGColor;
  UILabel *rpL = [[UILabel alloc]initWithFrame:CGRectMake(0,0,96,16)];
  rpL.tag = 450;
  rpL.font = [UIFont boldSystemFontOfSize:10.5];
  rpL.textColor = [UIColor colorWithRed:.35 green:.98 blue:.55 alpha:1];
  rpL.textAlignment = NSTextAlignmentCenter;
  rpL.text = @"● READY";
  [self.readyPill addSubview:rpL];
  [self.view addSubview:self.readyPill];

  self.gearBadge = [[UIView alloc]init];
  self.gearBadge.backgroundColor = [UIColor colorWithRed:.03 green:.14 blue:.08 alpha:.94];
  self.gearBadge.layer.cornerRadius = 8;
  self.gearBadge.layer.borderWidth = 1.3;
  self.gearBadge.layer.borderColor = [UIColor colorWithRed:.25 green:.85 blue:.45 alpha:.75].CGColor;
  UILabel *gLetter = [[UILabel alloc]initWithFrame:CGRectMake(6, 1, 36, 40)];
  gLetter.tag = 801;
  gLetter.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:34.0] ?: [UIFont boldSystemFontOfSize:32.0];
  gLetter.textAlignment = NSTextAlignmentCenter;
  gLetter.adjustsFontSizeToFitWidth = YES;
  gLetter.minimumScaleFactor = 0.70;
  gLetter.textColor = [UIColor whiteColor];
  gLetter.text = @"D";
  [self.gearBadge addSubview:gLetter];
  UILabel *gWord = [[UILabel alloc]initWithFrame:CGRectMake(44, 2, 114, 38)];
  gWord.tag = 802;
  gWord.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:27.0] ?: [UIFont boldSystemFontOfSize:25.0];
  gWord.textAlignment = NSTextAlignmentCenter;
  gWord.adjustsFontSizeToFitWidth = YES;
  gWord.minimumScaleFactor = 0.60;
  gWord.textColor = [UIColor colorWithRed:.20 green:.92 blue:1.0 alpha:1];
  gWord.text = @"DRIVE";
  [self.gearBadge addSubview:gWord];
  [self.view addSubview:self.gearBadge];

  self.gearButtons = [NSMutableArray array];
  NSArray *gNames = @[@"P", @"R", @"N", @"D", @"B"];
  for(int i=0; i<5; i++){
    UIButton *gb = [UIButton buttonWithType:UIButtonTypeCustom];
    gb.tag = 810 + i;
    [gb setTitle:gNames[i] forState:UIControlStateNormal];
    gb.titleLabel.font = [UIFont boldSystemFontOfSize:15.5];
    gb.layer.cornerRadius = 6;
    gb.layer.borderWidth = 1.2;
    if(i == 0){
      gb.backgroundColor = [UIColor colorWithRed:.05 green:.45 blue:.22 alpha:1];
      gb.layer.borderColor = [UIColor colorWithRed:.25 green:.90 blue:.48 alpha:1].CGColor;
      [gb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
      gb.backgroundColor = [UIColor colorWithWhite:.13 alpha:1];
      gb.layer.borderColor = [UIColor colorWithWhite:.34 alpha:1].CGColor;
      [gb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }
    [gb addTarget:self action:@selector(gearButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self.gearButtons addObject:gb];
    [self.view addSubview:gb];
  }

  self.driveModePills = [NSMutableArray array];
  NSArray *mNames = @[@"EV MODE", @"ECO MODE", @"PWR MODE"];
  for(int i=0; i<3; i++){
    UIButton *mb = [UIButton buttonWithType:UIButtonTypeCustom];
    mb.tag = 820 + i;
    [mb setTitle:mNames[i] forState:UIControlStateNormal];
    mb.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
    mb.titleLabel.adjustsFontSizeToFitWidth = YES;
    mb.titleLabel.minimumScaleFactor = 0.85;
    mb.layer.cornerRadius = 6;
    mb.layer.borderWidth = 1.2;
    if(i == 1){
      mb.backgroundColor = [UIColor colorWithRed:.04 green:.22 blue:.12 alpha:.95];
      mb.layer.borderColor = [UIColor colorWithRed:.25 green:.85 blue:.45 alpha:.9].CGColor;
      [mb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
      mb.backgroundColor = [UIColor colorWithWhite:.13 alpha:1];
      mb.layer.borderColor = [UIColor colorWithWhite:.34 alpha:1].CGColor;
      [mb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }
    [mb addTarget:self action:@selector(driveModePillTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self.driveModePills addObject:mb];
    [self.view addSubview:mb];
  }

  self.frontMotorBox = [[UIView alloc]init];
  self.frontMotorBox.backgroundColor = [UIColor colorWithRed:.02 green:.06 blue:.09 alpha:.95];
  self.frontMotorBox.layer.cornerRadius = 6;
  self.frontMotorBox.layer.borderWidth = 1.2;
  self.frontMotorBox.layer.borderColor = [UIColor colorWithRed:0 green:.80 blue:.95 alpha:.5].CGColor;
  UILabel *fmL1 = [[UILabel alloc]initWithFrame:CGRectMake(8,3,190,20)];fmL1.tag=840;fmL1.font=[UIFont boldSystemFontOfSize:12.0];fmL1.adjustsFontSizeToFitWidth=YES;fmL1.minimumScaleFactor=0.82;fmL1.textColor=[UIColor whiteColor];fmL1.textAlignment=NSTextAlignmentCenter;fmL1.text=@"⚙️ e-CVT: P410 READY";[self.frontMotorBox addSubview:fmL1];
  UILabel *fmL2 = [[UILabel alloc]initWithFrame:CGRectMake(8,23,190,20)];fmL2.tag=841;fmL2.font=[UIFont boldSystemFontOfSize:13.0];fmL2.adjustsFontSizeToFitWidth=YES;fmL2.minimumScaleFactor=0.85;fmL2.textColor=[UIColor colorWithRed:0 green:.90 blue:1 alpha:1];fmL2.textAlignment=NSTextAlignmentCenter;fmL2.text=@"⚡ MOTOR MG1 / MG2";[self.frontMotorBox addSubview:fmL2];
  [self.view addSubview:self.frontMotorBox];

  self.rearBatteryBox = [[UIView alloc]init];
  self.rearBatteryBox.backgroundColor = [UIColor colorWithRed:.02 green:.08 blue:.05 alpha:.95];
  self.rearBatteryBox.layer.cornerRadius = 6;
  self.rearBatteryBox.layer.borderWidth = 1.2;
  self.rearBatteryBox.layer.borderColor = [UIColor colorWithRed:.25 green:.85 blue:.45 alpha:.5].CGColor;
  UILabel *rbL1 = [[UILabel alloc]initWithFrame:CGRectMake(8,3,190,20)];rbL1.font=[UIFont boldSystemFontOfSize:12.0];rbL1.adjustsFontSizeToFitWidth=YES;rbL1.minimumScaleFactor=0.85;rbL1.textColor=[UIColor whiteColor];rbL1.textAlignment=NSTextAlignmentCenter;rbL1.text=@"REAR AXLE (HYBRID PACK)";[self.rearBatteryBox addSubview:rbL1];
  UILabel *rbL2 = [[UILabel alloc]initWithFrame:CGRectMake(8,23,190,20)];rbL2.tag=842;rbL2.font=[UIFont boldSystemFontOfSize:13.0];rbL2.adjustsFontSizeToFitWidth=YES;rbL2.minimumScaleFactor=0.85;rbL2.textColor=[UIColor colorWithRed:.35 green:.98 blue:.50 alpha:1];rbL2.textAlignment=NSTextAlignmentCenter;rbL2.text=@"HV BATTERY PACK 🔋";[self.rearBatteryBox addSubview:rbL2];
  [self.view addSubview:self.rearBatteryBox];

  self.flowBeamLine = [[UIView alloc]init];
  self.flowBeamLine.backgroundColor = [UIColor colorWithRed:0 green:.85 blue:1 alpha:.3];
  self.flowBeamLine.layer.cornerRadius = 2;
  UIView *fDot = [[UIView alloc]initWithFrame:CGRectMake(0,-3,8,8)];fDot.backgroundColor=[UIColor colorWithRed:0 green:.85 blue:1 alpha:1];fDot.layer.cornerRadius=4;[self.flowBeamLine addSubview:fDot];
  UIView *rDot = [[UIView alloc]initWithFrame:CGRectMake(0,-4,10,10)];rDot.tag=831;rDot.backgroundColor=[UIColor colorWithRed:.35 green:.95 blue:.50 alpha:1];rDot.layer.cornerRadius=5;rDot.layer.borderWidth=1.5;rDot.layer.borderColor=[UIColor whiteColor].CGColor;[self.flowBeamLine addSubview:rDot];
  [self.view addSubview:self.flowBeamLine];

  self.homeSpeedoDial = [[TRDAnalogSpeedoDial alloc] initWithFrame:CGRectZero];
  self.homeSpeedoDial.driveStyle = NO;
  [self.homeSpeedoDial.speedLimitBadge addTarget:self action:@selector(toggleSpeedLimit) forControlEvents:UIControlEventTouchUpInside];
  [self.homeSpeedoDial addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggleDrive)]];
  [self.view addSubview:self.homeSpeedoDial];

  self.driveSpeedoDial = [[TRDAnalogSpeedoDial alloc] initWithFrame:CGRectZero];
  self.driveSpeedoDial.driveStyle = YES;
  self.driveSpeedoDial.hidden = YES;
  [self.driveSpeedoDial.speedLimitBadge addTarget:self action:@selector(toggleSpeedLimit) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:self.driveSpeedoDial];

  self.driveShifter = [[TRDVerticalShifterView alloc] initWithFrame:CGRectZero];
  self.driveShifter.hidden = YES;
  self.driveShifter.userInteractionEnabled = YES;
  [self.driveShifter addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(driveShifterTapped:)]];
  [self.view addSubview:self.driveShifter];

  self.drivePowerMeter = [[TRDHybridPowerMeterView alloc] initWithFrame:CGRectZero];
  self.drivePowerMeter.hidden = YES;
  [self.view addSubview:self.drivePowerMeter];

  self.drive3DGrid = [[TRD3DPerspectiveGridView alloc] initWithFrame:CGRectZero];
  self.drive3DGrid.hidden = YES;
  [self.view addSubview:self.drive3DGrid];

  self.homeAiEcoCard = [[UIView alloc] initWithFrame:CGRectZero];
  self.homeAiEcoCard.backgroundColor = [UIColor colorWithRed:.02 green:.07 blue:.05 alpha:1.0];
  self.homeAiEcoCard.opaque = YES;
  self.homeAiEcoCard.layer.cornerRadius = 10;
  self.homeAiEcoCard.layer.borderWidth = 1.0;
  self.homeAiEcoCard.layer.borderColor = [UIColor colorWithRed:.25 green:.75 blue:.40 alpha:.4].CGColor;
  self.homeAiEcoCard.userInteractionEnabled = YES;
  [self.homeAiEcoCard addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(cycleHomeWidgetMode)]];
  [self.view addSubview:self.homeAiEcoCard];

  NSArray *qTitles = @[@"📷 กล้องหลัง H109Y", @"🎙️ สั่งเสียงหาเพลง", @"🗺️ แผนที่นำทาง"];
  SEL qActions[3] = {@selector(openCamera), @selector(voiceMusicTapped), @selector(openMap)};
  for(int qi=0; qi<3; qi++){
    UIButton *qb = [UIButton buttonWithType:UIButtonTypeCustom];
    qb.tag = 510 + qi;
    qb.frame = CGRectMake(10, 34 + qi * 45, 212, 39);
    qb.backgroundColor = [UIColor colorWithRed:0.04 green:0.14 blue:0.22 alpha:1.0];
    qb.layer.cornerRadius = 8;
    qb.layer.borderWidth = 1.0;
    qb.layer.borderColor = [UIColor colorWithRed:0.15 green:0.85 blue:1.0 alpha:0.55].CGColor;
    qb.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    [qb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [qb setTitle:qTitles[qi] forState:UIControlStateNormal];
    [qb addTarget:self action:qActions[qi] forControlEvents:UIControlEventTouchUpInside];
    qb.hidden = YES;
    [self.homeAiEcoCard addSubview:qb];
  }

  UILabel *ecoH = [[UILabel alloc] initWithFrame:CGRectMake(10, 6, 214, 22)];
  ecoH.tag = 501;
  ecoH.font = [UIFont boldSystemFontOfSize:14.0];
  ecoH.adjustsFontSizeToFitWidth = YES;
  ecoH.minimumScaleFactor = 0.88;
  ecoH.textColor = [UIColor colorWithRed:.35 green:.95 blue:.50 alpha:1];
  ecoH.text = @"🌱 AI ECO COACH  •  ♻️ +14 Wh";
  [self.homeAiEcoCard addSubview:ecoH];

  UILabel *ecoS = [[UILabel alloc] initWithFrame:CGRectMake(10, 29, 214, 25)];
  ecoS.tag = 502;
  ecoS.font = [UIFont boldSystemFontOfSize:16.0];
  ecoS.adjustsFontSizeToFitWidth = YES;
  ecoS.minimumScaleFactor = 0.88;
  ecoS.textColor = [UIColor whiteColor];
  ecoS.text = @"ECO 92 / 100  [ GRADE A+ ]";
  [self.homeAiEcoCard addSubview:ecoS];

  UILabel *ecoD = [[UILabel alloc] initWithFrame:CGRectMake(10, 54, 214, 118)];
  ecoD.tag = 503;
  ecoD.numberOfLines = 4;
  ecoD.font = [UIFont boldSystemFontOfSize:14.0];
  ecoD.adjustsFontSizeToFitWidth = YES;
  ecoD.minimumScaleFactor = 0.88;
  ecoD.textColor = [UIColor whiteColor];
  ecoD.text = @"• HYBRID SYSTEM: 100% READY\n• THROTTLE: นุ่มนวล ประหยัดสูงสุด\n• REGEN BRAKING: ชาร์จไฟดีเยี่ยม\n• ECB BRAKE: แรงดันเบรกปกติ";
  [self.homeAiEcoCard addSubview:ecoD];

  self.homeThermalsCard = [[UIView alloc] initWithFrame:CGRectZero];
  self.homeThermalsCard.backgroundColor = [UIColor colorWithRed:.02 green:.045 blue:.06 alpha:.92];
  self.homeThermalsCard.layer.cornerRadius = 10;
  self.homeThermalsCard.layer.borderWidth = 1.0;
  self.homeThermalsCard.layer.borderColor = [UIColor colorWithWhite:.18 alpha:1].CGColor;
  [self.view addSubview:self.homeThermalsCard];

  UILabel *tRow1 = [[UILabel alloc] initWithFrame:CGRectMake(10, 8, 214, 52)];
  tRow1.tag = 601;
  tRow1.numberOfLines = 2;
  tRow1.font = [UIFont boldSystemFontOfSize:14.0];
  tRow1.adjustsFontSizeToFitWidth = YES;
  tRow1.minimumScaleFactor = 0.88;
  tRow1.textColor = [UIColor whiteColor];
  tRow1.text = @"🌡️ ENGINE COOLANT : 88 °C\n     น้ำหล่อเย็นเครื่องยนต์ (ปกติ)";
  [self.homeThermalsCard addSubview:tRow1];

  UILabel *tRow2 = [[UILabel alloc] initWithFrame:CGRectMake(10, 66, 214, 52)];
  tRow2.tag = 602;
  tRow2.numberOfLines = 2;
  tRow2.font = [UIFont boldSystemFontOfSize:14.0];
  tRow2.adjustsFontSizeToFitWidth = YES;
  tRow2.minimumScaleFactor = 0.88;
  tRow2.textColor = [UIColor colorWithRed:0.65 green:0.94 blue:1.0 alpha:1];
  tRow2.text = @"❄️ CABIN A/C : 24.5 °C\n     INVERTER : 42 °C (อินเวอร์เตอร์)";
  [self.homeThermalsCard addSubview:tRow2];

  UILabel *tRow3 = [[UILabel alloc] initWithFrame:CGRectMake(10, 124, 214, 52)];
  tRow3.tag = 603;
  tRow3.numberOfLines = 2;
  tRow3.font = [UIFont boldSystemFontOfSize:14.0];
  tRow3.adjustsFontSizeToFitWidth = YES;
  tRow3.minimumScaleFactor = 0.88;
  tRow3.textColor = [UIColor colorWithRed:.35 green:.96 blue:.52 alpha:1];
  tRow3.text = @"🔋 AUX 12V BATTERY : 13.84 V\n     แบตเตอรี่ 12V ชาร์จไฟปกติ";
  [self.homeThermalsCard addSubview:tRow3];

  self.driveClockCard = [[UIView alloc] initWithFrame:CGRectZero];
  self.driveClockCard.backgroundColor = [UIColor colorWithRed:.03 green:.06 blue:.09 alpha:.9];
  self.driveClockCard.layer.cornerRadius = 12;
  self.driveClockCard.layer.borderWidth = 1.0;
  self.driveClockCard.layer.borderColor = [UIColor colorWithWhite:.2 alpha:1].CGColor;
  self.driveClockCard.hidden = YES;
  [self.view addSubview:self.driveClockCard];

  self.driveBatteryCard = [[UIView alloc] initWithFrame:CGRectZero];
  self.driveBatteryCard.backgroundColor = [UIColor colorWithRed:.03 green:.06 blue:.09 alpha:.9];
  self.driveBatteryCard.layer.cornerRadius = 12;
  self.driveBatteryCard.layer.borderWidth = 1.0;
  self.driveBatteryCard.layer.borderColor = [UIColor colorWithWhite:.2 alpha:1].CGColor;
  self.driveBatteryCard.hidden = YES;
  [self.view addSubview:self.driveBatteryCard];

  self.driveTripCard = [[UIView alloc] initWithFrame:CGRectZero];
  self.driveTripCard.backgroundColor = [UIColor colorWithRed:.03 green:.06 blue:.09 alpha:.9];
  self.driveTripCard.layer.cornerRadius = 12;
  self.driveTripCard.layer.borderWidth = 1.0;
  self.driveTripCard.layer.borderColor = [UIColor colorWithWhite:.2 alpha:1].CGColor;
  self.driveTripCard.hidden = YES;
  [self.view addSubview:self.driveTripCard];

  self.driveEqBtn = [UIButton buttonWithType:UIButtonTypeCustom];
  [self.driveEqBtn setTitle:@"🎚️ JBL EQ SOUND" forState:UIControlStateNormal];
  self.driveEqBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
  self.driveEqBtn.backgroundColor = [UIColor colorWithRed:.04 green:.10 blue:.16 alpha:.9];
  self.driveEqBtn.layer.cornerRadius = 8;
  self.driveEqBtn.layer.borderWidth = 1.0;
  self.driveEqBtn.layer.borderColor = [UIColor colorWithRed:0 green:.85 blue:1 alpha:.4].CGColor;
  [self.driveEqBtn addTarget:self action:@selector(openDriveEQ) forControlEvents:UIControlEventTouchUpInside];
  self.driveEqBtn.hidden = YES;
  [self.view addSubview:self.driveEqBtn];

  self.driveExitBtn = [UIButton buttonWithType:UIButtonTypeCustom];
  [self.driveExitBtn setTitle:@"🏠 EXIT TO HOME" forState:UIControlStateNormal];
  self.driveExitBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
  self.driveExitBtn.backgroundColor = [UIColor colorWithRed:.12 green:.06 blue:.08 alpha:.9];
  self.driveExitBtn.layer.cornerRadius = 8;
  self.driveExitBtn.layer.borderWidth = 1.0;
  self.driveExitBtn.layer.borderColor = [UIColor colorWithRed:1 green:.3 blue:.3 alpha:.4].CGColor;
  [self.driveExitBtn addTarget:self action:@selector(homePage) forControlEvents:UIControlEventTouchUpInside];
  self.driveExitBtn.hidden = YES;
  [self.view addSubview:self.driveExitBtn];


  self.blockGraphView = [[TRD14BlockGraphView alloc]initWithFrame:CGRectZero];
  self.blockGraphView.voltages = @[@16.23,@16.24,@16.23,@16.24,@16.22,@16.23,@16.24,@16.23,@16.22,@16.24,@16.23,@16.22,@16.24,@16.23];
  [self.view addSubview:self.blockGraphView];

 self.driveLeftCard=[[UIView alloc]init];self.driveLeftCard.backgroundColor=[UIColor colorWithRed:.06 green:.07 blue:.09 alpha:.92];self.driveLeftCard.layer.cornerRadius=14;self.driveLeftCard.layer.borderWidth=1.2;self.driveLeftCard.layer.borderColor=[blue colorWithAlphaComponent:.35].CGColor;self.driveLeftCard.hidden=YES;self.driveLeftCard.userInteractionEnabled=NO;[self.view addSubview:self.driveLeftCard];
 self.driveRightCard=[[UIView alloc]init];self.driveRightCard.backgroundColor=[UIColor colorWithRed:.06 green:.07 blue:.09 alpha:.92];self.driveRightCard.layer.cornerRadius=14;self.driveRightCard.layer.borderWidth=1.2;self.driveRightCard.layer.borderColor=[blue colorWithAlphaComponent:.35].CGColor;self.driveRightCard.hidden=YES;self.driveRightCard.userInteractionEnabled=NO;[self.view addSubview:self.driveRightCard];
 self.carGlow=[UIView new];self.carGlow.userInteractionEnabled=NO;self.carGlow.hidden=YES;CAGradientLayer *glow=[CAGradientLayer layer];glow.name=@"carGlow";glow.startPoint=CGPointMake(0,.5);glow.endPoint=CGPointMake(1,.5);[self.carGlow.layer addSublayer:glow];[self.view addSubview:self.carGlow];
 self.carImage=[[UIImageView alloc]initWithImage:[UIImage imageNamed:@"TRDRealPrius.png"]];self.carImage.contentMode=UIViewContentModeScaleAspectFit;self.carImage.userInteractionEnabled=YES;[self.carImage addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggleDrive)]];[self.view addSubview:self.carImage];
 self.arc=[CAShapeLayer layer];self.arc.fillColor=[UIColor clearColor].CGColor;self.arc.strokeColor=[UIColor colorWithWhite:.15 alpha:1].CGColor;self.arc.lineWidth=5;self.arc.lineCap=kCALineCapRound;[self.view.layer addSublayer:self.arc];
 self.progress=[CAShapeLayer layer];self.progress.fillColor=[UIColor clearColor].CGColor;self.progress.strokeColor=blue.CGColor;self.progress.lineWidth=5;self.progress.lineCap=kCALineCapRound;self.progress.strokeEnd=0;[self.view.layer addSublayer:self.progress];
 self.speed=[self label:110 color:[UIColor whiteColor]];self.speed.font=[UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:110];self.speed.textAlignment=NSTextAlignmentCenter;self.speed.text=@"--";
 self.unit=[self label:16 color:blue];self.unit.text=@"km/h  /  GPS";self.unit.textAlignment=NSTextAlignmentCenter;
 self.gpsStatus=[self label:13 color:[UIColor lightGrayColor]];self.gpsStatus.textAlignment=NSTextAlignmentCenter;self.gpsStatus.text=@"WAITING FOR GPS";
 self.compassLabel=[self label:13 color:blue];self.compassLabel.textAlignment=NSTextAlignmentCenter;self.compassLabel.text=@"🧭 N  000°";self.compassLabel.font=[UIFont boldSystemFontOfSize:12];
 self.speedLimit=90;
 self.speedLimitBtn=[UIButton buttonWithType:UIButtonTypeCustom];self.speedLimitBtn.backgroundColor=[UIColor colorWithRed:.85 green:.05 blue:.10 alpha:.18];self.speedLimitBtn.layer.cornerRadius=14;self.speedLimitBtn.layer.borderWidth=2;self.speedLimitBtn.layer.borderColor=[UIColor colorWithRed:.95 green:.10 blue:.15 alpha:.9].CGColor;[self.speedLimitBtn setTitle:@"90" forState:UIControlStateNormal];[self.speedLimitBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];self.speedLimitBtn.titleLabel.font=[UIFont boldSystemFontOfSize:13];[self.speedLimitBtn addTarget:self action:@selector(toggleSpeedLimit) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.speedLimitBtn];
 self.brakeStatusCard=[UIButton buttonWithType:UIButtonTypeCustom];self.brakeStatusCard.backgroundColor=[UIColor colorWithRed:.04 green:.08 blue:.05 alpha:.88];self.brakeStatusCard.layer.cornerRadius=8;self.brakeStatusCard.layer.borderWidth=1.2;self.brakeStatusCard.layer.borderColor=[UIColor colorWithRed:.25 green:.75 blue:.40 alpha:.45].CGColor;[self.brakeStatusCard addTarget:self action:@selector(openBrakeDiagnosticsMenu) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.brakeStatusCard];UILabel *bTitle=[[UILabel alloc]initWithFrame:CGRectMake(8,4,172,16)];bTitle.tag=501;bTitle.font=[UIFont boldSystemFontOfSize:10.5];bTitle.textColor=[UIColor colorWithRed:.35 green:.92 blue:.45 alpha:1];bTitle.text=@"🛡️ BRAKE / ABS: NORMAL";bTitle.userInteractionEnabled=NO;[self.brakeStatusCard addSubview:bTitle];UILabel *bSub=[[UILabel alloc]initWithFrame:CGRectMake(8,20,172,16)];bSub.tag=502;bSub.font=[UIFont systemFontOfSize:9.5];bSub.textColor=[UIColor colorWithWhite:.75 alpha:1];bSub.text=@"FLUID: OK • PUMP: 18.5 MPa";bSub.userInteractionEnabled=NO;[self.brakeStatusCard addSubview:bSub];[self refreshBrakeStatus];
 self.hybridSocCard=[UIButton buttonWithType:UIButtonTypeCustom];self.hybridSocCard.backgroundColor=[UIColor colorWithRed:.02 green:.07 blue:.06 alpha:.88];self.hybridSocCard.layer.cornerRadius=8;self.hybridSocCard.layer.borderWidth=1.2;self.hybridSocCard.layer.borderColor=[UIColor colorWithRed:.0 green:.78 blue:.55 alpha:.45].CGColor;[self.hybridSocCard addTarget:self action:@selector(openHybridDiagnosticsMenu) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.hybridSocCard];UILabel *hTitle=[[UILabel alloc]initWithFrame:CGRectMake(8,4,172,16)];hTitle.tag=601;hTitle.font=[UIFont boldSystemFontOfSize:10.5];hTitle.textColor=[UIColor colorWithRed:.0 green:.92 blue:.70 alpha:1];hTitle.text=@"🔋 HYBRID SOC: 74% (EV READY)";hTitle.userInteractionEnabled=NO;[self.hybridSocCard addSubview:hTitle];UILabel *hSub=[[UILabel alloc]initWithFrame:CGRectMake(8,20,172,16)];hSub.tag=602;hSub.font=[UIFont systemFontOfSize:9.5];hSub.textColor=[UIColor colorWithWhite:.75 alpha:1];hSub.text=@"ECT: 89°C • INV: 42°C • 14.1V";hSub.userInteractionEnabled=NO;[self.hybridSocCard addSubview:hSub];[self refreshHybridStatus];
 self.energyFlowLabel=[self label:12 color:[UIColor colorWithRed:.0 green:.9 blue:.5 alpha:1]];self.energyFlowLabel.textAlignment=NSTextAlignmentCenter;self.energyFlowLabel.font=[UIFont boldSystemFontOfSize:11];self.energyFlowLabel.text=@"⚡ EV MOTOR · READY";
 self.gps=[CLLocationManager new];self.gps.delegate=self;self.gps.desiredAccuracy=kCLLocationAccuracyBest;self.gps.distanceFilter=kCLDistanceFilterNone;self.gps.activityType=CLActivityTypeAutomotiveNavigation;
 self.audioBars=[[AudioBars alloc]init];[self.view addSubview:self.audioBars];
 self.network=[self label:14 color:[UIColor lightGrayColor]];self.network.textAlignment=NSTextAlignmentRight;self.network.hidden=YES;
 self.statusStrip=[UIView new];self.statusStrip.backgroundColor=[UIColor colorWithRed:0.045 green:0.060 blue:0.090 alpha:0.92];self.statusStrip.layer.cornerRadius=11;self.statusStrip.layer.borderWidth=0.85;self.statusStrip.layer.borderColor=[UIColor colorWithWhite:1.0 alpha:0.12].CGColor;self.statusStrip.clipsToBounds=YES;[self.view addSubview:self.statusStrip];NSMutableArray *chips=[NSMutableArray array];for(NSString *name in @[@"CAR BT",@"WI-FI",@"AUDIO",@"GPS",@"POWER"]){UIButton *chip=[UIButton buttonWithType:UIButtonTypeCustom];chip.backgroundColor=[UIColor clearColor];chip.layer.cornerRadius=6;chip.layer.borderWidth=0;chip.tag=310+chips.count;[chip addTarget:self action:@selector(statusChipTapped:) forControlEvents:UIControlEventTouchUpInside];UILabel *title=[UILabel new];title.tag=301;title.text=name;title.font=[UIFont boldSystemFontOfSize:8];title.textColor=[UIColor colorWithWhite:.52 alpha:1];title.textAlignment=NSTextAlignmentCenter;title.userInteractionEnabled=NO;[chip addSubview:title];UILabel *value=[UILabel new];value.tag=302;value.font=[UIFont boldSystemFontOfSize:11];value.adjustsFontSizeToFitWidth=YES;value.minimumScaleFactor=.7;value.textColor=[UIColor lightGrayColor];value.textAlignment=NSTextAlignmentCenter;value.lineBreakMode=NSLineBreakByTruncatingMiddle;value.userInteractionEnabled=NO;[chip addSubview:value];[self.statusStrip addSubview:chip];[chips addObject:chip];}self.statusChips=chips;
 self.clock=[self label:160 color:[UIColor whiteColor]];self.clock.font=[UIFont fontWithName:@"HelveticaNeue-UltraLight" size:160]?:[UIFont systemFontOfSize:160];self.clock.textAlignment=NSTextAlignmentCenter;self.clock.adjustsFontSizeToFitWidth=YES;
 self.date=[self label:22 color:[UIColor colorWithWhite:.72 alpha:1]];self.date.textAlignment=NSTextAlignmentCenter;
 self.nowPanel=[[UIView alloc]init];self.nowPanel.backgroundColor=[UIColor colorWithWhite:.055 alpha:.95];self.nowPanel.layer.cornerRadius=6;self.nowPanel.layer.borderWidth=1;self.nowPanel.layer.borderColor=[UIColor colorWithWhite:.17 alpha:1].CGColor;[self.view addSubview:self.nowPanel];
 self.sourceBadge=[[UILabel alloc]init];self.sourceBadge.font=[UIFont boldSystemFontOfSize:10];self.sourceBadge.textAlignment=NSTextAlignmentCenter;self.sourceBadge.layer.cornerRadius=4;self.sourceBadge.clipsToBounds=YES;self.sourceBadge.textColor=[UIColor whiteColor];self.sourceBadge.backgroundColor=[blue colorWithAlphaComponent:.28];self.sourceBadge.layer.borderWidth=1;self.sourceBadge.layer.borderColor=[blue colorWithAlphaComponent:.6].CGColor;self.sourceBadge.text=@"MUSIC";self.sourceBadge.userInteractionEnabled=YES;UITapGestureRecognizer *btap=[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(openMusic)];[self.sourceBadge addGestureRecognizer:btap];[self.nowPanel addSubview:self.sourceBadge];
 self.artwork=[[UIImageView alloc]init];self.artwork.contentMode=UIViewContentModeScaleAspectFill;self.artwork.clipsToBounds=YES;self.artwork.layer.cornerRadius=4;self.artwork.userInteractionEnabled=YES;[self.artwork addGestureRecognizer:[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(openUpNextQueue)]];[self.view addSubview:self.artwork];self.artPlaceholder=[self label:28 color:blue];self.artPlaceholder.text=@"♫";self.artPlaceholder.textAlignment=NSTextAlignmentCenter;self.artPlaceholder.userInteractionEnabled=YES;[self.artPlaceholder addGestureRecognizer:[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(openUpNextQueue)]];
 self.trackTime=[self label:10 color:[UIColor colorWithWhite:.65 alpha:1]];self.trackTime.textAlignment=NSTextAlignmentRight;self.trackTime.adjustsFontSizeToFitWidth=YES;self.trackTime.text=@"--:-- / --:--";self.trackProgress=[[UIProgressView alloc]initWithProgressViewStyle:UIProgressViewStyleDefault];self.trackProgress.progressTintColor=blue;self.trackProgress.trackTintColor=[UIColor colorWithWhite:.18 alpha:1];self.trackProgress.userInteractionEnabled=NO;[self.view addSubview:self.trackProgress];
 self.trackScrubOverlay=[[UIView alloc]initWithFrame:CGRectZero];self.trackScrubOverlay.backgroundColor=[UIColor clearColor];self.trackScrubOverlay.userInteractionEnabled=YES;[self.trackScrubOverlay addGestureRecognizer:[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(handleTrackScrub:)]];[self.trackScrubOverlay addGestureRecognizer:[[UIPanGestureRecognizer alloc]initWithTarget:self action:@selector(handleTrackScrub:)]];[self.view addSubview:self.trackScrubOverlay];
 self.queueBtn=[UIButton buttonWithType:UIButtonTypeCustom];self.queueBtn.hidden=YES;[self.queueBtn setTitle:@"☰ QUEUE" forState:UIControlStateNormal];[self.queueBtn setTitleColor:[UIColor colorWithWhite:0.95 alpha:1.0] forState:UIControlStateNormal];self.queueBtn.titleLabel.font=[UIFont systemFontOfSize:11.0 weight:UIFontWeightBold];[self.queueBtn addTarget:self action:@selector(openUpNextQueue) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.queueBtn];
 NSUserDefaults *lyUd=[NSUserDefaults standardUserDefaults];
 self.liveLyricsEnabled=([lyUd objectForKey:@"TRDLiveLyricsEnabled"] ? [lyUd boolForKey:@"TRDLiveLyricsEnabled"] : YES);
 self.lyricsBtn=[UIButton buttonWithType:UIButtonTypeCustom];self.lyricsBtn.hidden=YES;[self.lyricsBtn setTitle:@"LYRICS" forState:UIControlStateNormal];self.lyricsBtn.titleLabel.font=[UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];[self.lyricsBtn addTarget:self action:@selector(toggleLiveLyrics) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.lyricsBtn];
 self.favHeartBtn=[UIButton buttonWithType:UIButtonTypeCustom];self.favHeartBtn.hidden=YES;[self.favHeartBtn setTitle:@"FAV" forState:UIControlStateNormal];self.favHeartBtn.titleLabel.font=[UIFont systemFontOfSize:11.5 weight:UIFontWeightHeavy];[self.favHeartBtn addTarget:self action:@selector(openFavoritesDeck) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.favHeartBtn];
 self.lyricsLabel=[[UILabel alloc]initWithFrame:CGRectZero];self.lyricsLabel.hidden=YES;self.lyricsLabel.font=[UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];self.lyricsLabel.textColor=[UIColor colorWithWhite:0.96 alpha:0.96];self.lyricsLabel.textAlignment=NSTextAlignmentLeft;self.lyricsLabel.lineBreakMode=NSLineBreakByTruncatingTail;self.lyricsLabel.userInteractionEnabled=NO;[self.view addSubview:self.lyricsLabel];
 self.artist=[self label:12 color:[UIColor lightGrayColor]];self.artist.adjustsFontSizeToFitWidth=YES;
 self.carStatus=[self label:13 color:[UIColor lightGrayColor]];self.carStatus.textAlignment=NSTextAlignmentCenter;self.carStatus.text=@"CAR DISCONNECTED";self.carStatus.font=[UIFont boldSystemFontOfSize:13];self.carStatus.userInteractionEnabled=YES;[self.carStatus addGestureRecognizer:[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(carStatusTapped)]];
 TRDMarqueeLabel *mqSong=[[TRDMarqueeLabel alloc]initWithFrame:CGRectZero];mqSong.font=[UIFont boldSystemFontOfSize:18];mqSong.textColor=[UIColor colorWithRed:1 green:.78 blue:.42 alpha:1];mqSong.textAlignment=NSTextAlignmentLeft;mqSong.backgroundColor=[UIColor clearColor];mqSong.userInteractionEnabled=YES;[mqSong addGestureRecognizer:[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(openUpNextQueue)]];self.song=mqSong;[self.view addSubview:self.song];
 self.hint=[self label:15 color:[UIColor grayColor]];self.hint.textAlignment=NSTextAlignmentCenter;self.hint.text=@"Tap anywhere to return";self.hint.hidden=YES;
 self.clockHud=[[UIView alloc]init];self.clockHud.backgroundColor=[UIColor colorWithRed:.05 green:.05 blue:.06 alpha:.94];self.clockHud.layer.cornerRadius=8;self.clockHud.layer.borderWidth=1;self.clockHud.layer.borderColor=[blue colorWithAlphaComponent:.38].CGColor;self.clockHud.userInteractionEnabled=NO;self.clockHud.hidden=YES;[self.view addSubview:self.clockHud];UIView *hudAccent=[[UIView alloc]initWithFrame:CGRectMake(0,16,4,76)];hudAccent.tag=401;hudAccent.backgroundColor=blue;[self.clockHud addSubview:hudAccent];UILabel *hudSpeed=[[UILabel alloc]initWithFrame:CGRectMake(16,8,168,70)];hudSpeed.tag=402;hudSpeed.font=[UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:72]?:[UIFont boldSystemFontOfSize:72];hudSpeed.textColor=[UIColor whiteColor];hudSpeed.textAlignment=NSTextAlignmentCenter;hudSpeed.adjustsFontSizeToFitWidth=YES;hudSpeed.text=@"--";[self.clockHud addSubview:hudSpeed];UILabel *hudUnit=[[UILabel alloc]initWithFrame:CGRectMake(16,76,168,22)];hudUnit.tag=403;hudUnit.font=[UIFont boldSystemFontOfSize:13];hudUnit.textColor=blue;hudUnit.textAlignment=NSTextAlignmentCenter;hudUnit.text=@"km/h  •  GPS HUD";[self.clockHud addSubview:hudUnit];UIView *hudDiv=[[UIView alloc]initWithFrame:CGRectMake(196,18,1,72)];hudDiv.tag=404;hudDiv.backgroundColor=[UIColor colorWithWhite:.18 alpha:1];[self.clockHud addSubview:hudDiv];UILabel *hudGps=[[UILabel alloc]initWithFrame:CGRectMake(214,16,230,22)];hudGps.tag=405;hudGps.font=[UIFont boldSystemFontOfSize:13];hudGps.textColor=[UIColor colorWithWhite:.76 alpha:1];hudGps.adjustsFontSizeToFitWidth=YES;hudGps.text=@"WAITING FOR GPS";[self.clockHud addSubview:hudGps];UILabel *hudAcc=[[UILabel alloc]initWithFrame:CGRectMake(214,43,230,20)];hudAcc.tag=406;hudAcc.font=[UIFont systemFontOfSize:12];hudAcc.textColor=[UIColor colorWithWhite:.55 alpha:1];hudAcc.adjustsFontSizeToFitWidth=YES;hudAcc.text=@"SIGNAL  •  SEARCHING SATELLITES";[self.clockHud addSubview:hudAcc];UILabel *hudTrip=[[UILabel alloc]initWithFrame:CGRectMake(214,68,230,22)];hudTrip.tag=407;hudTrip.font=[UIFont boldSystemFontOfSize:12];hudTrip.textColor=blue;hudTrip.adjustsFontSizeToFitWidth=YES;hudTrip.text=@"TRIP  AUTO  •  WAITING FOR MOVEMENT";[self.clockHud addSubview:hudTrip];
 self.clockFormat=[NSDateFormatter new];self.clockFormat.locale=[[NSLocale alloc]initWithLocaleIdentifier:@"en_US_POSIX"];self.clockFormat.dateFormat=@"HH:mm";self.dateFormat=[NSDateFormatter new];self.dateFormat.locale=[[NSLocale alloc]initWithLocaleIdentifier:@"en_US_POSIX"];self.dateFormat.dateFormat=@"EEEE, d MMMM yyyy";
 self.cards=[NSMutableArray array];NSArray *names=@[@"YouTube",@"audioNINJA",@"Maps",@"Camera",@"Settings",@"Full Clock"];
 for(int i=0;i<6;i++){UIButton *b=[UIButton buttonWithType:UIButtonTypeCustom];b.tag=i+1;b.backgroundColor=[UIColor colorWithRed:.065 green:.065 blue:.075 alpha:1];b.layer.cornerRadius=7;b.layer.borderWidth=1;b.layer.borderColor=[UIColor colorWithRed:.25 green:.12 blue:.14 alpha:1].CGColor;UILabel *title=[UILabel new];title.tag=100;title.text=names[i];title.font=[UIFont boldSystemFontOfSize:24];title.textColor=i==0?blue:[UIColor whiteColor];[b addSubview:title];DashIcon *icon=[[DashIcon alloc]init];icon.kind=i+1;icon.tag=104;icon.backgroundColor=[UIColor clearColor];icon.userInteractionEnabled=NO;[b addSubview:icon];b.accessibilityLabel=names[i];UIView *accent=[[UIView alloc]init];accent.tag=102;accent.backgroundColor=blue;accent.userInteractionEnabled=NO;[b addSubview:accent];title.userInteractionEnabled=NO;b.clipsToBounds=YES;[b addTarget:self action:@selector(navTouchDown:forEvent:) forControlEvents:UIControlEventTouchDown];[b addTarget:self action:@selector(cancelNavigationTouch:forEvent:) forControlEvents:(UIControlEventTouchCancel|UIControlEventTouchUpOutside|UIControlEventTouchDragExit)];[b addTarget:self action:@selector(card:forEvent:) forControlEvents:UIControlEventTouchUpInside];[self.cards addObject:b];[self.view addSubview:b];}
 self.controls=[UIView new];[self.view addSubview:self.controls];NSArray *commands=@[@"Previous",@"Play / Pause",@"Next",@"Equalizer"];for(int i=0;i<4;i++){UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];b.tag=20+i;b.backgroundColor=[UIColor colorWithRed:.11 green:.055 blue:.065 alpha:1];b.layer.cornerRadius=7;b.layer.borderWidth=1;b.layer.borderColor=[UIColor colorWithRed:.35 green:.10 blue:.13 alpha:1].CGColor;b.accessibilityLabel=commands[i];if(i<3){DashIcon *icon=[[DashIcon alloc]init];icon.kind=7+i;icon.tag=105;icon.backgroundColor=[UIColor clearColor];icon.userInteractionEnabled=NO;[b addSubview:icon];}else [b setTitle:commands[i] forState:UIControlStateNormal];[b setTitleColor:blue forState:UIControlStateNormal];b.titleLabel.font=[UIFont boldSystemFontOfSize:22];[b addTarget:self action:@selector(media:) forControlEvents:UIControlEventTouchUpInside];[self.controls addSubview:b];}
 self.navigation=[UIView new];self.navigation.backgroundColor=[UIColor colorWithWhite:.035 alpha:1];self.navigation.layer.borderWidth=1;self.navigation.layer.borderColor=[UIColor colorWithWhite:.16 alpha:1].CGColor;[self.view addSubview:self.navigation];NSMutableArray *nav=[NSMutableArray array];NSArray *navNames=@[@"HOME",@"CARPLAY",@"MAPS",@"YOUTUBE",@"audioNINJA",@"CAMERA",@"SETTINGS"];NSInteger kinds[]={10,15,3,1,2,4,5};NSInteger tags[]={60,66,62,67,61,65,68};for(int i=0;i<7;i++){UIButton *b=[UIButton buttonWithType:UIButtonTypeCustom];b.tag=tags[i];b.clipsToBounds=YES;b.accessibilityLabel=navNames[i];b.layer.cornerRadius=8;DashIcon *icon=[DashIcon new];icon.kind=kinds[i];icon.tag=201;icon.backgroundColor=[UIColor clearColor];icon.userInteractionEnabled=NO;[b addSubview:icon];UILabel *text=[UILabel new];text.tag=202;text.text=navNames[i];text.textColor=[UIColor lightGrayColor];text.font=[UIFont boldSystemFontOfSize:13];text.userInteractionEnabled=NO;[b addSubview:text];UIView *line=[UIView new];line.tag=203;line.backgroundColor=blue;line.userInteractionEnabled=NO;[b addSubview:line];[b addTarget:self action:@selector(navTouchDown:forEvent:) forControlEvents:UIControlEventTouchDown];[b addTarget:self action:@selector(cancelNavigationTouch:forEvent:) forControlEvents:(UIControlEventTouchCancel|UIControlEventTouchUpOutside|UIControlEventTouchDragExit)];[b addTarget:self action:@selector(navigate:forEvent:) forControlEvents:UIControlEventTouchUpInside];[self.navigation addSubview:b];[nav addObject:b];}self.navButtons=nav;
 self.musicHeading=[self label:16 color:blue];self.musicHeading.text=@"NOW PLAYING";self.musicHeading.font=[UIFont boldSystemFontOfSize:16];self.musicHeading.hidden=YES;self.browseMusic=[UIButton buttonWithType:UIButtonTypeCustom];[self.browseMusic setTitle:@"Browse music" forState:UIControlStateNormal];self.browseMusic.titleLabel.font=[UIFont boldSystemFontOfSize:16];self.browseMusic.backgroundColor=[UIColor colorWithWhite:.09 alpha:1];self.browseMusic.layer.cornerRadius=7;self.browseMusic.layer.borderWidth=1;self.browseMusic.layer.borderColor=[UIColor colorWithWhite:.25 alpha:1].CGColor;[self.browseMusic addTarget:self action:@selector(showMusicSources:) forControlEvents:UIControlEventTouchUpInside];self.browseMusic.hidden=YES;[self.view addSubview:self.browseMusic];[self.nowPanel addGestureRecognizer:[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(openUpNextQueue)]];
 self.tripView=[TRDTripView new];self.tripView.hidden=YES;[self.view addSubview:self.tripView];[self.tripView.run addTarget:self action:@selector(toggleTrip) forControlEvents:UIControlEventTouchUpInside];[self.tripView.reset addTarget:self action:@selector(resetTripMenu) forControlEvents:UIControlEventTouchUpInside];[self.tripView.close addTarget:self action:@selector(homePage) forControlEvents:UIControlEventTouchUpInside];self.driveTripButton=[UIButton buttonWithType:UIButtonTypeCustom];self.driveTripButton.titleLabel.font=[UIFont boldSystemFontOfSize:14];self.driveTripButton.titleLabel.adjustsFontSizeToFitWidth=YES;self.driveTripButton.titleLabel.minimumScaleFactor=.8;self.driveTripButton.backgroundColor=[UIColor colorWithWhite:.055 alpha:1];self.driveTripButton.layer.cornerRadius=8;self.driveTripButton.layer.borderWidth=1;self.driveTripButton.layer.borderColor=[UIColor colorWithWhite:.2 alpha:1].CGColor;self.driveTripButton.accessibilityLabel=@"Open GPS trip summary";UIGraphicsBeginImageContextWithOptions(CGSizeMake(24,24),NO,0);[[UIColor whiteColor]setStroke];UIBezierPath *pin=[UIBezierPath bezierPath];pin.lineWidth=1.8;[pin moveToPoint:CGPointMake(12,22)];[pin addCurveToPoint:CGPointMake(4,9) controlPoint1:CGPointMake(10,18) controlPoint2:CGPointMake(4,13)];[pin addArcWithCenter:CGPointMake(12,9) radius:8 startAngle:M_PI endAngle:0 clockwise:YES];[pin addCurveToPoint:CGPointMake(12,22) controlPoint1:CGPointMake(20,13) controlPoint2:CGPointMake(14,18)];[pin stroke];UIBezierPath *pinCenter=[UIBezierPath bezierPathWithOvalInRect:CGRectMake(9,6,6,6)];pinCenter.lineWidth=1.6;[pinCenter stroke];UIImage *tripIcon=UIGraphicsGetImageFromCurrentImageContext();UIGraphicsEndImageContext();[self.driveTripButton setImage:[tripIcon imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal] forState:UIControlStateNormal];self.driveTripButton.imageEdgeInsets=UIEdgeInsetsMake(0,-8,0,0);self.driveTripButton.titleEdgeInsets=UIEdgeInsetsMake(0,5,0,0);[self.driveTripButton addTarget:self action:@selector(openTrip) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.driveTripButton];
 self.driveCameraButton=[UIButton buttonWithType:UIButtonTypeCustom];[self.driveCameraButton setTitle:@"CAMERA" forState:0];self.driveCameraButton.titleLabel.font=[UIFont boldSystemFontOfSize:22];self.driveCameraButton.backgroundColor=[TRDAccent()colorWithAlphaComponent:.20];self.driveCameraButton.layer.cornerRadius=8;self.driveCameraButton.layer.borderWidth=1.5;self.driveCameraButton.layer.borderColor=[TRDAccent()colorWithAlphaComponent:.8].CGColor;self.driveCameraButton.accessibilityLabel=@"Open live camera";self.driveCameraButton.accessibilityHint=@"View blind spots and follow the main camera";[self.driveCameraButton addTarget:self action:@selector(openCamera) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.driveCameraButton];
 self.tripButton=[UIButton buttonWithType:UIButtonTypeCustom];[self.tripButton setTitle:@"TRIP / GPS ›" forState:0];self.tripButton.titleLabel.font=[UIFont boldSystemFontOfSize:13];[self.tripButton setTitleColor:TRDAccent() forState:0];self.tripButton.backgroundColor=[UIColor colorWithWhite:.075 alpha:1];self.tripButton.layer.cornerRadius=6;[self.tripButton addTarget:self action:@selector(openTrip) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.tripButton];
 self.radioButton=[UIButton buttonWithType:UIButtonTypeCustom];[self.radioButton setTitle:@"📻 RADIO" forState:0];self.radioButton.titleLabel.font=[UIFont boldSystemFontOfSize:13];[self.radioButton setTitleColor:TRDAccent() forState:0];self.radioButton.backgroundColor=[UIColor colorWithWhite:.075 alpha:1];self.radioButton.layer.cornerRadius=6;self.radioButton.layer.borderWidth=1;self.radioButton.layer.borderColor=[TRDAccent() colorWithAlphaComponent:.4].CGColor;[self.radioButton addTarget:self action:@selector(openRadioStationsMenu) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.radioButton];
  self.offlineMusicBtn=[UIButton buttonWithType:UIButtonTypeCustom];[self.offlineMusicBtn setTitle:@"💾 OFFLINE" forState:0];self.offlineMusicBtn.titleLabel.font=[UIFont boldSystemFontOfSize:13];[self.offlineMusicBtn setTitleColor:TRDAccent() forState:0];self.offlineMusicBtn.backgroundColor=[UIColor colorWithWhite:.075 alpha:1];self.offlineMusicBtn.layer.cornerRadius=6;self.offlineMusicBtn.layer.borderWidth=1;self.offlineMusicBtn.layer.borderColor=[TRDAccent() colorWithAlphaComponent:.4].CGColor;[self.offlineMusicBtn addTarget:self action:@selector(openOfflineMusicMenu) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.offlineMusicBtn];
  self.searchMusicBtn=[UIButton buttonWithType:UIButtonTypeCustom];[self.searchMusicBtn setTitle:@"🔍 SEARCH" forState:0];self.searchMusicBtn.titleLabel.font=[UIFont boldSystemFontOfSize:13];[self.searchMusicBtn setTitleColor:TRDAccent() forState:0];self.searchMusicBtn.backgroundColor=[UIColor colorWithWhite:.075 alpha:1];self.searchMusicBtn.layer.cornerRadius=6;self.searchMusicBtn.layer.borderWidth=1;self.searchMusicBtn.layer.borderColor=[TRDAccent() colorWithAlphaComponent:.4].CGColor;[self.searchMusicBtn addTarget:self action:@selector(openSearchMusic) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.searchMusicBtn];
 self.miniPlayer=[TRDMini new];self.miniPlayer.hidden=YES;[self.miniPlayer.prev addTarget:self action:@selector(miniPrev) forControlEvents:UIControlEventTouchUpInside];[self.miniPlayer.play addTarget:self action:@selector(miniPlay) forControlEvents:UIControlEventTouchUpInside];[self.miniPlayer.next addTarget:self action:@selector(miniNext) forControlEvents:UIControlEventTouchUpInside];[self.miniPlayer.open addTarget:self action:@selector(miniOpen) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:self.miniPlayer];UILongPressGestureRecognizer *homeHold=[[UILongPressGestureRecognizer alloc]initWithTarget:self action:@selector(homeHold:)];homeHold.minimumPressDuration=.55;[self.navButtons[0]addGestureRecognizer:homeHold];
 self.mapContainer=[[UIView alloc]init];self.mapContainer.backgroundColor=[UIColor colorWithRed:.06 green:.06 blue:.07 alpha:1];self.mapContainer.layer.cornerRadius=8;self.mapContainer.layer.borderWidth=1;self.mapContainer.layer.borderColor=[blue colorWithAlphaComponent:.35].CGColor;self.mapContainer.clipsToBounds=YES;self.mapContainer.hidden=YES;[self.view addSubview:self.mapContainer];

  // CarPlay Right Dock (2026 Luxury Smoked Glass + Liquid Glass App Icons)
  self.carplayDock=[[UIView alloc]init];self.carplayDock.backgroundColor=[UIColor colorWithRed:0.038 green:0.048 blue:0.070 alpha:0.97];self.carplayDock.layer.borderWidth=0.85;self.carplayDock.layer.borderColor=[UIColor colorWithWhite:1.0 alpha:0.11].CGColor;self.carplayDock.userInteractionEnabled=YES;self.carplayDock.clipsToBounds=YES;self.carplayDock.hidden=YES;[self.view addSubview:self.carplayDock];
  self.carplayHomeBtn=[UIButton buttonWithType:UIButtonTypeCustom];self.carplayHomeBtn.backgroundColor=[UIColor colorWithRed:0.072 green:0.092 blue:0.130 alpha:0.95];self.carplayHomeBtn.layer.cornerRadius=14;self.carplayHomeBtn.layer.borderWidth=0.9;self.carplayHomeBtn.layer.borderColor=[UIColor colorWithWhite:1.0 alpha:0.16].CGColor;self.carplayHomeBtn.showsTouchWhenHighlighted=YES;
  UIImageView *gridI=[[UIImageView alloc]initWithImage:TRDGlassIcon(27, 36.0, [UIColor colorWithRed:0.42 green:0.70 blue:1.0 alpha:1.0])];gridI.frame=CGRectMake(7,7,36,36);gridI.contentMode=UIViewContentModeScaleAspectFit;gridI.userInteractionEnabled=NO;[self.carplayHomeBtn addSubview:gridI];
  self.carplayHomeBtn.tag=9300;[self.carplayHomeBtn addTarget:self action:@selector(navTouchDown:forEvent:) forControlEvents:UIControlEventTouchDown];[self.carplayHomeBtn addTarget:self action:@selector(cancelNavigationTouch:forEvent:) forControlEvents:(UIControlEventTouchCancel|UIControlEventTouchUpOutside|UIControlEventTouchDragExit)];[self.carplayHomeBtn addTarget:self action:@selector(carplayHomeTouch:forEvent:) forControlEvents:UIControlEventTouchUpInside];[self.carplayDock addSubview:self.carplayHomeBtn];

  self.carplayDockButtons=[NSMutableArray array];
  NSInteger cpDockGlassKinds[5]={20,28,21,25,18};
  NSArray *cpDockTints=@[
    [UIColor colorWithRed:0.28 green:0.95 blue:0.65 alpha:1.0],
    [UIColor colorWithRed:0.72 green:0.52 blue:1.0 alpha:1.0],
    [UIColor colorWithRed:1.0 green:0.36 blue:0.40 alpha:1.0],
    [UIColor colorWithRed:0.32 green:0.88 blue:1.0 alpha:1.0],
    [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0]
  ];
  for(int i=0;i<5;i++){UIButton *db=[UIButton buttonWithType:UIButtonTypeCustom];db.layer.cornerRadius=14;db.backgroundColor=[UIColor colorWithRed:0.072 green:0.092 blue:0.130 alpha:0.92];db.layer.borderWidth=0.85;db.layer.borderColor=[UIColor colorWithWhite:1.0 alpha:0.14].CGColor;db.clipsToBounds=YES;db.showsTouchWhenHighlighted=YES;UIImageView *ic=[[UIImageView alloc]initWithImage:TRDGlassIcon(cpDockGlassKinds[i], 38.0, cpDockTints[i])];ic.frame=CGRectMake(6,6,38,38);ic.contentMode=UIViewContentModeScaleAspectFit;ic.userInteractionEnabled=NO;[db addSubview:ic];db.accessibilityLabel=@[@"Maps",@"Music",@"YouTube",@"Camera",@"Sound equalizer"][i];db.tag=9100+i;[db addTarget:self action:@selector(navTouchDown:forEvent:) forControlEvents:UIControlEventTouchDown];[db addTarget:self action:@selector(cancelNavigationTouch:forEvent:) forControlEvents:(UIControlEventTouchCancel|UIControlEventTouchUpOutside|UIControlEventTouchDragExit)];[db addTarget:self action:@selector(carplayDockTouch:forEvent:) forControlEvents:UIControlEventTouchUpInside];[self.carplayDock addSubview:db];[self.carplayDockButtons addObject:db];}

  self.carplayClock=[[UILabel alloc]init];self.carplayClock.font=[UIFont boldSystemFontOfSize:14];self.carplayClock.textColor=[UIColor whiteColor];self.carplayClock.textAlignment=NSTextAlignmentCenter;[self.carplayDock addSubview:self.carplayClock];
  self.carplayBattery=[[UILabel alloc]init];self.carplayBattery.font=[UIFont boldSystemFontOfSize:11];self.carplayBattery.textColor=[UIColor colorWithRed:.2 green:.9 blue:.5 alpha:1];self.carplayBattery.textAlignment=NSTextAlignmentCenter;[self.carplayDock addSubview:self.carplayBattery];
  self.carplayWifi=[[UILabel alloc]init];self.carplayWifi.font=[UIFont boldSystemFontOfSize:9];self.carplayWifi.textColor=[UIColor colorWithRed:.3 green:.7 blue:1 alpha:1];self.carplayWifi.textAlignment=NSTextAlignmentCenter;self.carplayWifi.backgroundColor=[UIColor colorWithRed:.05 green:.15 blue:.30 alpha:.7];self.carplayWifi.layer.cornerRadius=3;self.carplayWifi.clipsToBounds=YES;[self.carplayDock addSubview:self.carplayWifi];

  // CarPlay Turn Banner inside map
  self.carplayTurnBanner=[[UIView alloc]init];self.carplayTurnBanner.userInteractionEnabled=NO;self.carplayTurnBanner.backgroundColor=[UIColor colorWithRed:.08 green:.10 blue:.14 alpha:.92];self.carplayTurnBanner.layer.cornerRadius=12;self.carplayTurnBanner.layer.borderWidth=1;self.carplayTurnBanner.layer.borderColor=[UIColor colorWithWhite:.22 alpha:1].CGColor;self.carplayTurnBanner.hidden=YES;[self.mapContainer addSubview:self.carplayTurnBanner];
  UILabel *tI=[[UILabel alloc]initWithFrame:CGRectMake(8,8,36,36)];tI.text=@"↗";tI.font=[UIFont boldSystemFontOfSize:26];tI.textColor=[UIColor colorWithRed:0 green:.85 blue:1 alpha:1];tI.textAlignment=NSTextAlignmentCenter;[self.carplayTurnBanner addSubview:tI];
  self.carplayTurnDist=[[UILabel alloc]initWithFrame:CGRectMake(50,7,260,16)];self.carplayTurnDist.font=[UIFont boldSystemFontOfSize:11];self.carplayTurnDist.textColor=[UIColor colorWithRed:0 green:.85 blue:1 alpha:1];self.carplayTurnDist.text=@"IN 350 METERS";[self.carplayTurnBanner addSubview:self.carplayTurnDist];
  self.carplayTurnStreet=[[UILabel alloc]initWithFrame:CGRectMake(50,23,260,22)];self.carplayTurnStreet.font=[UIFont boldSystemFontOfSize:14];self.carplayTurnStreet.textColor=[UIColor whiteColor];self.carplayTurnStreet.text=@"Rama IV Rd · Sukhumvit";[self.carplayTurnBanner addSubview:self.carplayTurnStreet];

  // CarPlay Media Card
  self.carplayMediaCard=[[UIView alloc]init];self.carplayMediaCard.backgroundColor=[UIColor colorWithWhite:.075 alpha:.98];self.carplayMediaCard.layer.cornerRadius=18;self.carplayMediaCard.layer.borderWidth=1;self.carplayMediaCard.layer.borderColor=[UIColor colorWithWhite:.18 alpha:1].CGColor;self.carplayMediaCard.hidden=YES;[self.view addSubview:self.carplayMediaCard];

  // CarPlay Telemetry Card
  self.carplayTelemetryCard=[[UIView alloc]init];self.carplayTelemetryCard.backgroundColor=[UIColor colorWithWhite:.075 alpha:.98];self.carplayTelemetryCard.layer.cornerRadius=18;self.carplayTelemetryCard.layer.borderWidth=1;self.carplayTelemetryCard.layer.borderColor=[UIColor colorWithWhite:.18 alpha:1].CGColor;self.carplayTelemetryCard.hidden=YES;[self.view addSubview:self.carplayTelemetryCard];

  self.carplaySpeedVal=[[UILabel alloc]init];self.carplaySpeedVal.font=[UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:56]?:[UIFont boldSystemFontOfSize:56];self.carplaySpeedVal.textColor=[UIColor whiteColor];self.carplaySpeedVal.text=@"0";[self.carplayTelemetryCard addSubview:self.carplaySpeedVal];
  self.carplaySpeedUnit=[[UILabel alloc]init];self.carplaySpeedUnit.font=[UIFont boldSystemFontOfSize:12];self.carplaySpeedUnit.textColor=[UIColor colorWithRed:0 green:.85 blue:1 alpha:1];self.carplaySpeedUnit.text=@"km/h  •  GPS LIVE";[self.carplayTelemetryCard addSubview:self.carplaySpeedUnit];

  self.carplaySpeedLimit=[[UILabel alloc]init];self.carplaySpeedLimit.font=[UIFont boldSystemFontOfSize:14];self.carplaySpeedLimit.textColor=[UIColor blackColor];self.carplaySpeedLimit.backgroundColor=[UIColor whiteColor];self.carplaySpeedLimit.layer.cornerRadius=17;self.carplaySpeedLimit.layer.borderWidth=3;self.carplaySpeedLimit.layer.borderColor=[UIColor colorWithRed:.9 green:.1 blue:.15 alpha:1].CGColor;self.carplaySpeedLimit.clipsToBounds=YES;self.carplaySpeedLimit.textAlignment=NSTextAlignmentCenter;self.carplaySpeedLimit.text=@"90";[self.carplayTelemetryCard addSubview:self.carplaySpeedLimit];

  self.carplayCompass=[[UILabel alloc]init];self.carplayCompass.font=[UIFont boldSystemFontOfSize:11];self.carplayCompass.textColor=[UIColor colorWithWhite:.8 alpha:1];self.carplayCompass.backgroundColor=[UIColor colorWithWhite:.15 alpha:1];self.carplayCompass.layer.cornerRadius=6;self.carplayCompass.clipsToBounds=YES;self.carplayCompass.textAlignment=NSTextAlignmentCenter;self.carplayCompass.text=@"🧭 N  012°";[self.carplayTelemetryCard addSubview:self.carplayCompass];

  self.carplayTrip=[[UILabel alloc]init];self.carplayTrip.font=[UIFont boldSystemFontOfSize:11];self.carplayTrip.textColor=[UIColor colorWithWhite:.8 alpha:1];self.carplayTrip.backgroundColor=[UIColor colorWithWhite:.15 alpha:1];self.carplayTrip.layer.cornerRadius=6;self.carplayTrip.clipsToBounds=YES;self.carplayTrip.textAlignment=NSTextAlignmentCenter;self.carplayTrip.text=@"📍 12.5 km";[self.carplayTelemetryCard addSubview:self.carplayTrip];

  self.carplayRearCamBtn=[UIButton buttonWithType:UIButtonTypeCustom];[self.carplayRearCamBtn setTitle:@"REAR CAMERA" forState:UIControlStateNormal];self.carplayRearCamBtn.titleLabel.font=[UIFont boldSystemFontOfSize:12];[self.carplayRearCamBtn setTitleColor:[UIColor colorWithWhite:.9 alpha:1] forState:UIControlStateNormal];self.carplayRearCamBtn.backgroundColor=[UIColor colorWithWhite:.12 alpha:1];self.carplayRearCamBtn.layer.cornerRadius=8;self.carplayRearCamBtn.layer.borderWidth=1;self.carplayRearCamBtn.layer.borderColor=[UIColor colorWithWhite:.24 alpha:1].CGColor;self.carplayRearCamBtn.showsTouchWhenHighlighted=YES;[self.carplayRearCamBtn addTarget:self action:@selector(openCamera) forControlEvents:UIControlEventTouchUpInside];[self.carplayTelemetryCard addSubview:self.carplayRearCamBtn];

  self.carplayEQBtn=[UIButton buttonWithType:UIButtonTypeCustom];[self.carplayEQBtn setTitle:@"SOUND / EQ" forState:UIControlStateNormal];self.carplayEQBtn.titleLabel.font=[UIFont boldSystemFontOfSize:12];[self.carplayEQBtn setTitleColor:[UIColor colorWithWhite:.85 alpha:1] forState:UIControlStateNormal];self.carplayEQBtn.backgroundColor=[UIColor colorWithWhite:.16 alpha:1];self.carplayEQBtn.layer.cornerRadius=8;self.carplayEQBtn.layer.borderWidth=1;self.carplayEQBtn.layer.borderColor=[UIColor colorWithWhite:.28 alpha:1].CGColor;self.carplayEQBtn.showsTouchWhenHighlighted=YES;[self.carplayEQBtn addTarget:self action:@selector(openDriveEQ) forControlEvents:UIControlEventTouchUpInside];[self.carplayTelemetryCard addSubview:self.carplayEQBtn];

  // CarPlay App Grid
  self.carplayAppGrid=[[UIView alloc]init];self.carplayAppGrid.backgroundColor=[UIColor colorWithRed:.05 green:.06 blue:.09 alpha:.98];self.carplayAppGrid.userInteractionEnabled=YES;self.carplayAppGrid.hidden=YES;[self.view addSubview:self.carplayAppGrid];

  self.carplayMediaWidget = [[TRDCarPlayMediaWidget alloc] initWithFrame:CGRectZero];
  self.carplayMediaWidget.hidden = YES;
  [self.carplayMediaWidget.btnPrev addTarget:self action:@selector(miniPrev) forControlEvents:UIControlEventTouchUpInside];
  [self.carplayMediaWidget.btnPlay addTarget:self action:@selector(miniPlay) forControlEvents:UIControlEventTouchUpInside];
  [self.carplayMediaWidget.btnNext addTarget:self action:@selector(miniNext) forControlEvents:UIControlEventTouchUpInside];
  [self.carplayMediaWidget.btnEQ addTarget:self action:@selector(openDriveEQ) forControlEvents:UIControlEventTouchUpInside];
  [self.carplayMediaWidget.btnRadio addTarget:self action:@selector(openRadioStationsMenu) forControlEvents:UIControlEventTouchUpInside];
  [self.carplayMediaWidget.btnChooseMusic addTarget:self action:@selector(showMusicSources:) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:self.carplayMediaWidget];

  self.carplayTelemetryWidget = [[TRDCarPlayTelemetryWidget alloc] initWithFrame:CGRectZero];
  self.carplayTelemetryWidget.hidden = YES;
  [self.carplayTelemetryWidget.rearCamBtn addTarget:self action:@selector(openCamera) forControlEvents:UIControlEventTouchUpInside];
  [self.carplayTelemetryWidget.exitBtn addTarget:self action:@selector(homePage) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:self.carplayTelemetryWidget];

  self.carplayGridButtons=[NSMutableArray array];
  NSArray *gridTitles=@[@"audioNINJA",@"MAPS",@"YOUTUBE",@"REAR CAM",@"JBL EQ",@"TRIP LOG",@"SETTINGS",@"TRD COCKPIT"];
  NSInteger cpGridKinds[8]={28,20,21,25,18,22,15,19};
  NSArray *cpGridTints=@[
    [UIColor colorWithRed:0.72 green:0.52 blue:1.0 alpha:1.0],
    [UIColor colorWithRed:0.28 green:0.95 blue:0.65 alpha:1.0],
    [UIColor colorWithRed:1.0 green:0.36 blue:0.40 alpha:1.0],
    [UIColor colorWithRed:0.32 green:0.88 blue:1.0 alpha:1.0],
    [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0],
    [UIColor colorWithRed:1.0 green:0.78 blue:0.30 alpha:1.0],
    [UIColor colorWithWhite:0.86 alpha:1.0],
    [UIColor colorWithRed:0.30 green:0.90 blue:1.0 alpha:1.0]
  ];
  for(int i=0;i<8;i++){
    UIButton *gb=[UIButton buttonWithType:UIButtonTypeCustom];
    gb.layer.cornerRadius=24;
    gb.backgroundColor=[UIColor colorWithRed:0.062 green:0.080 blue:0.114 alpha:0.92];
    gb.layer.borderWidth=0.9;
    gb.layer.borderColor=[UIColor colorWithWhite:1.0 alpha:0.13].CGColor;
    gb.showsTouchWhenHighlighted=YES;
    UIView *spec=[[UIView alloc]initWithFrame:CGRectMake(24,1,132,1.0)];spec.backgroundColor=[UIColor colorWithWhite:1.0 alpha:0.22];spec.userInteractionEnabled=NO;[gb addSubview:spec];
    UIImageView *ib=[[UIImageView alloc]initWithImage:TRDGlassIcon(cpGridKinds[i], 76.0, cpGridTints[i])];
    ib.tag=101;
    ib.contentMode=UIViewContentModeScaleAspectFit;
    ib.userInteractionEnabled=NO;
    [gb addSubview:ib];
    UILabel *gt=[[UILabel alloc]init];
    gt.tag=102;
    gt.text=gridTitles[i];
    gt.font=[UIFont systemFontOfSize:14.5 weight:UIFontWeightBold];
    gt.textColor=[UIColor colorWithWhite:0.95 alpha:1.0];
    gt.textAlignment=NSTextAlignmentCenter;
    gt.userInteractionEnabled=NO;
    [gb addSubview:gt];
    gb.tag=9200+i;[gb addTarget:self action:@selector(navTouchDown:forEvent:) forControlEvents:UIControlEventTouchDown];[gb addTarget:self action:@selector(cancelNavigationTouch:forEvent:) forControlEvents:(UIControlEventTouchCancel|UIControlEventTouchUpOutside|UIControlEventTouchDragExit)];[gb addTarget:self action:@selector(carplayGridTouch:forEvent:) forControlEvents:UIControlEventTouchUpInside];
    [self.carplayAppGrid addSubview:gb];
    [self.carplayGridButtons addObject:gb];
  }

  self.swR=[[UISwipeGestureRecognizer alloc]initWithTarget:self action:@selector(homePage)];self.swR.direction=UISwipeGestureRecognizerDirectionRight;self.swR.delegate=self;self.swR.cancelsTouchesInView=NO;self.swR.delaysTouchesBegan=NO;[self.view addGestureRecognizer:self.swR];
  UISwipeGestureRecognizer *dockSwR=[[UISwipeGestureRecognizer alloc]initWithTarget:self action:@selector(homePage)];dockSwR.direction=UISwipeGestureRecognizerDirectionRight;dockSwR.delegate=self;dockSwR.cancelsTouchesInView=NO;dockSwR.delaysTouchesBegan=NO;[self.carplayDock addGestureRecognizer:dockSwR];
  UISwipeGestureRecognizer *gridSwR=[[UISwipeGestureRecognizer alloc]initWithTarget:self action:@selector(homePage)];gridSwR.direction=UISwipeGestureRecognizerDirectionRight;gridSwR.delegate=self;gridSwR.cancelsTouchesInView=NO;gridSwR.delaysTouchesBegan=NO;[self.carplayAppGrid addGestureRecognizer:gridSwR];
  self.edgeR=[[UIScreenEdgePanGestureRecognizer alloc]initWithTarget:self action:@selector(handleEdgePan:)];self.edgeR.edges=UIRectEdgeLeft;self.edgeR.delegate=self;self.edgeR.cancelsTouchesInView=NO;self.edgeR.delaysTouchesBegan=NO;[self.view addGestureRecognizer:self.edgeR];
 self.returnTap=[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(leaveClock)];self.returnTap.enabled=NO;self.returnTap.cancelsTouchesInView=NO;self.returnTap.delegate=self;[self.view addGestureRecognizer:self.returnTap];[[NSNotificationCenter defaultCenter]addObserver:self selector:@selector(ensureActiveRunLoopHealth) name:UIApplicationDidBecomeActiveNotification object:nil];[[NSNotificationCenter defaultCenter]addObserver:self selector:@selector(ensureActiveRunLoopHealth) name:UIApplicationWillEnterForegroundNotification object:nil];[UIDevice currentDevice].batteryMonitoringEnabled=YES;UIDeviceBatteryState initBat=[UIDevice currentDevice].batteryState;self.isCarSessionActive=(initBat==UIDeviceBatteryStateCharging||initBat==UIDeviceBatteryStateFull);{NSUserDefaults *initUd=[NSUserDefaults standardUserDefaults];NSTimeInterval bootNow=[[NSDate date] timeIntervalSince1970];if(self.isCarSessionActive){self.powerOnCandidateTs=bootNow;BOOL savedConf=[initUd boolForKey:@"TRDCarSessionConfirmed"];NSTimeInterval savedStart=[initUd doubleForKey:@"TRDCarSessionStartTs"];NSTimeInterval savedAct=[initUd doubleForKey:@"TRDLastActiveTimestamp"];if(savedConf && savedStart>0 && savedAct>0 && (bootNow-savedAct)<1800.0){self.carSessionConfirmed=YES;self.carSessionStartTs=savedStart;self.lastCarClockTickTs=bootNow;if(self.trip && (bootNow-savedStart)>self.trip.seconds)self.trip.seconds=(bootNow-savedStart);}}}[[NSNotificationCenter defaultCenter]addObserver:self selector:@selector(batteryStateChanged:) name:UIDeviceBatteryStateDidChangeNotification object:nil];dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager",RTLD_LAZY);Class manager=NSClassFromString(@"BluetoothManager");if([manager respondsToSelector:@selector(sharedInstance)])self.bluetooth=[manager performSelector:@selector(sharedInstance)];dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",RTLD_LAZY);[self update];NSUserDefaults *ud=[NSUserDefaults standardUserDefaults];BOOL skipWelcome=[ud boolForKey:@"TRDSkipNextLaunchWelcome"];BOOL sessionWelcomeShown=[ud boolForKey:@"TRDWelcomeShownForSession"];NSTimeInterval lastActive=[ud doubleForKey:@"TRDLastActiveTimestamp"];NSTimeInterval nowTs=[[NSDate date] timeIntervalSince1970];BOOL recentSession=(lastActive>0&&(nowTs-lastActive)<1800);if(skipWelcome){[ud setBool:NO forKey:@"TRDSkipNextLaunchWelcome"];[ud synchronize];self.didShowWelcome=YES;}else if((self.isCarSessionActive&&sessionWelcomeShown)||recentSession){self.didShowWelcome=YES;}if(!self.didShowWelcome){self.didShowWelcome=YES;if(self.isCarSessionActive){[ud setBool:YES forKey:@"TRDWelcomeShownForSession"];}[ud setDouble:nowTs forKey:@"TRDLastActiveTimestamp"];[ud synchronize];[self showWelcome];}
  // Do NOT claim MPRemoteCommandCenter / NowPlaying at launch when audioNINJA/YouTube owns Bluetooth AVRCP!
  // Only claim remote control when CarDash's own radioPlayer (Offline/Radio) is actively playing.
  [self setCarDashRemoteControlEnabled:NO];

  static int sMobileCmdTok = 0, sMobileGpsTok = 0, sMusicNeedFgTok = 0;
  __weak typeof(self) weakMobileSelf = self;
  notify_register_dispatch("com.codex.trd.mobile.cmd", &sMobileCmdTok, dispatch_get_main_queue(), ^(int t){
   [weakMobileSelf handleMobileCommandPlist];
  });
  notify_register_dispatch("com.codex.trd.mobile.gps", &sMobileGpsTok, dispatch_get_main_queue(), ^(int t){
   [weakMobileSelf handleMobileGPSPlist];
  });
  static int sRadioStopTok = 0, sVolUpTok = 0, sVolDownTok = 0, sOffPlayTok = 0;
  __weak typeof(self) wStopSelf = self;
  void (^nudgeSystemVol)(float) = ^(float delta){
   Class avsc = NSClassFromString(@"AVSystemController");
   if(avsc && [avsc respondsToSelector:@selector(sharedAVSystemController)]){
    id ctrl = [avsc performSelector:@selector(sharedAVSystemController)];
    SEL getSel = NSSelectorFromString(@"getVolume:forCategory:");
    SEL setSel = NSSelectorFromString(@"setVolumeTo:forCategory:");
    if(ctrl && [ctrl respondsToSelector:getSel] && [ctrl respondsToSelector:setSel]){
     float curVol = 0.5f;
     BOOL (*getFn)(id, SEL, float *, NSString *) = (BOOL (*)(id, SEL, float *, NSString *))[ctrl methodForSelector:getSel];
     BOOL (*setFn)(id, SEL, float, NSString *) = (BOOL (*)(id, SEL, float, NSString *))[ctrl methodForSelector:setSel];
     if(getFn(ctrl, getSel, &curVol, @"Audio/Video")){
      float newVol = fminf(1.0f, fmaxf(0.05f, curVol + delta));
      setFn(ctrl, setSel, newVol, @"Audio/Video");
     }
    }
   }
  };
  notify_register_dispatch("com.codex.trd.vol.up", &sVolUpTok, dispatch_get_main_queue(), ^(int t){ nudgeSystemVol(0.08f); });
  notify_register_dispatch("com.codex.trd.vol.down", &sVolDownTok, dispatch_get_main_queue(), ^(int t){ nudgeSystemVol(-0.08f); });
  notify_register_dispatch("com.codex.trd.offline.play", &sOffPlayTok, dispatch_get_main_queue(), ^(int t){
   Dashboard *s = wStopSelf;
   if(!s) return;
   NSDictionary *op = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/offline-play-idx.plist"];
   NSInteger idx = [op[@"index"] isKindOfClass:[NSNumber class]] ? [op[@"index"] integerValue] : 0;
   NSArray *lib = [NSArray arrayWithContentsOfFile:@"/var/mobile/Documents/LegacyMusic/library.plist"];
   NSString *tt = (idx >= 0 && idx < (NSInteger)lib.count && [lib[idx] isKindOfClass:[NSDictionary class]]) ? (lib[idx][@"title"] ?: @"Offline") : @"Offline";
   [s musicDeckPlayOfflineAtIndex:idx title:tt];
  });
 static int sNetReadyResumeTok = 0;
 notify_register_dispatch("com.codex.trd.network.changed", &sNetReadyResumeTok, dispatch_get_main_queue(), ^(int t){
  Dashboard *s = wStopSelf;
  if(!s || s.isReverseActive || gTRDReversePendingSrc <= 0) return;
  if(([NSProcessInfo processInfo].systemUptime - gTRDReverseDisengagedAt) > 25.0){ gTRDReversePendingSrc = 0; return; }
  NSDictionary *ns = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/network-state.plist"];
  if([ns[@"mode"] isEqualToString:@"internet"] && [ns[@"phase"] isEqualToString:@"ready"]){
   NSInteger srcK = gTRDReversePendingSrc;
   gTRDReversePendingSrc = 0;
   if(s.mediaRate <= 0.05 && !s.radioPlayer){
    if(srcK == 3){ notify_post("com.codex.trd.youtube.play"); }
    else { notify_post("com.codex.trd.music.play"); TRDSendMediaRemoteExternal(0, nil); }
   }
  }
 });
 notify_register_dispatch("com.codex.trd.radio.stop", &sRadioStopTok, dispatch_get_main_queue(), ^(int t){
   Dashboard *s = wStopSelf;
   if(s){
    s.offlinePlaybackActive = NO;
    if(s.radioPlayer){
     [s.radioPlayer pause];
     [s.radioPlayer replaceCurrentItemWithPlayerItem:nil];
     s.radioPlayer = nil;
    }
    [s setCarDashRemoteControlEnabled:NO];
   }
  });
  notify_register_dispatch("com.codex.trd.music.needfg", &sMusicNeedFgTok, dispatch_get_main_queue(), ^(int t){
   Dashboard *d = weakMobileSelf;
   if(d && !d.isReverseActive && !d.voiceListening){
    [[TRDOBDClient sharedClient] obdLog:@"AUDIO needfg -> waking audioNINJA"];
    [d launchBundleApp:@"com.legacymusic.app"];
   }
  });

  __weak typeof(self) weakGestureSelf = self;
  TRDFrontGestureEngine *ge = [TRDFrontGestureEngine sharedEngine];
  ge.onWaveNext = ^{
   Dashboard *d = weakGestureSelf;
   if(!d || d.isReverseActive || d.voiceListening) return;
   AudioServicesPlaySystemSound(1104);
   [d miniNext];
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    notify_post("com.codex.trd.music.play");
    TRDSendMediaRemoteExternal(0, nil);
   });
   [d showGestureToast:@"👋➡️ ปัดขวา: เพลงถัดไป ⏭️"];
  };
  ge.onWavePrev = ^{
   Dashboard *d = weakGestureSelf;
   if(!d || d.isReverseActive || d.voiceListening) return;
   AudioServicesPlaySystemSound(1104);
   [d miniPrev];
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    notify_post("com.codex.trd.music.play");
    TRDSendMediaRemoteExternal(0, nil);
   });
   [d showGestureToast:@"⬅️👋 ปัดซ้าย: เพลงก่อนหน้า ⏮️"];
  };
  ge.onPlayPause = ^{
   Dashboard *d = weakGestureSelf;
   if(!d || d.isReverseActive || d.voiceListening) return;
   BOOL wasPlaying = (d.mediaRate > 0.05) || [AVAudioSession sharedInstance].otherAudioPlaying || (d.radioPlayer && d.radioPlayer.rate > 0.05);
   AudioServicesPlaySystemSound(1104);
   if(d.radioPlayer){
    [d miniPlay];
   } else if([d isYouTubeMediaActive]){
    notify_post("com.codex.trd.youtube.toggle");
   } else if(wasPlaying){
    notify_post("com.codex.trd.music.pause");
    TRDSendMediaRemoteExternal(1, nil);
   } else {
    notify_post("com.codex.trd.music.play");
    TRDSendMediaRemoteExternal(0, nil);
   }
   [d showGestureToast:wasPlaying ? @"✋ หยุดพักเพลงชั่วคราว ⏸️" : @"✋ เล่นเพลงต่อทันที ▶️"];
  };
  // NEVER trigger Voice Search from front camera (Voice Search ONLY via dedicated 🎙️ button!)
  ge.onHoldVoiceSearch = nil;
  [ge startIfEnabled];
  // Zero-lux pitch-black night backup: 2-finger swipe Left/Right anywhere on Dashboard skips tracks!
  UISwipeGestureRecognizer *twoSwR = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(nightTwoFingerSwipe:)];
  twoSwR.direction = UISwipeGestureRecognizerDirectionRight;
  twoSwR.numberOfTouchesRequired = 2;
  [self.view addGestureRecognizer:twoSwR];
  UISwipeGestureRecognizer *twoSwL = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(nightTwoFingerSwipe:)];
  twoSwL.direction = UISwipeGestureRecognizerDirectionLeft;
  twoSwL.numberOfTouchesRequired = 2;
  [self.view addGestureRecognizer:twoSwL];
}
-(void)nightTwoFingerSwipe:(UISwipeGestureRecognizer *)g{
 if(self.isReverseActive || self.voiceListening) return;
 AudioServicesPlaySystemSound(1104);
 if(g.direction == UISwipeGestureRecognizerDirectionRight){
  [self miniNext];
  [self showGestureToast:@"✌️➡️ เพลงถัดไป ⏭️"];
 } else {
  [self miniPrev];
  [self showGestureToast:@"⬅️✌️ เพลงก่อนหน้า ⏮️"];
 }
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
  notify_post("com.codex.trd.music.play");
  TRDSendMediaRemoteExternal(0, nil);
 });
}
-(BOOL)prefersStatusBarHidden{return YES;}
-(void)rotateTo:(NSNumber *)value{[[UIDevice currentDevice]setValue:value forKey:@"orientation"];[UIViewController attemptRotationToDeviceOrientation];}
-(BOOL)shouldAutorotate{return YES;}
-(UIInterfaceOrientationMask)supportedInterfaceOrientations{return UIInterfaceOrientationMaskLandscape;}
static NSString *gTRDLastTouchInfo=@"none";
static NSTimeInterval gTRDFeatureBannerShownAt=0;
static NSUInteger gTRDUpdateTicks=0;
// The audio source owns Now Playing and Bluetooth remote commands.
-(void)ensureActiveRunLoopHealth{
 while([UIApplication sharedApplication].isIgnoringInteractionEvents)[[UIApplication sharedApplication] endIgnoringInteractionEvents];
 self.view.userInteractionEnabled=YES;
 self.view.window.userInteractionEnabled=YES;
 NSTimeInterval now=[NSProcessInfo processInfo].systemUptime;
 if(self.featureExplanationBanner && (self.featureExplanationBanner.alpha<0.05 || (gTRDFeatureBannerShownAt>0 && (now-gTRDFeatureBannerShownAt)>9.0)))[self hideFeatureExplanation];
 if(self.welcome && self.welcome.alpha<0.05)[self hideWelcome];
 if(self.tripSummaryCard && self.tripSummaryCard.alpha<0.05)[self hideTripSummary];
 if(self.lowFuelBanner && self.lowFuelBanner.alpha<0.05)[self dismissLowFuelBanner];
 if([UIApplication sharedApplication].applicationState==UIApplicationStateBackground && self.timer && [self.timer isValid])return;
 UIDeviceBatteryState bat=[UIDevice currentDevice].batteryState;
 [UIApplication sharedApplication].idleTimerDisabled=(bat==UIDeviceBatteryStateCharging||bat==UIDeviceBatteryStateFull);
 if(self.navGuardUntil > now + 2.0)self.navGuardUntil=now;
 if(!self.timer || ![self.timer isValid]){
  self.timer=[NSTimer timerWithTimeInterval:1 target:self selector:@selector(update) userInfo:nil repeats:YES];
  self.timer.tolerance=.1;
  [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
 }
 NSString *nowClock=self.clockFormat?[self.clockFormat stringFromDate:[NSDate date]]:nil;
 if(nowClock && self.clock.text && ![self.clock.text isEqualToString:nowClock])[self update];
}
-(void)viewDidAppear:(BOOL)animated{[super viewDidAppear:animated];notify_post("com.codex.trd.network.internet");[self applyTheme];[self applyDisplaySchedule];[self becomeFirstResponder];if(self.welcome){[self.view bringSubviewToFront:self.welcome];}else if(!self.didShowWelcome){self.didShowWelcome=YES;[self showWelcome];}[self.audioBars start];[self ensureActiveRunLoopHealth];[self update];}
-(void)viewWillDisappear:(BOOL)animated{[super viewWillDisappear:animated];[self hideWelcome];[self.audioBars stop];[self.driveCar stop];[self.timer invalidate];self.timer=nil;[self saveTrip];[UIApplication sharedApplication].idleTimerDisabled=NO;}

-(void)hideAllHomeWidgets:(BOOL)hide {
  if (hide) { UIView *cp910 = [self.view viewWithTag:910]; if (cp910) cp910.hidden = YES; }
  self.homeSpeedoDial.hidden = hide;
  self.homeAiEcoCard.hidden = hide;
  self.homeThermalsCard.hidden = hide;
  self.driveLeftCard.hidden = hide;
  self.driveRightCard.hidden = hide;
  self.readyPill.hidden = hide;
  self.gearBadge.hidden = YES;
  for (UIButton *b in self.gearButtons) b.hidden = hide;
  self.hybridEcoBar.hidden = hide;
  for (UIButton *b in self.driveModePills) b.hidden = hide;
  self.frontMotorBox.hidden = hide;
  self.rearBatteryBox.hidden = hide;
  self.flowBeamLine.hidden = hide;
  self.blockGraphView.hidden = hide;
  self.topClockLabel.hidden = hide;
  self.obdStatusPill.hidden = hide;
  self.dayNightPill.hidden = hide;
  self.thaiVoicePill.hidden = hide;
  self.settingsPill.hidden = hide;
  self.helpPill.hidden = hide;
  if (hide) self.homeCarLightBeams.hidden = YES;
  self.doorDiagramView.hidden = hide;
  self.carImage.hidden = hide;
  self.compassLabel.hidden = hide;
  self.carStatus.hidden = hide;
  self.energyFlowLabel.hidden = hide;
  self.speed.hidden = YES;
  self.unit.hidden = YES;
  self.speedLimitBtn.hidden = YES;
  self.arc.hidden = YES;
  self.progress.hidden = YES;
  self.brakeStatusCard.hidden = YES;
  self.hybridSocCard.hidden = YES;
  self.miniPlayer.hidden = YES;
  self.trackProgress.hidden = hide;
  self.trackScrubOverlay.hidden = hide;
  if(hide){ self.queueBtn.hidden = YES; self.lyricsBtn.hidden = YES; self.favHeartBtn.hidden = YES; self.lyricsLabel.hidden = YES; self.audioBars.hidden = YES; }
  self.trackTime.hidden = hide;
  self.driveEQ.hidden = hide;
  self.searchMusicBtn.hidden = hide;
  self.offlineMusicBtn.hidden = YES;
  self.nowPanel.hidden = hide;
  UIView *pCard = [self.view viewWithTag:701]; if (pCard) pCard.hidden = hide;
  UIView *deltaL = [self.view viewWithTag:706]; if (deltaL) deltaL.hidden = hide;
  UIView *mCard = [self.view viewWithTag:707]; if (mCard) mCard.hidden = hide;
  UIView *tCard = [self.view viewWithTag:711]; if (tCard) tCard.hidden = hide;
  UIView *mH = [self.nowPanel viewWithTag:750]; if (mH) mH.hidden = hide;
  UIView *hTopPod = [self.view viewWithTag:790]; if (hTopPod) hTopPod.hidden = hide;
  UIView *hCenterTopCard = [self.view viewWithTag:791]; if (hCenterTopCard) hCenterTopCard.hidden = hide;
}

-(void)hideAllDriveWidgets:(BOOL)hide {
  self.driveSpeedoDial.hidden = hide;
  self.driveShifter.hidden = hide;
  self.drivePowerMeter.hidden = hide;
  self.drive3DGrid.hidden = hide;
  self.driveClockCard.hidden = hide;
  self.driveBatteryCard.hidden = hide;
  self.driveTripCard.hidden = hide;
  self.driveEqBtn.hidden = hide;
  self.driveExitBtn.hidden = hide;
  self.driveCar.hidden = hide;
  self.driveCameraButton.hidden = hide;
  UIView *drvWx = [self.view viewWithTag:915]; if (drvWx) drvWx.hidden = hide;
  self.radioButton.hidden = hide;
  UIView *cPod = [self.view viewWithTag:890]; if (cPod) cPod.hidden = hide;
  UIView *abPod = [self.view viewWithTag:895]; if (abPod) abPod.hidden = hide;
  UIView *qrPill = [self.view viewWithTag:9750]; if (qrPill) qrPill.hidden = hide;
  UIView *slpPill = [self.view viewWithTag:9755]; if (slpPill) slpPill.hidden = hide;
  UIView *drvNavPill = [self.view viewWithTag:9810]; if (drvNavPill && hide) drvNavPill.hidden = YES;
  UIView *lModeB = [self.view viewWithTag:905]; if (lModeB) lModeB.hidden = hide;
  UIView *lMaxL = [self.view viewWithTag:906]; if (lMaxL) lMaxL.hidden = hide;
  for (NSInteger qt = 920; qt <= 922; qt++) {
    UIView *qb = [self.view viewWithTag:qt];
    if (qb) qb.hidden = hide;
  }
}

-(void)driveQuickOpenMap{
  self.mapNavigationAuthorized = YES;
  [self openMap];
}

-(void)quickResetABTrip{
  [self resetTripSlot:self.activeTripSlot];
  AudioServicesPlaySystemSound(1057);
}

-(void)viewDidLayoutSubviews{
  [super viewDidLayoutSubviews];
  self.carGlow.hidden = YES;
  // Early welcome deferred to end of viewDidLayoutSubviews

  CGFloat w = self.view.bounds.size.width;
  CGFloat fullH = self.view.bounds.size.height;
  CGFloat h = fullH - (self.focused ? 0 : 78);
  BOOL landscape = (w > h);

  // 1. CARPLAY MODE LAYOUT
  self.carplayDock.hidden = !self.carplayMode;
  self.carplayTurnBanner.hidden = YES;
  self.carplayMediaCard.hidden = YES;
  self.carplayTelemetryCard.hidden = YES;
  self.carplayAppGrid.hidden = !(self.carplayMode && self.carplayGridMode);

  if (self.carplayMode) {
    [self hideAllHomeWidgets:YES];
    [self hideAllDriveWidgets:YES];
    self.panel.hidden = YES;
    self.navigation.hidden = YES;
    self.statusStrip.hidden = YES;
    self.modeButton.hidden = YES;
    self.driveButton.hidden = YES;
    self.nightButton.hidden = YES;
    self.helpPill.hidden = YES;
    self.homeCarLightBeams.hidden = YES;
    self.heading.hidden = YES;
    self.owner.hidden = YES;
    self.clock.hidden = YES;
    self.date.hidden = YES;
    self.nowPanel.hidden = YES;
    self.driveEQ.hidden = YES;
    self.miniPlayer.hidden = YES;
    self.tripButton.hidden = YES;

    // Hide raw legacy media controls from self.view to avoid stray overlays
    self.artwork.hidden = YES;
    self.artPlaceholder.hidden = YES;
    self.song.hidden = YES;
    self.artist.hidden = YES;
    self.trackTime.hidden = YES;
    self.trackProgress.hidden = YES;
    self.trackScrubOverlay.hidden = YES;
    self.queueBtn.hidden = YES;
    self.lyricsBtn.hidden = YES;
    self.favHeartBtn.hidden = YES;
    self.lyricsLabel.hidden = YES;
    self.audioBars.hidden = YES;
    self.controls.hidden = YES;

    // Right-Hand Drive (RHD) Ergonomic Floating Glass Dock (Luxury OS 2027)
    CGFloat dockW = 76.0;
    CGFloat dockX = w - dockW;
    self.carplayDock.hidden = NO;
    self.carplayDock.frame = CGRectMake(dockX + 4, 10, dockW - 8, fullH - 20);
    self.carplayDock.layer.cornerRadius = 22.0;
    self.carplayDock.layer.borderWidth = 0.9;
    self.carplayDock.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    self.carplayDock.backgroundColor = [UIColor colorWithRed:0.040 green:0.050 blue:0.080 alpha:0.92];
    self.carplayDock.clipsToBounds = YES;
    self.carplayHomeBtn.frame = CGRectMake(9, 12, 50, 50);
    for (int i = 0; i < self.carplayDockButtons.count; i++) {
      UIView *db = self.carplayDockButtons[i];
      db.frame = CGRectMake(9, 72 + i * 56, 50, 50);
    }
    self.carplayClock.frame = CGRectMake(0, fullH - 94, 68, 20);
    self.carplayBattery.frame = CGRectMake(0, fullH - 72, 68, 18);
    self.carplayWifi.frame = CGRectMake(2, fullH - 52, 64, 18);

    if (self.carplayGridMode) {
      self.mapContainer.hidden = YES;
      self.carplayMediaWidget.hidden = YES;
      self.carplayTelemetryWidget.hidden = YES;
      self.carplayAppGrid.hidden = NO;
      self.carplayAppGrid.frame = CGRectMake(0, 0, w - dockW, fullH);

      CGFloat colW = 180, rowH = 170, gapX = 36, gapY = 40;
      CGFloat startX = (w - dockW - (4 * colW + 3 * gapX)) / 2.0;
      CGFloat startY = (fullH - (2 * rowH + gapY)) / 2.0;
      for (int i = 0; i < self.carplayGridButtons.count; i++) {
        UIView *gb = self.carplayGridButtons[i];
        int col = i % 4, row = i / 4;
        gb.frame = CGRectMake(startX + col * (colW + gapX), startY + row * (rowH + gapY), colW, rowH);
        UIView *ib = [gb viewWithTag:101];
        CGFloat iconSize = 80;
        ib.frame = CGRectMake((colW - iconSize) / 2.0, 16, iconSize, iconSize);
        UILabel *gt = (UILabel *)[gb viewWithTag:102];
        gt.frame = CGRectMake(8, 110, colW - 16, 28);
        gt.font = [UIFont boldSystemFontOfSize:16];
        gt.textColor = [UIColor whiteColor];
      }
      [self.view bringSubviewToFront:self.carplayAppGrid];
    } else {
      self.carplayAppGrid.hidden = YES;

      // Section A: Interactive Map on Left (Width: 546, X: 12, Y: 10)
      CGFloat mapW = 546;
      self.mapContainer.hidden = NO;
      self.mapContainer.frame = CGRectMake(12, 10, mapW, fullH - 20);
      self.mapContainer.layer.cornerRadius = 14;
      self.mapContainer.layer.borderWidth = 1.2;
      self.mapContainer.layer.borderColor = [UIColor colorWithWhite:0.2 alpha:1].CGColor;
      self.mapContainer.clipsToBounds = YES;
      if (self.mapWebView && !CGRectEqualToRect(self.mapWebView.frame, self.mapContainer.bounds)) {
        self.mapWebView.frame = self.mapContainer.bounds;
        if (self.mapWebView.request && !self.mapWebView.loading) {
          [self.mapWebView stringByEvaluatingJavaScriptFromString:@"if(window.map){window.map.invalidateSize(false);}"];
        }
      }
      self.carplayTurnBanner.frame = CGRectMake(12, 12, mapW - 24, 54);

      // Section B: Driver-Side Stack next to Right Dock (Width: ~370, X: 568, Y: 10)
      CGFloat rx = 12 + mapW + 10;
      CGFloat rw = dockX - rx - 10;
      CGFloat cardH = (fullH - 30) / 2.0;  // ~369px

      // Top Widget: Media Player Card
      self.carplayMediaWidget.hidden = NO;
      self.carplayMediaWidget.frame = CGRectMake(rx, 10, rw, cardH);
      TRDApplyGlassRim(self.carplayMediaWidget);

      // Bottom Widget: Telemetry & Safety Assistant Card
      self.carplayTelemetryWidget.hidden = NO;
      self.carplayTelemetryWidget.frame = CGRectMake(rx, 10 + cardH + 10, rw, cardH);
      TRDApplyGlassRim(self.carplayTelemetryWidget);

      [self.view bringSubviewToFront:self.mapContainer];
      [self.view bringSubviewToFront:self.carplayMediaWidget];
      [self.view bringSubviewToFront:self.carplayTelemetryWidget];
    }
    [self.view bringSubviewToFront:self.carplayDock];
    if (self.cachePill) self.cachePill.hidden = YES;
    if (self.voicePill) {
      self.voicePill.hidden = NO;
      self.voicePill.frame = CGRectMake(dockX + 13, 374, 50, 50);
      self.voicePill.layer.cornerRadius = 25.0;
      self.voicePill.imageView.contentMode = UIViewContentModeScaleAspectFit;
      self.voicePill.contentEdgeInsets = UIEdgeInsetsMake(2, 2, 2, 2);
      [self.view bringSubviewToFront:self.voicePill];
    }
    UIView *parkedInCp = [self.view viewWithTag:9702];
    if (parkedInCp) parkedInCp.hidden = YES;
    UIButton *warnInCp = (UIButton *)[self.view viewWithTag:9701];
    if (warnInCp) {
      CGFloat ww = MIN(530.0, w - dockW - 36.0);
      warnInCp.frame = CGRectMake(18.0, 14.0, ww, 36.0);
      [self.view bringSubviewToFront:warnInCp];
    }
    if (self.settingsSheet) {
      self.settingsSheet.frame = self.view.bounds;
      [self.view bringSubviewToFront:self.settingsSheet];
    }
    return;
  }

  // Hide legacy/unused items
  self.carplayMediaWidget.hidden = YES;
  self.carplayTelemetryWidget.hidden = YES;
  self.nightButton.hidden = YES;
  self.modeButton.hidden = YES;
  self.driveButton.hidden = YES;
  self.statusStrip.hidden = YES;
  self.tripButton.hidden = YES;
  self.brakeStatusCard.hidden = YES;
  self.hybridSocCard.hidden = YES;
  for (UIView *cb in self.cards) cb.hidden = YES;


  if (self.tripMode) {
    [self hideAllHomeWidgets:YES];
    [self hideAllDriveWidgets:YES];
    self.mapContainer.hidden = YES;
    self.carplayDock.hidden = YES;
    self.carplayMediaWidget.hidden = YES;
    self.carplayTelemetryWidget.hidden = YES;
    self.carplayAppGrid.hidden = YES;
    self.navigation.hidden = NO;

    self.searchMusicBtn.hidden = YES;
    self.queueBtn.hidden = YES;
    self.lyricsBtn.hidden = YES;
    self.favHeartBtn.hidden = YES;
    self.lyricsLabel.hidden = YES;
    self.audioBars.hidden = YES;
    self.trackScrubOverlay.hidden = YES;
    self.tripView.hidden = NO;
    self.tripView.layer.zPosition = 900.0;
    self.tripView.frame = CGRectMake(18, 18, w - 36, fullH - 108);
    UIView *parkedInTrip = [self.view viewWithTag:9702];
    if (parkedInTrip) parkedInTrip.hidden = YES;
    [self.view bringSubviewToFront:self.tripView];
    [self.view bringSubviewToFront:self.navigation];
    UIButton *warnInTrip = (UIButton *)[self.view viewWithTag:9701];
    if (warnInTrip) {
      CGFloat ww = MIN(560.0, w - 40.0);
      warnInTrip.frame = CGRectMake((w - ww) * 0.5, 48.0, ww, 36.0);
      [self.view bringSubviewToFront:warnInTrip];
    }
    if (self.settingsSheet) {
      self.settingsSheet.frame = self.view.bounds;
      [self.view bringSubviewToFront:self.settingsSheet];
    }
    return;
  }
  self.tripView.hidden = YES;

  if (self.mapMode) {
    self.panel.hidden = YES;
    [self hideAllHomeWidgets:YES];
    [self hideAllDriveWidgets:YES];
    self.carplayDock.hidden = YES;
    self.carplayMediaWidget.hidden = YES;
    self.carplayTelemetryWidget.hidden = YES;
    self.carplayAppGrid.hidden = YES;
    self.statusStrip.hidden = YES;
    self.modeButton.hidden = YES;
    self.driveButton.hidden = YES;
    self.nightButton.hidden = YES;
    self.helpPill.hidden = YES;
    self.homeCarLightBeams.hidden = YES;
    self.date.hidden = YES;
    self.clock.hidden = YES;
    self.nowPanel.hidden = YES;
    self.driveEQ.hidden = YES;
    self.miniPlayer.hidden = YES;
    self.tripButton.hidden = YES;
    self.artwork.hidden = YES;
    self.artPlaceholder.hidden = YES;
    self.song.hidden = YES;
    self.artist.hidden = YES;
    self.trackTime.hidden = YES;
    self.trackProgress.hidden = YES;
    self.trackScrubOverlay.hidden = YES;
    self.queueBtn.hidden = YES;
    self.lyricsBtn.hidden = YES;
    self.favHeartBtn.hidden = YES;
    self.lyricsLabel.hidden = YES;
    self.audioBars.hidden = YES;
    self.controls.hidden = YES;
    self.navigation.hidden = NO;

    // Top Bar (Width: 1024, Height: 50)
    UIColor *accent = TRDAccent();
    CGFloat curRx = w - 14;
    CGFloat barTop = 10, pillH = 32;
    curRx -= 118;
    self.settingsPill.hidden = NO;
    self.settingsPill.frame = CGRectMake(curRx, barTop, 118, pillH);
    self.settingsPill.layer.cornerRadius = 10;
    [self.settingsPill setTitle:@"⚙️ SETTINGS" forState:UIControlStateNormal];

    curRx -= 64;
    self.voicePill.hidden = NO;
    self.voicePill.frame = CGRectMake(curRx, barTop - 2, 58, pillH + 4);
    self.voicePill.layer.cornerRadius = 12;
    self.voicePill.titleLabel.font = [UIFont boldSystemFontOfSize:20.0];

    curRx -= 118;
    self.thaiVoicePill.hidden = NO;
    self.thaiVoicePill.frame = CGRectMake(curRx, barTop, 110, pillH);
    self.thaiVoicePill.layer.cornerRadius = 10;
    [self updateDrive12VPill];

    curRx -= 70;
    self.topClockLabel.hidden = NO;
    self.topClockLabel.frame = CGRectMake(curRx, barTop, 64, pillH);
    self.topClockLabel.font = [UIFont monospacedDigitSystemFontOfSize:14.0 weight:UIFontWeightBold];
    self.topClockLabel.layer.cornerRadius = 10;
    self.topClockLabel.text = [self.clockFormat stringFromDate:[NSDate date]];

    curRx -= 104;
    self.dayNightPill.hidden = NO;
    self.dayNightPill.frame = CGRectMake(curRx, barTop, 96, pillH);
    self.dayNightPill.layer.cornerRadius = 10;
    [self.dayNightPill setTitle:self.nightMode?@"NIGHT":@"DAY" forState:UIControlStateNormal];

    curRx -= 154;
    self.obdStatusPill.hidden = NO;
    self.obdStatusPill.frame = CGRectMake(curRx, barTop, 146, pillH);
    self.obdStatusPill.layer.cornerRadius = 10;

    CGFloat mapTitleW = MAX(220.0, curRx - 28.0);
    self.heading.hidden = NO;
    self.heading.frame = CGRectMake(16, 8, mapTitleW, 22);
    self.heading.font = [UIFont systemFontOfSize:17.5 weight:UIFontWeightHeavy];
    self.heading.adjustsFontSizeToFitWidth = YES;
    self.heading.minimumScaleFactor = 0.80;
    self.heading.textColor = accent;
    self.heading.text = @"PRIUS TRD  •  MAP NAVIGATION";
    self.owner.hidden = NO;
    self.owner.frame = CGRectMake(16, 29, mapTitleW, 16);
    self.owner.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
    self.owner.adjustsFontSizeToFitWidth = YES;
    self.owner.minimumScaleFactor = 0.80;
    self.owner.textColor = [UIColor colorWithRed:0.68 green:0.90 blue:1.0 alpha:0.90];
    self.owner.text = @"GPS LIVE NAVIGATION • OBD2 TELEMETRY";

    // Map Container (Takes full width and height between Top Bar and Bottom Dock)
    CGFloat mapTop = 52;
    CGFloat navH = 68;
    CGFloat mapH = fullH - mapTop - navH - 10;
    self.mapContainer.hidden = NO;
    self.mapContainer.frame = CGRectMake(14, mapTop, w - 28, mapH);
    self.mapContainer.layer.cornerRadius = 16;
    self.mapContainer.layer.borderWidth = 1.2;
    self.mapContainer.layer.borderColor = [UIColor colorWithWhite:0.2 alpha:1].CGColor;
    self.mapContainer.clipsToBounds = YES;
    if (self.mapWebView && !CGRectEqualToRect(self.mapWebView.frame, self.mapContainer.bounds)) {
      self.mapWebView.frame = self.mapContainer.bounds;
      if (self.mapWebView.request && !self.mapWebView.loading) {
        [self.mapWebView stringByEvaluatingJavaScriptFromString:@"if(window.map){window.map.invalidateSize(false);}"];
      }
    }

    // Bottom Navigation Bar (Map Screen — 2026 Liquid Glass Dock)
    self.navigation.frame = CGRectMake(14, fullH - navH - 6, w - 28, navH);
    self.navigation.layer.cornerRadius = 14;
    self.navigation.clipsToBounds = YES;
    NSInteger mapDockKinds[7] = { 19, 27, 20, 21, 28, 25, 15 };
    NSArray *mapDockTints = @[
      [UIColor colorWithRed:0.30 green:0.90 blue:1.0 alpha:1.0],
      [UIColor colorWithRed:0.42 green:0.68 blue:1.0 alpha:1.0],
      [UIColor colorWithRed:0.28 green:0.95 blue:0.65 alpha:1.0],
      [UIColor colorWithRed:1.0 green:0.36 blue:0.40 alpha:1.0],
      [UIColor colorWithRed:0.72 green:0.52 blue:1.0 alpha:1.0],
      [UIColor colorWithRed:0.32 green:0.88 blue:1.0 alpha:1.0],
      [UIColor colorWithWhite:0.86 alpha:1.0]
    ];
    CGFloat btnW = (w - 28 - 14) / (CGFloat)self.navButtons.count;
    for (int i = 0; i < self.navButtons.count; i++) {
      UIButton *b = self.navButtons[i];
      BOOL active = (b.tag == 62);
      b.frame = CGRectMake(7 + i * btnW, 4, btnW - 6, navH - 8);
      b.layer.cornerRadius = 10;
      b.backgroundColor = active ? [UIColor colorWithWhite:1.0 alpha:0.09] : [UIColor clearColor];
      DashIcon *icon = (DashIcon *)[b viewWithTag:201];
      icon.hidden = YES;
      UIImageView *gIcon = (UIImageView *)[b viewWithTag:204];
      if (!gIcon) {
        gIcon = [[UIImageView alloc] init];
        gIcon.tag = 204;
        gIcon.contentMode = UIViewContentModeScaleAspectFit;
        gIcon.userInteractionEnabled = NO;
        [b addSubview:gIcon];
      }
      gIcon.hidden = NO;
      gIcon.image = TRDGlassIcon(mapDockKinds[i % 7], 26.0, mapDockTints[i % 7]);
      gIcon.frame = CGRectMake((btnW - 6 - 26) / 2.0, 6, 26, 26);
      UILabel *lbl = (UILabel *)[b viewWithTag:202];
      lbl.frame = CGRectMake(0, 34, btnW - 6, 20);
      lbl.font = [UIFont boldSystemFontOfSize:11.5];
      lbl.textColor = active ? [UIColor whiteColor] : [UIColor colorWithWhite:0.84 alpha:1];
      lbl.textAlignment = NSTextAlignmentCenter;
      UIView *line = [b viewWithTag:203];
      line.frame = CGRectMake(10, navH - 12, btnW - 26, 2.5);
      line.backgroundColor = mapDockTints[i % 7];
      line.hidden = !active;
    }

    [self.view bringSubviewToFront:self.heading];
    [self.view bringSubviewToFront:self.owner];
    [self.view bringSubviewToFront:self.obdStatusPill];
    [self.view bringSubviewToFront:self.dayNightPill];
    [self.view bringSubviewToFront:self.topClockLabel];
    [self.view bringSubviewToFront:self.thaiVoicePill];
    [self.view bringSubviewToFront:self.voicePill];
    [self.view bringSubviewToFront:self.settingsPill];
    UIView *parkedInMap = [self.view viewWithTag:9702];
    if (parkedInMap) parkedInMap.hidden = YES;
    [self.view bringSubviewToFront:self.mapContainer];
    [self.view bringSubviewToFront:self.navigation];
    UIButton *warnInMap = (UIButton *)[self.view viewWithTag:9701];
    if (warnInMap) {
      CGFloat ww = MIN(560.0, w - 40.0);
      warnInMap.frame = CGRectMake((w - ww) * 0.5, 58.0, ww, 36.0);
      [self.view bringSubviewToFront:warnInMap];
    }
    if (self.settingsSheet) {
      self.settingsSheet.frame = self.view.bounds;
      [self.view bringSubviewToFront:self.settingsSheet];
    }
    return;
  }

  if (self.driveMode) {
    // =========================================================================
    // DRIVE MODE (Balanced 3-Column Cockpit with TRIP A / TRIP B / TRIP C)
    // =========================================================================
    self.panel.hidden = NO;
    [self hideAllHomeWidgets:YES];
    self.mapContainer.hidden = YES;
    self.carplayDock.hidden = YES;
    self.carplayMediaCard.hidden = YES;
    self.carplayTelemetryCard.hidden = YES;
    self.carplayAppGrid.hidden = YES;
    self.carplayMediaWidget.hidden = YES;
    self.carplayTelemetryWidget.hidden = YES;
    self.navigation.hidden = YES;
    self.nowPanel.hidden = NO;

    // Top Bar (Full-width symmetrical 6-pill strip, uniform 8pt gaps, zero empty hole)
    CGFloat barY = 12;
    self.heading.hidden = NO;
    self.heading.frame = CGRectMake(18, barY, 162, 24);
    self.heading.font = [UIFont boldSystemFontOfSize:15.5];
    self.heading.adjustsFontSizeToFitWidth = YES;
    self.heading.minimumScaleFactor = 0.85;
    self.heading.textColor = [UIColor colorWithRed:0.0 green:0.90 blue:1.0 alpha:1];
    self.heading.text = @"PRIUS TRD • DRIVE";

    self.owner.hidden = YES;

    CGFloat topPillGap = 8.0;
    CGFloat pillH = 36.0;
    CGFloat px = 188.0;
    CGFloat wxW = 90.0, qrW = 66.0, helpW = 82.0, dnW = 96.0, obdW = 134.0, v12W = 120.0;
    CGFloat fixedRightW = wxW + qrW + helpW + dnW + obdW + v12W;
    CGFloat connW = MAX(140.0, (w - 18.0) - px - fixedRightW - topPillGap * 6.0);

    // 1. Live Connectivity Pill (Wi-Fi/Hotspot + Bluetooth/Speaker Audio Output)
    UIColor *luxPillBg = [UIColor colorWithRed:0.062 green:0.078 blue:0.112 alpha:0.95];
    CGColorRef luxPillBorder = [UIColor colorWithWhite:1.0 alpha:0.13].CGColor;
    UIButton *connPill = (UIButton *)[self.view viewWithTag:910];
    if (!connPill) {
      connPill = [UIButton buttonWithType:UIButtonTypeCustom];
      connPill.tag = 910;
      connPill.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
      connPill.titleLabel.adjustsFontSizeToFitWidth = YES;
      connPill.titleLabel.minimumScaleFactor = 0.78;
      connPill.contentEdgeInsets = UIEdgeInsetsMake(0, 8, 0, 8);
      connPill.layer.cornerRadius = 10;
      connPill.layer.borderWidth = 0.85;
      connPill.backgroundColor = luxPillBg;
      [connPill addTarget:self action:@selector(audioOutputSettings) forControlEvents:UIControlEventTouchUpInside];
      [self.view addSubview:connPill];
    }
    connPill.hidden = NO;
    connPill.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightHeavy];
    connPill.backgroundColor = luxPillBg;
    connPill.layer.borderWidth = 0.85;
    connPill.layer.borderColor = luxPillBorder;
    connPill.frame = CGRectMake(px, 6, connW, pillH);
    [self.view bringSubviewToFront:connPill];
    px += connW + topPillGap;

    // 2. Outdoor Weather Pill (replaces duplicate header clock; big clock is in Right Pod)
    self.clock.hidden = YES;
    self.date.hidden = YES;
    UIButton *drvWxPill = (UIButton *)[self.view viewWithTag:915];
    if (!drvWxPill) {
      drvWxPill = [UIButton buttonWithType:UIButtonTypeCustom];
      drvWxPill.tag = 915;
      drvWxPill.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightBold];
      drvWxPill.layer.cornerRadius = 10;
      drvWxPill.layer.borderWidth = 0.85;
      drvWxPill.layer.borderColor = luxPillBorder;
      drvWxPill.backgroundColor = luxPillBg;
      [drvWxPill setTitleColor:[UIColor colorWithWhite:0.94 alpha:1.0] forState:UIControlStateNormal];
      [drvWxPill addTarget:self action:@selector(weatherSettings) forControlEvents:UIControlEventTouchUpInside];
      [self.view addSubview:drvWxPill];
    }
    drvWxPill.layer.borderWidth = 0.85;
    drvWxPill.layer.borderColor = luxPillBorder;
    drvWxPill.backgroundColor = luxPillBg;
    double wxTemp = (self.currentTemperature > 0.5) ? self.currentTemperature : [TRDOBDClient sharedClient].cabinTempC;
    NSString *wxTitle = (wxTemp > 0.5)
      ? [NSString stringWithFormat:@"%.0f°C", wxTemp]
      : (self.rainDetected ? @"RAIN" : @"CLEAR");
    UIColor *wxTint = self.rainDetected ? [UIColor colorWithRed:0.35 green:0.82 blue:1.0 alpha:1.0] : [UIColor colorWithRed:1.0 green:0.78 blue:0.30 alpha:1.0];
    [drvWxPill setImage:TRDGlassIcon(24, 20.0, wxTint) forState:UIControlStateNormal];
    drvWxPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
    [drvWxPill setTitle:wxTitle forState:UIControlStateNormal];
    drvWxPill.hidden = NO;
    drvWxPill.frame = CGRectMake(px, 6, wxW, pillH);
    [self.view bringSubviewToFront:drvWxPill];
    px += wxW + topPillGap;

    // 2.5 QR IP Pill (Drive Mode)
    UIButton *drvQrBtn = (UIButton *)[self.view viewWithTag:9750];
    if (!drvQrBtn) {
      drvQrBtn = [UIButton buttonWithType:UIButtonTypeCustom];
      drvQrBtn.tag = 9750;
      drvQrBtn.layer.cornerRadius = 10;
      drvQrBtn.layer.borderWidth = 0.85;
      drvQrBtn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightHeavy];
      [drvQrBtn setTitle:@"QR IP" forState:UIControlStateNormal];
      [drvQrBtn setTitleColor:[UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
      [drvQrBtn addTarget:self action:@selector(showRemoteQRPopup) forControlEvents:UIControlEventTouchUpInside];
      [self.view addSubview:drvQrBtn];
    }
    drvQrBtn.hidden = NO;
    drvQrBtn.frame = CGRectMake(px, 6, qrW, pillH);
    drvQrBtn.layer.borderColor = [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:0.45].CGColor;
    drvQrBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.12 blue:0.18 alpha:0.92];
    [self.view bringSubviewToFront:drvQrBtn];
    px += qrW + topPillGap;

    // 3. HELP Pill
    self.helpPill.hidden = NO;
    self.helpPill.frame = CGRectMake(px, 6, helpW, pillH);
    self.helpPill.layer.cornerRadius = 10;
    self.helpPill.layer.borderWidth = 0.85;
    self.helpPill.layer.borderColor = luxPillBorder;
    self.helpPill.backgroundColor = luxPillBg;
    [self.helpPill setImage:TRDGlassIcon(14, 20.0, [UIColor colorWithRed:0.32 green:0.88 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
    self.helpPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 5);
    [self.helpPill setTitle:@"HELP" forState:UIControlStateNormal];
    px += helpW + topPillGap;

    // 4. DAY / NIGHT Pill (English, consistent with Home & Map)
    self.dayNightPill.hidden = NO;
    self.dayNightPill.frame = CGRectMake(px, 6, dnW, pillH);
    self.dayNightPill.layer.cornerRadius = 10;
    self.dayNightPill.layer.borderWidth = 0.85;
    self.dayNightPill.layer.borderColor = luxPillBorder;
    self.dayNightPill.backgroundColor = luxPillBg;
    UIColor *dnTint = self.nightMode ? [UIColor colorWithRed:0.55 green:0.82 blue:1.0 alpha:1.0] : [UIColor colorWithRed:1.0 green:0.80 blue:0.28 alpha:1.0];
    [self.dayNightPill setImage:TRDGlassIcon(self.nightMode ? 13 : 12, 20.0, dnTint) forState:UIControlStateNormal];
    self.dayNightPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
    [self.dayNightPill setTitle:(self.nightMode ? @"NIGHT" : @"DAY") forState:UIControlStateNormal];
    px += dnW + topPillGap;

    // 5. OBD2 Status Pill
    self.obdStatusPill.hidden = NO;
    self.obdStatusPill.frame = CGRectMake(px, 6, obdW, pillH);
    self.obdStatusPill.layer.cornerRadius = 10;
    BOOL obdLiveNow = [TRDOBDClient sharedClient].isConnected;
    UIColor *obdTint = obdLiveNow ? [UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] : [UIColor colorWithRed:1.0 green:0.78 blue:0.30 alpha:1.0];
    [self.obdStatusPill setImage:TRDGlassIcon(26, 20.0, obdTint) forState:UIControlStateNormal];
    self.obdStatusPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
    [self.obdStatusPill setTitle:(obdLiveNow ? @"OBD2 LIVE" : @"OBD2 SCAN") forState:UIControlStateNormal];
    [self.obdStatusPill setTitleColor:obdTint forState:UIControlStateNormal];
    px += obdW + topPillGap;

    // 6. 12V Battery Pill (flush with Right Pod right edge)
    self.thaiVoicePill.hidden = NO;
    self.thaiVoicePill.frame = CGRectMake(px, 6, v12W, pillH);
    self.thaiVoicePill.layer.cornerRadius = 10;
    [self updateDrive12VPill];

    // Floating 60x60 RHD Voice Mic Button + 46x46 Clear Cache Orb (draggable!)
    self.voicePill.hidden = NO;
    [self layoutFloatingMicInBounds:self.view.bounds];
    if (self.cachePill) {
      self.cachePill.hidden = NO;
      [self layoutFloatingCacheInBounds:self.view.bounds];
    }

    // Balanced 3-Column Layout: Left (264px), Center (432px), Right (272px)
    CGFloat leftX = 18, leftW = 264;
    CGFloat centerX = 294, centerW = 432;
    CGFloat rightX = 738, rightW = 268;
    CGFloat topY = 48, podH = 590;

    // 1. LEFT POD (Speedo + Vertical Shifter + Hybrid Power Meter)
    UIColor *drvPodBg = [UIColor colorWithRed:0.043 green:0.055 blue:0.078 alpha:0.95];
    UIColor *drvInnerBg = [UIColor colorWithRed:0.070 green:0.090 blue:0.128 alpha:0.94];
    CGColorRef drvPodBorder = [UIColor colorWithWhite:1.0 alpha:0.11].CGColor;
    CGColorRef drvInnerBorder = [UIColor colorWithWhite:1.0 alpha:0.09].CGColor;
    self.driveLeftCard.hidden = NO;
    self.driveLeftCard.frame = CGRectMake(leftX, topY, leftW, podH);
    self.driveLeftCard.layer.cornerRadius = 16;
    self.driveLeftCard.layer.borderWidth = 0.85;
    self.driveLeftCard.layer.borderColor = drvPodBorder;
    self.driveLeftCard.backgroundColor = drvPodBg;
    TRDApplyGlassRim(self.driveLeftCard);

    self.driveSpeedoDial.hidden = NO;
    self.driveSpeedoDial.frame = CGRectMake(leftX + 8, topY + 8, leftW - 16, 178);

    // Subtle divider 1 inside Left Pod
    UIView *lDiv1 = [self.driveLeftCard viewWithTag:901];
    if (!lDiv1) {
      lDiv1 = [[UIView alloc] init];
      lDiv1.tag = 901;
      lDiv1.backgroundColor = [UIColor colorWithWhite:0.16 alpha:1];
      [self.driveLeftCard addSubview:lDiv1];
    }
    lDiv1.frame = CGRectMake(16, 192, leftW - 32, 1);

    self.driveShifter.hidden = NO;
    self.driveShifter.frame = CGRectMake(leftX + 186, topY + 198, 64, 144);

    self.gearBadge.hidden = NO;
    self.gearBadge.frame = CGRectMake(leftX + 14, topY + 200, 164, 42);
    UILabel *gbL = (UILabel *)[self.gearBadge viewWithTag:801];
    UILabel *gbW = (UILabel *)[self.gearBadge viewWithTag:802];
    if (gbL) gbL.frame = CGRectMake(6, 1, 36, 40);
    if (gbW) gbW.frame = CGRectMake(44, 2, 114, 38);

    UIButton *lModeB = (UIButton *)[self.view viewWithTag:905];
    if (!lModeB) {
      lModeB = [UIButton buttonWithType:UIButtonTypeCustom];
      lModeB.tag = 905;
      lModeB.layer.cornerRadius = 8;
      lModeB.layer.borderWidth = 1.1;
      lModeB.layer.borderColor = [UIColor colorWithRed:0.0 green:0.88 blue:0.65 alpha:0.55].CGColor;
      lModeB.backgroundColor = [UIColor colorWithRed:0.03 green:0.11 blue:0.14 alpha:0.95];
      lModeB.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
      [lModeB setTitleColor:[UIColor colorWithRed:0.25 green:1.0 blue:0.70 alpha:1.0] forState:UIControlStateNormal];
      [lModeB setTitle:@"🌱 ECO MODE" forState:UIControlStateNormal];
      [lModeB addTarget:self action:@selector(cycleDriveMode) forControlEvents:UIControlEventTouchUpInside];
      [self.view addSubview:lModeB];
    }
    lModeB.hidden = NO;
    lModeB.frame = CGRectMake(leftX + 14, topY + 250, 164, 42);

    UILabel *lMaxL = (UILabel *)[self.view viewWithTag:906];
    if (!lMaxL) {
      lMaxL = [[UILabel alloc] init];
      lMaxL.tag = 906;
      lMaxL.layer.cornerRadius = 8;
      lMaxL.layer.borderWidth = 1.0;
      lMaxL.layer.borderColor = [UIColor colorWithWhite:0.22 alpha:1.0].CGColor;
      lMaxL.backgroundColor = [UIColor colorWithRed:0.04 green:0.07 blue:0.11 alpha:0.95];
      lMaxL.clipsToBounds = YES;
      lMaxL.font = [UIFont boldSystemFontOfSize:12.0];
      lMaxL.adjustsFontSizeToFitWidth = YES;
      lMaxL.minimumScaleFactor = 0.80;
      lMaxL.textAlignment = NSTextAlignmentCenter;
      lMaxL.textColor = [UIColor colorWithRed:0.55 green:0.92 blue:1.0 alpha:1.0];
      lMaxL.text = @"🚀 MAX: 0 km/h • GPS";
      [self.view addSubview:lMaxL];
    }
    lMaxL.hidden = NO;
    lMaxL.frame = CGRectMake(leftX + 14, topY + 300, 164, 40);

    // Subtle divider 2 inside Left Pod
    UIView *lDiv2 = [self.driveLeftCard viewWithTag:902];
    if (!lDiv2) {
      lDiv2 = [[UIView alloc] init];
      lDiv2.tag = 902;
      lDiv2.backgroundColor = [UIColor colorWithWhite:0.16 alpha:1];
      [self.driveLeftCard addSubview:lDiv2];
    }
    lDiv2.frame = CGRectMake(16, 350, leftW - 32, 1);

    self.drivePowerMeter.hidden = NO;
    self.drivePowerMeter.frame = CGRectMake(leftX + 8, topY + 358, leftW - 16, 222);

    // 2. CENTER POD (Structured Framed Card matching Left & Right Pods!)
    UIView *cPod = [self.view viewWithTag:890];
    if (!cPod) {
      cPod = [[UIView alloc] init];
      cPod.tag = 890;
      cPod.userInteractionEnabled = NO;
      [self.view addSubview:cPod];
    }
    cPod.hidden = NO;
    cPod.frame = CGRectMake(centerX, topY, centerW, podH);
    cPod.layer.cornerRadius = 16;
    cPod.layer.borderWidth = 0.85;
    cPod.layer.borderColor = drvPodBorder;
    cPod.backgroundColor = drvPodBg;
    TRDApplyGlassRim(cPod);

    self.energyFlowLabel.hidden = NO;
    self.energyFlowLabel.frame = CGRectMake(centerX + 16, topY + 10, centerW - 32, 32);
    self.energyFlowLabel.font = [UIFont boldSystemFontOfSize:13.0];
    self.energyFlowLabel.textColor = [UIColor colorWithRed:0.78 green:0.94 blue:1.0 alpha:0.96];
    self.energyFlowLabel.layer.cornerRadius = 10;
    self.energyFlowLabel.layer.borderWidth = 0.85;
    self.energyFlowLabel.layer.borderColor = drvInnerBorder;
    self.energyFlowLabel.backgroundColor = drvInnerBg;
    if (self.energyFlowLabel.text.length == 0) {
      self.energyFlowLabel.text = @"🍃 โหมดขับขี่อัจฉริยะ EV / HYBRID  •  CRUISE READY";
    }

    // Top Car Stage: 3D Dynamic Flow Grid + Side Prius + 5-Door Panel aligned cleanly at top
    self.drive3DGrid.hidden = NO;
    self.drive3DGrid.frame = CGRectMake(centerX + 10, topY + 46, centerW - 20, 218);

    BOOL drvAnyDoorOpen = self.doorDiagramView.doorsLive && (self.doorDiagramView.flOpen || self.doorDiagramView.frOpen || self.doorDiagramView.rlOpen || self.doorDiagramView.rrOpen || self.doorDiagramView.trunkOpen);
    self.driveCar.hidden = NO;
    CGFloat driveCarW = centerW - 36.0;
    self.driveCar.frame = CGRectMake(centerX + 18, topY + 50, driveCarW, 208);
    if (drvAnyDoorOpen) {
      self.doorDiagramView.hidden = NO;
      CGRect popR = CGRectMake(centerX + (centerW - 210.0) * 0.5, topY + 42, 210.0, 216.0);
      if (!CGRectEqualToRect(self.doorDiagramView.frame, popR)) {
        self.doorDiagramView.frame = popR;
        [self.doorDiagramView setNeedsDisplay];
      }
    } else {
      self.doorDiagramView.hidden = YES;
    }
    [self updateHeadlightBeamsUI:[TRDOBDClient sharedClient]];
    [self.driveCar.lightBeams setNeedsDisplay];

    // Live Hybrid Acceleration / Power Bar directly beneath the car
    self.hybridEcoBar.hidden = NO;
    self.hybridEcoBar.frame = CGRectMake(centerX + 16, topY + 270, centerW - 32, 26);

    // Luxury Start-to-Stop (A -> B) Live Distance HUD Card (Smart 3-Row Spacious Layout)
    UIButton *abPod = (UIButton *)[self.view viewWithTag:895];
    if (!abPod) {
      abPod = [UIButton buttonWithType:UIButtonTypeCustom];
      abPod.tag = 895;
      abPod.showsTouchWhenHighlighted = YES;
      abPod.layer.cornerRadius = 13;
      abPod.layer.borderWidth = 0.9;
      abPod.layer.borderColor = [UIColor colorWithRed:0.18 green:0.92 blue:0.65 alpha:0.28].CGColor;
      abPod.backgroundColor = drvInnerBg;
      [abPod addTarget:self action:@selector(quickResetABTrip) forControlEvents:UIControlEventTouchUpInside];

      UIView *abBar = [[UIView alloc] initWithFrame:CGRectMake(0, 12, 4, 108)];
      abBar.tag = 890;
      abBar.backgroundColor = [UIColor colorWithRed:0.15 green:1.0 blue:0.65 alpha:1.0];
      abBar.userInteractionEnabled = NO;
      [abPod addSubview:abBar];

      UILabel *abTitle = [[UILabel alloc] init];
      abTitle.tag = 896;
      abTitle.font = [UIFont boldSystemFontOfSize:13.0];
      abTitle.adjustsFontSizeToFitWidth = YES;
      abTitle.minimumScaleFactor = 0.85;
      abTitle.textColor = [UIColor colorWithRed:0.0 green:0.92 blue:1.0 alpha:1.0];
      abTitle.text = @"📍 TRIP SINCE START (A➔B)";
      abTitle.userInteractionEnabled = NO;
      [abPod addSubview:abTitle];

      UILabel *abState = [[UILabel alloc] init];
      abState.tag = 899;
      abState.font = [UIFont boldSystemFontOfSize:11.5];
      abState.textAlignment = NSTextAlignmentCenter;
      abState.layer.cornerRadius = 12;
      abState.layer.borderWidth = 1.0;
      abState.clipsToBounds = YES;
      abState.textColor = [UIColor colorWithRed:1.0 green:0.84 blue:0.32 alpha:1.0];
      abState.backgroundColor = [UIColor colorWithRed:0.22 green:0.16 blue:0.04 alpha:0.92];
      abState.layer.borderColor = [UIColor colorWithRed:1.0 green:0.82 blue:0.28 alpha:0.50].CGColor;
      abState.text = @"⏸️ PARKED";
      abState.userInteractionEnabled = NO;
      [abPod addSubview:abState];

      UIView *abDiv = [[UIView alloc] init];
      abDiv.tag = 891;
      abDiv.backgroundColor = [UIColor colorWithWhite:0.18 alpha:0.85];
      abDiv.userInteractionEnabled = NO;
      [abPod addSubview:abDiv];

      UILabel *abVal = [[UILabel alloc] init];
      abVal.tag = 898;
      abVal.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:38.0] ?: [UIFont boldSystemFontOfSize:38.0];
      abVal.adjustsFontSizeToFitWidth = YES;
      abVal.minimumScaleFactor = 0.78;
      abVal.textAlignment = NSTextAlignmentLeft;
      abVal.textColor = [UIColor colorWithRed:0.20 green:1.0 blue:0.65 alpha:1.0];
      abVal.text = @"0.00 km";
      abVal.userInteractionEnabled = NO;
      [abPod addSubview:abVal];

      UILabel *abResetHint = [[UILabel alloc] init];
      abResetHint.tag = 892;
      abResetHint.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
      abResetHint.textAlignment = NSTextAlignmentCenter;
      abResetHint.textColor = [UIColor colorWithRed:0.65 green:0.88 blue:0.98 alpha:0.90];
      abResetHint.backgroundColor = [UIColor colorWithRed:0.05 green:0.12 blue:0.18 alpha:0.90];
      abResetHint.layer.cornerRadius = 12;
      abResetHint.layer.borderWidth = 0.9;
      abResetHint.layer.borderColor = [UIColor colorWithRed:0.20 green:0.75 blue:0.95 alpha:0.35].CGColor;
      abResetHint.clipsToBounds = YES;
      abResetHint.text = @"↻ RESET";
      abResetHint.userInteractionEnabled = NO;
      [abPod addSubview:abResetHint];

      NSArray *pillTags = @[@897, @893, @894];
      NSArray *pillDefaults = @[@"⏱️ 00:00 min", @"⛽ 0.00 L", @"฿ 0.0"];
      NSArray *pillColors = @[
        [UIColor colorWithWhite:0.94 alpha:1.0],
        [UIColor colorWithRed:0.55 green:0.92 blue:1.0 alpha:1.0],
        [UIColor colorWithRed:1.0 green:0.84 blue:0.38 alpha:1.0]
      ];
      for (NSInteger p = 0; p < 3; p++) {
        UILabel *pl = [[UILabel alloc] init];
        pl.tag = [pillTags[p] integerValue];
        pl.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
        pl.adjustsFontSizeToFitWidth = YES;
        pl.minimumScaleFactor = 0.78;
        pl.textAlignment = NSTextAlignmentCenter;
        pl.textColor = pillColors[p];
        pl.backgroundColor = [UIColor colorWithRed:0.04 green:0.09 blue:0.15 alpha:0.92];
        pl.layer.cornerRadius = 8;
        pl.layer.borderWidth = 0.8;
        pl.layer.borderColor = [UIColor colorWithWhite:0.20 alpha:0.80].CGColor;
        pl.clipsToBounds = YES;
        pl.text = pillDefaults[p];
        pl.userInteractionEnabled = NO;
        [abPod addSubview:pl];
      }

      [self.view addSubview:abPod];
    }
    abPod.hidden = NO;
    CGFloat abW = centerW - 32;
    CGFloat abH = 132;
    abPod.frame = CGRectMake(centerX + 16, topY + 304, abW, abH);
    UIView *abBarV = [abPod viewWithTag:890];
    abBarV.frame = CGRectMake(0, 12, 4, abH - 24);
    UILabel *abHeading = (UILabel *)[abPod viewWithTag:896];
    abHeading.frame = CGRectMake(14, 9, abW - 160, 22);
    UILabel *abStatus = (UILabel *)[abPod viewWithTag:899];
    abStatus.frame = CGRectMake(abW - 140, 8, 128, 24);
    UIView *abDivV = [abPod viewWithTag:891];
    abDivV.frame = CGRectMake(14, 38, abW - 28, 1);
    UILabel *abDistance = (UILabel *)[abPod viewWithTag:898];
    abDistance.frame = CGRectMake(16, 43, abW - 160, 42);
    UILabel *abResetV = (UILabel *)[abPod viewWithTag:892];
    abResetV.frame = CGRectMake(abW - 134, 52, 122, 26);

    CGFloat pillGap = 8.0;
    CGFloat pillW = (abW - 28.0 - pillGap * 2.0) / 3.0;
    UILabel *abTimeV = (UILabel *)[abPod viewWithTag:897];
    UILabel *abFuelV = (UILabel *)[abPod viewWithTag:893];
    UILabel *abCostV = (UILabel *)[abPod viewWithTag:894];
    abTimeV.frame = CGRectMake(14, 92, pillW, 30);
    abFuelV.frame = CGRectMake(14 + pillW + pillGap, 92, pillW, 30);
    abCostV.frame = CGRectMake(14 + (pillW + pillGap) * 2.0, 92, pillW, 30);

    CGFloat rowW = centerW - 32.0;
    CGFloat halfGap = 8.0;
    CGFloat halfW = (rowW - halfGap) * 0.5;
    CGFloat row1Y = topY + 448.0;

    // Row 1 Left: Compact Rear/Blindspot Camera Button (196 x 48)
    self.driveCameraButton.hidden = NO;
    self.driveCameraButton.frame = CGRectMake(centerX + 16, row1Y, halfW, 48);
    [self.driveCameraButton setImage:TRDGlassIcon(25, 24.0, [UIColor colorWithRed:0.35 green:0.88 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
    self.driveCameraButton.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 8);
    [self.driveCameraButton setTitle:@"REAR / BLIND CAM" forState:UIControlStateNormal];
    self.driveCameraButton.titleLabel.font = [UIFont boldSystemFontOfSize:13.5];
    self.driveCameraButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    self.driveCameraButton.titleLabel.minimumScaleFactor = 0.78;
    self.driveCameraButton.layer.cornerRadius = 11;
    self.driveCameraButton.layer.borderWidth = 0.9;
    self.driveCameraButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.13].CGColor;
    self.driveCameraButton.backgroundColor = drvInnerBg;
    self.driveCameraButton.showsTouchWhenHighlighted = YES;

    // Row 1 Right: Engine/Inverter Temp + Compass Pill (196 x 48)
    self.compassLabel.hidden = NO;
    self.compassLabel.userInteractionEnabled = YES;
    if(self.compassLabel.gestureRecognizers.count == 0){
      [self.compassLabel addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(cycleDriveWidgetMode)]];
    }
    self.compassLabel.frame = CGRectMake(centerX + 16 + halfW + halfGap, row1Y, halfW, 48);
    self.compassLabel.numberOfLines = 1;
    self.compassLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightBold];
    self.compassLabel.adjustsFontSizeToFitWidth = YES;
    self.compassLabel.minimumScaleFactor = 0.72;
    self.compassLabel.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
    self.compassLabel.textAlignment = NSTextAlignmentCenter;
    self.compassLabel.layer.cornerRadius = 11;
    self.compassLabel.layer.borderWidth = 0.9;
    self.compassLabel.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.11].CGColor;
    self.compassLabel.backgroundColor = drvInnerBg;
    self.compassLabel.clipsToBounds = YES;
    if (self.compassLabel.text.length == 0 || [self.compassLabel.text containsString:@"HV 0.0V"]) {
      self.compassLabel.text = @"🌡️ ECT 0° • INV 0° • 🧭 -- ▾";
    }

    // Row 2: 3 Quick-Launch Drive Shortcuts (MAPS • YOUTUBE • DRIVE MODE) — Clean 2026 Single-Line Bold English + Glass Icon
    CGFloat row2Y = topY + 506.0;
    CGFloat qGap = 8.0;
    CGFloat qW = (rowW - qGap * 2.0) / 3.0;
    CGFloat qH = 66.0;
    NSArray *qTitles = @[
      @"MAPS",
      @"YOUTUBE",
      (TRDTheme == 0 ? @"SPORT" : (TRDTheme == 1 ? @"NORMAL" : @"ECO"))
    ];
    NSArray *qBorders = @[
      [UIColor colorWithWhite:1.0 alpha:0.13],
      [UIColor colorWithWhite:1.0 alpha:0.13],
      [UIColor colorWithWhite:1.0 alpha:0.13]
    ];
    NSArray *qTitleColors = @[
      [UIColor colorWithRed:0.35 green:0.98 blue:0.74 alpha:1.0],
      [UIColor colorWithRed:1.0 green:0.46 blue:0.48 alpha:1.0],
      [UIColor colorWithRed:0.55 green:0.90 blue:1.0 alpha:1.0]
    ];
    NSInteger qKinds[3] = { 20, 21, 22 };
    SEL qSels[3] = {@selector(driveQuickOpenMap), @selector(openYouTubeSource), @selector(cycleDriveMode)};
    for (NSInteger qi = 0; qi < 3; qi++) {
      UIButton *qb = (UIButton *)[self.view viewWithTag:920 + qi];
      if (!qb) {
        qb = [UIButton buttonWithType:UIButtonTypeCustom];
        qb.tag = 920 + qi;
        qb.showsTouchWhenHighlighted = YES;
        qb.layer.cornerRadius = 12;
        qb.layer.borderWidth = 0.9;
        qb.backgroundColor = drvInnerBg;
        qb.titleLabel.numberOfLines = 1;
        qb.titleLabel.adjustsFontSizeToFitWidth = YES;
        qb.titleLabel.minimumScaleFactor = 0.80;
        qb.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
        [qb addTarget:self action:qSels[qi] forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:qb];
      }
      qb.hidden = NO;
      qb.frame = CGRectMake(centerX + 16 + (qW + qGap) * qi, row2Y, qW, qH);
      qb.backgroundColor = drvInnerBg;
      qb.layer.borderWidth = 0.9;
      qb.layer.borderColor = ((UIColor *)qBorders[qi]).CGColor;
      [qb setImage:TRDGlassIcon(qKinds[qi], 28.0, qTitleColors[qi]) forState:UIControlStateNormal];
      qb.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 8);
      qb.titleLabel.numberOfLines = 1;
      [qb setAttributedTitle:[[NSAttributedString alloc] initWithString:qTitles[qi]
                                                             attributes:@{NSFontAttributeName:[UIFont systemFontOfSize:15.0 weight:UIFontWeightHeavy],
                                                                          NSForegroundColorAttributeName:qTitleColors[qi]}]
                    forState:UIControlStateNormal];
      [self.view bringSubviewToFront:qb];
    }

    // Hide duplicate bottom carStatus box in Drive Mode (OBD2, 5-Door, Fuel/Range are already displayed cleanly)
    self.carStatus.hidden = YES;

    // 3. RIGHT POD (Width: 268, X: 738, Y: 48, Height: 590)
    self.driveRightCard.hidden = NO;
    self.driveRightCard.frame = CGRectMake(rightX, topY, rightW, podH);
    self.driveRightCard.layer.cornerRadius = 16;
    self.driveRightCard.layer.borderWidth = 0.85;
    self.driveRightCard.layer.borderColor = drvPodBorder;
    self.driveRightCard.backgroundColor = drvPodBg;
    TRDApplyGlassRim(self.driveRightCard);

    // Right Card 1: Centered Large Digital Clock & English Calendar
    self.driveClockCard.hidden = NO;
    self.driveClockCard.frame = CGRectMake(rightX + 10, topY + 10, rightW - 20, 96);
    self.driveClockCard.backgroundColor = drvInnerBg;
    self.driveClockCard.layer.cornerRadius = 13;
    self.driveClockCard.layer.borderWidth = 0.85;
    self.driveClockCard.layer.borderColor = drvInnerBorder;
    CGFloat clkW = (rightW - 20) - 16.0;
    UILabel *cBig = (UILabel *)[self.driveClockCard viewWithTag:801];
    if (!cBig) {
      cBig = [[UILabel alloc] initWithFrame:CGRectMake(8, 6, clkW, 58)];
      cBig.tag = 801;
      cBig.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:56] ?: [UIFont boldSystemFontOfSize:56];
      cBig.textColor = [UIColor whiteColor];
      cBig.textAlignment = NSTextAlignmentCenter;
      [self.driveClockCard addSubview:cBig];
      UILabel *cSub = [[UILabel alloc] initWithFrame:CGRectMake(8, 66, clkW, 24)];
      cSub.tag = 802;
      cSub.font = [UIFont boldSystemFontOfSize:14.0];
      cSub.adjustsFontSizeToFitWidth = YES;
      cSub.minimumScaleFactor = 0.80;
      cSub.textColor = [UIColor colorWithRed:0.62 green:0.93 blue:1.0 alpha:1];
      cSub.textAlignment = NSTextAlignmentCenter;
      cSub.text = @"READY";
      [self.driveClockCard addSubview:cSub];
    }
    cBig.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:56] ?: [UIFont boldSystemFontOfSize:56];
    cBig.textAlignment = NSTextAlignmentCenter;
    cBig.frame = CGRectMake(8, 6, clkW, 58);
    cBig.text = [self.clockFormat stringFromDate:[NSDate date]];
    UILabel *cSub = (UILabel *)[self.driveClockCard viewWithTag:802];
    if (cSub) {
      cSub.frame = CGRectMake(8, 66, clkW, 24);
      cSub.font = [UIFont boldSystemFontOfSize:14.0];
      cSub.textAlignment = NSTextAlignmentCenter;
    }

    // Right Card 2: Hybrid Traction Battery (1-Tap HV Fan Boost: AUTO → L4 → L6)
    self.driveBatteryCard.hidden = NO;
    self.driveBatteryCard.userInteractionEnabled = YES;
    if (self.driveBatteryCard.gestureRecognizers.count == 0) {
      UITapGestureRecognizer *hvFanTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(cycleDriveHVFanBoost)];
      [self.driveBatteryCard addGestureRecognizer:hvFanTap];
    }
    self.driveBatteryCard.frame = CGRectMake(rightX + 10, topY + 114, rightW - 20, 108);
    self.driveBatteryCard.backgroundColor = drvInnerBg;
    self.driveBatteryCard.layer.cornerRadius = 13;
    self.driveBatteryCard.layer.borderWidth = 0.85;
    self.driveBatteryCard.layer.borderColor = drvInnerBorder;
    UILabel *bH = (UILabel *)[self.driveBatteryCard viewWithTag:811];
    if (!bH) {
      bH = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, rightW - 44, 20)];
      bH.tag = 811;
      bH.font = [UIFont boldSystemFontOfSize:13.5];
      bH.adjustsFontSizeToFitWidth = YES;
      bH.minimumScaleFactor = 0.88;
      bH.textColor = [UIColor colorWithRed:0 green:.90 blue:1 alpha:1];
      bH.text = @"⚡ HV BATTERY • SOC";
      [self.driveBatteryCard addSubview:bH];

      UIView *barBg = [[UIView alloc] initWithFrame:CGRectMake(12, 32, rightW - 44, 20)];
      barBg.tag = 813;
      barBg.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1];
      barBg.layer.cornerRadius = 10;
      barBg.clipsToBounds = YES;
      UIView *barFill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, (rightW - 44) * 0.60, 20)];
      barFill.tag = 814;
      barFill.backgroundColor = [UIColor colorWithRed:0 green:.88 blue:.52 alpha:1];
      [barBg addSubview:barFill];
      [self.driveBatteryCard addSubview:barBg];

      UILabel *bS = [[UILabel alloc] initWithFrame:CGRectMake(12, 57, rightW - 44, 44)];
      bS.tag = 812;
      bS.numberOfLines = 2;
      bS.font = [UIFont boldSystemFontOfSize:13.5];
      bS.adjustsFontSizeToFitWidth = YES;
      bS.minimumScaleFactor = 0.88;
      bS.textColor = [UIColor colorWithRed:.35 green:.98 blue:.55 alpha:1];
      bS.text = @"--% (WAITING ECU)\nแรงดัน: -- V  •  -- A";
      [self.driveBatteryCard addSubview:bS];
    }
    NSInteger drvFanLv = [TRDOBDClient sharedClient].activeHVFanCommanded;
    bH.text = (drvFanLv > 0) ? [NSString stringWithFormat:@"⚡ HV BATTERY • 🌀 L%ld", (long)drvFanLv] : @"⚡ HV BATTERY • 🌀 AUTO";
    bH.font = [UIFont boldSystemFontOfSize:13.5];
    bH.textColor = [UIColor colorWithRed:0 green:.90 blue:1 alpha:1];
    UIView *barBgRef = [self.driveBatteryCard viewWithTag:813];
    if (barBgRef) { barBgRef.frame = CGRectMake(12, 32, rightW - 44, 20); barBgRef.layer.cornerRadius = 10; }
    UILabel *bS = (UILabel *)[self.driveBatteryCard viewWithTag:812];
    if (bS) {
      bS.frame = CGRectMake(12, 57, rightW - 44, 44);
      bS.numberOfLines = 2;
      bS.font = [UIFont boldSystemFontOfSize:13.5];
    }

    // Right Card 3: Interactive TRIP A / TRIP B / TRIP C Card (Full-Height Expanded!)
    self.driveTripCard.hidden = NO;
    self.driveTripCard.userInteractionEnabled = YES;
    self.driveTripCard.frame = CGRectMake(rightX + 10, topY + 230, rightW - 20, 348);
    self.driveTripCard.backgroundColor = drvInnerBg;
    self.driveTripCard.layer.cornerRadius = 13;
    self.driveTripCard.layer.borderWidth = 0.85;
    self.driveTripCard.layer.borderColor = drvInnerBorder;
    CGFloat tcW = rightW - 20;

    // Remove old tiny labels if present
    [[self.driveTripCard viewWithTag:821] removeFromSuperview];
    [[self.driveTripCard viewWithTag:822] removeFromSuperview];

    CGFloat tabGap = 6;
    CGFloat tabW = (tcW - 20 - tabGap * 2) / 3.0;
    UIButton *tabA = (UIButton *)[self.driveTripCard viewWithTag:840];
    if (!tabA) {
      NSArray *tNames = @[@"TRIP A", @"TRIP B", @"TRIP C"];
      for (int i = 0; i < 3; i++) {
        UIButton *tb = [UIButton buttonWithType:UIButtonTypeCustom];
        tb.tag = 840 + i;
        tb.showsTouchWhenHighlighted = YES;
        tb.frame = CGRectMake(10 + i * (tabW + tabGap), 10, tabW, 42);
        [tb setTitle:tNames[i] forState:UIControlStateNormal];
        tb.titleLabel.font = [UIFont boldSystemFontOfSize:13.5];
        tb.layer.cornerRadius = 8;
        tb.layer.borderWidth = 1.2;
        [tb addTarget:self action:@selector(selectTripSlot:) forControlEvents:UIControlEventTouchUpInside];
        [self.driveTripCard addSubview:tb];
      }

      UILabel *subL = [[UILabel alloc] initWithFrame:CGRectMake(12, 58, tcW - 24, 24)];
      subL.tag = 823;
      subL.font = [UIFont boldSystemFontOfSize:15.0];
      subL.adjustsFontSizeToFitWidth = YES;
      subL.minimumScaleFactor = 0.80;
      subL.textColor = [UIColor colorWithRed:0.0 green:0.90 blue:1.0 alpha:1];
      [self.driveTripCard addSubview:subL];

      // 4 Metric Rows (Spacious 47pt rows + crisp single-line titles)
      NSString *fuelTag = TRDFuelShortCode([TRDOBDClient sharedClient].selectedFuelTypeIndex);
      NSArray *rTitles = @[@"DISTANCE", @"AVG FUEL", [NSString stringWithFormat:@"COST (%@)", fuelTag], @"TIME • AVG"];
      for (int r = 0; r < 4; r++) {
        CGFloat ry = 88 + r * 53;
        CGFloat rowH = 47.0;
        UIView *rBg = [[UIView alloc] initWithFrame:CGRectMake(10, ry, tcW - 20, rowH)];
        rBg.tag = 881 + r;
        rBg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.045];
        rBg.layer.cornerRadius = 8;
        [self.driveTripCard addSubview:rBg];

        UILabel *rL = [[UILabel alloc] initWithFrame:CGRectMake(16, ry, 110, rowH)];
        rL.tag = 871 + r;
        rL.font = [UIFont boldSystemFontOfSize:14.5];
        rL.numberOfLines = 1;
        rL.adjustsFontSizeToFitWidth = YES;
        rL.minimumScaleFactor = 0.80;
        rL.textColor = [UIColor colorWithWhite:0.92 alpha:1];
        rL.text = rTitles[r];
        [self.driveTripCard addSubview:rL];

        UILabel *rV = [[UILabel alloc] initWithFrame:CGRectMake(126, ry, tcW - 140, rowH)];
        rV.tag = 851 + r;
        rV.font = [UIFont monospacedDigitSystemFontOfSize:(r == 3 ? 15.5 : 19.0) weight:UIFontWeightBold];
        rV.numberOfLines = (r == 3) ? 2 : 1;
        rV.adjustsFontSizeToFitWidth = YES;
        rV.minimumScaleFactor = 0.78;
        rV.textAlignment = NSTextAlignmentRight;
        rV.textColor = (r == 2) ? [UIColor colorWithRed:0.35 green:0.98 blue:0.55 alpha:1] : [UIColor whiteColor];
        [self.driveTripCard addSubview:rV];
      }

      UIButton *fullTripBtn = [UIButton buttonWithType:UIButtonTypeCustom];
      fullTripBtn.tag = 860;
      fullTripBtn.showsTouchWhenHighlighted = YES;
      fullTripBtn.frame = CGRectMake(10, 300, tcW - 20, 40);
      fullTripBtn.backgroundColor = [UIColor colorWithRed:0.05 green:0.14 blue:0.22 alpha:0.95];
      fullTripBtn.layer.cornerRadius = 9;
      fullTripBtn.layer.borderWidth = 1.1;
      fullTripBtn.layer.borderColor = [UIColor colorWithRed:0.0 green:0.85 blue:1.0 alpha:0.5].CGColor;
      [fullTripBtn setTitle:@"🔄 RESET / SWITCH TRIP ›" forState:UIControlStateNormal];
      [fullTripBtn setTitleColor:[UIColor colorWithRed:0.2 green:0.95 blue:1.0 alpha:1] forState:UIControlStateNormal];
      fullTripBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
      [fullTripBtn addTarget:self action:@selector(resetTripMenu) forControlEvents:UIControlEventTouchUpInside];
      [self.driveTripCard addSubview:fullTripBtn];
    }
    for (int i = 0; i < 3; i++) {
      UIButton *tb = (UIButton *)[self.driveTripCard viewWithTag:840 + i];
      if (tb) {
        tb.frame = CGRectMake(10 + i * (tabW + tabGap), 10, tabW, 42);
        tb.titleLabel.font = [UIFont boldSystemFontOfSize:13.5];
      }
    }
    UILabel *subLbl = (UILabel *)[self.driveTripCard viewWithTag:823];
    if (subLbl) { subLbl.frame = CGRectMake(12, 58, tcW - 24, 24); subLbl.font = [UIFont boldSystemFontOfSize:15.0]; }
    for (int r = 0; r < 4; r++) {
      CGFloat ry = 88 + r * 53;
      UIView *rBg = [self.driveTripCard viewWithTag:881 + r];
      if (rBg) { rBg.frame = CGRectMake(10, ry, tcW - 20, 47.0); rBg.layer.cornerRadius = 8; }
      UILabel *rL = (UILabel *)[self.driveTripCard viewWithTag:871 + r];
      if (rL) {
        rL.frame = CGRectMake(16, ry, 110, 47.0);
        rL.font = [UIFont boldSystemFontOfSize:14.5];
        rL.numberOfLines = 1;
        if (r == 3) rL.text = @"TIME • AVG";
      }
      UILabel *rV = (UILabel *)[self.driveTripCard viewWithTag:851 + r];
      if (rV) { rV.frame = CGRectMake(126, ry, tcW - 140, 47.0); rV.font = [UIFont monospacedDigitSystemFontOfSize:(r == 3 ? 15.5 : 19.0) weight:UIFontWeightBold]; }
    }
    UIButton *fullTripBtn = (UIButton *)[self.driveTripCard viewWithTag:860];
    if (fullTripBtn) {
      fullTripBtn.frame = CGRectMake(10, 300, tcW - 20, 40);
      [fullTripBtn setTitle:@"🔄 RESET / SWITCH TRIP ›" forState:UIControlStateNormal];
      [fullTripBtn removeTarget:self action:@selector(openTrip) forControlEvents:UIControlEventTouchUpInside];
      [fullTripBtn addTarget:self action:@selector(resetTripMenu) forControlEvents:UIControlEventTouchUpInside];
    }
    [self refreshDriveTripDisplay];

    // Bottom Console (Thai Radio button moved cleanly here alongside Search, EQ, Exit Home!)
    CGFloat consoleY = topY + 600;
    CGFloat consoleH = 96;
    self.nowPanel.hidden = NO;
    self.nowPanel.frame = CGRectMake(18, consoleY, w - 36, consoleH);
    self.nowPanel.layer.cornerRadius = 14;
    self.nowPanel.layer.borderWidth = 0.85;
    self.nowPanel.layer.borderColor = drvPodBorder;
    self.nowPanel.backgroundColor = drvPodBg;
    self.nowPanel.layer.cornerRadius = 16;
    TRDApplyGlassRim(self.nowPanel);
    if(self.nowAmbientGlow){
     [CATransaction begin];[CATransaction setDisableActions:YES];
     self.nowAmbientGlow.frame = self.nowPanel.bounds;
     self.nowAmbientGlow.cornerRadius = 16;
     [CATransaction commit];
    }
    if(self.musicGlowColor){
     self.nowPanel.layer.borderColor = [self.musicGlowColor colorWithAlphaComponent:0.52].CGColor;
     self.artwork.layer.borderWidth = 1.2;
     self.artwork.layer.borderColor = [self.musicGlowColor colorWithAlphaComponent:0.75].CGColor;
    }

    self.artwork.hidden = NO;
    self.artwork.frame = CGRectMake(28, consoleY + 12, consoleH - 24, consoleH - 24);
    self.artwork.layer.cornerRadius = 8;
    self.artPlaceholder.frame = self.artwork.frame;
    self.artPlaceholder.hidden = (self.artwork.image != nil);

    CGFloat artRight = 28 + consoleH - 24 + 14;
    CGFloat textW = 316;
    self.song.hidden = NO;
    self.song.frame = CGRectMake(artRight, consoleY + 4, textW, 24);
    self.song.font = [UIFont boldSystemFontOfSize:18.5];
    self.song.adjustsFontSizeToFitWidth = YES;
    self.song.minimumScaleFactor = 0.85;
    self.song.textColor = [UIColor whiteColor];

    self.artist.hidden = NO;
    self.artist.frame = CGRectMake(artRight, consoleY + 28, textW, 18);
    self.artist.font = [UIFont boldSystemFontOfSize:13.5];
    self.artist.adjustsFontSizeToFitWidth = YES;
    self.artist.minimumScaleFactor = 0.85;
    self.artist.textColor = [UIColor colorWithWhite:0.86 alpha:1];

    self.trackProgress.hidden = NO;
    self.trackProgress.frame = CGRectMake(artRight, consoleY + 48, textW, 5);
    if(self.musicGlowColor) self.trackProgress.progressTintColor = self.musicGlowColor;
    self.trackScrubOverlay.hidden = NO;
    self.trackScrubOverlay.frame = CGRectMake(artRight, consoleY + 39, textW, 20);
    [self.view bringSubviewToFront:self.trackScrubOverlay];

    // Large, easy-to-tap MUSIC & ❤️ FAV buttons right next to transport controls in Drive Mode!
    self.trackTime.hidden = NO;
    self.trackTime.frame = CGRectMake(artRight, consoleY + 56, 108, 36);
    self.trackTime.font = [UIFont monospacedDigitSystemFontOfSize:14.5 weight:UIFontWeightHeavy];
    self.trackTime.adjustsFontSizeToFitWidth = YES;
    self.trackTime.minimumScaleFactor = 0.72;
    self.trackTime.textColor = [UIColor colorWithRed:0.15 green:0.95 blue:1.0 alpha:1];
    self.trackTime.textAlignment = NSTextAlignmentLeft;

    UIColor *drvIconCyan = [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0];
    self.queueBtn.hidden = NO;
    self.queueBtn.frame = CGRectMake(artRight + 114, consoleY + 55, 120, 38);
    self.queueBtn.backgroundColor = [UIColor colorWithRed:0.075 green:0.095 blue:0.135 alpha:0.96];
    self.queueBtn.layer.cornerRadius = 11;
    self.queueBtn.layer.borderWidth = 0.95;
    self.queueBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
    self.queueBtn.layer.zPosition = 600;
    [self.queueBtn setImage:TRDQueueVectorIcon(18.0, drvIconCyan) forState:UIControlStateNormal];
    self.queueBtn.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
    [self.queueBtn setTitle:@"MUSIC" forState:UIControlStateNormal];
    [self.queueBtn setTitleColor:[UIColor colorWithWhite:0.96 alpha:1.0] forState:UIControlStateNormal];
    self.queueBtn.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightHeavy];
    [self.view bringSubviewToFront:self.queueBtn];

    self.favHeartBtn.hidden = NO;
    self.favHeartBtn.frame = CGRectMake(artRight + 240, consoleY + 56, 76, 36);
    self.favHeartBtn.layer.cornerRadius = 11;
    self.favHeartBtn.layer.borderWidth = 1.0;
    self.favHeartBtn.layer.zPosition = 600;
    self.favHeartBtn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightHeavy];
    [self refreshFavoriteHeartState];
    [self.view bringSubviewToFront:self.favHeartBtn];

    self.lyricsBtn.hidden = YES;
    self.audioBars.hidden = NO;
    self.audioBars.frame = CGRectMake(32, consoleY + consoleH - 28, consoleH - 32, 14);
    [self.view bringSubviewToFront:self.audioBars];
    BOOL showDrvLyric = (self.liveLyricsEnabled && self.lyricsLabel.text.length > 0);
    self.lyricsLabel.hidden = !showDrvLyric;
    self.lyricsLabel.frame = CGRectMake(24, consoleY - 30, w - 48, 24);
    self.lyricsLabel.textAlignment = NSTextAlignmentCenter;
    self.lyricsLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightBold];
    self.lyricsLabel.backgroundColor = [UIColor colorWithRed:0.05 green:0.07 blue:0.11 alpha:0.86];
    self.lyricsLabel.layer.cornerRadius = 11;
    self.lyricsLabel.layer.masksToBounds = YES;
    self.lyricsLabel.layer.borderWidth = 0.85;
    self.lyricsLabel.layer.borderColor = [(self.musicGlowColor ?: TRDAccent()) colorWithAlphaComponent:0.55].CGColor;
    [self.view bringSubviewToFront:self.lyricsLabel];
    if(self.musicDeck) [self.view bringSubviewToFront:self.musicDeck];

    self.controls.hidden = NO;
    self.controls.frame = CGRectMake(artRight + textW + 14, consoleY + 18, 194, 60);
    CGFloat dcw = 184.0 / 3.0;
    for (int i = 0; i < 3; i++) {
      UIButton *b = (UIButton *)[self.controls viewWithTag:20 + i];
      b.showsTouchWhenHighlighted = YES;
      b.frame = CGRectMake(i * (dcw + 5), 0, dcw, 60);
      b.layer.cornerRadius = 10;
      if (i == 1) {
        b.backgroundColor = [UIColor colorWithRed:.0 green:.72 blue:.40 alpha:1];
        b.layer.borderColor = [UIColor colorWithRed:.2 green:.9 blue:.5 alpha:1].CGColor;
      } else {
        b.backgroundColor = [UIColor colorWithWhite:.12 alpha:1];
        b.layer.borderColor = [UIColor colorWithWhite:.24 alpha:1].CGColor;
      }
      [b viewWithTag:105].frame = CGRectMake((dcw - 28)/2, (60 - 28)/2, 28, 28);
    }

    UIColor *drvAccent = TRDAccent();
    UIColor *dockPillBg = [UIColor colorWithRed:0.075 green:0.095 blue:0.135 alpha:0.96];
    CGColorRef dockPillBorder = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    CGFloat btnY = consoleY + 20;
    CGFloat btnH = 56;
    CGFloat eqBtnW = 84.0;
    self.driveExitBtn.hidden = NO;
    self.driveExitBtn.showsTouchWhenHighlighted = YES;
    self.driveExitBtn.frame = CGRectMake(w - 22 - eqBtnW, btnY, eqBtnW, btnH);
    [self.driveExitBtn setImage:TRDGlassIcon(19, 20.0, [UIColor colorWithRed:1.0 green:0.42 blue:0.45 alpha:1.0]) forState:UIControlStateNormal];
    self.driveExitBtn.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 4);
    [self.driveExitBtn setTitle:@"HOME" forState:UIControlStateNormal];
    self.driveExitBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.5];
    self.driveExitBtn.layer.cornerRadius = 11;
    self.driveExitBtn.layer.borderWidth = 0.9;
    self.driveExitBtn.layer.borderColor = [UIColor colorWithRed:0.95 green:0.30 blue:0.34 alpha:0.55].CGColor;
    self.driveExitBtn.backgroundColor = [UIColor colorWithRed:0.20 green:0.05 blue:0.07 alpha:0.96];

    self.driveEqBtn.hidden = NO;
    self.driveEqBtn.showsTouchWhenHighlighted = YES;
    self.driveEqBtn.frame = CGRectMake(CGRectGetMinX(self.driveExitBtn.frame) - 6 - eqBtnW, btnY, eqBtnW, btnH);
    [self.driveEqBtn setImage:TRDGlassIcon(18, 20.0, [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
    self.driveEqBtn.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 4);
    [self.driveEqBtn setTitle:@"EQ" forState:UIControlStateNormal];
    self.driveEqBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.5];
    self.driveEqBtn.layer.cornerRadius = 11;
    self.driveEqBtn.layer.borderWidth = 0.9;
    self.driveEqBtn.layer.borderColor = dockPillBorder;
    self.driveEqBtn.backgroundColor = dockPillBg;

    self.searchMusicBtn.hidden = NO;
    self.searchMusicBtn.showsTouchWhenHighlighted = YES;
    self.searchMusicBtn.frame = CGRectMake(CGRectGetMinX(self.driveEqBtn.frame) - 6 - eqBtnW, btnY, eqBtnW, btnH);
    self.searchMusicBtn.backgroundColor = dockPillBg;
    self.searchMusicBtn.layer.cornerRadius = 11;
    self.searchMusicBtn.layer.borderWidth = 0.9;
    self.searchMusicBtn.layer.borderColor = dockPillBorder;
    [self.searchMusicBtn setImage:TRDGlassIcon(17, 20.0, [UIColor colorWithWhite:0.95 alpha:1.0]) forState:UIControlStateNormal];
    self.searchMusicBtn.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 4);
    [self.searchMusicBtn setTitle:@"SEARCH" forState:UIControlStateNormal];
    [self.searchMusicBtn setTitleColor:[UIColor colorWithWhite:0.95 alpha:1.0] forState:UIControlStateNormal];
    self.searchMusicBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];

    self.radioButton.hidden = NO;
    self.radioButton.showsTouchWhenHighlighted = YES;
    self.radioButton.frame = CGRectMake(CGRectGetMinX(self.searchMusicBtn.frame) - 6 - eqBtnW, btnY, eqBtnW, btnH);
    [self.radioButton setImage:TRDGlassIcon(16, 20.0, [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
    self.radioButton.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 4);
    [self.radioButton setTitle:@"RADIO" forState:UIControlStateNormal];
    [self.radioButton setTitleColor:[UIColor colorWithWhite:0.95 alpha:1.0] forState:UIControlStateNormal];
    self.radioButton.titleLabel.font = [UIFont boldSystemFontOfSize:11.5];
    self.radioButton.layer.cornerRadius = 11;
    self.radioButton.layer.borderWidth = 0.9;
    self.radioButton.layer.borderColor = dockPillBorder;
    self.radioButton.backgroundColor = dockPillBg;
    (void)drvAccent;

    self.driveEQ.hidden = YES;
    self.miniPlayer.hidden = YES;
    UIView *mH = [self.nowPanel viewWithTag:750]; if(mH) mH.hidden = YES;

    // Bring subviews to front for Drive Mode
    [self.view bringSubviewToFront:self.driveLeftCard];
    [self.view bringSubviewToFront:self.driveSpeedoDial];
    [self.view bringSubviewToFront:self.driveShifter];
    [self.view bringSubviewToFront:self.gearBadge];
    if (lModeB) [self.view bringSubviewToFront:lModeB];
    if (lMaxL) [self.view bringSubviewToFront:lMaxL];
    [self.view bringSubviewToFront:self.drivePowerMeter];
    if (cPod) [self.view bringSubviewToFront:cPod];
    [self.view bringSubviewToFront:self.drive3DGrid];
    [self.view bringSubviewToFront:self.driveCar];
    [self.view bringSubviewToFront:self.doorDiagramView];
    [self.view bringSubviewToFront:self.hybridEcoBar];
    [self.view bringSubviewToFront:self.energyFlowLabel];
    [self.view bringSubviewToFront:self.driveCameraButton];
    if (abPod) [self.view bringSubviewToFront:abPod];
    [self.view bringSubviewToFront:self.compassLabel];
    for (NSInteger qt = 920; qt <= 922; qt++) {
      UIView *qb = [self.view viewWithTag:qt];
      if (qb) [self.view bringSubviewToFront:qb];
    }
    [self.view bringSubviewToFront:self.carStatus];
    [self.view bringSubviewToFront:self.driveRightCard];
    [self.view bringSubviewToFront:self.driveClockCard];
    [self.view bringSubviewToFront:self.driveBatteryCard];
    [self.view bringSubviewToFront:self.driveTripCard];
    [self.view bringSubviewToFront:self.nowPanel];
    [self.view bringSubviewToFront:self.artwork];
    [self.view bringSubviewToFront:self.artPlaceholder];
    [self.view bringSubviewToFront:self.song];
    [self.view bringSubviewToFront:self.artist];
    [self.view bringSubviewToFront:self.trackProgress];
    [self.view bringSubviewToFront:self.trackTime];
    [self.view bringSubviewToFront:self.controls];
    [self.view bringSubviewToFront:self.radioButton];
    [self.view bringSubviewToFront:self.searchMusicBtn];
    [self.view bringSubviewToFront:self.driveEqBtn];
    [self.view bringSubviewToFront:self.driveExitBtn];
    [self refreshLiveOBDDashboard];

  } else {
    // =========================================================================
    // HOME DASHBOARD (100% Matching dashboard.html / media_1794267643239_0594d895.jpg)
    // =========================================================================
    self.panel.hidden = NO;
    [self hideAllDriveWidgets:YES];
    [self hideAllHomeWidgets:NO];
    self.mapContainer.hidden = YES;
    self.carplayDock.hidden = YES;
    self.carplayMediaCard.hidden = YES;
    self.carplayTelemetryCard.hidden = YES;
    self.carplayAppGrid.hidden = YES;
    self.carplayMediaWidget.hidden = YES;
    self.carplayTelemetryWidget.hidden = YES;
    self.clock.hidden = YES;
    self.date.hidden = YES;

    CGFloat colH = 620, topY = 62;
    CGFloat leftW = 252, centerW = 472, rightW = 252;
    CGFloat leftX = 14, centerX = 276, rightX = 758;

    // Top Bar (uniform 38pt height; Mic is now a 60x60 floating RHD button!)
    UIColor *accent = TRDAccent();
    CGFloat barY = 12;
    CGFloat curRx = w - 14;
    CGFloat pillH = 38;
    UIColor *homePillBg = [UIColor colorWithRed:0.062 green:0.078 blue:0.112 alpha:0.95];
    CGColorRef homePillBorder = [UIColor colorWithWhite:1.0 alpha:0.13].CGColor;

    curRx -= 98;
    self.settingsPill.hidden = NO;
    self.settingsPill.frame = CGRectMake(curRx, barY, 98, pillH);
    self.settingsPill.layer.cornerRadius = 10;
    self.settingsPill.layer.borderWidth = 0.85;
    self.settingsPill.layer.borderColor = homePillBorder;
    self.settingsPill.backgroundColor = homePillBg;
    [self.settingsPill setImage:TRDGlassIcon(15, 20.0, [UIColor colorWithWhite:0.88 alpha:1.0]) forState:UIControlStateNormal];
    self.settingsPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 5);
    [self.settingsPill setTitle:@"SETTINGS" forState:UIControlStateNormal];

    curRx -= 71;
    self.helpPill.hidden = NO;
    self.helpPill.frame = CGRectMake(curRx, barY, 66, pillH);
    self.helpPill.layer.cornerRadius = 10;
    self.helpPill.layer.borderWidth = 0.85;
    self.helpPill.layer.borderColor = homePillBorder;
    self.helpPill.backgroundColor = homePillBg;
    [self.helpPill setImage:TRDGlassIcon(14, 19.0, [UIColor colorWithRed:0.32 green:0.88 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];

    // 1-Tap Mobile Remote QR & Live IP Pill (Home Mode)
    curRx -= 63;
    UIButton *qrBtn = (UIButton *)[self.view viewWithTag:9750];
    if (!qrBtn) {
      qrBtn = [UIButton buttonWithType:UIButtonTypeCustom];
      qrBtn.tag = 9750;
      qrBtn.layer.cornerRadius = 10;
      qrBtn.layer.borderWidth = 0.85;
      qrBtn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightHeavy];
      [qrBtn setTitle:@"QR IP" forState:UIControlStateNormal];
      [qrBtn setTitleColor:[UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
      [qrBtn addTarget:self action:@selector(showRemoteQRPopup) forControlEvents:UIControlEventTouchUpInside];
      [self.view addSubview:qrBtn];
    }
    qrBtn.hidden = NO;
    qrBtn.frame = CGRectMake(curRx, barY, 58, pillH);
    qrBtn.layer.borderColor = [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:0.45].CGColor;
    qrBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.12 blue:0.18 alpha:0.92];
    [self.view bringSubviewToFront:qrBtn];
    self.helpPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 4);
    [self.helpPill setTitle:@"HELP" forState:UIControlStateNormal];

    // Floating 60x60 RHD Voice Mic Button + 46x46 Clear Cache Orb
    self.voicePill.hidden = NO;
    [self layoutFloatingMicInBounds:self.view.bounds];
    if (self.cachePill) {
      self.cachePill.hidden = NO;
      [self layoutFloatingCacheInBounds:self.view.bounds];
    }

    // 1-Tap Night Blackout / Sleep Screen Pill (Home Mode)
    curRx -= 41;
    UIButton *sleepBtn = (UIButton *)[self.view viewWithTag:9755];
    if (!sleepBtn) {
      sleepBtn = [UIButton buttonWithType:UIButtonTypeCustom];
      sleepBtn.tag = 9755;
      sleepBtn.layer.cornerRadius = 10;
      sleepBtn.layer.borderWidth = 0.85;
      sleepBtn.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightHeavy];
      [sleepBtn setTitle:@"🌙" forState:UIControlStateNormal];
      [sleepBtn addTarget:self action:@selector(toggleBlackoutScreen) forControlEvents:UIControlEventTouchUpInside];
      [self.view addSubview:sleepBtn];
    }
    sleepBtn.hidden = NO;
    sleepBtn.frame = CGRectMake(curRx, barY, 36, pillH);
    sleepBtn.layer.borderColor = homePillBorder;
    sleepBtn.backgroundColor = homePillBg;
    [self.view bringSubviewToFront:sleepBtn];

    // Remove THAI VOICE pill on Home Mode; show Live Wi-Fi/Hotspot + Bluetooth/Speaker pill instead
    self.thaiVoicePill.hidden = YES;
    curRx -= 189;
    UIButton *connPillH = (UIButton *)[self.view viewWithTag:910];
    if (!connPillH) {
      connPillH = [UIButton buttonWithType:UIButtonTypeCustom];
      connPillH.tag = 910;
      connPillH.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightHeavy];
      connPillH.titleLabel.adjustsFontSizeToFitWidth = YES;
      connPillH.titleLabel.minimumScaleFactor = 0.80;
      connPillH.contentEdgeInsets = UIEdgeInsetsMake(0, 8, 0, 8);
      connPillH.layer.cornerRadius = 10;
      connPillH.layer.borderWidth = 1.0;
      connPillH.backgroundColor = homePillBg;
      [connPillH addTarget:self action:@selector(audioOutputSettings) forControlEvents:UIControlEventTouchUpInside];
      [self.view addSubview:connPillH];
    }
    connPillH.hidden = NO;
    connPillH.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightHeavy];
    connPillH.frame = CGRectMake(curRx, barY, 184, pillH);
    connPillH.backgroundColor = homePillBg;
    connPillH.layer.borderColor = homePillBorder;

    curRx -= 69;
    self.topClockLabel.hidden = NO;
    self.topClockLabel.frame = CGRectMake(curRx, barY, 64, pillH);
    self.topClockLabel.font = [UIFont monospacedDigitSystemFontOfSize:14.5 weight:UIFontWeightBold];
    self.topClockLabel.layer.cornerRadius = 10;
    self.topClockLabel.layer.masksToBounds = YES;
    self.topClockLabel.layer.borderWidth = 1.0;
    self.topClockLabel.layer.borderColor = homePillBorder;
    self.topClockLabel.backgroundColor = homePillBg;
    self.topClockLabel.text = [self.clockFormat stringFromDate:[NSDate date]];

    curRx -= 83;
    self.dayNightPill.hidden = NO;
    self.dayNightPill.frame = CGRectMake(curRx, barY, 78, pillH);
    self.dayNightPill.layer.cornerRadius = 10;
    self.dayNightPill.layer.borderWidth = 0.85;
    self.dayNightPill.layer.borderColor = homePillBorder;
    self.dayNightPill.backgroundColor = homePillBg;
    UIColor *hDnTint = self.nightMode ? [UIColor colorWithRed:0.55 green:0.82 blue:1.0 alpha:1.0] : [UIColor colorWithRed:1.0 green:0.80 blue:0.28 alpha:1.0];
    [self.dayNightPill setImage:TRDGlassIcon(self.nightMode ? 13 : 12, 19.0, hDnTint) forState:UIControlStateNormal];
    self.dayNightPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 5);
    [self.dayNightPill setTitle:self.nightMode?@"NIGHT":@"DAY" forState:UIControlStateNormal];

    curRx -= 131;
    self.obdStatusPill.hidden = NO;
    self.obdStatusPill.frame = CGRectMake(curRx, barY, 126, pillH);
    self.obdStatusPill.layer.cornerRadius = 10;

    CGFloat homeTitleW = MAX(120.0, curRx - 26.0);
    self.heading.hidden = NO;
    self.heading.frame = CGRectMake(16, barY, homeTitleW, 22);
    self.heading.font = [UIFont systemFontOfSize:18.5 weight:UIFontWeightHeavy];
    self.heading.adjustsFontSizeToFitWidth = YES;
    self.heading.minimumScaleFactor = 0.78;
    self.heading.textColor = accent;
    self.heading.text = [NSString stringWithFormat:@"PRIUS TRD  •  %@", TRDDriveModeName(TRDTheme)];
    self.owner.hidden = NO;
    self.owner.frame = CGRectMake(16, barY + 23, homeTitleW, 18);
    self.owner.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
    self.owner.adjustsFontSizeToFitWidth = YES;
    self.owner.minimumScaleFactor = 0.78;
    self.owner.textColor = [UIColor colorWithRed:0.68 green:0.90 blue:1.0 alpha:0.92];
    self.owner.text = @"HYBRID COCKPIT \u2022 OBD2 TELEMETRY";

    UIColor *outerGlassBg = [UIColor colorWithRed:0.043 green:0.055 blue:0.078 alpha:0.96];
    UIColor *innerGlassBg = [UIColor colorWithRed:0.072 green:0.092 blue:0.130 alpha:0.95];
    CGColorRef outerGlassBorder = [UIColor colorWithWhite:1.0 alpha:0.11].CGColor;
    CGColorRef innerGlassBorder = [UIColor colorWithWhite:1.0 alpha:0.085].CGColor;

    // 1. LEFT ZONE
    self.driveLeftCard.hidden = NO;
    self.driveLeftCard.frame = CGRectMake(leftX, topY, leftW, colH);
    self.driveLeftCard.layer.cornerRadius = 16;
    self.driveLeftCard.layer.borderWidth = 0.85;
    self.driveLeftCard.layer.borderColor = outerGlassBorder;
    self.driveLeftCard.backgroundColor = outerGlassBg;
    TRDApplyGlassRim(self.driveLeftCard);

    UIView *hTopPod = [self.view viewWithTag:790];
    if (!hTopPod) {
      hTopPod = [[UIView alloc] init];
      hTopPod.tag = 790;
      hTopPod.userInteractionEnabled = NO;
      [self.view addSubview:hTopPod];
    }
    hTopPod.backgroundColor = innerGlassBg;
    hTopPod.layer.cornerRadius = 12;
    hTopPod.layer.borderWidth = 1.0;
    hTopPod.layer.borderColor = innerGlassBorder;
    hTopPod.hidden = NO;
    hTopPod.frame = CGRectMake(leftX + 10, topY + 8, leftW - 20, 224);

    self.readyPill.hidden = NO;
    self.readyPill.frame = CGRectMake(leftX + (leftW - 96)/2, topY + 11, 96, 16);
    UILabel *rpRef = (UILabel *)[self.readyPill viewWithTag:450];
    if (rpRef) rpRef.frame = self.readyPill.bounds;

    self.homeSpeedoDial.hidden = NO;
    self.gearBadge.hidden = YES;
    self.homeSpeedoDial.frame = CGRectMake(leftX + 12, topY + 27, leftW - 24, 140);

    CGFloat gw = (leftW - 36 - 4*5)/5.0;
    for (int i = 0; i < self.gearButtons.count; i++) {
      UIButton *gb = self.gearButtons[i];
      gb.hidden = NO;
      gb.frame = CGRectMake(leftX + 18 + i*(gw + 5), topY + 169, gw, 27);
      gb.titleLabel.font = [UIFont boldSystemFontOfSize:15.5];
    }

    self.hybridEcoBar.hidden = YES;

    for (int i = 0; i < self.driveModePills.count; i++) {
      UIButton *mb = self.driveModePills[i];
      if (i == 1) {
        mb.hidden = NO;
        mb.frame = CGRectMake(leftX + 18, topY + 200, leftW - 36, 28);
        NSString *mName = (TRDTheme == 0) ? @"🔥 SPORT MODE  ›" : ((TRDTheme == 1) ? @"❄️ NORMAL MODE  ›" : @"🌱 ECO MODE  ›");
        [mb setTitle:mName forState:UIControlStateNormal];
        mb.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
      } else {
        mb.hidden = YES;
      }
    }

    // Left Card 2: AI ECO COACH (Exact mirror of Right Card 2 at Y = topY + 240, H = 178!)
    self.homeAiEcoCard.hidden = NO;
    self.homeAiEcoCard.frame = CGRectMake(leftX + 10, topY + 240, leftW - 20, 178);
    self.homeAiEcoCard.backgroundColor = innerGlassBg;
    self.homeAiEcoCard.layer.cornerRadius = 12;
    self.homeAiEcoCard.layer.borderWidth = 1.0;
    self.homeAiEcoCard.layer.borderColor = [UIColor colorWithRed:0.20 green:0.85 blue:0.45 alpha:0.28].CGColor;
    for(int qi=0; qi<3; qi++){
      UIView *qb = [self.homeAiEcoCard viewWithTag:510 + qi];
      if(qb) qb.frame = CGRectMake(10, 34 + qi * 45, leftW - 40, 39);
    }
    self.compassLabel.userInteractionEnabled = YES;
    if(self.compassLabel.gestureRecognizers.count == 0){
      [self.compassLabel addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(cycleDriveWidgetMode)]];
    }
    UILabel *ecoH = (UILabel *)[self.homeAiEcoCard viewWithTag:501];
    if (ecoH) {
      ecoH.frame = CGRectMake(10, 6, leftW - 36, 22);
      ecoH.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
    }
    UILabel *ecoS = (UILabel *)[self.homeAiEcoCard viewWithTag:502];
    if (ecoS) {
      ecoS.frame = CGRectMake(10, 29, leftW - 36, 24);
      ecoS.font = [UIFont monospacedDigitSystemFontOfSize:15.5 weight:UIFontWeightBold];
    }
    UILabel *ecoD = (UILabel *)[self.homeAiEcoCard viewWithTag:503];
    if (ecoD) {
      ecoD.frame = CGRectMake(10, 54, leftW - 36, 118);
      ecoD.font = [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightSemibold];
      ecoD.textColor = [UIColor colorWithWhite:0.94 alpha:1];
    }

    // Left Card 3: THERMALS & 12V (Exact mirror of Right Card 3 at Y = topY + 426, H = 186!)
    self.homeThermalsCard.hidden = NO;
    self.homeThermalsCard.frame = CGRectMake(leftX + 10, topY + 426, leftW - 20, 186);
    self.homeThermalsCard.backgroundColor = innerGlassBg;
    self.homeThermalsCard.layer.cornerRadius = 12;
    self.homeThermalsCard.layer.borderWidth = 1.0;
    self.homeThermalsCard.layer.borderColor = innerGlassBorder;
    for (NSInteger tTag = 601; tTag <= 603; tTag++) {
      UILabel *tr = (UILabel *)[self.homeThermalsCard viewWithTag:tTag];
      if (tr) {
        CGFloat rowY = 7.0 + (tTag - 601) * 57.0;
        UIView *group = [self.homeThermalsCard viewWithTag:tTag + 10];
        if (!group) {
          group = [[UIView alloc] init];
          group.tag = tTag + 10;
          group.userInteractionEnabled = NO;
          group.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
          group.layer.cornerRadius = 8;
          group.layer.borderWidth = 0.8;
          group.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
          [self.homeThermalsCard insertSubview:group atIndex:0];
        }
        group.frame = CGRectMake(7, rowY, leftW - 34, 52);
        group.layer.borderWidth = 0.8;
        group.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
        UILabel *heading = (UILabel *)[self.homeThermalsCard viewWithTag:tTag + 20];
        if (!heading) {
          heading = [[UILabel alloc] init];
          heading.tag = tTag + 20;
          heading.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
          heading.textColor = [UIColor colorWithWhite:0.78 alpha:1];
          heading.text = (@[@"ENGINE • ICE", @"INVERTER • A/C", @"12V AUX • e-CVT"])[tTag - 601];
          [self.homeThermalsCard addSubview:heading];
        }
        heading.frame = CGRectMake(14, rowY + 3, leftW - 48, 14);
        tr.frame = CGRectMake(14, rowY + 17, leftW - 48, 32);
        tr.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
      }
    }

    // 2. CENTER ZONE (Two Symmetric Cards matching Left & Right Top/Bottom borders!)
    UIView *hCenterTopCard = [self.view viewWithTag:791];
    if (!hCenterTopCard) {
      hCenterTopCard = [[UIView alloc] init];
      hCenterTopCard.tag = 791;
      hCenterTopCard.userInteractionEnabled = NO;
      [self.view addSubview:hCenterTopCard];
    }
    hCenterTopCard.backgroundColor = outerGlassBg;
    hCenterTopCard.layer.cornerRadius = 16;
    hCenterTopCard.layer.borderWidth = 0.85;
    hCenterTopCard.layer.borderColor = outerGlassBorder;
    hCenterTopCard.hidden = NO;
    hCenterTopCard.frame = CGRectMake(centerX, topY, centerW, 364);
    TRDApplyGlassRim(hCenterTopCard);

    self.energyFlowLabel.hidden = NO;
    self.energyFlowLabel.frame = CGRectMake(centerX + 12, topY + 8, centerW - 24, 26);
    self.energyFlowLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightSemibold];
    self.energyFlowLabel.layer.cornerRadius = 9;
    self.energyFlowLabel.layer.masksToBounds = YES;
    self.energyFlowLabel.layer.borderWidth = 0.85;
    self.energyFlowLabel.layer.borderColor = innerGlassBorder;
    self.energyFlowLabel.backgroundColor = innerGlassBg;

    // Hero Car Showroom Stage (Smart Auto-Show + 2026 Showroom Ambient Floor Glow tinted by Drive Mode)
    self.drive3DGrid.hidden = NO;
    self.drive3DGrid.frame = CGRectMake(centerX + 12, topY + 34, centerW - 24, 176);
    self.drive3DGrid.isMoving = NO;
    self.drive3DGrid.powerRatio = (TRDTheme == 0) ? 0.65 : ((TRDTheme == 1) ? -0.65 : 0.0);
    [self.drive3DGrid setNeedsDisplay];

    BOOL homeAnyDoorOpen = self.doorDiagramView.doorsLive && (self.doorDiagramView.flOpen || self.doorDiagramView.frOpen || self.doorDiagramView.rlOpen || self.doorDiagramView.rrOpen || self.doorDiagramView.trunkOpen);
    self.carImage.hidden = NO;
    self.carImage.frame = CGRectMake(centerX + 26, topY + 36, centerW - 52, 172);
    if (homeAnyDoorOpen) {
      self.doorDiagramView.hidden = NO;
      CGRect doorTarget = CGRectMake(centerX + (centerW - 210.0) * 0.5, topY + 26, 210.0, 216.0);
      if (!CGRectEqualToRect(self.doorDiagramView.frame, doorTarget)) {
        self.doorDiagramView.frame = doorTarget;
        [self.doorDiagramView setNeedsDisplay];
      }
    } else {
      self.doorDiagramView.hidden = YES;
    }
    self.homeCarLightBeams.frame = self.carImage.frame;
    [self updateHeadlightBeamsUI:[TRDOBDClient sharedClient]];

    self.flowBeamLine.hidden = NO;
    self.flowBeamLine.frame = CGRectMake(centerX + 24, topY + 212, centerW - 48, 2);
    UIView *rDot = [self.flowBeamLine viewWithTag:831];
    if (rDot) rDot.frame = CGRectMake(centerW - 48 - 10, -4, 10, 10);

    self.compassLabel.hidden = NO;
    self.compassLabel.frame = CGRectMake(centerX + 12, topY + 216, centerW - 24, 20);
    // Shared labels must shed the Drive card decoration on return to Home.
    self.compassLabel.layer.cornerRadius = 0;
    self.compassLabel.layer.borderWidth = 0;
    self.compassLabel.layer.borderColor = [UIColor clearColor].CGColor;
    self.compassLabel.backgroundColor = [UIColor clearColor];
    self.compassLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightSemibold];
    self.compassLabel.adjustsFontSizeToFitWidth = YES;
    self.compassLabel.minimumScaleFactor = 0.85;
    self.compassLabel.textColor = [UIColor colorWithRed:0.35 green:0.94 blue:1.0 alpha:1];
    self.compassLabel.textAlignment = NSTextAlignmentCenter;

    // Compact e-CVT & Rear Axle telemetry pair cleanly BELOW the Prius
    CGFloat subW = (centerW - 32.0) * 0.5;
    self.frontMotorBox.hidden = NO;
    self.frontMotorBox.frame = CGRectMake(centerX + 12, topY + 240, subW, 40);
    self.frontMotorBox.layer.cornerRadius = 10;
    self.frontMotorBox.layer.borderWidth = 0.85;
    self.frontMotorBox.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    self.frontMotorBox.backgroundColor = innerGlassBg;
    for (UIView *sv in self.frontMotorBox.subviews) {
      if (sv.tag == 840) sv.frame = CGRectMake(8, 2, subW - 16, 17);
      else if (sv.tag == 841) sv.frame = CGRectMake(8, 20, subW - 16, 17);
    }

    self.rearBatteryBox.hidden = NO;
    self.rearBatteryBox.frame = CGRectMake(centerX + 12 + subW + 8, topY + 240, subW, 40);
    self.rearBatteryBox.layer.cornerRadius = 10;
    self.rearBatteryBox.layer.borderWidth = 0.85;
    self.rearBatteryBox.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    self.rearBatteryBox.backgroundColor = innerGlassBg;
    for (UIView *sv in self.rearBatteryBox.subviews) {
      if (sv.tag == 842) sv.frame = CGRectMake(8, 20, subW - 16, 17);
      else if ([sv isKindOfClass:[UILabel class]]) sv.frame = CGRectMake(8, 2, subW - 16, 17);
    }

    self.carStatus.hidden = NO;
    self.carStatus.frame = CGRectMake(centerX + 12, topY + 286, centerW - 24, 38);
    self.carStatus.numberOfLines = 1;
    self.carStatus.font = [UIFont monospacedDigitSystemFontOfSize:16.5 weight:UIFontWeightBold];
    self.carStatus.adjustsFontSizeToFitWidth = YES;
    self.carStatus.minimumScaleFactor = 0.78;
    self.carStatus.textColor = [UIColor colorWithWhite:0.96 alpha:1];
    self.carStatus.textAlignment = NSTextAlignmentCenter;
    self.carStatus.layer.cornerRadius = 10;
    self.carStatus.layer.masksToBounds = YES;
    self.carStatus.layer.borderWidth = 0.85;
    self.carStatus.layer.borderColor = innerGlassBorder;
    self.carStatus.backgroundColor = innerGlassBg;

    // Authentic Prius 10-Bar Fuel Gauge Strip (E — ½ — F) inside Home Center Card
    TRDFuelBarView *homeFuelGauge = (TRDFuelBarView *)[hCenterTopCard viewWithTag:798];
    if (!homeFuelGauge) {
      homeFuelGauge = [[TRDFuelBarView alloc] initWithFrame:CGRectZero];
      homeFuelGauge.tag = 798;
      [hCenterTopCard addSubview:homeFuelGauge];
    }
    homeFuelGauge.hidden = NO;
    homeFuelGauge.frame = CGRectMake(12, 329, centerW - 24, 27);
    homeFuelGauge.backgroundColor = innerGlassBg;
    homeFuelGauge.layer.cornerRadius = 9;
    homeFuelGauge.layer.borderWidth = 0.85;
    homeFuelGauge.layer.borderColor = innerGlassBorder;
    homeFuelGauge.fuelLiters = [TRDOBDClient sharedClient].fuelRemainingLiters;
    [homeFuelGauge setNeedsDisplay];

    // Multimedia Console (Compact sleek 248px height -> gives +50px to Hero Car Stage above!)
    CGFloat mTop = topY + 372;
    CGFloat mH = colH - 372;
    self.nowPanel.hidden = NO;
    self.nowPanel.frame = CGRectMake(centerX, mTop, centerW, mH);
    self.nowPanel.layer.cornerRadius = 16;
    self.nowPanel.layer.borderWidth = 0.85;
    self.nowPanel.layer.borderColor = outerGlassBorder;
    self.nowPanel.backgroundColor = outerGlassBg;
    TRDApplyGlassRim(self.nowPanel);

    self.artwork.hidden = NO;
    self.artwork.frame = CGRectMake(centerX + 18, mTop + 16, 146, 146);
    self.artwork.layer.cornerRadius = 14;
    self.artwork.clipsToBounds = YES;
    self.artwork.backgroundColor = innerGlassBg;
    self.artwork.layer.borderWidth = 0.9;
    self.artwork.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    self.artPlaceholder.frame = self.artwork.frame;
    self.artPlaceholder.font = [UIFont boldSystemFontOfSize:48];
    self.artPlaceholder.textColor = accent;
    self.artPlaceholder.hidden = (self.artwork.image != nil);

    UILabel *mHead = (UILabel *)[self.nowPanel viewWithTag:750];
    if (!mHead) {
      mHead = [[UILabel alloc] initWithFrame:CGRectMake(178, 15, centerW - 296, 20)];
      mHead.tag = 750;
      mHead.adjustsFontSizeToFitWidth = YES;
      mHead.minimumScaleFactor = 0.75;
      [self.nowPanel addSubview:mHead];
    }
    mHead.frame = CGRectMake(178, 15, centerW - 382, 20);
    mHead.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightBold];
    mHead.hidden = YES;

    if(self.nowAmbientGlow){
     [CATransaction begin];[CATransaction setDisableActions:YES];
     self.nowAmbientGlow.frame = self.nowPanel.bounds;
     self.nowAmbientGlow.cornerRadius = self.nowPanel.layer.cornerRadius;
     [CATransaction commit];
    }
    if(self.musicGlowColor){
     self.nowPanel.layer.borderColor = [self.musicGlowColor colorWithAlphaComponent:0.52].CGColor;
     self.artwork.layer.borderWidth = 1.2;
     self.artwork.layer.borderColor = [self.musicGlowColor colorWithAlphaComponent:0.75].CGColor;
    }

    // Unified OEM Luxury Glass pills: MUSIC (wider hero) · RADIO · SEARCH
    CGFloat pillAvailW = centerW - 196 - 12;
    CGFloat musicPillW = floor(pillAvailW * 0.40);
    CGFloat sidePillW = floor((pillAvailW - musicPillW) / 2.0);
    CGFloat topPillH = 38.0;
    CGFloat topPillY = mTop + 6.0;
    UIColor *homeIconCyan = [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0];

    self.queueBtn.hidden = NO;
    self.queueBtn.frame = CGRectMake(centerX + 178, topPillY, musicPillW, topPillH);
    self.queueBtn.backgroundColor = innerGlassBg;
    self.queueBtn.layer.cornerRadius = 12;
    self.queueBtn.layer.borderWidth = 0.95;
    self.queueBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    self.queueBtn.layer.zPosition = 600;
    [self.queueBtn setImage:TRDQueueVectorIcon(18.0, homeIconCyan) forState:UIControlStateNormal];
    self.queueBtn.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
    [self.queueBtn setTitle:@"MUSIC" forState:UIControlStateNormal];
    [self.queueBtn setTitleColor:[UIColor colorWithWhite:0.96 alpha:1.0] forState:UIControlStateNormal];
    self.queueBtn.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightHeavy];
    [self.view bringSubviewToFront:self.queueBtn];

    self.radioButton.hidden = NO;
    self.radioButton.frame = CGRectMake(centerX + 178 + musicPillW + 6, topPillY, sidePillW, topPillH);
    self.radioButton.backgroundColor = innerGlassBg;
    self.radioButton.layer.cornerRadius = 12;
    self.radioButton.layer.borderWidth = 0.95;
    self.radioButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
    self.radioButton.layer.zPosition = 600;
    [self.radioButton setImage:TRDGlassIcon(16, 18.0, homeIconCyan) forState:UIControlStateNormal];
    self.radioButton.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 5);
    [self.radioButton setTitle:@"RADIO" forState:UIControlStateNormal];
    [self.radioButton setTitleColor:[UIColor colorWithWhite:0.96 alpha:1.0] forState:UIControlStateNormal];
    self.radioButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightHeavy];
    [self.view bringSubviewToFront:self.radioButton];

    self.searchMusicBtn.hidden = NO;
    self.searchMusicBtn.frame = CGRectMake(centerX + 178 + musicPillW + 6 + sidePillW + 6, topPillY, sidePillW, topPillH);
    self.searchMusicBtn.backgroundColor = innerGlassBg;
    self.searchMusicBtn.layer.cornerRadius = 12;
    self.searchMusicBtn.layer.borderWidth = 0.95;
    self.searchMusicBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
    self.searchMusicBtn.layer.zPosition = 600;
    [self.searchMusicBtn setImage:TRDGlassIcon(17, 18.0, [UIColor colorWithWhite:0.96 alpha:1.0]) forState:UIControlStateNormal];
    self.searchMusicBtn.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 5);
    [self.searchMusicBtn setTitle:@"SEARCH" forState:UIControlStateNormal];
    [self.searchMusicBtn setTitleColor:[UIColor colorWithWhite:0.96 alpha:1.0] forState:UIControlStateNormal];
    self.searchMusicBtn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightHeavy];
    [self.view bringSubviewToFront:self.searchMusicBtn];

    self.song.hidden = NO;
    self.song.frame = CGRectMake(centerX + 178, mTop + 48, centerW - 196, 36);
    self.song.font = [UIFont systemFontOfSize:24.0 weight:UIFontWeightHeavy];
    self.song.textColor = [UIColor whiteColor];

    self.artist.hidden = NO;
    self.artist.frame = CGRectMake(centerX + 178, mTop + 88, centerW - 196, 26);
    self.artist.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    self.artist.textColor = [UIColor colorWithRed:0.75 green:0.90 blue:1.0 alpha:0.92];

    self.trackProgress.hidden = NO;
    self.trackProgress.frame = CGRectMake(centerX + 178, mTop + 132, centerW - 196, 6);
    self.trackProgress.layer.cornerRadius = 3;
    self.trackProgress.clipsToBounds = YES;
    self.trackProgress.trackTintColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    self.trackProgress.progressTintColor = self.musicGlowColor ?: accent;
    self.trackScrubOverlay.hidden = NO;
    self.trackScrubOverlay.frame = CGRectMake(centerX + 178, mTop + 121, centerW - 196, 28);
    [self.view bringSubviewToFront:self.trackScrubOverlay];

    self.audioBars.hidden = NO;
    self.audioBars.frame = CGRectMake(centerX + 24, mTop + 138, 134, 20);
    [self.view bringSubviewToFront:self.audioBars];

    self.lyricsBtn.hidden = NO;
    self.lyricsBtn.frame = CGRectMake(centerX + 178, mTop + 141, 78, 28);
    self.lyricsBtn.layer.cornerRadius = 8;
    self.lyricsBtn.layer.borderWidth = 0.9;
    UIColor *lyAcc = self.musicGlowColor ?: accent;
    self.lyricsBtn.backgroundColor = self.liveLyricsEnabled ? [lyAcc colorWithAlphaComponent:0.24] : innerGlassBg;
    self.lyricsBtn.layer.borderColor = (self.liveLyricsEnabled ? [lyAcc colorWithAlphaComponent:0.75] : [UIColor colorWithWhite:1.0 alpha:0.16]).CGColor;
    [self.lyricsBtn setImage:TRDDeckVectorIcon(8, 13.0, self.liveLyricsEnabled ? [UIColor whiteColor] : [UIColor colorWithWhite:0.65 alpha:1.0]) forState:UIControlStateNormal];
    self.lyricsBtn.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 5);
    [self.lyricsBtn setTitle:@"LYRICS" forState:UIControlStateNormal];
    [self.lyricsBtn setTitleColor:(self.liveLyricsEnabled ? [UIColor whiteColor] : [UIColor colorWithWhite:0.65 alpha:1.0]) forState:UIControlStateNormal];
    self.lyricsBtn.layer.zPosition = 600;
    [self.view bringSubviewToFront:self.lyricsBtn];

    self.favHeartBtn.hidden = NO;
    self.favHeartBtn.frame = CGRectMake(centerX + 262, mTop + 141, 72, 28);
    self.favHeartBtn.layer.cornerRadius = 8;
    self.favHeartBtn.layer.borderWidth = 1.0;
    self.favHeartBtn.layer.zPosition = 600;
    self.favHeartBtn.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightHeavy];
    [self refreshFavoriteHeartState];
    [self.view bringSubviewToFront:self.favHeartBtn];

    self.lyricsLabel.hidden = !(self.liveLyricsEnabled && self.lyricsLabel.text.length > 0);
    self.lyricsLabel.frame = CGRectMake(centerX + 178, mTop + 111, centerW - 196, 19);
    self.lyricsLabel.textAlignment = NSTextAlignmentLeft;
    self.lyricsLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    self.lyricsLabel.backgroundColor = [UIColor clearColor];
    self.lyricsLabel.layer.borderWidth = 0.0;
    self.lyricsLabel.textColor = [lyAcc colorWithAlphaComponent:0.98];
    [self.view bringSubviewToFront:self.lyricsLabel];
    if(self.musicDeck) [self.view bringSubviewToFront:self.musicDeck];

    self.trackTime.hidden = NO;
    self.trackTime.frame = CGRectMake(centerX + 338, mTop + 144, centerW - 356, 22);
    if(self.musicDeck) [self.view bringSubviewToFront:self.musicDeck];
    self.trackTime.font = [UIFont monospacedDigitSystemFontOfSize:14.0 weight:UIFontWeightSemibold];
    self.trackTime.adjustsFontSizeToFitWidth = YES;
    self.trackTime.minimumScaleFactor = 0.80;
    self.trackTime.textColor = [UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1];
    self.trackTime.textAlignment = NSTextAlignmentRight;

    CGFloat btnH = 46;
    CGFloat btnY = mTop + mH - btnH - 14;
    self.controls.hidden = NO;
    self.controls.frame = CGRectMake(centerX + 18, btnY, 294, btnH);
    CGFloat cw = 284 / 3.0;
    for (int i = 0; i < 3; i++) {
      UIView *b = [self.controls viewWithTag:20 + i];
      b.frame = CGRectMake(i * (cw + 5), 0, cw, btnH);
      b.layer.cornerRadius = 11;
      if (i == 1) {
        b.backgroundColor = [UIColor colorWithRed:.0 green:.74 blue:.42 alpha:1];
        b.layer.borderColor = [UIColor colorWithRed:.25 green:.95 blue:.55 alpha:0.85].CGColor;
      } else {
        b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
      }
      [b viewWithTag:105].frame = CGRectMake((cw - 22)/2, (btnH - 22)/2, 22, 22);
    }

    self.driveEQ.hidden = NO;
    self.driveEQ.frame = CGRectMake(centerX + 320, btnY, centerW - 338, btnH);
    self.driveEQ.layer.cornerRadius = 11;
    self.driveEQ.layer.borderWidth = 0.9;
    self.driveEQ.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    self.driveEQ.backgroundColor = innerGlassBg;
    [self.driveEQ setImage:TRDGlassIcon(18, 20.0, [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
    self.driveEQ.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
    [self.driveEQ setTitle:@"JBL EQ" forState:UIControlStateNormal];
    [self.driveEQ setTitleColor:[UIColor colorWithWhite:0.96 alpha:1.0] forState:UIControlStateNormal];
    self.driveEQ.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightBold];
    if(mHead) mHead.hidden = YES;

    // 3. RIGHT ZONE (100% Symmetric with Left Zone: 224 + 8 + 178 + 8 + 186!)
    self.driveRightCard.hidden = NO;
    self.driveRightCard.frame = CGRectMake(rightX, topY, rightW, colH);
    self.driveRightCard.layer.cornerRadius = 16;
    self.driveRightCard.layer.borderWidth = 0.85;
    self.driveRightCard.layer.borderColor = outerGlassBorder;
    self.driveRightCard.backgroundColor = outerGlassBg;
    TRDApplyGlassRim(self.driveRightCard);

    // Right Card 1: POWERTRAIN & HV • 7E3 (H = 224, exact mirror of hTopPod!)
    UIView *pCard = [self.view viewWithTag:701];
    if (!pCard) {
      pCard = [[UIView alloc] init];
      pCard.tag = 701;

      UILabel *pt = [[UILabel alloc] initWithFrame:CGRectMake(10, 8, rightW - 36, 22)];
      pt.tag = 702;
      pt.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
      pt.adjustsFontSizeToFitWidth = YES;
      pt.minimumScaleFactor = 0.85;
      pt.textColor = [UIColor colorWithRed:0.30 green:.92 blue:1 alpha:1];
      pt.text = @"⚡ POWERTRAIN & HV • 7E3";
      [pCard addSubview:pt];

      UILabel *pb = [[UILabel alloc] initWithFrame:CGRectMake(10, 34, rightW - 36, 74)];
      pb.tag = 703;
      pb.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
      pb.adjustsFontSizeToFitWidth = YES;
      pb.minimumScaleFactor = 0.85;
      pb.textColor = [UIColor whiteColor];
      pb.numberOfLines = 3;
      pb.text = @"HV SOC: 64.5% (ระดับไฟปกติ)\nPACK: 227.4 V • ชาร์จ +12.4 A\n14 BLOCKS (28 NiMH MODULES)";
      [pCard addSubview:pb];
      [self.view addSubview:pCard];
    }
    pCard.backgroundColor = innerGlassBg;
    pCard.layer.cornerRadius = 12;
    pCard.layer.borderWidth = 1.0;
    pCard.layer.borderColor = innerGlassBorder;
    pCard.hidden = NO;
    pCard.frame = CGRectMake(rightX + 10, topY + 8, rightW - 20, 224);
    UILabel *ptLbl = (UILabel *)[pCard viewWithTag:702];
    if (ptLbl) {
      ptLbl.frame = CGRectMake(12, 8, rightW - 104, 22);
      ptLbl.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
      ptLbl.textColor = accent;
      ptLbl.text = @"⚡ POWERTRAIN & HV";
    }
    UILabel *pbLbl = (UILabel *)[pCard viewWithTag:703];
    if (pbLbl) {
      pbLbl.frame = CGRectMake(12, 34, rightW - 92, 100);
      pbLbl.numberOfLines = 4;
      pbLbl.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
    }

    self.blockGraphView.hidden = NO;
    self.blockGraphView.frame = CGRectMake(rightX + 18, topY + 142, rightW - 36, 48);

    UILabel *deltaL = (UILabel *)[self.view viewWithTag:706];
    if (!deltaL) {
      deltaL = [[UILabel alloc] init];
      deltaL.tag = 706;
      deltaL.adjustsFontSizeToFitWidth = YES;
      deltaL.minimumScaleFactor = 0.85;
      deltaL.textColor = [UIColor colorWithRed:.35 green:.98 blue:.55 alpha:1];
      deltaL.text = @"ΔV: -- V • Waiting 2181...";
      [self.view addSubview:deltaL];
    }
    deltaL.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightSemibold];
    deltaL.hidden = NO;
    deltaL.frame = CGRectMake(rightX + 18, topY + 194, rightW - 36, 34);
    deltaL.numberOfLines = 2;

    // Right Card 2: 3 Motor Rows (Y = topY + 240, H = 178, exact mirror of homeAiEcoCard!)
    UIView *mCard = [self.view viewWithTag:707];
    if (!mCard) {
      mCard = [[UIView alloc] init];
      mCard.tag = 707;
      mCard.userInteractionEnabled = YES;
      UITapGestureRecognizer *mTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tractionMotorTapped)];
      [mCard addGestureRecognizer:mTap];

      UILabel *ml = [[UILabel alloc] initWithFrame:CGRectMake(10, 6, rightW - 36, 166)];
      ml.tag = 708;
      ml.font = [UIFont monospacedDigitSystemFontOfSize:15.0 weight:UIFontWeightSemibold];
      ml.userInteractionEnabled = NO;
      ml.adjustsFontSizeToFitWidth = YES;
      ml.minimumScaleFactor = 0.85;
      ml.textColor = [UIColor whiteColor];
      ml.numberOfLines = 6;
      ml.text = @"⚙️ TRACTION MOTOR MG2 (แตะดู)\n     0 RPM  •  --\n⚡ GENERATOR MG1\n     0 RPM  •  --\n🌡️ HV BATTERY TEMP\n     -- °C  •  ICE: 0 RPM";
      [mCard addSubview:ml];
      [self.view addSubview:mCard];
    }
    mCard.backgroundColor = innerGlassBg;
    mCard.layer.cornerRadius = 12;
    mCard.layer.borderWidth = 1.0;
    mCard.layer.borderColor = innerGlassBorder;
    mCard.hidden = NO;
    mCard.frame = CGRectMake(rightX + 10, topY + 240, rightW - 20, 178);
    UILabel *mlLbl = (UILabel *)[mCard viewWithTag:708];
    if (mlLbl) {
      mlLbl.frame = CGRectMake(12, 8, rightW - 40, 162);
      // Setting font again would flatten the mixed-size RPM attributed text.
      mlLbl.adjustsFontSizeToFitWidth = YES;
      mlLbl.minimumScaleFactor = 0.95;
    }

    // Right Card 3: GPS Trip Computer & Range (Y = topY + 426, H = 186, exact mirror of homeThermalsCard!)
    UIView *tCard = [self.view viewWithTag:711];
    if (!tCard) {
      tCard = [[UIView alloc] init];
      tCard.tag = 711;
      tCard.userInteractionEnabled = YES;

      NSArray *htNames = @[@"TRIP A", @"TRIP B", @"TRIP C"];
      CGFloat hTabW = (rightW - 20 - 20 - 10) / 3.0;
      for (int i = 0; i < 3; i++) {
        UIButton *htb = [UIButton buttonWithType:UIButtonTypeCustom];
        htb.tag = 740 + i;
        htb.frame = CGRectMake(10 + i * (hTabW + 5), 8, hTabW, 26);
        [htb setTitle:htNames[i] forState:UIControlStateNormal];
        htb.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
        htb.layer.cornerRadius = 8;
        htb.layer.borderWidth = 1.0;
        [htb addTarget:self action:@selector(homeTripSlotTapped:) forControlEvents:UIControlEventTouchUpInside];
        [tCard addSubview:htb];
      }

      UILabel *tb = [[UILabel alloc] initWithFrame:CGRectMake(10, 38, rightW - 36, 142)];
      tb.tag = 713;
      tb.adjustsFontSizeToFitWidth = YES;
      tb.minimumScaleFactor = 0.82;
      tb.textColor = [UIColor whiteColor];
      tb.numberOfLines = 6;
      tb.userInteractionEnabled = YES;
      [tb addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(resetTripMenu)]];
      [tCard addSubview:tb];
      [self.view addSubview:tCard];
    }
    tCard.backgroundColor = innerGlassBg;
    tCard.layer.cornerRadius = 12;
    tCard.layer.borderWidth = 1.0;
    tCard.layer.borderColor = [accent colorWithAlphaComponent:0.32].CGColor;
    tCard.hidden = NO;
    tCard.frame = CGRectMake(rightX + 10, topY + 426, rightW - 20, 186);
    UILabel *tbLbl = (UILabel *)[tCard viewWithTag:713];
    if (tbLbl) {
      tbLbl.frame = CGRectMake(10, 38, rightW - 36, 142);
      tbLbl.numberOfLines = 6;
      tbLbl.font = [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightSemibold];
      tbLbl.adjustsFontSizeToFitWidth = YES;
      tbLbl.minimumScaleFactor = 0.85;
    }
    [self refreshDriveTripDisplay];

    // Bottom Navigation Bar (2026 Luxury Smoked Glass Dock + Liquid Glass Icons for all 7 menus)
    self.navigation.hidden = self.focused;
    self.navigation.frame = CGRectMake(0, fullH - 78, w, 78);
    self.navigation.backgroundColor = [UIColor colorWithRed:0.035 green:0.045 blue:0.065 alpha:0.98];
    self.navigation.layer.borderWidth = 0.85;
    self.navigation.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    NSInteger homeDockKinds[7] = { 19, 27, 20, 21, 28, 25, 15 };
    NSArray *homeDockTints = @[
      [UIColor colorWithRed:0.30 green:0.90 blue:1.0 alpha:1.0],
      [UIColor colorWithRed:0.42 green:0.68 blue:1.0 alpha:1.0],
      [UIColor colorWithRed:0.28 green:0.95 blue:0.65 alpha:1.0],
      [UIColor colorWithRed:1.0 green:0.36 blue:0.40 alpha:1.0],
      [UIColor colorWithRed:0.72 green:0.52 blue:1.0 alpha:1.0],
      [UIColor colorWithRed:0.32 green:0.88 blue:1.0 alpha:1.0],
      [UIColor colorWithWhite:0.86 alpha:1.0]
    ];
    CGFloat nw = (w - 24) / self.navButtons.count;
    for (int i = 0; i < self.navButtons.count; i++) {
      UIButton *b = self.navButtons[i];
      BOOL active = (i == 0);
      b.clipsToBounds = YES;
      b.layer.cornerRadius = 12;
      b.layer.borderWidth = active ? 0.85 : 0.0;
      b.layer.borderColor = active ? [UIColor colorWithWhite:1.0 alpha:0.14].CGColor : [UIColor clearColor].CGColor;
      b.frame = CGRectMake(12 + i * nw, 9, nw - 4, 60);
      b.backgroundColor = active ? [UIColor colorWithWhite:1.0 alpha:0.075] : [UIColor clearColor];
      [b viewWithTag:201].hidden = YES;
      UIImageView *gIcon = (UIImageView *)[b viewWithTag:204];
      if (!gIcon) {
        gIcon = [[UIImageView alloc] init];
        gIcon.tag = 204;
        gIcon.contentMode = UIViewContentModeScaleAspectFit;
        gIcon.userInteractionEnabled = NO;
        [b addSubview:gIcon];
      }
      gIcon.hidden = NO;
      gIcon.image = TRDGlassIcon(homeDockKinds[i % 7], 30.0, homeDockTints[i % 7]);
      gIcon.frame = CGRectMake(10, 15, 30, 30);
      UILabel *t = (UILabel *)[b viewWithTag:202];
      t.font = [UIFont systemFontOfSize:13.0 weight:(active ? UIFontWeightBold : UIFontWeightSemibold)];
      t.adjustsFontSizeToFitWidth = YES;
      t.minimumScaleFactor = 0.78;
      t.textAlignment = NSTextAlignmentLeft;
      t.frame = CGRectMake(46, 16, MAX(40, b.bounds.size.width - 52), 28);
      t.textColor = active ? [UIColor whiteColor] : [UIColor colorWithWhite:0.86 alpha:1];
      [b viewWithTag:203].backgroundColor = homeDockTints[i % 7];
      [b viewWithTag:203].hidden = !active;
      [b viewWithTag:203].frame = CGRectMake(18, 56, b.bounds.size.width - 36, 2.5);
    }

    // Bring subviews to front for Home Dashboard
    [self.view bringSubviewToFront:self.driveLeftCard];
    [self.view bringSubviewToFront:self.driveRightCard];
    if (hTopPod) [self.view bringSubviewToFront:hTopPod];
    if (hCenterTopCard) [self.view bringSubviewToFront:hCenterTopCard];
    [self.view bringSubviewToFront:self.heading];
    [self.view bringSubviewToFront:self.owner];
    [self.view bringSubviewToFront:self.topClockLabel];
    [self.view bringSubviewToFront:self.obdStatusPill];
    [self.view bringSubviewToFront:self.dayNightPill];
    [self.view bringSubviewToFront:self.thaiVoicePill];
    if (connPillH) [self.view bringSubviewToFront:connPillH];
    [self.view bringSubviewToFront:self.voicePill];
    [self.view bringSubviewToFront:self.settingsPill];
    [self.view bringSubviewToFront:self.helpPill];
    [self.view bringSubviewToFront:self.readyPill];
    [self.view bringSubviewToFront:self.homeSpeedoDial];
    for (UIButton *b in self.gearButtons) [self.view bringSubviewToFront:b];
    [self.view bringSubviewToFront:self.hybridEcoBar];
    for (UIButton *b in self.driveModePills) [self.view bringSubviewToFront:b];
    [self.view bringSubviewToFront:self.homeAiEcoCard];
    [self.view bringSubviewToFront:self.homeThermalsCard];
    [self.view bringSubviewToFront:self.energyFlowLabel];
    [self.view bringSubviewToFront:self.frontMotorBox];
    [self.view bringSubviewToFront:self.rearBatteryBox];
    [self.view bringSubviewToFront:self.drive3DGrid];
    [self.view bringSubviewToFront:self.carImage];
    [self.view bringSubviewToFront:self.homeCarLightBeams];
    [self.view bringSubviewToFront:self.doorDiagramView];
    [self.view bringSubviewToFront:self.flowBeamLine];
    [self.view bringSubviewToFront:self.compassLabel];
    [self.view bringSubviewToFront:self.carStatus];
    [self.view bringSubviewToFront:self.nowPanel];
    [self.view bringSubviewToFront:self.artwork];
    [self.view bringSubviewToFront:self.artPlaceholder];
    [self.view bringSubviewToFront:self.song];
    [self.view bringSubviewToFront:self.artist];
    [self.view bringSubviewToFront:self.trackProgress];
    [self.view bringSubviewToFront:self.trackTime];
    [self.view bringSubviewToFront:self.controls];
    [self.view bringSubviewToFront:self.driveEQ];
    [self.view bringSubviewToFront:self.radioButton];
    [self.view bringSubviewToFront:self.searchMusicBtn];
    if (pCard) [self.view bringSubviewToFront:pCard];
    [self.view bringSubviewToFront:self.blockGraphView];
    if (deltaL) [self.view bringSubviewToFront:deltaL];
    if (mCard) [self.view bringSubviewToFront:mCard];
    if (tCard) [self.view bringSubviewToFront:tCard];
    [self.view bringSubviewToFront:self.navigation];
    [self refreshLiveOBDDashboard];
  }

  // Always keep floating 5-Door alert, Clear Cache & RHD mic buttons at the absolute topmost UIKit hit-test layer!
  if (self.doorDiagramView && !self.doorDiagramView.hidden) {
    [self.view bringSubviewToFront:self.doorDiagramView];
  }
  if (self.cachePill && !self.cachePill.hidden) {
    [self.view bringSubviewToFront:self.cachePill];
  }
  if (self.voicePill && !self.voicePill.hidden) {
    [self.view bringSubviewToFront:self.voicePill];
  }

  if (self.tripSummaryCard) {
    self.tripSummaryCard.frame = self.view.bounds;
    [self.view bringSubviewToFront:self.tripSummaryCard];
  }

    if (self.obdAlertBanner) {
      CGFloat bw = MIN(380, self.view.bounds.size.width - 40);
      self.obdAlertBanner.frame = CGRectMake((self.view.bounds.size.width - bw) * 0.5, 14, bw, 34);
      [self.view bringSubviewToFront:self.obdAlertBanner];
    }

    UILabel *parkedStrip = (UILabel *)[self.view viewWithTag:9702];
    if (parkedStrip) {
      if (self.driveMode || self.focused) {
        parkedStrip.hidden = YES;
      } else {
        CGFloat pw = MIN(760.0, w - 36.0);
        parkedStrip.frame = CGRectMake((w - pw) * 0.5, fullH - 78.0 - 25.0, pw, 22.0);
        [self.view bringSubviewToFront:parkedStrip];
      }
    }

    UIButton *smartWarnPill = (UIButton *)[self.view viewWithTag:9701];
    if (smartWarnPill) {
      CGFloat ww = MIN(560.0, w - 40.0);
      smartWarnPill.frame = CGRectMake((w - ww) * 0.5, 48.0, ww, 36.0);
      [self.view bringSubviewToFront:smartWarnPill];
    }

  if (self.welcome) {
    self.welcome.frame = self.view.bounds;
    [self.view bringSubviewToFront:self.welcome];
  }

  if (self.settingsSheet) {
    self.settingsSheet.frame = self.view.bounds;
    [self.view bringSubviewToFront:self.settingsSheet];
  }

  if (self.featureExplanationBanner) {
    self.featureExplanationBanner.frame = self.view.bounds;
    [self.view bringSubviewToFront:self.featureExplanationBanner];
  }
}

-(void)update{
  gTRDUpdateTicks++;
  if(self.displayMode==0 && (gTRDUpdateTicks % 30 == 1)){
    static NSInteger sLastAutoBrightHour=-1;
    NSInteger curHr=[[NSCalendar currentCalendar]component:NSCalendarUnitHour fromDate:[NSDate date]];
    if(curHr!=sLastAutoBrightHour){
      sLastAutoBrightHour=curHr;
      [self applyDisplaySchedule];
    }
  }
  if(self.featureExplanationBanner && gTRDFeatureBannerShownAt>0 && ([NSProcessInfo processInfo].systemUptime-gTRDFeatureBannerShownAt)>9.0)[self hideFeatureExplanation];
  if([UIApplication sharedApplication].applicationState==UIApplicationStateActive){
    while([UIApplication sharedApplication].isIgnoringInteractionEvents)[[UIApplication sharedApplication] endIgnoringInteractionEvents];
    self.view.userInteractionEnabled=YES;
  }

  if(self.driveClockCard && !self.driveClockCard.hidden){
    UILabel *cBig=(UILabel *)[self.driveClockCard viewWithTag:801];
    NSString *dc=self.clockFormat?[self.clockFormat stringFromDate:[NSDate date]]:nil;
    if(cBig && dc && ![cBig.text isEqualToString:dc])cBig.text=dc;
  }
  if(self.topClockLabel && !self.topClockLabel.hidden){
    NSString *tc = [self.clockFormat stringFromDate:[NSDate date]];
    if(![self.topClockLabel.text isEqualToString:tc]) self.topClockLabel.text = tc;
  }
  [self updateBlackoutDisplay];
  if(self.obdStatusPill && !self.obdStatusPill.hidden){
    TRDOBDClient *obd = [TRDOBDClient sharedClient];
    BOOL live = obd.isConnected;
    NSString *obdTitle = live ? @"OBD2 LIVE" : @"OBD2 SCAN";
    UIColor *obdTint = live ? [UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] : [UIColor colorWithRed:1.0 green:0.78 blue:0.30 alpha:1.0];
    if(![self.obdStatusPill.currentTitle isEqualToString:obdTitle]){
      [self.obdStatusPill setImage:TRDGlassIcon(26, 20.0, obdTint) forState:UIControlStateNormal];
      self.obdStatusPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
      [self.obdStatusPill setTitle:obdTitle forState:UIControlStateNormal];
      [self.obdStatusPill setTitleColor:obdTint forState:UIControlStateNormal];
      self.obdStatusPill.backgroundColor = live
        ? [UIColor colorWithRed:0.04 green:0.22 blue:0.12 alpha:0.95]
        : [UIColor colorWithRed:0.14 green:0.09 blue:0.04 alpha:0.95];
      self.obdStatusPill.layer.borderColor = (live
        ? [UIColor colorWithRed:0.20 green:0.92 blue:0.50 alpha:0.8]
        : [UIColor colorWithRed:0.95 green:0.65 blue:0.20 alpha:0.6]).CGColor;
    }
  }
  if(self.dayNightPill && !self.dayNightPill.hidden){
    NSString *dnTitle = (self.nightMode ? @"NIGHT" : @"DAY");
    if(![self.dayNightPill.currentTitle isEqualToString:dnTitle]){
      UIColor *dnT = self.nightMode ? [UIColor colorWithRed:0.55 green:0.82 blue:1.0 alpha:1.0] : [UIColor colorWithRed:1.0 green:0.80 blue:0.28 alpha:1.0];
      [self.dayNightPill setImage:TRDGlassIcon(self.nightMode ? 13 : 12, 19.0, dnT) forState:UIControlStateNormal];
      self.dayNightPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 5);
      [self.dayNightPill setTitle:dnTitle forState:UIControlStateNormal];
    }
  }
  [self updateDrive12VPill];

 NSDate *now=[NSDate date];
 NSString *newClock=[self.clockFormat stringFromDate:now];
 if(![self.clock.text isEqualToString:newClock]){
  self.clock.text=newClock;
  self.date.text=[self.dateFormat stringFromDate:now];
 }
 UIDeviceBatteryState currentPower=[UIDevice currentDevice].batteryState;
 BOOL curPowered=(currentPower==UIDeviceBatteryStateCharging||currentPower==UIDeviceBatteryStateFull);
 static UIDeviceBatteryState previousPower=UIDeviceBatteryStateUnknown;
 if(previousPower!=UIDeviceBatteryStateUnknown && previousPower!=currentPower){
  BOOL prevPowered=(previousPower==UIDeviceBatteryStateCharging||previousPower==UIDeviceBatteryStateFull);
  if(prevPowered != curPowered){
   [self batteryStateChanged:nil];
  }
 }
 previousPower=currentPower;
 if(self.carplayMode){
  if(![self.carplayClock.text isEqualToString:self.clock.text])self.carplayClock.text=self.clock.text;
  if(!self.carplayGridMode&&(self.ticks%2==0))[self updateMapCar];
  if(!self.carplayGridMode&&self.carplayTelemetryWidget){
   NSString *speedVal=(self.gpsLive&&self.speed.text.length&&![self.speed.text isEqualToString:@"--"])?self.speed.text:@"--";
   NSString *speedUnit=self.gpsLive?@"km/h  •  GPS LIVE":@"km/h  •  WAITING FOR GPS";
   BOOL courseKnown=self.gpsLive&&self.fix.course>=0&&self.fix.course<360&&self.fix.speed>=1.4&&self.fix.horizontalAccuracy<=25&&fabs([self.fix.timestamp timeIntervalSinceNow])<5;
   NSString *compass=courseKnown?[NSString stringWithFormat:@"COURSE  %.0f°",self.fix.course]:@"COURSE  --";
   NSString *cTrip=[NSString stringWithFormat:@"TRIP  %.1f km",self.trip.meters/1000.0];
   if(![self.carplayTelemetryWidget.speedLabel.text isEqualToString:speedVal])self.carplayTelemetryWidget.speedLabel.text=speedVal;
   if(![self.carplayTelemetryWidget.speedUnitLabel.text isEqualToString:speedUnit])self.carplayTelemetryWidget.speedUnitLabel.text=speedUnit;
   if(![self.carplayTelemetryWidget.compassLabel.text isEqualToString:compass])self.carplayTelemetryWidget.compassLabel.text=compass;
   if(![self.carplayTelemetryWidget.tripMetricsLabel.text isEqualToString:cTrip])self.carplayTelemetryWidget.tripMetricsLabel.text=cTrip;
  }
  if(!self.carplayGridMode&&self.carplayMediaWidget){
   NSString *cpTitle=self.song.text.length?self.song.text:@"Choose your music";
   NSString *cpArtist=self.artist.text.length?self.artist.text:@"Tap here to choose music / Radio / YouTube";
   NSString *cpBadge=[NSString stringWithFormat:@"%@ ▾",self.sourceBadge.text.length?self.sourceBadge.text:@"MUSIC"];
   if(![self.carplayMediaWidget.titleLabel.text isEqualToString:cpTitle])self.carplayMediaWidget.titleLabel.text=cpTitle;
   if(![self.carplayMediaWidget.artistLabel.text isEqualToString:cpArtist])self.carplayMediaWidget.artistLabel.text=cpArtist;
   if(![self.carplayMediaWidget.sourceBadge.text isEqualToString:cpBadge])self.carplayMediaWidget.sourceBadge.text=cpBadge;
   if(self.carplayMediaWidget.artworkView.image!=self.artwork.image){
    self.carplayMediaWidget.artworkView.image=self.artwork.image;
    self.carplayMediaWidget.backdropArtView.image=self.artwork.image;
   }
   self.carplayMediaWidget.artPlaceholder.hidden=(self.artwork.image!=nil);
   self.carplayMediaWidget.progressBar.progress=self.trackProgress.progress;
   if(![self.carplayMediaWidget.timeCurLabel.text isEqualToString:self.trackTime.text])self.carplayMediaWidget.timeCurLabel.text=self.trackTime.text;
  }
 }
 self.ticks++;if(self.ticks%3==0 && !self.isReverseActive && !self.voiceListening && [UIApplication sharedApplication].applicationState==UIApplicationStateActive)[[TRDFrontGestureEngine sharedEngine] ensureRunning];if(self.ticks%60==1)[self applyDisplaySchedule];if(self.ticks%30==0)[self saveTrip];[self refreshSpeed];if(!self.mapMode && !self.focused)[self refreshTrackProgress];if(self.mapMode&&!self.carplayMode)[self updateMapCar];
 NSUInteger netStride = (self.carplayMode || self.mapMode) ? 15 : 5;
 if(self.ticks%netStride==1){
  float level=[UIDevice currentDevice].batteryLevel;UIDeviceBatteryState power=currentPower;NSString *battery=level<0?@"—":[NSString stringWithFormat:@"%.0f%%",level*100];BOOL bt=[self.bluetooth respondsToSelector:@selector(enabled)]?[self.bluetooth enabled]:NO;
  NSString *weatherStr=self.currentTemperature>0?[NSString stringWithFormat:@" • %.0f°C%@",self.currentTemperature,self.rainDetected?@" 🌧️":@" ☀️"]:@"";
  static dispatch_queue_t sWifiQueryQ=nil;
  static dispatch_once_t wifiQOnce;
  dispatch_once(&wifiQOnce,^{sWifiQueryQ=dispatch_queue_create("com.codex.cardash.wifiq",DISPATCH_QUEUE_SERIAL);});
  __weak Dashboard *weakWifiSelf=self;
  dispatch_async(sWifiQueryQ,^{
   NSDictionary *net=CFBridgingRelease(CNCopyCurrentNetworkInfo(CFSTR("en0")));
   NSString *ssid=[net[@"SSID"] isKindOfClass:[NSString class]]?net[@"SSID"]:nil;
   dispatch_async(dispatch_get_main_queue(),^{
    Dashboard *d=weakWifiSelf;
    if(!d)return;
    NSString *newNet=[NSString stringWithFormat:@"%@ • BT %@ • %@%@%@",ssid?:@"No Wi-Fi",bt?@"ON":@"OFF",battery,(power==UIDeviceBatteryStateCharging||power==UIDeviceBatteryStateFull)?@" +":@"",weatherStr];
    if(![d.network.text isEqualToString:newNet])d.network.text=newNet;
    d.statusWiFi=ssid?:@"NO NETWORK";
    if(d.carplayMode){
     NSString *cBat=[NSString stringWithFormat:@"⚡ %@",battery];if(![d.carplayBattery.text isEqualToString:cBat])d.carplayBattery.text=cBat;
     if(![d.carplayWifi.text isEqualToString:d.statusWiFi])d.carplayWifi.text=d.statusWiFi;
    }
   });
  });
  self.statusPower=level<0?@"UNKNOWN":[NSString stringWithFormat:@"%@ %.0f%%",(power==UIDeviceBatteryStateCharging)?@"CHG":(power==UIDeviceBatteryStateFull)?@"FULL":@"BAT",level*100];
  if(!self.carplayMode && !self.mapMode && !self.focused){
   [self refreshCarStatus];
   [self refreshAudioRoute];
   [self refreshStatusStrip];
  }
  [self refreshNowPlaying];
  [self checkBatteryHealthGuard];
 }
 [self applyMotionPolicy];[self refreshTrip];
 if(self.mapMode || self.carplayMode){
  self.lastMapVisibleAt=[NSProcessInfo processInfo].systemUptime;
 }else if(self.mapWebView && self.lastMapVisibleAt>0 && ([NSProcessInfo processInfo].systemUptime-self.lastMapVisibleAt)>=20.0){
  self.lastMapVisibleAt=0;
  [self teardownMapWebView];
  [[NSURLCache sharedURLCache] removeAllCachedResponses];
  [[TRDOBDClient sharedClient] obdLog:@"MEM reclaimed idle mapWebView after 20s"];
 }
 if(self.ticks % 15 == 7){
  double ramMB = TRDCurrentRAMMegabytes();
  if(ramMB >= 95.0){
   [[NSURLCache sharedURLCache] removeAllCachedResponses];
   if(!self.mapMode && !self.carplayMode && self.mapWebView){[self teardownMapWebView];}
   if(self.carplayMode && self.carplayGridMode){[self releaseArtwork];}
   size_t (*relief)(void *, size_t)=(size_t (*)(void *, size_t))dlsym(RTLD_DEFAULT,"malloc_zone_pressure_relief");
   if(relief)relief(NULL,0);
   [[TRDOBDClient sharedClient] obdLog:@"RAM_GUARD auto-purged at %.1f MB", ramMB];
  }
 }
 if(!self.carplayMode && !self.mapMode && !self.focused){
  [self refreshDriveTripDisplay];[self refreshMini];[self refreshBrakeStatus];
 }
 [self refreshLiveOBDDashboard];
 {
  TRDOBDClient *hObd=[TRDOBDClient sharedClient];
  double gpsKmh=(self.fix && self.fix.speed>=0)?(self.fix.speed*3.6):0.0;
  double hSpd=(hObd.isConnected && hObd.obdInitialized)?MAX(0.0,hObd.currentSpeedKmh):gpsKmh;
  {
   NSTimeInterval tickNow = [[NSDate date] timeIntervalSince1970];
   BOOL obdLive = (hObd.isConnected && hObd.obdInitialized);
   if(!self.carSessionConfirmed && (obdLive || hSpd >= 2.5 || (self.trip && self.trip.meters >= 15.0))){
    self.carSessionConfirmed = YES;
    NSTimeInterval cand = (self.powerOnCandidateTs > 0 && (tickNow - self.powerOnCandidateTs) >= 0 && (tickNow - self.powerOnCandidateTs) <= 1200.0)
     ? self.powerOnCandidateTs : tickNow;
    self.carSessionStartTs = cand;
    self.lastCarClockTickTs = tickNow;
    if(self.trip && (tickNow - cand) > self.trip.seconds){
     self.trip.seconds = (tickNow - cand);
    }
    NSUserDefaults *cud = [NSUserDefaults standardUserDefaults];
    [cud setDouble:self.carSessionStartTs forKey:@"TRDCarSessionStartTs"];
    [cud setBool:YES forKey:@"TRDCarSessionConfirmed"];
   } else if(self.carSessionConfirmed && self.trip && !self.trip.manuallyPaused && (self.isCarSessionActive || obdLive || hSpd >= 2.0)){
    if(self.lastCarClockTickTs > 0){
     double dtClock = tickNow - self.lastCarClockTickTs;
     if(dtClock > 0 && dtClock <= 7200.0){
      self.trip.seconds += dtClock;
     }
    }
    self.lastCarClockTickTs = tickNow;
    if(self.ticks % 10 == 0){
     [[NSUserDefaults standardUserDefaults] setDouble:tickNow forKey:@"TRDLastActiveTimestamp"];
    }
   } else {
    self.lastCarClockTickTs = 0;
   }
  }
  [hObd evaluateAutoDoorLockForSpeed:(CGFloat)MAX(hSpd, gpsKmh)];
  [self evaluateSpeedSensitiveVolume:(CGFloat)MAX(hSpd, gpsKmh) obdLive:(hObd.isConnected && hObd.obdInitialized)];
  NSString *hGear=hObd.currentGear.length?hObd.currentGear:(hSpd>=1.0?@"D":@"P");
  double hSoc=(hObd.hybridBatterySOC>0.5)?hObd.hybridBatterySOC:72.0;
  double hEct=(hObd.coolantTempC>1.0)?hObd.coolantTempC:86.0;
  double hAux=(hObd.auxBatteryVoltage>5.0)?hObd.auxBatteryVoltage:13.8;
  double hKmL=[self effectiveFuelKmPerL];
  double hTripKm=self.trip?(self.trip.meters/1000.0):0.0;
  double hPrice=(hObd.fuelPricePerLiter>5.0)?hObd.fuelPricePerLiter:38.14;
  double hFuelL=(hObd.hasLiveMAFFuel && hObd.tripFuelUsedLiters>0.005)?hObd.tripFuelUsedLiters:(hKmL>1.0?(hTripKm/hKmL):0.0);
  double hCost=hFuelL*hPrice;
  NSString *hMode=(hObd.engineRPM>350)?((hSpd>80.0)?@"HYBRID POWER":@"ENGINE DRIVE"):((hObd.hvPackCurrent<-2.0)?@"REGEN CHARGE":@"EV ELECTRIC");
  NSString *hNavArrow=@"↑";
  NSString *hNavDist=self.gpsStatus.text.length?self.gpsStatus.text:@"GPS LIVE";
  NSString *hNavSub=@"AUTO SYNC • PRIUS TRD";
  NSString *hNavStreet=@"พร้อมขับขี่ • ซิงก์พิกัดสดจาก iPad";
  BOOL mapNavLive=NO;
  if((self.mapMode || self.carplayMode || self.driveMode) && self.mapWebView && self.mapWebView.request && !self.mapWebView.loading && (self.ticks%2==0)){
   NSString *navJS=@"(function(){if(window.navActive){var st=(window.navSteps&&window.navSteps[window.currentStepIdx])||{};var m=st.maneuver||{};var mod=(m.modifier||m.type||'straight').toLowerCase();var d=(document.getElementById('nav-dist-next')||{}).innerText||'';var s=(document.getElementById('nav-street')||{}).innerText||'';var dt=(document.getElementById('dest-title')||{}).innerText||'';var sm=(document.getElementById('nav-summary')||{}).innerText||'';return '1|'+mod+'|'+d+'|'+s+'|'+dt+'|'+sm;}return '0|||||';})()";
   NSString *res=[self.mapWebView stringByEvaluatingJavaScriptFromString:navJS];
   NSArray *parts=[res componentsSeparatedByString:@"|"];
   if(parts.count>=6 && [parts[0] isEqualToString:@"1"]){
    mapNavLive=YES;
    NSString *mod=parts[1];
    if([mod containsString:@"uturn"])hNavArrow=@"⤵";
    else if([mod containsString:@"slight left"])hNavArrow=@"↖";
    else if([mod containsString:@"slight right"])hNavArrow=@"↗";
    else if([mod containsString:@"left"])hNavArrow=@"↰";
    else if([mod containsString:@"right"])hNavArrow=@"↱";
    else if([mod containsString:@"arrive"])hNavArrow=@"🏁";
    else hNavArrow=@"↑";
    if([parts[2] length]>0)hNavDist=parts[2];
    NSString *destTitle=parts[4];
    NSString *sumTxt=parts[5];
    if(destTitle.length>0)hNavSub=[NSString stringWithFormat:@"🏁 %@",destTitle];
    else if(sumTxt.length>0)hNavSub=sumTxt;
    if([parts[3] length]>0)hNavStreet=parts[3];
    else if(sumTxt.length>0)hNavStreet=sumTxt;
   }
  }
  if(!mapNavLive && self.fix && self.fix.course>=0 && self.fix.course<360){
   static NSString *const dirs[8]={@"N",@"NE",@"E",@"SE",@"S",@"SW",@"W",@"NW"};
   NSInteger dIdx=((NSInteger)floor((self.fix.course+22.5)/45.0))%8;
   hNavSub=[NSString stringWithFormat:@"COMPASS %@ %.0f°",dirs[dIdx],self.fix.course];
  }
  NSString *hTrip=[NSString stringWithFormat:@"TRIP %.1f KM", hTripKm];
  NSString *hWeather=self.currentTemperature>0?[NSString stringWithFormat:@"%.0f°C%@",self.currentTemperature,self.rainDetected?@" 🌧️":@" ☀️"]:@"";
  double hRangeKm=[self estimatedRangeKmForFuelLiters:hObd.fuelRemainingLiters];
  NSString *hFanStr=(hObd.activeHVFanCommanded>0)?[NSString stringWithFormat:@"L%ld",(long)hObd.activeHVFanCommanded]:@"AUTO";
  double totalOdoKm=[[NSUserDefaults standardUserDefaults] doubleForKey:@"TRDTotalOdometer"];
  double curLat=self.fix?self.fix.coordinate.latitude:[[NSUserDefaults standardUserDefaults] doubleForKey:@"TRDLastKnownLat"];
  double curLon=self.fix?self.fix.coordinate.longitude:[[NSUserDefaults standardUserDefaults] doubleForKey:@"TRDLastKnownLon"];
  double deltaV=(hObd.hvBlockMaxV>0 && hObd.hvBlockMinV>0)?MAX(0.0,hObd.hvBlockMaxV-hObd.hvBlockMinV):0.0;
  [UIDevice currentDevice].batteryMonitoringEnabled=YES;
  float rawBatLvl=[UIDevice currentDevice].batteryLevel;
  NSInteger ipadBatPct=(rawBatLvl>=0.0f)?(NSInteger)llround(rawBatLvl*100.0):0;
  UIDeviceBatteryState ipadBst=[UIDevice currentDevice].batteryState;
  NSString *ipadBatState=(ipadBst==UIDeviceBatteryStateCharging)?@"ชาร์จไฟ ⚡":((ipadBst==UIDeviceBatteryStateFull)?@"เต็ม 100% ⚡":@"แบตในตัว");
  double ipadTempC = TRDCurrentIPadBatteryTempC();

  // Mini Turn-by-Turn Navigation Pill in Drive Mode (only visible when actively navigating!)
  UIButton *drvNavPill = (UIButton *)[self.view viewWithTag:9810];
  if (self.driveMode && mapNavLive) {
   if (!drvNavPill) {
    drvNavPill = [UIButton buttonWithType:UIButtonTypeCustom];
    drvNavPill.tag = 9810;
    drvNavPill.layer.cornerRadius = 12.0;
    drvNavPill.layer.borderWidth = 1.1;
    drvNavPill.layer.zPosition = 9400;
    drvNavPill.backgroundColor = [UIColor colorWithRed:0.05 green:0.09 blue:0.15 alpha:0.94];
    drvNavPill.layer.borderColor = [UIColor colorWithRed:0.25 green:0.90 blue:1.0 alpha:0.65].CGColor;
    drvNavPill.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightHeavy];
    drvNavPill.titleLabel.adjustsFontSizeToFitWidth = YES;
    drvNavPill.titleLabel.minimumScaleFactor = 0.78;
    drvNavPill.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
    [drvNavPill setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [drvNavPill addTarget:self action:@selector(openCarPlay) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:drvNavPill];
   }
   CGFloat npW = MIN(410.0, self.view.bounds.size.width - 560.0);
   if (npW < 280.0) npW = 340.0;
   drvNavPill.frame = CGRectMake((self.view.bounds.size.width - npW) * 0.5, 50.0, npW, 34.0);
   NSString *miniNavTxt = [NSString stringWithFormat:@"%@ %@  •  %@", hNavArrow, hNavDist, hNavStreet];
   if (![drvNavPill.currentTitle isEqualToString:miniNavTxt]) {
    [drvNavPill setTitle:miniNavTxt forState:UIControlStateNormal];
   }
   drvNavPill.hidden = NO;
   [self.view bringSubviewToFront:drvNavPill];
  } else if (drvNavPill && !drvNavPill.hidden) {
   drvNavPill.hidden = YES;
  }

  // Smart Auto-Warning Pill (Hidden during normal conditions; 1-Tap Action on warning)
  UIButton *smartWarn = (UIButton *)[self.view viewWithTag:9701];
  if (!smartWarn) {
   smartWarn = [UIButton buttonWithType:UIButtonTypeCustom];
   smartWarn.tag = 9701;
   smartWarn.hidden = YES;
   smartWarn.layer.cornerRadius = 18.0;
   smartWarn.layer.borderWidth = 1.3;
   smartWarn.layer.zPosition = 9600;
   smartWarn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
   smartWarn.titleLabel.adjustsFontSizeToFitWidth = YES;
   smartWarn.titleLabel.minimumScaleFactor = 0.78;
   smartWarn.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
   [smartWarn addTarget:self action:@selector(smartWarnPillTapped:) forControlEvents:UIControlEventTouchUpInside];
   [self.view addSubview:smartWarn];
  }
  NSString *warnTxt = nil;
  NSInteger warnKind = 0;
  BOOL isRedWarn = NO;
  if (hObd.isConnected && hObd.hvBatteryTempC >= 42.0) {
   warnKind = 1;
   isRedWarn = (hObd.hvBatteryTempC >= 45.0);
   if (hObd.activeHVFanCommanded >= 6) {
    warnTxt = [NSString stringWithFormat:@"🔥 แบตไฮบริดร้อน %.1f°C • พัดลมเร่งระดับ 6 เต็มกำลังแล้ว", hObd.hvBatteryTempC];
   } else {
    warnTxt = [NSString stringWithFormat:@"🔥 แบตไฮบริดร้อน %.1f°C • แตะเร่งพัดลมแบตระดับ 6 ทันที", hObd.hvBatteryTempC];
   }
  } else if (hObd.isConnected && hObd.coolantTempC >= 96.0) {
   warnKind = 2;
   isRedWarn = (hObd.coolantTempC >= 100.0);
   warnTxt = [NSString stringWithFormat:@"🌡️ น้ำหล่อเย็นเครื่องสูง %.0f°C • โปรดสังเกตความร้อนเครื่องยนต์", hObd.coolantTempC];
  } else if (hObd.isConnected && hObd.auxBatteryVoltage >= 8.0 && hObd.auxBatteryVoltage < 11.7) {
   warnKind = 3;
   isRedWarn = (hObd.auxBatteryVoltage < 11.3);
   warnTxt = [NSString stringWithFormat:@"⚠️ แบต 12V แรงดันต่ำ (%.1fV) • แตะตรวจเช็กระบบไฟชาร์จ", hObd.auxBatteryVoltage];
  } else if (ipadTempC >= 45.0) {
   warnKind = 4;
   isRedWarn = (ipadTempC >= 48.0);
   if ([UIScreen mainScreen].brightness > 0.65f) {
    [UIScreen mainScreen].brightness = 0.65f;
   }
   warnTxt = [NSString stringWithFormat:@"☀️ จอ iPad ร้อน %.1f°C • ลดแสงจอถนอมแบตอัตโนมัติ (แตะสลับโหมดมืด)", ipadTempC];
  } else if (self.driveMode && MAX(hSpd, gpsKmh) >= 120.0) {
   warnKind = 5;
   isRedWarn = (MAX(hSpd, gpsKmh) >= 130.0);
   warnTxt = [NSString stringWithFormat:@"⚡ ความเร็ว %.0f km/h (เกิน 120 km/h) • โปรดขับขี่ด้วยความระมัดระวัง", MAX(hSpd, gpsKmh)];
  } else if (self.driveMode && self.trip && self.trip.seconds >= 7200 && ![[NSUserDefaults standardUserDefaults] boolForKey:@"TRDRestAlertAcked"]) {
   warnKind = 6;
   isRedWarn = NO;
   warnTxt = [NSString stringWithFormat:@"☕ ขับต่อเนื่อง %.1f ชม. แล้ว • แตะนำทางไปคาเฟ่/จุดพักรถใกล้สุด", self.trip.seconds / 3600.0];
  }
  if (warnTxt.length > 0) {
   smartWarn.accessibilityHint = [NSString stringWithFormat:@"%ld", (long)warnKind];
   if (![smartWarn.currentTitle isEqualToString:warnTxt]) {
    [smartWarn setTitle:warnTxt forState:UIControlStateNormal];
   }
   smartWarn.backgroundColor = isRedWarn
    ? [UIColor colorWithRed:0.38 green:0.05 blue:0.08 alpha:0.96]
    : [UIColor colorWithRed:0.28 green:0.14 blue:0.03 alpha:0.96];
   smartWarn.layer.borderColor = (isRedWarn
    ? [UIColor colorWithRed:1.0 green:0.32 blue:0.38 alpha:0.95]
    : [UIColor colorWithRed:1.0 green:0.75 blue:0.22 alpha:0.95]).CGColor;
   [smartWarn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
   if (smartWarn.hidden) {
    smartWarn.hidden = NO;
    [self.view setNeedsLayout];
   }
  } else if (!smartWarn.hidden) {
   smartWarn.hidden = YES;
  }

  // Parked Gear-P Comfort Telemetry Strip (Home Dashboard only when OBD2 live & Gear P)
  UILabel *parkedStrip = (UILabel *)[self.view viewWithTag:9702];
  if (!parkedStrip) {
   parkedStrip = [[UILabel alloc] init];
   parkedStrip.tag = 9702;
   parkedStrip.hidden = YES;
   parkedStrip.layer.cornerRadius = 11.0;
   parkedStrip.layer.masksToBounds = YES;
   parkedStrip.layer.borderWidth = 1.0;
   parkedStrip.layer.borderColor = [UIColor colorWithRed:0.22 green:0.92 blue:0.58 alpha:0.50].CGColor;
   parkedStrip.backgroundColor = [UIColor colorWithRed:0.03 green:0.09 blue:0.13 alpha:0.94];
   parkedStrip.textColor = [UIColor colorWithRed:0.86 green:0.98 blue:0.92 alpha:1.0];
   parkedStrip.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightBold];
   parkedStrip.textAlignment = NSTextAlignmentCenter;
   parkedStrip.adjustsFontSizeToFitWidth = YES;
   parkedStrip.minimumScaleFactor = 0.80;
   [self.view addSubview:parkedStrip];
  }
  BOOL showParkedStrip = (!self.carplayMode && !self.mapMode && !self.tripMode && !self.driveMode && !self.focused && hObd.isConnected && [hGear isEqualToString:@"P"] && hSpd < 1.0);
  if (showParkedStrip) {
   NSString *pTxt = [NSString stringWithFormat:@"🅿️ โหมดจอดรอ (GEAR P)  •  แบต HV %.0f%% (%.1f°C • พัดลม %@)  •  ไฟ 12V %.1fV  •  จอ iPad %ld%%", hSoc, hObd.hvBatteryTempC, hFanStr, hAux, (long)ipadBatPct];
   if (![parkedStrip.text isEqualToString:pTxt]) parkedStrip.text = pTxt;
   if (parkedStrip.hidden) {
    parkedStrip.hidden = NO;
    [self.view setNeedsLayout];
   }
  } else if (!parkedStrip.hidden) {
   parkedStrip.hidden = YES;
  }
  NSDictionary *hudLive=@{
   @"speed":@(hSpd),
   @"gear":hGear,
   @"clock":self.clock.text?:@"",
   @"trip":hTrip,
   @"tripKmNum":@(hTripKm),
   @"tripSec":@(self.trip.seconds),
   @"startClock":[self carStartClockString],
   @"lat":@(curLat),
   @"lon":@(curLon),
   @"weather":hWeather,
   @"fuelCost":[NSString stringWithFormat:@"%.1f",hCost],
   @"kmPerL":[NSString stringWithFormat:@"%.1f",hKmL],
   @"navActive":@(mapNavLive),
   @"navArrow":hNavArrow,
   @"navDist":hNavDist,
   @"navSub":hNavSub,
   @"navStreet":hNavStreet,
   @"soc":@((NSInteger)llround(hSoc)),
   @"ect":@((NSInteger)llround(hEct)),
   @"invC":@((NSInteger)llround(hObd.inverterTempC)),
   @"hvC":[NSString stringWithFormat:@"%.1f",hObd.hvBatteryTempC],
   @"hvInC":[NSString stringWithFormat:@"%.1f",hObd.hvIntakeTempC],
   @"hvPackV":[NSString stringWithFormat:@"%.1f",hObd.hvPackVoltage],
   @"hvPackA":[NSString stringWithFormat:@"%+.1f",hObd.hvPackCurrent],
   @"hvDeltaV":[NSString stringWithFormat:@"%.2f",deltaV],
   @"hvBlocks":hObd.hvBlockVoltages?:@[],
   @"obdOk":@(hObd.isConnected),
   @"dtcBusy":@(hObd.dtcScanInProgress),
   @"dtcList":hObd.detectedDTCs?:@[],
   @"dtcTime":hObd.lastDTCScanTimeText?:@"",
   @"odoKm":@(totalOdoKm),
   @"fan":hFanStr,
   @"fuelL":[NSString stringWithFormat:@"%.1f",hObd.fuelRemainingLiters],
   @"fuelPrice":[NSString stringWithFormat:@"%.2f",hPrice],
   @"fuelType":hObd.selectedFuelTypeName?:@"แก๊สโซฮอล์ 95",
   @"fuelPrices":@{
    @"G95":hObd.cachedPrices[@0]?[NSString stringWithFormat:@"%.2f",[hObd.cachedPrices[@0] doubleValue]]:@"",
    @"G91":hObd.cachedPrices[@1]?[NSString stringWithFormat:@"%.2f",[hObd.cachedPrices[@1] doubleValue]]:@"",
    @"E20":hObd.cachedPrices[@2]?[NSString stringWithFormat:@"%.2f",[hObd.cachedPrices[@2] doubleValue]]:@"",
    @"P95":hObd.cachedPrices[@3]?[NSString stringWithFormat:@"%.2f",[hObd.cachedPrices[@3] doubleValue]]:@""
   },
   @"rangeKm":[NSString stringWithFormat:@"%.0f",hRangeKm],
   @"aux12v":[NSString stringWithFormat:@"%.1f",hAux],
   @"ipadPct":@(ipadBatPct),
   @"ipadState":ipadBatState,
   @"hybridMode":hMode,
   @"song":self.song.text?:@"",
   @"artist":self.artist.text?:@""
  };
  static NSDictionary *sLastHudLive=nil;
  static CFAbsoluteTime sLastHudWriteAt=0;
  static dispatch_queue_t sHudIOQueue=nil;
  static dispatch_once_t hudIOOnce;
  dispatch_once(&hudIOOnce,^{sHudIOQueue=dispatch_queue_create("com.codex.cardash.hudio",DISPATCH_QUEUE_SERIAL);});
  CFAbsoluteTime nowHud=CFAbsoluteTimeGetCurrent();
  if(!sLastHudLive || ![hudLive isEqualToDictionary:sLastHudLive] || (nowHud-sLastHudWriteAt)>=5.0){
   sLastHudLive=hudLive;
   sLastHudWriteAt=nowHud;
   dispatch_async(sHudIOQueue,^{
    [hudLive writeToFile:@"/var/mobile/codex-car/hud-live.plist" atomically:YES];
   });
  }
 }
}
-(void)refreshNowPlaying{
 if(self.radioPlayer){
  if(self.offlinePlaybackActive){
   self.sourceBadge.text=@"OFFLINE";
   AVPlayerItemStatus st=self.radioPlayer.currentItem.status;
   NSString *artistLine=self.currentOfflineArtist.length?self.currentOfflineArtist:@"OFFLINE MUSIC";
   if(st==AVPlayerItemStatusFailed){
    self.song.text=[NSString stringWithFormat:@"[ERROR] %@",self.currentRadioStation?:@"Offline Track"];
    self.artist.text=@"Cannot open local audio file";
   }else if(self.radioPlayer.rate>0||st==AVPlayerItemStatusUnknown){
    self.song.text=self.currentRadioStation?:@"Offline Music";
    self.artist.text=artistLine;
   }else{
    self.song.text=[NSString stringWithFormat:@"[PAUSED] %@",self.currentRadioStation?:@"Offline Music"];
    self.artist.text=@"Tap Play button to resume";
   }
   return;
  }
  self.sourceBadge.text=@"RADIO";
  AVPlayerItemStatus st=self.radioPlayer.currentItem.status;
  if(st==AVPlayerItemStatusReadyToPlay){
   if(self.radioPlayer.rate>0){
    self.song.text=self.currentRadioStation?:@"Live Radio Broadcast";
    self.artist.text=@"Live Radio Broadcast · Playing Live";
   }else{
    self.song.text=[NSString stringWithFormat:@"[PAUSED] %@",self.currentRadioStation?:@"Radio"];
    self.artist.text=@"Tap Play button to resume";
   }
  }else if(st==AVPlayerItemStatusFailed){
   self.song.text=[NSString stringWithFormat:@"[OFFLINE] %@",self.currentRadioStation?:@"Radio"];
   self.artist.text=@"Connection timed out or stream offline";
  }else{
   self.song.text=[NSString stringWithFormat:@"[CONNECTING...] %@",self.currentRadioStation?:@"Radio"];
   self.artist.text=@"Buffering audio stream...";
  }
  return;
 }
 static NowPlayingReader reader;static dispatch_once_t once;dispatch_once(&once,^{reader=(NowPlayingReader)dlsym(RTLD_DEFAULT,"MRMediaRemoteGetNowPlayingInfo");});
 if(!reader){self.song.text=@"Choose music in YouTube or audioNINJA";return;}
 double now=TRDMonotonic();if(self.metadataPending&&now-self.metadataRequestedAt<3.0)return;
 self.metadataPending=YES;self.metadataRequestedAt=now;NSUInteger generation=++self.metadataGeneration;__weak Dashboard *weak=self;
 void (*owner)(dispatch_queue_t,void (^)(int))=dlsym(RTLD_DEFAULT,"MRMediaRemoteGetNowPlayingApplicationPID");if(owner)owner(dispatch_get_main_queue(),^(int pid){Dashboard *v=weak;if(!v||generation!=v.metadataGeneration)return;if(pid>0&&pid!=getpid()){int (*pathfn)(int,void *,uint32_t)=dlsym(RTLD_DEFAULT,"proc_pidpath");char path[4096];path[0]=0;v.youtubeSource=pathfn&&pathfn(pid,path,sizeof(path))>0&&[[[NSString stringWithUTF8String:path]lastPathComponent]isEqualToString:@"YTNine"];}});

 reader(dispatch_get_main_queue(),^(CFDictionaryRef raw){Dashboard *v=weak;if(!v||generation!=v.metadataGeneration)return;v.metadataPending=NO;if(v.noticeUntil&&[v.noticeUntil timeIntervalSinceNow]>0){v.song.text=v.notice;return;}id info=(__bridge id)raw;[v applyNowPlaying:[info isKindOfClass:[NSDictionary class]]?info:nil];});
}
-(void)refreshTransportState{
 UIButton *button=(UIButton *)[self.controls viewWithTag:21];
 DashIcon *icon=(DashIcon *)[button viewWithTag:105];
 NSInteger targetKind=13;
 NSString *targetLabel=@"Play or pause";
 if(self.radioPlayer){
  targetKind=(self.radioPlayer.rate>0)?14:13;
  targetLabel=(self.radioPlayer.rate>0)?@"Pause":@"Play";
 }else if(self.hasPlaybackRate){
  targetKind=(self.mediaRate>0?14:13);
  targetLabel=(self.mediaRate>0?@"Pause":@"Play");
 }
 if(icon.kind!=targetKind){
  icon.kind=targetKind;
  [icon setNeedsDisplay];
 }
 if(![button.accessibilityLabel isEqualToString:targetLabel]){
  button.accessibilityLabel=targetLabel;
 }
 if(self.carplayMediaWidget && self.carplayMediaWidget.btnPlay){
  NSString *cpPlayTitle = (targetKind == 14) ? @"❚❚  PAUSE" : @"▶  PLAY";
  if(![self.carplayMediaWidget.btnPlay.currentTitle isEqualToString:cpPlayTitle]){
   [self.carplayMediaWidget.btnPlay setTitle:cpPlayTitle forState:UIControlStateNormal];
  }
 }
 [self refreshMini];
}
-(void)refreshCarStatus{
 BOOL hasEnabled=[self.bluetooth respondsToSelector:@selector(enabled)];BOOL bt=hasEnabled?[self.bluetooth enabled]:NO;NSArray *devices=[self.bluetooth respondsToSelector:@selector(pairedDevices)]?[self.bluetooth pairedDevices]:nil;BOOL paired=NO,known=NO,connected=NO;
 id carDevice=nil;
 if([devices isKindOfClass:[NSArray class]])for(id device in devices){NSString *name=[device respondsToSelector:@selector(name)]?[device name]:nil;if([name isKindOfClass:[NSString class]]&&[name caseInsensitiveCompare:@"CAR MULTIMEDIA"]==NSOrderedSame){paired=YES;carDevice=device;if([device respondsToSelector:@selector(connected)]){known=YES;connected=[device connected];}break;}}
 self.statusCar=!hasEnabled?@"UNKNOWN":!bt?@"BT OFF":![devices isKindOfClass:[NSArray class]]?@"UNKNOWN":!paired?@"NOT PAIRED":!known?@"UNKNOWN":connected?@"CONNECTED":@"DISCONNECTED";
 // Let Toyota Prius "CAR MULTIMEDIA" initiate A2DP+AVRCP FIRST on ignition (22s grace period)!
 // On Prius Gen 3, if iPad calls [carDevice connect] first during head-unit boot, the head unit skips AVRCP steering-wheel attach.
 static NSTimeInterval sLastCarBTConnectAt=0;
 static NSTimeInterval sPowerOnGraceUntil=0;
 static BOOL sPrevInCarPower=NO;
 UIDeviceBatteryState batNow=[UIDevice currentDevice].batteryState;
 BOOL inCarPower=(batNow==UIDeviceBatteryStateCharging||batNow==UIDeviceBatteryStateFull);
 NSTimeInterval upNow=[NSProcessInfo processInfo].systemUptime;
 if(inCarPower && !sPrevInCarPower){
  sPowerOnGraceUntil = upNow + 22.0;
 }
 sPrevInCarPower = inCarPower;
 if(bt && paired && carDevice && !connected && inCarPower && upNow >= sPowerOnGraceUntil && (upNow - sLastCarBTConnectAt) >= 25.0){
  sLastCarBTConnectAt=upNow;
  if([carDevice respondsToSelector:@selector(connect)]){
   [carDevice performSelector:@selector(connect)];
  }else if([self.bluetooth respondsToSelector:@selector(connectDevice:)]){
   [self.bluetooth performSelector:@selector(connectDevice:) withObject:carDevice];
  }
 }
 static BOOL lastCarConnected=NO;
 if(connected&&!lastCarConnected){
  lastCarConnected=YES;
  id delegate=[UIApplication sharedApplication].delegate;if([delegate respondsToSelector:@selector(carStartAutoplay)])[delegate performSelector:@selector(carStartAutoplay)];
 }else if(!connected){
  if(lastCarConnected&&[UIDevice currentDevice].batteryState==UIDeviceBatteryStateUnplugged&&!self.tripSummaryCard){
   [self showTripSummary];
  }
  lastCarConnected=NO;
 }
 [self refreshAudioRoute];
}
static UIColor *TRDExtractArtworkGlowColor(UIImage *img){
 if(!img || !img.CGImage) return TRDAccent();
 const int W = 8, H = 8;
 uint8_t px[W * H * 4];
 memset(px, 0, sizeof(px));
 CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
 CGContextRef ctx = CGBitmapContextCreate(px, W, H, 8, W * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
 CGColorSpaceRelease(cs);
 if(!ctx) return TRDAccent();
 CGContextSetInterpolationQuality(ctx, kCGInterpolationLow);
 CGContextDrawImage(ctx, CGRectMake(0, 0, W, H), img.CGImage);
 CGContextRelease(ctx);
 double sumR = 0, sumG = 0, sumB = 0, sumW = 0;
 for(int i = 0; i < W * H; i++){
  double r = px[i*4] / 255.0, g = px[i*4+1] / 255.0, b = px[i*4+2] / 255.0;
  double mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b));
  double sat = (mx > 0.01) ? ((mx - mn) / mx) : 0.0;
  if(mx < 0.14 || (mx > 0.94 && sat < 0.12)) continue;
  double w = 0.25 + sat * sat * 3.0;
  sumR += r * w; sumG += g * w; sumB += b * w; sumW += w;
 }
 if(sumW < 0.1) return TRDAccent();
 UIColor *raw = [UIColor colorWithRed:sumR/sumW green:sumG/sumW blue:sumB/sumW alpha:1.0];
 CGFloat h = 0, s = 0, v = 0, a = 1;
 if([raw getHue:&h saturation:&s brightness:&v alpha:&a]){
  s = MAX(0.52, MIN(0.92, s * 1.25));
  v = MAX(0.76, MIN(0.98, v * 1.20));
  return [UIColor colorWithHue:h saturation:s brightness:v alpha:1.0];
 }
 return raw;
}
-(void)applyMusicAmbientGlow:(UIColor *)glow animated:(BOOL)animated{
 UIColor *target = glow ?: TRDAccent();
 self.musicGlowColor = target;
 if(!self.nowAmbientGlow && self.nowPanel){
  CAGradientLayer *gl = [CAGradientLayer layer];
  gl.startPoint = CGPointMake(0.0, 0.2);
  gl.endPoint = CGPointMake(1.0, 0.85);
  gl.locations = @[@0.0, @0.48, @1.0];
  gl.frame = self.nowPanel.bounds;
  gl.cornerRadius = self.nowPanel.layer.cornerRadius;
  [self.nowPanel.layer insertSublayer:gl atIndex:0];
  self.nowAmbientGlow = gl;
 }
 void (^applyBlock)(void) = ^{
  if(self.nowAmbientGlow){
   self.nowAmbientGlow.frame = self.nowPanel.bounds;
   self.nowAmbientGlow.cornerRadius = self.nowPanel.layer.cornerRadius;
   self.nowAmbientGlow.colors = @[
    (id)[target colorWithAlphaComponent:0.28].CGColor,
    (id)[target colorWithAlphaComponent:0.08].CGColor,
    (id)[UIColor clearColor].CGColor
   ];
  }
  self.nowPanel.layer.borderColor = [target colorWithAlphaComponent:0.52].CGColor;
  self.artwork.layer.borderWidth = 1.2;
  self.artwork.layer.borderColor = [target colorWithAlphaComponent:0.75].CGColor;
  self.trackProgress.progressTintColor = target;
  UILabel *mHead = (UILabel *)[self.nowPanel viewWithTag:750];
  if(mHead) mHead.textColor = target;
  if(self.queueBtn) self.queueBtn.layer.borderColor = [target colorWithAlphaComponent:0.50].CGColor;
  if(self.audioBars){ self.audioBars.accentGlowColor = target; [self.audioBars setNeedsDisplay]; }
  if(self.lyricsBtn && self.liveLyricsEnabled){
   self.lyricsBtn.backgroundColor = [target colorWithAlphaComponent:0.24];
   self.lyricsBtn.layer.borderColor = [target colorWithAlphaComponent:0.75].CGColor;
  }
  if(self.lyricsLabel && !self.driveMode) self.lyricsLabel.textColor = [target colorWithAlphaComponent:0.98];
  // Cabin Ambient Sync across BOTH Home & Drive Mode cards + OLED Clock Halo!
  CGColorRef subtleAmb = [target colorWithAlphaComponent:0.30].CGColor;
  if(self.driveLeftCard) self.driveLeftCard.layer.borderColor = subtleAmb;
  if(self.driveRightCard) self.driveRightCard.layer.borderColor = subtleAmb;
  if(self.clock){
   self.clock.layer.shadowColor = target.CGColor;
   self.clock.layer.shadowRadius = 12.0;
   self.clock.layer.shadowOpacity = 0.42;
   self.clock.layer.shadowOffset = CGSizeZero;
  }
  if(self.carGlow){
   for(CALayer *sub in self.carGlow.layer.sublayers){
    if([sub isKindOfClass:[CAGradientLayer class]]){
     ((CAGradientLayer *)sub).colors = @[
      (id)[UIColor clearColor].CGColor,
      (id)[target colorWithAlphaComponent:0.24].CGColor,
      (id)[UIColor clearColor].CGColor
     ];
    }
   }
  }
 };
 [CATransaction begin];
 [CATransaction setAnimationDuration:animated ? 0.55 : 0.0];
 applyBlock();
 [CATransaction commit];
}
-(void)handleTrackScrub:(UIGestureRecognizer *)g{
 if(self.mediaDuration <= 1.0 && !(self.radioPlayer && self.offlinePlaybackActive)) return;
 CGFloat w = self.trackScrubOverlay.bounds.size.width;
 if(w <= 10.0) return;
 CGPoint pt = [g locationInView:self.trackScrubOverlay];
 double ratio = MAX(0.0, MIN(1.0, pt.x / w));
 double dur = self.mediaDuration;
 if(self.radioPlayer && self.offlinePlaybackActive && self.radioPlayer.currentItem){
  double rd = CMTimeGetSeconds(self.radioPlayer.currentItem.duration);
  if(isfinite(rd) && rd > 1.0) dur = rd;
 }
 if(dur <= 1.0) return;
 double targetSec = ratio * dur;
 self.trackProgress.progress = (float)ratio;
 self.mediaElapsed = targetSec;
 self.mediaTimestamp = [NSDate date];
 self.trackTime.text = [NSString stringWithFormat:@"%@ / %@", [self trackTimeString:targetSec], [self trackTimeString:dur]];
 BOOL shouldSend = [g isKindOfClass:[UITapGestureRecognizer class]] || g.state == UIGestureRecognizerStateEnded;
 if(!shouldSend) return;
 if(self.radioPlayer && self.offlinePlaybackActive){
  [self.radioPlayer seekToTime:CMTimeMakeWithSeconds(targetSec, 600)];
 } else if(!self.youtubeSource){
  [@{@"action":@"seek", @"seconds":@(targetSec), @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/ninja-cmd.plist" atomically:YES];
  notify_post("com.codex.trd.ninja.cmd");
 }
}
-(void)refreshFavoriteHeartState{
 if(!self.favHeartBtn) return;
 BOOL fav = TRDIsTrackFavorited(self.song.text);
 UIColor *ruby = [UIColor colorWithRed:1.0 green:0.28 blue:0.44 alpha:1.0];
 [self.favHeartBtn setImage:TRDDeckVectorIcon(fav ? 3 : 2, 14.0, fav ? ruby : [UIColor colorWithRed:1.0 green:0.48 blue:0.58 alpha:0.95]) forState:UIControlStateNormal];
 self.favHeartBtn.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 5);
 [self.favHeartBtn setTitle:@"FAV" forState:UIControlStateNormal];
 self.favHeartBtn.backgroundColor = fav ? [ruby colorWithAlphaComponent:0.26] : [UIColor colorWithRed:0.10 green:0.08 blue:0.12 alpha:0.92];
 self.favHeartBtn.layer.borderColor = (fav ? [ruby colorWithAlphaComponent:0.85] : [ruby colorWithAlphaComponent:0.42]).CGColor;
 [self.favHeartBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
}
-(void)toggleFavoriteCurrentTrack{
 NSString *tt = self.song.text;
 if(!tt.length || [tt isEqualToString:@"Choose your music"]) return;
 NSDictionary *qDict = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/last-queue.plist"];
 NSArray *qTracks = [qDict[@"tracks"] isKindOfClass:[NSArray class]] ? qDict[@"tracks"] : @[];
 NSInteger qIdx = [qDict[@"index"] isKindOfClass:[NSNumber class]] ? [qDict[@"index"] integerValue] : 0;
 NSString *vid = @"", *thumb = @"";
 if(qIdx >= 0 && qIdx < (NSInteger)qTracks.count && [qTracks[qIdx] isKindOfClass:[NSDictionary class]]){
  vid = qTracks[qIdx][@"videoId"] ?: @"";
  thumb = qTracks[qIdx][@"thumbnail"] ?: @"";
 }
 BOOL nowFav = TRDToggleFavoriteTrack(tt, self.artist.text, vid, thumb, self.mediaDuration);
 [self refreshFavoriteHeartState];
 [self showVoiceToast:(nowFav ? [NSString stringWithFormat:@"❤️ บันทึกเพลงโปรด: %@", tt] : @"💔 ลบออกจากเพลงโปรดแล้ว") color:(nowFav ? [UIColor colorWithRed:1.0 green:0.32 blue:0.46 alpha:1.0] : [UIColor colorWithWhite:0.72 alpha:1.0]) autoHide:2.0];
}
-(void)openFavoritesDeck{
 [self openMusicDeckAtTab:1];
}
-(void)openUpNextQueue{
 [self openMusicDeckAtTab:0];
}
-(void)openMusicDeckAtTab:(NSInteger)tab{
 if(self.musicDeck){
  [self.musicDeck dismiss];
  self.musicDeck = nil;
  return;
 }
 UIView *host = self.view.window ?: self.view;
 TRDMusicDeckView *deck = [[TRDMusicDeckView alloc] initWithFrame:host.bounds];
 deck.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
 deck.delegate = (id<TRDMusicDeckDelegate>)self;
 BOOL playing = (self.mediaRate > 0.05 || (self.radioPlayer && self.radioPlayer.rate > 0.05));
 [deck presentInView:host initialTab:tab glowColor:(self.musicGlowColor ?: TRDAccent()) title:self.song.text artist:self.artist.text artwork:self.artwork.image duration:self.mediaDuration playing:playing];
 double el = self.hasElapsed ? self.mediaElapsed : 0;
 if(self.hasElapsed && self.mediaTimestamp && self.mediaRate > 0) el += MAX(0, -[self.mediaTimestamp timeIntervalSinceNow]) * self.mediaRate;
 [deck updateLyricsLines:self.syncedLyricsLines atTime:el];
 self.musicDeck = deck;
}
static BOOL sTRDFavModeActive = NO;
static NSInteger sTRDFavModeIndex = 0;

-(void)musicDeckJumpToQueueIndex:(NSInteger)index title:(NSString *)title{
 sTRDFavModeActive = NO;
 self.offlinePlaybackActive = NO;
 if(self.radioPlayer){ [self.radioPlayer pause]; [self.radioPlayer replaceCurrentItemWithPlayerItem:nil]; self.radioPlayer = nil; }
 [self setCarDashRemoteControlEnabled:NO];
 [@{@"action":@"jump", @"index":@(index), @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/ninja-cmd.plist" atomically:YES];
 notify_post("com.codex.trd.ninja.cmd");
 if(self.mediaRate <= 0.05){
  [self launchBundleApp:@"com.legacymusic.app"];
 }
 [self showVoiceToast:[NSString stringWithFormat:@"🎵 กำลังเปลี่ยนเป็น: %@", title ?: @""] color:(self.musicGlowColor ?: TRDAccent()) autoHide:2.2];
 [self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:0.9];
 [self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:2.0];
}

-(void)playFavoriteAtIndex:(NSInteger)idx{
 NSArray *favs = [NSArray arrayWithContentsOfFile:@"/var/mobile/codex-car/music-favorites.plist"];
 if(![favs isKindOfClass:[NSArray class]] || !favs.count){ sTRDFavModeActive = NO; return; }
 NSInteger n = (NSInteger)favs.count;
 sTRDFavModeIndex = ((idx % n) + n) % n;
 sTRDFavModeActive = YES;
 NSDictionary *ft = favs[sTRDFavModeIndex];
 NSString *ftTitle = [ft[@"title"] isKindOfClass:[NSString class]] ? ft[@"title"] : @"";
 NSString *ftArtist = [ft[@"artist"] isKindOfClass:[NSString class]] ? ft[@"artist"] : @"";
 BOOL badA = (!ftArtist.length || [ftArtist isEqualToString:@"NOW PLAYING"] || [ftArtist isEqualToString:@"audioNINJA"] || [ftArtist isEqualToString:@"YouTube / audioNINJA"]);
 NSString *q = badA ? ftTitle : [NSString stringWithFormat:@"%@ %@", ftTitle, ftArtist];
 if(!q.length) return;
 self.offlinePlaybackActive = NO;
 if(self.radioPlayer){ [self.radioPlayer pause]; [self.radioPlayer replaceCurrentItemWithPlayerItem:nil]; self.radioPlayer = nil; }
 NSString *vsPath = @"/var/mobile/codex-car/voice-search.plist";
 NSString *qCopy = [q copy];
 [@{@"query":qCopy, @"pending":@YES, @"at":[NSDate date]} writeToFile:vsPath atomically:YES];
 notify_post("com.codex.trd.music.voicesearch");
 if(self.mediaRate <= 0.05){
  [self launchBundleApp:@"com.legacymusic.app"];
 }
 [self showVoiceToast:[NSString stringWithFormat:@"❤️ Favorite %ld/%ld: %@", (long)(sTRDFavModeIndex + 1), (long)n, ftTitle] color:[UIColor colorWithRed:1.0 green:0.28 blue:0.44 alpha:1.0] autoHide:2.8];
 [self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:1.4];
 [self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:3.0];
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
  NSDictionary *chkBg = [NSDictionary dictionaryWithContentsOfFile:vsPath];
  if([chkBg[@"pending"] boolValue] && [chkBg[@"query"] isEqualToString:qCopy]){
   [self launchBundleApp:@"com.legacymusic.app"];
  }
 });
}

-(void)musicDeckPlayOfflineAtIndex:(NSInteger)index title:(NSString *)title{
 sTRDFavModeActive = NO;
 notify_post("com.codex.trd.music.pause");
 notify_post("com.codex.trd.youtube.pause");
 TRDSendMediaRemoteExternal(1, nil);
 NSArray *lib = [NSArray arrayWithContentsOfFile:@"/var/mobile/Documents/LegacyMusic/library.plist"];
 if([lib isKindOfClass:[NSArray class]] && lib.count > 0){
  self.offlineTracks = lib;
  if(index >= 0 && index < (NSInteger)lib.count){
   [self playOfflineTrackAtIndex:index];
   [self showVoiceToast:[NSString stringWithFormat:@"💾 Offline: %@", title ?: @""] color:[UIColor colorWithRed:0.20 green:0.92 blue:0.55 alpha:1.0] autoHide:2.4];
  }
 }
}

-(void)musicDeckPlayFavoriteQueueAtIndex:(NSInteger)startIdx items:(NSArray<NSString *> *)items displayTitle:(NSString *)displayTitle{
 [self playFavoriteAtIndex:startIdx];
}

-(void)musicDeckPlayQuery:(NSString *)query displayTitle:(NSString *)displayTitle{
 sTRDFavModeActive = NO;
 if(!query.length) return;
 self.offlinePlaybackActive = NO;
 if(self.radioPlayer){ [self.radioPlayer pause]; [self.radioPlayer replaceCurrentItemWithPlayerItem:nil]; self.radioPlayer = nil; }
 [self setCarDashRemoteControlEnabled:NO];
 NSString *vsPath = @"/var/mobile/codex-car/voice-search.plist";
 NSString *qCopy = [query copy];
 [@{@"query":qCopy, @"pending":@YES, @"at":[NSDate date]} writeToFile:vsPath atomically:YES];
 notify_post("com.codex.trd.music.voicesearch");
 if(self.mediaRate <= 0.05){
  [self launchBundleApp:@"com.legacymusic.app"];
 }
 [self showVoiceToast:[NSString stringWithFormat:@"🎧 กำลังเปิด: %@", displayTitle.length ? displayTitle : qCopy] color:(self.musicGlowColor ?: TRDAccent()) autoHide:2.8];
 [self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:1.4];
 [self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:3.0];
 // Wake audioNINJA if still pending after 0.45s so Recent/Mood/Search plays 100% reliably!
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
  NSDictionary *chkBg = [NSDictionary dictionaryWithContentsOfFile:vsPath];
  if([chkBg[@"pending"] boolValue] && [chkBg[@"query"] isEqualToString:qCopy]){
   [self launchBundleApp:@"com.legacymusic.app"];
  }
 });
 __weak typeof(self) weakSelf = self;
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.65 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
  NSDictionary *chkFg = [NSDictionary dictionaryWithContentsOfFile:vsPath];
  if([chkFg[@"pending"] boolValue] && [chkFg[@"query"] isEqualToString:qCopy]){
   [weakSelf send:@"com.legacymusic.app"];
  }
 });
}
-(void)musicDeckTransportCommand:(NSInteger)tag{
 UIButton *btn = (UIButton *)[self.controls viewWithTag:tag];
 if(btn) [self media:btn];
}
-(void)musicDeckDidToggleFavorite:(BOOL)isFav title:(NSString *)title{
 [self refreshFavoriteHeartState];
 [self showVoiceToast:(isFav ? [NSString stringWithFormat:@"❤️ บันทึกเพลงโปรด: %@", title ?: @""] : @"💔 ลบออกจากเพลงโปรดแล้ว") color:(isFav ? [UIColor colorWithRed:1.0 green:0.32 blue:0.46 alpha:1.0] : [UIColor colorWithWhite:0.72 alpha:1.0]) autoHide:2.0];
}
-(void)openHybridHealthVisualDeck{
 if(self.hybridHealthDeck){
  [self.hybridHealthDeck dismiss];
  self.hybridHealthDeck = nil;
  return;
 }
 UIView *host = self.view.window ?: self.view;
 TRDHybridHealthDeckView *hd = [[TRDHybridHealthDeckView alloc] initWithFrame:host.bounds];
 hd.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
 hd.delegate = (id<TRDHybridHealthDeckDelegate>)self;
 [hd presentInView:host];
 self.hybridHealthDeck = hd;
}
-(void)hybridDeckSendTelegramReport{
 [self sendHVHealthReportToTelegram];
}
-(void)hybridDeckSetFanLevel:(NSInteger)level{
 TRDOBDClient *obd = [TRDOBDClient sharedClient];
 [obd setManualHVFanSpeed:level];
 NSString *lbl = (level == 0) ? @"AUTO" : [NSString stringWithFormat:@"LEVEL %ld", (long)level];
 [self showVoiceToast:[NSString stringWithFormat:@"HV Cooling Fan: %@", lbl] color:[UIColor colorWithRed:0.20 green:0.95 blue:0.65 alpha:1.0] autoHide:2.4];
}
-(void)hybridDeckDidDismiss{
 self.hybridHealthDeck = nil;
}
-(void)musicDeckDidTapVoiceMic{
 [self toggleVoiceCommand];
}
-(void)musicDeckDidDismiss{
 self.musicDeck = nil;
}
-(void)showFloatingTrackBanner:(NSString *)title artist:(NSString *)artist artwork:(UIImage *)art badge:(NSString *)badge{
 if(!title.length || [title isEqualToString:@"Choose your music"] || self.welcome) return;
 if([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;
 self.hudBannerGen++;
 NSUInteger myGen = self.hudBannerGen;
 if(self.trackHudBanner){
  [self.trackHudBanner removeFromSuperview];
  self.trackHudBanner = nil;
 }
 CGFloat W = self.view.bounds.size.width;
 CGFloat bw = MIN(450.0, W - 40.0), bh = 68.0;
 UIColor *glow = self.musicGlowColor ?: TRDAccent();
 UIView *banner = [[UIView alloc] initWithFrame:CGRectMake((W - bw) * 0.5, -bh - 12.0, bw, bh)];
 banner.backgroundColor = [UIColor colorWithRed:0.05 green:0.07 blue:0.11 alpha:0.94];
 banner.layer.cornerRadius = 18.0;
 banner.layer.borderWidth = 1.25;
 banner.layer.borderColor = [glow colorWithAlphaComponent:0.75].CGColor;
 banner.layer.shadowColor = glow.CGColor;
 banner.layer.shadowRadius = 14.0;
 banner.layer.shadowOpacity = 0.42;
 banner.layer.shadowOffset = CGSizeMake(0, 4);
 banner.alpha = 0.0;
 [banner addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openUpNextQueue)]];

 UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake(11, 11, 46, 46)];
 iv.contentMode = UIViewContentModeScaleAspectFill;
 iv.clipsToBounds = YES;
 iv.layer.cornerRadius = 10.0;
 iv.layer.borderWidth = 0.9;
 iv.layer.borderColor = [glow colorWithAlphaComponent:0.65].CGColor;
 iv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
 iv.image = art;
 [banner addSubview:iv];

 UILabel *bLbl = [[UILabel alloc] initWithFrame:CGRectMake(68, 8, bw - 82, 14)];
 bLbl.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
 bLbl.textColor = glow;
 bLbl.text = [NSString stringWithFormat:@"NOW PLAYING  •  %@", badge.length ? badge : @"DIRECT AAC"];
 [banner addSubview:bLbl];

 UILabel *tLbl = [[UILabel alloc] initWithFrame:CGRectMake(68, 23, bw - 126, 22)];
 tLbl.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightHeavy];
 tLbl.textColor = [UIColor whiteColor];
 tLbl.text = title;
 [banner addSubview:tLbl];

 UILabel *aLbl = [[UILabel alloc] initWithFrame:CGRectMake(68, 45, bw - 126, 16)];
 aLbl.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
 aLbl.textColor = [UIColor colorWithWhite:0.76 alpha:1.0];
 aLbl.text = artist.length ? artist : @"audioNINJA";
 [banner addSubview:aLbl];

 BOOL bFav = TRDIsTrackFavorited(title);
 UIColor *bRuby = [UIColor colorWithRed:1.0 green:0.28 blue:0.44 alpha:1.0];
 UIButton *bFavBtn = [UIButton buttonWithType:UIButtonTypeCustom];
 bFavBtn.frame = CGRectMake(bw - 48, 15, 38, 38);
 bFavBtn.layer.cornerRadius = 19.0;
 bFavBtn.layer.borderWidth = 0.9;
 bFavBtn.backgroundColor = bFav ? [bRuby colorWithAlphaComponent:0.26] : [UIColor colorWithWhite:1.0 alpha:0.08];
 bFavBtn.layer.borderColor = (bFav ? [bRuby colorWithAlphaComponent:0.82] : [UIColor colorWithWhite:1.0 alpha:0.18]).CGColor;
 [bFavBtn setImage:TRDDeckVectorIcon(bFav ? 3 : 2, 17.0, bFav ? bRuby : [UIColor colorWithWhite:0.88 alpha:1.0]) forState:UIControlStateNormal];
 [bFavBtn addTarget:self action:@selector(toggleFavoriteCurrentTrack) forControlEvents:UIControlEventTouchUpInside];
 [banner addSubview:bFavBtn];

 banner.layer.zPosition = 99992.0;
 [self.view addSubview:banner];
 self.trackHudBanner = banner;
 [UIView animateWithDuration:0.34 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.4 options:UIViewAnimationOptionAllowUserInteraction animations:^{
  banner.frame = CGRectMake((W - bw) * 0.5, 22.0, bw, bh);
  banner.alpha = 1.0;
 } completion:nil];
 __weak typeof(self) weakSelf = self;
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
  if(!weakSelf || weakSelf.hudBannerGen != myGen || weakSelf.trackHudBanner != banner) return;
  [UIView animateWithDuration:0.28 animations:^{
   banner.frame = CGRectMake((W - bw) * 0.5, -bh - 12.0, bw, bh);
   banner.alpha = 0.0;
  } completion:^(BOOL fin){
   if(weakSelf && weakSelf.trackHudBanner == banner){
    [banner removeFromSuperview];
    weakSelf.trackHudBanner = nil;
   }
  }];
 });
}
-(void)toggleLiveLyrics{
 self.liveLyricsEnabled = !self.liveLyricsEnabled;
 NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
 [ud setBool:self.liveLyricsEnabled forKey:@"TRDLiveLyricsEnabled"];
 [ud synchronize];
 if(self.liveLyricsEnabled){
  [self showVoiceToast:@"🎤 เปิดเนื้อเพลงอัตโนมัติ (Live Lyrics)" color:(self.musicGlowColor ?: TRDAccent()) autoHide:2.0];
  if(self.song.text.length && ![self.song.text isEqualToString:@"Choose your music"]){
   self.lyricsTrackKey = nil;
   [self fetchLiveLyricsForTitle:self.song.text artist:self.artist.text];
  }
 } else {
  self.lyricsLabel.hidden = YES;
  [self showVoiceToast:@"🎤 ปิดเนื้อเพลงแล้ว" color:[UIColor colorWithWhite:0.7 alpha:1.0] autoHide:1.8];
 }
 [self.view setNeedsLayout];
}
-(void)fetchLiveLyricsForTitle:(NSString *)title artist:(NSString *)artist{
 if(!self.liveLyricsEnabled || !title.length || [title isEqualToString:@"Choose your music"]) return;
 NSString *key = [NSString stringWithFormat:@"%@|%@", title, artist ?: @""];
 if([key isEqualToString:self.lyricsTrackKey]) return;
 self.lyricsTrackKey = key;
 self.syncedLyricsLines = nil;
 self.lyricsLabel.text = @"";
 self.lyricsLabel.hidden = YES;
 self.lyricsFetchGen++;
 NSUInteger myGen = self.lyricsFetchGen;

 // Strip YouTube MV/Audio noise tags so LRCLIB matches accurately
 NSString *clean = title;
 NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"([\\[\\(【][^\\]\\)】]*[\\]\\)】]|\\|.*$)" options:0 error:nil];
 if(re) clean = [re stringByReplacingMatchesInString:clean options:0 range:NSMakeRange(0, clean.length) withTemplate:@" "];
 clean = [clean stringByReplacingOccurrencesOfString:@"Official MV" withString:@"" options:NSCaseInsensitiveSearch range:NSMakeRange(0, clean.length)];
 clean = [clean stringByReplacingOccurrencesOfString:@"Official Audio" withString:@"" options:NSCaseInsensitiveSearch range:NSMakeRange(0, clean.length)];
 clean = [clean stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
 if(!clean.length) return;

 NSString *enc = [clean stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
 NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://lrclib.net/api/search?q=%@", enc ?: @""]];
 if(!url) return;
 NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReturnCacheDataElseLoad timeoutInterval:6.0];
 [req setValue:@"PriusTRDCarDash/2.0" forHTTPHeaderField:@"User-Agent"];
 __weak typeof(self) weakSelf = self;
 [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err){
  if(err || !data.length) return;
  id arr = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if(![arr isKindOfClass:[NSArray class]] || [(NSArray *)arr count] == 0) return;
  NSString *synced = nil;
  for(NSDictionary *item in (NSArray *)arr){
   if([item isKindOfClass:[NSDictionary class]] && [item[@"syncedLyrics"] isKindOfClass:[NSString class]] && [item[@"syncedLyrics"] length] > 20){
    synced = item[@"syncedLyrics"];
    break;
   }
  }
  if(!synced.length) return;
  NSMutableArray *parsed = [NSMutableArray array];
  NSRegularExpression *lrcRe = [NSRegularExpression regularExpressionWithPattern:@"\\[(\\d+):(\\d+(?:\\.\\d+)?)\\]\\s*(.*)" options:0 error:nil];
  for(NSString *line in [synced componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]){
   NSTextCheckingResult *m = [lrcRe firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
   if(m && m.numberOfRanges >= 4){
    double mins = [[line substringWithRange:[m rangeAtIndex:1]] doubleValue];
    double secs = [[line substringWithRange:[m rangeAtIndex:2]] doubleValue];
    NSString *txt = [[line substringWithRange:[m rangeAtIndex:3]] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(txt.length > 0){
     [parsed addObject:@{@"t":@(mins * 60.0 + secs), @"text":txt}];
    }
   }
  }
  if(!parsed.count) return;
  [parsed sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b){
   return [a[@"t"] compare:b[@"t"]];
  }];
  dispatch_async(dispatch_get_main_queue(), ^{
   if(!weakSelf || weakSelf.lyricsFetchGen != myGen) return;
   weakSelf.syncedLyricsLines = parsed;
   [weakSelf refreshTrackProgress];
  });
 }] resume];
}
-(void)updateLiveLyricAtTime:(double)elapsed{
 if(!self.liveLyricsEnabled || !self.syncedLyricsLines.count || self.mapMode || self.tripMode || self.carplayMode || self.focused){
  if(!self.lyricsLabel.hidden) self.lyricsLabel.hidden = YES;
  return;
 }
 double t = elapsed + 0.35;
 NSString *active = nil;
 for(NSDictionary *item in self.syncedLyricsLines){
  if([item[@"t"] doubleValue] <= t) active = item[@"text"];
  else break;
 }
 if(!active.length){
  self.lyricsLabel.hidden = YES;
  return;
 }
 NSString *display = [NSString stringWithFormat:@"♪ %@", active];
 if(![self.lyricsLabel.text isEqualToString:display]){
  CATransition *tr = [CATransition animation];
  tr.type = kCATransitionFade;
  tr.duration = 0.24;
  [self.lyricsLabel.layer addAnimation:tr forKey:@"lyricFade"];
  self.lyricsLabel.text = display;
 }
 if(self.lyricsLabel.hidden){
  self.lyricsLabel.hidden = NO;
  [self.view setNeedsLayout];
 }
}
-(void)applyNowPlaying:(NSDictionary *)info{
 if(info&&![info isKindOfClass:[NSDictionary class]])info=nil;
 id elapsed=info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"],duration=info[@"kMRMediaRemoteNowPlayingInfoDuration"],rate=info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"],stamp=info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
 self.hasPlaybackRate=[rate isKindOfClass:[NSNumber class]]&&isfinite([rate doubleValue])&&[rate doubleValue]>=0;self.hasElapsed=[elapsed isKindOfClass:[NSNumber class]]&&isfinite([elapsed doubleValue]);self.mediaElapsed=self.hasElapsed?MAX(0,[elapsed doubleValue]):0;self.mediaDuration=[duration isKindOfClass:[NSNumber class]]&&isfinite([duration doubleValue])?MAX(0,[duration doubleValue]):0;self.mediaRate=[rate isKindOfClass:[NSNumber class]]&&isfinite([rate doubleValue])?[rate doubleValue]:0;self.mediaTimestamp=[stamp isKindOfClass:[NSDate class]]?stamp:[NSDate date];[self refreshTrackProgress];[self refreshTransportState];
 NSString *title=[info[@"kMRMediaRemoteNowPlayingInfoTitle"]isKindOfClass:[NSString class]]?info[@"kMRMediaRemoteNowPlayingInfoTitle"]:nil;
 NSString *artist=[info[@"kMRMediaRemoteNowPlayingInfoArtist"]isKindOfClass:[NSString class]]?info[@"kMRMediaRemoteNowPlayingInfoArtist"]:nil;
 NSString *newSong=title.length?title:@"Choose your music";
 NSString *newArtist=title.length?(artist.length?artist:@"NOW PLAYING"):@"YouTube / audioNINJA";
 if(![self.song.text isEqualToString:newSong])self.song.text=newSong;
 if(![self.artist.text isEqualToString:newArtist])self.artist.text=newArtist;
 static NSDictionary *cachedSrc=nil;
 static NSDictionary *cachedCfg=nil;
 static NSTimeInterval lastConfigRead=0;
 NSTimeInterval nowSec=[[NSDate date]timeIntervalSinceReferenceDate];
 if(!cachedSrc||(nowSec-lastConfigRead>1.0)){
  cachedSrc=[NSDictionary dictionaryWithContentsOfFile:TRDSourcePath];
  cachedCfg=[NSDictionary dictionaryWithContentsOfFile:TRDProfilesPath];
  lastConfigRead=nowSec;
 }
 NSDictionary *src=cachedSrc;NSString *b=src[@"bundle"];NSString *badgeText=@"MUSIC";if(self.youtubeSource||[b isEqualToString:@"com.himais0giiiin.ytnine"])badgeText=@"YOUTUBE";else if([b isEqualToString:@"com.codex.poddash"])badgeText=@"PODCAST";else if([b isEqualToString:@"com.legacymusic.app"])badgeText=@"NINJA";
 if(![self.sourceBadge.text isEqualToString:badgeText])self.sourceBadge.text=badgeText;
 NSDictionary *cfg=cachedCfg;NSString *pName=src[@"preset"]?:(cfg[@"profiles"][b?:(self.youtubeSource?@"com.himais0giiiin.ytnine":@"com.legacymusic.app")]?:@"Flat");
 NSString *eqTitle=[NSString stringWithFormat:@"EQ • %@",[pName uppercaseString]];
 if(![self.driveEQ.currentTitle isEqualToString:eqTitle]){
  [self.driveEQ setImage:TRDGlassIcon(18, 22.0, [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
  self.driveEQ.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
  [self.driveEQ setTitle:eqTitle forState:UIControlStateNormal];
  [self.driveEQ setTitleColor:[UIColor colorWithWhite:0.95 alpha:1.0] forState:UIControlStateNormal];
 }
 id rawData=info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];NSData *data=[rawData isKindOfClass:[NSData class]]&&[rawData length]<=8*1024*1024?rawData:nil;
 NSUInteger newLen=data.length, newSig=0;
 if(newLen>0){
  const uint8_t *b=(const uint8_t *)data.bytes;
  NSUInteger step=MAX((NSUInteger)1, newLen/64);
  NSUInteger h=1469598103934665603ULL ^ newLen;
  for(NSUInteger idx=0;idx<newLen;idx+=step){h=(h ^ b[idx]) * 1099511628211ULL;}
  h=(h ^ b[newLen-1]) * 1099511628211ULL;
  newSig=h;
 }
 BOOL dataDiff=(newLen!=self.artworkLen)||(newSig!=self.artworkSig);
 if(dataDiff&&(newLen>0||self.artworkLen>0)){
  self.artworkLen=newLen;self.artworkSig=newSig;self.artworkData=nil;UIImage *image=nil;
  if(data.length){CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)data,(__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageSourceShouldCache:@NO});
   if(source){NSDictionary *options=@{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@256,(__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES};CGImageRef thumb=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);if(thumb){image=[UIImage imageWithCGImage:thumb];CGImageRelease(thumb);self.artworkDecodes++;}CFRelease(source);}}
  if(image && image.size.width > image.size.height * 1.12f && image.size.height >= 16.0f){
   CGSize sz = image.size;
   CGFloat box = 256.0f;
   UIGraphicsBeginImageContextWithOptions(CGSizeMake(18, 18), YES, 1.0);
   CGFloat sc = MAX(18.0f / sz.width, 18.0f / sz.height);
   [image drawInRect:CGRectMake((18.0f - sz.width * sc) * 0.5f, (18.0f - sz.height * sc) * 0.5f, sz.width * sc, sz.height * sc)];
   UIImage *tinyBg = UIGraphicsGetImageFromCurrentImageContext();
   UIGraphicsEndImageContext();
   UIGraphicsBeginImageContextWithOptions(CGSizeMake(box, box), YES, 1.0);
   CGContextRef c = UIGraphicsGetCurrentContext();
   if(tinyBg){ CGContextSetInterpolationQuality(c, kCGInterpolationHigh); [tinyBg drawInRect:CGRectMake(0, 0, box, box)]; }
   [[UIColor colorWithWhite:0.04f alpha:0.64f] setFill];
   CGContextFillRect(c, CGRectMake(0, 0, box, box));
   CGFloat fitH = roundf(box * (sz.height / sz.width));
   CGFloat fitY = roundf((box - fitH) * 0.5f);
   [image drawInRect:CGRectMake(0, fitY, box, fitH)];
   UIImage *sq = UIGraphicsGetImageFromCurrentImageContext();
   UIGraphicsEndImageContext();
   if(sq) image = sq;
  }
  self.artwork.image=image;
  [self applyMusicAmbientGlow:TRDExtractArtworkGlowColor(image) animated:YES];
 }
 if(title.length && ![title isEqualToString:@"Choose your music"] && ![title isEqualToString:self.lastHudBannerSong]){
  BOOL hadPrevious = (self.lastHudBannerSong.length > 0);
  self.lastHudBannerSong = title;
  NSDictionary *qSnap = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/last-queue.plist"];
  NSArray *qTr = [qSnap[@"tracks"] isKindOfClass:[NSArray class]] ? qSnap[@"tracks"] : @[];
  NSInteger qI = [qSnap[@"index"] isKindOfClass:[NSNumber class]] ? [qSnap[@"index"] integerValue] : 0;
  NSString *rVid = @"", *rThumb = @"";
  if(qI >= 0 && qI < (NSInteger)qTr.count && [qTr[qI] isKindOfClass:[NSDictionary class]]){
   rVid = qTr[qI][@"videoId"] ?: @"";
   rThumb = qTr[qI][@"thumbnail"] ?: @"";
  }
  TRDRecordRecentTrack(title, newArtist, rVid, rThumb, self.mediaDuration);
  [self refreshFavoriteHeartState];
  if(hadPrevious && !self.musicDeck){
   [self showFloatingTrackBanner:newSong artist:newArtist artwork:self.artwork.image badge:badgeText];
  }
 }
 if(title.length && ![title isEqualToString:@"Choose your music"]){
  [self fetchLiveLyricsForTitle:title artist:artist];
 }
 if(self.musicDeck){
  BOOL playingNow = (self.mediaRate > 0.05 || (self.radioPlayer && self.radioPlayer.rate > 0.05));
  [self.musicDeck updateNowPlayingTitle:newSong artist:newArtist artwork:self.artwork.image glow:(self.musicGlowColor ?: TRDAccent()) duration:self.mediaDuration playing:playingNow];
 }
 if(self.audioBars){
  self.audioBars.activePlayback = (self.mediaRate > 0.05 || (self.radioPlayer && self.radioPlayer.rate > 0.05));
 }
 self.artPlaceholder.hidden=self.focused||self.artwork.image!=nil;
}
-(void)releaseArtwork{self.artwork.image=nil;self.artworkData=nil;self.artworkLen=0;self.artworkSig=0;self.artPlaceholder.hidden=self.focused;}
-(void)didReceiveMemoryWarning{[super didReceiveMemoryWarning];self.memoryWarnings++;[self releaseArtwork];[[NSURLCache sharedURLCache]removeAllCachedResponses];[self hideWelcome];[self.settingsSheet dismiss];if(!self.mapMode&&!self.carplayMode&&self.mapWebView){[self teardownMapWebView];}size_t (*relief)(void *, size_t)=(size_t (*)(void *, size_t))dlsym(RTLD_DEFAULT,"malloc_zone_pressure_relief");if(relief)relief(NULL,0);}
-(NSString *)trackTimeString:(double)value{if(!isfinite(value)||value<0)return @"--:--";long long n=(long long)value;return n>=3600?[NSString stringWithFormat:@"%lld:%02lld:%02lld",n/3600,n/60%60,n%60]:[NSString stringWithFormat:@"%lld:%02lld",n/60,n%60];}
-(void)refreshTrackProgress{
 if(self.radioPlayer){
  AVPlayerItem *item=self.radioPlayer.currentItem;
  CMTime dur=item?item.duration:kCMTimeInvalid;
  CMTime cur=self.radioPlayer.currentTime;
  double durSec=CMTIME_IS_NUMERIC(dur)?CMTimeGetSeconds(dur):0;
  double curSec=CMTIME_IS_NUMERIC(cur)?MAX(0,CMTimeGetSeconds(cur)):0;
  if(isfinite(durSec)&&durSec>0){
   curSec=MIN(curSec,durSec);
   double remSec=MAX(0,durSec-curSec);
   NSString *tStr=[NSString stringWithFormat:@"%@ / %@  •  -%@",[self trackTimeString:curSec],[self trackTimeString:durSec],[self trackTimeString:remSec]];
   if(![self.trackTime.text isEqualToString:tStr])self.trackTime.text=tStr;
   self.trackProgress.progress=MAX(0,MIN(1,curSec/durSec));
   if(self.offlinePlaybackActive){
    NSDictionary *curNP=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    double prevDur=[curNP[MPMediaItemPropertyPlaybackDuration] doubleValue];
    double prevRate=[curNP[MPNowPlayingInfoPropertyPlaybackRate] doubleValue];
    double targetRate=(self.radioPlayer.rate>0)?1.0:0.0;
    if(fabs(prevDur-durSec)>0.5 || fabs(prevRate-targetRate)>0.1){
     NSMutableDictionary *np=[NSMutableDictionary dictionaryWithDictionary:curNP?:@{}];
     np[MPMediaItemPropertyPlaybackDuration]=@(durSec);
     np[MPNowPlayingInfoPropertyElapsedPlaybackTime]=@(curSec);
     np[MPNowPlayingInfoPropertyPlaybackRate]=@(targetRate);
     np[MPNowPlayingInfoPropertyPlaybackQueueCount]=@(MAX((NSUInteger)1,self.offlineTracks.count));
     np[MPNowPlayingInfoPropertyPlaybackQueueIndex]=@(MAX((NSInteger)0,self.offlineTrackIndex));
     [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo=np;
    }
   }
   return;
  }
  if(![self.trackTime.text isEqualToString:@"LIVE STREAM · ON AIR"]){
   self.trackTime.text=@"LIVE STREAM · ON AIR";
   self.trackProgress.progress=1.0;
  }
  return;
 }
 double elapsed=self.hasElapsed?self.mediaElapsed:0;
 if(self.hasElapsed&&self.mediaTimestamp&&self.mediaRate>0){
  elapsed+=MAX(0,-[self.mediaTimestamp timeIntervalSinceNow])*self.mediaRate;
 }
 if(self.mediaDuration>0){
  elapsed=MIN(elapsed,self.mediaDuration);
 }
 double remaining=(self.mediaDuration>0)?MAX(0,self.mediaDuration-elapsed):0;
 NSString *newTime=nil;
 if(self.mediaDuration>0){
  newTime=[NSString stringWithFormat:@"%@ / %@  •  -%@",[self trackTimeString:elapsed],[self trackTimeString:self.mediaDuration],[self trackTimeString:remaining]];
 }else if(self.hasElapsed){
  newTime=[NSString stringWithFormat:@"%@ / --:--",[self trackTimeString:elapsed]];
 }else{
  newTime=@"0:00 / --:--";
 }
 if(![self.trackTime.text isEqualToString:newTime]){
  self.trackTime.text=newTime;
 }
 self.trackProgress.progress=self.mediaDuration>0?MAX(0,MIN(1,elapsed/self.mediaDuration)):0;
 [self updateLiveLyricAtTime:elapsed];
 if(self.musicDeck){
  [self.musicDeck updateLyricsLines:self.syncedLyricsLines atTime:elapsed];
 }
 // Repeat-1 Loop Mode: seamlessly loop current track when within 1.5s of end!
 if([[NSUserDefaults standardUserDefaults] boolForKey:@"TRD_REPEAT_ONE"] && self.mediaRate > 0.05 && self.mediaDuration > 15.0 && elapsed >= (self.mediaDuration - 1.5)){
  static NSTimeInterval sLastLoopSeekAt = 0;
  NSTimeInterval nowL = [NSProcessInfo processInfo].systemUptime;
  if((nowL - sLastLoopSeekAt) > 4.0){
   sLastLoopSeekAt = nowL;
   if(self.radioPlayer){
    [self.radioPlayer seekToTime:kCMTimeZero];
    [self.radioPlayer play];
   } else {
    [@{@"action":@"seek", @"time":@(0.0), @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/ninja-cmd.plist" atomically:YES];
    notify_post("com.codex.trd.ninja.cmd");
   }
  }
 }
 if(self.audioBars){
  self.audioBars.activePlayback = (self.mediaRate > 0.05);
 }
}
-(void)applyEQPreset:(NSString *)presetName{
 if(!presetName.length)return;
 NSString *clean=[presetName hasPrefix:@"TRD "]?[presetName substringFromIndex:4]:presetName;
 NSString *title=[NSString stringWithFormat:@"🎚️ EQ • %@",[clean uppercaseString]];
 [self.driveEQ setTitle:title forState:UIControlStateNormal];
 [self.carplayEQBtn setTitle:title forState:UIControlStateNormal];
 NSString *srcPath=@"/var/mobile/codex-car/sound-source.plist";
 NSMutableDictionary *src=[NSMutableDictionary dictionaryWithContentsOfFile:srcPath]?:[NSMutableDictionary dictionary];
 src[@"preset"]=clean;
 [src writeToFile:srcPath atomically:YES];
 notify_post("com.codex.trd.eqe.apply");
}
-(void)openDriveEQ{
 NSDictionary *src=[NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/sound-source.plist"];
 NSString *cur=src[@"preset"]?:@"Rock";
 TRDSettingsMenu *m=[self settingsMenu:@"🎚️ EQUALIZER & SOUND (EQE)" message:[NSString stringWithFormat:@"Active Preset: TRD %@  •  Tap to apply",cur]];
 NSArray *presets=@[
  @{@"name":@"Rock",@"label":@"🎸 Rock (เบสหนัก แน่น สะใจ - สไตล์ TRD)"},
  @{@"name":@"Dance",@"label":@"💃 Dance / Bass Boost (EDM / Club กระหึ่ม)"},
  @{@"name":@"Pop",@"label":@"🎤 Pop / Vocal (เสียงร้องเด่น ใส ชัดเจน)"},
  @{@"name":@"Jazz",@"label":@"🎷 Jazz (เสียงนุ่มนวล มิติเปิดกว้าง)"},
  @{@"name":@"Classical",@"label":@"🎻 Classical (สมดุล คมชัด เวทีกว้าง)"},
  @{@"name":@"Flat",@"label":@"🎵 Flat (เสียงเดิม ไม่ปรุงแต่ง)"}
 ];
 for(NSDictionary *p in presets){
  NSString *name=p[@"name"],*label=p[@"label"];
  BOOL isCur=[cur caseInsensitiveCompare:name]==NSOrderedSame;
  NSString *rowTitle=isCur?[NSString stringWithFormat:@"✓ %@",label]:label;
  [m addAction:[TRDSettingAction actionWithTitle:rowTitle style:0 handler:^(TRDSettingAction *a){
   [self applyEQPreset:name];
  }]];
 }
 [m addAction:[TRDSettingAction actionWithTitle:@"⚙️ Automatic Sound Profiles..." style:0 handler:^(TRDSettingAction *a){
  [self soundProfileSettings];
 }]];
 [self presentSettingsMenu:m];
}
-(void)toggleSpeedLimit{
 if(self.speedLimit==90)self.speedLimit=120;
 else if(self.speedLimit==120)self.speedLimit=0;
 else self.speedLimit=90;
 NSString *limStr = self.speedLimit>0?[NSString stringWithFormat:@"%ld",(long)self.speedLimit]:@"OFF";
 CGColorRef limCol = (self.speedLimit>0?[UIColor colorWithRed:.95 green:.10 blue:.15 alpha:.9]:[UIColor colorWithWhite:.4 alpha:.6]).CGColor;
 [self.speedLimitBtn setTitle:limStr forState:UIControlStateNormal];
 self.speedLimitBtn.layer.borderColor=limCol;
 [self.homeSpeedoDial.speedLimitBadge setTitle:limStr forState:UIControlStateNormal];
 self.homeSpeedoDial.speedLimitBadge.layer.borderColor=limCol;
 [self.driveSpeedoDial.speedLimitBadge setTitle:limStr forState:UIControlStateNormal];
 self.driveSpeedoDial.speedLimitBadge.layer.borderColor=limCol;
 [self refreshSpeed];
}
-(void)cycleDriveMode{NSInteger next=(TRDTheme+1)%3;[self setThemeNumber:@(next)];}
-(void)toggleDrive{if(self.welcome)[self hideWelcome];if(self.tripSummaryCard){[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideTripSummary) object:nil];[self.tripSummaryCard removeFromSuperview];self.tripSummaryCard=nil;}[self.settingsSheet dismiss];self.mapContainer.hidden=YES;self.tripMode=NO;self.mapMode=NO;self.carplayMode=NO;self.carplayGridMode=NO;if(self.driveMode){self.autoDriveSuppressed=YES;self.movingSince=nil;self.manualDriveActive=NO;[self.driveCar stop];}else{TRDOBDClient *obdCur=[TRDOBDClient sharedClient];BOOL obdOk=(obdCur.isConnected&&obdCur.obdInitialized);double curSpd=obdOk?MAX(0.0,obdCur.currentSpeedKmh):((self.fix&&self.fix.speed>=0)?(self.fix.speed*3.6):0);self.manualDriveActive=(curSpd<15.0);}self.driveMode=!self.driveMode;self.musicMode=NO;self.focused=NO;self.returnTap.enabled=NO;[self.driveButton setTitle:self.driveMode?@"‹ DASHBOARD":@"DRIVE MODE" forState:UIControlStateNormal];[self.view setNeedsLayout];}
-(void)toggleNight{
 NSUserDefaults *prefs=[NSUserDefaults standardUserDefaults];
 if(!self.nightMode){self.dayBrightness=.95;[prefs setDouble:self.dayBrightness forKey:@"dayBrightness"];double nb=[prefs objectForKey:@"TRDNightBrightness"]?[prefs doubleForKey:@"TRDNightBrightness"]:0.08;if(nb<0.04||nb>0.30)nb=0.08;[UIScreen mainScreen].brightness=(CGFloat)nb;self.nightMode=YES;}
 else{[UIScreen mainScreen].brightness=.95;self.nightMode=NO;}
 [prefs setBool:self.nightMode forKey:@"nightMode"];[prefs synchronize];TRDLowLight=self.nightMode;[self applyTheme];[self.nightButton setTitle:self.nightMode?@"DAY MODE":@"NIGHT MODE" forState:UIControlStateNormal];[self syncMapAppearance:NO];
 if(self.homeCarLightBeams){self.homeCarLightBeams.hidden=YES;[self.homeCarLightBeams setNeedsDisplay];}
 if(self.driveCar&&self.driveCar.lightBeams){self.driveCar.lightBeams.hidden=YES;[self.driveCar.lightBeams setNeedsDisplay];}
}
-(void)captureGPSState{}
-(void)restartGPS{[self.gps stopUpdatingLocation];self.fix=nil;self.gpsError=nil;[self startGPS];[self captureGPSState];}
-(void)locationManager:(CLLocationManager *)manager didChangeAuthorizationStatus:(CLAuthorizationStatus)status{if(status==kCLAuthorizationStatusAuthorizedAlways||status==kCLAuthorizationStatusAuthorizedWhenInUse)[self startGPS];[self captureGPSState];}
-(void)startGPS{
 UIDeviceBatteryState bat=[UIDevice currentDevice].batteryState;
 BOOL powered=(bat==UIDeviceBatteryStateCharging||bat==UIDeviceBatteryStateFull);
 if(!powered && [UIApplication sharedApplication].applicationState==UIApplicationStateBackground){
  if([self.gps respondsToSelector:@selector(setAllowsBackgroundLocationUpdates:)])self.gps.allowsBackgroundLocationUpdates=NO;
  [self.gps stopUpdatingLocation];
  return;
 }
 self.gps.pausesLocationUpdatesAutomatically=!powered;
 self.gps.desiredAccuracy=kCLLocationAccuracyBestForNavigation;
 self.gps.distanceFilter=kCLDistanceFilterNone;
 self.gps.activityType=CLActivityTypeAutomotiveNavigation;
 if([self.gps respondsToSelector:@selector(setAllowsBackgroundLocationUpdates:)])self.gps.allowsBackgroundLocationUpdates=powered;
 CLAuthorizationStatus status=[CLLocationManager authorizationStatus];
 if(status==kCLAuthorizationStatusNotDetermined)[self.gps requestWhenInUseAuthorization];
 if(status!=kCLAuthorizationStatusDenied&&status!=kCLAuthorizationStatusRestricted)[self.gps startUpdatingLocation];
}
-(void)refreshClockHud{if(!self.clockHud)return;UIColor *c=TRDAccent();self.clockHud.layer.borderColor=[c colorWithAlphaComponent:.38].CGColor;[self.clockHud viewWithTag:401].backgroundColor=c;UILabel *hudSpeed=(UILabel *)[self.clockHud viewWithTag:402],*hudUnit=(UILabel *)[self.clockHud viewWithTag:403],*hudGps=(UILabel *)[self.clockHud viewWithTag:405],*hudAcc=(UILabel *)[self.clockHud viewWithTag:406],*hudTrip=(UILabel *)[self.clockHud viewWithTag:407];hudSpeed.text=self.speed.text?:@"--";hudSpeed.textColor=self.clock.textColor?:[UIColor whiteColor];hudUnit.textColor=c;hudGps.text=self.gpsStatus.text?:@"WAITING FOR GPS";hudGps.textColor=self.gpsLive?[UIColor colorWithRed:.30 green:self.nightMode?.58:.80 blue:.48 alpha:1]:[UIColor colorWithWhite:self.nightMode?.58:.76 alpha:1];hudAcc.text=(self.fix&&self.fix.horizontalAccuracy>=0)?[NSString stringWithFormat:@"ACCURACY ±%.0f m  •  %@",self.fix.horizontalAccuracy,self.gpsLive?@"SPEED LOCKED":@"NO SPEED VECTOR"]:@"SIGNAL  •  SEARCHING SATELLITES";hudTrip.text=self.trip.seconds>0?[NSString stringWithFormat:@"TRIP  %.2f km  •  MAX %.0f km/h",self.trip.meters/1000.0,self.trip.maximum]:(self.trip.running?@"TRIP  ARMED  •  WAITING FOR GPS":@"TRIP  AUTO  •  WAITING FOR MOVEMENT");hudTrip.textColor=c;}
-(void)refreshSpeed{
 CLAuthorizationStatus auth=[CLLocationManager authorizationStatus];NSDictionary *gps=TRDDriveGPSStatus(self.fix,[NSDate date],auth,self.hadGPSSpeed);BOOL valid=[gps[@"valid"]boolValue];if(valid)self.hadGPSSpeed=YES;
 double fixAge = self.fix ? fabs([[NSDate date] timeIntervalSinceDate:self.fix.timestamp]) : 999.0;
 double rawKmh = (valid && fixAge <= 6.0 && self.fix.speed >= 0) ? (self.fix.speed * 3.6) : 0.0;
 double kmh = (rawKmh < 1.5) ? 0.0 : rawKmh;
 TRDOBDClient *obdSpd = [TRDOBDClient sharedClient];
 BOOL obdLive = (obdSpd.isConnected && obdSpd.obdInitialized);
 if (obdLive) {
  kmh = MAX(0.0, obdSpd.currentSpeedKmh);
 }
 BOOL reliable = (valid && (!self.fix || self.fix.horizontalAccuracy <= 65.0)) || obdLive;
 [self updateEcoScoreForSpeed:kmh valid:(valid || obdLive)];

 // Sync live speed to all custom dials & widgets!
 if(self.homeSpeedoDial) self.homeSpeedoDial.speed = kmh;
 if(self.driveSpeedoDial) self.driveSpeedoDial.speed = kmh;
 if(self.carplayTelemetryWidget && self.carplayTelemetryWidget.speedLabel){
  NSString *cpSpd = [NSString stringWithFormat:@"%.0f", kmh];
  if(![self.carplayTelemetryWidget.speedLabel.text isEqualToString:cpSpd]){
   self.carplayTelemetryWidget.speedLabel.text = cpSpd;
  }
 }

 // Clear manual suppression quickly once vehicle drops below 5 km/h
 if(kmh <= 5.0){
  if(!self.stationarySince) self.stationarySince = [NSDate date];
  if(-[self.stationarySince timeIntervalSinceNow] >= 1.0) self.autoDriveSuppressed = NO;
 }else{
  self.stationarySince = nil;
 }

 BOOL obdInPark = (obdLive && [obdSpd.currentGear isEqualToString:@"P"]);
 BOOL obdInReverse = (obdLive && obdSpd.isReverseGear);

 // 1. AUTO-ENTER DRIVE MODE from HOME when speed >= 20 km/h (snappy: 0.2s on OBD2, 0.5s on GPS)
 if(kmh >= 15.0) self.manualDriveActive = NO;
 if([UIApplication sharedApplication].applicationState==UIApplicationStateActive && !self.driveMode && !self.musicMode && !self.tripMode && !self.mapMode && !self.carplayMode && !self.focused && !self.autoDriveSuppressed && reliable && !obdInPark && !obdInReverse && kmh >= 20.0){
  if(!self.movingSince) self.movingSince = [NSDate date];
  NSTimeInterval enterHold = obdLive ? 0.2 : 0.5;
  if(-[self.movingSince timeIntervalSinceNow] >= enterHold){
   self.movingSince = nil;
   self.parkedSince = nil;
   self.manualDriveActive = NO;
   [self toggleDrive];
   self.manualDriveActive = NO;
  }
 }else{
  self.movingSince = nil;
 }

 // 2. AUTO-RETURN TO DASHBOARD when stopped (0 km/h) or shifted to P (instant on P, 0.6s on OBD2 0 km/h, 1.5s on GPS)
 if(self.driveMode && !self.manualDriveActive && !self.musicMode && !self.tripMode && !self.mapMode && !self.carplayMode){
  BOOL isStopped = obdLive ? (obdInPark || kmh <= 0.5) : ((!valid) || (kmh <= 2.5) || (fixAge > 4.0));
  BOOL clearlyMoving = obdLive ? (!obdInPark && kmh > 3.0) : (valid && fixAge <= 4.0 && kmh > 5.0);
  if(isStopped){
   if(!self.parkedSince) self.parkedSince = [NSDate date];
   NSTimeInterval parkedDuration = -[self.parkedSince timeIntervalSinceNow];
   NSTimeInterval returnHold = obdInPark ? 0.0 : (obdLive ? 0.6 : 1.5);
   if(parkedDuration >= returnHold){
    self.parkedSince = nil;
    self.movingSince = nil;
    self.driveMode = NO;
    self.manualDriveActive = NO;
    self.autoDriveSuppressed = NO;
    self.focused = NO;
    self.returnTap.enabled = NO;
    self.song.numberOfLines = 1;
    self.heading.hidden = NO;
    self.owner.hidden = NO;
    [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
    [self.driveCar stop];
    [self.driveButton setTitle:@"DRIVE MODE" forState:UIControlStateNormal];
    [self.view setNeedsLayout];
   }
  }else if(clearlyMoving){
   // Only cancel stop timer once clearly rolling again; ignore 0.6-3.0 km/h crawl jitter
   self.parkedSince = nil;
  }
 }else{
  self.parkedSince = nil;
 }
 self.gpsLive=valid;
 static double prevEcoKmh = -1.0;
 static NSTimeInterval prevEcoTime = 0.0;
 static double filteredDvDt = 0.0;
 static NSTimeInterval prevPowerMeterAt = 0.0;
 NSTimeInterval nowEcoTime = [NSDate timeIntervalSinceReferenceDate];
 if(prevEcoTime <= 0){
  prevEcoKmh = kmh;
  prevEcoTime = nowEcoTime;
 }else{
  double sampleDt = nowEcoTime - prevEcoTime;
  if(sampleDt >= 0.35){
   if(sampleDt < 4.0 && prevEcoKmh >= 0){
    double rawDvDt = (kmh - prevEcoKmh) / sampleDt;
    filteredDvDt += (rawDvDt - filteredDvDt) * 0.45;
   }else{
    filteredDvDt = 0.0;
   }
   prevEcoKmh = kmh;
   prevEcoTime = nowEcoTime;
  }
 }
 double rawHVkw = obdLive ? ((obdSpd.hvPackVoltage > 50.0 ? obdSpd.hvPackVoltage : 201.6) * obdSpd.hvPackCurrent / 1000.0) : 0.0;
 static double filteredHVkw = 0.0;
 static double filteredRPM = 0.0;
 if(obdLive){
  filteredHVkw += (rawHVkw - filteredHVkw) * 0.48;
  filteredRPM += ((double)obdSpd.engineRPM - filteredRPM) * 0.55;
 }else{
  filteredHVkw = 0.0;
  filteredRPM = 0.0;
 }
 double liveHVkw = filteredHVkw;
 NSInteger smoothRPM = (NSInteger)llround(filteredRPM);
 BOOL instantBraking = obdLive ? ((obdSpd.brakeSensorLive && obdSpd.brakePedalPressed) || (liveHVkw < -0.9 && smoothRPM < 1350) || obdSpd.regenBrakingPowerKW > 0.6 || filteredDvDt < -2.0) : (filteredDvDt < -2.0);
 BOOL instantAccel = obdLive ? (smoothRPM > 1850 || liveHVkw > 12.0 || filteredDvDt > 2.2) : (filteredDvDt > 2.2);
 if(self.hybridEcoBar&&!self.hybridEcoBar.hidden){
  double curSpeed=(valid||obdLive)?kmh:0;
  [self.hybridEcoBar updateWithOBDPowerKW:liveHVkw hasOBD:obdLive engineRPM:smoothRPM speed:curSpeed isBraking:instantBraking isAccelerating:instantAccel];
 }
 // Continuous Prius HSI scale: -1.0..-0.46 = CHG, -0.46..+0.36 = ECO, +0.36..+1.0 = PWR
 static double smoothedPowerRatio = -0.46;
 static double renderedPowerRatio = -99.0;
 NSTimeInterval meterDt = (prevPowerMeterAt > 0) ? MAX(0.05, MIN(1.2, nowEcoTime - prevPowerMeterAt)) : 0.25;
 prevPowerMeterAt = nowEcoTime;
 double targetRatio = -0.46;
 if(obdLive){
  BOOL highICE = (smoothRPM >= 1850);
  if(instantBraking && !highICE){
   double regenKW = MAX(fabs(MIN(0.0, liveHVkw)), obdSpd.regenBrakingPowerKW);
   if(regenKW < 0.5 && filteredDvDt < -2.0) regenKW = MIN(18.0, fabs(filteredDvDt) * 3.0);
   targetRatio = MAX(-0.98, -0.48 - (regenKW / 22.0) * 0.50);
  }else{
   double engineKW = (smoothRPM > 950) ? ((smoothRPM - 950) / 85.0) : 0.0;
   double evAssistKW = (liveHVkw > 0.0) ? liveHVkw : 0.0;
   double accelBonusKW = (filteredDvDt > 1.5 && kmh > 3.0) ? MIN(8.0, filteredDvDt * 1.4) : 0.0;
   double demandKW = evAssistKW + engineKW + accelBonusKW;
   if(demandKW <= 17.0){
    targetRatio = -0.46 + (demandKW / 17.0) * 0.82;
   }else{
    targetRatio = MIN(0.98, 0.36 + ((demandKW - 17.0) / 28.0) * 0.62);
   }
  }
 }else{
  if(instantBraking) targetRatio = -0.78;
  else if(instantAccel) targetRatio = MIN(0.90, 0.48 + MAX(0.0, filteredDvDt - 2.0) * 0.08);
  else if(kmh > 2.0) targetRatio = MIN(0.32, -0.42 + (kmh / 110.0) * 0.72);
 }
 double tau = (targetRatio > smoothedPowerRatio) ? 0.30 : 0.52;
 double alpha = 1.0 - exp(-meterDt / tau);
 smoothedPowerRatio += (targetRatio - smoothedPowerRatio) * alpha;
 if(fabs(smoothedPowerRatio - targetRatio) < 0.004) smoothedPowerRatio = targetRatio;
 if(self.drivePowerMeter&&!self.drivePowerMeter.hidden){
  self.drivePowerMeter.powerRatio = (CGFloat)smoothedPowerRatio;
  self.drivePowerMeter.engineRPM = obdLive ? smoothRPM : 0;
  self.drivePowerMeter.mg2RPM = obdLive ? obdSpd.mg2RPM : 0;
  self.drivePowerMeter.coolantC = obdLive ? obdSpd.coolantTempC : 0.0;
  self.drivePowerMeter.hvKW = liveHVkw;
  self.drivePowerMeter.fuelLiters = obdSpd.fuelRemainingLiters;
  self.drivePowerMeter.avgKmL = [self effectiveFuelKmPerL];
  self.drivePowerMeter.rangeKm = [self estimatedRangeKmForFuelLiters:obdSpd.fuelRemainingLiters];
  self.drivePowerMeter.obdLive = obdLive;
  if(fabs(smoothedPowerRatio - renderedPowerRatio) >= 0.008 || (self.ticks % 2 == 0)){
   renderedPowerRatio = smoothedPowerRatio;
   [self.drivePowerMeter setNeedsDisplay];
  }
 }
 if(self.driveCar&&!self.driveCar.hidden){
  [self.driveCar updateEnergyWithSpeed:(self.driveMode&&!self.calmDrive&&(valid||obdLive)?kmh:0)
                             engineRPM:obdLive?smoothRPM:0
                             hvCurrent:obdLive?obdSpd.hvPackCurrent:0.0
                                 hvSOC:obdLive?obdSpd.hybridBatterySOC:60.0
                             isBraking:instantBraking
                                    dt:meterDt];
 }
 if(self.driveSpeedoDial&&!self.driveSpeedoDial.hidden){
  BOOL evNow = (!obdLive || smoothRPM < 100);
  CGFloat fFrac = obdLive && obdSpd.hasLiveFuelLevel ? (CGFloat)(obdSpd.fuelLevelPercent / 100.0) : 0.55;
  if(fabs(self.driveSpeedoDial.powerRatio - (CGFloat)smoothedPowerRatio) >= 0.015 ||
     self.driveSpeedoDial.evActive != evNow ||
     fabs(self.driveSpeedoDial.fuelRatio - fFrac) >= 0.03){
   self.driveSpeedoDial.powerRatio = (CGFloat)smoothedPowerRatio;
   self.driveSpeedoDial.evActive = evNow;
   self.driveSpeedoDial.fuelRatio = fFrac;
   self.driveSpeedoDial.hasFuel = (obdLive && obdSpd.hasLiveFuelLevel);
   [self.driveSpeedoDial setNeedsDisplay];
  }
 }
 if(self.drive3DGrid&&!self.drive3DGrid.hidden){
  BOOL gridMoving = (kmh > 1.2 || smoothRPM > 950 || fabs(smoothedPowerRatio + 0.46) > 0.08);
  self.drive3DGrid.powerRatio = (CGFloat)smoothedPowerRatio;
  self.drive3DGrid.isMoving = gridMoving;
  if(gridMoving){
   CGFloat pace = MAX(0.10, MIN(0.55, (kmh / 140.0) * 0.32 + MAX(0.0, (CGFloat)smoothedPowerRatio + 0.46) * 0.22));
   CGFloat dir = (smoothedPowerRatio < -0.48) ? -0.65 : 1.0;
   self.drive3DGrid.flowPhase = fmod(self.drive3DGrid.flowPhase + dir * pace * (CGFloat)meterDt * 2.2 + 10.0, 1.0);
   [self.drive3DGrid setNeedsDisplay];
  }
 }
 if(self.flowBeamLine&&!self.flowBeamLine.hidden){
  UIColor *beamCol = (smoothedPowerRatio > 0.36) ? [UIColor colorWithRed:1.0 green:0.32 blue:0.28 alpha:1]
                    : ((smoothedPowerRatio < -0.48) ? [UIColor colorWithRed:0.0 green:0.88 blue:1.0 alpha:1]
                                                    : [UIColor colorWithRed:0.25 green:0.95 blue:0.55 alpha:1]);
  self.flowBeamLine.backgroundColor = [beamCol colorWithAlphaComponent:0.35];
  UIView *fDot = self.flowBeamLine.subviews.firstObject;
  CGFloat lineW = self.flowBeamLine.bounds.size.width;
  if(fDot && fDot.tag != 831 && lineW > 20.0){
   CGFloat normPos = MAX(0.0, MIN(1.0, (CGFloat)((smoothedPowerRatio + 1.0) * 0.5)));
   fDot.backgroundColor = beamCol;
   fDot.frame = CGRectMake((lineW - 8.0) * normPos, -3, 8, 8);
  }
 }
 NSString *newSpeed=[NSString stringWithFormat:@"%.0f",kmh];
 if(![self.speed.text isEqualToString:newSpeed]){
  self.speed.text=newSpeed;
  [CATransaction begin];[CATransaction setDisableActions:YES];self.progress.strokeEnd=(valid||obdLive)?MIN(1,kmh/180.0):0;[CATransaction commit];
 }
 
 BOOL overSpeed=(self.speedLimit>0&&(valid||obdLive)&&kmh>(self.speedLimit+0.5));
 static BOOL sLastOverSpeed = NO;
 if(overSpeed){
  self.speed.textColor=[UIColor colorWithRed:1.0 green:0.18 blue:0.18 alpha:1.0];
  self.speedLimitBtn.backgroundColor=[UIColor colorWithRed:1.0 green:0.18 blue:0.18 alpha:0.95];
  if(!self.lastSpeedWarnDate||-[self.lastSpeedWarnDate timeIntervalSinceNow]>=12.0){
   self.lastSpeedWarnDate=[NSDate date];
   AudioServicesPlaySystemSound(1052);
  }
 }else{
  self.speed.textColor=self.clock.textColor?:[UIColor whiteColor];
  self.speedLimitBtn.backgroundColor=(self.speedLimit>0)?[UIColor colorWithRed:.85 green:.05 blue:.10 alpha:.18]:[UIColor colorWithWhite:.2 alpha:.2];
 }
 if(overSpeed != sLastOverSpeed){
  sLastOverSpeed = overSpeed;
  UIColor *limBg = overSpeed ? [UIColor colorWithRed:0.96 green:0.12 blue:0.16 alpha:0.96] : ((self.speedLimit>0)?[UIColor colorWithRed:.85 green:.05 blue:.10 alpha:.18]:[UIColor colorWithWhite:.2 alpha:.2]);
  UIColor *spdCol = overSpeed ? [UIColor colorWithRed:1.0 green:0.28 blue:0.30 alpha:1.0] : [UIColor whiteColor];
  for(TRDAnalogSpeedoDial *dial in @[self.homeSpeedoDial ?: [NSNull null], self.driveSpeedoDial ?: [NSNull null]]){
   if(![dial isKindOfClass:[TRDAnalogSpeedoDial class]]) continue;
   dial.speedLabel.textColor = spdCol;
   dial.speedLimitBadge.backgroundColor = limBg;
   dial.speedLimitBadge.layer.shadowColor = [UIColor colorWithRed:1.0 green:0.15 blue:0.20 alpha:1.0].CGColor;
   dial.speedLimitBadge.layer.shadowOpacity = overSpeed ? 0.90 : 0.0;
   dial.speedLimitBadge.layer.shadowRadius = overSpeed ? 10.0 : 0.0;
   dial.speedLimitBadge.layer.shadowOffset = CGSizeZero;
  }
  UIView *hLeft = [self.view viewWithTag:790];
  if(hLeft){
   hLeft.layer.borderColor = overSpeed ? [UIColor colorWithRed:1.0 green:0.20 blue:0.24 alpha:0.85].CGColor : [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
   hLeft.layer.shadowColor = [UIColor colorWithRed:1.0 green:0.15 blue:0.20 alpha:1.0].CGColor;
   hLeft.layer.shadowOpacity = overSpeed ? 0.45 : 0.0;
   hLeft.layer.shadowRadius = overSpeed ? 14.0 : 0.0;
   hLeft.layer.shadowOffset = CGSizeZero;
  }
 }

 // Real-time OBD2 safety & low-fuel alert banner
 NSString *obdWarn = nil;
 if([[NSProcessInfo processInfo] respondsToSelector:@selector(thermalState)]){
  NSProcessInfoThermalState ts = [[NSProcessInfo processInfo] thermalState];
  if(ts >= NSProcessInfoThermalStateSerious){
   obdWarn = @"🔥 iPad ร้อนสูง: เปิดโหมดลดภาระชิป A7 อัตโนมัติ";
  }
 }
 if(!obdWarn && obdLive){
  if(obdSpd.coolantTempC >= 98.0) obdWarn = [NSString stringWithFormat:@"⚠️ น้ำหล่อเย็นเครื่องยนต์ร้อนสูง: %.0f°C", obdSpd.coolantTempC];
  else if(obdSpd.inverterTempC >= 70.0) obdWarn = [NSString stringWithFormat:@"⚠️ อินเวอร์เตอร์ไฮบริดร้อนสูง: %.0f°C", obdSpd.inverterTempC];
  else if(obdSpd.hvBatteryTempC >= 42.0) obdWarn = [NSString stringWithFormat:@"⚠️ แบตเตอรี่ HV เริ่มร้อน: %.0f°C (เปิดแอร์ช่วยระบาย)", obdSpd.hvBatteryTempC];
  else if(obdSpd.hvBlockMaxV > 1.0 && (obdSpd.hvBlockMaxV - obdSpd.hvBlockMinV) >= 0.30) obdWarn = [NSString stringWithFormat:@"⚠️ แรงดันแบต HV 14 บล็อกต่างกัน ΔV %.2fV", (obdSpd.hvBlockMaxV - obdSpd.hvBlockMinV)];
  else if(obdSpd.auxBatteryVoltage > 5.0 && obdSpd.auxBatteryVoltage < 11.7) obdWarn = [NSString stringWithFormat:@"🔋 แบตเตอรี่ 12V อ่อน: %.2fV", obdSpd.auxBatteryVoltage];
  else if(obdSpd.fuelRemainingLiters > 0.2 && obdSpd.fuelRemainingLiters <= 7.0){
   double estKm = [self estimatedRangeKmForFuelLiters:obdSpd.fuelRemainingLiters];
   obdWarn = [NSString stringWithFormat:@"⛽ น้ำมันใกล้หมด: %.1f L (~%.0f กม.) ควรเติมน้ำมัน", obdSpd.fuelRemainingLiters, estKm];
  }
 }
 if(obdWarn){
  BOOL wasHidden = (!self.obdAlertBanner || self.obdAlertBanner.hidden);
  if(!self.obdAlertBanner){
   self.obdAlertBanner = [[UILabel alloc] init];
   self.obdAlertBanner.backgroundColor = [UIColor colorWithRed:0.85 green:0.10 blue:0.12 alpha:0.94];
   self.obdAlertBanner.textColor = [UIColor whiteColor];
   self.obdAlertBanner.font = [UIFont boldSystemFontOfSize:13.5];
   self.obdAlertBanner.textAlignment = NSTextAlignmentCenter;
   self.obdAlertBanner.layer.cornerRadius = 17;
   self.obdAlertBanner.layer.masksToBounds = YES;
   self.obdAlertBanner.layer.borderWidth = 1.5;
   self.obdAlertBanner.layer.borderColor = [UIColor colorWithRed:1.0 green:0.55 blue:0.20 alpha:0.95].CGColor;
   [self.view addSubview:self.obdAlertBanner];
  }
  if(![self.obdAlertBanner.text isEqualToString:obdWarn]){
   self.obdAlertBanner.text = obdWarn;
  }
  if(wasHidden){
   self.obdAlertBanner.hidden = NO;
   [self.view setNeedsLayout];
  }
  if(!self.lastOBDWarnDate || -[self.lastOBDWarnDate timeIntervalSinceNow] >= 30.0){
   self.lastOBDWarnDate = [NSDate date];
   AudioServicesPlaySystemSound(1052);
  }
 }else if(self.obdAlertBanner && !self.obdAlertBanner.hidden){
  self.obdAlertBanner.hidden = YES;
  [self.view setNeedsLayout];
 }
 NSString *newStatus=gps[@"label"];
 if(![self.gpsStatus.text isEqualToString:newStatus]){
  self.gpsStatus.text=newStatus;self.gpsStatus.adjustsFontSizeToFitWidth=YES;self.gpsStatus.minimumScaleFactor=.75;self.gpsStatus.textColor=valid?[UIColor colorWithRed:.30 green:self.nightMode?.58:.8 blue:.48 alpha:1]:[UIColor colorWithRed:self.nightMode?.72:.95 green:self.nightMode?.5:.66 blue:.24 alpha:1];
 }
 [self refreshClockHud];
}
-(void)playRadio:(NSString *)url name:(NSString *)name{
 NSUInteger gen=++self.radioGeneration;
 self.offlinePlaybackActive=NO;
 [[NSNotificationCenter defaultCenter]removeObserver:self name:AVPlayerItemDidPlayToEndTimeNotification object:nil];
 if(self.radioPlayer){
  [self.radioPlayer pause];
  [self.radioPlayer replaceCurrentItemWithPlayerItem:nil];
  self.radioPlayer=nil;
 }
 if(!url.length){
  [self setCarDashRemoteControlEnabled:NO];
  self.currentRadioStation=nil;
  self.currentRadioURL=nil;
  self.song.text=@"Radio stopped";
  self.artist.text=@"Tap RADIO to select station";
  [self refreshNowPlaying];
  [self refreshTransportState];
  [self refreshMini];
  return;
 }

 [self setCarDashRemoteControlEnabled:YES];
 self.currentRadioStation=name;
 self.currentRadioURL=url;
 self.song.text=[NSString stringWithFormat:@"[CONNECTING...] %@", name];
 self.artist.text=@"Buffering live stream...";
 self.sourceBadge.text=@"RADIO";
 [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo=@{
  MPMediaItemPropertyTitle:name?:@"Live Radio",
  MPMediaItemPropertyArtist:@"PRIUS TRD • Live Radio",
  MPNowPlayingInfoPropertyPlaybackRate:@(1.0)
 };
 [self refreshTransportState];
 [self refreshMini];

 static dispatch_queue_t radioQueue;
 static dispatch_once_t radioOnce;
 dispatch_once(&radioOnce,^{
  radioQueue=dispatch_queue_create("com.codex.trd.radio",DISPATCH_QUEUE_SERIAL);
 });
 NSString *urlCopy=[url copy];
 __weak Dashboard *weak=self;
 dispatch_async(radioQueue,^{
  Dashboard *v=weak;
  if(!v||gen!=v.radioGeneration)return;

  // 1. Explicitly pause external music / YouTube players ONLY when CarDash wasn't already NowPlaying owner
  notify_post("com.codex.trd.youtube.pause");
  notify_post("com.codex.trd.music.pause");

  // 2. Configure exclusive AVAudioSession (NO MixWithOthers!) off the main thread
  AVAudioSession *session=[AVAudioSession sharedInstance];
  NSError *sErr=nil;
  [session setCategory:AVAudioSessionCategoryPlayback error:&sErr];
  [session setActive:YES error:&sErr];

  v=weak;
  if(!v||gen!=v.radioGeneration)return;

  NSURL *streamURL=[NSURL URLWithString:urlCopy];
  if(!streamURL)return;
  AVPlayerItem *item=[AVPlayerItem playerItemWithURL:streamURL];
  item.canUseNetworkResourcesForLiveStreamingWhilePaused=NO;
  if(@available(iOS 10.0, *))item.preferredForwardBufferDuration=2.0;

  dispatch_async(dispatch_get_main_queue(),^{
   Dashboard *d=weak;
   if(!d||gen!=d.radioGeneration)return;
   AVPlayer *player=[AVPlayer playerWithPlayerItem:item];
   if(@available(iOS 10.0, *))player.automaticallyWaitsToMinimizeStalling=YES;
   d.radioPlayer=player;
   [d.radioPlayer play];
   [d refreshTransportState];
   [d refreshMini];
  });
 });
}
-(void)openRadioStationsMenu{
 TRDSettingsMenu *m=[self settingsMenu:@"RADIO & MUSIC BROADCAST" message:@"Thai Non-Stop Music (Top) & UK/Inter Streams"];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇹🇭 COOL Fahrenheit 93 (เพลงไทยเพราะๆ อันดับ 1)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://coolism-web.cdn.byteark.com/;stream/1" name:@"COOL Fahrenheit 93 (Thai Pop)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇹🇭 Green Wave 106.5 (เพลงไทยฟังสบาย)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://atimevideo.smartclick.co.th/live/greenlive.sdp/chunklist.m3u8" name:@"Green Wave 106.5 (Easy Listening)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇹🇭 EFM 94 (เพลงไทยฮิตต่อเนื่อง)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://atimevideo.smartclick.co.th/live/efmlive.sdp/chunklist.m3u8" name:@"EFM 94 (Thai Hits)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇹🇭 Flex 104.5 (เพลงไทย & สากลฮิต)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://streaming.flexconnect.net/voiceflex/voiceflex/playlist.m3u8" name:@"Flex 104.5 (Modern Hits)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇹🇭 ลูกทุ่งเน็ตเวิร์ก 90 (ลูกทุ่งฮิตต่อเนื่อง)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"http://radio11.plathong.net:8896/;stream.mp3" name:@"ลูกทุ่งเน็ตเวิร์ก 90"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Met 107 (Bangkok English Hits)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"http://rstream.mcot.net:8000/fm107" name:@"Met 107 (English Hits)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Capital UK (Top 40 Pop & Hits)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/CapitalUK" name:@"Capital UK (Top 40 Hits)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Capital XTRA UK (Hip-Hop, R&B & Urban)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/CapitalXTRANational" name:@"Capital XTRA UK (Hip-Hop & R&B)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Capital Dance UK (Electronic & Club)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/CapitalDance" name:@"Capital Dance UK (Electronic & Club)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Heart UK (Pop & Feel-Good Variety)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/HeartLondon" name:@"Heart UK (Pop & Variety)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Heart 80s UK (Classic 80s Hits)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/Heart80s" name:@"Heart 80s UK (Classic 80s)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Heart Dance UK (Dance Classics & Party)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/HeartDance" name:@"Heart Dance UK (Dance Classics)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Smooth Radio UK (Relaxing Pop & Soul)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/SmoothUK" name:@"Smooth Radio UK (Relaxing Pop)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Smooth Chill UK (Ambient & Night Drive)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/SmoothChill" name:@"Smooth Chill UK (Ambient Chill)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Gold UK (60s, 70s & 80s Greatest Hits)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/Gold" name:@"Gold UK (Greatest Hits)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Radio X UK (British Indie & Rock)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/RadioXLondon" name:@"Radio X UK (British Indie & Rock)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🇬🇧 Classic FM UK (Soundtracks & Classics)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"https://media-ssl.musicradio.com/ClassicFM" name:@"Classic FM UK (Soundtracks & Classics)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🎷 Jazz Radio Paris (Smooth Jazz & Lounge)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:@"http://jazz-wr01.ice.infomaniak.ch/jazz-wr01-128.mp3" name:@"Jazz Radio Paris (Smooth Jazz)"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"⏹️ Stop Radio (หยุดวิทยุ)" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:nil name:nil];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🎵 Open audioNINJA / YouTube" style:0 handler:^(TRDSettingAction *a){
  [self playRadio:nil name:nil];
  [self openMusic];
 }]];
 [self presentSettingsMenu:m];
}
-(void)callNumber:(NSString *)num{
 NSString *clean=[[num componentsSeparatedByCharactersInSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789*#+"] invertedSet]] componentsJoinedByString:@""];
 if(!clean.length)return;
 NSURL *url=[NSURL URLWithString:[NSString stringWithFormat:@"tel://%@",clean]];
 [[UIApplication sharedApplication] openURL:url];
}
-(void)promptCustomCall{
 UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"DIAL NUMBER" message:@"ใส่เบอร์โทรศัพท์ที่ต้องการโทรออก" preferredStyle:UIAlertControllerStyleAlert];
 [alert addTextFieldWithConfigurationHandler:^(UITextField *textField){
  textField.placeholder=@"เช่น 0812345678 หรือ 191";
  textField.keyboardType=UIKeyboardTypePhonePad;
 }];
 [alert addAction:[UIAlertAction actionWithTitle:@"โทรออก (Call)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
  NSString *num=alert.textFields.firstObject.text;
  if(num.length)[self callNumber:num];
 }]];
 [alert addAction:[UIAlertAction actionWithTitle:@"ยกเลิก (Cancel)" style:UIAlertActionStyleCancel handler:nil]];
 [self presentViewController:alert animated:YES completion:nil];
}
-(void)showPhoneContinuityGuide{
 TRDSettingsMenu *m=[self settingsMenu:@"HOW TO RECEIVE CALLS" message:@"วิธีเปิดรับสายโทรศัพท์จาก iPhone เข้า iPad:\n\n1. บน iPhone: เข้า Settings > Phone > 'Calls on Other Devices' แล้วเปิด 'Allow Calls on PeePut's iPad'\n\n2. บน iPad: เข้า Settings > FaceTime แล้วเปิด 'Calls from iPhone'\n\nเมื่อมีคนโทรเข้ามือถือ หน้าจอ iPad บนรถจะดังขึ้นพร้อมปุ่มรับสายทันที คุยผ่านไมค์ iPad และเสียงออกลำโพงรถยนต์ได้เลย!"];
 [m addAction:[TRDSettingAction actionWithTitle:@"⚙️ Open iPad Settings (เปิดตั้งค่า)" style:0 handler:^(TRDSettingAction *a){
  [self send:@"com.apple.Preferences"];
 }]];
 [self presentSettingsMenu:m];
}
-(void)openPhoneMenu{
 TRDSettingsMenu *m=[self settingsMenu:@"📞 PHONE & EMERGENCY" message:@"Make phone calls, emergency speed dial and FaceTime Audio"];
 [m addAction:[TRDSettingAction actionWithTitle:@"🔢 Dial Number (พิมพ์เบอร์โทรออก)" style:0 handler:^(TRDSettingAction *a){
  [self promptCustomCall];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🚨 191 - เหตุด่วนเหตุร้าย (Police Emergency)" style:0 handler:^(TRDSettingAction *a){
  [self callNumber:@"191"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🚑 1669 - หน่วยกู้ชีพ / รถพยาบาล (Ambulance)" style:0 handler:^(TRDSettingAction *a){
  [self callNumber:@"1669"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🚓 1193 - ตำรวจทางหลวง (Highway Police)" style:0 handler:^(TRDSettingAction *a){
  [self callNumber:@"1193"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🚗 1543 - กู้ภัยทางด่วน กทพ. (Expressway Help)" style:0 handler:^(TRDSettingAction *a){
  [self callNumber:@"1543"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"📻 1137 - จส.100 ข่าวจราจร (JS100)" style:0 handler:^(TRDSettingAction *a){
  [self callNumber:@"1137"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"📞 Open FaceTime Audio / Contacts" style:0 handler:^(TRDSettingAction *a){
  [self send:@"com.apple.facetime"];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"ℹ️ วิธีตั้งค่ารับสายจาก iPhone เข้า iPad" style:0 handler:^(TRDSettingAction *a){
  [self showPhoneContinuityGuide];
 }]];
 [self presentSettingsMenu:m];
}
-(void)switchTripSummaryToThis{
  [self showTripSummaryWithTab:0];
}
-(void)switchTripSummaryToDaily{
  [self showTripSummaryWithTab:1];
}
-(void)showTripSummary{
  [self showTripSummaryWithTab:0];
}
-(void)showTripSummaryWithTab:(NSInteger)tabIndex{
  [self syncTripSlotsDelta:YES];
  if(self.welcome)[self hideWelcome];
  if(!self.trip) self.trip=[TRDTrip new];
  [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
  if(self.driveMode||self.carplayMode||self.tripMode||self.mapMode||self.focused){
   [self homePage];
  }
  if(self.tripSummaryCard){
   [self.tripSummaryCard removeFromSuperview];
   self.tripSummaryCard=nil;
  }
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideTripSummary) object:nil];
  self.activeSummaryTab = (tabIndex == 1) ? 1 : 0;

  CGFloat w=self.view.bounds.size.width;
  CGFloat h=self.view.bounds.size.height;
  if(w<=0) w=1024;
  if(h<=0) h=768;

  // 1. 100% SOLID FULL-SCREEN BACKDROP OVERLAY (Completely conceals dashboard: ZERO bleed-through)
  UIView *fullOverlay=[[UIView alloc]initWithFrame:CGRectMake(0,0,w,h)];
  fullOverlay.backgroundColor=[UIColor colorWithRed:0.024 green:0.031 blue:0.043 alpha:1.0];
  fullOverlay.opaque=YES;
  fullOverlay.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;

  // 2. EXECUTIVE DIALOG CARD (880 x 630 px)
  CGFloat cardW=880;
  CGFloat cardH=630;
  CGFloat cardX=(w-cardW)/2;
  CGFloat cardY=(h-cardH)/2;
  UIView *card=[[UIView alloc]initWithFrame:CGRectMake(cardX,cardY,cardW,cardH)];
  card.backgroundColor=[UIColor colorWithRed:0.055 green:0.067 blue:0.095 alpha:1.0];
  card.layer.cornerRadius=18;
  card.layer.borderWidth=1.5;
  card.layer.borderColor=[UIColor colorWithRed:0.92 green:0.12 blue:0.18 alpha:0.90].CGColor;
  card.clipsToBounds=YES;

  // Red top accent bar
  UIView *topGlow=[[UIView alloc]initWithFrame:CGRectMake(0,0,cardW,4)];
  topGlow.backgroundColor=[UIColor colorWithRed:0.95 green:0.12 blue:0.18 alpha:1.0];
  [card addSubview:topGlow];

  // Header Title
  UILabel *title=[[UILabel alloc]initWithFrame:CGRectMake(24,12,410,26)];
  title.font=[UIFont boldSystemFontOfSize:19];
  title.textColor=[UIColor colorWithRed:0.98 green:0.15 blue:0.20 alpha:1.0];
  title.text=@"PRIUS TRD SPORTIVO  •  TRIP SUMMARY";
  [card addSubview:title];

  // Header Subtitle (Date & Engine Status)
  NSDateFormatter *df=[[NSDateFormatter alloc]init];
  [df setDateFormat:@"d MMM yyyy • HH:mm"];
  NSString *timeStr=[df stringFromDate:[NSDate date]]?:@"";
  UILabel *hdrSub=[[UILabel alloc]initWithFrame:CGRectMake(24,40,420,20)];
  hdrSub.font=[UIFont boldSystemFontOfSize:13.0];
  hdrSub.textColor=[UIColor colorWithWhite:0.78 alpha:1.0];
  BOOL isUnplugged = ([UIDevice currentDevice].batteryState == UIDeviceBatteryStateUnplugged);
  hdrSub.text=[NSString stringWithFormat:@"%@  •  %@", timeStr, isUnplugged ? @"ENGINE SHUTDOWN • สรุปทริป" : @"สถิติทริป & ประวัติสะสมรายวัน (.plist)"];
  [card addSubview:hdrSub];

  // Top-right Segmented Tabs: [ทริปรอบนี้] | [รายวัน/สัปดาห์/เดือน]
  UIButton *tabThis = [UIButton buttonWithType:UIButtonTypeCustom];
  tabThis.frame = CGRectMake(cardW - 418, 14, 152, 38);
  tabThis.layer.cornerRadius = 10;
  tabThis.layer.borderWidth = 1.2;
  [tabThis setTitle:@"📍 ทริปรอบนี้" forState:UIControlStateNormal];
  tabThis.titleLabel.font = [UIFont boldSystemFontOfSize:13.5];
  [tabThis addTarget:self action:@selector(switchTripSummaryToThis) forControlEvents:UIControlEventTouchUpInside];
  [card addSubview:tabThis];

  UIButton *tabDaily = [UIButton buttonWithType:UIButtonTypeCustom];
  tabDaily.frame = CGRectMake(cardW - 258, 14, 194, 38);
  tabDaily.layer.cornerRadius = 10;
  tabDaily.layer.borderWidth = 1.2;
  [tabDaily setTitle:@"📅 รายวัน / สัปดาห์ / เดือน" forState:UIControlStateNormal];
  tabDaily.titleLabel.font = [UIFont boldSystemFontOfSize:13.5];
  [tabDaily addTarget:self action:@selector(switchTripSummaryToDaily) forControlEvents:UIControlEventTouchUpInside];
  [card addSubview:tabDaily];

  if(self.activeSummaryTab == 0){
    tabThis.backgroundColor = [UIColor colorWithRed:0.85 green:0.12 blue:0.18 alpha:0.92];
    tabThis.layer.borderColor = [UIColor colorWithRed:1.0 green:0.35 blue:0.40 alpha:1.0].CGColor;
    [tabThis setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    tabDaily.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    tabDaily.layer.borderColor = [UIColor colorWithWhite:0.28 alpha:1.0].CGColor;
    [tabDaily setTitleColor:[UIColor colorWithWhite:0.82 alpha:1.0] forState:UIControlStateNormal];
  }else{
    tabDaily.backgroundColor = [UIColor colorWithRed:0.05 green:0.45 blue:0.65 alpha:0.95];
    tabDaily.layer.borderColor = [UIColor colorWithRed:0.10 green:0.88 blue:1.0 alpha:1.0].CGColor;
    [tabDaily setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    tabThis.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    tabThis.layer.borderColor = [UIColor colorWithWhite:0.28 alpha:1.0].CGColor;
    [tabThis setTitleColor:[UIColor colorWithWhite:0.82 alpha:1.0] forState:UIControlStateNormal];
  }

  // Close [✕] button at top right
  UIButton *closeBtn=[UIButton buttonWithType:UIButtonTypeCustom];
  closeBtn.frame=CGRectMake(cardW-52,14,38,38);
  closeBtn.backgroundColor=[UIColor colorWithWhite:0.16 alpha:0.9];
  closeBtn.layer.cornerRadius=19;
  closeBtn.layer.borderWidth=1;
  closeBtn.layer.borderColor=[UIColor colorWithWhite:0.32 alpha:0.6].CGColor;
  [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
  [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
  closeBtn.titleLabel.font=[UIFont boldSystemFontOfSize:17];
  [closeBtn addTarget:self action:@selector(hideTripSummary) forControlEvents:UIControlEventTouchUpInside];
  [card addSubview:closeBtn];

  // Divider
  UIView *div1=[[UIView alloc]initWithFrame:CGRectMake(20,66,cardW-40,1)];
  div1.backgroundColor=[UIColor colorWithWhite:0.18 alpha:1.0];
  [card addSubview:div1];

  // Compute cumulative rollups from persistent daily plist (Today, Last 7 Days, This Month, All-Time)
  NSMutableDictionary *daysDict = [self ensureDailyHistoryLoaded];
  NSString *todayKey = TRDDateKeyForDate([NSDate date]);
  NSString *monthPrefix = ([todayKey length] >= 7) ? [todayKey substringToIndex:7] : @"";
  NSDate *sevenDaysAgo = [[NSDate date] dateByAddingTimeInterval:-6 * 86400.0];
  NSString *weekMinKey = TRDDateKeyForDate(sevenDaysAgo);

  double todayKm = 0, todayFuel = 0, todayCost = 0; NSInteger todayTrips = 0;
  double weekKm = 0, weekFuel = 0, weekCost = 0; NSInteger weekDays = 0;
  double monthKm = 0, monthFuel = 0, monthCost = 0; NSInteger monthDays = 0;
  double allKm = 0, allFuel = 0, allCost = 0; NSInteger allDays = 0;

  NSArray *sortedKeys = [[daysDict allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b){
    return [b compare:a];
  }];
  for(NSString *dk in sortedKeys){
    NSDictionary *rec = daysDict[dk];
    if(![rec isKindOfClass:[NSDictionary class]]) continue;
    double dKm = [rec[@"km"] doubleValue];
    double dF = [rec[@"fuelL"] doubleValue];
    double dC = [rec[@"cost"] doubleValue];
    NSInteger dTrips = [rec[@"trips"] integerValue];
    allKm += dKm; allFuel += dF; allCost += dC; allDays++;
    if([dk isEqualToString:todayKey]){
      todayKm += dKm; todayFuel += dF; todayCost += dC; todayTrips = dTrips;
    }
    if([dk compare:weekMinKey] != NSOrderedAscending){
      weekKm += dKm; weekFuel += dF; weekCost += dC; weekDays++;
    }
    if(monthPrefix.length && [dk hasPrefix:monthPrefix]){
      monthKm += dKm; monthFuel += dF; monthCost += dC; monthDays++;
    }
  }

  if(self.activeSummaryTab == 0){
    // === TAB 0: THIS TRIP SUMMARY + 7-DAY / MONTHLY CUMULATIVE BANNER ===
    double km=self.trip.meters/1000.0;
    long min=self.trip.seconds/60;
    double avg=(self.trip.seconds>5 && km>0.001)?(self.trip.meters/self.trip.seconds*3.6):0;
    double top=self.trip.maximum;

    TRDOBDClient *obd=[TRDOBDClient sharedClient];
    double price = (obd.fuelPricePerLiter > 0) ? obd.fuelPricePerLiter : 38.50;
    double fuelL=obd.tripFuelUsedLiters;
    double fuelCost=(obd.tripFuelCostTHB > 0.001) ? obd.tripFuelCostTHB : (fuelL * price);

    NSInteger ecoVal = self.ecoScore > 0 ? self.ecoScore : 94;
    float batLvl = [UIDevice currentDevice].batteryLevel;
    NSString *batStr = batLvl >= 0 ? [NSString stringWithFormat:@"%.0f%% %@", batLvl*100, batLvl>=0.80?@"Optimal":@"Normal"] : @"68% Ready";

    UIView *heroBox=[[UIView alloc]initWithFrame:CGRectMake(20,76,cardW-40,96)];
    heroBox.backgroundColor=[UIColor colorWithRed:0.035 green:0.043 blue:0.065 alpha:1.0];
    heroBox.opaque=YES;
    heroBox.layer.cornerRadius=14;
    heroBox.layer.borderWidth=1;
    heroBox.layer.borderColor=[UIColor colorWithWhite:0.18 alpha:1.0].CGColor;
    [card addSubview:heroBox];

    CGFloat hColW=(cardW-40)/3;
    NSString *sumDurStr = (min >= 60)
      ? ((min % 60 > 0) ? [NSString stringWithFormat:@"%ldh %02ldm", min / 60, min % 60] : [NSString stringWithFormat:@"%ld hr", min / 60])
      : [NSString stringWithFormat:@"%ld min", min];
    NSString *sumStartClk = [self carStartClockString];
    NSString *sumTimeSub = sumStartClk.length ? [NSString stringWithFormat:@"เริ่มสตาร์ท %@ น.", sumStartClk] : @"เวลารวมตั้งแต่สตาร์ทรถ";
    NSArray *hTitles = @[@"TOTAL DISTANCE", @"DRIVING TIME", @"REAL FUEL COST"];
    NSArray *hVals = @[
      [NSString stringWithFormat:@"%.2f km", km],
      sumDurStr,
      [NSString stringWithFormat:@"฿ %.2f", fuelCost]
    ];
    NSArray *hSubs = @[@"ระยะทางรวมรอบนี้", sumTimeSub, obd.isConnected ? @"ค่าน้ำมันจริง (MAF)" : @"ค่าน้ำมันคำนวณจริง (GPS)"];
    NSArray *hColors = @[
      [UIColor whiteColor],
      [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:1.0],
      [UIColor colorWithRed:0.29 green:0.87 blue:0.50 alpha:1.0]
    ];
    for(int c=0; c<3; c++){
      UILabel *hl=[[UILabel alloc]initWithFrame:CGRectMake(c*hColW+10,10,hColW-20,16)];
      hl.font=[UIFont boldSystemFontOfSize:11];
      hl.textColor=[UIColor colorWithWhite:0.65 alpha:1.0];
      hl.textAlignment=NSTextAlignmentCenter;
      hl.text=hTitles[c];
      [heroBox addSubview:hl];

      UILabel *hv=[[UILabel alloc]initWithFrame:CGRectMake(c*hColW+6,28,hColW-12,40)];
      hv.font=[UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:33]?:[UIFont boldSystemFontOfSize:31];
      hv.textColor=hColors[c];
      hv.textAlignment=NSTextAlignmentCenter;
      hv.text=hVals[c];
      [heroBox addSubview:hv];

      UILabel *hs=[[UILabel alloc]initWithFrame:CGRectMake(c*hColW+10,70,hColW-20,18)];
      hs.font=[UIFont boldSystemFontOfSize:12.5];
      hs.textColor=(c==0)?[UIColor colorWithRed:0.40 green:0.80 blue:1.0 alpha:0.95]:[UIColor colorWithWhite:0.78 alpha:1.0];
      hs.textAlignment=NSTextAlignmentCenter;
      hs.text=hSubs[c];
      [heroBox addSubview:hs];
    }

    // 6-Tile Grid
    NSString *kmlSubStr = (km > 0.05 && fuelL > 0.005)
      ? [NSString stringWithFormat:@"เฉลี่ย %.1f km/L (%@)", MAX(3.0, MIN(99.9, km / fuelL)), obd.isConnected ? @"MAF จริง" : @"GPS"]
      : ((km > 0.05 && obd.isConnected) ? @"EV ไฟฟ้าล้วน (0.0 L)" : @"รอรถเคลื่อนที่");

    NSArray *gridLabels=@[@"FUEL CONSUMED", @"AVERAGE SPEED", @"MAXIMUM SPEED", @"ECO DRIVE SCORE", @"IPAD BATTERY", @"GASOHOL RATE"];
    NSArray *gridValues=@[
      [NSString stringWithFormat:@"%.2f L", fuelL],
      [NSString stringWithFormat:@"%.0f km/h", avg],
      [NSString stringWithFormat:@"%.0f km/h", top],
      [NSString stringWithFormat:@"%ld / 100", (long)ecoVal],
      batStr,
      [NSString stringWithFormat:@"฿ %.2f/L", price]
    ];
    NSArray *gridSubs=@[
      kmlSubStr,
      @"ความเร็วเฉลี่ยตลอดทาง",
      @"ความเร็วสูงสุดที่ทำได้",
      @"คะแนนการขับขี่ประหยัด",
      @"สถานะแบตเตอรี่ iPad Mini 2",
      obd.selectedFuelTypeName ?: @"แก๊สโซฮอล์ 95"
    ];

    CGFloat tileGap=12;
    CGFloat tileW=(cardW-40-tileGap*2)/3;
    CGFloat tileH=92;
    CGFloat gridStartY=182;
    for(int i=0;i<6;i++){
      CGFloat tx=20+(i%3)*(tileW+tileGap);
      CGFloat ty=gridStartY+(i/3)*(tileH+tileGap);
      UIView *tile=[[UIView alloc]initWithFrame:CGRectMake(tx,ty,tileW,tileH)];
      tile.backgroundColor=[UIColor colorWithRed:0.040 green:0.050 blue:0.072 alpha:1.0];
      tile.opaque=YES;
      tile.layer.cornerRadius=12;
      tile.layer.borderWidth=1;
      tile.layer.borderColor=[UIColor colorWithWhite:0.16 alpha:1.0].CGColor;
      [card addSubview:tile];

      UILabel *tLbl=[[UILabel alloc]initWithFrame:CGRectMake(12,8,tileW-24,15)];
      tLbl.font=[UIFont boldSystemFontOfSize:10];
      tLbl.textColor=[UIColor colorWithWhite:0.62 alpha:1.0];
      tLbl.text=gridLabels[i];
      [tile addSubview:tLbl];

      UILabel *tVal=[[UILabel alloc]initWithFrame:CGRectMake(12,25,tileW-24,34)];
      tVal.font=[UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:25]?:[UIFont boldSystemFontOfSize:23];
      tVal.textColor=(i==0||i==3)?[UIColor colorWithRed:0.35 green:0.88 blue:0.45 alpha:1.0]:((i==1||i==2)?[UIColor colorWithRed:0.25 green:0.75 blue:1.0 alpha:1.0]:[UIColor whiteColor]);
      tVal.text=gridValues[i];
      [tile addSubview:tVal];

      UILabel *tSub=[[UILabel alloc]initWithFrame:CGRectMake(12,62,tileW-24,22)];
      tSub.font=[UIFont boldSystemFontOfSize:12.5];
      tSub.adjustsFontSizeToFitWidth=YES;
      tSub.minimumScaleFactor=0.80;
      tSub.textColor=[UIColor colorWithWhite:0.78 alpha:1.0];
      tSub.text=gridSubs[i];
      [tile addSubview:tSub];
    }

    // Persistent Rollup Strip right on Main Summary (Today / 7-Day Week / This Month)
    UIView *rollupStrip=[[UIView alloc]initWithFrame:CGRectMake(20,388,cardW-40,104)];
    rollupStrip.backgroundColor=[UIColor colorWithRed:0.025 green:0.065 blue:0.105 alpha:1.0];
    rollupStrip.opaque=YES;
    rollupStrip.layer.cornerRadius=12;
    rollupStrip.layer.borderWidth=1.2;
    rollupStrip.layer.borderColor=[UIColor colorWithRed:0.05 green:0.72 blue:0.95 alpha:0.55].CGColor;
    [card addSubview:rollupStrip];

    UILabel *rTitle=[[UILabel alloc]initWithFrame:CGRectMake(14,8,cardW-70,18)];
    rTitle.font=[UIFont boldSystemFontOfSize:12];
    rTitle.textColor=[UIColor colorWithRed:0.25 green:0.88 blue:1.0 alpha:1.0];
    rTitle.text=@"📊 ยอดสะสมต่อเนื่องจากไฟล์ .plist (ไม่รีเซ็ตเมื่อปิดรถหรือรีเซ็ตทริป)";
    [rollupStrip addSubview:rTitle];

    CGFloat rColW=(cardW-40-24)/3;
    NSString *tKml = (todayFuel > 0.005 && todayKm > 0.05) ? [NSString stringWithFormat:@"%.1f km/L", todayKm/todayFuel] : @"-- km/L";
    NSString *wKml = (weekFuel > 0.005 && weekKm > 0.05) ? [NSString stringWithFormat:@"%.1f km/L", weekKm/weekFuel] : @"-- km/L";
    NSString *mKml = (monthFuel > 0.005 && monthKm > 0.05) ? [NSString stringWithFormat:@"%.1f km/L", monthKm/monthFuel] : @"-- km/L";
    NSArray *rNames=@[
      [NSString stringWithFormat:@"📅 วันนี้ (%ld รอบ)", (long)todayTrips],
      [NSString stringWithFormat:@"📆 7 วันล่าสุด (%ld วัน)", (long)weekDays],
      [NSString stringWithFormat:@"🗓️ เดือนนี้ (%ld วัน)", (long)monthDays]
    ];
    NSArray *rMain=@[
      [NSString stringWithFormat:@"%.1f km • %.2f L", todayKm, todayFuel],
      [NSString stringWithFormat:@"%.1f km • %.2f L", weekKm, weekFuel],
      [NSString stringWithFormat:@"%.1f km • %.2f L", monthKm, monthFuel]
    ];
    NSArray *rSub=@[
      [NSString stringWithFormat:@"฿ %.1f  (%@)", todayCost, tKml],
      [NSString stringWithFormat:@"฿ %.1f  (%@)", weekCost, wKml],
      [NSString stringWithFormat:@"฿ %.1f  (%@)", monthCost, mKml]
    ];
    for(int c=0; c<3; c++){
      UIView *rBox=[[UIView alloc]initWithFrame:CGRectMake(12+c*rColW,30,rColW-8,66)];
      rBox.backgroundColor=[UIColor colorWithRed:0.04 green:0.08 blue:0.13 alpha:1.0];
      rBox.layer.cornerRadius=8;
      [rollupStrip addSubview:rBox];

      UILabel *l1=[[UILabel alloc]initWithFrame:CGRectMake(8,4,rColW-24,16)];
      l1.font=[UIFont boldSystemFontOfSize:11.5];
      l1.textColor=[UIColor colorWithWhite:0.75 alpha:1.0];
      l1.text=rNames[c];
      [rBox addSubview:l1];

      UILabel *l2=[[UILabel alloc]initWithFrame:CGRectMake(8,21,rColW-24,22)];
      l2.font=[UIFont boldSystemFontOfSize:16.0];
      l2.adjustsFontSizeToFitWidth=YES; l2.minimumScaleFactor=0.75;
      l2.textColor=[UIColor colorWithRed:0.35 green:0.95 blue:0.65 alpha:1.0];
      l2.text=rMain[c];
      [rBox addSubview:l2];

      UILabel *l3=[[UILabel alloc]initWithFrame:CGRectMake(8,44,rColW-24,18)];
      l3.font=[UIFont boldSystemFontOfSize:12.5];
      l3.textColor=[UIColor colorWithRed:1.0 green:0.86 blue:0.35 alpha:1.0];
      l3.text=rSub[c];
      [rBox addSubview:l3];
    }

    UILabel *subNote=[[UILabel alloc]initWithFrame:CGRectMake(20,504,cardW-40,22)];
    subNote.font=[UIFont boldSystemFontOfSize:13.5];
    subNote.textColor=[UIColor colorWithWhite:0.78 alpha:1.0];
    subNote.textAlignment=NSTextAlignmentCenter;
    subNote.text=isUnplugged ? @"เครื่องยนต์ดับแล้ว • บันทึกลงสถิติรายวันเรียบร้อย (Auto-sleep in 15s)" : @"ข้อมูลสะสมบันทึกลงไฟล์ plist อัตโนมัติ (ไม่ลบข้อมูลเดิม)";
    [card addSubview:subNote];

    CGFloat btnW = (cardW - 80) / 3.0;
    UIButton *btnDaily=[UIButton buttonWithType:UIButtonTypeCustom];
    btnDaily.frame=CGRectMake(20,540,btnW,56);
    btnDaily.backgroundColor=[UIColor colorWithRed:0.05 green:0.35 blue:0.55 alpha:0.95];
    btnDaily.layer.cornerRadius=14; btnDaily.layer.borderWidth=1;
    btnDaily.layer.borderColor=[UIColor colorWithRed:0.15 green:0.80 blue:1.0 alpha:0.75].CGColor;
    [btnDaily setTitle:@"📅 ดูแยกรายวันทีละวัน" forState:UIControlStateNormal];
    [btnDaily setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btnDaily.titleLabel.font=[UIFont boldSystemFontOfSize:15.5];
    [btnDaily addTarget:self action:@selector(switchTripSummaryToDaily) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:btnDaily];

    UIButton *btnHome=[UIButton buttonWithType:UIButtonTypeCustom];
    btnHome.frame=CGRectMake(40+btnW,540,btnW,56);
    btnHome.backgroundColor=[UIColor colorWithRed:0.12 green:0.15 blue:0.22 alpha:0.95];
    btnHome.layer.cornerRadius=14; btnHome.layer.borderWidth=1;
    btnHome.layer.borderColor=[UIColor colorWithWhite:0.32 alpha:0.6].CGColor;
    [btnHome setTitle:@"✕ ปิดหน้าต่าง / RETURN" forState:UIControlStateNormal];
    [btnHome setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btnHome.titleLabel.font=[UIFont boldSystemFontOfSize:15.5];
    [btnHome addTarget:self action:@selector(hideTripSummary) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:btnHome];

    UIButton *btnSleep=[UIButton buttonWithType:UIButtonTypeCustom];
    btnSleep.frame=CGRectMake(60+btnW*2,540,btnW,56);
    btnSleep.backgroundColor=[UIColor colorWithRed:0.75 green:0.12 blue:0.16 alpha:0.95];
    btnSleep.layer.cornerRadius=14; btnSleep.layer.borderWidth=1;
    btnSleep.layer.borderColor=[UIColor colorWithRed:0.95 green:0.25 blue:0.30 alpha:0.8].CGColor;
    [btnSleep setTitle:@"● พักหน้าจอทันที / SLEEP" forState:UIControlStateNormal];
    [btnSleep setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btnSleep.titleLabel.font=[UIFont boldSystemFontOfSize:15.5];
    [btnSleep addTarget:self action:@selector(immediateSleepFromTripSummary) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:btnSleep];
  }else{
    // === TAB 1: DAILY / 7-DAY / MONTHLY LOG BREAKDOWN ===
    CGFloat sColW = (cardW - 56) / 3.0;
    NSArray *sHeads = @[
      [NSString stringWithFormat:@"📅 วันนี้ (%ld รอบ)", (long)todayTrips],
      [NSString stringWithFormat:@"📆 รวม 7 วันล่าสุด (%ld วัน)", (long)weekDays],
      [NSString stringWithFormat:@"🗓️ รวมเดือนนี้ (%ld วัน)", (long)monthDays]
    ];
    NSArray *sDistances = @[
      [NSString stringWithFormat:@"%.1f km  •  %.2f L", todayKm, todayFuel],
      [NSString stringWithFormat:@"%.1f km  •  %.2f L", weekKm, weekFuel],
      [NSString stringWithFormat:@"%.1f km  •  %.2f L", monthKm, monthFuel]
    ];
    NSArray *sCosts = @[
      [NSString stringWithFormat:@"ค่าน้ำมัน ฿ %.2f", todayCost],
      [NSString stringWithFormat:@"ค่าน้ำมัน ฿ %.2f", weekCost],
      [NSString stringWithFormat:@"ค่าน้ำมัน ฿ %.2f", monthCost]
    ];
    for(int c=0; c<3; c++){
      UIView *box=[[UIView alloc]initWithFrame:CGRectMake(20+c*(sColW+8),76,sColW,88)];
      box.backgroundColor=[UIColor colorWithRed:0.032 green:0.055 blue:0.095 alpha:1.0];
      box.opaque=YES;
      box.layer.cornerRadius=12;
      box.layer.borderWidth=1.2;
      box.layer.borderColor=(c==1?[UIColor colorWithRed:0.10 green:0.82 blue:1.0 alpha:0.75]:(c==2?[UIColor colorWithRed:0.30 green:0.92 blue:0.55 alpha:0.70]:[UIColor colorWithWhite:0.25 alpha:1.0])).CGColor;
      [card addSubview:box];

      UILabel *l1=[[UILabel alloc]initWithFrame:CGRectMake(12,8,sColW-24,18)];
      l1.font=[UIFont boldSystemFontOfSize:13];
      l1.textColor=[UIColor colorWithWhite:0.80 alpha:1.0];
      l1.text=sHeads[c];
      [box addSubview:l1];

      UILabel *l2=[[UILabel alloc]initWithFrame:CGRectMake(12,28,sColW-24,28)];
      l2.font=[UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:24]?:[UIFont boldSystemFontOfSize:22];
      l2.adjustsFontSizeToFitWidth=YES; l2.minimumScaleFactor=0.72;
      l2.textColor=[UIColor colorWithRed:0.32 green:0.95 blue:0.65 alpha:1.0];
      l2.text=sDistances[c];
      [box addSubview:l2];

      UILabel *l3=[[UILabel alloc]initWithFrame:CGRectMake(12,58,sColW-24,20)];
      l3.font=[UIFont boldSystemFontOfSize:14];
      l3.textColor=[UIColor colorWithRed:1.0 green:0.85 blue:0.32 alpha:1.0];
      l3.text=sCosts[c];
      [box addSubview:l3];
    }

    // All-time total bar (enriched with daily average km & Baht/km efficiency — zero plist schema change)
    NSString *allKml = (allFuel > 0.005 && allKm > 0.05) ? [NSString stringWithFormat:@"%.1f km/L", allKm/allFuel] : @"--.- km/L";
    NSString *allBpk = (allKm > 0.1 && allCost > 0.01) ? [NSString stringWithFormat:@"%.2f ฿/กม.", allCost/allKm] : @"-- ฿/กม.";
    double avgDayKm = (allDays > 0) ? (allKm / (double)allDays) : 0.0;
    UILabel *allBar=[[UILabel alloc]initWithFrame:CGRectMake(20,172,cardW-40,28)];
    allBar.backgroundColor=[UIColor colorWithRed:0.04 green:0.08 blue:0.12 alpha:1.0];
    allBar.layer.cornerRadius=8; allBar.clipsToBounds=YES;
    allBar.font=[UIFont boldSystemFontOfSize:12.5];
    allBar.adjustsFontSizeToFitWidth=YES; allBar.minimumScaleFactor=0.75;
    allBar.textAlignment=NSTextAlignmentCenter;
    allBar.textColor=[UIColor colorWithRed:0.45 green:0.90 blue:1.0 alpha:1.0];
    allBar.text=[NSString stringWithFormat:@"🏆 สะสม %ld วัน: %.1f km (เฉลี่ย %.1f km/วัน) • %.2f L • ฿%.1f • %@ • %@", (long)allDays, allKm, avgDayKm, allFuel, allCost, allKml, allBpk];
    [card addSubview:allBar];

    // Table header
    UIView *hdrRow=[[UIView alloc]initWithFrame:CGRectMake(20,208,cardW-40,32)];
    hdrRow.backgroundColor=[UIColor colorWithWhite:0.12 alpha:1.0];
    hdrRow.layer.cornerRadius=8;
    [card addSubview:hdrRow];
    NSArray *colX = @[@14, @200, @290, @435, @570, @700];
    NSArray *colW = @[@180, @80, @135, @125, @120, @130];
    NSArray *colT = @[@"วัน / เดือน / ปี", @"รอบ", @"ระยะทาง (km)", @"น้ำมัน (L)", @"เฉลี่ย km/L", @"ค่าน้ำมัน (฿)"];
    for(int c=0; c<6; c++){
      UILabel *hl=[[UILabel alloc]initWithFrame:CGRectMake([colX[c] doubleValue], 6, [colW[c] doubleValue], 20)];
      hl.font=[UIFont boldSystemFontOfSize:12.5];
      hl.textColor=[UIColor colorWithWhite:0.82 alpha:1.0];
      hl.textAlignment=(c==0)?NSTextAlignmentLeft:NSTextAlignmentRight;
      hl.text=colT[c];
      [hdrRow addSubview:hl];
    }

    // Scrollable daily breakdown rows (lightweight plist records)
    UIScrollView *dailyScroll=[[UIScrollView alloc]initWithFrame:CGRectMake(20,244,cardW-40,282)];
    dailyScroll.backgroundColor=[UIColor colorWithRed:0.03 green:0.04 blue:0.06 alpha:1.0];
    dailyScroll.opaque=YES;
    dailyScroll.layer.cornerRadius=10;
    dailyScroll.layer.borderWidth=1;
    dailyScroll.layer.borderColor=[UIColor colorWithWhite:0.16 alpha:1.0].CGColor;
    [card addSubview:dailyScroll];

    CGFloat rowH=44;
    CGFloat cy=4;
    for(NSString *dk in sortedKeys){
      NSDictionary *rec = daysDict[dk];
      if(![rec isKindOfClass:[NSDictionary class]]) continue;
      double dKm = [rec[@"km"] doubleValue];
      double dF = [rec[@"fuelL"] doubleValue];
      double dC = [rec[@"cost"] doubleValue];
      NSInteger dT = [rec[@"trips"] integerValue];
      BOOL isToday = [dk isEqualToString:todayKey];
      NSString *dayText = isToday ? [NSString stringWithFormat:@"วันนี้ • %@", TRDFormatThaiDayLabel(dk)] : TRDFormatThaiDayLabel(dk);
      NSString *dKml = (dF > 0.005 && dKm > 0.05) ? [NSString stringWithFormat:@"%.1f", MAX(3.0, MIN(99.9, dKm/dF))] : @"--.-";

      UIView *row=[[UIView alloc]initWithFrame:CGRectMake(6,cy,cardW-52,rowH-4)];
      row.backgroundColor=isToday?[UIColor colorWithRed:0.04 green:0.13 blue:0.18 alpha:1.0]:[UIColor colorWithRed:0.05 green:0.06 blue:0.09 alpha:1.0];
      row.opaque=YES;
      row.layer.cornerRadius=8;
      if(isToday){
        row.layer.borderWidth=1;
        row.layer.borderColor=[UIColor colorWithRed:0.15 green:0.80 blue:1.0 alpha:0.55].CGColor;
      }
      [dailyScroll addSubview:row];

      NSString *dBpk = (dKm > 0.1 && dC > 0.01) ? [NSString stringWithFormat:@" (%.1f฿/กม.)", dC/dKm] : @"";
      NSArray *vals = @[
        dayText,
        [NSString stringWithFormat:@"%ld", (long)dT],
        [NSString stringWithFormat:@"%.2f km", dKm],
        [NSString stringWithFormat:@"%.2f L", dF],
        [NSString stringWithFormat:@"%@ km/L", dKml],
        [NSString stringWithFormat:@"฿%.1f%@", dC, dBpk]
      ];
      for(int c=0; c<6; c++){
        UILabel *rl=[[UILabel alloc]initWithFrame:CGRectMake([colX[c] doubleValue]-6, 8, [colW[c] doubleValue], 24)];
        rl.font=[UIFont monospacedDigitSystemFontOfSize:14.0 weight:(c==0||c==2||c==5)?UIFontWeightBold:UIFontWeightSemibold];
        rl.adjustsFontSizeToFitWidth=YES; rl.minimumScaleFactor=0.75;
        rl.textAlignment=(c==0)?NSTextAlignmentLeft:NSTextAlignmentRight;
        if(c==5) rl.textColor=[UIColor colorWithRed:1.0 green:0.86 blue:0.35 alpha:1.0];
        else if(c==2||c==3) rl.textColor=[UIColor colorWithRed:0.35 green:0.95 blue:0.65 alpha:1.0];
        else if(c==4) rl.textColor=[UIColor colorWithRed:0.30 green:0.85 blue:1.0 alpha:1.0];
        else rl.textColor=[UIColor whiteColor];
        rl.text=vals[c];
        [row addSubview:rl];
      }
      cy += rowH;
    }
    dailyScroll.contentSize = CGSizeMake(cardW-40, MAX(dailyScroll.bounds.size.height + 1, cy + 6));

    UIButton *btnBackThis=[UIButton buttonWithType:UIButtonTypeCustom];
    btnBackThis.frame=CGRectMake(20,540,(cardW-60)/2,56);
    btnBackThis.backgroundColor=[UIColor colorWithRed:0.12 green:0.16 blue:0.24 alpha:0.95];
    btnBackThis.layer.cornerRadius=14; btnBackThis.layer.borderWidth=1;
    btnBackThis.layer.borderColor=[UIColor colorWithWhite:0.34 alpha:0.7].CGColor;
    [btnBackThis setTitle:@"📍 กลับหน้าสรุปทริปรอบนี้ (THIS TRIP)" forState:UIControlStateNormal];
    [btnBackThis setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btnBackThis.titleLabel.font=[UIFont boldSystemFontOfSize:15.5];
    [btnBackThis addTarget:self action:@selector(switchTripSummaryToThis) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:btnBackThis];

    UIButton *btnClose=[UIButton buttonWithType:UIButtonTypeCustom];
    btnClose.frame=CGRectMake(40+(cardW-60)/2,540,(cardW-60)/2,56);
    btnClose.backgroundColor=[UIColor colorWithRed:0.75 green:0.12 blue:0.16 alpha:0.95];
    btnClose.layer.cornerRadius=14; btnClose.layer.borderWidth=1;
    btnClose.layer.borderColor=[UIColor colorWithRed:0.95 green:0.25 blue:0.30 alpha:0.8].CGColor;
    [btnClose setTitle:@"✕ ปิดหน้าต่าง / CLOSE" forState:UIControlStateNormal];
    [btnClose setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btnClose.titleLabel.font=[UIFont boldSystemFontOfSize:15.5];
    [btnClose addTarget:self action:@selector(hideTripSummary) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:btnClose];
  }

  // Add card to full overlay
  [fullOverlay addSubview:card];

  self.tripSummaryCard=fullOverlay;
  fullOverlay.layer.zPosition=99994.0;
  [self.view addSubview:fullOverlay];
  [self.view bringSubviewToFront:fullOverlay];

  if(isUnplugged){
    if(self.activeSummaryTab == 0){
      [self speakGoodbyeMessage];
    }
    NSTimeInterval hideDelay=self.hotCarSaverEnabled?8.0:9.0;
    [self performSelector:@selector(hideTripSummary) withObject:nil afterDelay:hideDelay];
  }
}

-(void)immediateSleepFromTripSummary{
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideTripSummary) object:nil];
  if(self.tripSummaryCard){
    [self.tripSummaryCard removeFromSuperview];
    self.tripSummaryCard=nil;
  }
  [self.view setNeedsLayout];
  if(self.radioPlayer){[self.radioPlayer pause];self.radioPlayer=nil;}
  notify_post("com.codex.trd.youtube.pause");
  Boolean (*pCmd)(int,id)=dlsym(RTLD_DEFAULT,"MRMediaRemoteSendCommand");
  if(!pCmd||!pCmd(1,nil))[self send:@"libactivator.ipod.pause-playback"];
  [self screenOff];
}

-(void)hideTripSummary{
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideTripSummary) object:nil];
  void (^finishDismiss)(void)=^{
    if([UIDevice currentDevice].batteryState==UIDeviceBatteryStateUnplugged){
      if(self.radioPlayer){[self.radioPlayer pause];self.radioPlayer=nil;}
      notify_post("com.codex.trd.youtube.pause");
      Boolean (*pCmd)(int,id)=dlsym(RTLD_DEFAULT,"MRMediaRemoteSendCommand");
      if(!pCmd||!pCmd(1,nil))[self send:@"libactivator.ipod.pause-playback"];
      [self screenOff];
    }
  };
  if(self.tripSummaryCard){
    UIView *c=self.tripSummaryCard;
    self.tripSummaryCard=nil;
    c.userInteractionEnabled=NO;
    if([UIApplication sharedApplication].applicationState!=UIApplicationStateActive){
      [c removeFromSuperview];
      [self.view setNeedsLayout];
      finishDismiss();
      return;
    }
    [UIView animateWithDuration:0.3 animations:^{
      c.alpha=0;
    } completion:^(BOOL finished){
      [c removeFromSuperview];
      [self.view setNeedsLayout];
      finishDismiss();
    }];
  }else if([UIApplication sharedApplication].applicationState!=UIApplicationStateActive){
    finishDismiss();
  }
}
-(void)tractionMotorTapped{
  [self showFeatureExplanation:@"⚙️ มอเตอร์ขับเคลื่อน MG2 & เจเนอเรเตอร์ MG1" body:@"• มอเตอร์ไฟฟ้าหลัก MG2 (Traction Motor): กำลังขับ 60 kW (80 แรงม้า) แรงบิดสูงสุด 207 Nm ขับเคลื่อนล้อหน้าโดยตรง ออกตัวเงียบและตอบสนองทันที\n• เจเนอเรเตอร์ MG1: ทำหน้าที่สตาร์ทเครื่องยนต์ 1.8L อย่างนุ่มนวล และปั่นไฟชาร์จกลับเข้าแบตเตอรี่ไฮบริด\n• Inverter ระบายความร้อนด้วยระบบน้ำแยกอิสระ พร้อมระบบชาร์จไฟกลับขณะเบรก (Regenerative Braking) สูงสุด 20+ kW"];
}
-(void)batteryStateChanged:(NSNotification *)note{
 UIDeviceBatteryState state=[UIDevice currentDevice].batteryState;
 BOOL isPowered=(state==UIDeviceBatteryStateCharging||state==UIDeviceBatteryStateFull);
 NSInteger logicalPower=isPowered?1:0;
 static NSInteger lastLogicalPower=-1;
 // Ignore Charging <-> Full ripples at 100% battery completely so navigation and menus never pause!
 if(lastLogicalPower==logicalPower && !(logicalPower==1 && !self.isCarSessionActive)){
  return;
 }
 lastLogicalPower=logicalPower;
 [self cancelNavigationTouch:nil forEvent:nil];
 self.mapConfirmationGeneration++;
 self.mapURLRequestGeneration++;
 self.mapNavigationAuthorized=NO;
 self.navGuardUntil=MAX(self.navGuardUntil,[NSProcessInfo processInfo].systemUptime+0.4);
 if(self.settingsSheet.requiresIntentionalTouch)[self.settingsSheet dismiss];
 [self logNavigation:isPowered?@"power connected":@"power unplugged"];
 if(state==UIDeviceBatteryStateUnplugged){
  NSUInteger gen=++self.unplugCheckGeneration;
  __weak Dashboard *weakSelf=self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
   Dashboard *strongSelf=weakSelf;
   if(!strongSelf || gen!=strongSelf.unplugCheckGeneration)return;
   if([UIDevice currentDevice].batteryState!=UIDeviceBatteryStateUnplugged)return;
   // Do NOT end session, reset trip, or re-arm Welcome if the car is still moving or in D/R/N/B (e.g., loose charger cable while driving)
   TRDOBDClient *obd=[TRDOBDClient sharedClient];
   double gpsKmh=(strongSelf.gps.location && strongSelf.gps.location.speed>=0)?(strongSelf.gps.location.speed*3.6):0.0;
   double spd=(obd.isConnected && obd.obdInitialized)?MAX(0.0,obd.currentSpeedKmh):gpsKmh;
   BOOL inNonParkGear=(obd.isConnected && obd.currentGear.length && ![obd.currentGear isEqualToString:@"P"]);
   if(spd>=2.0 || inNonParkGear){
    [strongSelf logNavigation:@"power unplugged ignored while driving"];
    return;
   }
   // Confirmed unplug: immediately stop background GPS/BLE & idleTimerDisabled, clean caches safely, show trip summary
   if(strongSelf.trip.meters >= 100.0 || (strongSelf.carSessionConfirmed && strongSelf.trip.seconds >= 60.0)){
    [strongSelf syncTripSlotsDelta:YES];
    NSMutableDictionary *liveSnap=[[NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/hud-live.plist"] mutableCopy]?:[NSMutableDictionary dictionary];
    liveSnap[@"tripSec"]=@(strongSelf.trip.seconds);
    liveSnap[@"tripKmNum"]=@(strongSelf.trip.meters/1000.0);
    NSString *sClk = [strongSelf carStartClockString];
    if(sClk.length) liveSnap[@"startClock"] = sClk;
    [liveSnap writeToFile:@"/var/mobile/codex-car/hud-live.plist" atomically:YES];
    notify_post("com.codex.trd.telegram.park");
   }
   strongSelf.isCarSessionActive=NO;
   strongSelf.carSessionConfirmed=NO;
   strongSelf.powerOnCandidateTs=0;
   strongSelf.lastCarClockTickTs=0;
   [UIApplication sharedApplication].idleTimerDisabled=NO;
   if([strongSelf.gps respondsToSelector:@selector(setAllowsBackgroundLocationUpdates:)])strongSelf.gps.allowsBackgroundLocationUpdates=NO;
   [strongSelf.gps stopUpdatingLocation];
   [[TRDOBDClient sharedClient] stopScanning];
   NSUserDefaults *ud=[NSUserDefaults standardUserDefaults];
   [ud setBool:NO forKey:@"TRDWelcomeShownForSession"];
   [ud setBool:NO forKey:@"TRDSkipNextLaunchWelcome"];
   [ud setBool:NO forKey:@"TRDCarSessionConfirmed"];
   [ud setDouble:0 forKey:@"TRDLastActiveTimestamp"];
   [ud synchronize];
   [[NSURLCache sharedURLCache] removeAllCachedResponses];
   [strongSelf releaseArtwork];
   if(strongSelf.mapWebView)[strongSelf teardownMapWebView];
   size_t (*relief)(void *, size_t)=(size_t (*)(void *, size_t))dlsym(RTLD_DEFAULT,"malloc_zone_pressure_relief");
   if(relief)relief(NULL,0);
   trd_run_bg("killall -9 YTNine Maps 2>/dev/null");
   if([UIApplication sharedApplication].applicationState==UIApplicationStateBackground){
    if(strongSelf.radioPlayer){[strongSelf.radioPlayer pause];strongSelf.radioPlayer=nil;[strongSelf setCarDashRemoteControlEnabled:NO];}
    notify_post("com.codex.trd.youtube.pause");
    Boolean (*pCmd)(int,id)=dlsym(RTLD_DEFAULT,"MRMediaRemoteSendCommand");
    if(!pCmd||!pCmd(1,nil))[strongSelf send:@"libactivator.ipod.pause-playback"];
    [strongSelf screenOff];
   }else{
    [strongSelf showTripSummary];
   }
  });
 }else if(isPowered){
  self.unplugCheckGeneration++;
  // Only run Welcome ONCE per car power-on session; ignore Charging<->Full ripples!
  if(self.isCarSessionActive) return;
  self.isCarSessionActive = YES;
  NSUserDefaults *ud=[NSUserDefaults standardUserDefaults];
  [ud setBool:YES forKey:@"TRDWelcomeShownForSession"];
  [ud setDouble:[[NSDate date] timeIntervalSince1970] forKey:@"TRDLastActiveTimestamp"];
  [ud synchronize];

  self.navGuardUntil = MAX(self.navGuardUntil,[NSProcessInfo processInfo].systemUptime + 0.35);
  self.view.userInteractionEnabled = YES;

  [self syncTripSlotsDelta:YES];
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideTripSummary) object:nil];
  if(self.tripSummaryCard){
   [self.tripSummaryCard removeFromSuperview];
   self.tripSummaryCard=nil;
  }
  self.trip=[TRDTrip new];
  NSTimeInterval pNow = [[NSDate date] timeIntervalSince1970];
  self.powerOnCandidateTs = pNow;
  TRDOBDClient *pObd = [TRDOBDClient sharedClient];
  if(pObd.isConnected && pObd.obdInitialized){
   self.carSessionConfirmed = YES;
   self.carSessionStartTs = pNow;
   self.lastCarClockTickTs = pNow;
  } else {
   self.carSessionConfirmed = NO;
   self.carSessionStartTs = 0;
   self.lastCarClockTickTs = 0;
  }
  [ud setDouble:self.carSessionStartTs forKey:@"TRDCarSessionStartTs"];
  [ud setBool:self.carSessionConfirmed forKey:@"TRDCarSessionConfirmed"];
  [self saveTrip];
  [[TRDOBDClient sharedClient] resetTripFuel];
  self.lastSlotMeters = 0.0;
  self.lastSlotSeconds = 0.0;
  self.lastSlotFuel = 0.0;
  self.lastSlotCost = 0.0;
  [ud setDouble:0.0 forKey:@"TRDLastSyncedTripMeters"];
  [ud setDouble:0.0 forKey:@"TRDLastSyncedTripSeconds"];
  [ud setDouble:0.0 forKey:@"TRDLastSyncedTripFuel"];
  [ud setDouble:0.0 forKey:@"TRDLastSyncedTripCost"];
  [ud setObject:@{@"km":@(0.0), @"sec":@(0.0), @"fuel":@(0.0), @"cost":@(0.0), @"maf":@(NO)} forKey:@"TRDTripSlot_0"];
  [ud synchronize];
  self.sessionLoggedToday = NO;
  [[TRDOBDClient sharedClient] ensureConnectedOrScan];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   if(![[TRDOBDClient sharedClient] isConnected]){
    [[TRDOBDClient sharedClient] ensureConnectedOrScan];
   }
  });
  [self restoreDisplayBrightness];
  [self showWelcome];
 }
}
typedef struct {
 double lat;
 double lon;
 int limit;
 const char *name;
} TRDSpeedCamera;

static const TRDSpeedCamera gTRDCameras[] = {
 {13.8820, 100.5820, 90, "Don Mueang Tollway"},
 {13.8450, 100.5620, 90, "Tollway Lak Si"},
 {13.6350, 100.7250, 110, "Burapha Withi km 14"},
 {13.6050, 100.8250, 110, "Burapha Withi km 26"},
 {13.5750, 100.9250, 110, "Burapha Withi km 38"},
 {13.7280, 100.7850, 120, "Motorway M7 km 15"},
 {13.6950, 100.9450, 120, "Motorway M7 km 35"},
 {13.6450, 101.0350, 120, "Motorway M7 km 50"},
 {13.9150, 100.6850, 120, "Motorway M9 East km 8"},
 {13.8150, 100.6950, 120, "Motorway M9 East km 25"},
 {13.7150, 100.7150, 120, "Motorway M9 East km 42"},
 {13.8250, 100.6250, 80, "Chalong Rat Ram Inthra"},
 {13.7650, 100.5950, 80, "Chalong Rat Rama 9"},
 {13.7550, 100.5550, 90, "Si Rat Asoke"},
 {13.8350, 100.5350, 90, "Si Rat Pracha Chuen"},
 {13.5850, 100.3850, 90, "Rama 2 km 15"},
 {13.5250, 100.2850, 90, "Rama 2 km 28"},
 {13.8450, 100.5650, 80, "Vibhavadi Kasetsart"},
 {13.8950, 100.5950, 80, "Vibhavadi Don Mueang"},
 {13.6550, 100.6850, 90, "Bang Na km 10"},
 {13.6250, 100.7850, 90, "Bang Na km 20"},
 {14.5850, 101.0850, 90, "Mitraparp Muak Lek"},
 {14.6250, 101.2450, 90, "Mitraparp Pak Chong"}
};
static const int gTRDCamerasCount = sizeof(gTRDCameras) / sizeof(TRDSpeedCamera);

static inline double TRDDistanceMeters(double lat1, double lon1, double lat2, double lon2){
 double dLat = (lat2 - lat1) * 111139.0;
 double dLon = (lon2 - lon1) * 111139.0 * cos(lat1 * 0.017453292519943295);
 return sqrt(dLat * dLat + dLon * dLon);
}

-(void)updateEcoScoreForSpeed:(double)curKmh valid:(BOOL)valid{
 if(!valid) return;
 if(!self.lastSpeedSampleTime){
  self.lastSpeedSampleTime = [NSDate date];
  self.lastSpeedSample = curKmh;
  if(self.ecoScore <= 0) self.ecoScore = 100;
  return;
 }
 NSTimeInterval dt = -[self.lastSpeedSampleTime timeIntervalSinceNow];
 if(dt >= 1.0){
  double deltaSpeed = (curKmh - self.lastSpeedSample) / dt;
  if(deltaSpeed > 13.0){
   self.harshAccelCount++;
  } else if(deltaSpeed < -15.0){
   self.harshBrakeCount++;
  }
  self.lastSpeedSample = curKmh;
  self.lastSpeedSampleTime = [NSDate date];
  NSInteger score = 100 - (self.harshAccelCount * 3) - (self.harshBrakeCount * 4);
  self.ecoScore = MAX(50, MIN(100, score));
 }
}

-(void)checkSpeedCamerasNearLocation:(CLLocation *)location{
 if(!location || location.horizontalAccuracy > 100 || location.speed * 3.6 < 45.0) return;
 NSUserDefaults *p = [NSUserDefaults standardUserDefaults];
 BOOL enabled = [p objectForKey:@"TRDSpeedCameraAlerts"] ? [p boolForKey:@"TRDSpeedCameraAlerts"] : YES;
 if(!enabled) return;
 double lat = location.coordinate.latitude;
 double lon = location.coordinate.longitude;
 for(int i=0; i<gTRDCamerasCount; i++){
  double dist = TRDDistanceMeters(lat, lon, gTRDCameras[i].lat, gTRDCameras[i].lon);
  if(dist <= 650.0){
   if(!self.lastCameraAlertDate || -[self.lastCameraAlertDate timeIntervalSinceNow] >= 90.0){
    self.lastCameraAlertDate = [NSDate date];
    AudioServicesPlaySystemSound(1057);
    int limit = gTRDCameras[i].limit;
    self.gpsStatus.text = [NSString stringWithFormat:@"📷 CAM %s (%.0fm · %d)", gTRDCameras[i].name, dist, limit];
    self.gpsStatus.textColor = [UIColor colorWithRed:1.0 green:0.8 blue:0.2 alpha:1.0];
    NSInteger voiceLang = [p integerForKey:@"TRDVoiceLanguage"];
    if(voiceLang != 2){
     NSString *phrase = (voiceLang == 1) ?
      [NSString stringWithFormat:@"แจ้งเตือน ระวังกล้องตรวจจับความเร็วข้างหน้า กำหนดความเร็ว %d กิโลเมตรต่อชั่วโมงครับ", limit] :
      [NSString stringWithFormat:@"Caution. Speed camera ahead. Speed limit is %d kilometers per hour.", limit];
     [self speakQuickAlert:phrase];
    }
    break;
   }
  }
 }
}

-(void)checkBatteryHealthGuard{
 NSUserDefaults *p = [NSUserDefaults standardUserDefaults];
 BOOL enabled = [p objectForKey:@"TRDBatteryHealthGuard"] ? [p boolForKey:@"TRDBatteryHealthGuard"] : YES;
 if(!enabled) return;
 float level = [UIDevice currentDevice].batteryLevel;
 UIDeviceBatteryState power = [UIDevice currentDevice].batteryState;
 if((power == UIDeviceBatteryStateCharging || power == UIDeviceBatteryStateFull) && level >= 0.80){
  if(!self.hasAlertedBattery80){
   self.hasAlertedBattery80 = YES;
   AudioServicesPlaySystemSound(1054);
   NSInteger voiceLang = [p integerForKey:@"TRDVoiceLanguage"];
    if(voiceLang != 2){
     NSString *msg = (voiceLang == 1) ?
      @"แบตเตอรี่ชาร์จถึง 80 เปอร์เซ็นต์แล้วครับ สามารถถอดสายชาร์จเพื่อถนอมอายุการใช้งานได้ครับ" :
      @"Battery is charged to 80 percent. Please unplug the charger to preserve battery health.";
     [self speakQuickAlert:msg];
    }
  }
 }else if(power == UIDeviceBatteryStateUnplugged){
  self.hasAlertedBattery80 = NO;
 }
}

-(void)speakQuickAlert:(NSString *)phrase{
 dispatch_async(dispatch_get_main_queue(), ^{
  @try {
   AVAudioSession *session = [AVAudioSession sharedInstance];
   [session setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers|AVAudioSessionCategoryOptionDuckOthers error:nil];
   [session setActive:YES error:nil];
   self.ownsSpeechAudioSession = YES;
   if(!gTRDWelcomeSynth) gTRDWelcomeSynth = [[AVSpeechSynthesizer alloc] init];
   if([gTRDWelcomeSynth isSpeaking]){
    [gTRDWelcomeSynth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
   }
   NSInteger voiceLang = [[NSUserDefaults standardUserDefaults] integerForKey:@"TRDVoiceLanguage"];
   BOOL hasThai = ([phrase rangeOfCharacterFromSet:[NSCharacterSet characterSetWithRange:NSMakeRange(0x0E00, 128)]].location != NSNotFound);
   NSString *langCode = (voiceLang == 1 || hasThai) ? @"th-TH" : @"en-US";
   float rate = [langCode isEqualToString:@"th-TH"] ? 0.46f : 0.44f;
   TRDEnqueueCalmSpeech(gTRDWelcomeSynth, @[phrase], langCode, rate);
   __weak typeof(self) weakSelf = self;
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    Dashboard *v = weakSelf;
    if(v && !v.radioPlayer && v.ownsSpeechAudioSession && (!gTRDWelcomeSynth || !gTRDWelcomeSynth.isSpeaking)){
     v.ownsSpeechAudioSession = NO;
     AVAudioSession *s2 = [AVAudioSession sharedInstance];
     [s2 setCategory:AVAudioSessionCategoryAmbient withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
     [s2 setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
     notify_post("com.codex.trd.music.refresh");
    }
   });
  } @catch(NSException *e){}
 });
}

static NSString *TRDJSStringLiteral(NSString *str){
  NSArray *arr = @[str ?: @""];
  NSData *d = [NSJSONSerialization dataWithJSONObject:arr options:0 error:nil];
  if(!d) return @"\"\"";
  NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
  if(s.length >= 2) return [s substringWithRange:NSMakeRange(1, s.length - 2)];
  return @"\"\"";
}

-(void)navigateToNearestGasStation{
  [self dismissLowFuelBanner];
  [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
  if(self.fix){
    CLLocation *curLoc = self.fix;
    MKLocalSearchRequest *req = [[MKLocalSearchRequest alloc] init];
    req.naturalLanguageQuery = @"ปั๊มน้ำมัน";
    req.region = MKCoordinateRegionMakeWithDistance(curLoc.coordinate, 25000, 25000);
    MKLocalSearch *search = [[MKLocalSearch alloc] initWithRequest:req];
    __weak Dashboard *weak = self;
    [search startWithCompletionHandler:^(MKLocalSearchResponse *resp, NSError *err){
      dispatch_async(dispatch_get_main_queue(), ^{
        MKMapItem *best = nil;
        double bestDist = 1e12;
        for(MKMapItem *item in resp.mapItems){
          CLLocation *loc = item.placemark.location;
          if(!loc) continue;
          double d = [curLoc distanceFromLocation:loc];
          if(d <= 50000.0 && d < bestDist){ bestDist = d; best = item; }
        }
        if(best){
          weak.nearestStationName = best.name ?: @"ปั๊มน้ำมัน";
          weak.nearestStationKm = bestDist / 1000.0;
          weak.nearestStationLat = best.placemark.coordinate.latitude;
          weak.nearestStationLon = best.placemark.coordinate.longitude;
          weak.nearestStationAddress = best.placemark.title ?: @"";
          [weak openMapToLat:weak.nearestStationLat lon:weak.nearestStationLon name:weak.nearestStationName address:weak.nearestStationAddress autoStart:YES];
        }else{
          [weak openMapWithSearchQuery:@"ปั๊มน้ำมัน"];
        }
      });
    }];
    return;
  }
  [self openMapWithSearchQuery:@"ปั๊มน้ำมัน"];
}

static NSData *TRDBuildLoudBeepWAVData(void){
  const int sampleRate = 22050;
  const double totalSec = 0.85;
  const int numSamples = (int)(sampleRate * totalSec);
  int dataBytes = numSamples * 2;
  int riffSize = 36 + dataBytes;
  NSMutableData *wav = [NSMutableData dataWithCapacity:44 + dataBytes];
  unsigned char hdr[44] = {
    'R','I','F','F',
    (unsigned char)(riffSize & 0xff), (unsigned char)((riffSize>>8)&0xff), (unsigned char)((riffSize>>16)&0xff), (unsigned char)((riffSize>>24)&0xff),
    'W','A','V','E','f','m','t',' ',
    16,0,0,0, 1,0, 1,0,
    (unsigned char)(sampleRate & 0xff), (unsigned char)((sampleRate>>8)&0xff), 0,0,
    (unsigned char)((sampleRate*2)&0xff), (unsigned char)(((sampleRate*2)>>8)&0xff), 0,0,
    2,0, 16,0,
    'd','a','t','a',
    (unsigned char)(dataBytes & 0xff), (unsigned char)((dataBytes>>8)&0xff), (unsigned char)((dataBytes>>16)&0xff), (unsigned char)((dataBytes>>24)&0xff)
  };
  [wav appendBytes:hdr length:44];
  int16_t *pcm = (int16_t *)calloc((size_t)numSamples, sizeof(int16_t));
  if(pcm){
    // 3 sharp dual-tone beeps (0.00-0.18s, 0.28-0.46s, 0.56-0.80s) at 1760Hz + 2349Hz
    double starts[3] = {0.0, 0.28, 0.56};
    double ends[3]   = {0.18, 0.46, 0.80};
    for(int i=0; i<numSamples; i++){
      double t = (double)i / (double)sampleRate;
      double amp = 0.0;
      for(int p=0; p<3; p++){
        if(t >= starts[p] && t <= ends[p]){
          double env = 1.0;
          double dtEnd = ends[p] - t;
          if(t - starts[p] < 0.008) env = (t - starts[p]) / 0.008;
          else if(dtEnd < 0.015) env = dtEnd / 0.015;
          amp = 0.92 * env * (0.60 * sin(2.0 * M_PI * 1760.0 * t) + 0.40 * sin(2.0 * M_PI * 2349.0 * t));
          break;
        }
      }
      if(amp > 1.0) amp = 1.0; if(amp < -1.0) amp = -1.0;
      pcm[i] = (int16_t)(amp * 32000.0);
    }
    [wav appendBytes:pcm length:(NSUInteger)dataBytes];
    free(pcm);
  }
  return wav;
}

-(void)playLoudLowFuelAlarmSound{
  @try {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionDuckOthers error:nil];
    [session setActive:YES error:nil];
    NSData *wav = TRDBuildLoudBeepWAVData();
    if(wav.length > 44){
      NSError *err = nil;
      self.alarmAudioPlayer = [[AVAudioPlayer alloc] initWithData:wav error:&err];
      if(self.alarmAudioPlayer && !err){
        self.alarmAudioPlayer.volume = 1.0f;
        [self.alarmAudioPlayer prepareToPlay];
        [self.alarmAudioPlayer play];
      }
    }
  } @catch(NSException *e){}
  AudioServicesPlaySystemSound(1005);
}

-(void)dismissLowFuelBanner{
  if(self.lowFuelBanner){
    UIView *b = self.lowFuelBanner;
    self.lowFuelBanner = nil;
    b.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.2 animations:^{ b.alpha = 0; } completion:^(BOOL fin){ [b removeFromSuperview]; }];
  }
}

-(void)navigateToFoundGasStation{
  [self dismissLowFuelBanner];
  [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
  if(fabs(self.nearestStationLat) > 0.001 && fabs(self.nearestStationLon) > 0.001){
    [self openMapToLat:self.nearestStationLat
                   lon:self.nearestStationLon
                  name:(self.nearestStationName ?: @"ปั๊มน้ำมันใกล้ที่สุด")
               address:(self.nearestStationAddress ?: @"")
             autoStart:YES];
    return;
  }
  [self navigateToNearestGasStation];
}

-(void)checkLowFuelWarning{
  TRDOBDClient *obd = [TRDOBDClient sharedClient];
  if(!obd.isConnected || !obd.obdInitialized || !obd.hasLiveFuelLevel){
    self.lowFuelConfirmTicks = 0;
    return;
  }
  double fuelL = obd.fuelRemainingLiters;
  double pct = obd.fuelLevelPercent;
  // Ignore cluster 0x00 sweep when switching car IG-OFF
  if(fuelL < 0.8 || pct < 1.5){
    self.lowFuelConfirmTicks = 0;
    return;
  }
  double rangeKm = [self estimatedRangeKmForFuelLiters:fuelL];

  if(fuelL > 9.5 && pct > 21.0){
    self.lowFuelConfirmTicks = 0;
    self.lowFuelStage1Alerted = NO;
    self.lowFuelStage2Alerted = NO;
    return;
  }
  if(fuelL <= 7.0 || pct <= 15.5 || rangeKm <= 100.0){
    if(self.lowFuelConfirmTicks < 3){
      self.lowFuelConfirmTicks++;
      if(self.lowFuelConfirmTicks < 2) return;
    }
  }else{
    self.lowFuelConfirmTicks = 0;
  }
  if(!self.lowFuelStage2Alerted && (fuelL <= 4.5 || pct <= 10.0 || rangeKm <= 60.0)){
    self.lowFuelStage2Alerted = YES;
    self.lowFuelStage1Alerted = YES;
    [self showLowFuelPopupWithLiters:fuelL pct:pct rangeKm:rangeKm critical:YES isDemo:NO];
  }else if(!self.lowFuelStage1Alerted && (fuelL <= 7.0 || pct <= 15.5 || rangeKm <= 100.0)){
    self.lowFuelStage1Alerted = YES;
    [self showLowFuelPopupWithLiters:fuelL pct:pct rangeKm:rangeKm critical:NO isDemo:NO];
  }
}

-(void)testLowFuelWarning{
  [self showLowFuelPopupWithLiters:5.2 pct:11.6 rangeKm:98.0 critical:YES isDemo:YES];
}

-(void)showLowFuelPopupWithLiters:(double)fuelL pct:(double)pct rangeKm:(double)rangeKm critical:(BOOL)critical isDemo:(BOOL)isDemo{
  [self dismissLowFuelBanner];
  [self playLoudLowFuelAlarmSound];

  CGFloat w = self.view.bounds.size.width ?: 1024;
  CGFloat h = self.view.bounds.size.height ?: 768;
  UIView *dim = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, h)];
  dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.65];
  dim.layer.zPosition = 99990;

  CGFloat cw = 600, ch = 290;
  UIView *card = [[UIView alloc] initWithFrame:CGRectMake((w - cw)/2.0, (h - ch)/2.0, cw, ch)];
  card.backgroundColor = critical ? [UIColor colorWithRed:0.14 green:0.02 blue:0.03 alpha:0.98] : [UIColor colorWithRed:0.12 green:0.07 blue:0.01 alpha:0.98];
  card.opaque = YES;
  card.layer.cornerRadius = 18;
  card.layer.borderWidth = 2.5;
  card.layer.borderColor = critical ? [UIColor colorWithRed:1.0 green:0.20 blue:0.24 alpha:1.0].CGColor : [UIColor colorWithRed:1.0 green:0.75 blue:0.12 alpha:1.0].CGColor;
  [dim addSubview:card];

  UILabel *hdr = [[UILabel alloc] initWithFrame:CGRectMake(20, 14, cw - 40, 32)];
  hdr.font = [UIFont boldSystemFontOfSize:22];
  hdr.textColor = critical ? [UIColor colorWithRed:1.0 green:0.30 blue:0.34 alpha:1.0] : [UIColor colorWithRed:1.0 green:0.82 blue:0.22 alpha:1.0];
  hdr.text = isDemo
    ? (critical ? @"🚨 [ตัวอย่าง] แจ้งเตือนน้ำมันใกล้หมด!" : @"⚠️ [ตัวอย่าง] เตือนน้ำมันใกล้หมดล่วงหน้า")
    : (critical ? @"🚨 แจ้งเตือนด่วน: น้ำมันใกล้หมดถังแล้ว!" : @"⚠️ แจ้งเตือนล่วงหน้า: ควรเตรียมเติมน้ำมัน");
  [card addSubview:hdr];

  UILabel *mainStat = [[UILabel alloc] initWithFrame:CGRectMake(20, 52, cw - 40, 44)];
  mainStat.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:32] ?: [UIFont boldSystemFontOfSize:30];
  mainStat.textColor = [UIColor whiteColor];
  mainStat.text = [NSString stringWithFormat:@"เหลือ %.1f ลิตร (%.0f%%)  •  วิ่งต่อได้ ~%.0f กม.", fuelL, pct, rangeKm];
  mainStat.adjustsFontSizeToFitWidth = YES; mainStat.minimumScaleFactor = 0.72;
  [card addSubview:mainStat];

  UILabel *pumpLbl = [[UILabel alloc] initWithFrame:CGRectMake(20, 104, cw - 40, 62)];
  pumpLbl.tag = 951;
  pumpLbl.numberOfLines = 2;
  pumpLbl.font = [UIFont boldSystemFontOfSize:17.5];
  pumpLbl.textColor = [UIColor colorWithRed:0.35 green:0.95 blue:1.0 alpha:1.0];
  pumpLbl.text = self.fix ? @"🔍 กำลังค้นหาปั๊มน้ำมันที่ใกล้พิกัด GPS ที่สุด..." : @"📍 รอสัญญาณ GPS เพื่อเช็คระยะทางไปยังปั๊มน้ำมันใกล้เคียง (แตะปุ่มด้านล่างเพื่อนำทาง)";
  [card addSubview:pumpLbl];

  UILabel *subInfo = [[UILabel alloc] initWithFrame:CGRectMake(20, 174, cw - 40, 22)];
  subInfo.font = [UIFont boldSystemFontOfSize:13.0];
  subInfo.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
  subInfo.text = @"🔊 เสียงบี๊บเตือน + เสียงพูดไทยออกลำโพง iPad Mini 2 / รถยนต์ (เกณฑ์เตือน <15% และ <10%)";
  [card addSubview:subInfo];

  UIButton *navBtn = [UIButton buttonWithType:UIButtonTypeCustom];
  navBtn.frame = CGRectMake(20, 212, cw - 200, 56);
  navBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.55 blue:0.28 alpha:1.0];
  navBtn.layer.cornerRadius = 12; navBtn.layer.borderWidth = 1.5;
  navBtn.layer.borderColor = [UIColor colorWithRed:0.30 green:1.0 blue:0.60 alpha:0.9].CGColor;
  [navBtn setTitle:@"🗺️ นำทางไปปั๊มน้ำมันใกล้ที่สุด" forState:UIControlStateNormal];
  [navBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
  navBtn.titleLabel.font = [UIFont boldSystemFontOfSize:17.0];
  [navBtn addTarget:self action:@selector(navigateToFoundGasStation) forControlEvents:UIControlEventTouchUpInside];
  [card addSubview:navBtn];

  UIButton *okBtn = [UIButton buttonWithType:UIButtonTypeCustom];
  okBtn.frame = CGRectMake(cw - 166, 212, 146, 56);
  okBtn.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];
  okBtn.layer.cornerRadius = 12; okBtn.layer.borderWidth = 1.2;
  okBtn.layer.borderColor = [UIColor colorWithWhite:0.45 alpha:0.8].CGColor;
  [okBtn setTitle:@"✓ รับทราบ" forState:UIControlStateNormal];
  [okBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
  okBtn.titleLabel.font = [UIFont boldSystemFontOfSize:17.0];
  [okBtn addTarget:self action:@selector(dismissLowFuelBanner) forControlEvents:UIControlEventTouchUpInside];
  [card addSubview:okBtn];

  self.lowFuelBanner = dim;
  [self.view addSubview:dim];
  [self.view bringSubviewToFront:dim];

  self.nearestStationName = nil;
  self.nearestStationAddress = nil;
  self.nearestStationKm = 0.0;
  self.nearestStationLat = 0.0;
  self.nearestStationLon = 0.0;

  if(self.fix){
    CLLocation *curLoc = self.fix;
    MKLocalSearchRequest *req = [[MKLocalSearchRequest alloc] init];
    req.naturalLanguageQuery = @"ปั๊มน้ำมัน";
    req.region = MKCoordinateRegionMakeWithDistance(curLoc.coordinate, 25000, 25000);
    MKLocalSearch *search = [[MKLocalSearch alloc] initWithRequest:req];
    __weak Dashboard *weak = self;
    [search startWithCompletionHandler:^(MKLocalSearchResponse *resp, NSError *err){
      dispatch_async(dispatch_get_main_queue(), ^{
        MKMapItem *best = nil;
        double bestDist = 1e12;
        for(MKMapItem *item in resp.mapItems){
          CLLocation *loc = item.placemark.location;
          if(!loc) continue;
          double d = [curLoc distanceFromLocation:loc];
          if(d <= 50000.0 && d < bestDist){ bestDist = d; best = item; }
        }
        NSString *voiceMsg = nil;
        if(best){
          double dKm = bestDist / 1000.0;
          weak.nearestStationName = best.name ?: @"ปั๊มน้ำมัน";
          weak.nearestStationAddress = best.placemark.title ?: @"";
          weak.nearestStationKm = dKm;
          weak.nearestStationLat = best.placemark.coordinate.latitude;
          weak.nearestStationLon = best.placemark.coordinate.longitude;
          if(weak.lowFuelBanner){
            UILabel *pl = (UILabel *)[weak.lowFuelBanner viewWithTag:951];
            if(pl){
              pl.text = [NSString stringWithFormat:@"⛽ ปั๊มใกล้ที่สุด: %@ (ห่าง %.1f กม.)\n%@ — แตะปุ่มสีเขียวเพื่อนำทางทันที",
                         weak.nearestStationName, dKm, weak.nearestStationAddress];
            }
          }
          voiceMsg = [NSString stringWithFormat:@"แจ้งเตือน น้ำมันใกล้หมด เหลือ %.1f ลิตร วิ่งได้อีกประมาณ %.0f กิโลเมตร ปั๊มน้ำมันที่ใกล้ที่สุด %@ ห่าง %.1f กิโลเมตรครับ", fuelL, rangeKm, weak.nearestStationName, dKm];
        }else{
          if(weak.lowFuelBanner){
            UILabel *pl = (UILabel *)[weak.lowFuelBanner viewWithTag:951];
            if(pl) pl.text = @"⛽ แตะปุ่มสีเขียวด้านล่างเพื่อเปิดแผนที่ค้นหาปั๊มน้ำมันใกล้ที่สุด";
          }
          voiceMsg = [NSString stringWithFormat:@"แจ้งเตือน น้ำมันใกล้หมด เหลือ %.1f ลิตร วิ่งได้อีกประมาณ %.0f กิโลเมตร แนะนำให้แวะเติมน้ำมันครับ", fuelL, rangeKm];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          [weak speakQuickAlert:voiceMsg];
        });
      });
    }];
  }else{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      NSString *voiceMsg = [NSString stringWithFormat:@"แจ้งเตือน น้ำมันใกล้หมด เหลือ %.1f ลิตร วิ่งได้อีกประมาณ %.0f กิโลเมตร กรุณาแวะเติมน้ำมันครับ", fuelL, rangeKm];
      [self speakQuickAlert:voiceMsg];
    });
  }
}

-(void)navigateToNearestRestArea{
  [self dismissLowFuelBanner];
  [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
  [self openMapWithSearchQuery:@"คาเฟ่ จุดพักรถ"];
}

-(void)goSavedHomePlace{
  [self navigateToSavedPlaceSlot:@"home" label:@"🏠 บ้าน"];
}

-(void)goSavedWorkPlace{
  [self navigateToSavedPlaceSlot:@"work" label:@"🏢 ที่ทำงาน"];
}

-(void)navigateToSavedPlaceSlot:(NSString *)slot label:(NSString *)label{
  NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/saved-places.plist"];
  NSString *val = [d[slot] isKindOfClass:[NSString class]] ? [d[slot] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
  if(!val.length){
    [self showVoiceToast:[NSString stringWithFormat:@"📌 ยังไม่ได้ตั้งหมุด %@ — ตั้งได้ในหน้ารีโมตมือถือครับ", label] color:[UIColor colorWithRed:1.0 green:0.78 blue:0.28 alpha:1.0] autoHide:4.0];
    return;
  }
  NSDictionary *cmd = @{@"action": @"map", @"mode": @"carplay", @"val": val, @"at": @([[NSDate date] timeIntervalSince1970])};
  [cmd writeToFile:@"/var/mobile/codex-car/mobile-cmd.plist" atomically:YES];
  [self showVoiceToast:[NSString stringWithFormat:@"🧭 กำลังนำทางไป %@...", label] color:[UIColor colorWithRed:0.25 green:0.98 blue:0.65 alpha:1.0] autoHide:3.0];
  [self resolveAndNavigateMobileInput:val autoStart:YES];
}

static CGFloat sTRDPreBlackoutBrightness = -1.0;

-(void)handleDayNightLongPress:(UILongPressGestureRecognizer *)gr{
  if(gr.state == UIGestureRecognizerStateBegan){
    [self toggleBlackoutScreen];
  }
}

-(void)toggleBlackoutScreen{
  UIView *ov = [self.view viewWithTag:9888];
  if(ov){
    [UIView animateWithDuration:0.22 animations:^{ ov.alpha = 0.0; } completion:^(BOOL f){
      [ov removeFromSuperview];
      if(sTRDPreBlackoutBrightness >= 0.05 && sTRDPreBlackoutBrightness <= 1.0){
        [UIScreen mainScreen].brightness = sTRDPreBlackoutBrightness;
      }
      sTRDPreBlackoutBrightness = -1.0;
    }];
    return;
  }
  sTRDPreBlackoutBrightness = [UIScreen mainScreen].brightness;
  CGRect b = self.view.bounds;
  ov = [[UIView alloc] initWithFrame:b];
  ov.tag = 9888;
  ov.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  ov.backgroundColor = [UIColor blackColor];
  ov.alpha = 0.0;
  ov.layer.zPosition = 9900;
  ov.userInteractionEnabled = YES;
  UITapGestureRecognizer *wakeTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggleBlackoutScreen)];
  [ov addGestureRecognizer:wakeTap];

  UILabel *clk = [[UILabel alloc] initWithFrame:CGRectMake(24, b.size.height * 0.28, b.size.width - 48, 100)];
  clk.tag = 9889;
  clk.textAlignment = NSTextAlignmentCenter;
  clk.font = [UIFont monospacedDigitSystemFontOfSize:86.0 weight:UIFontWeightUltraLight];
  clk.textColor = [UIColor colorWithWhite:1.0 alpha:0.42];
  clk.autoresizingMask = UIViewAutoresizingFlexibleWidth;
  [ov addSubview:clk];

  UILabel *spd = [[UILabel alloc] initWithFrame:CGRectMake(24, b.size.height * 0.28 + 106, b.size.width - 48, 44)];
  spd.tag = 9890;
  spd.textAlignment = NSTextAlignmentCenter;
  spd.font = [UIFont monospacedDigitSystemFontOfSize:28.0 weight:UIFontWeightBold];
  spd.textColor = [UIColor colorWithRed:0.25 green:0.88 blue:1.0 alpha:0.48];
  spd.autoresizingMask = UIViewAutoresizingFlexibleWidth;
  [ov addSubview:spd];

  UILabel *sng = [[UILabel alloc] initWithFrame:CGRectMake(40, b.size.height * 0.28 + 162, b.size.width - 80, 28)];
  sng.tag = 9891;
  sng.textAlignment = NSTextAlignmentCenter;
  sng.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
  sng.textColor = [UIColor colorWithWhite:1.0 alpha:0.32];
  sng.autoresizingMask = UIViewAutoresizingFlexibleWidth;
  [ov addSubview:sng];

  UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(24, b.size.height - 54, b.size.width - 48, 24)];
  hint.textAlignment = NSTextAlignmentCenter;
  hint.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
  hint.textColor = [UIColor colorWithWhite:1.0 alpha:0.22];
  hint.text = @"🌙 โหมดพักหน้าจอกลางคืน  •  แตะตรงไหนก็ได้เพื่อปลุกจอ";
  hint.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
  [ov addSubview:hint];

  [self.view addSubview:ov];
  [self.view bringSubviewToFront:ov];
  [self updateBlackoutDisplay];
  [UIView animateWithDuration:0.28 animations:^{ ov.alpha = 1.0; } completion:^(BOOL f){
    [UIScreen mainScreen].brightness = 0.03;
  }];
}

-(void)updateBlackoutDisplay{
  UIView *ov = [self.view viewWithTag:9888];
  if(!ov) return;
  UILabel *clk = (UILabel *)[ov viewWithTag:9889];
  UILabel *spd = (UILabel *)[ov viewWithTag:9890];
  UILabel *sng = (UILabel *)[ov viewWithTag:9891];
  if(clk && self.clockFormat) clk.text = [self.clockFormat stringFromDate:[NSDate date]];
  TRDOBDClient *obd = [TRDOBDClient sharedClient];
  int kmh = obd.isConnected ? (int)round(obd.currentSpeedKmh) : (self.fix && self.fix.speed >= 0 ? (int)round(self.fix.speed * 3.6) : 0);
  NSString *gear = (obd.currentGear.length ? obd.currentGear : (kmh >= 1 ? @"D" : @"P"));
  int soc = (int)round((obd.hybridBatterySOC > 0.5) ? obd.hybridBatterySOC : 0.0);
  if(spd) spd.text = [NSString stringWithFormat:@"%d km/h  •  GEAR %@  •  HV %d%%", MAX(0, kmh), gear, MAX(0, soc)];
  if(sng){
    NSString *st = self.song.text.length ? self.song.text : @"";
    sng.text = st.length ? [NSString stringWithFormat:@"♪  %@", st] : @"";
  }
}

-(void)openSpeedDial{
 NSUserDefaults *p = [NSUserDefaults standardUserDefaults];
 NSString *savedNum = [p stringForKey:@"TRDICENumber"];
 NSString *savedName = [p stringForKey:@"TRDICEName"] ?: @"Family / ICE";
 TRDSettingsMenu *m = [self settingsMenu:@"❤️ SPEED DIAL / CONTACT" message:savedNum.length ? [NSString stringWithFormat:@"Primary contact: %@ (%@)", savedName, savedNum] : @"No speed dial contact set yet."];
 if(savedNum.length){
  [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"📞 Call %@ (%@)", savedName, savedNum] style:0 handler:^(TRDSettingAction *a){
   [self callNumber:savedNum];
  }]];
 }
 [m addAction:[TRDSettingAction actionWithTitle:@"✏️ Set / Change Speed Dial Number" style:0 handler:^(TRDSettingAction *a){
  [self promptSetSpeedDial];
 }]];
 [self presentSettingsMenu:m];
}

-(void)promptSetSpeedDial{
 UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Set Speed Dial" message:@"Enter name and phone number for 1-tap calling" preferredStyle:UIAlertControllerStyleAlert];
 [alert addTextFieldWithConfigurationHandler:^(UITextField *t){ t.placeholder = @"Contact Name (e.g. Home, Wife)"; }];
 [alert addTextFieldWithConfigurationHandler:^(UITextField *t){ t.placeholder = @"Phone Number"; t.keyboardType = UIKeyboardTypePhonePad; }];
 [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
 [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
  NSString *name = alert.textFields[0].text;
  NSString *num = alert.textFields[1].text;
  if(num.length){
   [[NSUserDefaults standardUserDefaults] setObject:name.length ? name : @"Speed Dial" forKey:@"TRDICEName"];
   [[NSUserDefaults standardUserDefaults] setObject:num forKey:@"TRDICENumber"];
   [[NSUserDefaults standardUserDefaults] synchronize];
  }
  [self openSpeedDial];
 }]];
 [self presentViewController:alert animated:YES completion:nil];
}

-(void)trackOdometerUpdates{
 NSUserDefaults *p=[NSUserDefaults standardUserDefaults];
 double curTripMeters=self.trip.meters;
 double lastTracked=[p doubleForKey:@"TRDLastTrackedTripMeters"];
 if(curTripMeters>lastTracked){
  double deltaKm=(curTripMeters-lastTracked)/1000.0;
  double total=[p doubleForKey:@"TRDTotalOdometer"]+deltaKm;
  [p setDouble:total forKey:@"TRDTotalOdometer"];
  [p setDouble:curTripMeters forKey:@"TRDLastTrackedTripMeters"];
 }else if(curTripMeters<lastTracked){
  [p setDouble:curTripMeters forKey:@"TRDLastTrackedTripMeters"];
 }
}

-(void)fetchWeatherForCoordinate:(CLLocationCoordinate2D)coord{
 if(fabs(coord.latitude)<0.001 && fabs(coord.longitude)<0.001)return;
 NSString *urlStr=[NSString stringWithFormat:@"https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current=temperature_2m,weather_code,rain",coord.latitude,coord.longitude];
 NSURL *url=[NSURL URLWithString:urlStr];
 if(!url)return;
 NSMutableURLRequest *req=[NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:4.0];
 [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
  if(!data || error)return;
  NSDictionary *json=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  NSDictionary *cur=json[@"current"];
  if(cur){
   dispatch_async(dispatch_get_main_queue(), ^{
    self.currentTemperature=[cur[@"temperature_2m"] floatValue];
    self.currentRainMm=[cur[@"rain"] floatValue];
    self.currentWeatherCode=[cur[@"weather_code"] integerValue];
    self.rainDetected=(self.currentRainMm>0.0f || (self.currentWeatherCode>=51 && self.currentWeatherCode<=99));
   });
  }
 }] resume];
}

-(void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray *)locations{self.gpsUpdates++;self.gpsError=nil;self.fix=[locations lastObject];if(self.fix && fabs(self.fix.coordinate.latitude)>0.5 && fabs(self.fix.coordinate.longitude)>0.5){NSUserDefaults *ud=[NSUserDefaults standardUserDefaults];[ud setDouble:self.fix.coordinate.latitude forKey:@"TRDLastKnownLat"];[ud setDouble:self.fix.coordinate.longitude forKey:@"TRDLastKnownLon"];}BOOL wasRunning=self.trip.running;for(CLLocation *fix in locations){double fixKmh=(fix&&fix.speed>=0)?(fix.speed*3.6):0.0;if(fixKmh>=2.0&&fix.horizontalAccuracy>=0&&fix.horizontalAccuracy<=45.0){[self.trip accept:fix now:[NSDate date]];}else{[self.trip breakSegment];}}if(wasRunning!=self.trip.running||!self.lastTripSavedAt||-[self.lastTripSavedAt timeIntervalSinceNow]>=5)[self saveTrip];double spd=(self.fix.speed>=0)?(self.fix.speed*3.6):0;if(spd>=2.0)[[TRDOBDClient sharedClient] integrateFallbackFuelForDistanceKm:(self.trip.meters/1000.0) speedKmh:spd dtSeconds:1.0];
 [self trackOdometerUpdates];
 [self checkSpeedCamerasNearLocation:self.fix];
 if(!self.hasFetchedWeather && self.fix && self.fix.horizontalAccuracy>0 && self.fix.horizontalAccuracy<=1000){
  self.hasFetchedWeather=YES;
  [self fetchWeatherForCoordinate:self.fix.coordinate];
 }if([UIApplication sharedApplication].applicationState!=UIApplicationStateBackground){[self refreshSpeed];[self refreshTrip];[self updateMapCar];}}
-(void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error{self.gpsError=error.description;self.fix=nil;[self.trip breakSegment];[self saveTrip];[self refreshSpeed];[self refreshTrip];}
-(BOOL)launchBundleApp:(NSString *)identifier{
 if(!identifier.length || [identifier isEqualToString:@"com.apple.camera"])return NO;
 if([@[@"com.codex.h109viewer",@"com.codex.cardash",@"com.legacymusic.app",@"com.himais0giiiin.ytnine"] containsObject:identifier])
  [[TRDOBDClient sharedClient] noteOBDAppTransition:identifier];
 static uint64_t trdLaunchGeneration=0;
 uint64_t gen=++trdLaunchGeneration;
 [self logNavigation:[NSString stringWithFormat:@"launchBundleApp: %@",identifier]];
 if([identifier isEqualToString:@"com.codex.h109viewer"] || [identifier isEqualToString:@"com.codex.cardash"]){
  const char *notif=[identifier isEqualToString:@"com.codex.h109viewer"]?"com.codex.trd.launch.h109viewer":"com.codex.trd.launch.cardash";
  notify_post(notif);
  __weak typeof(self) weakSelf=self;
  dispatch_async(dispatch_get_main_queue(),^{
   [weakSelf refreshNowPlaying];
  });
  if([identifier isEqualToString:@"com.codex.h109viewer"] && [UIApplication sharedApplication].applicationState!=UIApplicationStateBackground){
   NSString *targetID=[identifier copy];
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.65*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
    if(gen!=trdLaunchGeneration)return;
    if([UIApplication sharedApplication].applicationState!=UIApplicationStateActive)return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
     Class wsClass=NSClassFromString(@"LSApplicationWorkspace");
     if(!wsClass){
      dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices", RTLD_LAZY);
      wsClass=NSClassFromString(@"LSApplicationWorkspace");
     }
     id ws=(wsClass && [wsClass respondsToSelector:@selector(defaultWorkspace)])?((id (*)(id, SEL))objc_msgSend)(wsClass,@selector(defaultWorkspace)):nil;
     if(ws && [ws respondsToSelector:@selector(openApplicationWithBundleID:)]){
      ((BOOL (*)(id, SEL, NSString *))objc_msgSend)(ws,@selector(openApplicationWithBundleID:),targetID);
     }
    });
   });
  }
  return YES;
 }
 if([identifier isEqualToString:@"com.apple.Preferences"] && (&UIApplicationOpenSettingsURLString != NULL)){
  NSURL *settingsURL=[NSURL URLWithString:UIApplicationOpenSettingsURLString];
  UIApplication *app=[UIApplication sharedApplication];
  if(settingsURL && [app canOpenURL:settingsURL]){
   [app openURL:settingsURL];
   [self refreshNowPlaying];
   return YES;
  }
 }
 NSDictionary *schemeMap=@{
  @"com.himais0giiiin.ytnine":@"ytnine://",
  @"com.google.ios.youtube":@"youtube://",
  @"com.legacymusic.app":@"legacymusic://",
  @"com.apple.Maps":@"maps://"
 };
 NSString *schemeStr=schemeMap[identifier];
 if(schemeStr.length){
  NSURL *targetURL=[NSURL URLWithString:schemeStr];
  UIApplication *app=[UIApplication sharedApplication];
  NSString *targetID=[identifier copy];
  __weak typeof(self) weakSelf=self;
  void (^sbFallback)(void)=^{
   if([targetID isEqualToString:@"com.himais0giiiin.ytnine"])notify_post("com.codex.trd.launch.ytnine");
   else if([targetID isEqualToString:@"com.legacymusic.app"])notify_post("com.codex.trd.launch.legacymusic");
   dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
    Class wsClass=NSClassFromString(@"LSApplicationWorkspace");
    if(!wsClass){
     dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices", RTLD_LAZY);
     wsClass=NSClassFromString(@"LSApplicationWorkspace");
    }
    id ws=(wsClass && [wsClass respondsToSelector:@selector(defaultWorkspace)])?((id (*)(id, SEL))objc_msgSend)(wsClass,@selector(defaultWorkspace)):nil;
    BOOL launched=NO;
    if(ws && [ws respondsToSelector:@selector(openApplicationWithBundleID:)]){
     launched=((BOOL (*)(id, SEL, NSString *))objc_msgSend)(ws,@selector(openApplicationWithBundleID:),targetID);
    }
    if(!launched){
     void *sbs=dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
     if(sbs){
      int (*launch)(CFStringRef, Boolean)=(int (*)(CFStringRef, Boolean))dlsym(sbs, "SBSLaunchApplicationWithIdentifier");
      if(launch && launch((__bridge CFStringRef)targetID, false)==0)launched=YES;
     }
    }
    if(!launched){
     dispatch_async(dispatch_get_main_queue(),^{
      Dashboard *v=weakSelf;
      if(v && [UIApplication sharedApplication].applicationState==UIApplicationStateActive){
       [v logNavigation:[NSString stringWithFormat:@"launch failed: %@",targetID]];
      }
     });
    }
   });
  };
  if(targetURL && [app respondsToSelector:@selector(openURL:options:completionHandler:)]){
   [app openURL:targetURL options:@{} completionHandler:^(BOOL success){
    [weakSelf logNavigation:[NSString stringWithFormat:@"openURL %@ -> %d",schemeStr,success?1:0]];
    if(success){
     [weakSelf refreshNowPlaying];
    }else{
     sbFallback();
    }
   }];
   return YES;
  }
  if(targetURL && [app openURL:targetURL]){
   [self logNavigation:[NSString stringWithFormat:@"legacy openURL %@ -> 1",schemeStr]];
   [self refreshNowPlaying];
   return YES;
  }
 }
 Class wsClass=NSClassFromString(@"LSApplicationWorkspace");
 if(!wsClass){
  dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices", RTLD_LAZY);
  wsClass=NSClassFromString(@"LSApplicationWorkspace");
 }
 id ws=(wsClass && [wsClass respondsToSelector:@selector(defaultWorkspace)])?((id (*)(id, SEL))objc_msgSend)(wsClass,@selector(defaultWorkspace)):nil;
 if(ws && [ws respondsToSelector:@selector(applicationIsInstalled:)]){
  BOOL installed=((BOOL (*)(id, SEL, NSString *))objc_msgSend)(ws,@selector(applicationIsInstalled:),identifier);
  if(!installed)return NO;
 }
 if(ws && [ws respondsToSelector:@selector(openApplicationWithBundleID:)]){
  NSString *targetID=[identifier copy];
  __weak typeof(self) weakSelf=self;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
   BOOL launched=((BOOL (*)(id, SEL, NSString *))objc_msgSend)(ws,@selector(openApplicationWithBundleID:),targetID);
   if(!launched){
    void *sbs=dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    if(sbs){
     int (*launch)(CFStringRef, Boolean)=(int (*)(CFStringRef, Boolean))dlsym(sbs, "SBSLaunchApplicationWithIdentifier");
     if(launch && launch((__bridge CFStringRef)targetID, false)==0){
      launched=YES;
     }
    }
   }
   if(launched){
    dispatch_async(dispatch_get_main_queue(),^{
     [weakSelf refreshNowPlaying];
    });
   }
  });
  return YES;
 }
 void *sbs=dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
 if(sbs){
  int (*launch)(CFStringRef, Boolean)=(int (*)(CFStringRef, Boolean))dlsym(sbs, "SBSLaunchApplicationWithIdentifier");
  if(launch&&launch((__bridge CFStringRef)identifier, false)==0){
   [self refreshNowPlaying];
   return YES;
  }
 }
 return NO;
}
-(void)send:(NSString *)identifier{
 if(!identifier.length||self.commandsPending>=4)return;self.commandsPending++;self.lastAction=identifier;
 if([identifier rangeOfString:@"."].location!=NSNotFound && ![identifier hasPrefix:@"libactivator."]){
  if([self launchBundleApp:identifier]){
   self.commandsPending--;
   return;
  }
 }
 static dispatch_queue_t queue;static dispatch_once_t once;dispatch_once(&once,^{queue=dispatch_queue_create("com.codex.cardash.commands",DISPATCH_QUEUE_SERIAL);});
 __weak Dashboard *weak=self;dispatch_async(queue,^{@autoreleasepool{char *args[]={(char *)"/usr/bin/activator",(char *)"send",(char *)identifier.UTF8String,NULL};BOOL ok=TRDRun(args[0],args,5,NULL,NULL);
 dispatch_async(dispatch_get_main_queue(),^{Dashboard *v=weak;if(!v)return;if(v.commandsPending)v.commandsPending--;if(!ok){v.notice=@"Command unavailable. Tap to retry.";v.noticeUntil=[NSDate dateWithTimeIntervalSinceNow:4];v.song.text=v.notice;}else [v refreshNowPlaying];});}});
}
-(void)teardownMapWebView{if(self.mapWebView){[self.mapWebView stopLoading];[self.mapWebView loadHTMLString:@"" baseURL:nil];[self.mapWebView removeFromSuperview];self.mapWebView.delegate=nil;self.mapWebView=nil;}self.mapContainer.hidden=YES;}
-(UIWebView *)ensureMapWebView{if(!self.mapWebView){NSURLCache *cache=[NSURLCache sharedURLCache];cache.memoryCapacity=2*1024*1024;cache.diskCapacity=24*1024*1024;self.mapWebView=[[UIWebView alloc]initWithFrame:self.mapContainer.bounds];self.mapWebView.backgroundColor=[UIColor clearColor];self.mapWebView.opaque=NO;self.mapWebView.scrollView.backgroundColor=[UIColor colorWithRed:0.067 green:0.075 blue:0.10 alpha:1.0];self.mapWebView.scalesPageToFit=NO;self.mapWebView.scrollView.scrollEnabled=NO;self.mapWebView.scrollView.bounces=NO;self.mapWebView.delegate=self;[self.mapContainer addSubview:self.mapWebView];}return self.mapWebView;}
-(void)openCarPlay{if(![self authorizeMapNavigation:YES])return;[self logNavigation:@"opened CarPlay"];self.navGuardUntil=[NSProcessInfo processInfo].systemUptime+0.18;if(self.welcome)[self hideWelcome];if(self.tripSummaryCard){[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideTripSummary) object:nil];[self.tripSummaryCard removeFromSuperview];self.tripSummaryCard=nil;}[self dismissLowFuelBanner];[self.settingsSheet dismiss];notify_post("com.codex.trd.network.internet.force");self.tripMode=NO;self.mapMode=NO;self.musicMode=NO;self.driveMode=NO;self.focused=NO;self.carplayMode=YES;self.carplayGridMode=NO;[self.view setNeedsLayout];[self.view layoutIfNeeded];[self ensureMapWebView];if(!self.mapWebView.request)[self loadMapHTML];else if(!self.mapWebView.loading)[self.mapWebView stringByEvaluatingJavaScriptFromString:@"if(window.map){window.map.invalidateSize(false);}if(!window.navActive){var sc=document.getElementById('search-container');if(sc)sc.style.display='block';var lb=document.getElementById('layer-bar');if(lb){lb.style.display='-webkit-flex';lb.style.display='flex';}}"];[self updateMapCarForce:YES];[self update];}
-(void)toggleCarPlayGrid{self.carplayGridMode=!self.carplayGridMode;[self.view setNeedsLayout];}
-(void)carplayTapMap{if(self.carplayGridMode){self.carplayGridMode=NO;[self.view setNeedsLayout];}else if(self.mapWebView.request && !self.mapWebView.loading){[self.mapWebView stringByEvaluatingJavaScriptFromString:@"if(window.recenter)window.recenter();"];}}
-(void)carplayTapMusic{if(self.carplayGridMode){self.carplayGridMode=NO;[self.view setNeedsLayout];}[self showMusicSources:nil];}
-(void)carplayGridMusic{self.carplayGridMode=NO;[self.view setNeedsLayout];[self showMusicSources:nil];}
-(void)carplayGridMap{self.carplayGridMode=NO;[self.view setNeedsLayout];}
-(void)carplayGridTrip{self.carplayMode=NO;self.carplayGridMode=NO;[self openTrip];}
-(void)carplayGridSettings{[self carSettings];}
-(void)handleEdgePan:(UIScreenEdgePanGestureRecognizer *)gesture{if(gesture.state==UIGestureRecognizerStateBegan||gesture.state==UIGestureRecognizerStateRecognized){if(self.carplayMode||self.mapMode)[self homePage];}}
-(void)prepareForExternalAppLaunch{
 if(self.welcome)[self hideWelcome];
 [self.settingsSheet dismiss];
 self.mapContainer.hidden=YES;
 NSUserDefaults *ud=[NSUserDefaults standardUserDefaults];
 [ud setBool:YES forKey:@"TRDSkipNextLaunchWelcome"];
 [ud setDouble:[[NSDate date] timeIntervalSince1970] forKey:@"TRDLastActiveTimestamp"];
 [ud synchronize];
}
-(void)openYouTubeSource{
 [self cancelNavigationTouch:nil forEvent:nil];
 [self prepareForExternalAppLaunch];
 self.radioGeneration++;
 if(self.radioPlayer){[self.radioPlayer pause];[self.radioPlayer replaceCurrentItemWithPlayerItem:nil];self.radioPlayer=nil;}
 [self setCarDashRemoteControlEnabled:NO];
 BOOL launchedFromDrive = self.driveMode;
 [@{@"fromDrive":@(launchedFromDrive), @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/yt-launch-mode.plist" atomically:YES];
 if(!launchedFromDrive){
  self.autoDriveSuppressed = YES;
 }
 [self logNavigation:launchedFromDrive ? @"opening YouTube from Drive (auto-return)" : @"opening YouTube from Home (stay in YouTube)"];
 notify_post("com.codex.trd.network.internet.force");
 [self send:@"com.himais0giiiin.ytnine"];
}
-(void)logNavigation:(NSString *)message{
 [[TRDOBDClient sharedClient] obdLog:@"NAV %@",message];
}
-(void)logNavigationReject:(NSString *)reason{
 NSTimeInterval now=[NSProcessInfo processInfo].systemUptime;
 if([self.lastNavigationRejectReason isEqualToString:reason] && now-self.lastNavigationRejectAt<5.0)return;
 self.lastNavigationRejectReason=reason;
 self.lastNavigationRejectAt=now;
 [self logNavigation:[@"blocked: " stringByAppendingString:reason]];
}
-(BOOL)isNavigationControlVisible:(UIButton *)button{
 if(!button || !button.enabled || !button.window)return NO;
 for(UIView *v=button;v;v=v.superview){
  if(v.hidden || v.alpha<=0.01 || !v.userInteractionEnabled)return NO;
 }
 return YES;
}
-(void)cancelNavigationTouch:(id)sender forEvent:(UIEvent *)event{
 self.navTouchDownTag=0;
 self.navTrackingTouch=nil;
 self.navTouchDownAt=0;
}
-(void)navTouchDown:(UIButton *)button forEvent:(UIEvent *)event{
 [self cancelNavigationTouch:nil forEvent:nil];
 NSTimeInterval now=[NSProcessInfo processInfo].systemUptime;
 if(self.navGuardUntil > now + 2.0)self.navGuardUntil=now;
 if(now<self.navGuardUntil || self.welcome || self.tripSummaryCard || self.settingsSheet || self.featureExplanationBanner ||
    ![self isNavigationControlVisible:button] || !event || event.type!=UIEventTypeTouches)return;
 NSSet *viewTouches=[event touchesForView:button];
 UITouch *touch=[viewTouches anyObject]?:[event.allTouches anyObject];
 if(!touch)return;
 CGPoint point=[touch locationInView:button];
 if(touch.phase!=UITouchPhaseBegan || !CGRectContainsPoint(CGRectInset(button.bounds,-10,-10),point))return;
 self.navTrackingTouch=touch;
 self.navTouchDownTag=button.tag;
 self.navTouchDownPoint=point;
 self.navTouchDownAt=now;
}
-(BOOL)acceptNavigationTouch:(UIButton *)button forEvent:(UIEvent *)event{
 NSTimeInterval now=[NSProcessInfo processInfo].systemUptime;
 if(self.navGuardUntil > now + 2.0)self.navGuardUntil=now;
 UITouch *tracked=self.navTrackingTouch;
 NSInteger tag=self.navTouchDownTag;
 NSTimeInterval held=now-self.navTouchDownAt;
 CGPoint origin=self.navTouchDownPoint;
 [self cancelNavigationTouch:nil forEvent:nil];
 if(now<self.navGuardUntil || self.welcome || self.tripSummaryCard || self.settingsSheet || self.featureExplanationBanner){
  [self logNavigationReject:@"cooldown or overlay"];return NO;
 }
 if(![self isNavigationControlVisible:button]){
  [self logNavigationReject:@"invisible control"];return NO;
 }
 if(event && event.type==UIEventTypeTouches){
  NSSet *viewTouches=[event touchesForView:button];
  UITouch *touch=[viewTouches anyObject]?:[event.allTouches anyObject];
  if(!touch){
   [self logNavigationReject:@"missing touch"];return NO;
  }
  CGPoint point=[touch locationInView:button];
  if(tracked!=nil && (touch!=tracked || touch.phase!=UITouchPhaseEnded || tag!=button.tag || held>4.0 ||
     !CGRectContainsPoint(CGRectInset(button.bounds,-10,-10),point) || hypot(point.x-origin.x,point.y-origin.y)>36.0)){
   [self logNavigationReject:@"unmatched, dragged or edge touch"];return NO;
  }
  if(tracked==nil && !CGRectContainsPoint(CGRectInset(button.bounds,-10,-10),point)){
   [self logNavigationReject:@"outside bounds"];return NO;
  }
 }
 if(self.lastNavigationAcceptedAt>0 && now-self.lastNavigationAcceptedAt<0.12){
  [self logNavigationReject:@"repeat touch"];return NO;
 }
 self.lastNavigationAcceptedAt=now;
 [self logNavigation:[NSString stringWithFormat:@"touch accepted: %@",button.accessibilityLabel?:@"navigation"]];
 return YES;
}
-(void)requestMapURL:(BOOL)isCarPlay{
 NSUInteger generation=++self.mapURLRequestGeneration;
 [self logNavigation:isCarPlay?@"URL requested CarPlay":@"URL requested Maps"];
 [self retryMapURL:@{@"generation":@(generation),@"carplay":@(isCarPlay),@"attempt":@0}];
}
-(void)retryMapURL:(NSDictionary *)request{
 if([request[@"generation"]unsignedIntegerValue]!=self.mapURLRequestGeneration)return;
 NSTimeInterval now=[NSProcessInfo processInfo].systemUptime;
 if([UIApplication sharedApplication].applicationState==UIApplicationStateActive && now>=self.navGuardUntil &&
    !self.welcome && !self.tripSummaryCard && !self.settingsSheet && !self.featureExplanationBanner){
  if([request[@"carplay"]boolValue])[self openCarPlay];else[self openMap];
  return;
 }
 NSUInteger attempt=[request[@"attempt"]unsignedIntegerValue];
 if(attempt>=12){[self logNavigationReject:@"URL could not present navigation confirmation"];return;}
 NSDictionary *next=@{@"generation":request[@"generation"],@"carplay":request[@"carplay"],@"attempt":@(attempt+1)};
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.25*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[self retryMapURL:next];});
}
-(BOOL)authorizeMapNavigation:(BOOL)isCarPlay{
 BOOL authorized=self.mapNavigationAuthorized;
 self.mapNavigationAuthorized=NO;
 NSTimeInterval now=[NSProcessInfo processInfo].systemUptime;
 if(now<self.navGuardUntil || [UIApplication sharedApplication].applicationState!=UIApplicationStateActive ||
    self.welcome || self.tripSummaryCard || self.settingsSheet || self.featureExplanationBanner){
  [self logNavigationReject:@"map request during cooldown, background or overlay"];return NO;
 }
 if(authorized)return YES;
 NSUserDefaults *ud=[NSUserDefaults standardUserDefaults];
 BOOL guard=[ud objectForKey:@"TRDMapConfirmGuard"]?[ud boolForKey:@"TRDMapConfirmGuard"]:NO;
 if(guard){[self confirmOpenMapDestination:isCarPlay];return NO;}
 [self logNavigation:@"map confirmation disabled in settings"];
 return YES;
}
-(void)confirmOpenMapDestination:(BOOL)isCarPlay{
 if(self.settingsSheet || self.welcome || self.tripSummaryCard || self.featureExplanationBanner ||
    [NSProcessInfo processInfo].systemUptime<self.navGuardUntil)return;
 NSUInteger generation=++self.mapConfirmationGeneration;
 NSTimeInterval deadline=[NSProcessInfo processInfo].systemUptime+5.0;
 NSString *title=isCarPlay?@"Open CarPlay & Maps?":@"Open Maps?";
 TRDSettingsMenu *confirm=[self settingsMenu:title message:@"Hold CONFIRM for 0.5 seconds. This closes after 5 seconds."];
 confirm.requiresIntentionalTouch=YES;
 confirm.minimumActionHoldDuration=0.45;
 confirm.intentionalTouchArmedAt=[NSProcessInfo processInfo].systemUptime+0.15;
 __weak Dashboard *weak=self;
 [confirm addAction:[TRDSettingAction actionWithTitle:@"Hold to CONFIRM (0.5 s)" style:0 handler:^(TRDSettingAction *a){
  Dashboard *v=weak;
  if(!v)return;
  if(generation!=v.mapConfirmationGeneration || [NSProcessInfo processInfo].systemUptime>=deadline){
   [v logNavigationReject:@"expired or cancelled confirmation"];return;
  }
  v.mapConfirmationGeneration++;
  v.mapNavigationAuthorized=YES;
  [v logNavigation:@"map hold confirmed"];
  if(isCarPlay)[v openCarPlay];else[v openMap];
 }]];
 [confirm addAction:[TRDSettingAction actionWithTitle:@"Cancel - stay on Dashboard" style:0 handler:^(TRDSettingAction *a){
  Dashboard *v=weak;if(v){v.mapConfirmationGeneration++;[v logNavigation:@"map confirmation cancelled"];}
 }]];
 [self presentSettingsMenu:confirm];
 [self logNavigation:isCarPlay?@"CarPlay confirmation shown":@"Maps confirmation shown"];
 __weak TRDSettingsMenu *weakConfirm=confirm;
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(5.0*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
  Dashboard *v=weak;
  if(v && weakConfirm && v.settingsSheet==weakConfirm){
   v.mapConfirmationGeneration++;
   [v.settingsSheet dismiss];
   [v logNavigation:@"map confirmation expired"];
  }
 });
}
-(void)carplayHomeTouch:(UIButton *)button forEvent:(UIEvent *)event{
 if([self acceptNavigationTouch:button forEvent:event])[self toggleCarPlayGrid];
}
-(void)carplayDockTouch:(UIButton *)button forEvent:(UIEvent *)event{
 if(![self acceptNavigationTouch:button forEvent:event])return;
 switch(button.tag-9100){
  case 0:[self carplayTapMap];break;case 1:[self carplayTapMusic];break;
  case 2:[self openYouTubeSource];break;case 3:[self openCamera];break;case 4:[self openDriveEQ];break;
 }
}
-(void)carplayGridTouch:(UIButton *)button forEvent:(UIEvent *)event{
 if(![self acceptNavigationTouch:button forEvent:event])return;
 switch(button.tag-9200){
  case 0:[self carplayGridMusic];break;case 1:[self carplayGridMap];break;
  case 2:[self openYouTubeSource];break;case 3:[self openCamera];break;
  case 4:[self openDriveEQ];break;case 5:[self carplayGridTrip];break;
  case 6:[self carplayGridSettings];break;case 7:[self homePage];break;
 }
}
-(void)navigate:(UIButton *)button forEvent:(UIEvent *)event{
 if(![self acceptNavigationTouch:button forEvent:event])return;
 switch(button.tag){
  case 60:[self homePage];break;
  case 66:
   if(self.carplayMode) return;
   [self openCarPlay];break;
  case 61:if(self.musicMode){[self showMusicSources:button];}else{[self openMusic];}break;
  case 62:
   if(self.mapMode) return;
   [self openMap];break;
  case 63:[self openDriveEQ];break;
  case 64:[self screenOff];break;
  case 65:[self openCamera];break;
  case 67:[self openYouTubeSource];break;
  case 68:[self carSettings];break;
 }
}
-(void)homePage{[self cancelNavigationTouch:nil forEvent:nil];self.mapConfirmationGeneration++;self.mapURLRequestGeneration++;self.mapNavigationAuthorized=NO;self.navGuardUntil=[NSProcessInfo processInfo].systemUptime+0.12;[self hideFeatureExplanation];[self dismissLowFuelBanner];if(self.welcome)[self hideWelcome];if(self.tripSummaryCard){[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideTripSummary) object:nil];[self.tripSummaryCard removeFromSuperview];self.tripSummaryCard=nil;}notify_post("com.codex.trd.network.internet");[self.settingsSheet dismiss];[self ensureActiveRunLoopHealth];self.mapContainer.hidden=YES;self.tripMode=NO;self.mapMode=NO;self.carplayMode=NO;self.carplayGridMode=NO;if(self.driveMode){self.autoDriveSuppressed=YES;self.movingSince=nil;[self.driveCar stop];}self.manualDriveActive=NO;self.driveMode=NO;self.musicMode=NO;self.focused=NO;self.returnTap.enabled=NO;self.song.numberOfLines=1;self.heading.hidden=NO;self.owner.hidden=NO;self.modeButton.hidden=NO;self.driveButton.hidden=NO;self.nightButton.hidden=NO;self.statusStrip.hidden=NO;[self.driveButton setTitle:@"DRIVE MODE" forState:UIControlStateNormal];[self.view setNeedsLayout];}
-(void)openMusic{self.offlinePlaybackActive=NO;if(self.radioPlayer){[self.radioPlayer pause];[self.radioPlayer replaceCurrentItemWithPlayerItem:nil];self.radioPlayer=nil;}[self setCarDashRemoteControlEnabled:NO];notify_post("com.codex.trd.network.internet.force");[self showMusicSources:nil];}
-(void)executeOrQueueMapJS:(NSString *)js{
  if(!js.length) return;
  if(self.mapWebView && self.mapWebView.request && !self.mapWebView.loading){
    [self updateMapCarForce:YES];
    [self.mapWebView stringByEvaluatingJavaScriptFromString:js];
  }else{
    self.pendingMapJS = js;
  }
}
-(void)openMapToLat:(double)lat lon:(double)lon name:(NSString *)name address:(NSString *)address autoStart:(BOOL)autoStart{
  self.mapNavigationAuthorized = YES;
  self.navGuardUntil = 0;
  [self openMap];
  NSString *jsName = TRDJSStringLiteral(name ?: @"จุดหมาย");
  NSString *jsAddr = TRDJSStringLiteral(address ?: @"");
  NSString *js = [NSString stringWithFormat:@"if(window.selectLocation){window.selectLocation(%.6f,%.6f,%@,%@);if(%@&&window.startNavigation){window.startNavigation();}}",
                  lat, lon, jsName, jsAddr, autoStart ? @"true" : @"false"];
  [self executeOrQueueMapJS:js];
}
-(void)openCarPlayToLat:(double)lat lon:(double)lon name:(NSString *)name address:(NSString *)address autoStart:(BOOL)autoStart{
  self.mapNavigationAuthorized = YES;
  self.navGuardUntil = 0;
  [self openCarPlay];
  if(self.carplayGridMode)[self toggleCarPlayGrid];
  NSString *jsName = TRDJSStringLiteral(name ?: @"จุดหมาย");
  NSString *jsAddr = TRDJSStringLiteral(address ?: @"");
  NSString *js = [NSString stringWithFormat:@"if(window.selectLocation){window.selectLocation(%.6f,%.6f,%@,%@);if(%@&&window.startNavigation){window.startNavigation();}}",
                  lat, lon, jsName, jsAddr, autoStart ? @"true" : @"false"];
  [self executeOrQueueMapJS:js];
}
-(void)openMapWithSearchQuery:(NSString *)query{
  self.mapNavigationAuthorized = YES;
  self.navGuardUntil = 0;
  [self openMap];
  NSString *jsQ = TRDJSStringLiteral(query ?: @"ปั๊มน้ำมัน");
  NSString *js = [NSString stringWithFormat:@"if(window.quickSearch){window.quickSearch(%@);}", jsQ];
  [self executeOrQueueMapJS:js];
}
-(void)openMap{if(![self authorizeMapNavigation:NO])return;[self logNavigation:@"opened Maps"];self.navGuardUntil=[NSProcessInfo processInfo].systemUptime+0.18;if(self.welcome)[self hideWelcome];if(self.tripSummaryCard){[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideTripSummary) object:nil];[self.tripSummaryCard removeFromSuperview];self.tripSummaryCard=nil;}[self dismissLowFuelBanner];[self.settingsSheet dismiss];self.tripMode=NO;self.driveMode=NO;self.musicMode=NO;self.focused=NO;self.carplayMode=NO;self.carplayGridMode=NO;self.returnTap.enabled=NO;[self.driveCar stop];self.mapMode=YES;[self.driveButton setTitle:@"DRIVE MODE" forState:UIControlStateNormal];UIView *p=[self.view viewWithTag:701];if(p)p.hidden=YES;UIView *t=[self.view viewWithTag:711];if(t)t.hidden=YES;[self.view setNeedsLayout];[self.view layoutIfNeeded];[self ensureMapWebView];if(!self.mapWebView.request)[self loadMapHTML];else if(!self.mapWebView.loading)[self.mapWebView stringByEvaluatingJavaScriptFromString:@"if(window.map){window.map.invalidateSize(false);}if(!window.navActive){var sc=document.getElementById('search-container');if(sc)sc.style.display='block';var lb=document.getElementById('layer-bar');if(lb){lb.style.display='-webkit-flex';lb.style.display='flex';}}"];[self updateMapCarForce:YES];}
-(void)syncMapAppearance:(BOOL)initial{if(!self.mapWebView || !self.mapWebView.request || self.mapWebView.loading)return;NSString *mode=self.nightMode?@"night":@"traffic";NSString *js=initial?[NSString stringWithFormat:@"if(window.setMode && !window.__trdInitialThemeDone){window.__trdInitialThemeDone=true;window.setMode('%@');}",mode]:[NSString stringWithFormat:@"if(window.setMode){window.setMode('%@');}",mode];[self.mapWebView stringByEvaluatingJavaScriptFromString:js];}
-(void)webViewDidFinishLoad:(UIWebView *)webView{if(webView==self.mapWebView){NSString *state=[self.mapWebView stringByEvaluatingJavaScriptFromString:@"document.readyState+'|'+typeof L+'|'+(window.map?'map':'nomap')"];[[TRDOBDClient sharedClient] obdLog:@"map webViewDidFinishLoad (%@)",state?:@""];[self syncMapAppearance:YES];[self updateMapCarForce:YES];if(self.pendingMapJS.length){NSString *pending=self.pendingMapJS;self.pendingMapJS=nil;[self.mapWebView stringByEvaluatingJavaScriptFromString:pending];}}}
-(void)webView:(UIWebView *)webView didFailLoadWithError:(NSError *)error{if(webView==self.mapWebView){[[TRDOBDClient sharedClient] obdLog:@"map webView didFailLoadWithError: %@",error.localizedDescription?:error.description];}}
-(void)loadMapHTML{[self ensureMapWebView];NSString *path=@"/Applications/CarDash.app/map.html";if([[NSFileManager defaultManager]fileExistsAtPath:path])[self.mapWebView loadRequest:[NSURLRequest requestWithURL:[NSURL fileURLWithPath:path]]];}
-(void)updateMapCar{[self updateMapCarForce:NO];}
-(void)updateMapCarForce:(BOOL)force{if((!self.mapMode&&!self.carplayMode&&!self.driveMode)||!self.mapWebView||!self.mapWebView.request||self.mapWebView.loading)return;if(!self.fix)return;static CLLocationDegrees lastLat=0,lastLng=0;static double lastKmh=-999;static UIWebView *lastWebView=nil;CLLocationDegrees lat=self.fix.coordinate.latitude;CLLocationDegrees lng=self.fix.coordinate.longitude;double kmh=(self.fix.speed>=0)?(self.fix.speed*3.6):-1;if(!force&&lastWebView==self.mapWebView&&fabs(lat-lastLat)<0.000015&&fabs(lng-lastLng)<0.000015&&fabs(kmh-lastKmh)<2.0)return;lastWebView=self.mapWebView;lastLat=lat;lastLng=lng;lastKmh=kmh;BOOL courseValid=self.fix.course>=0&&self.fix.course<360&&kmh>=5&&self.fix.horizontalAccuracy>=0&&self.fix.horizontalAccuracy<=25&&fabs([self.fix.timestamp timeIntervalSinceNow])<5;double course=courseValid?self.fix.course:-1;NSString *js=[NSString stringWithFormat:@"if(window.updateCar){window.updateCar(%f,%f,%f,%f);}",lat,lng,course,kmh];[self.mapWebView stringByEvaluatingJavaScriptFromString:js];}
-(BOOL)webView:(UIWebView *)webView shouldStartLoadWithRequest:(NSURLRequest *)request navigationType:(UIWebViewNavigationType)type{NSString *scheme=request.URL.scheme;if([scheme isEqualToString:@"cardash-route"]){NSString *coords=[[request.URL.resourceSpecifier stringByReplacingOccurrencesOfString:@"//" withString:@""]stringByRemovingPercentEncoding];[self fetchRouteWithCoords:coords];return NO;}if([scheme isEqualToString:@"cardash-search"]){NSString *query=[[request.URL.resourceSpecifier stringByReplacingOccurrencesOfString:@"//" withString:@""]stringByRemovingPercentEncoding];[self fetchSearchWithQuery:query];return NO;}if([scheme isEqualToString:@"cardash-navspeak"]){NSString *phrase=[[request.URL.resourceSpecifier stringByReplacingOccurrencesOfString:@"//" withString:@""]stringByRemovingPercentEncoding];if(phrase.length)[self speakQuickAlert:phrase];return NO;}return YES;}
static void TRDClassifyTurnInstruction(NSString *inst, NSString **outType, NSString **outMod) {
  NSString *s = (inst ?: @"").lowercaseString;
  NSString *tp = @"turn", *md = @"straight";
  if ([s containsString:@"กลับรถ"] || [s containsString:@"u-turn"] || [s containsString:@"uturn"]) {
    tp = @"turn"; md = @"uturn";
  } else if ([s containsString:@"วงเวียน"] || [s containsString:@"roundabout"]) {
    tp = @"roundabout"; md = @"straight";
  } else if ([s containsString:@"เบี่ยงซ้าย"] || [s containsString:@"ชิดซ้าย"] || [s containsString:@"slight left"] || [s containsString:@"keep left"]) {
    tp = @"fork"; md = @"slight left";
  } else if ([s containsString:@"เบี่ยงขวา"] || [s containsString:@"ชิดขวา"] || [s containsString:@"slight right"] || [s containsString:@"keep right"]) {
    tp = @"fork"; md = @"slight right";
  } else if ([s containsString:@"ซ้าย"] || [s containsString:@"left"]) {
    tp = @"turn"; md = @"left";
  } else if ([s containsString:@"ขวา"] || [s containsString:@"right"]) {
    tp = @"turn"; md = @"right";
  }
  if (outType) *outType = tp;
  if (outMod) *outMod = md;
}

-(void)dispatchOSRMBackupFrom:(CLLocationCoordinate2D)src to:(CLLocationCoordinate2D)dst coords:(NSString *)coords{
  NSString *urlStr=[NSString stringWithFormat:@"https://router.project-osrm.org/route/v1/driving/%@?overview=full&geometries=geojson&steps=true",coords];
  NSURL *url=[NSURL URLWithString:urlStr];
  __weak Dashboard *weak=self;
  void (^straightFallback)(void) = ^{
    CLLocation *l1 = [[CLLocation alloc] initWithLatitude:src.latitude longitude:src.longitude];
    CLLocation *l2 = [[CLLocation alloc] initWithLatitude:dst.latitude longitude:dst.longitude];
    double dist = [l1 distanceFromLocation:l2];
    double dur = MAX(60.0, dist / (40000.0 / 3600.0));
    NSDictionary *rp = @{@"routes":@[@{
      @"distance": @(dist), @"duration": @(dur),
      @"geometry": @{@"coordinates": @[@[@(src.longitude), @(src.latitude)], @[@(dst.longitude), @(dst.latitude)]]},
      @"legs": @[@{@"steps": @[
        @{@"distance":@(dist), @"name":@"มุ่งหน้าไปยังจุดหมาย", @"instruction":@"มุ่งหน้าไปยังจุดหมาย", @"maneuver":@{@"type":@"turn",@"modifier":@"straight",@"location":@[@(dst.longitude),@(dst.latitude)]}},
        @{@"distance":@(0), @"name":@"ถึงจุดหมายปลายทาง", @"instruction":@"ถึงจุดหมายปลายทาง", @"maneuver":@{@"type":@"arrive",@"modifier":@"",@"location":@[@(dst.longitude),@(dst.latitude)]}}
      ]}]
    }]};
    NSData *d = [NSJSONSerialization dataWithJSONObject:rp options:0 error:nil];
    NSString *j = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"{\"routes\":[]}";
    dispatch_async(dispatch_get_main_queue(), ^{
      [weak.mapWebView stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:@"if(window.onNativeRoute){window.onNativeRoute(%@);}", j]];
    });
  };
  if(!url){ straightFallback(); return; }
  NSMutableURLRequest *req=[NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:2.8];
  [[[NSURLSession sharedSession]dataTaskWithRequest:req completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
    NSString *json=(data&&!err)?[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding]:nil;
    if(json.length && [json rangeOfString:@"\"routes\""].location!=NSNotFound){
      dispatch_async(dispatch_get_main_queue(),^{
        [weak.mapWebView stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:@"if(window.onNativeRoute){window.onNativeRoute(%@);}",json]];
      });
    } else {
      straightFallback();
    }
  }]resume];
}

-(void)dispatchFallbackRouteFrom:(CLLocationCoordinate2D)src to:(CLLocationCoordinate2D)dst{
  // Official Apple CarPlay MapKit Routing Engine (Primary Thailand Highway & Live Traffic Router!)
  MKPlacemark *p1 = [[MKPlacemark alloc] initWithCoordinate:src addressDictionary:nil];
  MKPlacemark *p2 = [[MKPlacemark alloc] initWithCoordinate:dst addressDictionary:nil];
  MKDirectionsRequest *req = [[MKDirectionsRequest alloc] init];
  req.source = [[MKMapItem alloc] initWithPlacemark:p1];
  req.destination = [[MKMapItem alloc] initWithPlacemark:p2];
  req.transportType = MKDirectionsTransportTypeAutomobile;
  req.requestsAlternateRoutes = NO;
  MKDirections *dirs = [[MKDirections alloc] initWithRequest:req];
  __weak Dashboard *weak = self;
  [dirs calculateDirectionsWithCompletionHandler:^(MKDirectionsResponse *resp, NSError *err){
    MKRoute *mkRoute = resp.routes.firstObject;
    if(mkRoute && mkRoute.polyline.pointCount > 0){
      NSUInteger cnt = mkRoute.polyline.pointCount;
      CLLocationCoordinate2D *pts = (CLLocationCoordinate2D *)malloc(sizeof(CLLocationCoordinate2D) * cnt);
      if(pts){
        [mkRoute.polyline getCoordinates:pts range:NSMakeRange(0, cnt)];
        NSMutableArray *coordArr = [NSMutableArray arrayWithCapacity:cnt];
        for(NSUInteger i=0; i<cnt; i++){
          [coordArr addObject:@[@(pts[i].longitude), @(pts[i].latitude)]];
        }
        free(pts);
        NSMutableArray *stepsArr = [NSMutableArray array];
        double prevDist = 0.0;
        for(NSUInteger idx=0; idx<mkRoute.steps.count; idx++){
          MKRouteStep *st = mkRoute.steps[idx];
          NSString *inst = [st.instructions stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
          if(idx == 0 && inst.length == 0){
            prevDist = st.distance;
            continue;
          }
          // Exact intersection coordinate is points[0] of this MKRouteStep's polyline!
          CLLocationCoordinate2D sc = (st.polyline.pointCount > 0) ? MKCoordinateForMapPoint(st.polyline.points[0]) : src;
          NSString *tp = @"turn", *md = @"straight";
          TRDClassifyTurnInstruction(inst, &tp, &md);
          double distToTurn = (prevDist > 1.0) ? prevDist : st.distance;
          prevDist = st.distance;
          [stepsArr addObject:@{
            @"distance": @(distToTurn),
            @"name": inst.length ? inst : (mkRoute.name ?: @"เส้นทางหลัก"),
            @"instruction": inst.length ? inst : [NSString stringWithFormat:@"ขับตาม %@", mkRoute.name ?: @"เส้นทางหลัก"],
            @"maneuver": @{@"type": tp, @"modifier": md, @"location": @[@(sc.longitude), @(sc.latitude)]}
          }];
        }
        [stepsArr addObject:@{
          @"distance": @(MAX(0.0, prevDist)),
          @"name": @"ถึงจุดหมายปลายทาง",
          @"instruction": @"ถึงจุดหมายปลายทาง",
          @"maneuver": @{@"type": @"arrive", @"modifier": @"", @"location": @[@(dst.longitude), @(dst.latitude)]}
        }];
        NSDictionary *routePayload = @{@"routes":@[@{
          @"distance": @(mkRoute.distance),
          @"duration": @(mkRoute.expectedTravelTime),
          @"geometry": @{@"coordinates": coordArr},
          @"legs": @[@{@"steps": stepsArr}]
        }]};
        [[TRDOBDClient sharedClient] obdLog:@"Apple CarPlay MKDirections OK: %.1f km, %.0f min (%lu pts)", mkRoute.distance/1000.0, mkRoute.expectedTravelTime/60.0, (unsigned long)cnt];
        NSData *d = [NSJSONSerialization dataWithJSONObject:routePayload options:0 error:nil];
        NSString *json = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"{\"routes\":[]}";
        dispatch_async(dispatch_get_main_queue(), ^{
          [weak.mapWebView stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:@"if(window.onNativeRoute){window.onNativeRoute(%@);}", json]];
        });
        return;
      }
    }
    NSString *coordPair = [NSString stringWithFormat:@"%.6f,%.6f;%.6f,%.6f", src.longitude, src.latitude, dst.longitude, dst.latitude];
    [weak dispatchOSRMBackupFrom:src to:dst coords:coordPair];
  }];
}
-(void)fetchRouteWithCoords:(NSString *)coords{
  NSArray *pairs = [coords componentsSeparatedByString:@";"];
  if(pairs.count >= 2){
    NSArray *p1 = [pairs[0] componentsSeparatedByString:@","];
    NSArray *p2 = [pairs[1] componentsSeparatedByString:@","];
    if(p1.count == 2 && p2.count == 2){
      CLLocationCoordinate2D src = CLLocationCoordinate2DMake([p1[1] doubleValue], [p1[0] doubleValue]);
      CLLocationCoordinate2D dst = CLLocationCoordinate2DMake([p2[1] doubleValue], [p2[0] doubleValue]);
      if(fabs(src.latitude) > 0.001 && fabs(dst.latitude) > 0.001){
        // Primary: Official Apple CarPlay MKDirections engine (accurate main Thai highways + live traffic!)
        [self dispatchFallbackRouteFrom:src to:dst];
        return;
      }
    }
  }
  dispatch_async(dispatch_get_main_queue(),^{
    [self.mapWebView stringByEvaluatingJavaScriptFromString:@"if(window.onNativeRoute){window.onNativeRoute({routes:[]});}"];
  });
}
-(void)fetchSearchWithQuery:(NSString *)query{
  if(!query.length)return;
  CLLocationDegrees lat=self.fix?self.fix.coordinate.latitude:13.7563;
  CLLocationDegrees lng=self.fix?self.fix.coordinate.longitude:100.5018;
  CLLocation *curLoc = self.fix ?: [[CLLocation alloc] initWithLatitude:lat longitude:lng];
  MKLocalSearchRequest *mkReq = [[MKLocalSearchRequest alloc] init];
  mkReq.naturalLanguageQuery = query;
  mkReq.region = MKCoordinateRegionMakeWithDistance(CLLocationCoordinate2DMake(lat, lng), 120000, 120000);
  MKLocalSearch *mkSearch = [[MKLocalSearch alloc] initWithRequest:mkReq];
  __weak Dashboard *weak = self;
  [mkSearch startWithCompletionHandler:^(MKLocalSearchResponse *resp, NSError *mkErr){
    if(resp.mapItems.count > 0){
      NSArray *sorted = [resp.mapItems sortedArrayUsingComparator:^NSComparisonResult(MKMapItem *a, MKMapItem *b){
        double da = a.placemark.location ? [curLoc distanceFromLocation:a.placemark.location] : 1e12;
        double db = b.placemark.location ? [curLoc distanceFromLocation:b.placemark.location] : 1e12;
        if(da < db) return NSOrderedAscending;
        if(da > db) return NSOrderedDescending;
        return NSOrderedSame;
      }];
      NSMutableArray *items = [NSMutableArray array];
      NSUInteger limit = MIN((NSUInteger)6, sorted.count);
      for(NSUInteger i=0; i<limit; i++){
        MKMapItem *it = sorted[i];
        double dKm = it.placemark.location ? ([curLoc distanceFromLocation:it.placemark.location] / 1000.0) : 0.0;
        NSString *name = it.name ?: query;
        NSString *addr = it.placemark.title ?: @"";
        NSString *disp = [NSString stringWithFormat:@"%@ (%.1f กม.), %@", name, dKm, addr];
        [items addObject:@{
          @"display_name": disp,
          @"lat": [NSString stringWithFormat:@"%.6f", it.placemark.coordinate.latitude],
          @"lon": [NSString stringWithFormat:@"%.6f", it.placemark.coordinate.longitude]
        }];
      }
      NSData *jsonData = [NSJSONSerialization dataWithJSONObject:items options:0 error:nil];
      if(jsonData){
        NSString *jsonStr = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
        dispatch_async(dispatch_get_main_queue(), ^{
          [weak.mapWebView stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:@"if(window._onNominatimResult){window._onNominatimResult(%@);}", jsonStr]];
        });
        return;
      }
    }
    // Fallback to Nominatim if Apple MKLocalSearch finds nothing
    NSString *encoded=[query stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    NSString *viewbox=[NSString stringWithFormat:@"%.3f,%.3f,%.3f,%.3f",lng-.4,lat+.4,lng+.4,lat-.4];
    NSString *urlStr=[NSString stringWithFormat:@"https://nominatim.openstreetmap.org/search?q=%@&format=json&countrycodes=th&limit=5&viewbox=%@",encoded,viewbox];
    NSURL *url=[NSURL URLWithString:urlStr];
    if(!url){
      dispatch_async(dispatch_get_main_queue(), ^{
        [weak.mapWebView stringByEvaluatingJavaScriptFromString:@"if(window._onNominatimResult){window._onNominatimResult([]);}"];
      });
      return;
    }
    NSMutableURLRequest *req=[NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:6.0];
    [req setValue:@"CarDash/1.6 (iPad; iOS 9.3.6; Prius)" forHTTPHeaderField:@"User-Agent"];
    [[[NSURLSession sharedSession]dataTaskWithRequest:req completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
      NSString *json=(data&&!err)?[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding]:@"[]";
      if(!json.length) json=@"[]";
      dispatch_async(dispatch_get_main_queue(),^{
        [weak.mapWebView stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:@"if(window._onNominatimResult){window._onNominatimResult(%@);}",json]];
      });
    }]resume];
  }];
}
-(void)openActiveSourceApp{NSDictionary *src=[NSDictionary dictionaryWithContentsOfFile:TRDSourcePath];NSString *bundle=src[@"bundle"]?:(self.youtubeSource?@"com.himais0giiiin.ytnine":@"com.legacymusic.app");if([bundle isEqualToString:@"com.legacymusic.app"])[self browseSource:bundle];else [self send:bundle];}
-(void)showMusicSources:(UIButton *)button{
 TRDSettingsMenu *menu=[self settingsMenu:@"AUDIO & MUSIC SOURCES" message:@"Select music, search songs, or online radio"];
 [menu addAction:[TRDSettingAction actionWithTitle:@"🔍 Search Music (ค้นหาเพลง audioNINJA)" style:0 handler:^(TRDSettingAction *a){[self openSearchMusic];}]];
 [menu addAction:[TRDSettingAction actionWithTitle:@"📻 Live Radio & Music (วิทยุออนไลน์)" style:0 handler:^(TRDSettingAction *a){[self openRadioStationsMenu];}]];
 [menu addAction:[TRDSettingAction actionWithTitle:@"💾 Offline Music (เพลงที่โหลดไว้)" style:0 handler:^(TRDSettingAction *a){[self openOfflineMusicMenu];}]];
 [menu addAction:[TRDSettingAction actionWithTitle:@"🎵 audioNINJA Player" style:0 handler:^(TRDSettingAction *a){[self browseSource:@"com.legacymusic.app"];}]];
 [menu addAction:[TRDSettingAction actionWithTitle:@"▶️ YouTube" style:0 handler:^(TRDSettingAction *a){[self openYouTubeSource];}]];
 [self presentSettingsMenu:menu];
}
-(void)openSearchMusic{notify_post("com.codex.trd.network.internet.force");[self browseSource:@"com.legacymusic.app" target:@"search"];}
-(NSString *)resolveOfflineAudioPathForVideoId:(NSString *)vId{
 if(!vId.length)return nil;
 NSFileManager *fm=[NSFileManager defaultManager];
 NSArray *exts=@[@"mp4",@"m4a",@"mp3",@"aac"];
 for(NSString *ext in exts){
  NSString *p=[NSString stringWithFormat:@"/var/mobile/Documents/LegacyMusic/audio/%@.%@",vId,ext];
  if([fm fileExistsAtPath:p])return p;
 }
 return nil;
}
-(void)offlineTrackDidFinish:(NSNotification *)note{
 if(!self.offlinePlaybackActive||!self.radioPlayer)return;
 if(note.object!=self.radioPlayer.currentItem)return;
 dispatch_async(dispatch_get_main_queue(),^{
  [self nextOfflineTrack];
 });
}
-(void)nextOfflineTrack{
 if(!self.offlineTracks.count)return;
 NSInteger n=(NSInteger)self.offlineTracks.count;
 for(NSInteger step=1;step<=n;step++){
  NSInteger cand=(self.offlineTrackIndex+step)%n;
  NSDictionary *t=self.offlineTracks[cand];
  if([self resolveOfflineAudioPathForVideoId:t[@"videoId"]]){
   [self playOfflineTrackAtIndex:cand];
   return;
  }
 }
}
-(void)prevOfflineTrack{
 if(!self.offlineTracks.count)return;
 NSInteger n=(NSInteger)self.offlineTracks.count;
 for(NSInteger step=1;step<=n;step++){
  NSInteger cand=(self.offlineTrackIndex-step+n)%n;
  NSDictionary *t=self.offlineTracks[cand];
  if([self resolveOfflineAudioPathForVideoId:t[@"videoId"]]){
   [self playOfflineTrackAtIndex:cand];
   return;
  }
 }
}
static NSString *TRDArtworkCachePathForURL(NSString *urlString){
 if(!urlString.length)return nil;
 const char *cStr=[urlString UTF8String];
 if(!cStr)return nil;
 unsigned char digest[CC_MD5_DIGEST_LENGTH];
 CC_MD5(cStr,(CC_LONG)strlen(cStr),digest);
 NSMutableString *hex=[NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH*2];
 for(int i=0;i<CC_MD5_DIGEST_LENGTH;i++)[hex appendFormat:@"%02x",digest[i]];
 return [NSString stringWithFormat:@"/var/mobile/Documents/LegacyMusic/art/%@.jpg",hex];
}
static UIImage *TRDDecodeArtworkData(NSData *data){
 if(!data.length)return nil;
 UIImage *image=nil;
 CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)data,(__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageSourceShouldCache:@NO});
 if(source){
  NSDictionary *options=@{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@256,(__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES};
  CGImageRef thumb=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);
  if(thumb){image=[UIImage imageWithCGImage:thumb];CGImageRelease(thumb);}
  CFRelease(source);
 }
 return image ?: [UIImage imageWithData:data];
}
-(void)applyOfflineArtworkData:(NSData *)data title:(NSString *)title artist:(NSString *)artist{
 [self setCarDashRemoteControlEnabled:YES];
 UIImage *img=TRDDecodeArtworkData(data);
 if(!img)return;
 self.artworkData=nil;
 self.artworkLen=data.length;
 self.artworkSig=data.length ^ 0xA5A5;
 self.artwork.image=img;
 self.artworkDecodes++;
 self.artPlaceholder.hidden=YES;
 if(self.carplayMediaWidget){
  self.carplayMediaWidget.artworkView.image=img;
  self.carplayMediaWidget.artPlaceholder.hidden=YES;
 }
 NSMutableDictionary *np=[NSMutableDictionary dictionaryWithDictionary:[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo?:@{}];
 np[MPMediaItemPropertyTitle]=title?:(self.currentRadioStation?:@"Offline Music");
 np[MPMediaItemPropertyArtist]=artist?:(self.currentOfflineArtist?:@"Offline Music");
 np[MPNowPlayingInfoPropertyPlaybackRate]=@((self.radioPlayer && self.radioPlayer.rate <= 0.0f) ? 0.0 : 1.0);
 AVPlayerItem *curIt=self.radioPlayer.currentItem;
 double dSec=(curIt && CMTIME_IS_NUMERIC(curIt.duration))?CMTimeGetSeconds(curIt.duration):0.0;
 double cSec=(self.radioPlayer && CMTIME_IS_NUMERIC(self.radioPlayer.currentTime))?MAX(0.0,CMTimeGetSeconds(self.radioPlayer.currentTime)):0.0;
 if(dSec > 0.5) np[MPMediaItemPropertyPlaybackDuration]=@(dSec);
 else if(!np[MPMediaItemPropertyPlaybackDuration]) np[MPMediaItemPropertyPlaybackDuration]=@(240.0);
 np[MPNowPlayingInfoPropertyElapsedPlaybackTime]=@(cSec);
 np[MPNowPlayingInfoPropertyPlaybackQueueCount]=@(MAX((NSUInteger)1,self.offlineTracks.count));
 np[MPNowPlayingInfoPropertyPlaybackQueueIndex]=@(MAX((NSInteger)0,self.offlineTrackIndex));
 MPMediaItemArtwork *mpArt=[[MPMediaItemArtwork alloc]initWithImage:img];
 if(mpArt)np[MPMediaItemPropertyArtwork]=mpArt;
 [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo=np;
}
-(void)loadOfflineArtworkForTrack:(NSDictionary *)track audioPath:(NSString *)audioPath expectedIndex:(NSInteger)expectedIdx generation:(NSUInteger)expectedGen{
 self.artwork.image=nil;
 self.artworkData=nil;
 self.artPlaceholder.hidden=self.focused;
 if(self.carplayMediaWidget){
  self.carplayMediaWidget.artworkView.image=nil;
  self.carplayMediaWidget.artPlaceholder.hidden=NO;
 }
 NSString *title=track[@"title"]?:@"Untitled";
 NSString *artist=track[@"artist"]?:@"Offline Music";
 NSString *thumbURL=[track[@"thumbnail"]isKindOfClass:[NSString class]]?track[@"thumbnail"]:nil;
 NSString *cachePath=TRDArtworkCachePathForURL(thumbURL);
 if(cachePath.length && [[NSFileManager defaultManager]fileExistsAtPath:cachePath]){
  NSData *data=[NSData dataWithContentsOfFile:cachePath];
  if(data.length){
   [self applyOfflineArtworkData:data title:title artist:artist];
   return;
  }
 }
 // Fallback 1: check embedded MP4/M4A metadata artwork
 if(audioPath.length){
  AVURLAsset *asset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:audioPath] options:nil];
  for(AVMetadataItem *meta in [asset commonMetadata]){
   if([meta.commonKey isEqualToString:AVMetadataCommonKeyArtwork] && [meta.value isKindOfClass:[NSData class]]){
    NSData *emb=(NSData *)meta.value;
    if(emb.length){
     [self applyOfflineArtworkData:emb title:title artist:artist];
     return;
    }
   }
  }
 }
 // Fallback 2: fetch thumbnail once if online and cache to LegacyMusic art dir for offline reuse
 if(thumbURL.length){
  NSURL *u=[NSURL URLWithString:thumbURL];
  if(u){
   __weak Dashboard *weak=self;
   [[[NSURLSession sharedSession]dataTaskWithURL:u completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
    if(data.length && !err){
     if(cachePath.length){
      [[NSFileManager defaultManager]createDirectoryAtPath:[cachePath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
      [data writeToFile:cachePath atomically:YES];
     }
     dispatch_async(dispatch_get_main_queue(),^{
      Dashboard *v=weak;
      if(!v||!v.offlinePlaybackActive||v.radioGeneration!=expectedGen||v.offlineTrackIndex!=expectedIdx)return;
      [v applyOfflineArtworkData:data title:title artist:artist];
     });
    }
   }]resume];
  }
 }
}
-(void)playOfflineTrackAtIndex:(NSInteger)index{
 if(!self.offlineTracks.count||index<0||index>=(NSInteger)self.offlineTracks.count)return;
 NSDictionary *track=self.offlineTracks[index];
 NSString *title=track[@"title"]?:@"Untitled";
 NSString *artist=track[@"artist"]?:@"Offline Music";
 NSString *vId=track[@"videoId"]?:@"";
 NSString *audioPath=[self resolveOfflineAudioPathForVideoId:vId];
 if(!audioPath){
  // Only fall back to audioNINJA search if the audio file was never downloaded locally
  [self browseSource:@"com.legacymusic.app" target:@"search"];
  return;
 }

 NSUInteger gen=++self.radioGeneration;
 [[NSNotificationCenter defaultCenter]removeObserver:self name:AVPlayerItemDidPlayToEndTimeNotification object:nil];
 BOOL alreadyOwnedByCarDash = (self.radioPlayer != nil);
 if(!alreadyOwnedByCarDash){
  notify_post("com.codex.trd.youtube.pause");
  notify_post("com.codex.trd.music.pause");
  TRDSendMediaRemoteExternal(1,^{ [self send:@"libactivator.ipod.pause-playback"]; });
 } else {
  notify_post("com.codex.trd.youtube.pause");
  notify_post("com.codex.trd.music.pause");
 }

 AVAudioSession *session=[AVAudioSession sharedInstance];
 [session setCategory:AVAudioSessionCategoryPlayback error:nil];
 [session setActive:YES error:nil];

 self.offlinePlaybackActive=YES;
 self.offlineTrackIndex=index;
 self.currentRadioStation=title;
 self.currentOfflineArtist=artist.length?artist:@"Offline Music";

 AVPlayerItem *item=[AVPlayerItem playerItemWithURL:[NSURL fileURLWithPath:audioPath]];
 [[NSNotificationCenter defaultCenter]addObserver:self selector:@selector(offlineTrackDidFinish:) name:AVPlayerItemDidPlayToEndTimeNotification object:item];
 if(self.radioPlayer){
  [self.radioPlayer replaceCurrentItemWithPlayerItem:item];
 } else {
  self.radioPlayer=[AVPlayer playerWithPlayerItem:item];
 }
 self.radioPlayer.volume = 1.0f;
 [self.radioPlayer play];

 // Clear any stale pending download-play-request so audioNINJA never hijacks on next open
 [[NSFileManager defaultManager]removeItemAtPath:@"/var/mobile/codex-car/download-play-request.plist" error:nil];

 [self setCarDashRemoteControlEnabled:YES];
 [self becomeFirstResponder];
 self.song.text=title;
 self.artist.text=self.currentOfflineArtist;
 self.sourceBadge.text=@"OFFLINE";
 AVURLAsset *durAsset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:audioPath] options:nil];
 double assetDur=CMTIME_IS_NUMERIC(durAsset.duration)?CMTimeGetSeconds(durAsset.duration):0.0;
 [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo=@{
  MPMediaItemPropertyTitle:title,
  MPMediaItemPropertyArtist:self.currentOfflineArtist,
  MPMediaItemPropertyPlaybackDuration:@(assetDur>0?assetDur:240.0),
  MPNowPlayingInfoPropertyElapsedPlaybackTime:@(0.0),
  MPNowPlayingInfoPropertyPlaybackQueueCount:@(MAX((NSUInteger)1,self.offlineTracks.count)),
  MPNowPlayingInfoPropertyPlaybackQueueIndex:@(MAX((NSInteger)0,index)),
  MPNowPlayingInfoPropertyPlaybackRate:@(1.0)
 };
 [self loadOfflineArtworkForTrack:track audioPath:audioPath expectedIndex:index generation:gen];
 [self refreshTransportState];
 [self refreshTrackProgress];
 [self refreshMini];
}
-(void)openOfflineMusicMenu{
 NSString *libPath=@"/var/mobile/Documents/LegacyMusic/library.plist";
 NSArray *rawTracks=[NSArray arrayWithContentsOfFile:libPath];
 NSMutableArray *playable=[NSMutableArray array];
 for(NSDictionary *t in rawTracks){
  if([t isKindOfClass:[NSDictionary class]]&&[self resolveOfflineAudioPathForVideoId:t[@"videoId"]]){
   [playable addObject:t];
  }
 }
 if(playable.count==0){
  TRDSettingsMenu *menu=[self settingsMenu:@"💾 OFFLINE MUSIC (0 เพลง)" message:@"No downloaded songs found in audioNINJA.\nUse audioNINJA to download songs."];
  [menu addAction:[TRDSettingAction actionWithTitle:@"🎵 Open audioNINJA" style:0 handler:^(TRDSettingAction *a){[self browseSource:@"com.legacymusic.app"];}]];
  [self presentSettingsMenu:menu];
  return;
 }
 self.offlineTracks=[playable copy];
 NSString *msg=[NSString stringWithFormat:@"แตะเลือกเพลงเพื่อเล่นใน CarDash ทันที (%lu เพลงออฟไลน์)",(unsigned long)self.offlineTracks.count];
 TRDSettingsMenu *menu=[self settingsMenu:@"💾 OFFLINE MUSIC" message:msg];
 NSInteger idx=0;
 for(NSDictionary *track in self.offlineTracks){
  NSString *title=track[@"title"]?:@"Untitled";
  NSString *artist=track[@"artist"]?:@"";
  BOOL cur=(self.offlinePlaybackActive&&self.radioPlayer&&idx==self.offlineTrackIndex);
  NSString *prefix=cur?@"🔊 ":@"▶️ ";
  NSString *btnTitle=artist.length?[NSString stringWithFormat:@"%@%@ — %@",prefix,title,artist]:[NSString stringWithFormat:@"%@%@",prefix,title];
  NSInteger chosen=idx;
  [menu addAction:[TRDSettingAction actionWithTitle:btnTitle style:0 handler:^(TRDSettingAction *a){
   [self playOfflineTrackAtIndex:chosen];
  }]];
  idx++;
 }
 if(self.offlinePlaybackActive&&self.radioPlayer){
  [menu addAction:[TRDSettingAction actionWithTitle:@"⏹️ หยุดเล่นเพลงออฟไลน์" style:0 handler:^(TRDSettingAction *a){
   self.offlinePlaybackActive=NO;
   [self playRadio:nil name:nil];
  }]];
 }
 [menu addAction:[TRDSettingAction actionWithTitle:@"🔍 Search / Download More in audioNINJA..." style:0 handler:^(TRDSettingAction *a){[self openSearchMusic];}]];
 [self presentSettingsMenu:menu];
}
// QUICK VIEWS uses this legacy selector only for its explicit Full Clock action.
-(void)card:(UIButton *)button{
 if(button.tag!=6){[self logNavigationReject:@"legacy card action without touch"];return;}
 [self enterFullClock];
}
-(void)enterFullClock{
 self.mapContainer.hidden=YES;self.carplayMode=NO;self.carplayGridMode=NO;self.tripMode=NO;self.mapMode=NO;self.driveMode=NO;self.musicMode=NO;[self.driveCar stop];[self.driveButton setTitle:@"DRIVE MODE" forState:0];self.focused=YES;self.returnTap.enabled=YES;[self.view setNeedsLayout];
}
-(void)card:(UIButton *)button forEvent:(UIEvent *)event{
 if(![self acceptNavigationTouch:button forEvent:event])return;
 self.offlinePlaybackActive=NO;
 if(self.radioPlayer){[self.radioPlayer pause];[self.radioPlayer replaceCurrentItemWithPlayerItem:nil];self.radioPlayer=nil;}
 [self setCarDashRemoteControlEnabled:NO];
 TRDSendMediaRemoteExternal(1,^{ [self send:@"libactivator.ipod.pause-playback"]; });
 if(button.tag==1){[self openYouTubeSource];return;}
 if(button.tag==2){[self browseSource:@"com.legacymusic.app"];return;}
 if(button.tag==3){[self openMap];return;}
 if(button.tag==4){[self openCamera];return;}
 if(button.tag==5){[self carSettings];return;}
 if(button.tag==6){[self enterFullClock];return;}
 NSArray *ids=@[@"com.himais0giiiin.ytnine",@"com.legacymusic.app",@"com.apple.Maps",@"com.codex.h109viewer",@"com.apple.Preferences"];
 if(button.tag>=1&&button.tag<=5)[self send:ids[button.tag-1]];
}
-(BOOL)isYouTubeMediaActive{
 if(self.youtubeSource)return YES;
 NSDictionary *source=[NSDictionary dictionaryWithContentsOfFile:TRDSourcePath];
 if([source[@"bundle"]isEqualToString:@"com.himais0giiiin.ytnine"])return YES;
 NSDictionary *lastMedia=[NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/last-media.plist"];
 NSString *lb=lastMedia[@"bundle"];
 return [lb isEqualToString:@"com.himais0giiiin.ytnine"]&&![source[@"bundle"]isEqualToString:@"com.legacymusic.app"]&&![source[@"bundle"]isEqualToString:@"com.codex.poddash"];
}
-(void)media:(UIButton *)button{if(!self.radioPlayer && sTRDFavModeActive && (button.tag==20||button.tag==22)){[self playFavoriteAtIndex:(button.tag==22 ? sTRDFavModeIndex+1 : sTRDFavModeIndex-1)];return;}if(self.radioPlayer){if(button.tag==21){if(self.radioPlayer.rate>0){[self.radioPlayer pause];self.song.text=[NSString stringWithFormat:@"[PAUSED] %@",self.currentRadioStation?:(self.offlinePlaybackActive?@"Offline":@"Radio")];self.artist.text=@"Tap Play button to resume";}else{notify_post("com.codex.trd.youtube.pause");TRDSendMediaRemoteExternal(1,^{ [self send:@"libactivator.ipod.pause-playback"]; });[self.radioPlayer play];self.song.text=self.currentRadioStation?:(self.offlinePlaybackActive?@"Offline":@"Radio");self.artist.text=self.offlinePlaybackActive?(self.currentOfflineArtist?:@"OFFLINE MUSIC"):@"Live Radio Broadcast · Playing Live";}[self refreshTransportState];[self refreshMini];return;}else if(button.tag==20||button.tag==22){if(self.offlinePlaybackActive){if(button.tag==22)[self nextOfflineTrack];else [self prevOfflineTrack];return;}[self openRadioStationsMenu];return;}}NSArray *ids=@[@"libactivator.ipod.previous-track",@"libactivator.ipod.toggle-playback",@"libactivator.ipod.next-track",@"com.r333d.eqe.app"];if(button.tag>=20&&button.tag<=23){BOOL youtube=[self isYouTubeMediaActive];if(button.tag==22){if(youtube)notify_post("com.codex.trd.youtube.next");else TRDSendMediaRemoteExternal(4,^{ [self send:ids[2]]; });}else if(button.tag==20){if(youtube)notify_post("com.codex.trd.youtube.previous");else TRDSendMediaRemoteExternal(5,^{ [self send:ids[0]]; });}else if(button.tag==21){if(youtube){notify_post("com.codex.trd.youtube.toggle");}else{BOOL wasPlaying=(self.mediaRate>0.05)||[AVAudioSession sharedInstance].otherAudioPlaying;if(wasPlaying){notify_post("com.codex.trd.music.pause");TRDSendMediaRemoteExternal(1,^{ [self send:@"libactivator.ipod.pause-playback"]; });self.mediaRate=0.0;[self refreshTransportState];[self refreshMini];}else{notify_post("com.codex.trd.music.play");TRDSendMediaRemoteExternal(0,^{ [self send:ids[1]]; });}}}else{[self send:ids[button.tag-20]];}[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshNowPlaying) object:nil];[self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:.15];[self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:.5];[self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:1.2];}}
-(void)leaveClock{self.focused=NO;self.mapMode=NO;self.returnTap.enabled=NO;[self.view setNeedsLayout];}
-(void)testSettingsAction:(NSNumber *)index{NSInteger i=index.integerValue;if(i>=0&&i<self.settingsSheet.buttons.count)[(UIButton *)self.settingsSheet.buttons[i] sendActionsForControlEvents:UIControlEventTouchUpInside];}
-(void)testNav:(NSNumber *)index{NSInteger i=index.integerValue;if(i>=0&&i<self.navButtons.count)[(UIButton *)self.navButtons[i] sendActionsForControlEvents:UIControlEventTouchUpInside];}
-(void)testBrowse{[self.browseMusic sendActionsForControlEvents:UIControlEventTouchUpInside];}
-(void)dismissSourceMenu{[self.settingsSheet dismiss];[self dismissViewControllerAnimated:NO completion:nil];}
-(void)testMedia:(NSNumber *)index{NSInteger i=index.integerValue;if(i>=0&&i<3)[(UIButton *)[self.controls viewWithTag:20+i] sendActionsForControlEvents:UIControlEventTouchUpInside];}
-(void)capture{UIView *surface=self.view;UIGraphicsBeginImageContextWithOptions(surface.bounds.size,YES,1);[surface drawViewHierarchyInRect:surface.bounds afterScreenUpdates:YES];NSData *png=UIImagePNGRepresentation(UIGraphicsGetImageFromCurrentImageContext());UIGraphicsEndImageContext();[png writeToFile:@"/var/mobile/h109-build/cardash.png" atomically:YES];UIView *hitCenter=[surface hitTest:CGPointMake(CGRectGetMidX(surface.bounds),CGRectGetMidY(surface.bounds)) withEvent:nil];UIView *dockLast=self.navButtons.lastObject;UIView *hitDock=dockLast?[surface hitTest:[surface convertPoint:CGPointMake(CGRectGetMidX(dockLast.bounds),CGRectGetMidY(dockLast.bounds)) fromView:dockLast] withEvent:nil]:nil;UIView *playBtn=[self.controls viewWithTag:21];UIView *hitPlay=playBtn?[surface hitTest:[surface convertPoint:CGPointMake(CGRectGetMidX(playBtn.bounds),CGRectGetMidY(playBtn.bounds)) fromView:playBtn] withEvent:nil]:nil;NSTimeInterval uptime=[NSProcessInfo processInfo].systemUptime;NSDictionary *report=@{@"appState":@([UIApplication sharedApplication].applicationState),@"viewInteraction":@(surface.userInteractionEnabled),@"windowInteraction":@(surface.window.userInteractionEnabled),@"ignoringEvents":@([UIApplication sharedApplication].isIgnoringInteractionEvents),@"featureBannerVisible":@(self.featureExplanationBanner!=nil),@"tripSummaryVisible":@(self.tripSummaryCard!=nil),@"lowFuelVisible":@(self.lowFuelBanner!=nil),@"navGuardRemaining":@(MAX(0.0,self.navGuardUntil-uptime)),@"ticks":@(gTRDUpdateTicks),@"lastTouchInfo":gTRDLastTouchInfo?:@"none",@"hitCenter":NSStringFromClass([hitCenter class])?:@"nil",@"hitDockSettings":NSStringFromClass([hitDock class])?:@"nil",@"hitPlay":NSStringFromClass([hitPlay class])?:@"nil",@"driveTripText":self.driveTripButton.currentTitle?:@"",@"driveTripVisible":@(!self.driveTripButton.hidden),@"driveTripFrame":NSStringFromCGRect(self.driveTripButton.frame),@"driveCameraVisible":@(!self.driveCameraButton.hidden),@"driveCameraFrame":NSStringFromCGRect(self.driveCameraButton.frame),@"driveCameraActions":[self.driveCameraButton actionsForTarget:self forControlEvent:UIControlEventTouchUpInside]?:@[],@"audioOutput":self.audioOutput?:@"UNKNOWN",@"audioDevice":self.audioDevice?:@"",@"outputVolume":@(self.outputVolume),@"songVisible":@(!self.song.hidden),@"mapMode":@(self.mapMode),@"tripMode":@(self.tripMode),@"tripRunning":@(self.trip.running),@"tripSummary":[self.trip summary],@"tripState":self.tripView.state.text?:@"",@"miniVisible":@(!self.miniPlayer.hidden),@"miniTitle":self.miniPlayer.title.text?:@"",@"miniArtist":self.miniPlayer.artist.text?:@"",@"miniIcon":@(self.miniPlayer.icon.kind),@"musicHoldCount":@(((UIView *)self.navButtons[1]).gestureRecognizers.count),@"calmDrive":@(self.calmDrive),@"carLink":self.statusCar?:@"UNKNOWN",@"wifiSSID":self.statusWiFi?:@"NO NETWORK",@"powerState":self.statusPower?:@"UNKNOWN",@"gpsLive":@(self.gpsLive),@"navLabels":[self.navButtons valueForKey:@"accessibilityLabel"],@"youtubeSource":@(self.youtubeSource),@"commandsPending":@(self.commandsPending),@"metadataPending":@(self.metadataPending),@"artworkDecodes":@(self.artworkDecodes),@"artworkPixels":@(self.artwork.image?MAX(CGImageGetWidth(self.artwork.image.CGImage),CGImageGetHeight(self.artwork.image.CGImage)):0),@"memoryWarnings":@(self.memoryWarnings),@"gpsAccuracy":@(self.gps.desiredAccuracy),@"timerActive":@(self.timer!=nil&&[self.timer isValid]),@"meterActive":@(self.audioBars.refreshTimer!=nil),@"settingsTitle":self.settingsSheet.title?:@"",@"settingsActions":[self.settingsSheet.actions valueForKey:@"title"]?:@[],@"playbackKnown":@(self.hasPlaybackRate),@"transportIcon":@(((DashIcon *)[[self.controls viewWithTag:21]viewWithTag:105]).kind),@"settingsVisible":@(self.settingsSheet!=nil),@"theme":@(TRDTheme),@"displayMode":@(self.displayMode),@"welcomeVisible":@(self.welcome!=nil),@"mediaRate":@(self.mediaRate),@"bounds":NSStringFromCGRect(self.view.bounds),@"navFrame":NSStringFromCGRect(self.navigation.frame),@"musicMode":@(self.musicMode),@"navigationVisible":@(!self.navigation.hidden),@"trackTime":self.trackTime.text?:@"",@"trackProgress":@(self.trackProgress.progress),@"wheelAnimating":@(self.driveCar.wheelTimer!=nil),@"wheelAngle":@(self.driveCar.angle),@"autoDriveSuppressed":@(self.autoDriveSuppressed),@"driveMode":@(self.driveMode),@"audioState":self.audioBars.state?:@"",@"audioRMS":@(self.audioBars.rms),@"carStatus":self.carStatus.text?:@"",@"hasArtwork":@(self.artwork.image!=nil),@"artist":self.artist.text?:@"",@"nightMode":@(self.nightMode),@"brightness":@([UIScreen mainScreen].brightness),@"speed":self.speed.text?:@"",@"gps":self.gpsStatus.text?:@"",@"clock":self.clock.text?:@"",@"date":self.date.text?:@"",@"network":self.network.text?:@"",@"song":self.song.text?:@"",@"focused":@(self.focused),@"clockHudVisible":@(!self.clockHud.hidden),@"clockHudSpeed":((UILabel *)[self.clockHud viewWithTag:402]).text?:@"",@"clockHudGps":((UILabel *)[self.clockHud viewWithTag:405]).text?:@"",@"clockHudTrip":((UILabel *)[self.clockHud viewWithTag:407]).text?:@"",@"sourceBadge":self.sourceBadge.text?:@"",@"driveEQTitle":self.driveEQ.currentTitle?:@"",@"lastAction":self.lastAction?:@""};[report writeToFile:@"/var/mobile/h109-build/cardash-state.plist" atomically:YES];}
-(void)setCarDashRemoteControlEnabled:(BOOL)on{
 MPRemoteCommandCenter *rCenter = [MPRemoteCommandCenter sharedCommandCenter];
 [rCenter.nextTrackCommand removeTarget:nil];
 [rCenter.previousTrackCommand removeTarget:nil];
 [rCenter.togglePlayPauseCommand removeTarget:nil];
 [rCenter.playCommand removeTarget:nil];
 [rCenter.pauseCommand removeTarget:nil];
 if(on){
  [[UIApplication sharedApplication] beginReceivingRemoteControlEvents];
  [rCenter.nextTrackCommand addTarget:self action:@selector(carRemoteNext:)];
  [rCenter.previousTrackCommand addTarget:self action:@selector(carRemotePrev:)];
  [rCenter.togglePlayPauseCommand addTarget:self action:@selector(carRemoteToggle:)];
  [rCenter.playCommand addTarget:self action:@selector(carRemotePlay:)];
  [rCenter.pauseCommand addTarget:self action:@selector(carRemotePause:)];
  rCenter.nextTrackCommand.enabled = YES;
  rCenter.previousTrackCommand.enabled = YES;
  rCenter.togglePlayPauseCommand.enabled = YES;
  rCenter.playCommand.enabled = YES;
  rCenter.pauseCommand.enabled = YES;
 } else {
  rCenter.nextTrackCommand.enabled = NO;
  rCenter.previousTrackCommand.enabled = NO;
  rCenter.togglePlayPauseCommand.enabled = NO;
  rCenter.playCommand.enabled = NO;
  rCenter.pauseCommand.enabled = NO;
  [[UIApplication sharedApplication] endReceivingRemoteControlEvents];
  [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
 }
}
-(BOOL)canBecomeFirstResponder{return self.radioPlayer!=nil;}
static NSTimeInterval gLastCarDashSkipAt = 0;
-(MPRemoteCommandHandlerStatus)carRemoteNext:(id)event{
 gLastCarDashSkipAt = TRDMonotonic();
 if(self.radioPlayer){if(self.offlinePlaybackActive)[self nextOfflineTrack];return MPRemoteCommandHandlerStatusSuccess;}
 static NSTimeInterval lastNext=0;
 NSTimeInterval now=TRDMonotonic();
 if(now-lastNext>=0.25){
  lastNext=now;
  if([self isYouTubeMediaActive]){notify_post("com.codex.trd.youtube.next");}
  else{notify_post("com.codex.trd.music.next");}
 }
 return MPRemoteCommandHandlerStatusSuccess;
}
-(MPRemoteCommandHandlerStatus)carRemotePrev:(id)event{
 gLastCarDashSkipAt = TRDMonotonic();
 if(self.radioPlayer){if(self.offlinePlaybackActive)[self prevOfflineTrack];return MPRemoteCommandHandlerStatusSuccess;}
 static NSTimeInterval lastPrev=0;
 NSTimeInterval now=TRDMonotonic();
 if(now-lastPrev>=0.25){
  lastPrev=now;
  if([self isYouTubeMediaActive]){notify_post("com.codex.trd.youtube.previous");}
  else{notify_post("com.codex.trd.music.previous");}
 }
 return MPRemoteCommandHandlerStatusSuccess;
}
-(MPRemoteCommandHandlerStatus)carRemoteToggle:(id)event{
 if(self.radioPlayer){[self media:(UIButton *)[self.controls viewWithTag:21]];return MPRemoteCommandHandlerStatusSuccess;}
 static NSTimeInterval lastTog=0;
 NSTimeInterval now=TRDMonotonic();
 if(now-lastTog>=0.25){
  lastTog=now;
  if([self isYouTubeMediaActive]){notify_post("com.codex.trd.youtube.toggle");}
  else{notify_post("com.codex.trd.music.toggle");}
 }
 return MPRemoteCommandHandlerStatusSuccess;
}
-(MPRemoteCommandHandlerStatus)carRemotePlay:(id)event{
 if(self.radioPlayer){
  if(self.radioPlayer.rate<=0){
   [self.radioPlayer play];
   self.song.text=self.currentRadioStation?:(self.offlinePlaybackActive?@"Offline":@"Radio");
   self.artist.text=self.offlinePlaybackActive?(self.currentOfflineArtist?:@"OFFLINE MUSIC"):@"Live Radio Broadcast · Playing Live";
   [self refreshTransportState];
   [self refreshMini];
  }
  return MPRemoteCommandHandlerStatusSuccess;
 }
 static NSTimeInterval lastPlay=0;
 NSTimeInterval now=TRDMonotonic();
 if(now-lastPlay>=0.25){
  lastPlay=now;
  if([self isYouTubeMediaActive]){notify_post("com.codex.trd.youtube.play");}
  else{notify_post("com.codex.trd.music.play");}
 }
 return MPRemoteCommandHandlerStatusSuccess;
}
-(MPRemoteCommandHandlerStatus)carRemotePause:(id)event{
 if(self.radioPlayer){
  if((TRDMonotonic() - gLastCarDashSkipAt) < 0.85){
   if(self.radioPlayer.rate <= 0.0f) [self.radioPlayer play];
   return MPRemoteCommandHandlerStatusSuccess;
  }
  if(self.radioPlayer.rate>0){
   [self.radioPlayer pause];
   self.song.text=[NSString stringWithFormat:@"[PAUSED] %@",self.currentRadioStation?:(self.offlinePlaybackActive?@"Offline":@"Radio")];
   self.artist.text=@"Tap Play button to resume";
   [self refreshTransportState];
   [self refreshMini];
  }
  return MPRemoteCommandHandlerStatusSuccess;
 }
 static NSTimeInterval lastPause=0;
 NSTimeInterval now=TRDMonotonic();
 if(now-lastPause>=0.25){
  lastPause=now;
  if([self isYouTubeMediaActive]){notify_post("com.codex.trd.youtube.pause");}
  else{notify_post("com.codex.trd.music.pause");}
 }
 return MPRemoteCommandHandlerStatusSuccess;
}
-(void)remoteControlReceivedWithEvent:(UIEvent *)event{
 if(!event || event.type != UIEventTypeRemoteControl) return;
 switch(event.subtype){
  case UIEventSubtypeRemoteControlNextTrack: [self carRemoteNext:event]; break;
  case UIEventSubtypeRemoteControlPreviousTrack: [self carRemotePrev:event]; break;
  case UIEventSubtypeRemoteControlTogglePlayPause: [self carRemoteToggle:event]; break;
  case UIEventSubtypeRemoteControlPlay: [self carRemotePlay:event]; break;
  case UIEventSubtypeRemoteControlPause:
  case UIEventSubtypeRemoteControlStop: [self carRemotePause:event]; break;
  default: break;
 }
}

-(void)carStatusTapped{
  if (self.featureExplanationTimer) {
    [self.featureExplanationTimer invalidate];
    self.featureExplanationTimer = nil;
  }
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideFeatureExplanation) object:nil];
  if (self.featureExplanationBanner) {
    [self.featureExplanationBanner removeFromSuperview];
    self.featureExplanationBanner = nil;
  }

  UIButton *dim = [UIButton buttonWithType:UIButtonTypeCustom];
  dim.frame = self.view.bounds;
  dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.85];
  dim.userInteractionEnabled = YES;
  dim.layer.zPosition = 99999;
  [dim addTarget:self action:@selector(hideFeatureExplanation) forControlEvents:UIControlEventTouchUpInside];

  CGFloat w = 720;
  CGFloat h = 420;
  CGFloat x = (self.view.bounds.size.width - w) / 2.0;
  CGFloat y = (self.view.bounds.size.height - h) / 2.0;

  UIView *card = [[UIView alloc] initWithFrame:CGRectMake(x, y, w, h)];
  card.backgroundColor = [UIColor colorWithRed:0.03 green:0.06 blue:0.10 alpha:0.98];
  card.layer.cornerRadius = 18;
  card.layer.borderWidth = 2.0;
  card.layer.borderColor = [UIColor colorWithRed:0.0 green:0.85 blue:1.0 alpha:0.9].CGColor;
  card.layer.shadowColor = [UIColor blackColor].CGColor;
  card.layer.shadowOffset = CGSizeMake(0, 10);
  card.layer.shadowRadius = 24;
  card.layer.shadowOpacity = 0.95;
  card.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:card.bounds cornerRadius:18].CGPath;
  card.layer.zPosition = 100000;
  card.userInteractionEnabled = NO;

  UIView *topBar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 56)];
  topBar.backgroundColor = [UIColor colorWithRed:0.02 green:0.20 blue:0.30 alpha:1.0];
  topBar.layer.cornerRadius = 18;
  [card addSubview:topBar];

  UIImageView *hIcon = [[UIImageView alloc] initWithFrame:CGRectMake(24, 16, 24, 24)];
  hIcon.image = TRDAutoVectorIcon(3, 24.0, [UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1]);
  [card addSubview:hIcon];

  UILabel *tLbl = [[UILabel alloc] initWithFrame:CGRectMake(54, 12, w - 110, 32)];
  tLbl.font = [UIFont boldSystemFontOfSize:21];
  tLbl.textColor = [UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1];
  tLbl.text = @"สถานะประตู 5 บาน & ตัวถัง (5-DOOR STATUS)";
  [card addSubview:tLbl];

  UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
  closeBtn.frame = CGRectMake(w - 56, 10, 44, 36);
  [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
  closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:24];
  [closeBtn setTitleColor:[UIColor colorWithWhite:0.95 alpha:1] forState:UIControlStateNormal];
  [closeBtn addTarget:self action:@selector(hideFeatureExplanation) forControlEvents:UIControlEventTouchUpInside];
  [card addSubview:closeBtn];

  TRDOBDClient *obd = [TRDOBDClient sharedClient];
  BOOL doorsLive = obd.doorSensorsLive;
  BOOL doorOpenFlags[5] = {
    obd.doorFrontLeftOpen,
    obd.doorFrontRightOpen,
    obd.doorRearLeftOpen,
    obd.doorRearRightOpen,
    obd.trunkOpen
  };
  NSArray *doorTitles = @[
    @"ประตูหน้าซ้าย (FL • ผู้โดยสาร)",
    @"ประตูหน้าขวา (FR • คนขับ RHD)",
    @"ประตูหลังซ้าย (RL)",
    @"ประตูหลังขวา (RR)",
    @"ฝาท้ายสัมภาระ (TRUNK / HATCH)"
  ];
  
  for(int i=0; i<5; i++){
    BOOL isOpen = doorsLive && doorOpenFlags[i];
    CGFloat bY = 70 + (i * 54);
    UIView *doorRow = [[UIView alloc] initWithFrame:CGRectMake(24, bY, w - 48, 46)];
    doorRow.backgroundColor = [UIColor colorWithWhite:0.07 alpha:1];
    doorRow.layer.cornerRadius = 8;
    doorRow.layer.borderWidth = 1.2;
    doorRow.layer.borderColor = doorsLive
      ? (isOpen ? [UIColor colorWithRed:1.0 green:0.25 blue:0.25 alpha:0.9].CGColor : [UIColor colorWithRed:0.1 green:0.8 blue:0.4 alpha:0.5].CGColor)
      : [UIColor colorWithWhite:0.28 alpha:0.8].CGColor;
    
    UIColor *rowIconTint = doorsLive
      ? (isOpen ? [UIColor colorWithRed:1.0 green:0.35 blue:0.35 alpha:1] : [UIColor colorWithRed:0.22 green:0.94 blue:0.55 alpha:1])
      : [UIColor colorWithRed:0.45 green:0.82 blue:0.96 alpha:0.9];
    UIImageView *rowIcon = [[UIImageView alloc] initWithFrame:CGRectMake(14, 13, 20, 20)];
    rowIcon.image = TRDAutoVectorIcon(3, 20.0, rowIconTint);
    [doorRow addSubview:rowIcon];

    UILabel *dLbl = [[UILabel alloc] initWithFrame:CGRectMake(42, 8, 340, 30)];
    dLbl.font = [UIFont boldSystemFontOfSize:17];
    dLbl.textColor = [UIColor whiteColor];
    dLbl.text = doorTitles[i];
    [doorRow addSubview:dLbl];
    
    UILabel *sLbl = [[UILabel alloc] initWithFrame:CGRectMake(w - 48 - 250, 8, 234, 30)];
    sLbl.font = [UIFont boldSystemFontOfSize:16];
    sLbl.textColor = doorsLive
      ? (isOpen ? [UIColor colorWithRed:1.0 green:0.35 blue:0.35 alpha:1] : [UIColor colorWithRed:0.2 green:0.95 blue:0.45 alpha:1])
      : [UIColor colorWithWhite:0.65 alpha:1];
    sLbl.textAlignment = NSTextAlignmentRight;
    sLbl.text = doorsLive ? (isOpen ? @"🚨 เปิดอยู่ (OPEN!)" : @"🟢 ปิดสนิท (CLOSED)") : @"⚪ รอสัญญาณ CAN 0x620";
    [doorRow addSubview:sLbl];
    
    [card addSubview:doorRow];
  }

  UIView *beltRow = [[UIView alloc] initWithFrame:CGRectMake(24, 348, w - 48, 48)];
  beltRow.backgroundColor = [UIColor colorWithRed:0.02 green:0.14 blue:0.08 alpha:0.95];
  beltRow.layer.cornerRadius = 8;
  beltRow.layer.borderWidth = 1.2;
  beltRow.layer.borderColor = doorsLive
    ? [UIColor colorWithRed:0.2 green:0.85 blue:0.45 alpha:0.7].CGColor
    : [UIColor colorWithWhite:0.3 alpha:0.7].CGColor;
  
  UILabel *bLbl = [[UILabel alloc] initWithFrame:CGRectMake(16, 10, w - 80, 28)];
  bLbl.font = [UIFont boldSystemFontOfSize:15.0];
  bLbl.adjustsFontSizeToFitWidth = YES;
  bLbl.minimumScaleFactor = 0.8;
  bLbl.textColor = doorsLive ? [UIColor colorWithRed:0.35 green:0.98 blue:0.55 alpha:1] : [UIColor colorWithWhite:0.78 alpha:1];
  NSString *autoLockTag = obd.autoDoorLockEnabled ? @"Auto-Lock ≥20km/h: ON" : @"Auto-Lock: OFF (Settings)";
  NSString *lightTag = obd.headlightSensorsLive ? (obd.lightStateLabel ?: @"OFF") : @"รอ 0x622/0x57F";
  bLbl.text = doorsLive
    ? [NSString stringWithFormat:@"🔒 0x620 LIVE • 💡 ไฟ: %@ • %@", lightTag, autoLockTag]
    : [NSString stringWithFormat:@"ℹ️ รอ 0x620 • 💡 ไฟ: %@ • %@", lightTag, autoLockTag];
  [beltRow addSubview:bLbl];
  [card addSubview:beltRow];

  [dim addSubview:card];
  self.featureExplanationBanner = dim;
  gTRDFeatureBannerShownAt = [NSProcessInfo processInfo].systemUptime;
  [self.view addSubview:self.featureExplanationBanner];
  [self.view bringSubviewToFront:self.featureExplanationBanner];
  
  self.featureExplanationTimer = [NSTimer timerWithTimeInterval:8.0 target:self selector:@selector(hideFeatureExplanation) userInfo:nil repeats:NO];
  [[NSRunLoop mainRunLoop] addTimer:self.featureExplanationTimer forMode:NSRunLoopCommonModes];
  [self performSelector:@selector(hideFeatureExplanation) withObject:nil afterDelay:8.2 inModes:@[NSRunLoopCommonModes]];
}

-(void)showFeatureExplanation:(NSString *)title body:(NSString *)body {
  if (self.featureExplanationTimer) {
    [self.featureExplanationTimer invalidate];
    self.featureExplanationTimer = nil;
  }
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideFeatureExplanation) object:nil];
  if (self.featureExplanationBanner) {
    [self.featureExplanationBanner removeFromSuperview];
    self.featureExplanationBanner = nil;
  }

  UIButton *dim = [UIButton buttonWithType:UIButtonTypeCustom];
  dim.frame = self.view.bounds;
  dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.80];
  dim.userInteractionEnabled = YES;
  dim.layer.zPosition = 99999;
  [dim addTarget:self action:@selector(hideFeatureExplanation) forControlEvents:UIControlEventTouchUpInside];

  CGFloat w = 660;
  CGFloat h = 340;
  CGFloat x = (self.view.bounds.size.width - w) / 2.0;
  CGFloat y = (self.view.bounds.size.height - h) / 2.0;

  UIView *card = [[UIView alloc] initWithFrame:CGRectMake(x, y, w, h)];
  card.backgroundColor = [UIColor colorWithRed:0.03 green:0.07 blue:0.12 alpha:1.0];
  card.layer.cornerRadius = 16;
  card.layer.borderWidth = 2.0;
  card.layer.borderColor = [UIColor colorWithRed:0.0 green:0.90 blue:1.0 alpha:0.95].CGColor;
  card.layer.shadowColor = [UIColor blackColor].CGColor;
  card.layer.shadowOffset = CGSizeMake(0, 10);
  card.layer.shadowRadius = 20;
  card.layer.shadowOpacity = 0.9;
  card.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:card.bounds cornerRadius:16].CGPath;
  card.layer.zPosition = 100000;
  card.userInteractionEnabled = NO;

  UIView *topBar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 52)];
  topBar.backgroundColor = [UIColor colorWithRed:0.02 green:0.24 blue:0.34 alpha:1.0];
  topBar.layer.cornerRadius = 16;
  [card addSubview:topBar];

  UILabel *tLbl = [[UILabel alloc] initWithFrame:CGRectMake(20, 10, w - 80, 32)];
  tLbl.font = [UIFont boldSystemFontOfSize:19];
  tLbl.textColor = [UIColor colorWithRed:0.2 green:0.95 blue:1.0 alpha:1];
  tLbl.text = title;
  [card addSubview:tLbl];

  UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
  closeBtn.frame = CGRectMake(w - 56, 8, 44, 36);
  [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
  closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:22];
  [closeBtn setTitleColor:[UIColor colorWithWhite:0.95 alpha:1] forState:UIControlStateNormal];
  [closeBtn addTarget:self action:@selector(hideFeatureExplanation) forControlEvents:UIControlEventTouchUpInside];
  [card addSubview:closeBtn];

  UILabel *bLbl = [[UILabel alloc] initWithFrame:CGRectMake(24, 64, w - 48, h - 120)];
  bLbl.font = [UIFont systemFontOfSize:16.5];
  bLbl.textColor = [UIColor whiteColor];
  bLbl.numberOfLines = 0;
  bLbl.text = body;
  [card addSubview:bLbl];

  UILabel *timerLbl = [[UILabel alloc] initWithFrame:CGRectMake(24, h - 42, w - 48, 26)];
  timerLbl.font = [UIFont boldSystemFontOfSize:13];
  timerLbl.textColor = [UIColor colorWithRed:0.35 green:0.95 blue:0.75 alpha:1.0];
  timerLbl.textAlignment = NSTextAlignmentRight;
  timerLbl.text = @"⏱️ ปิดอัตโนมัติใน 8 วินาที • แตะที่ใดก็ได้เพื่อปิด";
  [card addSubview:timerLbl];

  [dim addSubview:card];

  dim.alpha = 0.0;
  [self.view addSubview:dim];
  [self.view bringSubviewToFront:dim];
  self.featureExplanationBanner = dim;
  gTRDFeatureBannerShownAt = [NSProcessInfo processInfo].systemUptime;

  [UIView animateWithDuration:0.22 animations:^{
    dim.alpha = 1.0;
  }];

  self.featureExplanationTimer = [NSTimer timerWithTimeInterval:8.0 target:self selector:@selector(hideFeatureExplanation) userInfo:nil repeats:NO];
  [[NSRunLoop mainRunLoop] addTimer:self.featureExplanationTimer forMode:NSRunLoopCommonModes];
  [self performSelector:@selector(hideFeatureExplanation) withObject:nil afterDelay:8.2 inModes:@[NSRunLoopCommonModes]];
}

-(void)hideFeatureExplanation {
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideFeatureExplanation) object:nil];
  gTRDFeatureBannerShownAt = 0;
  if (self.featureExplanationTimer) {
    [self.featureExplanationTimer invalidate];
    self.featureExplanationTimer = nil;
  }
  if (!self.featureExplanationBanner) return;
  UIView *dim = self.featureExplanationBanner;
  self.featureExplanationBanner = nil;
  dim.userInteractionEnabled = NO;
  [UIView animateWithDuration:0.18 animations:^{
    dim.alpha = 0.0;
  } completion:^(BOOL finished){
    [dim removeFromSuperview];
  }];
}

-(void)openFeatureHelpMenu {
  TRDSettingsMenu *m = [self settingsMenu:@"💡 คู่มือแนะนำฟังก์ชัน (PRIUS TRD GUIDE)" message:@"แตะเลือกหัวข้อเพื่อดูคำอธิบายการทำงานของระบบ:"];

  [m addAction:[TRDSettingAction actionWithTitle:@"🔤 ชื่อย่อบนหน้าปัด (ECT / INV / I-PMP)" style:0 handler:^(TRDSettingAction *a){
    [self showFeatureExplanation:@"🔤 ชื่อย่อข้อมูลรถ" body:@"• ECT: อุณหภูมิน้ำหล่อเย็นเครื่องยนต์\n• INV: อุณหภูมิอินเวอร์เตอร์\n• W-PMP / I-PMP: ปั๊มน้ำเครื่องยนต์ / อินเวอร์เตอร์\n  ข้อความสถานะในกล่องนี้คำนวณจากอุณหภูมิเดิมของแอป\n• A/C / EXT: อุณหภูมิภายใน / ภายนอก\n• MG2 / MG1: มอเตอร์ขับเคลื่อน / เจเนอเรเตอร์\n• RPM: รอบต่อนาที • HV: แบตเตอรี่ไฮบริด"];
  }]];
  [m addAction:[TRDSettingAction actionWithTitle:@"📍 ความหมายของ Trip A / B / C" style:0 handler:^(TRDSettingAction *a){
    [self showFeatureExplanation:@"📍 Trip A / B / C" body:@"• TRIP A: ทริปนี้ A ไป B คำนวณแยกอิสระ\n• TRIP B: ทริปถังน้ำมันนี้ สะสมต่อเนื่อง\n• TRIP C: ทริประยะยาว สะสมต่อเนื่อง\n• แตะแท็บเพื่อดูข้อมูล และใช้ปุ่มรีเซ็ต/สลับโหมดเดิม\n  การย่อหัวข้อบนหน้าจอไม่เปลี่ยนการเก็บหรือคำนวณทริป"];
  }]];

  [m addAction:[TRDSettingAction actionWithTitle:@"🏎️ โหมดการขับขี่ (SPORT / NORMAL / ECO)" style:0 handler:^(TRDSettingAction *a){
    [self showFeatureExplanation:@"🏎️ โหมดการขับขี่ (DRIVE MODES)" body:@"• ECO MODE: หน่วงการตอบสนองคันเร่งและดึงกำลังมอเตอร์ไฟฟ้าสูงสุดเพื่อประหยัดน้ำมันสูงสุด เหมาะกับการขับในเมืองและการจราจรติดขัด\n• NORMAL MODE: คันเร่งตอบสนองเป็นธรรมชาติ สมดุลระหว่างอัตราเร่งและการประหยัด\n• SPORT MODE: ลิ้นปีกผีเสื้อและมอเตอร์ไฟฟ้าตอบสนองรวดเร็วทันใจ ให้พละกำลังเร่งแซงสูงสุด สไตล์ TRD Sportivo"];
  }]];

  [m addAction:[TRDSettingAction actionWithTitle:@"⚡ ระบบไฮบริด & แบตเตอรี่ HV (Synergy Drive)" style:0 handler:^(TRDSettingAction *a){
    [self showFeatureExplanation:@"⚡ ระบบไฮบริด & แบตเตอรี่ HV" body:@"• เครื่องยนต์ 1.8L Atkinson Cycle ผสานมอเตอร์ไฟฟ้า MG2 (ขับเคลื่อน) และ MG1 (ปั่นไฟ)\n• เมื่อถอนคันเร่งหรือเหยียบเบรก ระบบจะชาร์จไฟกลับ (Regeneration) สูงสุดถึง 20+ kW เข้าแบตเตอรี่ไฮบริด 201.6V (14 บล็อก 28 โมดูล)\n• ระดับ SOC ที่ดีที่สุดคือ 40% - 80% เพื่อถนอมอายุการใช้งานของแบตเตอรี่ได้ยาวนานที่สุด"];
  }]];

  [m addAction:[TRDSettingAction actionWithTitle:@"⏱️ Trip A/B & ระยะทาง A➔B สตาร์ทถึงดับเครื่อง" style:0 handler:^(TRDSettingAction *a){
    [self showFeatureExplanation:@"⏱️ ระบบวัดระยะทาง TRIP & A➔B" body:@"• วัดระยะทางจริงตามดาวเทียม GPS แบบเรียลไทม์\n• Smart Auto-Pause: เมื่อรถจอดนิ่ง (ความเร็ว < 2 km/h) ระบบจะหยุดพักการนับอัตโนมัติ เพื่อป้องกันระยะทางคลาดเคลื่อนขณะติดไฟแดง\n• แตะที่ตัวเลขระยะทาง 0.00 km เพื่อรีเซ็ตค่าทริปได้ทันทีใน 1 วินาที พร้อมคำนวณค่าน้ำมันและความเร็วเฉลี่ยอัตโนมัติ"];
  }]];

  [m addAction:[TRDSettingAction actionWithTitle:@"🚘 ประตู 5 บาน & เข็มขัดนิรภัยรอบคัน" style:0 handler:^(TRDSettingAction *a){
    [self showFeatureExplanation:@"🚘 ระบบตรวจจับประตู 5 บาน & เข็มขัด" body:@"• ตรวจสอบสถานะประตูทั้ง 5 บาน: หน้าซ้าย (FL), หน้าขวา (FR), หลังซ้าย (RL), หลังขวา (RR) และฝาท้าย (Trunk)\n• แถบสีเขียว = ปิดสนิทปลอดภัย\n• แถบสีแดง = ประตูเปิดอยู่หรือปิดไม่สนิท มีการแจ้งเตือนทันที\n• พร้อมระบบตรวจสอบการล็อคเข็มขัดนิรภัยเพื่อความปลอดภัยสูงสุด"];
  }]];

  [m addAction:[TRDSettingAction actionWithTitle:@"⛽ ราคาน้ำมันสดจากปั๊ม ปตท./บางจาก ออนไลน์" style:0 handler:^(TRDSettingAction *a){
    [self showFeatureExplanation:@"⛽ ราคาน้ำมันสดจากปั๊มออนไลน์" body:@"• เชื่อมต่อ API ดึงราคาน้ำมันสดๆ จากปั๊ม ปตท. (PTT) และบางจาก (BCP) ในไทยแบบเรียลไทม์\n• นำราคาจริงมาคำนวณค่าน้ำมันของแต่ละทริปอย่างแม่นยำ\n• หากออฟไลน์ ระบบจะจำราคาล่าสุดไว้ใช้งานต่อเนื่องอัตโนมัติ"];
  }]];

  [m addAction:[TRDSettingAction actionWithTitle:@"🛢️ ระบบแจ้งเตือน & บันทึกประวัติน้ำมันเครื่อง" style:0 handler:^(TRDSettingAction *a){
    [self showFeatureExplanation:@"🛢️ บันทึกประวัติน้ำมันเครื่อง" body:@"• บันทึกวันที่เปลี่ยนถ่ายและเลขไมล์สะสมของรถ\n• ตั้งรอบเปลี่ยนมาตรฐานที่ 10,000 km (สำหรับน้ำมันเครื่องสังเคราะห์แท้ 0W-20)\n• มีระบบนับถอยหลังระยะทางที่เหลือ และเตือนล่วงหน้าเมื่อเหลือน้อยกว่า 1,000 km สามารถดูประวัติย้อนหลังได้ในเมนู SETTINGS"];
  }]];

  [self presentSettingsMenu:m];
}

-(void)syncActiveFuelRateToTripA{
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 double price=(obd.fuelPricePerLiter>0)?obd.fuelPricePerLiter:38.50;
 NSUserDefaults *ud=[NSUserDefaults standardUserDefaults];
 NSMutableDictionary *slotA=[[self loadTripSlot:0] mutableCopy];
 double fuelA=[slotA[@"fuel"] doubleValue];
 double newCostA=fuelA*price;
 slotA[@"cost"]=@(newCostA);
 [ud setObject:slotA forKey:@"TRDTripSlot_0"];
 self.lastSlotCost=obd.tripFuelUsedLiters*price;
 [ud setDouble:self.lastSlotCost forKey:@"TRDLastSyncedTripCost"];
 [ud synchronize];
 [self refreshDriveTripDisplay];
 [self refreshLiveOBDDashboard];
}

-(UIView *)ensureVoiceHudPopup{
 UIView *host = [UIApplication sharedApplication].keyWindow ?: self.view;
 UIView *hud = [host viewWithTag:955];
 if(!hud){
  CGFloat bw = MIN(560.0, host.bounds.size.width - 40.0);
  hud = [[UIView alloc]initWithFrame:CGRectMake((host.bounds.size.width - bw) * 0.5, 52.0, bw, 52.0)];
  hud.tag = 955;
  hud.backgroundColor = [UIColor colorWithRed:0.04 green:0.05 blue:0.10 alpha:0.96];
  hud.layer.cornerRadius = 26.0;
  hud.layer.borderWidth = 1.8;
  hud.layer.borderColor = [UIColor colorWithRed:0.15 green:0.90 blue:1.0 alpha:0.95].CGColor;
  hud.layer.shadowColor = [UIColor blackColor].CGColor;
  hud.layer.shadowOpacity = 0.75;
  hud.layer.shadowRadius = 12.0;
  hud.layer.shadowOffset = CGSizeMake(0, 4);
  hud.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:hud.bounds cornerRadius:26.0].CGPath;
  hud.layer.zPosition = 99999.0;
  hud.userInteractionEnabled = NO;

  // 7 live animated sound-wave frequency bars on the left
  for(int i = 0; i < 7; i++){
   UIView *bar = [[UIView alloc]initWithFrame:CGRectMake(20.0 + i * 7.5, 22.0, 4.5, 8.0)];
   bar.tag = 960 + i;
   bar.backgroundColor = (i % 2 == 0)
    ? [UIColor colorWithRed:0.15 green:0.92 blue:1.0 alpha:1.0]
    : [UIColor colorWithRed:1.0 green:0.28 blue:0.42 alpha:1.0];
   bar.layer.cornerRadius = 2.25;
   [hud addSubview:bar];
  }

  UILabel *lbl = [[UILabel alloc]initWithFrame:CGRectMake(82.0, 6.0, bw - 98.0, 40.0)];
  lbl.tag = 956;
  lbl.font = [UIFont boldSystemFontOfSize:15.5];
  lbl.textColor = [UIColor whiteColor];
  lbl.textAlignment = NSTextAlignmentLeft;
  lbl.adjustsFontSizeToFitWidth = YES;
  lbl.minimumScaleFactor = 0.72;
  [hud addSubview:lbl];
  self.voiceBanner = lbl;
  [host addSubview:hud];
 } else {
  CGFloat bw = MIN(560.0, host.bounds.size.width - 40.0);
  hud.frame = CGRectMake((host.bounds.size.width - bw) * 0.5, 52.0, bw, 52.0);
  UILabel *lbl = (UILabel *)[hud viewWithTag:956];
  if(lbl){ lbl.frame = CGRectMake(82.0, 6.0, bw - 98.0, 40.0); self.voiceBanner = lbl; }
 }
 hud.layer.zPosition = 99999.0;
 [host bringSubviewToFront:hud];
 return hud;
}

-(void)updateVoiceWaveLevel:(float)level{
 UIView *host = [UIApplication sharedApplication].keyWindow ?: self.view;
 UIView *hud = [host viewWithTag:955];
 if(!hud || hud.hidden) return;
 float norm = MAX(0.12f, MIN(1.0f, level));
 static const float weights[7] = {0.55f, 0.85f, 1.0f, 0.92f, 1.0f, 0.78f, 0.50f};
 double t = [NSProcessInfo processInfo].systemUptime * 14.0;
 for(int i = 0; i < 7; i++){
  UIView *bar = [hud viewWithTag:960 + i];
  if(!bar) continue;
  float wave = 0.65f + 0.35f * (float)sin(t + i * 0.95);
  CGFloat bh = MAX(6.0, MIN(34.0, 6.0 + 28.0 * norm * weights[i] * wave));
  bar.frame = CGRectMake(20.0 + i * 7.5, 26.0 - bh * 0.5, 4.5, bh);
 }
}

-(void)showVoiceToast:(NSString *)text color:(UIColor *)col autoHide:(NSTimeInterval)delay{
 UIView *hud = [self ensureVoiceHudPopup];
 hud.layer.borderColor = [(col ?: [UIColor colorWithRed:0.15 green:0.90 blue:1.0 alpha:0.95]) colorWithAlphaComponent:0.92].CGColor;
 self.voiceBanner.textColor = col ?: [UIColor whiteColor];
 self.voiceBanner.text = text ?: @"";
 hud.hidden = NO;
 if(!self.voiceListening){
  for(int i = 0; i < 7; i++){
   UIView *bar = [hud viewWithTag:960 + i];
   if(bar) bar.frame = CGRectMake(20.0 + i * 7.5, 22.0, 4.5, 8.0);
  }
 }
 NSUInteger gen = self.voiceSessionGen;
 if(delay > 0){
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   if(!self.voiceListening && self.voiceSessionGen == gen){
    UIView *h = [([UIApplication sharedApplication].keyWindow ?: self.view) viewWithTag:955];
    if(h) h.hidden = YES;
   }
  });
 }
}

-(void)stopVoiceListeningAndExecute:(BOOL)shouldExecute{
 NSString *heard = [self.voiceLastTranscript copy];
 self.voiceListening = NO;
 self.voiceSessionGen++;
 if(self.voiceEngine){
  @try {
   [self.voiceEngine.inputNode removeTapOnBus:0];
   if(self.voiceEngine.isRunning)[self.voiceEngine stop];
   [self.voiceEngine reset];
  } @catch (NSException *ex) {}
  self.voiceEngine = nil;
 }
 if(self.speechRequest){
  @try { [self.speechRequest endAudio]; } @catch (NSException *ex) {}
  self.speechRequest = nil;
 }
 if(self.speechTask){
  @try { [self.speechTask cancel]; } @catch (NSException *ex) {}
  self.speechTask = nil;
 }
 // Cleanly reset category to Ambient (no HFP/Duck) BEFORE deactivating so audioNINJA keeps 100% stereo volume & never hits 560557684!
 @try {
  AVAudioSession *sess = [AVAudioSession sharedInstance];
  NSError *catErr = nil, *actErr = nil;
  [sess setCategory:AVAudioSessionCategoryAmbient withOptions:AVAudioSessionCategoryOptionMixWithOthers error:&catErr];
  BOOL deactOk = [sess setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:&actErr];
  if(!deactOk || actErr){
   [[TRDOBDClient sharedClient] obdLog:@"VOICE deactivate err=%@ (%ld)", actErr.localizedDescription?:@"none", (long)actErr.code];
   __weak Dashboard *weakDeactSelf = self;
   for(NSNumber *delaySec in @[@0.12, @0.32]){
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
     Dashboard *ds = weakDeactSelf;
     if(!ds || ds.voiceListening || ds.radioPlayer || ds.ownsSpeechAudioSession) return;
     @try {
      AVAudioSession *s2 = [AVAudioSession sharedInstance];
      [s2 setCategory:AVAudioSessionCategoryAmbient withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
      [s2 setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
     } @catch (NSException *ex) {}
    });
   }
  }
 } @catch (NSException *ex) {}
 [[TRDFrontGestureEngine sharedEngine] cooldownFor:4.5];
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
  if(!self.isReverseActive && !self.voiceListening && [UIApplication sharedApplication].applicationState == UIApplicationStateActive){
   [[TRDFrontGestureEngine sharedEngine] ensureRunning];
  }
 });
 [self.voicePill setTitle:@"" forState:UIControlStateNormal];
 [self.voicePill setImage:TRDGlassIcon(10, 56.0, [UIColor colorWithRed:1.0 green:0.24 blue:0.32 alpha:1.0]) forState:UIControlStateNormal];
 self.voicePill.backgroundColor = [UIColor colorWithRed:0.55 green:0.06 blue:0.14 alpha:0.88];
 self.voicePill.layer.borderColor = [UIColor colorWithRed:1.0 green:0.55 blue:0.60 alpha:0.65].CGColor;
 if(shouldExecute && heard.length > 0){
  __weak Dashboard *weakExecSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   [weakExecSelf executeVoiceCommand:heard];
  });
 } else if(shouldExecute){
  [self showVoiceToast:@"🎙️ ไม่ได้ยินคำสั่ง ลองแตะไมค์แล้วพูดใหม่ครับ" color:[UIColor colorWithRed:1.0 green:0.78 blue:0.30 alpha:1.0] autoHide:2.8];
 } else {
  UIView *h = [([UIApplication sharedApplication].keyWindow ?: self.view) viewWithTag:955];
  if(h) h.hidden = YES;
 }
}

-(void)executeVoiceCommand:(NSString *)raw{
 NSString *t = [[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
 if(!t.length) return;
 // 1. Camera
 if([t containsString:@"กล้อง"] || [t containsString:@"camera"]){
  [self showVoiceToast:@"✅ เปิดกล้อง H109" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:2.2];
  [self openCamera];
  return;
 }
 // 2. Map / Navigation
 if([t containsString:@"แผนที่"] || [t containsString:@"นำทาง"] || [t containsString:@"map"]){
  [self showVoiceToast:@"✅ เปิดแผนที่นำทาง" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:2.2];
  if(!self.mapMode){
   self.mapMode = YES; self.driveMode = NO; self.carplayMode = NO; self.carplayGridMode = NO; self.tripMode = NO;
   [self.view setNeedsLayout];
  }
  return;
 }
 // 3. Drive Mode
 if([t containsString:@"โหมดขับ"] || [t containsString:@"ไดรฟ์"] || [t containsString:@"drive"]){
  [self showVoiceToast:@"✅ เข้าสู่ Drive Mode" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:2.2];
  if(!self.driveMode)[self toggleDrive];
  return;
 }
 // 4. Home / Dashboard
 if([t containsString:@"หน้าแรก"] || [t containsString:@"หน้าหลัก"] || [t containsString:@"แดชบอร์ด"] || [t containsString:@"โฮม"] || [t containsString:@"home"]){
  [self showVoiceToast:@"✅ กลับหน้าหลัก CarDash" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:2.2];
  self.driveMode = NO; self.mapMode = NO; self.carplayMode = NO; self.carplayGridMode = NO; self.tripMode = NO;
  [self.view setNeedsLayout];
  return;
 }
 // 5. Night / Day Mode
 if([t containsString:@"กลางคืน"] || [t containsString:@"night"]){
  if(!self.nightMode)[self toggleNight];
  [self showVoiceToast:@"✅ เปิดโหมดกลางคืน" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:2.2];
  return;
 }
 if([t containsString:@"กลางวัน"] || [t containsString:@"day"]){
  if(self.nightMode)[self toggleNight];
  [self showVoiceToast:@"✅ เปิดโหมดกลางวัน" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:2.2];
  return;
 }
 // 6. Fuel prices
 if([t containsString:@"น้ำมัน"] || [t containsString:@"ราคา"]){
  [self showVoiceToast:@"✅ เปิดราคาน้ำมันสด" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:2.2];
  [self openFuelPriceSettings];
  return;
 }
 // 7. Trip Summary
 if([t containsString:@"สรุป"] || [t containsString:@"ทริป"] || [t containsString:@"รายวัน"]){
  [self showVoiceToast:@"✅ เปิดสรุปทริปขับขี่" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:2.2];
  [self showTripSummary];
  return;
 }
 // 8. Playback controls
 Boolean (*pMRCmd)(int, id) = dlsym(RTLD_DEFAULT, "MRMediaRemoteSendCommand");
 if([t containsString:@"หยุดเพลง"] || [t containsString:@"พักเพลง"] || [t containsString:@"ปิดเพลง"] || [t containsString:@"pause"] || [t containsString:@"stop"]){
  [self showVoiceToast:@"⏸ หยุดเล่นเพลง" color:[UIColor colorWithRed:0.25 green:0.92 blue:1.0 alpha:1.0] autoHide:2.2];
  if(pMRCmd) pMRCmd(1, nil);
  return;
 }
 if([t containsString:@"ถัดไป"] || [t containsString:@"ข้ามเพลง"] || [t containsString:@"เปลี่ยนเพลง"] || [t containsString:@"next"]){
  [self showVoiceToast:@"⏭ เพลงถัดไป" color:[UIColor colorWithRed:0.25 green:0.92 blue:1.0 alpha:1.0] autoHide:2.2];
  if(pMRCmd) pMRCmd(4, nil);
  return;
 }
 if([t containsString:@"ก่อนหน้า"] || [t containsString:@"ย้อนเพลง"] || [t containsString:@"previous"]){
  [self showVoiceToast:@"⏮ เพลงก่อนหน้า" color:[UIColor colorWithRed:0.25 green:0.92 blue:1.0 alpha:1.0] autoHide:2.2];
  if(pMRCmd) pMRCmd(5, nil);
  return;
 }
 // 8.5 Voice shortcuts for Live Lyrics & Up Next Queue
 if([t containsString:@"เนื้อเพลง"] || [t containsString:@"lyrics"]){
  [self toggleLiveLyrics];
  return;
 }
 if([t containsString:@"คิวเพลง"] || [t containsString:@"up next"]){
  [self openUpNextQueue];
  return;
 }
 // 9. Music play or Song/Artist search on YouTube (with Voice Mood DJ!)
 NSString *q = raw;
 NSArray *fillers = @[@"เปิดเพลง",@"เล่นเพลง",@"ขอเพลง",@"ค้นหาเพลง",@"หาเพลง",@"เปิดยูทูบ",@"ในยูทูบ",@"ยูทูบ",@"youtube",@"ในคาร์แดช",@"คาร์แดช",@"ให้หน่อย",@"หน่อย",@"ครับ",@"ค่ะ",@"เปิด",@"เล่น"];
 for(NSString *f in fillers){
  q = [q stringByReplacingOccurrencesOfString:f withString:@"" options:NSCaseInsensitiveSearch range:NSMakeRange(0, q.length)];
 }
 q = [q stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
 if(!q.length && ([t containsString:@"เพลง"] || [t containsString:@"music"] || [t containsString:@"play"])){
  [self showVoiceToast:@"▶️ เล่นเพลงต่อบน CarDash" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:2.2];
  if(pMRCmd) pMRCmd(0, nil);
  return;
 }
 if(q.length > 0){
  NSString *searchQ = q;
  NSString *djLabel = nil;
  NSString *ql = [q lowercaseString];
  if([ql containsString:@"กลางคืน"] || [ql containsString:@"night drive"]){
   searchQ = @"เพลงขับรถกลางคืน ฟังสบาย"; djLabel = @"🌙 Night Drive Mix";
  } else if([ql containsString:@"ชิล"] || [ql containsString:@"ฟังสบาย"] || [ql containsString:@"chill"] || [ql containsString:@"relax"] || [ql containsString:@"lofi"]){
   searchQ = @"เพลงไทย ฟังสบาย ชิลๆ"; djLabel = @"☕ Chill & Relax Mix";
  } else if([ql containsString:@"ยุค 90"] || [ql containsString:@"90s"] || [ql containsString:@"เก้าศูนย์"]){
   searchQ = @"เพลงฮิต ยุค 90"; djLabel = @"🎸 90s Hits Mix";
  } else if([ql containsString:@"ร็อก"] || [ql containsString:@"rock"] || [ql containsString:@"มันส์"] || [ql containsString:@"แก้ง่วง"]){
   searchQ = @"เพลงร็อกไทย มันส์ๆ แก้ง่วง"; djLabel = @"🔥 High-Energy Rock Mix";
  } else if([ql containsString:@"เศร้า"] || [ql containsString:@"อกหัก"] || [ql containsString:@"sad"]){
   searchQ = @"เพลงเศร้า ซึ้งๆ ฮิต"; djLabel = @"🌧️ Acoustic & Sad Mix";
  } else if([ql containsString:@"สากล"] || [ql containsString:@"english"] || [ql containsString:@"inter"]){
   searchQ = @"best english driving songs hits"; djLabel = @"🌍 International Driving Hits";
  } else if([ql containsString:@"แจ๊ส"] || [ql containsString:@"jazz"] || [ql containsString:@"คาเฟ่"] || [ql containsString:@"cafe"]){
   searchQ = @"smooth jazz cafe driving music"; djLabel = @"🎷 Smooth Jazz Cafe";
  }
  [[TRDOBDClient sharedClient] obdLog:@"VOICE song search -> '%@' (raw='%@')", searchQ, raw];
  [self showVoiceToast:(djLabel ? [NSString stringWithFormat:@"🎧 Voice DJ: %@", djLabel] : [NSString stringWithFormat:@"🎵 กำลังค้นหาและเล่น: %@", q]) color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:3.5];
  NSString *vsPath = @"/var/mobile/codex-car/voice-search.plist";
  NSDate *reqAt = [NSDate date];
  [@{@"query":searchQ, @"pending":@YES, @"at":reqAt} writeToFile:vsPath atomically:YES];
  notify_post("com.codex.trd.music.voicesearch");
  [self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:1.6];
  [self performSelector:@selector(refreshNowPlaying) withObject:nil afterDelay:3.2];
  // Wake audioNINJA silently in background first via FBSSystemService (__ActivateSuspended) so screen NEVER leaves CarDash!
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   NSDictionary *chkBg = [NSDictionary dictionaryWithContentsOfFile:vsPath];
   if([chkBg[@"pending"] boolValue] && [chkBg[@"query"] isEqualToString:searchQ]){
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
     Class fbsCls = NSClassFromString(@"FBSSystemService");
     if(!fbsCls){
      dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_LAZY);
      fbsCls = NSClassFromString(@"FBSSystemService");
     }
     id svc = (fbsCls && [fbsCls respondsToSelector:@selector(sharedService)]) ? ((id (*)(id, SEL))objc_msgSend)(fbsCls, @selector(sharedService)) : nil;
     SEL openSel = NSSelectorFromString(@"openApplication:options:withResult:");
     if(svc && [svc respondsToSelector:openSel]){
      NSDictionary *opts = @{@"__ActivateSuspended": @YES};
      ((void (*)(id, SEL, NSString *, NSDictionary *, id))objc_msgSend)(svc, openSel, @"com.legacymusic.app", opts, nil);
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.65 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
       notify_post("com.codex.trd.music.voicesearch");
      });
     }
    });
   }
  });
  // Fallback only if suspended background wake was blocked and audioNINJA still hasn't picked up after 2.4s:
  __weak Dashboard *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   NSDictionary *chk = [NSDictionary dictionaryWithContentsOfFile:vsPath];
   if([chk[@"pending"] boolValue] && [chk[@"query"] isEqualToString:searchQ]){
    Dashboard *s = weakSelf;
    if(s){
     [[TRDOBDClient sharedClient] obdLog:@"VOICE waking audioNINJA for '%@'", q];
     [s launchBundleApp:@"com.legacymusic.app"];
    }
   }
  });
 } else {
  [self showVoiceToast:[NSString stringWithFormat:@"🎙️ ได้ยิน: %@", raw] color:[UIColor colorWithRed:1.0 green:0.85 blue:0.35 alpha:1.0] autoHide:2.8];
 }
}

-(void)startVoiceListening{
 if(self.voiceListening) return;
 [[TRDFrontGestureEngine sharedEngine] stop];
 static NSTimeInterval sLastVoiceStartAt = 0;
 NSTimeInterval nowUpV = [NSProcessInfo processInfo].systemUptime;
 if((nowUpV - sLastVoiceStartAt) < 0.45) return;
 sLastVoiceStartAt = nowUpV;
 // Ensure any previous engine/task is 100% torn down before starting a new session
 if(self.voiceEngine){
  @try { if(self.voiceEngine.isRunning)[self.voiceEngine stop]; [self.voiceEngine.inputNode removeTapOnBus:0]; } @catch (NSException *e) {}
  self.voiceEngine = nil;
 }
 if(self.speechTask){ @try { [self.speechTask cancel]; } @catch (NSException *e) {} self.speechTask = nil; }
 if(self.speechRequest){ @try { [self.speechRequest endAudio]; } @catch (NSException *e) {} self.speechRequest = nil; }
 self.voiceListening = YES;
 self.voiceLastTranscript = @"";
 self.voiceSessionGen++;
 NSUInteger gen = self.voiceSessionGen;

 [self.voicePill setTitle:@"" forState:UIControlStateNormal];
 [self.voicePill setImage:TRDGlassIcon(11, 56.0, [UIColor colorWithRed:1.0 green:0.18 blue:0.26 alpha:1.0]) forState:UIControlStateNormal];
 self.voicePill.backgroundColor = [UIColor colorWithRed:0.78 green:0.08 blue:0.16 alpha:0.96];
 self.voicePill.layer.borderColor = [UIColor whiteColor].CGColor;
 [self showVoiceToast:@"🎙️ กำลังฟัง... พูดชื่อเพลงหรือคำสั่งได้เลย" color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:0];

 @try {
  AVAudioSession *sess = [AVAudioSession sharedInstance];
  // Use built-in iPad mic + A2DP Stereo + DuckOthers so music lowers briefly while listening & never feeds lyrics into mic!
  AVAudioSessionCategoryOptions vOpts = AVAudioSessionCategoryOptionDefaultToSpeaker | AVAudioSessionCategoryOptionAllowBluetoothA2DP | AVAudioSessionCategoryOptionMixWithOthers | AVAudioSessionCategoryOptionDuckOthers;
  [sess setCategory:AVAudioSessionCategoryPlayAndRecord withOptions:vOpts error:nil];
  [sess setMode:AVAudioSessionModeSpokenAudio error:nil];
  for(AVAudioSessionPortDescription *port in sess.availableInputs){
   if([port.portType isEqualToString:AVAudioSessionPortBuiltInMic]){
    [sess setPreferredInput:port error:nil];
    break;
   }
  }
  [sess setActive:YES error:nil];
  if(sess.isInputGainSettable){ [sess setInputGain:1.0 error:nil]; }

  // Always ensure hotspot PeePuT is active & recreate SFSpeechRecognizer if iOS 12 cached stale isAvailable=NO after camera Wi-Fi
  notify_post("com.codex.trd.network.internet.force");
  if(!self.speechRecognizer || !self.speechRecognizer.isAvailable){
   self.speechRecognizer = [[SFSpeechRecognizer alloc]initWithLocale:[NSLocale localeWithLocaleIdentifier:@"th-TH"]];
  }
  if(!self.speechRecognizer){
   [self stopVoiceListeningAndExecute:NO];
   [self showVoiceToast:@"⚠️ ระบบสั่งเสียงยังไม่พร้อมครับ" color:[UIColor colorWithRed:1.0 green:0.65 blue:0.20 alpha:1.0] autoHide:2.5];
   return;
  }

  self.voiceEngine = [[AVAudioEngine alloc]init];
  self.speechRequest = [[SFSpeechAudioBufferRecognitionRequest alloc]init];
  self.speechRequest.shouldReportPartialResults = YES;

  AVAudioInputNode *inputNode = self.voiceEngine.inputNode;
  __weak Dashboard *weakSelf = self;
  __block CFTimeInterval lastWaveDraw = 0;
  [inputNode installTapOnBus:0 bufferSize:1024 format:nil block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when){
   Dashboard *s = weakSelf;
   // Soft-voice AGC boost (+7.6 dB with smooth tanhf limiter) so quiet speech works even over Car Bluetooth!
   if(buffer && buffer.floatChannelData && buffer.frameLength > 0){
    float *ch0 = buffer.floatChannelData[0];
    uint32_t len0 = buffer.frameLength;
    for(uint32_t i = 0; i < len0; i++){
     ch0[i] = tanhf(ch0[i] * 3.2f);
    }
   }
   if(s && s.speechRequest)[s.speechRequest appendAudioPCMBuffer:buffer];
   CFTimeInterval nowW = CACurrentMediaTime();
   if(buffer && buffer.floatChannelData && buffer.frameLength > 0 && (nowW - lastWaveDraw) >= 0.06){
    lastWaveDraw = nowW;
    float *ch = buffer.floatChannelData[0];
    uint32_t n = buffer.frameLength;
    float sumSq = 0.0f;
    for(uint32_t i = 0; i < n; i += 4){ float v = ch[i]; sumSq += v * v; }
    float rms = sqrtf(sumSq / MAX(1.0f, (float)(n / 4)));
    float lvl = MIN(1.0f, rms * 14.0f);
    dispatch_async(dispatch_get_main_queue(), ^{
     Dashboard *s2 = weakSelf;
     if(s2 && s2.voiceListening)[s2 updateVoiceWaveLevel:lvl];
    });
   }
  }];

  [self.voiceEngine prepare];
  NSError *startErr = nil;
  [self.voiceEngine startAndReturnError:&startErr];
  if(startErr){
   [self stopVoiceListeningAndExecute:NO];
   [self showVoiceToast:@"⚠️ เปิดไมโครโฟนไม่สำเร็จ กรุณาเช็กสิทธิ์ไมค์ครับ" color:[UIColor colorWithRed:1.0 green:0.45 blue:0.35 alpha:1.0] autoHide:3.5];
   return;
  }

  self.speechTask = [self.speechRecognizer recognitionTaskWithRequest:self.speechRequest resultHandler:^(SFSpeechRecognitionResult *result, NSError *error){
   dispatch_async(dispatch_get_main_queue(), ^{
    Dashboard *s = weakSelf;
    if(!s || !s.voiceListening || s.voiceSessionGen != gen) return;
    if(result){
     NSString *txt = result.bestTranscription.formattedString;
     if(txt.length > 0){
      s.voiceLastTranscript = txt;
      [s showVoiceToast:[NSString stringWithFormat:@"🎙️ %@", txt] color:[UIColor whiteColor] autoHide:0];
      if(result.isFinal){
       [s stopVoiceListeningAndExecute:YES];
       return;
      }
      // Auto-execute after 1.3s pause once user finishes speaking
      NSString *snap = [txt copy];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
       Dashboard *s2 = weakSelf;
       if(s2 && s2.voiceListening && s2.voiceSessionGen == gen && [s2.voiceLastTranscript isEqualToString:snap]){
        [s2 stopVoiceListeningAndExecute:YES];
       }
      });
     }
    }
    if(error){
     [s stopVoiceListeningAndExecute:(s.voiceLastTranscript.length > 0)];
    }
   });
  }];

  // Hard cap at 5.5 seconds so mic never stays open
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   Dashboard *s = weakSelf;
   if(s && s.voiceListening && s.voiceSessionGen == gen){
    [s stopVoiceListeningAndExecute:YES];
   }
  });
 } @catch (NSException *ex) {
  [self stopVoiceListeningAndExecute:NO];
  [self showVoiceToast:@"⚠️ ระบบสั่งเสียงขัดข้องชั่วคราว" color:[UIColor colorWithRed:1.0 green:0.45 blue:0.35 alpha:1.0] autoHide:3.0];
 }
}

static BOOL gTRDMicDragging = NO;
static CGFloat gTRDMicSavedX = -1.0;
static CGFloat gTRDMicSavedY = -1.0;

-(void)layoutFloatingMicInBounds:(CGRect)b{
 if(gTRDMicDragging) return;
 CGFloat bw = MAX(b.size.width, b.size.height);
 CGFloat bh = MIN(b.size.width, b.size.height);
 if(bw < 200.0 || bh < 200.0) return;
 CGFloat sz = 60.0;
 if(gTRDMicSavedX < 0 || gTRDMicSavedY < 0){
  NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
  if([ud objectForKey:@"TRDFloatingMicX"] && [ud objectForKey:@"TRDFloatingMicY"]){
   gTRDMicSavedX = [ud doubleForKey:@"TRDFloatingMicX"];
   gTRDMicSavedY = [ud doubleForKey:@"TRDFloatingMicY"];
  }else{
   gTRDMicSavedX = bw - sz - 12.0;
   gTRDMicSavedY = bh - sz - 84.0;
  }
 }
 CGFloat mx = MAX(12.0, MIN(bw - sz - 12.0, gTRDMicSavedX));
 CGFloat my = MAX(52.0, MIN(bh - sz - 16.0, gTRDMicSavedY));
 self.voicePill.frame = CGRectMake(mx, my, sz, sz);
 self.voicePill.layer.cornerRadius = sz * 0.5;
 self.voicePill.layer.borderWidth = 1.1;
 self.voicePill.contentEdgeInsets = UIEdgeInsetsZero;
 if(!gTRDMicDragging) self.voicePill.alpha = self.nightMode ? 0.68 : 0.94;
 [self.view bringSubviewToFront:self.voicePill];
}

static BOOL gTRDCacheDragging = NO;
static CGFloat gTRDCacheSavedX = -1.0;
static CGFloat gTRDCacheSavedY = -1.0;

-(void)layoutFloatingCacheInBounds:(CGRect)b{
 if(gTRDCacheDragging || !self.cachePill) return;
 CGFloat bw = MAX(b.size.width, b.size.height);
 CGFloat bh = MIN(b.size.width, b.size.height);
 if(bw < 200.0 || bh < 200.0) return;
 CGFloat sz = 60.0;
 if(gTRDCacheSavedX < 0 || gTRDCacheSavedY < 0){
  NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
  if([ud objectForKey:@"TRDFloatingCacheX"] && [ud objectForKey:@"TRDFloatingCacheY"]){
   gTRDCacheSavedX = [ud doubleForKey:@"TRDFloatingCacheX"];
   gTRDCacheSavedY = [ud doubleForKey:@"TRDFloatingCacheY"];
  }else{
   gTRDCacheSavedX = bw - sz - 12.0;
   gTRDCacheSavedY = 122.0;
  }
 }
 CGFloat cx = MAX(12.0, MIN(bw - sz - 12.0, gTRDCacheSavedX));
 CGFloat cy = MAX(52.0, MIN(bh - sz - 16.0, gTRDCacheSavedY));
 self.cachePill.frame = CGRectMake(cx, cy, sz, sz);
 self.cachePill.layer.cornerRadius = sz * 0.5;
 self.cachePill.layer.borderWidth = 1.1;
 if(!gTRDCacheDragging) self.cachePill.alpha = self.nightMode ? 0.68 : 0.94;
 [self.view bringSubviewToFront:self.cachePill];
}

-(void)dragFloatingCache:(UIPanGestureRecognizer *)pan{
 if(pan.state == UIGestureRecognizerStateBegan){
  gTRDCacheDragging = YES;
  [UIView animateWithDuration:0.15 animations:^{ self.cachePill.alpha = 1.0; }];
 }
 CGPoint tr = [pan translationInView:self.view];
 CGFloat bw = MAX(self.view.bounds.size.width, self.view.bounds.size.height);
 CGFloat bh = MIN(self.view.bounds.size.width, self.view.bounds.size.height);
 CGRect f = self.cachePill.frame;
 f.origin.x = MAX(12.0, MIN(bw - f.size.width - 12.0, f.origin.x + tr.x));
 f.origin.y = MAX(52.0, MIN(bh - f.size.height - 16.0, f.origin.y + tr.y));
 gTRDCacheSavedX = f.origin.x;
 gTRDCacheSavedY = f.origin.y;
 self.cachePill.center = CGPointMake(f.origin.x + f.size.width * 0.5, f.origin.y + f.size.height * 0.5);
 [pan setTranslation:CGPointZero inView:self.view];
 if(pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled || pan.state == UIGestureRecognizerStateFailed){
  gTRDCacheDragging = NO;
  NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
  [ud setDouble:gTRDCacheSavedX forKey:@"TRDFloatingCacheX"];
  [ud setDouble:gTRDCacheSavedY forKey:@"TRDFloatingCacheY"];
  [ud synchronize];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   if(!gTRDCacheDragging){
    [UIView animateWithDuration:0.45 animations:^{ self.cachePill.alpha = self.nightMode ? 0.68 : 0.94; }];
   }
  });
 }
}

-(void)clearAppCacheTapped{
 [UIView animateWithDuration:0.12 animations:^{
  self.cachePill.alpha = 1.0;
  self.cachePill.transform = CGAffineTransformMakeScale(0.84, 0.84);
 } completion:^(BOOL finished) {
  [UIView animateWithDuration:0.18 animations:^{
   self.cachePill.transform = CGAffineTransformIdentity;
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   if(!gTRDCacheDragging){
    [UIView animateWithDuration:0.45 animations:^{ self.cachePill.alpha = self.nightMode ? 0.68 : 0.94; }];
   }
  });
 }];
 double beforeMB = TRDCurrentRAMMegabytes();
 [[NSURLCache sharedURLCache] removeAllCachedResponses];
 NSFileManager *fm = [NSFileManager defaultManager];
 NSArray *dirs = @[NSTemporaryDirectory(), @"/var/mobile/Library/Caches/com.codex.cardash"];
 for(NSString *d in dirs){
  NSArray *items = [fm contentsOfDirectoryAtPath:d error:nil];
  for(NSString *name in items){
   if([name hasSuffix:@".plist"]) continue;
   [fm removeItemAtPath:[d stringByAppendingPathComponent:name] error:nil];
  }
 }
 [self releaseArtwork];
 [self refreshNowPlaying];
 double afterMB = TRDCurrentRAMMegabytes();
 [self showVoiceToast:[NSString stringWithFormat:@"✨ ล้างแคชเรียบร้อย (RAM %.0f → %.0f MB)", beforeMB, afterMB]
                color:[UIColor colorWithRed:0.30 green:0.94 blue:1.0 alpha:1.0]
             autoHide:2.8];
}

-(void)dragFloatingMic:(UIPanGestureRecognizer *)pan{
 if(pan.state == UIGestureRecognizerStateBegan){
  gTRDMicDragging = YES;
  [UIView animateWithDuration:0.15 animations:^{ self.voicePill.alpha = 1.0; }];
 }
 CGPoint tr = [pan translationInView:self.view];
 CGFloat bw = MAX(self.view.bounds.size.width, self.view.bounds.size.height);
 CGFloat bh = MIN(self.view.bounds.size.width, self.view.bounds.size.height);
 CGRect f = self.voicePill.frame;
 f.origin.x = MAX(12.0, MIN(bw - f.size.width - 12.0, f.origin.x + tr.x));
 f.origin.y = MAX(52.0, MIN(bh - f.size.height - 16.0, f.origin.y + tr.y));
 gTRDMicSavedX = f.origin.x;
 gTRDMicSavedY = f.origin.y;
 self.voicePill.center = CGPointMake(f.origin.x + f.size.width * 0.5, f.origin.y + f.size.height * 0.5);
 [pan setTranslation:CGPointZero inView:self.view];
 if(pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled || pan.state == UIGestureRecognizerStateFailed){
  gTRDMicDragging = NO;
  NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
  [ud setDouble:gTRDMicSavedX forKey:@"TRDFloatingMicX"];
  [ud setDouble:gTRDMicSavedY forKey:@"TRDFloatingMicY"];
  [ud synchronize];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   if(!gTRDMicDragging){
    [UIView animateWithDuration:0.45 animations:^{ self.voicePill.alpha = self.nightMode ? 0.68 : 0.94; }];
   }
  });
 }
}

-(void)toggleVoiceCommand{
 if(self.voiceListening){
  [self stopVoiceListeningAndExecute:(self.voiceLastTranscript.length > 0)];
  return;
 }
 SFSpeechRecognizerAuthorizationStatus st = [SFSpeechRecognizer authorizationStatus];
 if(st == SFSpeechRecognizerAuthorizationStatusAuthorized){
  [[AVAudioSession sharedInstance] requestRecordPermission:^(BOOL granted){
   dispatch_async(dispatch_get_main_queue(), ^{
    if(granted)[self startVoiceListening];
    else [self showVoiceToast:@"⚠️ กรุณาอนุญาตสิทธิ์ไมโครโฟนใน Settings ครับ" color:[UIColor colorWithRed:1.0 green:0.55 blue:0.25 alpha:1.0] autoHide:3.5];
   });
  }];
 } else {
  [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus newSt){
   dispatch_async(dispatch_get_main_queue(), ^{
    if(newSt == SFSpeechRecognizerAuthorizationStatusAuthorized){
     [[AVAudioSession sharedInstance] requestRecordPermission:^(BOOL granted){
      dispatch_async(dispatch_get_main_queue(), ^{
       if(granted)[self startVoiceListening];
       else [self showVoiceToast:@"⚠️ กรุณาอนุญาตสิทธิ์ไมโครโฟนใน Settings ครับ" color:[UIColor colorWithRed:1.0 green:0.55 blue:0.25 alpha:1.0] autoHide:3.5];
      });
     }];
    } else {
     [self showVoiceToast:@"⚠️ กรุณาอนุญาต Speech Recognition ใน Settings ครับ" color:[UIColor colorWithRed:1.0 green:0.55 blue:0.25 alpha:1.0] autoHide:3.5];
    }
   });
  }];
 }
}

-(void)openFuelPriceSettings{
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 NSString *msg=[NSString stringWithFormat:@"น้ำมัน: %@ (%.2f ฿/L)\nที่มา: %@ · %@",obd.selectedFuelTypeName?:@"แก๊สโซฮอล์ 95",obd.fuelPricePerLiter,obd.oilPriceSource?:@"บางจาก / คาลเท็กซ์",obd.oilPriceDate?:@"วันนี้"];
 TRDSettingsMenu *m=[self settingsMenu:@"⛽ ราคาน้ำมันสด (บางจาก / คาลเท็กซ์)" message:msg];
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"⌨️ พิมพ์ราคาน้ำมันเอง (ปัจจุบัน %.2f ฿/L)",obd.fuelPricePerLiter] style:0 handler:^(TRDSettingAction *a){
  UIAlertController *ac=[UIAlertController alertControllerWithTitle:@"กำหนดราคาน้ำมัน (฿/ลิตร)" message:@"ใส่ราคาหน้าปั๊มที่เติม เช่น 30.10 หรือ 38.14" preferredStyle:UIAlertControllerStyleAlert];
  [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){
   tf.keyboardType=UIKeyboardTypeDecimalPad;
   tf.placeholder=@"เช่น 30.10";
   tf.text=[NSString stringWithFormat:@"%.2f",obd.fuelPricePerLiter];
  }];
  [ac addAction:[UIAlertAction actionWithTitle:@"ยกเลิก" style:UIAlertActionStyleCancel handler:nil]];
  [ac addAction:[UIAlertAction actionWithTitle:@"บันทึก" style:UIAlertActionStyleDefault handler:^(UIAlertAction *ok){
   NSString *txt=[ac.textFields.firstObject.text stringByReplacingOccurrencesOfString:@"," withString:@"."];
   double val=[txt doubleValue];
   if(val>=10.0 && val<=120.0){
    [obd setCustomFuelPrice:(CGFloat)val];
    [self syncActiveFuelRateToTripA];
   }
   [self openFuelPriceSettings];
  }]];
  [self presentViewController:ac animated:YES completion:nil];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"➕ เพิ่มราคา +0.10 ฿  →  %.2f ฿/L",obd.fuelPricePerLiter+0.10] style:0 handler:^(TRDSettingAction *a){
  [obd setCustomFuelPrice:obd.fuelPricePerLiter+0.10];
  [self syncActiveFuelRateToTripA];
  [self openFuelPriceSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"➖ ลดราคา -0.10 ฿  →  %.2f ฿/L",obd.fuelPricePerLiter-0.10] style:0 handler:^(TRDSettingAction *a){
  [obd setCustomFuelPrice:obd.fuelPricePerLiter-0.10];
  [self syncActiveFuelRateToTripA];
  [self openFuelPriceSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"➕ เพิ่มราคา +0.50 ฿  →  %.2f ฿/L",obd.fuelPricePerLiter+0.50] style:0 handler:^(TRDSettingAction *a){
  [obd setCustomFuelPrice:obd.fuelPricePerLiter+0.50];
  [self syncActiveFuelRateToTripA];
  [self openFuelPriceSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"➖ ลดราคา -0.50 ฿  →  %.2f ฿/L",obd.fuelPricePerLiter-0.50] style:0 handler:^(TRDSettingAction *a){
  [obd setCustomFuelPrice:obd.fuelPricePerLiter-0.50];
  [self syncActiveFuelRateToTripA];
  [self openFuelPriceSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🔄 ดึงราคาสดออนไลน์ (บางจาก / คาลเท็กซ์)" style:0 handler:^(TRDSettingAction *a){
  [obd fetchLiveOilPricesForce:YES];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
   [self syncActiveFuelRateToTripA];
   [self openFuelPriceSettings];
  });
 }]];
 NSArray *names=@[@"แก๊สโซฮอล์ 95",@"แก๊สโซฮอล์ 91",@"แก๊สโซฮอล์ E20",@"พรีเมียม 95"];
 for(int i=0;i<4;i++){
  NSNumber *p=obd.cachedPrices[@(i)];
  double price=p?[p doubleValue]:0;
  NSString *check=(i==obd.selectedFuelTypeIndex)?@"✓  ":@"    ";
  NSString *title=[NSString stringWithFormat:@"%@⛽ %@ (%.2f ฿/L)",check,names[i],price];
  [m addAction:[TRDSettingAction actionWithTitle:title style:0 handler:^(TRDSettingAction *a){
   [obd selectFuelTypeIndex:i];
   [self syncActiveFuelRateToTripA];
   [self openFuelPriceSettings];
  }]];
 }
 [m addAction:[TRDSettingAction actionWithTitle:@"🚨 ทดสอบแจ้งเตือนน้ำมันใกล้หมด + ค้นหาปั๊ม (Demo)" style:0 handler:^(TRDSettingAction *a){
  [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
  [self testLowFuelWarning];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🔄 Reset Trip A Fuel Counter" style:0 handler:^(TRDSettingAction *a){
  [self resetTripSlot:0];
  [self syncActiveFuelRateToTripA];
  [self openFuelPriceSettings];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"🔄 เชื่อมต่อ OBD2 ใหม่ (%@)",obd.connectionStatus] style:0 handler:^(TRDSettingAction *a){
  [obd forceReconnect];
  [self openFuelPriceSettings];
 }]];
 [self presentSettingsMenu:m];
}

-(void)refreshBrakeStatus{
  if(!self.driveMode) return;
 if(!self.brakeStatusCard)return;
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 UILabel *t=(UILabel *)[self.brakeStatusCard viewWithTag:501];
 UILabel *s=(UILabel *)[self.brakeStatusCard viewWithTag:502];
 if(obd.brakeFluidNormal && obd.absSystemNormal){
  self.brakeStatusCard.backgroundColor=[UIColor colorWithRed:.04 green:.08 blue:.05 alpha:.88];
  self.brakeStatusCard.layer.borderColor=[UIColor colorWithRed:.25 green:.75 blue:.40 alpha:.45].CGColor;
  t.textColor=[UIColor colorWithRed:.35 green:.92 blue:.45 alpha:1];
  t.text=@"🛡️ BRAKE / ABS: NORMAL";
  s.textColor=[UIColor colorWithWhite:.75 alpha:1];
  s.text=[NSString stringWithFormat:@"FLUID: OK • PUMP: %.1f MPa", obd.brakeAccumulatorPressureMPa];
 }else{
  self.brakeStatusCard.backgroundColor=[UIColor colorWithRed:.18 green:.03 blue:.03 alpha:.92];
  self.brakeStatusCard.layer.borderColor=[UIColor colorWithRed:.95 green:.20 blue:.20 alpha:.85].CGColor;
  t.textColor=[UIColor colorWithRed:1.0 green:.30 blue:.30 alpha:1];
  t.text=@"⚠️ BRAKE / ABS: WARNING!";
  s.textColor=[UIColor colorWithRed:1.0 green:.85 blue:.85 alpha:1];
  s.text=[NSString stringWithFormat:@"%@ • PUMP: %.1f MPa", obd.brakeFluidNormal?@"ABS FAULT":@"LOW FLUID", obd.brakeAccumulatorPressureMPa];
 }
}

-(void)openBrakeDiagnosticsMenu{
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 NSString *fluidStr = obd.brakeFluidNormal ? @"✅ ปกติ (ระดับเต็ม MAX)" : @"⚠️ ต่ำกว่าเกณฑ์ (LOW FLUID)";
 NSString *absStr = obd.absSystemNormal ? @"✅ ระบบทำงานปกติ (Ready)" : @"⚠️ ตรวจพบข้อผิดพลาด (DTC)";
 NSString *pumpStr = [NSString stringWithFormat:@"%.1f MPa (เกณฑ์ปกติ 15-20 MPa)", obd.brakeAccumulatorPressureMPa];
 NSString *regenStr = [NSString stringWithFormat:@"%.1f kW (Regenerative Charging)", obd.regenBrakingPowerKW];
 
 NSString *msg=[NSString stringWithFormat:@"ระบบเบรกไฮบริด Toyota Prius ECB:\n• ระดับน้ำมันเบรก: %@\n• ระบบเบรก ABS/VSC: %@\n• แรงดันปั๊มเบรกไฮดรอลิก: %@\n• ชาร์จไฟกลับขณะเบรก: %@",
               fluidStr, absStr, pumpStr, regenStr];
 TRDSettingsMenu *m=[self settingsMenu:@"🛡️ การวินิจฉัยระบบเบรกและ ABS (PRIUS TRD)" message:msg];
 
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"🧪 ทดสอบสลับสถานะเตือนน้ำมันเบรก (%@)", obd.brakeFluidNormal ? @"ปกติ" : @"จำลองเตือน LOW"] style:0 handler:^(TRDSettingAction *a){
  [obd toggleTestBrakeWarning];
  [self refreshBrakeStatus];
  [self openBrakeDiagnosticsMenu];
 }]];
 
 NSString *gearTitle = [NSString stringWithFormat:@"🚗 ทดสอบสลับเกียร์ถอยหลัง R [กล้อง+เสียง] (%@)", obd.isReverseGear ? @"กำลังถอย R" : @"เกียร์ P/D"];
 [m addAction:[TRDSettingAction actionWithTitle:gearTitle style:0 handler:^(TRDSettingAction *a){
  [obd toggleTestReverseGear];
  [self openBrakeDiagnosticsMenu];
 }]];
 
 [m addAction:[TRDSettingAction actionWithTitle:@"🔄 เคลียร์ค่าและรีเซ็ตสถานะปกติ" style:0 handler:^(TRDSettingAction *a){
  if(!obd.brakeFluidNormal)[obd toggleTestBrakeWarning];
  if(obd.isReverseGear)[obd toggleTestReverseGear];
  [self refreshBrakeStatus];
  [self openBrakeDiagnosticsMenu];
 }]];
 
 [m addAction:[TRDSettingAction actionWithTitle:@"🔙 ปิดหน้าต่าง" style:0 handler:^(TRDSettingAction *a){
  [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
 }]];
 
 [self presentSettingsMenu:m];
}

-(void)obdGearChanged:(NSNotification *)note{
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 [self applyGearToUI:obd.currentGear];
 if(obd.isReverseGear){
  [self handleReverseEngaged];
 }else{
  [self handleReverseDisengaged];
  // If already on camera Wi-Fi (192.168.169.x), pre-warm rear stream in standby without touching Hotspot or OBD2
  NSDictionary *netState=[NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/network-state.plist"];
  NSString *ip=[netState[@"address"] isKindOfClass:[NSString class]]?netState[@"address"]:@"";
  if([ip hasPrefix:@"192.168.169."]){
   notify_post("com.codex.h109.prewarm");
  }
 }
}

-(void)handleReverseEngaged{
 if(self.isReverseActive)return;
 self.isReverseActive=YES;
 [[TRDFrontGestureEngine sharedEngine] stop];
 if(!self.mapMode && !self.carplayMode && self.mapWebView){[self teardownMapWebView];}
 [[NSURLCache sharedURLCache] removeAllCachedResponses];
 [self prepareForExternalAppLaunch];
 [@{@"rear": @YES, @"at": [NSDate date], @"fast": @YES} writeToFile:@"/var/mobile/codex-car/reverse-camera.plist" atomically:YES];
 notify_post("com.codex.trd.network.camera");
 notify_post("com.codex.h109.reverse.show");
 [self launchBundleApp:@"com.codex.h109viewer"];
 self.pausedMusicForReverse=NO;
 self.reverseAudioSource=0;
 self.reverseResumeRadioURL=nil;
 self.reverseResumeRadioName=nil;
 NSUInteger revGen=++self.reverseAudioGen;
 if(self.radioPlayer){
  BOOL activelyPlaying=(self.radioPlayer.rate>0.05 ||
                        (![self.song.text hasPrefix:@"[PAUSED]"] && (self.offlinePlaybackActive || self.currentRadioStation.length>0) &&
                         self.radioPlayer.currentItem && self.radioPlayer.currentItem.status!=AVPlayerItemStatusFailed));
  if(activelyPlaying){
   self.pausedMusicForReverse=YES;
   self.reverseAudioSource=self.offlinePlaybackActive?1:2;
   self.reverseResumeRadioURL=self.currentRadioURL;
   self.reverseResumeRadioName=self.currentRadioStation;
   [self.radioPlayer pause];
   [[TRDOBDClient sharedClient] obdLog:@"REVERSE paused in-app audio (src=%ld)",(long)self.reverseAudioSource];
  }
  self.radioPlayer.volume=0.0f;
  [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
 }else{
  BOOL cachedPlaying=(self.mediaRate>0.05);
  if(cachedPlaying){
   self.pausedMusicForReverse=YES;
   self.reverseAudioSource=[self isYouTubeMediaActive]?3:4;
   if(self.reverseAudioSource==3){
    notify_post("com.codex.trd.youtube.pause");
   }else{
    notify_post("com.codex.trd.music.pause");
    TRDSendMediaRemoteExternal(1,nil);
   }
   [[TRDOBDClient sharedClient] obdLog:@"REVERSE paused external audio (src=%ld cachedRate=%.2f)",(long)self.reverseAudioSource,self.mediaRate];
  }else{
   // Backgrounded CarDash may have stale self.mediaRate == 0; query live MediaRemote rate + owner PID now.
   void (*mrInfo)(dispatch_queue_t,void (^)(CFDictionaryRef))=dlsym(RTLD_DEFAULT,"MRMediaRemoteGetNowPlayingInfo");
   void (*mrOwner)(dispatch_queue_t,void (^)(int))=dlsym(RTLD_DEFAULT,"MRMediaRemoteGetNowPlayingApplicationPID");
   BOOL otherAudio=[AVAudioSession sharedInstance].otherAudioPlaying;
   if(mrInfo){
    __weak typeof(self) weakSelf=self;
    mrInfo(dispatch_get_main_queue(),^(CFDictionaryRef raw){
     Dashboard *v=weakSelf;
     if(!v || v.reverseAudioGen!=revGen || !v.isReverseActive || v.pausedMusicForReverse)return;
     NSDictionary *info=[(__bridge id)raw isKindOfClass:[NSDictionary class]]?(__bridge id)raw:nil;
     double liveRate=[info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] respondsToSelector:@selector(doubleValue)]?[info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue]:0.0;
     if(liveRate>0.05 || otherAudio){
      void (^applyPause)(NSInteger)=^(NSInteger detectedSrc){
       if(v.reverseAudioGen!=revGen || !v.isReverseActive || v.pausedMusicForReverse)return;
       v.pausedMusicForReverse=YES;
       v.reverseAudioSource=detectedSrc;
       if(detectedSrc==3){
        notify_post("com.codex.trd.youtube.pause");
       }else{
        notify_post("com.codex.trd.music.pause");
        TRDSendMediaRemoteExternal(1,nil);
       }
       [[TRDOBDClient sharedClient] obdLog:@"REVERSE paused live external audio (src=%ld liveRate=%.2f other=%d)",(long)detectedSrc,liveRate,otherAudio?1:0];
      };
      if(mrOwner){
       mrOwner(dispatch_get_main_queue(),^(int pid){
        NSInteger detectedSrc=[v isYouTubeMediaActive]?3:4;
        if(pid>0 && pid!=getpid()){
         int (*pathfn)(int,void *,uint32_t)=dlsym(RTLD_DEFAULT,"proc_pidpath");
         char path[4096];path[0]=0;
         if(pathfn && pathfn(pid,path,sizeof(path))>0){
          NSString *proc=[[NSString stringWithUTF8String:path] lastPathComponent];
          if([proc isEqualToString:@"YTNine"])detectedSrc=3;
          else if([proc isEqualToString:@"LegacyMusic"])detectedSrc=4;
         }
        }
        applyPause(detectedSrc);
       });
      }else{
       applyPause([v isYouTubeMediaActive]?3:4);
      }
     }
    });
   }
  }
 }
 [self.reverseBeepTimer invalidate];
 self.reverseBeepTimer=nil;
 BOOL singleBeepOnly = ([TRDOBDClient sharedClient].reverseBeepMode == 1);
 if(!singleBeepOnly){
  self.reverseBeepTimer=[NSTimer scheduledTimerWithTimeInterval:0.85 target:self selector:@selector(playReverseBeep) userInfo:nil repeats:YES];
 }
 [self playReverseBeep];
}

-(void)resumeAudioAfterReverseWithGen:(NSUInteger)gen srcKind:(NSInteger)srcKind attempt:(NSInteger)attempt{
 if(gen!=self.reverseAudioGen || self.isReverseActive || srcKind<=0)return;
 if(srcKind==1 || srcKind==2){
  if(!self.radioPlayer){
   if(srcKind==2 && self.reverseResumeRadioURL.length && attempt>=1){
    [self playRadio:self.reverseResumeRadioURL name:self.reverseResumeRadioName?:@"Live Radio"];
   }
   return;
  }
  AVAudioSession *sess=[AVAudioSession sharedInstance];
  [sess setCategory:AVAudioSessionCategoryPlayback error:nil];
  [sess setActive:YES error:nil];
  self.radioPlayer.volume=1.0f;
  AVPlayerItemStatus st=self.radioPlayer.currentItem?self.radioPlayer.currentItem.status:AVPlayerItemStatusUnknown;
  if(srcKind==2 && (st==AVPlayerItemStatusFailed || (attempt>=1 && self.radioPlayer.rate<=0.05)) && self.reverseResumeRadioURL.length){
   [[TRDOBDClient sharedClient] obdLog:@"REVERSE restarting radio stream (attempt=%ld status=%ld)",(long)attempt,(long)st];
   [self playRadio:self.reverseResumeRadioURL name:self.reverseResumeRadioName?:@"Live Radio"];
  }else if(self.radioPlayer.rate<=0.05){
   [self.radioPlayer play];
   [[TRDOBDClient sharedClient] obdLog:@"REVERSE resumed in-app audio (src=%ld rate=%.2f attempt=%ld)",(long)srcKind,self.radioPlayer.rate,(long)attempt];
  }
  [self refreshNowPlaying];
  [self refreshTransportState];
  [self refreshMini];
  if(attempt<3){
   NSTimeInterval waitSec=(srcKind==2)?2.0:1.1;
   __weak typeof(self) weakSelf=self;
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(waitSec*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
    Dashboard *v=weakSelf;
    if(!v || v.reverseAudioGen!=gen || v.isReverseActive)return;
    if(!v.radioPlayer || v.radioPlayer.rate<=0.05 || (v.radioPlayer.currentItem && v.radioPlayer.currentItem.status==AVPlayerItemStatusFailed)){
     [v resumeAudioAfterReverseWithGen:gen srcKind:srcKind attempt:attempt+1];
    }
   });
  }
  return;
 }

 // External app (3=YouTube, 4=audioNINJA/MediaRemote): release CarDash audio session focus cleanly first
 [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
 if(attempt==0){
  if(srcKind==3){
   notify_post("com.codex.trd.youtube.play");
  }else{
   notify_post("com.codex.trd.music.play");
   TRDSendMediaRemoteExternal(0,nil);
  }
  [[TRDOBDClient sharedClient] obdLog:@"REVERSE resume posted (src=%ld attempt=0)",(long)srcKind];
 }
 if(attempt<3){
  NSTimeInterval delay=(attempt==0)?1.4:1.8;
  __weak typeof(self) weakSelf=self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
   Dashboard *v=weakSelf;
   if(!v || v.reverseAudioGen!=gen || v.isReverseActive)return;
   void (*mrInfo)(dispatch_queue_t,void (^)(CFDictionaryRef))=dlsym(RTLD_DEFAULT,"MRMediaRemoteGetNowPlayingInfo");
   if(!mrInfo){
    return;
   }
   mrInfo(dispatch_get_main_queue(),^(CFDictionaryRef raw){
    if(v.reverseAudioGen!=gen || v.isReverseActive)return;
    NSDictionary *info=[(__bridge id)raw isKindOfClass:[NSDictionary class]]?(__bridge id)raw:nil;
    double rate=[info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] respondsToSelector:@selector(doubleValue)]?[info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue]:0.0;
    if(rate<=0.05){
     if(srcKind==3){
      notify_post("com.codex.trd.youtube.play");
     }else{
      notify_post("com.codex.trd.music.play");
      TRDSendMediaRemoteExternal(0,nil);
     }
     [[TRDOBDClient sharedClient] obdLog:@"REVERSE retry resume (src=%ld attempt=%ld rate=%.2f)",(long)srcKind,(long)(attempt+1),rate];
     [v resumeAudioAfterReverseWithGen:gen srcKind:srcKind attempt:attempt+1];
    }
   });
  });
 }
}

-(void)handleReverseDisengaged{
 if(!self.isReverseActive)return;
 self.isReverseActive=NO;
 [[NSFileManager defaultManager] removeItemAtPath:@"/var/mobile/codex-car/reverse-camera.plist" error:nil];
 [self.reverseBeepTimer invalidate];
 self.reverseBeepTimer=nil;
 if(self.radioPlayer){
  self.radioPlayer.volume=1.0f;
 }else if(self.ownsSpeechAudioSession){
  self.ownsSpeechAudioSession=NO;
  [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
 }
 NSUInteger rGen=++self.reverseAudioGen;
 BOOL shouldResume=self.pausedMusicForReverse;
 NSInteger srcKind=self.reverseAudioSource;
 self.pausedMusicForReverse=NO;
 if(srcKind<=0 && shouldResume){
  srcKind=self.radioPlayer?(self.offlinePlaybackActive?1:2):([self isYouTubeMediaActive]?3:4);
 }
 notify_post("com.codex.trd.network.internet.force");
 [self homePage];
 [self launchBundleApp:@"com.codex.cardash"];
 [[TRDFrontGestureEngine sharedEngine] startIfEnabled];
 if(shouldResume && srcKind>0){
  gTRDReverseDisengagedAt = [NSProcessInfo processInfo].systemUptime;
  gTRDReversePendingSrc = srcKind;
  __weak typeof(self) weakSelf=self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.18*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
   [weakSelf resumeAudioAfterReverseWithGen:rGen srcKind:srcKind attempt:0];
  });
 }
}

-(void)evaluateSpeedSensitiveVolume:(CGFloat)speedKmh obdLive:(BOOL)obdLive{
 static NSInteger sASLStep = 0;
 static BOOL sDidAutoResumeTrip = NO;
 static NSInteger sLastAutoNightSlot = -1;
 static NSInteger sAutoNightTick = 0;
 // 0. Auto Day/Night Schedule (18:00 sharp -> NIGHT Mode, 06:00 sharp -> DAY Mode)
 if(sLastAutoNightSlot < 0 || (++sAutoNightTick % 10 == 0)){
  NSInteger hrNow = [[NSCalendar currentCalendar] component:NSCalendarUnitHour fromDate:[NSDate date]];
  NSInteger curSlot = (hrNow >= 18 || hrNow < 6) ? 1 : 0;
  if(curSlot != sLastAutoNightSlot){
   sLastAutoNightSlot = curSlot;
   if(curSlot == 1 && !self.nightMode){ [self toggleNight]; }
   else if(curSlot == 0 && self.nightMode){ [self toggleNight]; }
  }
 }
 NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
 // 1. Speed-Sensitive Volume (ASL: 0=<60, +1=60-95, +2=>=95 km/h with hysteresis)
 if(![ud boolForKey:@"TRD_ASL_DISABLED"] && !self.isReverseActive){
  NSInteger nextStep = sASLStep;
  if(speedKmh >= 95.0) nextStep = 2;
  else if(speedKmh >= 60.0) nextStep = (sASLStep == 2 && speedKmh >= 85.0) ? 2 : 1;
  else if(speedKmh < 50.0) nextStep = 0;
  if(nextStep != sASLStep){
   float delta = (float)(nextStep - sASLStep) * 0.05f;
   Class avsc = NSClassFromString(@"AVSystemController");
   if(avsc && [avsc respondsToSelector:@selector(sharedAVSystemController)]){
    id ctrl = [avsc performSelector:@selector(sharedAVSystemController)];
    SEL getSel = NSSelectorFromString(@"getVolume:forCategory:");
    SEL setSel = NSSelectorFromString(@"setVolumeTo:forCategory:");
    if(ctrl && [ctrl respondsToSelector:getSel] && [ctrl respondsToSelector:setSel]){
     float curVol = 0.5f;
     BOOL (*getFn)(id, SEL, float *, NSString *) = (BOOL (*)(id, SEL, float *, NSString *))[ctrl methodForSelector:getSel];
     BOOL (*setFn)(id, SEL, float, NSString *) = (BOOL (*)(id, SEL, float, NSString *))[ctrl methodForSelector:setSel];
     if(getFn(ctrl, getSel, &curVol, @"Audio/Video")){
      float newVol = fminf(0.98f, fmaxf(0.15f, curVol + delta));
      setFn(ctrl, setSel, newVol, @"Audio/Video");
     }
    }
   }
   sASLStep = nextStep;
  }
 }
 // 2. Auto-Resume Last Song on Engine Start (once per trip when internet ready)
 if(!sDidAutoResumeTrip && ![ud boolForKey:@"TRD_AUTORESUME_DISABLED"] && !self.isReverseActive && (obdLive || self.carSessionConfirmed)){
  if(self.mediaRate <= 0.05 && !self.radioPlayer){
   NSDictionary *ns = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/network-state.plist"];
   if([ns[@"mode"] isEqualToString:@"internet"] && [ns[@"phase"] isEqualToString:@"ready"]){
    sDidAutoResumeTrip = YES;
    notify_post("com.codex.trd.music.play");
    TRDSendMediaRemoteExternal(0, nil);
    // Cold-start fallback: if audioNINJA was evicted from RAM overnight, relaunch last played song after 2.5s!
    __weak typeof(self) wSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
     Dashboard *s2 = wSelf;
     if(!s2 || s2.isReverseActive || s2.radioPlayer || s2.mediaRate > 0.05) return;
     NSString *lastTitle = nil;
     NSString *lastArtist = nil;
     NSArray *rec = [NSArray arrayWithContentsOfFile:@"/var/mobile/codex-car/music-recent.plist"];
     if([rec isKindOfClass:[NSArray class]] && rec.count > 0 && [rec.firstObject isKindOfClass:[NSDictionary class]]){
      lastTitle = rec.firstObject[@"title"];
      lastArtist = rec.firstObject[@"artist"];
     }
     if(!lastTitle.length){
      NSDictionary *qd = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/last-queue.plist"];
      NSArray *trs = [qd[@"tracks"] isKindOfClass:[NSArray class]] ? qd[@"tracks"] : nil;
      NSInteger qi = [qd[@"index"] isKindOfClass:[NSNumber class]] ? [qd[@"index"] integerValue] : 0;
      if(trs.count > 0 && qi >= 0 && qi < (NSInteger)trs.count && [trs[qi] isKindOfClass:[NSDictionary class]]){
       lastTitle = trs[qi][@"title"];
       lastArtist = trs[qi][@"artist"];
      }
     }
     if(lastTitle.length > 0){
      NSString *q = (lastArtist.length > 0 && ![lastArtist isEqualToString:@"audioNINJA"]) ? [NSString stringWithFormat:@"%@ %@", lastTitle, lastArtist] : lastTitle;
      [s2 musicDeckPlayQuery:q displayTitle:lastTitle];
     }
    });
   }
  } else {
   sDidAutoResumeTrip = YES;
  }
 }
}

-(void)dismissRemoteQRPopup{
 UIView *host = self.view.window ?: self.view;
 UIView *ov = [host viewWithTag:9751];
 if(ov)[ov removeFromSuperview];
}

-(void)showRemoteQRPopup{
 UIView *host = self.view.window ?: self.view;
 [[host viewWithTag:9751] removeFromSuperview];
 NSDictionary *ns = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/network-state.plist"];
 NSString *ip = [ns[@"address"] isKindOfClass:[NSString class]] ? ns[@"address"] : @"";
 NSString *ssid = [ns[@"actualSSID"] isKindOfClass:[NSString class]] ? ns[@"actualSSID"] : @"Wi-Fi";
 NSString *urlStr = ip.length ? [NSString stringWithFormat:@"http://%@", ip] : @"http://cardash-2.local";

 UIView *ov = [[UIView alloc] initWithFrame:host.bounds];
 ov.tag = 9751;
 ov.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.78];
 ov.layer.zPosition = 99997;
 [ov addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissRemoteQRPopup)]];
 [host addSubview:ov];

 CGFloat cw = 360.0, ch = 410.0;
 UIView *card = [[UIView alloc] initWithFrame:CGRectMake((ov.bounds.size.width - cw)*0.5, (ov.bounds.size.height - ch)*0.5, cw, ch)];
 card.backgroundColor = [UIColor colorWithRed:0.05 green:0.07 blue:0.11 alpha:0.97];
 card.layer.cornerRadius = 24.0;
 card.layer.borderWidth = 1.1;
 card.layer.borderColor = [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:0.45].CGColor;
 [ov addSubview:card];

 UILabel *hdr = [[UILabel alloc] initWithFrame:CGRectMake(20, 18, cw - 40, 24)];
 hdr.text = @"MOBILE REMOTE • SCAN QR";
 hdr.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightHeavy];
 hdr.textColor = [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:1.0];
 hdr.textAlignment = NSTextAlignmentCenter;
 [card addSubview:hdr];

 UIView *qrWrap = [[UIView alloc] initWithFrame:CGRectMake((cw - 224)*0.5, 56, 224, 224)];
 qrWrap.backgroundColor = [UIColor whiteColor];
 qrWrap.layer.cornerRadius = 16.0;
 [card addSubview:qrWrap];

 UIImageView *qrIv = [[UIImageView alloc] initWithFrame:CGRectMake(12, 12, 200, 200)];
 qrIv.layer.magnificationFilter = kCAFilterNearest;
 Class ciFilterCls = NSClassFromString(@"CIFilter");
 if(ciFilterCls){
  id filter = [ciFilterCls performSelector:NSSelectorFromString(@"filterWithName:") withObject:@"CIQRCodeGenerator"];
  if(filter){
   [filter setValue:[urlStr dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
   [filter setValue:@"M" forKey:@"inputCorrectionLevel"];
   CIImage *ciImg = [filter valueForKey:@"outputImage"];
   if(ciImg){
    CIContext *ctx = [CIContext contextWithOptions:nil];
    CGImageRef cgImg = [ctx createCGImage:ciImg fromRect:ciImg.extent];
    if(cgImg){
     qrIv.image = [UIImage imageWithCGImage:cgImg];
     CGImageRelease(cgImg);
    }
   }
  }
 }
 [qrWrap addSubview:qrIv];

 UILabel *ipLbl = [[UILabel alloc] initWithFrame:CGRectMake(16, 294, cw - 32, 30)];
 ipLbl.text = urlStr;
 ipLbl.font = [UIFont monospacedDigitSystemFontOfSize:20.0 weight:UIFontWeightHeavy];
 ipLbl.textColor = [UIColor whiteColor];
 ipLbl.textAlignment = NSTextAlignmentCenter;
 ipLbl.adjustsFontSizeToFitWidth = YES;
 [card addSubview:ipLbl];

 UILabel *subLbl = [[UILabel alloc] initWithFrame:CGRectMake(16, 326, cw - 32, 22)];
 subLbl.text = [NSString stringWithFormat:@"Wi-Fi: %@  •  ส่องกล้องมือถือเปิดรีโมททันที", ssid.length ? ssid : @"--"];
 subLbl.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
 subLbl.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
 subLbl.textAlignment = NSTextAlignmentCenter;
 [card addSubview:subLbl];

 UIButton *closeB = [UIButton buttonWithType:UIButtonTypeCustom];
 closeB.frame = CGRectMake((cw - 120)*0.5, 358, 120, 36);
 closeB.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
 closeB.layer.cornerRadius = 18.0;
 [closeB setTitle:@"ปิด (CLOSE)" forState:UIControlStateNormal];
 [closeB setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
 closeB.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightBold];
 [closeB addTarget:self action:@selector(dismissRemoteQRPopup) forControlEvents:UIControlEventTouchUpInside];
 [card addSubview:closeB];
}

-(void)playReverseBeep{
 AudioServicesPlaySystemSound(1057);
}

-(void)topAuxPillTapped{
 if(self.driveMode)[self openHybridDiagnosticsMenu];
 else [self voiceLanguageSettings];
}

-(void)updateDrive12VPill{
 if(!self.driveMode || !self.thaiVoicePill || self.thaiVoicePill.hidden) return;
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 double v12 = obd.auxBatteryVoltage;
 NSString *title = [NSString stringWithFormat:@"12V: %.2fV", v12];
 if(![self.thaiVoicePill.currentTitle isEqualToString:title]){
  [self.thaiVoicePill setTitle:title forState:UIControlStateNormal];
 }
 NSInteger band = (v12 > 0.5 && v12 < 12.1) ? 0 : (v12 >= 13.4 ? 2 : 1);
 if(self.thaiVoicePill.tag != 900 + band){
  self.thaiVoicePill.tag = 900 + band;
  UIColor *fg = (band == 0) ? [UIColor colorWithRed:1.0 green:0.35 blue:0.35 alpha:1.0]
                            : ((band == 2) ? [UIColor colorWithRed:0.30 green:0.98 blue:0.58 alpha:1.0]
                                           : [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:1.0]);
  [self.thaiVoicePill setImage:TRDGlassIcon(23, 20.0, fg) forState:UIControlStateNormal];
  self.thaiVoicePill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
  [self.thaiVoicePill setTitleColor:fg forState:UIControlStateNormal];
  self.thaiVoicePill.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.13].CGColor;
 }
}

-(void)refreshCarPlayTelemetryWidget:(TRDOBDClient *)obd{
 if(self.carplayTelemetryWidget && self.carplayTelemetryWidget.hvPowerTrack){
  double hvKw = (obd.isConnected && obd.hvPackVoltage > 50.0) ? ((obd.hvPackVoltage * obd.hvPackCurrent) / 1000.0) : 0.0;
  CGFloat halfW = 122.0;
  CGFloat frac = (CGFloat)fmin(1.0, fabs(hvKw) / 25.0);
  if(hvKw < -0.5){
   CGFloat fw = MAX(6.0, halfW * frac);
   self.carplayTelemetryWidget.hvPowerFill.frame = CGRectMake(halfW - fw, 0, fw, 6);
   self.carplayTelemetryWidget.hvPowerFill.backgroundColor = [UIColor colorWithRed:0.18 green:0.92 blue:0.48 alpha:1.0];
   self.carplayTelemetryWidget.hvPowerLabel.textColor = [UIColor colorWithRed:0.25 green:0.95 blue:0.55 alpha:1.0];
   self.carplayTelemetryWidget.hvPowerLabel.text = [NSString stringWithFormat:@"CHG %.1f kW", fabs(hvKw)];
  } else if(hvKw > 12.0){
   CGFloat fw = MAX(6.0, halfW * frac);
   self.carplayTelemetryWidget.hvPowerFill.frame = CGRectMake(halfW, 0, fw, 6);
   self.carplayTelemetryWidget.hvPowerFill.backgroundColor = [UIColor colorWithRed:1.0 green:0.28 blue:0.32 alpha:1.0];
   self.carplayTelemetryWidget.hvPowerLabel.textColor = [UIColor colorWithRed:1.0 green:0.42 blue:0.44 alpha:1.0];
   self.carplayTelemetryWidget.hvPowerLabel.text = [NSString stringWithFormat:@"PWR %.1f kW", hvKw];
  } else {
   CGFloat fw = (hvKw > 0.3) ? MAX(6.0, halfW * frac) : 0.0;
   self.carplayTelemetryWidget.hvPowerFill.frame = CGRectMake(halfW, 0, fw, 6);
   self.carplayTelemetryWidget.hvPowerFill.backgroundColor = [UIColor colorWithRed:0.15 green:0.90 blue:1.0 alpha:1.0];
   self.carplayTelemetryWidget.hvPowerLabel.textColor = [UIColor colorWithRed:0.20 green:0.90 blue:1.0 alpha:1.0];
   self.carplayTelemetryWidget.hvPowerLabel.text = [NSString stringWithFormat:@"EV %.1f kW", MAX(0.0, hvKw)];
  }
 }
 if(!self.carplayTelemetryWidget || !self.carplayMode || self.carplayGridMode) return;
 if(self.carplayTelemetryWidget.batteryStatusLabel){
  NSString *batTxt = [NSString stringWithFormat:@"%.0f%% (EV READY)", obd.hybridBatterySOC];
  if(![self.carplayTelemetryWidget.batteryStatusLabel.text isEqualToString:batTxt])
   self.carplayTelemetryWidget.batteryStatusLabel.text = batTxt;
 }
 if(self.carplayTelemetryWidget.thermalsRowLabel){
  NSString *openDoors = TRDOpenDoorsSummary(obd.doorSensorsLive, obd.doorFrontLeftOpen, obd.doorFrontRightOpen, obd.doorRearLeftOpen, obd.doorRearRightOpen, obd.trunkOpen);
  NSString *thmTxt = (openDoors.length > 0)
   ? [NSString stringWithFormat:@"🚨 ประตูเปิด: %@ • 12V: %.2fV", openDoors, obd.auxBatteryVoltage]
   : [NSString stringWithFormat:@"Coolant: %.0f°C • INV: %.0f°C • 12V: %.2fV", obd.coolantTempC, obd.inverterTempC, obd.auxBatteryVoltage];
  self.carplayTelemetryWidget.thermalsRowLabel.textColor = (openDoors.length > 0)
   ? [UIColor colorWithRed:1.0 green:0.42 blue:0.42 alpha:1.0]
   : [UIColor colorWithWhite:0.86 alpha:1.0];
  if(![self.carplayTelemetryWidget.thermalsRowLabel.text isEqualToString:thmTxt])
   self.carplayTelemetryWidget.thermalsRowLabel.text = thmTxt;
 }
 if(self.carplayTelemetryWidget.batteryBarTrack && self.carplayTelemetryWidget.batteryBarFill){
  CGFloat cpPct = MAX(0.0, MIN(1.0, obd.hybridBatterySOC / 100.0));
  CGRect tf = self.carplayTelemetryWidget.batteryBarTrack.bounds;
  CGRect targetFrame = CGRectMake(0, 0, tf.size.width * cpPct, tf.size.height);
  if(!CGRectEqualToRect(self.carplayTelemetryWidget.batteryBarFill.frame, targetFrame))
   self.carplayTelemetryWidget.batteryBarFill.frame = targetFrame;
 }
}

 -(void)cycleHomeWidgetMode{
 NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
 NSInteger cur = ([ud integerForKey:@"TRDHomeWidgetMode"] + 1) % 3;
 [ud setInteger:cur forKey:@"TRDHomeWidgetMode"];
 [ud synchronize];
 [self refreshLiveOBDDashboard];
}
-(void)cycleDriveWidgetMode{
 NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
 NSInteger cur = ([ud integerForKey:@"TRDDriveWidgetMode"] + 1) % 3;
 [ud setInteger:cur forKey:@"TRDDriveWidgetMode"];
 [ud synchronize];
 [self refreshLiveOBDDashboard];
}
-(void)showGestureToast:(NSString *)msg{
 UIView *hud = [self ensureVoiceHudPopup];
 UILabel *lbl = (UILabel *)[hud viewWithTag:956];
 if(lbl) lbl.text = msg;
 hud.hidden = NO;
 hud.alpha = 1.0;
 [[hud superview] bringSubviewToFront:hud];
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
  if(lbl && [lbl.text isEqualToString:msg]){
   hud.hidden = YES;
  }
 });
}
-(void)voiceMusicTapped{
 if(!self.voiceListening){
  [self toggleVoiceCommand];
 }
}
-(void)refreshLiveOBDDashboard{
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 if(self.carplayMode || self.mapMode || self.focused){
  if(self.carplayMode)[self refreshCarPlayTelemetryWidget:obd];
  if(self.mapMode && self.obdStatusPill){
   NSString *obdT = obd.isConnected ? @"OBD2 LIVE" : @"OBD2 SCAN";
   UIColor *obdTint = obd.isConnected ? [UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] : [UIColor colorWithRed:1.0 green:0.78 blue:0.30 alpha:1.0];
   if(![[self.obdStatusPill titleForState:UIControlStateNormal] isEqualToString:obdT]){
    [self.obdStatusPill setImage:TRDGlassIcon(26, 20.0, obdTint) forState:UIControlStateNormal];
    self.obdStatusPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
    [self.obdStatusPill setTitle:obdT forState:UIControlStateNormal];
    [self.obdStatusPill setTitleColor:obdTint forState:UIControlStateNormal];
    self.obdStatusPill.backgroundColor = obd.isConnected
     ? [UIColor colorWithRed:0.04 green:0.22 blue:0.12 alpha:0.95]
     : [UIColor colorWithRed:0.14 green:0.09 blue:0.04 alpha:0.95];
   }
  }
  return;
 }
 [self applyGearToUI:obd.currentGear];
 [self updateDrive12VPill];

 // 1. Lightweight Door-Ajar Moving Safety Alert (chimes via car BT/AUX or iPad speaker ONLY when in D/R or >=5 km/h)
 {
  BOOL anyDoorOpen = obd.doorSensorsLive && (obd.doorFrontLeftOpen || obd.doorFrontRightOpen || obd.doorRearLeftOpen || obd.doorRearRightOpen || obd.trunkOpen);
  double spdNow = obd.isConnected ? obd.currentSpeedKmh : ((self.fix && self.fix.speed >= 0) ? self.fix.speed * 3.6 : 0.0);
  BOOL inDriveOrMoving = (spdNow >= 5.0) || [obd.currentGear isEqualToString:@"D"] || [obd.currentGear isEqualToString:@"R"];
  static NSTimeInterval sLastDoorChimeAt = 0;
  NSTimeInterval nowUpD = [NSProcessInfo processInfo].systemUptime;
  if(anyDoorOpen && inDriveOrMoving && (nowUpD - sLastDoorChimeAt) >= 6.0){
   sLastDoorChimeAt = nowUpD;
   AudioServicesPlaySystemSound(1052);
  }
 }

 // 2. Lightweight Coffee-Break Attention Reminder (2h continuous driving, 0% extra CPU)
 {
  static double sNextBreakSec = 7200.0;
  double tripSec = self.trip ? self.trip.seconds : 0.0;
  double spdNowB = obd.isConnected ? obd.currentSpeedKmh : ((self.fix && self.fix.speed >= 0) ? self.fix.speed * 3.6 : 0.0);
  if(tripSec < 60.0){
   sNextBreakSec = 7200.0;
  } else if(tripSec >= sNextBreakSec && spdNowB >= 10.0){
   NSInteger hrs = (NSInteger)(sNextBreakSec / 3600.0);
   sNextBreakSec += 7200.0;
   AudioServicesPlaySystemSound(1008);
   UILabel *toast = (UILabel *)[self.view viewWithTag:945];
   if(!toast){
    toast = [[UILabel alloc]initWithFrame:CGRectMake((self.view.bounds.size.width - 420.0) * 0.5, 58.0, 420.0, 36.0)];
    toast.tag = 945;
    toast.backgroundColor = [UIColor colorWithRed:0.12 green:0.08 blue:0.02 alpha:0.94];
    toast.layer.cornerRadius = 18.0;
    toast.clipsToBounds = YES;
    toast.layer.borderWidth = 1.4;
    toast.layer.borderColor = [UIColor colorWithRed:1.0 green:0.75 blue:0.20 alpha:0.90].CGColor;
    toast.textColor = [UIColor colorWithRed:1.0 green:0.92 blue:0.65 alpha:1.0];
    toast.font = [UIFont boldSystemFontOfSize:13.5];
    toast.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:toast];
   }
   toast.text = [NSString stringWithFormat:@"☕ ขับต่อเนื่องครบ %ld ชม. แล้ว — แนะนำแวะพักสายตา", (long)hrs];
   toast.hidden = NO;
   toast.alpha = 1.0;
   [self.view bringSubviewToFront:toast];
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    UIView *t = [self.view viewWithTag:945];
    if(t) t.hidden = YES;
   });
  }
 }

 // Update Top-Bar Connectivity Status Pill (Wi-Fi/Hotspot + Bluetooth/Audio Output) + Auto-refresh live oil prices when online
 UIButton *connPill = (UIButton *)[self.view viewWithTag:910];
 if(connPill){
  NSString *wifi = (self.statusWiFi.length && ![self.statusWiFi isEqualToString:@"NO NETWORK"]) ? self.statusWiFi : nil;
  if(!wifi){
   static NSString *sBrokerSSID = nil;
   static NSTimeInterval sBrokerReadAt = 0;
   NSTimeInterval nowUpR = [NSProcessInfo processInfo].systemUptime;
   if(sBrokerReadAt == 0 || (nowUpR - sBrokerReadAt) >= 2.0){
    sBrokerReadAt = nowUpR;
    NSDictionary *nst = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/network-state.plist"];
    NSString *act = [nst[@"actualSSID"] isKindOfClass:[NSString class]] ? nst[@"actualSSID"] : nil;
    NSString *adr = [nst[@"address"] isKindOfClass:[NSString class]] ? nst[@"address"] : nil;
    sBrokerSSID = (act.length && adr.length) ? act : nil;
   }
   wifi = sBrokerSSID;
  }
  BOOL isCamWifi = (wifi && ([wifi localizedCaseInsensitiveContainsString:@"H109"] || [wifi localizedCaseInsensitiveContainsString:@"H108"]));
  NSString *wifiShort = wifi ? (wifi.length > 10 ? [wifi substringToIndex:10] : wifi) : @"NO WIFI";
  NSString *audioShort = self.audioOutputShort.length ? self.audioOutputShort : @"SPEAKER";
  NSString *btPrefix = ([audioShort isEqualToString:@"CAR BT"] || [audioShort isEqualToString:@"BLUETOOTH"]) ? @"🎧" : @"🔊";
  NSString *connTitle = [NSString stringWithFormat:@"📶 %@ • %@ %@", wifiShort, btPrefix, audioShort];
  if(![[connPill titleForState:UIControlStateNormal] isEqualToString:connTitle]){
   [connPill setTitle:connTitle forState:UIControlStateNormal];
   UIColor *tint = !wifi
    ? [UIColor colorWithRed:1.0 green:0.55 blue:0.30 alpha:1.0]
    : (isCamWifi ? [UIColor colorWithRed:0.25 green:0.90 blue:1.0 alpha:1.0]
                 : [UIColor colorWithRed:0.28 green:0.98 blue:0.60 alpha:1.0]);
   [connPill setTitleColor:tint forState:UIControlStateNormal];
   connPill.layer.borderColor = [tint colorWithAlphaComponent:0.45].CGColor;
  }
  // Auto-refresh live PTT/BCP oil price every 6 hours whenever online
  static NSTimeInterval sLastOilFetchAt = 0;
  NSTimeInterval nowUp = [NSProcessInfo processInfo].systemUptime;
  if(wifi && !isCamWifi && (sLastOilFetchAt == 0 || (nowUp - sLastOilFetchAt) > 21600.0)){
   sLastOilFetchAt = nowUp;
   [obd fetchLiveOilPrices];
  }
 }

 // Top OBD status pill
 if(self.obdStatusPill){
  NSString *obdT = obd.isConnected ? @"OBD2 LIVE" : @"OBD2 SCAN";
  UIColor *obdTint = obd.isConnected ? [UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] : [UIColor colorWithRed:1.0 green:0.78 blue:0.30 alpha:1.0];
  if(![[self.obdStatusPill titleForState:UIControlStateNormal] isEqualToString:obdT]){
   [self.obdStatusPill setImage:TRDGlassIcon(26, 20.0, obdTint) forState:UIControlStateNormal];
   self.obdStatusPill.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
   [self.obdStatusPill setTitle:obdT forState:UIControlStateNormal];
   [self.obdStatusPill setTitleColor:obdTint forState:UIControlStateNormal];
   self.obdStatusPill.backgroundColor = obd.isConnected
    ? [UIColor colorWithRed:0.04 green:0.22 blue:0.12 alpha:0.95]
    : [UIColor colorWithRed:0.14 green:0.09 blue:0.04 alpha:0.95];
  }
 }

 // Left Card 2: Multi-Mode Tap-to-Switch Cockpit Widget (0=AI Eco, 1=Thermal/A7 Guard, 2=Quick Shortcuts)
 if(self.homeAiEcoCard){
  NSInteger wMode = [[NSUserDefaults standardUserDefaults] integerForKey:@"TRDHomeWidgetMode"] % 3;
  UILabel *ecoH = (UILabel *)[self.homeAiEcoCard viewWithTag:501];
  UILabel *ecoS = (UILabel *)[self.homeAiEcoCard viewWithTag:502];
  UILabel *ecoD = (UILabel *)[self.homeAiEcoCard viewWithTag:503];
  for(int qi=0; qi<3; qi++){
   UIView *qb = [self.homeAiEcoCard viewWithTag:510 + qi];
   if(qb) qb.hidden = (wMode != 2);
  }
  if(ecoS) ecoS.hidden = (wMode == 2);
  if(ecoD) ecoD.hidden = (wMode == 2);
  if(wMode == 0){
   NSInteger ecoVal = self.ecoScore > 0 ? self.ecoScore : 96;
   NSString *grade = (ecoVal >= 90) ? @"A+" : (ecoVal >= 80) ? @"A" : (ecoVal >= 70) ? @"B" : @"C";
   if(ecoH){
    ecoH.textColor = [UIColor colorWithRed:.35 green:.95 blue:.50 alpha:1];
    NSString *t = (obd.regenBrakingPowerKW > 0.2)
     ? [NSString stringWithFormat:@"🌱 AI ECO COACH ▾ • +%.1fkW", obd.regenBrakingPowerKW]
     : [NSString stringWithFormat:@"🌱 AI ECO COACH ▾ • %@", (obd.engineRPM > 100 ? @"HYBRID" : @"EV")];
    if(![ecoH.text isEqualToString:t]) ecoH.text = t;
   }
   if(ecoS){
    NSString *t = [NSString stringWithFormat:@"ECO %ld / 100  [ GRADE %@ ]", (long)ecoVal, grade];
    if(![ecoS.text isEqualToString:t]) ecoS.text = t;
   }
   if(ecoD){
    NSString *thrState = (obd.engineRPM > 1850) ? @"POWER BOOST" : (obd.engineRPM > 100) ? @"HYBRID ECO" : @"EV SILENT";
    NSString *regState = (obd.hvPackCurrent < -0.5) ? [NSString stringWithFormat:@"CHARGING %.1f kW", obd.regenBrakingPowerKW] : @"READY";
    NSString *t = [NSString stringWithFormat:@"• HYBRID: %@\n• DRIVE: %@\n• REGEN: %@\n• TAP TO SWITCH ▸", obd.isConnected ? @"OBD2 LIVE" : @"STANDBY", thrState, regState];
    if(![ecoD.text isEqualToString:t]){
     NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
     ps.lineSpacing = 9.0;
     ps.lineBreakMode = NSLineBreakByTruncatingTail;
     NSMutableAttributedString *details = [[NSMutableAttributedString alloc] initWithString:t attributes:@{NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightSemibold], NSForegroundColorAttributeName: [UIColor colorWithWhite:0.96 alpha:1], NSParagraphStyleAttributeName: ps}];
     NSRange hint = [t rangeOfString:@"• TAP TO SWITCH ▸"];
     if(hint.location != NSNotFound)[details addAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium], NSForegroundColorAttributeName:[UIColor colorWithWhite:0.78 alpha:1]} range:hint];
     ecoD.attributedText = details;
    }
   }
  } else if(wMode == 1){
   double ramNow = TRDCurrentRAMMegabytes();
   NSString *a7State = [NSString stringWithFormat:@"NORMAL • %.0fMB", ramNow > 1.0 ? ramNow : 52.0];
   if([[NSProcessInfo processInfo] respondsToSelector:@selector(thermalState)]){
    NSProcessInfoThermalState ts = [[NSProcessInfo processInfo] thermalState];
    if(ts >= NSProcessInfoThermalStateSerious) a7State = [NSString stringWithFormat:@"🔥 HOT • %.0fMB", ramNow];
    else if(ts == NSProcessInfoThermalStateFair) a7State = [NSString stringWithFormat:@"🌤️ WARM • %.0fMB", ramNow];
   }
   if(ecoH){
    ecoH.textColor = [UIColor colorWithRed:0.25 green:0.92 blue:1.0 alpha:1];
    NSString *t = @"🌡️ THERMAL & A7 GUARD ▾";
    if(![ecoH.text isEqualToString:t]) ecoH.text = t;
   }
   if(ecoS){
    NSString *fanTag = (obd.activeHVFanCommanded > 0) ? [NSString stringWithFormat:@" • FAN %ld", (long)obd.activeHVFanCommanded] : @"";
    NSString *t = [NSString stringWithFormat:@"ECT %.0f°C • INV %.0f°C%@", obd.coolantTempC, obd.inverterTempC, fanTag];
    if(![ecoS.text isEqualToString:t]) ecoS.text = t;
   }
   if(ecoD){
    NSString *t = [NSString stringWithFormat:@"• HV BATT: %.1f°C (IN %.0f°C)\n• MG2: %.0f°C • 12V: %.2fV\n• CPU A7: %@\n• TAP TO SWITCH ▸", obd.hvBatteryTempC, obd.hvIntakeTempC, obd.mg2TempC, obd.auxBatteryVoltage, a7State];
    if(![ecoD.text isEqualToString:t]){
     NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
     ps.lineSpacing = 9.0;
     ps.lineBreakMode = NSLineBreakByTruncatingTail;
     NSMutableAttributedString *details = [[NSMutableAttributedString alloc] initWithString:t attributes:@{NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightSemibold], NSForegroundColorAttributeName: [UIColor colorWithWhite:0.96 alpha:1], NSParagraphStyleAttributeName: ps}];
     NSRange hint = [t rangeOfString:@"• TAP TO SWITCH ▸"];
     if(hint.location != NSNotFound)[details addAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium], NSForegroundColorAttributeName:[UIColor colorWithWhite:0.78 alpha:1]} range:hint];
     ecoD.attributedText = details;
    }
   }
  } else {
   if(ecoH){
    ecoH.textColor = [UIColor colorWithRed:1.0 green:0.82 blue:0.28 alpha:1];
    NSString *t = @"⚡ ทางลัดด่วน (แตะหัวข้อสลับ) ▾";
    if(![ecoH.text isEqualToString:t]) ecoH.text = t;
   }
  }
 }
 if(self.drivePowerMeter && self.drivePowerMeter.coachPill){
  NSInteger ecoVal = self.ecoScore > 0 ? self.ecoScore : 96;
  NSString *grade = (ecoVal >= 90) ? @"A+" : (ecoVal >= 80) ? @"A" : (ecoVal >= 70) ? @"B" : @"C";
  UILabel *cl = (UILabel *)[self.drivePowerMeter.coachPill viewWithTag:201];
  NSString *t = [NSString stringWithFormat:@"ECO  AI ECO COACH: %ld %@", (long)ecoVal, grade];
  if(cl && ![cl.text isEqualToString:t]) cl.text = t;
 }

 // Left Card 3: Thermals & 12V (homeThermalsCard)
 if(self.homeThermalsCard){
  UILabel *tRow1 = (UILabel *)[self.homeThermalsCard viewWithTag:601];
  UILabel *tRow2 = (UILabel *)[self.homeThermalsCard viewWithTag:602];
  UILabel *tRow3 = (UILabel *)[self.homeThermalsCard viewWithTag:603];
  NSMutableParagraphStyle *tps = [[NSMutableParagraphStyle alloc] init];
  tps.lineSpacing = 2.0;
  tps.lineBreakMode = NSLineBreakByTruncatingTail;
  UIFont *tFont = [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightSemibold];
  if(tRow1){
   NSString *ectStatus = (obd.coolantTempC >= 98.0) ? @"⚠️ HIGH" : (obd.coolantTempC >= 40.0) ? @"NORMAL" : @"WARMING";
   NSString *wPmp = (obd.coolantTempC >= 98.0) ? @"WARN" : @"OK";
   NSString *t = [NSString stringWithFormat:@"ECT %.0f°C • ICE %ld RPM\nW-PMP %@ • %@", obd.coolantTempC, (long)obd.engineRPM, wPmp, ectStatus];
   if(![tRow1.text isEqualToString:t]) tRow1.attributedText = [[NSAttributedString alloc] initWithString:t attributes:@{NSFontAttributeName: tFont, NSForegroundColorAttributeName: [UIColor whiteColor], NSParagraphStyleAttributeName: tps}];
  }
  if(tRow2){
   NSString *iPmp = (obd.inverterTempC >= 68.0) ? @"⚠️ HOT" : @"OK";
   NSString *t = [NSString stringWithFormat:@"INV %.0f°C • A/C %.1f°C\nI-PMP %@ • EXT %.0f°C", obd.inverterTempC, obd.cabinTempC, iPmp, obd.exteriorTempC];
   if(![tRow2.text isEqualToString:t]) tRow2.attributedText = [[NSAttributedString alloc] initWithString:t attributes:@{NSFontAttributeName: tFont, NSForegroundColorAttributeName: [UIColor colorWithRed:0.65 green:0.94 blue:1.0 alpha:1], NSParagraphStyleAttributeName: tps}];
  }
  if(tRow3){
   NSString *cvtShort = @"READY";
   if(obd.engineRPM > 900 && obd.mg1RPM < -80) cvtShort = @"LOCK";
   else if(obd.engineRPM > 900) cvtShort = @"SPLIT";
   else if(obd.hvPackCurrent < -1.2 && obd.mg2RPM > 80) cvtShort = @"REGEN";
   else if(obd.mg2RPM > 60 || obd.currentSpeedKmh >= 2.0) cvtShort = @"EV";
   NSString *auxMsg = (obd.auxBatteryVoltage >= 13.5)
    ? @"DC-DC CHARGING • OK"
    : ((obd.auxBatteryVoltage >= 12.2) ? @"12V AUX • STANDBY OK" : @"⚠️ 12V LOW • CHECK");
   NSString *t = [NSString stringWithFormat:@"12V %.2fV • %@\n%@", obd.auxBatteryVoltage, cvtShort, auxMsg];
   if(![tRow3.text isEqualToString:t]) tRow3.attributedText = [[NSAttributedString alloc] initWithString:t attributes:@{NSFontAttributeName: tFont, NSForegroundColorAttributeName: [UIColor colorWithRed:.35 green:.96 blue:.52 alpha:1], NSParagraphStyleAttributeName: tps}];
  }
 }

 // Center Card: EV Flow, Motors, HV Pack, kW
 double hvKW = (obd.hvPackVoltage * obd.hvPackCurrent) / 1000.0;
 double liveAvgKmL = [self effectiveFuelKmPerL];
 double estRangeKm = [self estimatedRangeKmForFuelLiters:obd.fuelRemainingLiters];
 static BOOL sLexusStartupGreeted = NO;
 if(obd.isConnected && !sLexusStartupGreeted){
  sLexusStartupGreeted = YES;
  NSString *hvTag = (obd.hybridBatterySOC >= 35.0) ? @"HV OK" : @"HV CHECK";
  NSString *greet = [NSString stringWithFormat:@"✨ PRIUS TRD READY • %.1fL (~%.0f km) • 12V %.1fV • %@",
                     obd.fuelRemainingLiters, estRangeKm, obd.auxBatteryVoltage, hvTag];
  [self showVoiceToast:greet color:[UIColor colorWithRed:0.25 green:0.95 blue:0.65 alpha:1.0] autoHide:4.5];
 }
 [self updateHeadlightBeamsUI:obd];
 // 1. 12V Aux Battery Early-Warning (< 11.8V) with Toast + Telegram Push (once per drive)
 static BOOL sAlertedLow12V = NO;
 if(obd.isConnected && obd.auxBatteryVoltage > 5.0 && obd.auxBatteryVoltage < 11.8){
  if(!sAlertedLow12V){
   sAlertedLow12V = YES;
   NSString *msg12 = [NSString stringWithFormat:@"⚠️ 12V BATTERY LOW (%.2f V) — ควรเช็กแบตลูกเล็ก 12V ก่อนสตาร์ทไม่ติดครับ!", obd.auxBatteryVoltage];
   [self showVoiceToast:msg12 color:[UIColor colorWithRed:1.0 green:0.32 blue:0.36 alpha:1.0] autoHide:5.5];
   NSDictionary *tgCfg = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/telegram-config.plist"];
   NSString *tk = [tgCfg[@"token"] isKindOfClass:[NSString class]] ? tgCfg[@"token"] : @"";
   NSString *cid = [tgCfg[@"chatId"] isKindOfClass:[NSString class]] ? tgCfg[@"chatId"] : @"";
   if(tk.length && cid.length){
    NSString *uStr = [NSString stringWithFormat:@"https://api.telegram.org/bot%@/sendMessage", tk];
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:uStr]];
    rq.HTTPMethod = @"POST";
    [rq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    rq.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"chat_id":cid, @"text":[NSString stringWithFormat:@"🔋 PRIUS 12V WARNING\nแรงดันแบตลูกเล็ก 12V ต่ำ: %.2f V\nแนะนำตรวจเช็กแบตเตอรี่ 12V ครับ", obd.auxBatteryVoltage]} options:0 error:nil];
    [[[NSURLSession sharedSession] dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *e){}] resume];
   }
  }
 } else if(obd.auxBatteryVoltage >= 12.6){
  sAlertedLow12V = NO;
 }

 // 1.5 EGR / Fuel Trim Early-Warning (|LTFT| >= 15% while warm & running)
 static BOOL sAlertedFuelTrim = NO;
 if(obd.isConnected && obd.hasLiveFuelTrim && obd.engineRPM > 800 && obd.coolantTempC >= 65.0 && fabs(obd.longTermFuelTrimPct) >= 15.0){
  if(!sAlertedFuelTrim){
   sAlertedFuelTrim = YES;
   [self showVoiceToast:[NSString stringWithFormat:@"⚠️ EGR / FUEL TRIM ผิดปกติ (LTFT %+.1f%%) — แนะนำเช็กท่อ EGR / หัวฉีดครับ", obd.longTermFuelTrimPct] color:[UIColor colorWithRed:1.0 green:0.72 blue:0.20 alpha:1.0] autoHide:5.0];
  }
 }

 // 2. Automatic 0-60 / 0-100 km/h OBD Acceleration Timer
 static int sAccelState = 0; // 0=idle, 1=armed@0, 2=running
 static NSTimeInterval sAccelStart = 0;
 static double sAccel60 = 0;
 if(obd.isConnected){
  double spd = obd.currentSpeedKmh;
  NSTimeInterval up = [NSProcessInfo processInfo].systemUptime;
  if(spd < 1.0){
   sAccelState = 1; sAccel60 = 0;
  } else if(sAccelState == 1 && spd >= 3.0){
   sAccelState = 2; sAccelStart = up; sAccel60 = 0;
  } else if(sAccelState == 2){
   double dt = up - sAccelStart;
   if(dt > 25.0 || spd < 2.0){
    sAccelState = 0;
   } else {
    if(sAccel60 <= 0 && spd >= 60.0){
     sAccel60 = dt;
     [self showVoiceToast:[NSString stringWithFormat:@"🏁 0–60 km/h: %.2f sec", sAccel60] color:[UIColor colorWithRed:0.20 green:0.95 blue:1.0 alpha:1.0] autoHide:3.5];
    }
    if(spd >= 100.0){
     [self showVoiceToast:[NSString stringWithFormat:@"🏁 0–100 km/h: %.2f sec (0–60: %.2fs)", dt, sAccel60] color:[UIColor colorWithRed:0.22 green:0.98 blue:0.58 alpha:1.0] autoHide:5.0];
     sAccelState = 0;
    }
   }
  }
 }

 // 3. Live HV Power (kW) + Prius S1-S4 Warm-Up Stage on Energy Flow Banner
 if(self.energyFlowLabel){
  NSString *ef = nil;
  NSString *lightSuffix = (obd.headlightSensorsLive && (obd.tailLightsOn || obd.headlightsOn || obd.highBeamOn)) ? [NSString stringWithFormat:@" • 💡 %@", obd.lightStateLabel] : @"";
  NSString *stageTag = @"S1 WARM";
  if(obd.coolantTempC >= 73.0) stageTag = @"S4 HYBRID";
  else if(obd.coolantTempC >= 65.0) stageTag = @"S3 CHECK";
  else if(obd.coolantTempC >= 40.0) stageTag = @"S2 WARM";
  NSString *kwTag = @"";
  if(fabs(hvKW) >= 0.4){
   kwTag = (hvKW < 0) ? [NSString stringWithFormat:@" • ♻️ REGEN %.1f kW", fabs(hvKW)] : [NSString stringWithFormat:@" • ⚡ +%.1f kW", hvKW];
  }
  if(!obd.isConnected){
   ef = [NSString stringWithFormat:@"🔍 %@  •  RPM %ld", obd.connectionStatus ?: @"Scanning", (long)obd.engineRPM];
  } else if(obd.engineRPM > 100){
   ef = [NSString stringWithFormat:@"🔥 ICE %ld RPM • %@%@ • ⛽ %.1fL%@", (long)obd.engineRPM, stageTag, kwTag, obd.fuelRemainingLiters, lightSuffix];
  } else {
   ef = [NSString stringWithFormat:@"🍃 EV • %@%@ • ⛽ %.1fL (~%.0f km)%@", stageTag, kwTag, obd.fuelRemainingLiters, estRangeKm, lightSuffix];
  }
  if(![self.energyFlowLabel.text isEqualToString:ef]) self.energyFlowLabel.text = ef;
 }
 if(self.frontMotorBox){
  UILabel *fm1 = (UILabel *)[self.frontMotorBox viewWithTag:840];
  if(fm1){
   NSString *cvtHdr = @"⚙️ e-CVT: P410 READY";
   if(obd.engineRPM > 900 && obd.mg1RPM < -80) cvtHdr = @"🔒 e-CVT: DIRECT LOCK";
   else if(obd.engineRPM > 900) cvtHdr = @"⚡ e-CVT: POWER SPLIT";
   else if(obd.hvPackCurrent < -1.2 && obd.mg2RPM > 80) cvtHdr = @"♻️ e-CVT: REGEN BRAKE";
   else if(obd.mg2RPM > 60 || obd.currentSpeedKmh >= 2.0) cvtHdr = @"🍃 e-CVT: EV DIRECT";
   if(![fm1.text isEqualToString:cvtHdr]) fm1.text = cvtHdr;
  }
  UILabel *fm2 = (UILabel *)[self.frontMotorBox viewWithTag:841];
  NSString *t = [NSString stringWithFormat:@"MG1 %ld / MG2 %ld RPM", (long)obd.mg1RPM, (long)obd.mg2RPM];
  if(fm2 && ![fm2.text isEqualToString:t]) fm2.text = t;
 }
 if(self.rearBatteryBox){
  UILabel *rb2 = (UILabel *)[self.rearBatteryBox viewWithTag:842];
  NSString *t = [NSString stringWithFormat:@"SOC %.1f%% • %.1f V🔋", obd.hybridBatterySOC, obd.hvPackVoltage];
  if(rb2 && ![rb2.text isEqualToString:t]) rb2.text = t;
 }
 if(self.compassLabel){
  NSInteger dMode = [[NSUserDefaults standardUserDefaults] integerForKey:@"TRDDriveWidgetMode"] % 3;
  NSString *t = nil;
  if(dMode == 1){
   NSString *a7Tag = @"A7 ปกติ";
   if([[NSProcessInfo processInfo] respondsToSelector:@selector(thermalState)] && [[NSProcessInfo processInfo] thermalState] >= NSProcessInfoThermalStateFair) a7Tag = @"A7 Eco";
   t = [NSString stringWithFormat:@"🌡️ ECT %.0f°C • INV %.0f°C • HV %.1f°C • 12V %.2fV (%@) ▾", obd.coolantTempC, obd.inverterTempC, obd.hvBatteryTempC, obd.auxBatteryVoltage, a7Tag];
  } else if(dMode == 2){
   double tripCost = (obd.tripFuelCostTHB > 0.01) ? obd.tripFuelCostTHB : (obd.tripFuelUsedLiters * MAX(30.0, obd.fuelPricePerLiter));
   t = [NSString stringWithFormat:@"⛽ สิ้นเปลือง %.1f km/L • ทริปนี้ ฿%.1f • วิ่งได้อีก ~%.0f กม. ▾", liveAvgKmL, tripCost, estRangeKm];
  } else if(!self.driveMode){
   NSString *flowDir = (obd.hvPackCurrent < -0.5) ? @"CHARGING" : (obd.hvPackCurrent > 1.5) ? @"EV DRIVE" : @"STANDBY";
   t = [NSString stringWithFormat:@"⚡ HV %.1f V • %+.2f A  │  %@ • %.2f kW ▾", obd.hvPackVoltage, obd.hvPackCurrent, flowDir, fabs(hvKW)];
  } else {
   static NSString *const dirs[8]={@"N",@"NE",@"E",@"SE",@"S",@"SW",@"W",@"NW"};
   NSString *compStr = @"--";
   if (self.fix && self.fix.course >= 0 && self.fix.course < 360) {
     NSInteger dIdx = ((NSInteger)floor((self.fix.course + 22.5) / 45.0)) % 8;
     compStr = [NSString stringWithFormat:@"%@ %.0f°", dirs[dIdx], self.fix.course];
   }
   t = [NSString stringWithFormat:@"🌡️ ECT %.0f° • INV %.0f° • 🧭 %@ ▾", obd.coolantTempC, obd.inverterTempC, compStr];
  }
  if(![self.compassLabel.text isEqualToString:t]){
   if(!self.driveMode && dMode == 0){
    NSMutableAttributedString *hvText = [[NSMutableAttributedString alloc] initWithString:t attributes:@{NSFontAttributeName:[UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightMedium], NSForegroundColorAttributeName:[UIColor colorWithWhite:0.84 alpha:1]}];
    NSRange divider = [t rangeOfString:@"  │  "];
    if(divider.location != NSNotFound)[hvText addAttributes:@{NSFontAttributeName:[UIFont monospacedDigitSystemFontOfSize:14.0 weight:UIFontWeightBold], NSForegroundColorAttributeName:[UIColor colorWithRed:0.55 green:0.96 blue:1 alpha:1]} range:NSMakeRange(0, divider.location)];
    self.compassLabel.attributedText = hvText;
   }else self.compassLabel.text = t;
  }
 }
 if(self.doorDiagramView){
  BOOL prevAnyOpen = self.doorDiagramView.doorsLive && (self.doorDiagramView.flOpen || self.doorDiagramView.frOpen || self.doorDiagramView.rlOpen || self.doorDiagramView.rrOpen || self.doorDiagramView.trunkOpen);
  BOOL doorDirty = (self.doorDiagramView.doorsLive != obd.doorSensorsLive ||
                    self.doorDiagramView.flOpen != obd.doorFrontLeftOpen ||
                    self.doorDiagramView.frOpen != obd.doorFrontRightOpen ||
                    self.doorDiagramView.rlOpen != obd.doorRearLeftOpen ||
                    self.doorDiagramView.rrOpen != obd.doorRearRightOpen ||
                    self.doorDiagramView.trunkOpen != obd.trunkOpen);
  self.doorDiagramView.doorsLive = obd.doorSensorsLive;
  self.doorDiagramView.flOpen = obd.doorFrontLeftOpen;
  self.doorDiagramView.frOpen = obd.doorFrontRightOpen;
  self.doorDiagramView.rlOpen = obd.doorRearLeftOpen;
  self.doorDiagramView.rrOpen = obd.doorRearRightOpen;
  self.doorDiagramView.trunkOpen = obd.trunkOpen;
  BOOL nowAnyOpen = self.doorDiagramView.doorsLive && (self.doorDiagramView.flOpen || self.doorDiagramView.frOpen || self.doorDiagramView.rlOpen || self.doorDiagramView.rrOpen || self.doorDiagramView.trunkOpen);
  if(doorDirty)[self.doorDiagramView setNeedsDisplay];
  if(nowAnyOpen != prevAnyOpen && !self.carplayMode && !self.mapMode){
   [self.view setNeedsLayout];
  }
 }
 UIView *hCenterCardRef = [self.view viewWithTag:791];
 if(hCenterCardRef && !hCenterCardRef.hidden){
  TRDFuelBarView *homeFuelGauge = (TRDFuelBarView *)[hCenterCardRef viewWithTag:798];
  if(homeFuelGauge && fabs(homeFuelGauge.fuelLiters - obd.fuelRemainingLiters) > 0.05){
   homeFuelGauge.fuelLiters = obd.fuelRemainingLiters;
   [homeFuelGauge setNeedsDisplay];
  }
 }
 if(self.carStatus){
  NSString *openDoors = TRDOpenDoorsSummary(obd.doorSensorsLive, obd.doorFrontLeftOpen, obd.doorFrontRightOpen, obd.doorRearLeftOpen, obd.doorRearRightOpen, obd.trunkOpen);
  BOOL doorAlert = (openDoors.length > 0);
  BOOL lightsActive = (obd.headlightSensorsLive && (obd.tailLightsOn || obd.headlightsOn || obd.highBeamOn));
  NSString *lightTag = lightsActive ? [NSString stringWithFormat:@" • %@", obd.lightStateLabel ?: @"เปิดไฟ"] : @"";
  NSString *csText = nil;
  NSInteger styleTag = 0;
  if(doorAlert){
   csText = [NSString stringWithFormat:@"แจ้งเตือนประตูเปิด: %@  •  เกียร์ %@%@", openDoors, obd.currentGear ?: @"P", lightTag];
   styleTag = 1;
  } else if(self.driveMode){
   csText = [NSString stringWithFormat:@"OBD2 %@  •  ปิดครบ  •  %.1fL (~%.0f กม.)  •  %.0f°C%@", obd.isConnected ? @"LIVE" : @"SCAN", obd.fuelRemainingLiters, estRangeKm, obd.coolantTempC, lightTag];
   styleTag = 2;
  } else {
   csText = [NSString stringWithFormat:@"%@  •  เกียร์ %@  •  %.1f ลิตร (~%.0f กม. • %.1f km/L)%@", obd.isConnected ? @"OBD2 LIVE" : (obd.connectionStatus ?: @"รอเชื่อมต่อ"), obd.currentGear ?: @"P", obd.fuelRemainingLiters, estRangeKm, liveAvgKmL, lightTag];
   styleTag = self.nightMode ? 3 : 4;
  }
  static NSString *sLastCarStatusKey = nil;
  BOOL twoRowStatus = self.driveMode || (!self.carplayMode && !self.mapMode && !self.tripMode && !self.musicMode);
  NSString *fullKey = [NSString stringWithFormat:@"%ld_%d_%@", (long)styleTag, twoRowStatus, csText];
  BOOL missingVectors = (!self.carStatus.attributedText || [self.carStatus.attributedText.string rangeOfString:@"\uFFFC"].location == NSNotFound);
  if(![sLastCarStatusKey isEqualToString:fullKey] || missingVectors){
   sLastCarStatusKey = fullKey;
   if(!doorAlert){
    NSMutableAttributedString *att = [[NSMutableAttributedString alloc] init];
    UIFont *f = self.carStatus.font ?: [UIFont boldSystemFontOfSize:16.5];
    void (^addIcon)(NSInteger, UIColor *) = ^(NSInteger kind, UIColor *c){
     NSTextAttachment *ta = [[NSTextAttachment alloc] init];
     CGFloat iconSize = self.driveMode ? 20.0 : 22.0;
     CGFloat iconY = self.driveMode ? -4.0 : -5.0;
     ta.image = TRDAutoVectorIcon(kind, iconSize, c);
     ta.bounds = CGRectMake(0, iconY, iconSize, iconSize);
     [att appendAttributedString:[NSAttributedString attributedStringWithAttachment:ta]];
     [att appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:@{NSFontAttributeName:f}]];
    };
    if(self.driveMode){
     UIColor *obdC = obd.isConnected ? [UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1] : [UIColor colorWithRed:1.0 green:0.78 blue:0.30 alpha:1];
     addIcon(1, obdC);
     [att appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"OBD2 %@    •    ", obd.isConnected ? @"LIVE" : @"SCAN"] attributes:@{NSFontAttributeName:f, NSForegroundColorAttributeName:obdC}]];
     addIcon(3, [UIColor colorWithRed:0.25 green:0.95 blue:0.58 alpha:1]);
     [att appendAttributedString:[[NSAttributedString alloc] initWithString:(twoRowStatus ? @"DOORS OK\n" : @"DOORS OK  •  ") attributes:@{NSFontAttributeName:f, NSForegroundColorAttributeName:[UIColor whiteColor]}]];
    } else {
     // On Home Mode, OBD2 SCAN is already a top-bar pill; show a clean single-line status bar without duplication!
     addIcon(3, [UIColor colorWithRed:0.25 green:0.95 blue:0.58 alpha:1]);
     [att appendAttributedString:[[NSAttributedString alloc] initWithString:@"DOORS OK  •  " attributes:@{NSFontAttributeName:f, NSForegroundColorAttributeName:[UIColor whiteColor]}]];
    }
    addIcon(4, [UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1]);
    [att appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%.1fL (~%.0f km)  •  ", obd.fuelRemainingLiters, estRangeKm] attributes:@{NSFontAttributeName:f, NSForegroundColorAttributeName:[UIColor whiteColor]}]];
    addIcon(5, [UIColor colorWithRed:0.55 green:0.92 blue:1.0 alpha:1]);
    [att appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%.0f°C%@", obd.coolantTempC, lightTag] attributes:@{NSFontAttributeName:f, NSForegroundColorAttributeName:[UIColor whiteColor]}]];
    NSMutableParagraphStyle *csPs = [[NSMutableParagraphStyle alloc] init];
    csPs.lineSpacing = 6.0;
    csPs.alignment = NSTextAlignmentCenter;
    [att addAttribute:NSParagraphStyleAttributeName value:csPs range:NSMakeRange(0, att.length)];
    self.carStatus.attributedText = att;
   }else{
    NSMutableAttributedString *att = [[NSMutableAttributedString alloc] init];
    UIFont *f = self.carStatus.font ?: [UIFont boldSystemFontOfSize:16.5];
    NSTextAttachment *ta = [[NSTextAttachment alloc] init];
    ta.image = TRDAutoVectorIcon(3, 21.0, [UIColor colorWithRed:1.0 green:0.35 blue:0.35 alpha:1]);
    ta.bounds = CGRectMake(0, -4.5, 21.0, 21.0);
    [att appendAttributedString:[NSAttributedString attributedStringWithAttachment:ta]];
    [att appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:csText] attributes:@{NSFontAttributeName:f, NSForegroundColorAttributeName:[UIColor colorWithRed:1.0 green:0.88 blue:0.88 alpha:1.0]}]];
    self.carStatus.attributedText = att;
   }
  }
  if(self.carStatus.tag != styleTag){
   self.carStatus.tag = styleTag;
   if(styleTag == 1){
    self.carStatus.textColor = [UIColor colorWithRed:1.0 green:0.88 blue:0.88 alpha:1.0];
    self.carStatus.backgroundColor = [UIColor colorWithRed:0.30 green:0.04 blue:0.05 alpha:0.96];
    self.carStatus.layer.borderColor = [UIColor colorWithRed:1.0 green:0.30 blue:0.30 alpha:0.95].CGColor;
   }else if(styleTag == 2){
    self.carStatus.textColor = [UIColor whiteColor];
    self.carStatus.backgroundColor = [UIColor colorWithRed:0.03 green:0.06 blue:0.09 alpha:0.95];
    self.carStatus.layer.borderColor = [UIColor colorWithWhite:0.22 alpha:1].CGColor;
   }else{
    self.carStatus.textColor = [UIColor colorWithWhite:0.96 alpha:1];
    BOOL homeStatus = !self.carplayMode && !self.mapMode && !self.tripMode && !self.musicMode;
    self.carStatus.backgroundColor = homeStatus ? [UIColor colorWithRed:0.055 green:0.085 blue:0.130 alpha:1.0] : (self.nightMode ? [UIColor colorWithRed:0.05 green:0.09 blue:0.15 alpha:0.90] : [UIColor colorWithWhite:0.08 alpha:0.85]);
    self.carStatus.layer.borderColor = homeStatus ? [UIColor colorWithWhite:1.0 alpha:0.11].CGColor : [UIColor colorWithRed:0.0 green:0.75 blue:1.0 alpha:0.30].CGColor;
   }
  }
 }

 // Right Card 1: Powertrain & HV Pack + 14 Blocks + Delta V
 UIView *pCard = [self.view viewWithTag:701];
 if(pCard){
  UILabel *pbLbl = (UILabel *)[pCard viewWithTag:703];
  if(pbLbl){
   NSString *socLine = obd.isConnected
     ? [NSString stringWithFormat:@"SOC %.1f%% • %@", obd.hybridBatterySOC, ((obd.hybridBatterySOC >= 40.0 && obd.hybridBatterySOC <= 80.0) ? @"OK" : @"CHECK")]
     : @"SOC --% • STANDBY";
   NSString *curSign = (obd.hvPackCurrent < 0) ? @"CHG" : @"LOAD";
   NSString *t = [NSString stringWithFormat:@"%@\nPACK %.1f V\n%@ %+.2f A\n14 BLOCKS • ΔSOC %.1f%%",
                 socLine, obd.hvPackVoltage, curSign, obd.hvPackCurrent, obd.hvDeltaSOC];
   if(![pbLbl.text isEqualToString:t]){
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.lineSpacing = 6.0;
    pbLbl.attributedText = [[NSAttributedString alloc] initWithString:t attributes:@{NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightSemibold], NSForegroundColorAttributeName: [UIColor whiteColor], NSParagraphStyleAttributeName: ps}];
   }
  }
 }
 if(self.blockGraphView && obd.hvBlockVoltages.count == 14){
  if(![self.blockGraphView.voltages isEqualToArray:obd.hvBlockVoltages]){
   self.blockGraphView.voltages = obd.hvBlockVoltages;
   [self.blockGraphView setNeedsDisplay];
  }
 }
 UILabel *deltaL = (UILabel *)[self.view viewWithTag:706];
 if(deltaL){
  NSString *dt = nil;
  if(obd.hvBlockVoltages.count == 14 && obd.hvBlockMaxV > 0){
   CGFloat dv = obd.hvBlockMaxV - obd.hvBlockMinV;
   NSString *bal = (dv <= 0.25) ? @"BALANCED" : @"CHECK";
   dt = [NSString stringWithFormat:@"ΔV: %.2fV (%@) • %.2f–%.2fV", dv, bal, obd.hvBlockMinV, obd.hvBlockMaxV];
  } else {
   dt = obd.isConnected ? @"ΔV: READING 14 BLOCKS..." : @"ΔV: WAITING FOR OBD2";
  }
  if(![deltaL.text isEqualToString:dt]) deltaL.text = dt;
 }

 // Right Card 2: Motors & HV Battery Temp
 UIView *mCard = [self.view viewWithTag:707];
 if(mCard){
  UILabel *mlLbl = (UILabel *)[mCard viewWithTag:708];
  if(mlLbl){
   NSString *fanTag = (obd.activeHVFanCommanded > 0) ? [NSString stringWithFormat:@"🌀L%ld", (long)obd.activeHVFanCommanded] : @"🌀AUTO";
   NSString *l1 = [NSString stringWithFormat:@"⚙️ MG2  %ld RPM\n", (long)obd.mg2RPM];
   NSString *l2 = [NSString stringWithFormat:@"   %.0f °C • SPD %.0f km/h\n", obd.mg2TempC, obd.currentSpeedKmh];
   NSString *l3 = [NSString stringWithFormat:@"⚡ MG1  %ld RPM\n", (long)obd.mg1RPM];
   NSString *l4 = [NSString stringWithFormat:@"   %.0f °C • ICE %ld RPM\n", obd.mg1TempC, (long)obd.engineRPM];
   NSString *l5 = [NSString stringWithFormat:@"🌡️ HV BAT • %@\n", fanTag];
   NSString *l6 = [NSString stringWithFormat:@"   %.1f °C • INTAKE %.1f °C", obd.hvBatteryTempC, obd.hvIntakeTempC];
   NSString *t = [NSString stringWithFormat:@"%@%@%@%@%@%@", l1, l2, l3, l4, l5, l6];
   if(![mlLbl.text isEqualToString:t]){
    NSMutableParagraphStyle *hdrPs = [[NSMutableParagraphStyle alloc] init];
    hdrPs.paragraphSpacing = 2.0;
    hdrPs.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableParagraphStyle *subPs = [[NSMutableParagraphStyle alloc] init];
    subPs.paragraphSpacing = 12.0;
    subPs.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableParagraphStyle *lastPs = [[NSMutableParagraphStyle alloc] init];
    lastPs.paragraphSpacing = 0.0;
    lastPs.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *hAttr = @{NSFontAttributeName:[UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightBold], NSForegroundColorAttributeName:[UIColor whiteColor], NSParagraphStyleAttributeName:hdrPs};
    NSDictionary *sAttr = @{NSFontAttributeName:[UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightSemibold], NSForegroundColorAttributeName:[UIColor colorWithWhite:0.78 alpha:1.0], NSParagraphStyleAttributeName:subPs};
    NSDictionary *lAttr = @{NSFontAttributeName:[UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightSemibold], NSForegroundColorAttributeName:[UIColor colorWithWhite:0.78 alpha:1.0], NSParagraphStyleAttributeName:lastPs};
    NSMutableAttributedString *motorText = [[NSMutableAttributedString alloc] init];
    [motorText appendAttributedString:[[NSAttributedString alloc] initWithString:l1 attributes:hAttr]];
    [motorText appendAttributedString:[[NSAttributedString alloc] initWithString:l2 attributes:sAttr]];
    [motorText appendAttributedString:[[NSAttributedString alloc] initWithString:l3 attributes:hAttr]];
    [motorText appendAttributedString:[[NSAttributedString alloc] initWithString:l4 attributes:sAttr]];
    [motorText appendAttributedString:[[NSAttributedString alloc] initWithString:l5 attributes:hAttr]];
    [motorText appendAttributedString:[[NSAttributedString alloc] initWithString:l6 attributes:lAttr]];
    mlLbl.attributedText = motorText;
   }
  }
 }

 // Drive Mode Clock Card: Show clean centered English Date + System status
 if(self.driveClockCard){
  UILabel *cSub = (UILabel *)[self.driveClockCard viewWithTag:802];
  static NSDateFormatter *sEngDateFmt = nil;
  static dispatch_once_t dtOnce;
  dispatch_once(&dtOnce, ^{
   sEngDateFmt = [[NSDateFormatter alloc] init];
   sEngDateFmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
   sEngDateFmt.dateFormat = @"EEE, d MMM";
  });
  NSString *dStr = [[sEngDateFmt stringFromDate:[NSDate date]] ?: @"" uppercaseString];
  NSString *t = [NSString stringWithFormat:@"%@  •  %@", dStr, obd.isConnected ? @"OBD LIVE" : @"READY"];
  if(cSub && ![cSub.text isEqualToString:t]) cSub.text = t;
 }
 if(self.driveBatteryCard){
  UIView *barBg = [self.driveBatteryCard viewWithTag:813];
  UIView *barFill = [barBg viewWithTag:814];
  if(barBg && barFill){
   CGFloat pct = MAX(0.0, MIN(1.0, obd.hybridBatterySOC / 100.0));
   CGRect targetFrame = CGRectMake(0, 0, barBg.bounds.size.width * pct, barBg.bounds.size.height);
   if(fabs(barFill.frame.size.width - targetFrame.size.width) > 0.5){
    barFill.frame = targetFrame;
   }
  }
  UILabel *bS = (UILabel *)[self.driveBatteryCard viewWithTag:812];
  if(bS){
   NSString *fanDrv = (obd.activeHVFanCommanded > 0) ? [NSString stringWithFormat:@"🌀FAN L%ld", (long)obd.activeHVFanCommanded] : @"🌀AUTO";
   NSString *t = [NSString stringWithFormat:@"%.1f%% • 🌡️%.1f°C • %@\n⚡%.1fV %+.1fA • 🔋%.2fV", obd.hybridBatterySOC, obd.hvBatteryTempC, fanDrv, obd.hvPackVoltage, obd.hvPackCurrent, obd.auxBatteryVoltage];
   bS.text = nil;
   bS.accessibilityLabel = t;
   UIView *socBar = [self.driveBatteryCard viewWithTag:813];
   UILabel *socText = (UILabel *)[socBar viewWithTag:819];
   if(!socText){
    socText = [[UILabel alloc] init];
    socText.tag = 819;
    socText.textAlignment = NSTextAlignmentCenter;
    socText.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightBold];
    socText.textColor = [UIColor whiteColor];
    socText.shadowColor = [UIColor colorWithWhite:0 alpha:0.85];
    socText.shadowOffset = CGSizeMake(0, 1);
    socText.adjustsFontSizeToFitWidth = YES;
    socText.minimumScaleFactor = 0.85;
    [socBar addSubview:socText];
   }
   socText.frame = socBar.bounds;
   NSString *socSummary = [NSString stringWithFormat:@"SOC %.1f%% • 12V %.2fV", obd.hybridBatterySOC, obd.auxBatteryVoltage];
   if(![socText.text isEqualToString:socSummary]) socText.text = socSummary;
   NSString *fanValue = (obd.activeHVFanCommanded > 0) ? [NSString stringWithFormat:@"L%ld", (long)obd.activeHVFanCommanded] : @"AUTO";
   NSArray *readouts = @[
    [NSString stringWithFormat:@"TEMP %.1f°C", obd.hvBatteryTempC],
    [NSString stringWithFormat:@"FAN %@", fanValue],
    [NSString stringWithFormat:@"PACK %.1f V", obd.hvPackVoltage],
    [NSString stringWithFormat:@"LOAD %+.1f A", obd.hvPackCurrent]
   ];
   CGFloat cellW = (bS.bounds.size.width - 8.0) / 2.0;
   for(NSInteger i=0; i<4; i++){
    UILabel *cell = (UILabel *)[bS viewWithTag:815+i];
    if(!cell){
     cell = [[UILabel alloc] init];
     cell.tag = 815+i;
     cell.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
     cell.textColor = [UIColor colorWithRed:.42 green:.98 blue:.62 alpha:1];
     cell.adjustsFontSizeToFitWidth = YES;
     cell.minimumScaleFactor = 0.82;
     cell.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
     cell.layer.cornerRadius = 5.0;
     cell.layer.masksToBounds = YES;
     [bS addSubview:cell];
    }
    cell.textAlignment = (i % 2 == 0) ? NSTextAlignmentLeft : NSTextAlignmentRight;
    cell.frame = CGRectMake((i%2)*(cellW+8.0), (i/2)*23.0, cellW, 20.0);
    NSString *padded = (i % 2 == 0) ? [@" " stringByAppendingString:readouts[i]] : [readouts[i] stringByAppendingString:@" "];
    if(![cell.text isEqualToString:padded]) cell.text = padded;
   }
  }
 }
 [self refreshCarPlayTelemetryWidget:obd];
}

-(void)flushOBDDashboardUpdate{
 self.obdUIRefreshPending = NO;
 self.lastOBDUIRefreshAt = [NSProcessInfo processInfo].systemUptime;
 if(!self.carplayMode && !self.mapMode && !self.focused){
  [self refreshBrakeStatus];
  [self refreshDriveTripDisplay];
 }else{
  [self syncTripSlotsDelta:NO];
 }
 [self refreshHybridStatus];
 [self refreshLiveOBDDashboard];
 if(self.driveMode && !self.drivePowerMeter.hidden && [UIApplication sharedApplication].applicationState==UIApplicationStateActive){
  [self refreshSpeed];
 }
 [self checkLowFuelWarning];
}

-(void)obdDataUpdated:(NSNotification *)note{
 [self applyGearToUI:[TRDOBDClient sharedClient].currentGear];
 NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
 NSTimeInterval elapsed = now - self.lastOBDUIRefreshAt;
 if(elapsed >= 0.25){
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flushOBDDashboardUpdate) object:nil];
  [self flushOBDDashboardUpdate];
 }else if(!self.obdUIRefreshPending){
  self.obdUIRefreshPending = YES;
  [self performSelector:@selector(flushOBDDashboardUpdate) withObject:nil afterDelay:(0.25 - elapsed)];
 }
}

-(void)refreshHybridStatus{
  if(!self.driveMode) return;
 if(!self.hybridSocCard)return;
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 UILabel *t=(UILabel *)[self.hybridSocCard viewWithTag:601];
 UILabel *s=(UILabel *)[self.hybridSocCard viewWithTag:602];
 CGFloat soc=obd.hybridBatterySOC;
 if(soc<40.0){
  self.hybridSocCard.backgroundColor=[UIColor colorWithRed:.12 green:.08 blue:.02 alpha:.88];
  self.hybridSocCard.layer.borderColor=[UIColor colorWithRed:.95 green:.65 blue:.15 alpha:.55].CGColor;
  t.textColor=[UIColor colorWithRed:1.0 green:.75 blue:.20 alpha:1];
  t.text=[NSString stringWithFormat:@"🔋 HYBRID SOC: %.0f%% (LOW / CHG)", soc];
 }else{
  self.hybridSocCard.backgroundColor=[UIColor colorWithRed:.02 green:.07 blue:.06 alpha:.88];
  self.hybridSocCard.layer.borderColor=[UIColor colorWithRed:.0 green:.78 blue:.55 alpha:.45].CGColor;
  t.textColor=[UIColor colorWithRed:.0 green:.92 blue:.70 alpha:1];
  t.text=[NSString stringWithFormat:@"🔋 HYBRID SOC: %.0f%% (EV READY)", soc];
 }
 s.textColor=[UIColor colorWithWhite:.75 alpha:1];
 s.text=[NSString stringWithFormat:@"ECT: %.0f°C • INV: %.0f°C • 12V: %.1fV", obd.coolantTempC, obd.inverterTempC, obd.auxBatteryVoltage];
}

-(void)openHybridDiagnosticsMenu{
 [self openHybridHealthVisualDeck];
 return;
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 CGFloat liveDV = (obd.hvBlockMaxV > 5.0) ? (obd.hvBlockMaxV - obd.hvBlockMinV) : 0.0;
 NSString *fanTag = (obd.manualHVFanSpeed > 0) ? [NSString stringWithFormat:@"Manual L%ld", (long)obd.manualHVFanSpeed] : (obd.autoHVFanBoostEnabled ? [NSString stringWithFormat:@"Auto (L%ld)", (long)obd.activeHVFanCommanded] : @"ECU");
 NSString *pmpTag = (obd.coolantTempC >= 98.0 || obd.inverterTempC >= 68.0) ? @"⚠️ ร้อน" : @"ปั๊มน้ำปกติ";
 NSString *msg=[NSString stringWithFormat:@"SOC %.1f%% • ΔV %.2fV • HV %.1f°C • 🌀 %@\n🌡️ ECT %.0f°C • ⚡ INV %.0f°C (%@) • 🔋 12V %.2fV",
               obd.hybridBatterySOC, liveDV, obd.hvBatteryTempC, fanTag, obd.coolantTempC, obd.inverterTempC, pmpTag, obd.auxBatteryVoltage];
 TRDSettingsMenu *m=[self settingsMenu:@"🔋 ระบบไฮบริด & พัดลมแบตอัจฉริยะ (7E2)" message:msg];
 [m addAction:[TRDSettingAction actionWithTitle:obd.autoHVFanBoostEnabled?@"✓ 🌀 พัดลมแบตอัตโนมัติ (เร่งเมื่อ ≥37°C): ON":@"🌀 พัดลมแบตอัตโนมัติ (เร่งเมื่อ ≥37°C): OFF" style:0 handler:^(TRDSettingAction *a){
  [obd setManualHVFanSpeed:0];
  BOOL nextOn = !obd.autoHVFanBoostEnabled;
  [obd setAutoHVFanBoostEnabled:nextOn];
  [self showVoiceToast:(nextOn ? @"✅ เปิดระบบพัดลมแบตอัจฉริยะอัตโนมัติแล้วครับ" : @"⏸️ ปิดพัดลมอัจฉริยะ (ใช้ค่าโรงงานเดิม)") color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:2.4];
  [self openHybridDiagnosticsMenu];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:(obd.manualHVFanSpeed==6)?@"✓ ❄️ บังคับพัดลมแบตแรงสุด เบอร์ 6 (แตะยกเลิก)":@"❄️ บังคับพัดลมแบตแรงสุด เบอร์ 6 (MAX COOL)" style:0 handler:^(TRDSettingAction *a){
  NSInteger nextSpd = (obd.manualHVFanSpeed==6)?0:6;
  [obd setManualHVFanSpeed:nextSpd];
  [self showVoiceToast:(nextSpd==6 ? (obd.isConnected ? @"❄️ สั่งเร่งพัดลมแบตเบอร์ 6 สูงสุดแล้ว!" : @"❄️ ตั้งพัดลมเบอร์ 6 ล่วงหน้าแล้ว (ทำงานทันทีเมื่อต่อ OBD2)") : @"🌀 กลับสู่โหมดพัดลมอัตโนมัติแล้วครับ") color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:2.6];
  [self openHybridDiagnosticsMenu];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:(obd.manualHVFanSpeed==4)?@"✓ 🌬️ บังคับพัดลมแบตระดับกลาง เบอร์ 4 (แตะยกเลิก)":@"🌬️ บังคับพัดลมแบตระดับกลาง เบอร์ 4" style:0 handler:^(TRDSettingAction *a){
  NSInteger nextSpd = (obd.manualHVFanSpeed==4)?0:4;
  [obd setManualHVFanSpeed:nextSpd];
  [self showVoiceToast:(nextSpd==4 ? (obd.isConnected ? @"🌬️ สั่งเร่งพัดลมแบตเบอร์ 4 แล้วครับ" : @"🌬️ ตั้งพัดลมเบอร์ 4 ล่วงหน้าแล้ว (ทำงานทันทีเมื่อต่อ OBD2)") : @"🌀 กลับสู่โหมดพัดลมอัตโนมัติแล้วครับ") color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:2.6];
  [self openHybridDiagnosticsMenu];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🔍 สแกน / วิเคราะห์โค้ดไฟโชว์ (PRIUS DTC ไทย)" style:0 handler:^(TRDSettingAction *a){
  [self openDTCScannerMenu];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🔕 ตั้งเสียงถอยหลังเรือนไมล์ (ติ๊ดเดียว / ต่อเนื่อง)" style:0 handler:^(TRDSettingAction *a){
  [self openReverseBeepMenu];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"📲 ส่งรายงานวิเคราะห์แบต HV 14 บล็อกเข้า Telegram" style:0 handler:^(TRDSettingAction *a){
  [self sendHVHealthReportToTelegram];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"📈 ดูประวัติความร้อน & สุขภาพแบตสะสมบนเครื่อง" style:0 handler:^(TRDSettingAction *a){
  [self openHVThermalHistoryMenu];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🔙 ปิดหน้าต่าง" style:0 handler:^(TRDSettingAction *a){
  [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
 }]];
 [self presentSettingsMenu:m];
}

-(void)openHVThermalHistoryMenu{
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 NSArray *logs=[obd savedHVThermalHealthLogs];
 NSString *hdr=[NSString stringWithFormat:@"บันทึกอัตโนมัติเมื่อแบต ≥38.5°C หรือ ΔV ≥0.25V\nสูงสุดรอบนี้: แบต %.1f°C • ΔV %.2fV (%lu รายการสะสม)",
  MAX(obd.hvBatteryTempC, obd.sessionPeakHVTempC), obd.sessionPeakDeltaV, (unsigned long)logs.count];
 TRDSettingsMenu *m=[self settingsMenu:@"📈 ประวัติความร้อน & สุขภาพแบตไฮบริด" message:hdr];
 if(logs.count == 0){
  [m addAction:[TRDSettingAction actionWithTitle:@"✅ ยังไม่พบเหตุการณ์แบตร้อนสูง • สุขภาพแบตปกติดี" style:0 handler:^(TRDSettingAction *a){
   [self openHybridDiagnosticsMenu];
  }]];
 }else{
  NSUInteger lim = MIN((NSUInteger)10, logs.count);
  for(NSUInteger i=0; i<lim; i++){
   NSDictionary *d = logs[i];
   NSString *row = [NSString stringWithFormat:@"📅 %@ • 🌡️%.1f°C • ΔV %.2fV • 🌀L%@",
    d[@"at"]?:@"-", [d[@"hvC"] doubleValue], [d[@"dv"] doubleValue], d[@"fan"]?:@0];
   [m addAction:[TRDSettingAction actionWithTitle:row style:0 handler:^(TRDSettingAction *a){}]];
  }
 }
 [m addAction:[TRDSettingAction actionWithTitle:@"📲 ส่งประวัติ & วิเคราะห์สุขภาพแบตเข้า Telegram" style:0 handler:^(TRDSettingAction *a){
  [self sendHVHealthReportToTelegram];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"↩️ กลับหน้าข้อมูลระบบไฮบริด" style:0 handler:^(TRDSettingAction *a){
  [self openHybridDiagnosticsMenu];
 }]];
 [self presentSettingsMenu:m];
}

-(void)sendHVHealthReportToTelegram{
 NSDictionary *cfg = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/telegram-config.plist"];
 NSString *token = [cfg[@"token"] isKindOfClass:[NSString class]] ? cfg[@"token"] : @"";
 NSString *chatId = [cfg[@"chatId"] isKindOfClass:[NSString class]] ? cfg[@"chatId"] : @"";
 if(!token.length || !chatId.length){
  [self showVoiceToast:@"⚠️ ยังไม่ได้ตั้งค่า Telegram (เปิดบอท @cardash_monitor_bot แล้วกด Start 1 ครั้ง)" color:[UIColor colorWithRed:1.0 green:0.75 blue:0.25 alpha:1.0] autoHide:3.5];
  return;
 }
 TRDOBDClient *obd = [TRDOBDClient sharedClient];
 NSArray *blocks = obd.hvBlockVoltages;
 double liveDV = (obd.hvBlockMaxV > 5.0) ? (obd.hvBlockMaxV - obd.hvBlockMinV) : 0.0;
 NSInteger minIdx = -1, maxIdx = -1;
 double minV = 999.0, maxV = 0.0;
 if(blocks.count == 14){
  for(NSInteger i=0; i<14; i++){
   double v = [blocks[i] doubleValue];
   if(v > 1.0){
    if(v < minV){ minV = v; minIdx = i + 1; }
    if(v > maxV){ maxV = v; maxIdx = i + 1; }
   }
  }
  if(maxV > minV && minV < 999.0) liveDV = maxV - minV;
 }
 NSString *grade = @"รอเชื่อมต่อ OBD2 (vLinker MC+)";
 if(obd.isConnected){
  if(blocks.count == 14 && maxV > 5.0){
   if(liveDV <= 0.15 && obd.hvBatteryTempC < 38.0) grade = @"A+ ปกติดีเยี่ยม (เซลล์สมดุลมาก)";
   else if(liveDV <= 0.25 && obd.hvBatteryTempC < 41.0) grade = @"A ปกติ (ใช้งานได้ดี)";
   else if(liveDV <= 0.40) grade = @"B ควรเฝ้าระวัง (เริ่มมีความต่างแรงดัน)";
   else grade = [NSString stringWithFormat:@"⚠️ ควรเช็กเซลล์แบต (บล็อก #%ld อ่อนสุด)", (long)MAX(1, minIdx)];
  }else{
   grade = (obd.hvBatteryTempC >= 40.0) ? @"⚠️ แบตร้อนสูง ควรเร่งพัดลม" : @"กำลังอ่านค่า 14 บล็อก (PID 2181)";
  }
 }
 NSDateFormatter *df = [[NSDateFormatter alloc] init];
 df.dateFormat = @"dd/MM/yyyy HH:mm";
 NSString *nowStr = [df stringFromDate:[NSDate date]] ?: @"";
 NSString *fanTag = (obd.activeHVFanCommanded > 0) ? [NSString stringWithFormat:@"L%ld", (long)obd.activeHVFanCommanded] : @"AUTO";
 NSMutableString *txt = [NSMutableString stringWithFormat:
  @"🔋 รายงานวิเคราะห์แบตไฮบริด PRIUS (14 Blocks)\n"
  "📅 %@ • เกรด: %@\n\n"
  "📊 ค่าสดระบบไฮบริด:\n"
  "• SOC: %.1f%% | PACK: %.1f V | LOAD: %+.2f A\n"
  "• ΔV: %.2f V | อุณหภูมิ HV: %.1f°C (ลมดูด %.1f°C • พัดลม %@)\n"
  "• เครื่องยนต์: ECT %.0f°C • INV %.0f°C • แบต 12V: %.2fV\n"
  "• สูงสุดรอบนี้: แบต %.1f°C • ΔV %.2fV\n",
  nowStr, grade,
  obd.hybridBatterySOC, obd.hvPackVoltage, obd.hvPackCurrent,
  liveDV, obd.hvBatteryTempC, obd.hvIntakeTempC, fanTag,
  obd.coolantTempC, obd.inverterTempC, obd.auxBatteryVoltage,
  MAX(obd.hvBatteryTempC, obd.sessionPeakHVTempC), obd.sessionPeakDeltaV];
 if(blocks.count == 14 && maxV > 5.0){
  [txt appendFormat:@"\n🔬 แรงดันรายบล็อก (แข็งสุด B%02ld %.2fV / อ่อนสุด B%02ld %.2fV):\n",
   (long)maxIdx, maxV, (long)minIdx, minV];
  for(NSInteger i=0; i<14; i+=2){
   [txt appendFormat:@"B%02ld: %.2fV  |  B%02ld: %.2fV\n",
    (long)(i+1), [blocks[i] doubleValue], (long)(i+2), [blocks[i+1] doubleValue]];
  }
 }else{
  [txt appendString:@"\n🔬 แรงดัน 14 บล็อก: ยังไม่มีข้อมูลสด (เสียบ vLinker MC+ และบิด READY เพื่ออ่านครบ 14 บล็อก)\n"];
 }
 NSArray *logs = [obd savedHVThermalHealthLogs];
 [txt appendFormat:@"\n📈 ประวัติเตือนความร้อน/ΔV สะสม: %lu รายการ", (unsigned long)logs.count];
 if(logs.count > 0){
  [txt appendString:@"\n"];
  NSUInteger lim = MIN((NSUInteger)3, logs.count);
  for(NSUInteger i=0; i<lim; i++){
   NSDictionary *d = logs[i];
   [txt appendFormat:@"• %@ | %.1f°C | ΔV %.2fV | Fan L%@\n", d[@"at"]?:@"-", [d[@"hvC"] doubleValue], [d[@"dv"] doubleValue], d[@"fan"]?:@0];
  }
 }

 [self showVoiceToast:@"📲 กำลังส่งรายงานวิเคราะห์แบต HV เข้า Telegram..." color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:2.2];
 NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.telegram.org/bot%@/sendMessage", token]];
 NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u];
 req.HTTPMethod = @"POST";
 req.timeoutInterval = 12.0;
 [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
 req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"chat_id": chatId, @"text": txt} options:0 error:nil];
 __weak typeof(self) weakSelf = self;
 [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err){
  NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
  dispatch_async(dispatch_get_main_queue(), ^{
   if(!err && code >= 200 && code < 300){
    [weakSelf showVoiceToast:@"✅ ส่งรายงานวิเคราะห์แบต HV 14 บล็อกเข้า Telegram เรียบร้อย!" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:3.2];
   }else{
    [weakSelf showVoiceToast:@"⚠️ ส่ง Telegram ไม่สำเร็จ (เช็กอินเทอร์เน็ต/ฮอตสปอต)" color:[UIColor colorWithRed:1.0 green:0.42 blue:0.42 alpha:1.0] autoHide:3.2];
   }
  });
 }] resume];
}

-(void)openDTCScannerMenu{
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 NSString *msg = nil;
 if(!obd.isConnected){
  msg = @"⚠️ ยังไม่ได้เชื่อมต่อ vLinker MC+ • เปิดสวิตช์รถ (IG-ON / READY) แล้วกดเริ่มสแกนครับ";
 }else if(obd.dtcScanInProgress){
  msg = @"⏳ กำลังสแกนกล่องเครื่องยนต์ (7E0), ไฮบริด/แบต (7E2) และเบรก ABS (7B0)...";
 }else if(obd.detectedDTCs.count == 0){
  msg = [NSString stringWithFormat:@"✅ ไม่พบรหัสไฟโชว์ผิดปกติ (%@) • เครื่องยนต์ ไฮบริด และเบรกปกติ", obd.lastDTCScanTimeText ?: @"พร้อมสแกน"];
 }else{
  msg = [NSString stringWithFormat:@"🚨 พบรหัสแจ้งเตือน %lu รายการ (%@) • แตะที่รหัสเพื่ออ่านคำวิเคราะห์ภาษาไทย", (unsigned long)obd.detectedDTCs.count, obd.lastDTCScanTimeText ?: @""];
 }
 TRDSettingsMenu *m=[self settingsMenu:@"🔍 สแกน & วิเคราะห์โค้ดไฟโชว์ (PRIUS DTC)" message:msg];
 for(NSString *dtcLine in obd.detectedDTCs){
  NSString *lineCopy = [dtcLine copy];
  [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"⚠️ %@", lineCopy] style:0 handler:^(TRDSettingAction *a){
   [self showFeatureExplanation:@"🔍 คำวิเคราะห์รหัสปัญหา (PRIUS DTC)" body:[NSString stringWithFormat:@"%@\n\nคำแนะนำเบื้องต้น:\n• หากเป็นรหัสระบบน้ำหล่อเย็น/ปั๊มน้ำ (P0A93, P261B) ควรจอดพักห้ามฝืนขับต่อเพื่อป้องกันเครื่อง/อินเวอร์เตอร์ร้อนจัด\n• ระบบบันทึกประวัตินี้เก็บไว้ในเครื่องให้ช่างตรวจสอบย้อนหลังได้ตลอดครับ", lineCopy]];
  }]];
 }
 [m addAction:[TRDSettingAction actionWithTitle:@"🔎 เริ่มสแกนโค้ดจริงจากรถ (เครื่องยนต์ + ไฮบริด + ABS)" style:0 handler:^(TRDSettingAction *a){
  if([obd scanAllPriusDTCs]){
   [self showVoiceToast:@"🔎 กำลังสแกนกล่อง 7E0 / 7E2 / 7B0..." color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:2.2];
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
    [self openDTCScannerMenu];
   });
   [self openDTCScannerMenu];
  }else{
   [obd ensureConnectedOrScan];
   [self showFeatureExplanation:@"📡 รอเชื่อมต่อกล่อง OBD2 ในรถ (vLinker MC+)" body:@"ปุ่มสแกนทำงานปกติครับ! ตอนนี้ iPad ยังไม่ได้จับคู่สัญญาณกับกล่อง OBD2 ในรถ\n\n• เมื่อนำเครื่องไปเปิดสวิตช์รถ Prius (IG-ON หรือ READY) ระบบจะเชื่อมต่ออัตโนมัติ แล้วกดสแกนโค้ดจริงได้ทันที\n• หากต้องการทดลองดูตัวอย่างการวิเคราะห์โค้ดภาษาไทยตอนนี้ กดปุ่ม '🧪 ทดลองจำลองสแกนโค้ดตัวอย่าง' ในเมนูได้เลยครับ"];
  }
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🧪 ทดลองจำลองสแกนโค้ดตัวอย่าง (ทดสอบดูคำแปลไทย)" style:0 handler:^(TRDSettingAction *a){
  [obd simulateDemoPriusDTCs];
  [self showVoiceToast:@"🧪 โหลดตัวอย่างโค้ด Prius 3 รายการแล้ว แตะที่รหัสเพื่อดูคำวิเคราะห์ครับ" color:[UIColor colorWithRed:1.0 green:0.82 blue:0.28 alpha:1.0] autoHide:3.0];
  [self openDTCScannerMenu];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🧹 ลบโค้ดไฟโชว์ (ต้องจอดนิ่งเกียร์ P เท่านั้น)" style:0 handler:^(TRDSettingAction *a){
  if(obd.currentSpeedKmh >= 1.0 || ![obd.currentGear isEqualToString:@"P"]){
   [self showFeatureExplanation:@"⚠️ ระบบป้องกันความปลอดภัย" body:@"เพื่อความปลอดภัยของระบบไฮบริด ห้ามลบโค้ดขณะรถเคลื่อนที่ครับ\nกรุณาจอดรถสนิทและเข้าเกียร์ P ก่อนกดลบโค้ดไฟโชว์ครับ"];
   return;
  }
  [self confirmSettingsActionTitle:@"⚠️ ยืนยันการลบโค้ดไฟโชว์ (CLEAR DTC)"
                           message:@"ระบบจะบันทึกประวัติรหัสที่พบเก็บไว้ในเครื่องอัตโนมัติก่อนลบ (หากอะไหล่ยังเสียจริง ไฟจะกลับมาเตือนใหม่)"
                      confirmTitle:@"✅ ยืนยันลบโค้ดไฟโชว์ (เกียร์ P)"
                         onConfirm:^{
   [obd clearAllPriusDTCs];
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
    [self openDTCScannerMenu];
   });
  }];
 }]];
 NSArray *hist = [obd savedDTCHistory];
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"📋 ประวัติโค้ดที่เคยตรวจพบ (%lu ครั้ง)", (unsigned long)hist.count] style:0 handler:^(TRDSettingAction *a){
  TRDSettingsMenu *sub=[self settingsMenu:@"📋 ประวัติโค้ดย้อนหลัง (เก็บไว้ให้ช่างดูได้)" message:(hist.count==0)?@"ยังไม่มีประวัติรหัสไฟโชว์ที่เคยบันทึกไว้ครับ":@"แตะรายการเพื่อดูรายละเอียดรหัสที่บันทึกไว้:"];
  NSUInteger lim = MIN((NSUInteger)8, hist.count);
  for(NSUInteger i=0; i<lim; i++){
   NSDictionary *r = hist[i];
   NSArray *cs = r[@"codes"];
   NSString *joined = [cs componentsJoinedByString:@" | "];
   NSString *rowT = [NSString stringWithFormat:@"[%@] %@", r[@"at"]?:@"-", joined];
   NSString *bodyT = [NSString stringWithFormat:@"บันทึกเมื่อ: %@ (แบต %.0f°C / น้ำ %.0f°C)\n\n%@", r[@"at"]?:@"-", [r[@"hvTemp"] doubleValue], [r[@"ect"] doubleValue], [cs componentsJoinedByString:@"\n"]];
   [sub addAction:[TRDSettingAction actionWithTitle:rowT style:0 handler:^(TRDSettingAction *y){
    [self showFeatureExplanation:@"📋 รายละเอียดโค้ดย้อนหลัง" body:bodyT];
   }]];
  }
  [sub addAction:[TRDSettingAction actionWithTitle:@"↩️ กลับหน้าสแกนโค้ด DTC" style:0 handler:^(TRDSettingAction *x){[self openDTCScannerMenu];}]];
  [self presentSettingsMenu:sub];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"↩️ กลับหน้า CAR SETTINGS" style:0 handler:^(TRDSettingAction *a){
  [self carSettings];
 }]];
 [self presentSettingsMenu:m];
}

-(void)openReverseBeepMenu{
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 NSString *curTxt = obd.reverseBeepStatusText ?: @"ยังไม่ได้อ่านค่า";
 NSString *msg = [NSString stringWithFormat:@"สถานะปัจจุบัน: %@ • ปรับเฉพาะเสียงติ๊ดเรือนไมล์รถ (7C0)\nเสียงเซนเซอร์กะระยะกันชนท้ายยังคงดังเตือนปกติ 100%% ไม่ถูกรบกวนครับ", curTxt];
 TRDSettingsMenu *m=[self settingsMenu:@"🔕 ตั้งค่าเสียงติ๊ดเกียร์ถอยหลัง (PRIUS 7C0)" message:msg];
 [m addAction:[TRDSettingAction actionWithTitle:(obd.reverseBeepMode==1)?@"✓ 🔕 ดังติ๊ดเดียวตอนเข้าเกียร์ R (แนะนำ • ฟังเซนเซอร์ถอยชัด)":@"🔕 ตั้งให้ดังติ๊ดเดียวตอนเข้าเกียร์ R (แนะนำ • ฟังเซนเซอร์ถอยชัด)" style:0 handler:^(TRDSettingAction *a){
  BOOL sentNow = [obd setPriusReverseSingleBeep:YES];
  [self showVoiceToast:(sentNow ? @"✅ ตั้งเรือนไมล์รถ & iPad ให้ดังติ๊ดเดียวแล้วครับ!" : @"✅ บันทึกโหมดติ๊ดเดียวแล้ว (จะซิงก์เข้าเรือนไมล์รถอัตโนมัติทันทีที่ต่อ OBD2)") color:[UIColor colorWithRed:0.25 green:0.98 blue:0.55 alpha:1.0] autoHide:3.0];
  [self openReverseBeepMenu];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:(obd.reverseBeepMode==0)?@"✓ 🔔 ดังติ๊ดต่อเนื่องตลอดเวลา (ค่าโรงงานเดิม)":@"🔔 คืนค่าให้ดังติ๊ดต่อเนื่องตลอดเวลา (ค่าโรงงานเดิม)" style:0 handler:^(TRDSettingAction *a){
  BOOL sentNow = [obd setPriusReverseSingleBeep:NO];
  [self showVoiceToast:(sentNow ? @"✅ คืนค่าเสียงถอยหลังต่อเนื่องตามโรงงานแล้วครับ" : @"✅ บันทึกค่าต่อเนื่องแล้ว (จะซิงก์เข้าเรือนไมล์รถอัตโนมัติเมื่อต่อ OBD2)") color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:3.0];
  [self openReverseBeepMenu];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🔎 อ่านค่าปัจจุบันจากกล่องเรือนไมล์รถ (7C0 21AC)" style:0 handler:^(TRDSettingAction *a){
  if([obd queryPriusReverseBeepMode]){
   [self showVoiceToast:@"🔎 กำลังอ่านค่าเสียงถอยจากกล่องเรือนไมล์ 7C0..." color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:2.0];
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.0*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
    [self openReverseBeepMenu];
   });
  }else{
   [self showFeatureExplanation:@"📡 รอเชื่อมต่อกล่อง OBD2 ในรถ" body:@"การอ่านค่าปัจจุบันจากเรือนไมล์รถ (7C0 21AC) ต้องเปิดสวิตช์รถและเชื่อม vLinker MC+ ก่อนครับ\n\nแต่คุณสามารถกดเลือก '🔕 ตั้งให้ดังติ๊ดเดียว' ไว้ล่วงหน้าได้เลย ระบบจะส่งคำสั่งเข้าเรือนไมล์รถให้อัตโนมัติทันทีที่เปิดรถครับ!"];
  }
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"↩️ กลับหน้า CAR SETTINGS" style:0 handler:^(TRDSettingAction *a){
  [self carSettings];
 }]];
 [self presentSettingsMenu:m];
}

-(void)navigateByPlaceQueryFromMobile:(NSString *)query fallbackName:(NSString *)fallbackName autoStart:(BOOL)autoStart{
 NSString *cleanQ = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
 if(!cleanQ.length) return;
 NSDictionary *lastCmd = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/mobile-cmd.plist"];
 BOOL useCarPlay = [[lastCmd[@"mode"] isKindOfClass:[NSString class]] ? lastCmd[@"mode"] : @"" isEqualToString:@"carplay"];
 CLLocation *sysLoc = self.fix ?: [[CLLocationManager alloc] init].location;
 NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
 double savedLat = [ud doubleForKey:@"TRDLastKnownLat"];
 double savedLon = [ud doubleForKey:@"TRDLastKnownLon"];
 CLLocationDegrees baseLat = sysLoc ? sysLoc.coordinate.latitude : ((fabs(savedLat) > 0.5) ? savedLat : 14.0750);
 CLLocationDegrees baseLon = sysLoc ? sysLoc.coordinate.longitude : ((fabs(savedLon) > 0.5) ? savedLon : 100.6450);
 CLLocation *curLoc = [[CLLocation alloc] initWithLatitude:baseLat longitude:baseLon];

 void (^runSearchWithRadius)(CLLocationDistance, BOOL) = ^(CLLocationDistance radiusM, BOOL allowWiderRetry){
  MKLocalSearchRequest *req = [[MKLocalSearchRequest alloc] init];
  req.naturalLanguageQuery = cleanQ;
  req.region = MKCoordinateRegionMakeWithDistance(CLLocationCoordinate2DMake(baseLat, baseLon), radiusM, radiusM);
  MKLocalSearch *search = [[MKLocalSearch alloc] initWithRequest:req];
  __weak typeof(self) weakSelf = self;
  [search startWithCompletionHandler:^(MKLocalSearchResponse *resp, NSError *err){
   dispatch_async(dispatch_get_main_queue(), ^{
    Dashboard *v = weakSelf;
    if(!v) return;
    MKMapItem *best = nil;
    double bestDist = 1e15;
    for(MKMapItem *it in resp.mapItems){
     if(!it.placemark.location) continue;
     double d = [curLoc distanceFromLocation:it.placemark.location];
     if(d <= radiusM * 1.6 && d < bestDist){ bestDist = d; best = it; }
    }
    if(best){
     NSString *nm = best.name.length ? best.name : (fallbackName.length ? fallbackName : cleanQ);
     NSString *ad = best.placemark.title.length ? best.placemark.title : @"📱 ค้นหาใกล้รถ";
     if(useCarPlay) [v openCarPlayToLat:best.placemark.coordinate.latitude lon:best.placemark.coordinate.longitude name:nm address:ad autoStart:autoStart];
     else [v openMapToLat:best.placemark.coordinate.latitude lon:best.placemark.coordinate.longitude name:nm address:ad autoStart:autoStart];
     [v showVoiceToast:[NSString stringWithFormat:@"📍 %@ (ห่าง %.1f กม.)", nm, bestDist / 1000.0] color:[UIColor colorWithRed:0.25 green:0.98 blue:0.58 alpha:1.0] autoHide:4.0];
    } else if(allowWiderRetry){
     MKLocalSearchRequest *req2 = [[MKLocalSearchRequest alloc] init];
     req2.naturalLanguageQuery = cleanQ;
     req2.region = MKCoordinateRegionMakeWithDistance(CLLocationCoordinate2DMake(baseLat, baseLon), 22000, 22000);
     [[[MKLocalSearch alloc] initWithRequest:req2] startWithCompletionHandler:^(MKLocalSearchResponse *r2, NSError *e2){
      dispatch_async(dispatch_get_main_queue(), ^{
       Dashboard *v2 = weakSelf;
       if(!v2) return;
       MKMapItem *b2 = nil; double d2Best = 1e15;
       for(MKMapItem *it in r2.mapItems){
        if(!it.placemark.location) continue;
        double d = [curLoc distanceFromLocation:it.placemark.location];
        if(d < d2Best){ d2Best = d; b2 = it; }
       }
       if(b2){
        NSString *nm = b2.name.length ? b2.name : cleanQ;
        NSString *ad = b2.placemark.title.length ? b2.placemark.title : @"📱 ค้นหาจากมือถือ";
        if(useCarPlay) [v2 openCarPlayToLat:b2.placemark.coordinate.latitude lon:b2.placemark.coordinate.longitude name:nm address:ad autoStart:autoStart];
        else [v2 openMapToLat:b2.placemark.coordinate.latitude lon:b2.placemark.coordinate.longitude name:nm address:ad autoStart:autoStart];
        [v2 showVoiceToast:[NSString stringWithFormat:@"📍 %@ (ห่าง %.1f กม.)", nm, d2Best / 1000.0] color:[UIColor colorWithRed:0.25 green:0.98 blue:0.58 alpha:1.0] autoHide:4.0];
       } else {
        [v2 openMapWithSearchQuery:cleanQ];
       }
      });
     }];
    } else {
     [v openMapWithSearchQuery:cleanQ];
    }
   });
  }];
 };
 runSearchWithRadius(6000.0, YES);
}

-(void)resolveAndNavigateMobileInput:(NSString *)rawInput autoStart:(BOOL)autoStart{
 NSDictionary *lastCmd = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/mobile-cmd.plist"];
 BOOL useCarPlay = [[lastCmd[@"mode"] isKindOfClass:[NSString class]] ? lastCmd[@"mode"] : @"" isEqualToString:@"carplay"];
 void (^openTargetMap)(Dashboard *, double, double, NSString *, NSString *, BOOL) = ^(Dashboard *d, double lt, double ln, NSString *nm, NSString *ad, BOOL go){
  if(useCarPlay)[d openCarPlayToLat:lt lon:ln name:nm address:ad autoStart:go];
  else [d openMapToLat:lt lon:ln name:nm address:ad autoStart:go];
 };

 NSString *trimmed = [rawInput stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
 if(!trimmed.length) return;

 NSString *sharedTitle = nil;
 NSString *urlString = nil;
 NSRegularExpression *urlRe = [NSRegularExpression regularExpressionWithPattern:@"https?://[^\\s]+" options:NSRegularExpressionCaseInsensitive error:nil];
 NSTextCheckingResult *um = [urlRe firstMatchInString:trimmed options:0 range:NSMakeRange(0, trimmed.length)];
 if(um){
  urlString = [trimmed substringWithRange:um.range];
  NSString *before = [[trimmed substringToIndex:um.range.location] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\r\n-•:"]];
  if(before.length > 0 && before.length < 120) sharedTitle = before;
 }

 double lat = 0, lon = 0;
 NSString *placeName = sharedTitle;
 if(TRDExtractLatLonFromText(trimmed, &lat, &lon, &placeName)){
  NSString *finalName = placeName.length ? placeName : @"📍 หมุดจาก Google Maps มือถือ";
  openTargetMap(self, lat, lon, finalName, @"📱 ส่งตรงจาก Google Maps มือถือ", autoStart);
  [self showVoiceToast:[NSString stringWithFormat:@"📍 รับพิกัดจากมือถือ: %@", finalName] color:[UIColor colorWithRed:0.25 green:0.98 blue:0.58 alpha:1.0] autoHide:4.0];
  return;
 }

 if(urlString.length > 0){
  NSURL *u = [NSURL URLWithString:urlString];
  if(u){
   // Pre-open target map view immediately (<50ms visual response!) while 302 redirect resolves!
   self.mapNavigationAuthorized = YES;
   self.navGuardUntil = 0;
   if(useCarPlay){ [self openCarPlay]; if(self.carplayGridMode)[self toggleCarPlayGrid]; }
   else { [self openMap]; }
   [self showVoiceToast:@"📱 กำลังดึงพิกัดจากลิงก์ Google Maps มือถือ..." color:[UIColor colorWithRed:0.25 green:0.92 blue:1.0 alpha:1.0] autoHide:2.5];
   NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:5.5];
   [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1" forHTTPHeaderField:@"User-Agent"];
   TRDFastRedirectDelegate *redirDel = [TRDFastRedirectDelegate new];
   NSURLSession *fastSess = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration] delegate:redirDel delegateQueue:nil];
   __weak typeof(self) weakSelf = self;
   [[fastSess dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err){
    [fastSess finishTasksAndInvalidate];
    NSString *finalURL = redirDel.interceptedURL.length ? redirDel.interceptedURL : (resp.URL.absoluteString ?: urlString);
    NSString *html = data.length ? ([[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, MIN((NSUInteger)65536, data.length))] encoding:NSUTF8StringEncoding] ?: @"") : @"";
    double rLat = 0, rLon = 0;
    NSString *rName = sharedTitle;
    BOOL found = TRDExtractLatLonFromText(finalURL, &rLat, &rLon, &rName);
    if(!found && html.length > 0){
     found = TRDExtractLatLonFromText(html, &rLat, &rLon, &rName);
     if(!rName.length){
      NSRegularExpression *tRe = [NSRegularExpression regularExpressionWithPattern:@"<title>([^<]+)</title>" options:NSRegularExpressionCaseInsensitive error:nil];
      NSTextCheckingResult *tm = [tRe firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
      if(tm && tm.numberOfRanges >= 2){
       NSString *tStr = [[html substringWithRange:[tm rangeAtIndex:1]] stringByReplacingOccurrencesOfString:@" - Google Maps" withString:@""];
       tStr = [tStr stringByReplacingOccurrencesOfString:@"Google Maps" withString:@""];
       tStr = [tStr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
       if(tStr.length > 0 && tStr.length < 100) rName = tStr;
      }
     }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
     Dashboard *v = weakSelf;
     if(!v) return;
     if(found){
      NSString *bestName = rName.length ? rName : @"📍 หมุดจาก Google Maps มือถือ";
      openTargetMap(v, rLat, rLon, bestName, @"📱 ส่งตรงจาก Google Maps มือถือ", autoStart);
      [v showVoiceToast:[NSString stringWithFormat:@"📍 นำทางไป: %@", bestName] color:[UIColor colorWithRed:0.25 green:0.98 blue:0.58 alpha:1.0] autoHide:4.0];
     } else if(rName.length > 0){
      [v navigateByPlaceQueryFromMobile:rName fallbackName:rName autoStart:autoStart];
     } else {
      NSURLComponents *comp = [NSURLComponents componentsWithString:finalURL];
      NSString *qParam = nil;
      for(NSURLQueryItem *qi in comp.queryItems){
       if([@[@"q", @"query", @"daddr", @"destination"] containsObject:qi.name.lowercaseString] && qi.value.length){
        qParam = qi.value; break;
       }
      }
      if(qParam.length){
       [v navigateByPlaceQueryFromMobile:qParam fallbackName:sharedTitle autoStart:autoStart];
      } else {
       [v showVoiceToast:@"⚠️ ลิงก์นี้ไม่มีตัวเลขพิกัด กรุณาพิมพ์ชื่อสถานที่แทนครับ" color:[UIColor colorWithRed:1.0 green:0.65 blue:0.25 alpha:1.0] autoHide:4.0];
      }
     }
    });
   }] resume];
   return;
  }
 }

 [self navigateByPlaceQueryFromMobile:trimmed fallbackName:sharedTitle autoStart:autoStart];
}

-(void)smartWarnPillTapped:(UIButton *)sender{
 NSInteger kind = [sender.accessibilityHint integerValue];
 if(kind == 1){
  [[TRDOBDClient sharedClient] setManualHVFanSpeed:6];
  [self showVoiceToast:@"🚀 สั่งเร่งพัดลมแบตไฮบริดระดับ 6 เต็มกำลังทันที!" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.65 alpha:1.0] autoHide:3.5];
 } else if(kind == 2){
  [self showVoiceToast:@"🌡️ อุณหภูมิน้ำหล่อเย็นสูง แนะนำลดภาระเครื่องยนต์และสังเกตพัดลมหม้อน้ำครับ" color:[UIColor colorWithRed:1.0 green:0.75 blue:0.25 alpha:1.0] autoHide:4.0];
 } else if(kind == 3){
  [self showVoiceToast:@"🔋 แรงดันแบตลูกเล็ก 12V ต่ำ แนะนำเข้า READY เพื่อชาร์จไฟจาก Inverter ครับ" color:[UIColor colorWithRed:1.0 green:0.78 blue:0.28 alpha:1.0] autoHide:4.0];
 } else if(kind == 4){
  if(!self.nightMode) [self toggleNight];
  [self showVoiceToast:@"🌙 ลดภาระความร้อนจอ iPad และเปิดโหมดถนอมหน้าจอเรียบร้อยครับ" color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:3.5];
 } else if(kind == 5){
  [self showVoiceToast:@"⚡ โปรดลดความเร็วให้อยู่ในระดับปลอดภัยครับ" color:[UIColor colorWithRed:1.0 green:0.62 blue:0.25 alpha:1.0] autoHide:3.0];
 } else if(kind == 6){
  [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"TRDRestAlertAcked"];
  [self navigateToNearestRestArea];
 }
}

-(void)cycleDriveHVFanBoost{
 TRDOBDClient *obd = [TRDOBDClient sharedClient];
 NSInteger cur = obd.activeHVFanCommanded;
 NSInteger next = (cur == 0) ? 4 : ((cur < 6) ? 6 : 0);
 [obd setManualHVFanSpeed:next];
 NSString *lbl = (next == 0) ? @"AUTO (อัตโนมัติ)" : ((next == 6) ? @"ระดับ 6 (แรงสุด)" : [NSString stringWithFormat:@"ระดับ %ld", (long)next]);
 UILabel *bH = (UILabel *)[self.driveBatteryCard viewWithTag:811];
 if (bH) bH.text = (next > 0) ? [NSString stringWithFormat:@"⚡ HV BATTERY • 🌀 L%ld", (long)next] : @"⚡ HV BATTERY • 🌀 AUTO";
 [self showVoiceToast:[NSString stringWithFormat:@"🌀 พัดลมแบต HV: %@ (แตะการ์ดอีกครั้งเพื่อสลับ)", lbl] color:[UIColor colorWithRed:0.25 green:0.98 blue:0.65 alpha:1.0] autoHide:3.0];
}

-(void)handleMobileCommandPlist{
 static NSString *sLastCmdToken = nil;
 NSDictionary *cmd = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/mobile-cmd.plist"];
 if(![cmd isKindOfClass:[NSDictionary class]]) return;
 NSString *tok = [cmd[@"token"] isKindOfClass:[NSString class]] ? cmd[@"token"] : @"";
 if(!tok.length || [tok isEqualToString:sLastCmdToken]) return;
 sLastCmdToken = tok;
 double atTs = [cmd[@"at"] doubleValue];
 if(atTs > 0 && fabs([[NSDate date] timeIntervalSince1970] - atTs) > 20.0) return;

 NSString *action = [cmd[@"action"] isKindOfClass:[NSString class]] ? cmd[@"action"] : @"";
 NSString *val = [cmd[@"value"] isKindOfClass:[NSString class]] ? cmd[@"value"] : @"";
 NSString *mode = [cmd[@"mode"] isKindOfClass:[NSString class]] ? cmd[@"mode"] : @"";
 BOOL autoStart = [cmd[@"autoStart"] boolValue];

 if([action isEqualToString:@"nav"]){
  [self resolveAndNavigateMobileInput:val autoStart:autoStart];
 } else if([action isEqualToString:@"music_cmd"]){
  if([val isEqualToString:@"next"]){ [self miniNext]; }
  else if([val isEqualToString:@"prev"]){ [self miniPrev]; }
  else { [self miniPlay]; }
 } else if([action isEqualToString:@"music_search"] && val.length > 0){
  notify_post("com.codex.trd.youtube.pause");
  self.youtubeSource = NO;
  NSDictionary *req = @{@"pending": @YES, @"query": val, @"at": [NSDate date]};
  [req writeToFile:@"/var/mobile/codex-car/voice-search.plist" atomically:YES];
  [self showVoiceToast:[NSString stringWithFormat:@"🎵 เล่นเพลง (audioNINJA): %@", val] color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:3.5];
  notify_post("com.codex.trd.music.voicesearch");
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   [self send:@"com.legacymusic.app"];
  });
 } else if([action isEqualToString:@"eq"] && val.length > 0){
  [self applyEQPreset:val];
  [self showVoiceToast:[NSString stringWithFormat:@"🎚️ เปลี่ยนโทนเสียงเป็น %@", val] color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:2.5];
 } else if([action isEqualToString:@"screen"]){
  [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
  [self hideFeatureExplanation];
  self.navGuardUntil = 0;
  if([val isEqualToString:@"home"]){
   [self homePage];
  } else if([val isEqualToString:@"drive"]){
   self.mapMode = NO; self.carplayMode = NO; self.carplayGridMode = NO; self.tripMode = NO; self.musicMode = NO;
   self.mapContainer.hidden = YES;
   if(!self.driveMode) [self toggleDrive];
   else [self.view setNeedsLayout];
  } else if([val isEqualToString:@"maps"]){
   self.mapNavigationAuthorized = YES; [self openMap];
  } else if([val isEqualToString:@"carplay"]){
   self.mapNavigationAuthorized = YES; [self openCarPlay];
  } else if([val isEqualToString:@"youtube"]){
   [self openYouTubeSource];
  } else if([val isEqualToString:@"music"]){
   [self send:@"com.legacymusic.app"];
  } else if([val isEqualToString:@"camera"]){
   [self openCamera];
  }
 } else if([action isEqualToString:@"hv_fan"]){
  NSInteger spd = MAX(0, MIN(6, [val integerValue]));
  [[TRDOBDClient sharedClient] setManualHVFanSpeed:spd];
  NSString *lbl = (spd == 0) ? @"AUTO อัตโนมัติ" : [NSString stringWithFormat:@"ระดับ %ld", (long)spd];
  [self showVoiceToast:[NSString stringWithFormat:@"🌀 ตั้งพัดลมแบตไฮบริด: %@", lbl] color:[UIColor colorWithRed:0.25 green:0.98 blue:0.65 alpha:1.0] autoHide:3.0];
 } else if([action isEqualToString:@"dtc_scan"]){
  BOOL ok = [[TRDOBDClient sharedClient] scanAllPriusDTCs];
  [self showVoiceToast:ok ? @"🔍 กำลังสแกนโค้ดไฟโชว์ Prius ทุกกล่อง..." : @"⚠️ กรุณาบิดสวิตช์รถเชื่อมกล่อง OBD2 ก่อนสแกนครับ" color:[UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0] autoHide:3.5];
 } else if([action isEqualToString:@"dtc_clear"]){
  BOOL ok = [[TRDOBDClient sharedClient] clearAllPriusDTCs];
  [self showVoiceToast:ok ? @"🧹 ส่งคำสั่งลบโค้ดไฟโชว์ DTC เรียบร้อย!" : @"⚠️ กรุณาบิดสวิตช์รถเชื่อมกล่อง OBD2 ก่อนลบโค้ดครับ" color:[UIColor colorWithRed:1.0 green:0.75 blue:0.25 alpha:1.0] autoHide:3.5];
 } else if([action isEqualToString:@"night_toggle"]){
  [self toggleNight];
 } else if([action isEqualToString:@"blackout"]){
  [self toggleBlackoutScreen];
 } else if([action isEqualToString:@"radio"]){
  if([val isEqualToString:@"stop"]){
   [self playRadio:nil name:nil];
   [self showVoiceToast:@"⏹️ หยุดวิทยุออนไลน์แล้วครับ" color:[UIColor colorWithRed:0.35 green:0.90 blue:1.0 alpha:1.0] autoHide:2.5];
  } else if([val isEqualToString:@"menu"]){
   [self openRadioStationsMenu];
  } else if(val.length > 0){
   NSString *rName = mode.length ? mode : @"Live Radio";
   [self playRadio:val name:rName];
   [self showVoiceToast:[NSString stringWithFormat:@"📻 กำลังเปิด %@", rName] color:[UIColor colorWithRed:0.25 green:0.98 blue:0.65 alpha:1.0] autoHide:3.0];
  }
 } else if([action isEqualToString:@"set_fuel_price"]){
  TRDOBDClient *obd = [TRDOBDClient sharedClient];
  if([mode isEqualToString:@"G95"]) [obd selectFuelTypeIndex:0];
  else if([mode isEqualToString:@"G91"]) [obd selectFuelTypeIndex:1];
  else if([mode isEqualToString:@"E20"]) [obd selectFuelTypeIndex:2];
  else if([mode isEqualToString:@"P95"]) [obd selectFuelTypeIndex:3];
  double pVal = [[val stringByReplacingOccurrencesOfString:@"," withString:@"."] doubleValue];
  if(pVal >= 10.0 && pVal <= 120.0){
   [obd setCustomFuelPrice:(CGFloat)pVal];
  }
  [self syncActiveFuelRateToTripA];
  [self showVoiceToast:[NSString stringWithFormat:@"⛽ อัปเดต %@ • %.2f ฿/ลิตร เรียบร้อย!", obd.selectedFuelTypeName ?: @"น้ำมัน", obd.fuelPricePerLiter] color:[UIColor colorWithRed:0.25 green:0.98 blue:0.65 alpha:1.0] autoHide:3.5];
 } else if([action isEqualToString:@"clean_cache"]){
  [[NSURLCache sharedURLCache] removeAllCachedResponses];
  if(!self.mapMode && !self.carplayMode && self.mapWebView){ [self teardownMapWebView]; }
  [self showVoiceToast:@"🧹 เคลียร์แคช & คืนแรม iPad เรียบร้อย (ประวัติ/คิวเพลงอยู่ครบ!)" color:[UIColor colorWithRed:0.25 green:0.98 blue:0.65 alpha:1.0] autoHide:3.5];
 }
}

-(void)handleMobileGPSPlist{
 NSDictionary *g = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/phone-gps.plist"];
 if(![g isKindOfClass:[NSDictionary class]]) return;
 double atTs = [g[@"at"] doubleValue];
 if(fabs([[NSDate date] timeIntervalSince1970] - atTs) > 6.0) return;
 double lat = [g[@"lat"] doubleValue];
 double lon = [g[@"lon"] doubleValue];
 double acc = [g[@"acc"] doubleValue];
 double spd = [g[@"spd"] doubleValue];
 double crs = [g[@"crs"] doubleValue];
 if(fabs(lat) < 0.001 || fabs(lon) < 0.001) return;
 if(acc <= 0) acc = 8.0;

 BOOL ipadFixWeak = (!self.fix || self.fix.horizontalAccuracy < 0 || self.fix.horizontalAccuracy > MAX(22.0, acc + 5.0) || -[self.fix.timestamp timeIntervalSinceNow] > 4.0);
 if(ipadFixWeak){
  CLLocation *phoneLoc = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(lat, lon)
                                                       altitude:0.0
                                             horizontalAccuracy:acc
                                               verticalAccuracy:10.0
                                                         course:(crs >= 0 ? crs : -1.0)
                                                          speed:(spd >= 0 ? spd : 0.0)
                                                      timestamp:[NSDate date]];
  self.fix = phoneLoc;
  self.gpsLive = YES;
  self.gpsUpdates++;
  self.gpsStatus.text = [NSString stringWithFormat:@"📱 GPS มือถือ (±%.0fm)", acc];
  if(self.mapMode || self.carplayMode){
   [self updateMapCarForce:YES];
  }
 }
}

-(void)openMobileCompanionMenu{
 NSDictionary *netState = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/network-state.plist"];
 NSString *ip = ([netState[@"address"] isKindOfClass:[NSString class]] && [netState[@"address"] length] > 0) ? netState[@"address"] : @"172.20.10.2";
 NSString *urlStr = [NSString stringWithFormat:@"http://%@:8080", ip];
 NSString *msg = [NSString stringWithFormat:@"เปิด Safari/Chrome บนมือถือไปที่  %@  (ขณะเกาะ Hotspot เดียวกัน)\nส่งหมุด Google Maps ขึ้นนำทางบนจอรถ • รีโมตเพลง • ไม่กินแบตรถตอนดับเครื่อง", urlStr];
 TRDSettingsMenu *m = [self settingsMenu:@"📱 เชื่อมต่อมือถือ & ส่ง GOOGLE MAPS เข้าจอรถ" message:msg];
 [m addAction:[TRDSettingAction actionWithTitle:[NSString stringWithFormat:@"🌐 ที่อยู่เปิดบนมือถือ:  %@  (แตะดูวิธีใช้)", urlStr] style:0 handler:^(TRDSettingAction *a){
  NSString *guide = [NSString stringWithFormat:@"วิธีเชื่อมมือถือกับ CarDash (ทำครั้งแรกครั้งเดียว):\n\n1. ให้ iPad และมือถือเกาะ Hotspot เดียวกัน แล้วเปิด Safari / Chrome บนมือถือ พิมพ์:\n   %@\n\n2. กดปุ่มแชร์ในเบราว์เซอร์เลือก 'เพิ่มไปยังหน้าจอโฮม (Add to Home Screen)' จะได้ไอคอนแอป PRIUS TRD บนมือถือทันที\n\n3. เวลาจะไปไหน แค่เปิดแอป Google Maps บนมือถือ ➔ กด แชร์ (Share) ➔ คัดลอกลิงก์ ➔ กดปุ่มสีเขียวในแอป PRIUS TRD บนมือถือ พิกัดจริงจะเด้งนำทางบนจอรถทันทีครับ!", urlStr];
  [self showFeatureExplanation:@"📱 วิธีส่ง Google Maps จากมือถือขึ้นจอรถ" body:guide];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"🧪 ทดสอบจำลองส่งหมุด Google Maps จากมือถือขึ้นนำทางทันที" style:0 handler:^(TRDSettingAction *a){
  [self.settingsSheet dismiss];
  if(self.musicDeck){ [self.musicDeck dismiss]; self.musicDeck = nil; }
  if(self.hybridHealthDeck){ [self.hybridHealthDeck dismiss]; self.hybridHealthDeck = nil; }
  [self resolveAndNavigateMobileInput:@"เซ็นทรัลเวิลด์ https://www.google.com/maps/place/CentralWorld/@13.7466304,100.5393261,17z/data=!3d13.7465337!4d100.5391486" autoStart:YES];
 }]];
 [m addAction:[TRDSettingAction actionWithTitle:@"↩️ กลับหน้า CAR SETTINGS" style:0 handler:^(TRDSettingAction *a){
  [self carSettings];
 }]];
 [self presentSettingsMenu:m];
}

-(void)toggleTestHybridSOC{
 TRDOBDClient *obd=[TRDOBDClient sharedClient];
 static int socIndex=0;
 socIndex=(socIndex+1)%3;
 CGFloat testValues[3]={78.0, 36.0, 62.0};
 [obd simulateHybridBatterySOC:testValues[socIndex]];
}

@end
@interface TRDWindow : UIWindow
@end
@implementation TRDWindow
-(void)sendEvent:(UIEvent *)event{
 @try{
  if(event.type==UIEventTypeTouches){
   UITouch *t=[[event allTouches] anyObject];
   if(t && t.phase!=UITouchPhaseMoved){
    CGPoint pt=[t locationInView:self];
    UIView *hit=[self hitTest:pt withEvent:event];
    UIViewController *rc=self.rootViewController;
    gTRDLastTouchInfo=[NSString stringWithFormat:@"p=%.0f,%.0f ph=%ld hit=%@ tv=%@ rc=%d",pt.x,pt.y,(long)t.phase,NSStringFromClass([hit class])?:@"nil",NSStringFromClass([t.view class])?:@"nil",rc?(int)rc.view.userInteractionEnabled:-1];
    if([rc isKindOfClass:[Dashboard class]]){
     Dashboard *d=(Dashboard *)rc;
     d.view.userInteractionEnabled=YES;
     self.userInteractionEnabled=YES;
     while([UIApplication sharedApplication].isIgnoringInteractionEvents)[[UIApplication sharedApplication] endIgnoringInteractionEvents];
     if(d.welcome&&d.welcome.alpha<0.05)[d hideWelcome];
     if(d.tripSummaryCard&&d.tripSummaryCard.alpha<0.05)[d hideTripSummary];
     if(d.lowFuelBanner&&d.lowFuelBanner.alpha<0.05)[d dismissLowFuelBanner];
     if(d.featureExplanationBanner&&(d.featureExplanationBanner.alpha<0.05||(gTRDFeatureBannerShownAt>0&&([NSProcessInfo processInfo].systemUptime-gTRDFeatureBannerShownAt)>9.0)))[d hideFeatureExplanation];
     if(d.settingsSheet&&!d.settingsSheet.superview)d.settingsSheet=nil;
     if(d.settingsSheet&&t.phase==UITouchPhaseEnded&&hit==d.settingsSheet&&!CGRectContainsPoint(d.settingsSheet.panel.frame,[self convertPoint:pt toView:d.settingsSheet]))[d.settingsSheet dismiss];
     [d ensureActiveRunLoopHealth];
    }
   }
  }
 }@catch(NSException *e){}
 [super sendEvent:event];
}
@end
@interface CarApp:UIResponder<UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation CarApp
-(BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options{[NSURLCache setSharedURLCache:[[NSURLCache alloc]initWithMemoryCapacity:2*1024*1024 diskCapacity:24*1024*1024 diskPath:@"TRDMapTileCache"]];self.window=[[TRDWindow alloc]initWithFrame:[UIScreen mainScreen].bounds];self.window.rootViewController=[Dashboard new];[self.window makeKeyAndVisible];[self performSelector:@selector(carStartAutoplay) withObject:nil afterDelay:4.0];return YES;}
-(void)carStartAutoplay{
 if([UIApplication sharedApplication].applicationState!=UIApplicationStateActive)return;
 Dashboard *v=(Dashboard *)self.window.rootViewController;
 if(v.radioPlayer)return;
 NSDictionary *event=[NSDictionary dictionaryWithContentsOfFile:TRDAutoFile(@"car-start-state.plist")],*consumed=[NSDictionary dictionaryWithContentsOfFile:TRDAutoFile(@"autoplay-consumed.plist")];
 if(!TRDFreshCarEvent(event,consumed,TRDBootIdentity(),[NSDate date]))return;
 if(![@{@"token":event[@"token"],@"at":[NSDate date]}writeToFile:TRDAutoFile(@"autoplay-consumed.plist") atomically:YES])return;
 if(!TRDAutoMayPlay(TRDAutoEnabled(),[AVAudioSession sharedInstance].otherAudioPlaying,[AVAudioSession sharedInstance].secondaryAudioShouldBeSilencedHint,NO,NO))return;
 NSDictionary *request=@{@"pending":@YES,@"token":event[@"token"],@"boot":event[@"boot"],@"created":event[@"created"],@"expires":[event[@"created"]dateByAddingTimeInterval:90]};
 if(![request writeToFile:TRDAutoFile(@"autoplay.plist") atomically:YES])return;
 v=(Dashboard *)self.window.rootViewController;[v send:@"com.legacymusic.app"];
}
-(BOOL)application:(UIApplication *)app openURL:(NSURL *)url options:(NSDictionary *)options{
 Dashboard *v=(Dashboard *)self.window.rootViewController;
 [v ensureActiveRunLoopHealth];
 if(![url.host isEqualToString:@"explain"]&&![url.host isEqualToString:@"capture"])[v hideFeatureExplanation];
 if([url.host isEqualToString:@"home"]){
  BOOL wasDrive=v.driveMode;
  BOOL wasCarPlay=v.carplayMode;
  BOOL wasMap=v.mapMode;
  TRDOBDClient *obdRet=[TRDOBDClient sharedClient];
  double spdNow=(obdRet.isConnected && obdRet.obdInitialized)?MAX(0.0,obdRet.currentSpeedKmh):((v.fix && v.fix.speed>=0)?(v.fix.speed*3.6):0.0);
  BOOL movingNow=(spdNow>=3.0);
  if(wasCarPlay && ![url.path isEqualToString:@"/force"]){
   v.carplayMode=YES;
   [v.view setNeedsLayout];
   [v refreshNowPlaying];
  } else if(wasMap && ![url.path isEqualToString:@"/force"]){
   v.mapMode=YES;
   [v.view setNeedsLayout];
   [v refreshNowPlaying];
  } else {
   [v homePage];
   if((movingNow || wasDrive) && ![url.path isEqualToString:@"/force"]){
    v.driveMode=YES;
    v.autoDriveSuppressed=NO;
    [v.driveButton setTitle:@"‹ DASHBOARD" forState:UIControlStateNormal];
    [v.view setNeedsLayout];
   }
  }
 }
 if([url.host isEqualToString:@"carplay"])[v requestMapURL:YES];
 if([url.host isEqualToString:@"grid"])[v toggleCarPlayGrid];
 if([url.host isEqualToString:@"trip"])[v openTrip];
 if([url.host isEqualToString:@"music"])[v openMusic];
 if([url.host isEqualToString:@"youtube"])[v openYouTubeSource];
 if([url.host isEqualToString:@"camera"])[v openCamera];
 if([url.host isEqualToString:@"map"])[v requestMapURL:NO];
 if([url.host isEqualToString:@"settings"])[v carSettings];
 if([url.host isEqualToString:@"phone"])[v openPhoneMenu];
  if([url.host isEqualToString:@"offline"])[v openOfflineMusicMenu];
  if([url.host isEqualToString:@"search"])[v openSearchMusic];
  if([url.host isEqualToString:@"sources"])[v showMusicSources:nil];
  if([url.host isEqualToString:@"drive"]){
   if([url.path isEqualToString:@"/enter"]){
    if(!v.driveMode)[v toggleDrive];
    else{
     v.mapMode=NO;v.carplayMode=NO;v.tripMode=NO;v.musicMode=NO;v.mapContainer.hidden=YES;
     [v.settingsSheet dismiss];
     [v.driveButton setTitle:@"‹ DASHBOARD" forState:UIControlStateNormal];
     [v.view setNeedsLayout];
     [v refreshNowPlaying];
    }
   }else{
    [v toggleDrive];
   }
  }
  if([url.host isEqualToString:@"sound"])[v openDriveEQ];
  if([url.host isEqualToString:@"night"])[v toggleNight];
  if([url.host isEqualToString:@"mode"])[v cycleDriveMode];
 if([url.host isEqualToString:@"radio"]){
  NSString *p=url.path;
  if([p isEqualToString:@"/0"])[v playRadio:@"http://rstream.mcot.net:8000/fm107" name:@"Met 107 (English Hits)"];
  else if([p isEqualToString:@"/1"])[v playRadio:@"https://media-ssl.musicradio.com/CapitalUK" name:@"Capital UK (Top 40 Hits)"];
  else if([p isEqualToString:@"/2"])[v playRadio:@"https://media-ssl.musicradio.com/HeartLondon" name:@"Heart UK (Pop & Variety)"];
  else if([p isEqualToString:@"/3"])[v playRadio:@"https://media-ssl.musicradio.com/SmoothUK" name:@"Smooth Radio UK (Relaxing Pop)"];
  else if([p isEqualToString:@"/4"])[v playRadio:@"http://jazz-wr01.ice.infomaniak.ch/jazz-wr01-128.mp3" name:@"Jazz Radio Paris (Smooth Jazz)"];
  else if([p isEqualToString:@"/5"])[v playRadio:@"https://coolism-web.cdn.byteark.com/;stream/1" name:@"COOL Fahrenheit 93 (Thai Pop)"];
  else if([p isEqualToString:@"/6"])[v playRadio:@"https://atimevideo.smartclick.co.th/live/greenlive.sdp/chunklist.m3u8" name:@"Green Wave 106.5 (Easy Listening)"];
  else if([p isEqualToString:@"/stop"])[v playRadio:nil name:nil];
  else [v openRadioStationsMenu];
 }
 if([url.host isEqualToString:@"tripsummary"])[v showTripSummary];
 if([url.host isEqualToString:@"triplog"])[v showTripSummaryWithTab:1];
 if([url.host isEqualToString:@"lowfueltest"])[v testLowFuelWarning];
 if([url.host isEqualToString:@"doortest"]){
  TRDOBDClient *obd = [TRDOBDClient sharedClient];
  BOOL on = !(obd.doorSensorsLive && obd.doorFrontRightOpen);
  obd.doorSensorsLive = on;
  obd.doorFrontRightOpen = on;
  obd.trunkOpen = on;
  [v refreshLiveOBDDashboard];
  [v.view setNeedsLayout];
 }
 if([url.host isEqualToString:@"gasnav"])[v navigateToFoundGasStation];
 if([url.host isEqualToString:@"fuel"])[v openFuelPriceSettings];
 if([url.host isEqualToString:@"obd"])[v openFuelPriceSettings];
 if([url.host isEqualToString:@"brake"])[v openBrakeDiagnosticsMenu];
 if([url.host isEqualToString:@"hybrid"])[v openHybridDiagnosticsMenu];
 if([url.host isEqualToString:@"hvtelegram"])[v sendHVHealthReportToTelegram];
 if([url.host isEqualToString:@"lighttest"])[v runLightShowTest];
 if([url.host isEqualToString:@"dtc"])[v openDTCScannerMenu];
 if([url.host isEqualToString:@"beep"])[v openReverseBeepMenu];
 if([url.host isEqualToString:@"mobile"])[v openMobileCompanionMenu];
 if([url.host isEqualToString:@"reverse"]){ [[TRDOBDClient sharedClient] toggleTestReverseGear]; }
 if([url.host isEqualToString:@"welcome"])[v showWelcome];
 if([url.host isEqualToString:@"help"])[v openFeatureHelpMenu];
 if([url.host isEqualToString:@"explain"])[v carStatusTapped];
 if([url.host isEqualToString:@"oil"])[v serviceSettings];
 if([url.host isEqualToString:@"gesture"]){
  NSUserDefaults *ud=[NSUserDefaults standardUserDefaults];
  BOOL off=![ud boolForKey:@"TRDFrontGestureDisabled"];
  [ud setBool:off forKey:@"TRDFrontGestureDisabled"];
  [ud synchronize];
  if(off){[[TRDFrontGestureEngine sharedEngine] stop];[v showGestureToast:@"👋 ปิดระบบโบกมือหน้ากล้องแล้ว"];}
  else{[[TRDFrontGestureEngine sharedEngine] startIfEnabled];[v showGestureToast:@"👋 เปิดระบบโบกมือหน้ากล้อง & ปรับแสงอัตโนมัติ"];}
 }
 if([url.host isEqualToString:@"capture"]){[v ensureActiveRunLoopHealth];[v update];[v capture];}
 if([url.host isEqualToString:@"testsettings"]&&url.path.length>1)[v testSettingsAction:@([[url.path substringFromIndex:1] integerValue])];
 return YES;
}
-(BOOL)application:(UIApplication *)app openURL:(NSURL *)url sourceApplication:(NSString *)source annotation:(id)annotation{return [self application:app openURL:url options:@{}];}
-(void)applicationDidEnterBackground:(UIApplication *)app{[[TRDOBDClient sharedClient] noteOBDLifecycle:@"applicationDidEnterBackground"];
 Dashboard *guardDashboard=(Dashboard *)self.window.rootViewController;
 [guardDashboard cancelNavigationTouch:nil forEvent:nil];
 guardDashboard.mapConfirmationGeneration++;
 guardDashboard.mapURLRequestGeneration++;
 guardDashboard.mapNavigationAuthorized=NO;
 if(guardDashboard.settingsSheet.requiresIntentionalTouch)[guardDashboard.settingsSheet dismiss];
 Dashboard *v=(Dashboard *)self.window.rootViewController;
 // Keep radioPlayer playing in background if active; only dismiss menus and pause screen animations
 [NSObject cancelPreviousPerformRequestsWithTarget:v selector:@selector(refreshNowPlaying) object:nil];
 [v.settingsSheet dismiss];
 [v releaseArtwork];
 [[NSURLCache sharedURLCache] removeAllCachedResponses];
 if(!v.mapMode && !v.carplayMode && v.mapWebView){[v teardownMapWebView];}
 v.metadataGeneration++;
 v.metadataPending=NO;
 [v.audioBars stop];
 [v.driveCar stop];
 [[TRDFrontGestureEngine sharedEngine] stop];
 [v.timer invalidate];
 v.timer=nil;
 [v saveTrip];
 [v syncTripSlotsDelta:YES];
 NSUserDefaults *ud=[NSUserDefaults standardUserDefaults];
 [ud setBool:YES forKey:@"TRDSkipNextLaunchWelcome"];
 [ud setDouble:[[NSDate date] timeIntervalSince1970] forKey:@"TRDLastActiveTimestamp"];
 [ud synchronize];
 [UIApplication sharedApplication].idleTimerDisabled=NO;
 if([UIDevice currentDevice].batteryState==UIDeviceBatteryStateUnplugged){
  if([v.gps respondsToSelector:@selector(setAllowsBackgroundLocationUpdates:)])v.gps.allowsBackgroundLocationUpdates=NO;
  [v.gps stopUpdatingLocation];
  [[TRDOBDClient sharedClient] stopScanning];
  [v releaseTransientSpeechAudio:YES];
  if(v.tripSummaryCard){
   [v immediateSleepFromTripSummary];
  }
 }
 [v captureLifecycle];
}
-(void)applicationWillTerminate:(UIApplication *)app{
 Dashboard *v=(Dashboard *)self.window.rootViewController;
 [v saveTrip];
 [v syncTripSlotsDelta:YES];
 [[NSUserDefaults standardUserDefaults] synchronize];
}
-(void)applicationWillEnterForeground:(UIApplication *)app{[[TRDOBDClient sharedClient] noteOBDLifecycle:@"applicationWillEnterForeground"];
 Dashboard *v=(Dashboard *)self.window.rootViewController;
 [v ensureActiveRunLoopHealth];
 [v restoreDisplayBrightness];
}
-(void)applicationDidBecomeActive:(UIApplication *)app{[[TRDOBDClient sharedClient] noteOBDLifecycle:@"applicationDidBecomeActive"];Dashboard *v=(Dashboard *)self.window.rootViewController;if(!v.radioPlayer && !v.voiceListening && !v.ownsSpeechAudioSession){@try{AVAudioSession *as=[AVAudioSession sharedInstance];[as setCategory:AVAudioSessionCategoryAmbient withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];[as setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];}@catch(NSException *e){}notify_post("com.codex.trd.music.refresh");}if(!v.isReverseActive && ![TRDOBDClient sharedClient].isReverseGear){notify_post("com.codex.trd.network.internet");}[[TRDOBDClient sharedClient] fetchLiveOilPrices];[[TRDOBDClient sharedClient] ensureConnectedOrScan];[v ensureActiveRunLoopHealth];[v cancelNavigationTouch:nil forEvent:nil];v.navGuardUntil=[NSProcessInfo processInfo].systemUptime+0.10;v.mapConfirmationGeneration++;v.mapNavigationAuthorized=NO;if(v.settingsSheet.requiresIntentionalTouch)[v.settingsSheet dismiss];[v cancelBrowseReturn];[v applyDisplaySchedule];[v restoreDisplayBrightness];BOOL welcomePending=[[NSFileManager defaultManager]fileExistsAtPath:@"/var/mobile/codex-car/welcome-pending"];if(welcomePending){[[NSFileManager defaultManager]removeItemAtPath:@"/var/mobile/codex-car/welcome-pending" error:nil];[v showWelcome];}[v.view setNeedsLayout];[v refreshNowPlaying];[v performSelector:@selector(restoreDisplayBrightness) withObject:nil afterDelay:.6];[v.audioBars start];if(!v.isReverseActive)[[TRDFrontGestureEngine sharedEngine] startIfEnabled];[v ensureActiveRunLoopHealth];[v startGPS];[v update];[v captureLifecycle];}

@end
static void TRDCrashHandler(NSException *exception) {
    NSString *crashReport = [NSString stringWithFormat:@"NAME: %@\nREASON: %@\nSTACK:\n%@", exception.name, exception.reason, [[exception callStackSymbols] componentsJoinedByString:@"\n"]];
    [crashReport writeToFile:@"/var/mobile/cardash_crash.txt" atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

int main(int argc,char **argv){
    @autoreleasepool{
        NSSetUncaughtExceptionHandler(&TRDCrashHandler);
        return UIApplicationMain(argc,argv,nil,NSStringFromClass([CarApp class]));
    }
}
