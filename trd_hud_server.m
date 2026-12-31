#import <Foundation/Foundation.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <errno.h>
#include <notify.h>
#include <spawn.h>
#include <dns_sd.h>
#include <dlfcn.h>
#include <mach/mach.h>

extern char **environ;

static NSDictionary *readIPadPMUPowerSnapshot(void) {
  static NSDictionary *sCached = nil;
  static CFAbsoluteTime sLastRead = 0;
  CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
  if (sCached && (now - sLastRead) < 2.5) return sCached;
  sLastRead = now;

  typedef CFMutableDictionaryRef (*IOServiceMatchingFn)(const char *);
  typedef mach_port_t (*IOServiceGetMatchingServiceFn)(mach_port_t, CFDictionaryRef);
  typedef kern_return_t (*IORegistryEntryCreateCFPropertiesFn)(mach_port_t, CFMutableDictionaryRef *, CFAllocatorRef, uint32_t);
  typedef kern_return_t (*IOObjectReleaseFn)(mach_port_t);

  static void *iokit = NULL;
  static IOServiceMatchingFn fnMatch = NULL;
  static IOServiceGetMatchingServiceFn fnGet = NULL;
  static IORegistryEntryCreateCFPropertiesFn fnProps = NULL;
  static IOObjectReleaseFn fnRel = NULL;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (iokit) {
      fnMatch = (IOServiceMatchingFn)dlsym(iokit, "IOServiceMatching");
      fnGet = (IOServiceGetMatchingServiceFn)dlsym(iokit, "IOServiceGetMatchingService");
      fnProps = (IORegistryEntryCreateCFPropertiesFn)dlsym(iokit, "IORegistryEntryCreateCFProperties");
      fnRel = (IOObjectReleaseFn)dlsym(iokit, "IOObjectRelease");
    }
  });

  if (fnMatch && fnGet && fnProps && fnRel) {
    mach_port_t entry = fnGet(0, fnMatch("AppleARMPMUCharger"));
    if (!entry) entry = fnGet(0, fnMatch("IOPMPowerSource"));
    if (entry) {
      CFMutableDictionaryRef cfProps = NULL;
      if (fnProps(entry, &cfProps, kCFAllocatorDefault, 0) == KERN_SUCCESS && cfProps) {
        NSDictionary *p = CFBridgingRelease(cfProps);
        NSInteger curCap = [p[@"CurrentCapacity"] integerValue];
        NSInteger maxCap = [p[@"MaxCapacity"] integerValue];
        NSInteger pct = (maxCap > 0 && maxCap != 100) ? (NSInteger)llround(((double)curCap / (double)maxCap) * 100.0) : curCap;
        double mv = [p[@"Voltage"] doubleValue];
        double tempRaw = [p[@"Temperature"] doubleValue];
        BOOL extConn = [p[@"ExternalConnected"] boolValue] || [p[@"AppleRawExternalConnected"] boolValue];
        BOOL isChg = [p[@"IsCharging"] boolValue];
        NSString *vStr = (mv > 1000.0) ? [NSString stringWithFormat:@"%.2f", mv / 1000.0] : @"--";
        NSString *cStr = (tempRaw > 100.0) ? [NSString stringWithFormat:@"%.1f", tempRaw / 100.0] : @"--";
        NSString *st = isChg ? @"ชาร์จไฟ ⚡" : (extConn ? @"เสียบไฟรถ ⚡" : @"แบตในตัว");
        sCached = @{@"pct": @(MAX(0, MIN(100, pct))), @"v": vStr, @"c": cStr, @"ext": @(extConn), @"state": st};
      }
      fnRel(entry);
    }
  }
  if (!sCached) sCached = @{@"pct": @0, @"v": @"--", @"c": @"--", @"ext": @NO, @"state": @"--"};
  return sCached;
}

static void stopH109ViewerIfRunning(void) {
  pid_t pid = 0;
  char *argv[] = { (char *)"/usr/bin/killall", (char *)"-9", (char *)"H109Viewer", NULL };
  posix_spawn(&pid, "/usr/bin/killall", NULL, NULL, argv, environ);
}

static NSString *extractDirectYTVideoID(NSString *input) {
  NSString *s = [input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if (!s.length) return nil;
  if (s.length == 11) {
    NSRegularExpression *idOnly = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9_-]{11}$" options:0 error:nil];
    if ([idOnly numberOfMatchesInString:s options:0 range:NSMakeRange(0, s.length)] == 1) return s;
  }
  NSArray *pats = @[
    @"(?:youtu\\.be/|youtube\\.com/(?:shorts/|embed/|live/|v/))([A-Za-z0-9_-]{11})",
    @"[?&]v=([A-Za-z0-9_-]{11})"
  ];
  for (NSString *p in pats) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:p options:NSRegularExpressionCaseInsensitive error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
    if (m && m.numberOfRanges >= 2) return [s substringWithRange:[m rangeAtIndex:1]];
  }
  return nil;
}

static NSString *const kHUDHTML =
@"<!DOCTYPE html>\n"
"<html lang=\"th\">\n"
"<head>\n"
"<meta charset=\"utf-8\">\n"
"<meta name=\"viewport\" content=\"width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover\">\n"
"<meta name=\"apple-mobile-web-app-capable\" content=\"yes\">\n"
"<meta name=\"apple-mobile-web-app-status-bar-style\" content=\"black-translucent\">\n"
"<meta name=\"apple-mobile-web-app-title\" content=\"PRIUS TRD\">\n"
"<title>PRIUS TRD • MOBILE & HUD</title>\n"
"<style>\n"
"*{box-sizing:border-box;margin:0;padding:0;-webkit-tap-highlight-color:transparent;}\n"
"html,body{width:100%;height:100%;background:#03060c;background-image:radial-gradient(ellipse 68% 42% at 14% 8%,rgba(0,210,255,0.32),transparent 58%),radial-gradient(ellipse 62% 46% at 88% 22%,rgba(120,80,255,0.26),transparent 56%),radial-gradient(ellipse 70% 48% at 50% 62%,rgba(0,145,255,0.18),transparent 58%),radial-gradient(ellipse 60% 42% at 24% 92%,rgba(0,235,155,0.20),transparent 55%);background-attachment:fixed;color:#ffffff;font-family:-apple-system,'SF Pro Display','Helvetica Neue','Sukhumvit Set',Arial,sans-serif;overflow-x:hidden;}\n"
".mode-switch{position:fixed;top:max(8px,env(safe-area-inset-top));left:50%;-webkit-transform:translateX(-50%);transform:translateX(-50%);z-index:9999;display:-webkit-flex;display:flex;background:linear-gradient(150deg,rgba(255,255,255,0.09),rgba(12,20,34,0.34));-webkit-backdrop-filter:blur(20px) saturate(165%);backdrop-filter:blur(20px) saturate(165%);border:0.5px solid rgba(255,255,255,0.18);border-radius:24px;padding:3px;box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.28),0 6px 20px rgba(0,0,0,0.32);max-width:calc(100vw - 12px);}\n"
".ms-btn{border:none;background:transparent;color:rgba(225,240,255,0.78);font-size:12px;font-weight:800;padding:7px 12px;border-radius:20px;cursor:pointer;white-space:nowrap;transition:all .18s ease;}\n"
"@media (max-width:375px){.ms-btn{font-size:10.5px;padding:5px 7px;}.rbtn{font-size:12px;padding:10px 6px;}}\n"
".ms-btn.active{background:linear-gradient(145deg,rgba(0,210,255,0.68),rgba(0,115,255,0.72));color:#fff;box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.38),0 3px 12px rgba(0,170,255,0.35);}\n"
"/* === REMOTE & CAR HEALTH VIEWS (iOS 27 ULTRA-THIN LIQUID GLASS) === */\n"
"#remoteView,#carView{min-height:100%;padding:calc(max(12px,env(safe-area-inset-top)) + 48px) 14px 36px;max-width:540px;margin:0 auto;}\n"
"#carView{display:none;}\n"
".blk-grid{display:grid;grid-template-columns:repeat(7,1fr);gap:5px;margin:10px 0 8px;}\n"
".blk-cell{background:linear-gradient(155deg,rgba(255,255,255,0.06),rgba(8,16,28,0.24));border:0.5px solid rgba(255,255,255,0.13);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.16);border-radius:10px;padding:5px 2px;text-align:center;}\n"
".blk-bar-bg{height:30px;width:12px;margin:3px auto;background:rgba(255,255,255,0.08);border-radius:4px;display:-webkit-flex;display:flex;-webkit-align-items:flex-end;align-items:flex-end;overflow:hidden;}\n"
".blk-bar-fill{width:100%;background:linear-gradient(180deg,#38ffa0,#00d4ff);border-radius:4px;}\n"
".blk-id{font-size:9.5px;color:#9cc4df;font-weight:800;}\n"
".blk-v{font-size:10.5px;color:#fff;font-weight:900;font-variant-numeric:tabular-nums;}\n"
".m-row{background:linear-gradient(145deg,rgba(255,255,255,0.055),rgba(8,16,28,0.22));border:0.5px solid rgba(255,255,255,0.12);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.15);border-radius:14px;padding:11px 12px;margin-bottom:9px;}\n"
".m-top{display:-webkit-flex;display:flex;-webkit-justify-content:space-between;justify-content:space-between;-webkit-align-items:center;align-items:center;gap:6px;}\n"
".m-title{font-size:13px;font-weight:900;color:#f4faff;}\n"
".m-sub{font-size:11.5px;color:#a0c4dc;margin-top:3px;font-weight:700;}\n"
".pbar{height:7px;background:rgba(255,255,255,0.10);border-radius:4px;overflow:hidden;margin-top:6px;}\n"
".pfill{height:100%;background:linear-gradient(90deg,#28ff96,#00e5ff);border-radius:4px;}\n"
".pfill.warn{background:linear-gradient(90deg,#ffaa22,#ff4455);}\n"
".tlog-row{display:-webkit-flex;display:flex;-webkit-justify-content:space-between;justify-content:space-between;padding:8px 4px;border-bottom:0.5px solid rgba(255,255,255,0.08);font-size:12.5px;}\n"
".tlog-row:last-child{border-bottom:none;}\n"
".card{position:relative;overflow:hidden;background:linear-gradient(150deg,rgba(255,255,255,0.075) 0%,rgba(255,255,255,0.02) 48%,rgba(8,14,26,0.28) 100%);-webkit-backdrop-filter:blur(18px) saturate(165%);backdrop-filter:blur(18px) saturate(165%);border:0.5px solid rgba(255,255,255,0.16);border-radius:22px;padding:16px;margin-bottom:14px;box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.26),0 8px 24px rgba(0,0,0,0.28);}\n"
".card::before{content:'';position:absolute;top:0;left:0;right:0;height:36%;background:linear-gradient(170deg,rgba(255,255,255,0.05) 0%,transparent 65%);pointer-events:none;border-radius:22px 22px 0 0;}\n"
".card-hdr{display:-webkit-flex;display:flex;-webkit-justify-content:space-between;justify-content:space-between;-webkit-align-items:center;align-items:center;margin-bottom:12px;gap:8px;}\n"
".card-title{font-size:14.5px;font-weight:900;letter-spacing:0.3px;color:#78f0ff;text-shadow:0 0 12px rgba(0,229,255,0.24);}\n"
".live-pill{font-size:11px;font-weight:800;color:#4dffaa;background:rgba(34,255,136,0.14);border:0.5px solid rgba(80,255,165,0.34);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.18);padding:4px 10px;border-radius:14px;white-space:nowrap;}\n"
".live-pill.off{color:#ff8592;background:rgba(255,60,80,0.16);border-color:rgba(255,95,115,0.36);}\n"
".inp{width:100%;height:44px;background:rgba(4,10,18,0.34);-webkit-backdrop-filter:blur(10px);backdrop-filter:blur(10px);border:0.5px solid rgba(255,255,255,0.16);box-shadow:inset 0 1px 2px rgba(0,0,0,0.28);border-radius:14px;color:#fff;font-size:14.5px;padding:0 14px;outline:none;-webkit-user-select:text;user-select:text;margin-bottom:10px;}\n"
".inp:focus{border-color:rgba(90,235,255,0.70);box-shadow:0 0 0 2px rgba(0,229,255,0.18);}\n"
".row{display:-webkit-flex;display:flex;gap:8px;margin-bottom:8px;-webkit-align-items:stretch;align-items:stretch;}\n"
".grid-2{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px;margin-bottom:8px;}\n"
".grid-3{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:8px;margin-bottom:8px;}\n"
".grid-4{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:8px;margin-bottom:8px;}\n"
".rbtn{position:relative;overflow:hidden;min-height:44px;display:-webkit-flex;display:flex;-webkit-align-items:center;align-items:center;-webkit-justify-content:center;justify-content:center;gap:5px;border:0.5px solid rgba(255,255,255,0.16);background:linear-gradient(160deg,rgba(255,255,255,0.095) 0%,rgba(255,255,255,0.025) 50%,rgba(14,30,50,0.26) 100%);-webkit-backdrop-filter:blur(14px) saturate(155%);backdrop-filter:blur(14px) saturate(155%);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.26),0 3px 10px rgba(0,0,0,0.20);color:#f2faff;font-size:13px;font-weight:800;line-height:1.2;padding:10px 8px;border-radius:14px;cursor:pointer;-webkit-flex:1;flex:1;text-align:center;transition:transform .14s cubic-bezier(.22,1,.36,1),opacity .14s ease;}\n"
".rbtn:active{opacity:0.80;-webkit-transform:scale(0.96);transform:scale(0.96);}\n"
".rbtn.tile{-webkit-flex-direction:column;flex-direction:column;min-height:56px;padding:8px 4px;font-size:11.5px;gap:3px;}\n"
".rbtn.tile .ti{font-size:17px;line-height:1;}\n"
".rbtn.primary{background:linear-gradient(145deg,rgba(255,65,90,0.62),rgba(195,20,45,0.56));border-color:rgba(255,150,165,0.36);color:#fff;font-size:13.5px;box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.34),0 4px 14px rgba(230,25,45,0.26);}\n"
".rbtn.green{background:linear-gradient(145deg,rgba(20,210,115,0.60),rgba(0,135,74,0.56));border-color:rgba(120,255,190,0.36);color:#fff;font-size:13.5px;box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.34),0 4px 14px rgba(0,190,100,0.24);}\n"
".rbtn.cyan{background:linear-gradient(145deg,rgba(0,195,255,0.34),rgba(0,105,195,0.38));border-color:rgba(110,235,255,0.42);color:#e6fbff;box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.32),0 4px 12px rgba(0,180,255,0.20);}\n"
".rbtn.gps-on{background:linear-gradient(145deg,rgba(0,175,255,0.62),rgba(0,210,145,0.58));border-color:rgba(130,255,220,0.42);color:#fff;box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.34),0 4px 14px rgba(0,190,220,0.26);}\n"
".hint{font-size:12px;color:#9cb8d0;line-height:1.45;margin-top:6px;}\n"
".sec-div{height:0.5px;background:linear-gradient(90deg,transparent,rgba(255,255,255,0.14),transparent);margin:10px 0;}\n"
".toast{display:none;margin-top:8px;padding:10px 13px;border-radius:14px;background:linear-gradient(145deg,rgba(20,215,125,0.20),rgba(8,65,40,0.34));-webkit-backdrop-filter:blur(14px);backdrop-filter:blur(14px);border:0.5px solid rgba(90,255,175,0.36);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.20);color:#98ffd0;font-size:13px;font-weight:700;}\n"
".chips{display:-webkit-flex;display:flex;overflow-x:auto;gap:7px;padding-top:4px;}\n"
".chips::-webkit-scrollbar{display:none;}\n"
".chip{background:linear-gradient(145deg,rgba(255,255,255,0.08),rgba(255,255,255,0.02));-webkit-backdrop-filter:blur(12px);backdrop-filter:blur(12px);border:0.5px solid rgba(255,255,255,0.15);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.20);color:#e6f4ff;font-size:12px;font-weight:700;padding:7px 13px;border-radius:18px;white-space:nowrap;cursor:pointer;}\n"
".tel-grid{display:grid;grid-template-columns:1fr 1fr;gap:9px;}\n"
".tel-box{background:linear-gradient(155deg,rgba(255,255,255,0.06),rgba(6,12,22,0.26));border:0.5px solid rgba(255,255,255,0.12);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.16);border-radius:15px;padding:11px 12px;}\n"
".tel-lbl{font-size:11px;color:#9bc0dc;font-weight:700;}\n"
".tel-val{font-size:18px;color:#fff;font-weight:900;margin-top:2px;font-variant-numeric:tabular-nums;}\n"
".tel-sub{font-size:11px;color:#42ff9e;font-weight:700;margin-top:2px;}\n"
".song-banner{background:linear-gradient(145deg,rgba(0,220,255,0.10),rgba(255,255,255,0.03));border:0.5px solid rgba(110,235,255,0.24);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.20);border-radius:14px;padding:10px 13px;margin-bottom:10px;font-size:13.5px;font-weight:800;color:#fff;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;}\n"
".sr-box{display:none;background:rgba(8,15,26,0.56);-webkit-backdrop-filter:blur(16px);backdrop-filter:blur(16px);border:0.5px solid rgba(255,255,255,0.15);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.16);border-radius:16px;margin:8px 0;max-height:250px;overflow-y:auto;-webkit-overflow-scrolling:touch;}\n"
".sr-row{display:-webkit-flex;display:flex;-webkit-align-items:center;align-items:center;-webkit-justify-content:space-between;justify-content:space-between;padding:9px 11px;border-bottom:0.5px solid rgba(255,255,255,0.07);gap:8px;}\n"
".sr-row:last-child{border-bottom:none;}\n"
".sr-txt{-webkit-flex:1;flex:1;min-width:0;font-size:13px;font-weight:700;color:#f0f8ff;line-height:1.35;}\n"
".sr-sub{font-size:11px;color:#93bad6;font-weight:600;margin-top:2px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;}\n"
".q-mini{border:0.5px solid rgba(255,255,255,0.20);background:linear-gradient(145deg,rgba(0,200,255,0.22),rgba(0,115,200,0.24));box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.24);color:#fff;font-size:12px;font-weight:800;padding:7px 10px;border-radius:11px;cursor:pointer;white-space:nowrap;}\n"
".q-mini.yt{background:linear-gradient(145deg,rgba(255,60,85,0.34),rgba(180,20,40,0.34));border-color:rgba(255,130,145,0.38);}\n"
".q-wrap{background:linear-gradient(155deg,rgba(255,255,255,0.045),rgba(6,14,24,0.28));border:0.5px solid rgba(80,255,165,0.20);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.15);border-radius:16px;padding:11px;margin-top:9px;}\n"
".q-hdr{display:-webkit-flex;display:flex;-webkit-justify-content:space-between;justify-content:space-between;-webkit-align-items:center;align-items:center;font-size:12px;font-weight:900;color:#4dffaa;margin-bottom:7px;}\n"
".q-item{display:-webkit-flex;display:flex;-webkit-align-items:center;align-items:center;padding:8px 9px;border-radius:11px;background:rgba(255,255,255,0.04);border:0.5px solid rgba(255,255,255,0.08);margin-bottom:6px;gap:7px;}\n"
".q-item.playing{background:linear-gradient(145deg,rgba(34,255,136,0.18),rgba(0,180,120,0.12));border:0.5px solid rgba(80,255,165,0.38);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.20);}\n"
".q-num{font-size:12px;font-weight:900;color:#78f0ff;min-width:20px;}\n"
".q-name{-webkit-flex:1;flex:1;font-size:13px;font-weight:700;color:#fff;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;cursor:pointer;}\n"
".q-del{border:1px solid rgba(255,120,135,0.35);background:rgba(255,60,80,0.24);color:#ff94a0;font-size:12px;font-weight:900;padding:4px 8px;border-radius:9px;cursor:pointer;}\n"
"/* === HUD VIEW === */\n"
"#hudView{display:none;position:fixed;top:0;left:0;right:0;bottom:0;background:#000;padding:46px 18px 10px;-webkit-flex-direction:column;flex-direction:column;-webkit-justify-content:space-between;justify-content:space-between;-webkit-user-select:none;user-select:none;}\n"
"#hudView.mirror{-webkit-transform:scaleX(-1);transform:scaleX(-1);}\n"
"#hudView.t-cyan .acc{color:#00e5ff;}\n"
"#hudView.t-green .acc{color:#22ff88;}\n"
"#hudView.t-red .acc{color:#ff3848;}\n"
".topbar{display:-webkit-flex;display:flex;-webkit-justify-content:space-between;justify-content:space-between;-webkit-align-items:center;align-items:center;}\n"
".status-left{display:-webkit-flex;display:flex;-webkit-align-items:center;align-items:center;font-size:13px;font-weight:800;letter-spacing:1.4px;color:#00e5ff;}\n"
".dot{width:9px;height:9px;border-radius:50%;background:#22ff88;box-shadow:0 0 10px #22ff88;display:inline-block;margin-right:8px;}\n"
".clock-big{font-size:36px;font-weight:900;line-height:1;color:#fff;font-variant-numeric:tabular-nums;}\n"
".trip-txt{font-size:13px;font-weight:800;color:#7de8ff;}\n"
".stage{display:-webkit-flex;display:flex;-webkit-flex:1;flex:1;-webkit-align-items:center;align-items:center;-webkit-justify-content:space-between;justify-content:space-between;}\n"
".zone{display:-webkit-flex;display:flex;-webkit-flex-direction:column;flex-direction:column;-webkit-justify-content:center;justify-content:center;}\n"
".z-nav{width:28%;}\n"
".z-spd{width:44%;-webkit-align-items:center;align-items:center;position:relative;}\n"
".z-hyb{width:28%;-webkit-align-items:flex-end;align-items:flex-end;text-align:right;}\n"
".nav-row{display:-webkit-flex;display:flex;-webkit-align-items:center;align-items:center;}\n"
".nav-arrow{font-size:88px;font-weight:900;line-height:0.9;color:#00e5ff;margin-right:10px;}\n"
".nav-dist{font-size:26px;font-weight:900;color:#fff;}\n"
".nav-sub{font-size:13px;font-weight:800;color:#22ff88;margin-top:3px;}\n"
".nav-street{font-size:14px;font-weight:700;color:#bfeaff;margin-top:6px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;max-width:100%;}\n"
"#digitalWrap{display:-webkit-flex;display:flex;-webkit-align-items:baseline;align-items:baseline;-webkit-justify-content:center;justify-content:center;}\n"
".speed-num{font-size:165px;font-weight:900;line-height:0.84;letter-spacing:-5px;color:#fff;text-shadow:0 0 34px rgba(0,229,255,0.5);margin-right:10px;font-variant-numeric:tabular-nums;}\n"
".speed-num.warn90{color:#ffaa22;}\n"
".speed-num.warn120{color:#ff2636;}\n"
".gear-badge{font-size:34px;font-weight:900;color:#22ff88;line-height:1;margin-bottom:4px;}\n"
".unit-txt{font-size:15px;font-weight:900;color:#00e5ff;letter-spacing:2px;}\n"
".ev-tag{font-size:15px;font-weight:900;color:#22ff88;margin-bottom:6px;}\n"
".soc-big{font-size:32px;font-weight:900;color:#fff;margin-bottom:6px;}\n"
".hyb-metrics{font-size:14px;font-weight:800;color:#c8e8f8;}\n"
".botbar{display:-webkit-flex;display:flex;-webkit-justify-content:space-between;justify-content:space-between;-webkit-align-items:center;align-items:center;}\n"
".btn{background:linear-gradient(155deg,rgba(255,255,255,0.10),rgba(0,32,52,0.34));-webkit-backdrop-filter:blur(14px) saturate(155%);backdrop-filter:blur(14px) saturate(155%);border:0.5px solid rgba(255,255,255,0.18);box-shadow:inset 0 0.5px 0 rgba(255,255,255,0.28),0 3px 10px rgba(0,0,0,0.25);color:#dcf8ff;padding:7px 12px;border-radius:13px;font-size:12px;font-weight:800;margin-right:6px;}\n"
"@media (orientation:portrait){\n"
"  #hudView .stage{-webkit-flex-direction:column;flex-direction:column;-webkit-justify-content:space-around;justify-content:space-around;}\n"
"  #hudView .z-nav,#hudView .z-spd,#hudView .z-hyb{width:100%;-webkit-align-items:center;align-items:center;text-align:center;}\n"
"}\n"
"</style>\n"
"</head>\n"
"<body>\n"
"<div class=\"mode-switch\">\n"
"  <button class=\"ms-btn active\" id=\"tabRemote\" onclick=\"setView('remote')\">📱 รีโมต & Maps</button>\n"
"  <button class=\"ms-btn\" id=\"tabCar\" onclick=\"setView('car')\">🔧 รถ & สรุปทริป</button>\n"
"  <button class=\"ms-btn\" id=\"tabHud\" onclick=\"setView('hud')\">🪞 จอ HUD</button>\n"
"</div>\n"
"\n"
"<div id=\"topQuickWrap\" style=\"max-width:540px;margin:0 auto;padding:calc(max(12px,env(safe-area-inset-top)) + 44px) 14px 0;\">\n"
"  <div style=\"display:-webkit-flex;display:flex;gap:8px;-webkit-align-items:center;align-items:center;\">\n"
"    <button class=\"rbtn green\" id=\"topCacheBtn\" style=\"padding:11px 12px;font-size:13.5px;box-shadow:0 4px 14px rgba(0,184,98,0.32);\" onclick=\"cleanIpadCacheRemote()\">🧹 เคลียร์แคช & คืนแรม iPad ทันที</button>\n"
"    <button class=\"rbtn\" style=\"-webkit-flex:0 0 auto;flex:0 0 auto;padding:11px 12px;font-size:13px;\" onclick=\"pushTelegramNow()\">📲 Telegram</button>\n"
"  </div>\n"
"  <div class=\"toast\" id=\"topCacheToast\" style=\"margin-top:7px;margin-bottom:2px;\"></div>\n"
"</div>\n"
"\n"
"<div id=\"remoteView\" style=\"padding-top:10px;\">\n"
"  <div class=\"card\">\n"
"    <div class=\"card-hdr\">\n"
"      <div class=\"card-title\">🎵 รีโมตเพลง & YouTube ขึ้นจอรถ</div>\n"
"      <div style=\"font-size:11px;color:#8bb4cc;font-weight:700;\" id=\"clockMini\">--:--</div>\n"
"    </div>\n"
"    <div class=\"song-banner\" id=\"remoteSongTxt\">🎵 กำลังซิงก์ชื่อเพลงจากรถ...</div>\n"
"    <div class=\"grid-3\">\n"
"      <button class=\"rbtn\" onclick=\"sendCmd('music_cmd','prev')\">⏮ ก่อนหน้า</button>\n"
"      <button class=\"rbtn green\" onclick=\"sendCmd('music_cmd','toggle')\">⏯ เล่น / หยุด</button>\n"
"      <button class=\"rbtn\" onclick=\"sendCmd('music_cmd','next')\">⏭ ถัดไป</button>\n"
"      <button class=\"rbtn\" onclick=\"sendCmd('vol_down','');showMediaToast('🔉 ลดเสียง iPad')\">🔉 เบาเสียง</button>\n"
"      <button class=\"rbtn\" style=\"border-color:rgba(255,90,125,0.42);background:rgba(255,50,90,0.16);color:#ff9ab0;\" onclick=\"favCurrentPlaying()\">❤️ เพลงโปรด</button>\n"
"      <button class=\"rbtn\" onclick=\"sendCmd('vol_up','');showMediaToast('🔊 เพิ่มเสียง iPad')\">🔊 เพิ่มเสียง</button>\n"
"    </div>\n"
"    <div class=\"sec-div\"></div>\n"
"    <div class=\"row\" style=\"margin-bottom:8px;\">\n"
"      <input class=\"inp\" id=\"songInput\" type=\"text\" placeholder=\"พิมพ์ชื่อเพลง / ศิลปิน (ไทย • อังกฤษ • ខ្មែរ)...\" style=\"margin-bottom:0;-webkit-flex:1;flex:1;\" oninput=\"onSongTyping()\" onkeydown=\"if(event.keyCode===13)searchYTList();\">\n"
"      <button class=\"rbtn cyan\" style=\"-webkit-flex:0 0 88px;flex:0 0 88px;\" onclick=\"searchYTList()\">🔍 ค้นหา</button>\n"
"    </div>\n"
"    <div class=\"chips\" id=\"ytSuggestChips\" style=\"display:none;margin:0 0 8px;\"></div>\n"
"    <div class=\"grid-2\">\n"
"      <button class=\"rbtn green\" onclick=\"sendSongSearch()\">🎵 เล่นเพลง</button>\n"
"      <button class=\"rbtn primary\" onclick=\"sendYouTubeSearch()\">📺 YouTube</button>\n"
"      <button class=\"rbtn\" onclick=\"addInputToQueue()\">➕ เพิ่มคิวเพลง</button>\n"
"      <button class=\"rbtn cyan\" onclick=\"toggleRadioPanel()\">📻 วิทยุออนไลน์</button>\n"
"    </div>\n"
"    <div class=\"q-wrap\" id=\"radioPanelBox\" style=\"display:none;margin-top:8px;border-color:rgba(90,235,255,0.34);\">\n"
"      <div class=\"q-hdr\" style=\"color:#78f0ff;\"><span>📻 วิทยุออนไลน์ (เลือกคลื่นเปิดขึ้นจอรถทันที)</span><span style=\"color:#ff7b88;cursor:pointer;font-size:11.5px;font-weight:800;\" onclick=\"playRemoteRadio('stop','หยุดวิทยุ')\">⏹️ หยุดวิทยุ</span></div>\n"
"      <div class=\"chips\" style=\"margin-bottom:6px;\">\n"
"        <span class=\"chip\" style=\"border-color:rgba(80,255,165,0.45);color:#aef9ce;\" onclick=\"playRemoteRadio('https://coolism-web.cdn.byteark.com/;stream/1','COOL Fahrenheit 93')\">🇹🇭 COOL 93</span>\n"
"        <span class=\"chip\" style=\"border-color:rgba(80,255,165,0.45);color:#aef9ce;\" onclick=\"playRemoteRadio('https://atimevideo.smartclick.co.th/live/greenlive.sdp/chunklist.m3u8','Green Wave 106.5')\">🇹🇭 Green Wave 106.5</span>\n"
"        <span class=\"chip\" style=\"border-color:rgba(80,255,165,0.45);color:#aef9ce;\" onclick=\"playRemoteRadio('https://atimevideo.smartclick.co.th/live/efmlive.sdp/chunklist.m3u8','EFM 94')\">🇹🇭 EFM 94</span>\n"
"        <span class=\"chip\" style=\"border-color:rgba(80,255,165,0.45);color:#aef9ce;\" onclick=\"playRemoteRadio('https://streaming.flexconnect.net/voiceflex/voiceflex/playlist.m3u8','Flex 104.5')\">🇹🇭 Flex 104.5</span>\n"
"        <span class=\"chip\" style=\"border-color:rgba(80,255,165,0.45);color:#aef9ce;\" onclick=\"playRemoteRadio('http://radio11.plathong.net:8896/;stream.mp3','ลูกทุ่งเน็ตเวิร์ก 90')\">🇹🇭 ลูกทุ่ง 90</span>\n"
"      </div>\n"
"      <div class=\"chips\">\n"
"        <span class=\"chip\" onclick=\"playRemoteRadio('http://rstream.mcot.net:8000/fm107','Met 107')\">🇬🇧 Met 107</span>\n"
"        <span class=\"chip\" onclick=\"playRemoteRadio('https://media-ssl.musicradio.com/CapitalUK','Capital UK')\">🇬🇧 Capital UK</span>\n"
"        <span class=\"chip\" onclick=\"playRemoteRadio('https://media-ssl.musicradio.com/HeartLondon','Heart UK')\">🇬🇧 Heart UK</span>\n"
"        <span class=\"chip\" onclick=\"playRemoteRadio('https://media-ssl.musicradio.com/SmoothChill','Smooth Chill UK')\">🇬🇧 Smooth Chill</span>\n"
"        <span class=\"chip\" onclick=\"playRemoteRadio('http://jazz-wr01.ice.infomaniak.ch/jazz-wr01-128.mp3','Jazz Radio Paris')\">🎷 Jazz Paris</span>\n"
"        <span class=\"chip\" onclick=\"playRemoteRadio('menu','เมนูวิทยุบนจอรถ')\">📺 เปิดเมนูบนจอรถ</span>\n"
"      </div>\n"
"    </div>\n"
"    <div class=\"sr-box\" id=\"ytResultsBox\"></div>\n"
"    <div class=\"q-wrap\" id=\"queueWrap\">\n"
"      <div class=\"q-hdr\">\n"
"        <span id=\"queueCountTxt\">📋 คิวเพลงเล่นต่อเนื่อง (0 เพลง)</span>\n"
"        <span style=\"color:#ff7b88;cursor:pointer;font-size:11px;\" onclick=\"clearSongQueue()\">🗑️ ล้างคิว</span>\n"
"      </div>\n"
"      <div id=\"queueListBox\"><div class=\"hint\" style=\"margin:2px 0 6px;\">กด 🔍 ค้นหา แล้วแตะ <b>+คิว</b> เรียงเพลง 1, 2, 3, 4 เพื่อเล่นต่อเนื่องได้เลยครับ</div></div>\n"
"      <div class=\"row\" id=\"queuePlayRow\" style=\"display:none;margin-top:7px;margin-bottom:0;\">\n"
"        <button class=\"rbtn green\" onclick=\"playFullQueue('music',0)\">🎵 เล่นคิวต่อเนื่อง (แอปเพลง)</button>\n"
"        <button class=\"rbtn primary\" onclick=\"playFullQueue('yt',0)\">📺 เล่นคิวบน YouTube</button>\n"
"      </div>\n"
"    </div>\n"
"    <div class=\"chips\" style=\"margin-top:8px;\">\n"
"      <span class=\"chip\" id=\"ytLang_orig\" onclick=\"setYTAudioLang('orig','🎬 เสียงต้นฉบับ')\" style=\"border-color:#00e5ff;color:#fff;background:rgba(0,180,255,0.24);\">🎬 เสียงต้นฉบับ YT</span>\n"
"      <span class=\"chip\" id=\"ytLang_th\" onclick=\"setYTAudioLang('th','🇹🇭 พากย์ไทย')\">🇹🇭 พากย์ไทย YT (ถ้าคลิปมี)</span>\n"
"      <span class=\"chip\" id=\"ytLang_en\" onclick=\"setYTAudioLang('en','🇬🇧 เสียงอังกฤษ')\">🇬🇧 เสียงอังกฤษ YT</span>\n"
"    </div>\n"
"    <div class=\"chips\" style=\"margin-top:6px;\">\n"
"      <span class=\"chip\" onclick=\"sendCmd('eq','Flat')\">🎚️ Flat</span>\n"
"      <span class=\"chip\" onclick=\"sendCmd('eq','Rock')\">🎸 Rock</span>\n"
"      <span class=\"chip\" onclick=\"sendCmd('eq','Pop')\">🎤 Pop</span>\n"
"      <span class=\"chip\" onclick=\"sendCmd('eq','Dance')\">🔊 Bass/Dance</span>\n"
"      <span class=\"chip\" onclick=\"sendCmd('eq','Jazz')\">🎷 Jazz</span>\n"
"      <span class=\"chip\" onclick=\"sendCmd('eq','Classical')\">🗣️ เสียงใส/คลาสสิก</span>\n"
"    </div>\n"
"    <div class=\"toast\" id=\"mediaToast\"></div>\n"
"  </div>\n"
"\n"
"  <div class=\"card\">\n"
"    <div class=\"card-hdr\">\n"
"      <div class=\"card-title\">❤️ เพลงโปรด & คิวบนจอ iPad</div>\n"
"      <span style=\"color:#00e5ff;cursor:pointer;font-size:11px;font-weight:700;\" onclick=\"loadDeckSync()\">🔄 รีเฟรช</span>\n"
"    </div>\n"
"    <div class=\"chips\" style=\"margin-bottom:8px;\">\n"
"      <span class=\"chip\" id=\"deckTab_fav\" onclick=\"setDeckTab('fav')\" style=\"border-color:#ff5577;color:#fff;background:rgba(255,60,100,0.26);\">❤️ เพลงโปรด</span>\n"
"      <span class=\"chip\" id=\"deckTab_offline\" onclick=\"setDeckTab('offline')\">💾 ออฟไลน์</span>\n"
"      <span class=\"chip\" id=\"deckTab_queue\" onclick=\"setDeckTab('queue')\">🎵 คิวปัจจุบัน</span>\n"
"      <span class=\"chip\" id=\"deckTab_recent\" onclick=\"setDeckTab('recent')\">🕘 เพิ่งฟัง</span>\n"
"    </div>\n"
"    <div id=\"deckSyncList\" style=\"max-height:240px;overflow-y:auto;\"><div class=\"hint\">กำลังโหลดรายการจาก iPad...</div></div>\n"
"  </div>\n"
"\n"
"  <div class=\"card\">\n"
"    <div class=\"card-hdr\">\n"
"      <div class=\"card-title\">🚗 สถานะ PRIUS TRD & iPad สด</div>\n"
"      <div style=\"font-size:11px;color:#22ff88;font-weight:800;\" id=\"gearMini\">GEAR P • iPad --%</div>\n"
"    </div>\n"
"    <div class=\"tel-grid\">\n"
"      <div class=\"tel-box\"><div class=\"tel-lbl\">ความเร็ว / โหมดขับ</div><div class=\"tel-val\" id=\"tSpd\">0 km/h</div><div class=\"tel-sub\" id=\"tMode\">EV READY</div></div>\n"
"      <div class=\"tel-box\"><div class=\"tel-lbl\">แบตเตอรี่ไฮบริด HV</div><div class=\"tel-val\" id=\"tSoc\">--%</div><div class=\"tel-sub\" id=\"tHvT\">HV --°C • พัดลม AUTO</div></div>\n"
"      <div class=\"tel-box\"><div class=\"tel-lbl\">ความร้อนเครื่อง / อินเวอร์เตอร์</div><div class=\"tel-val\" id=\"tEct\">--°C</div><div class=\"tel-sub\" id=\"tInv\">INV --°C • แบต 12V --V</div></div>\n"
"      <div class=\"tel-box\"><div class=\"tel-lbl\">น้ำมันเหลือ / ทริปนี้</div><div class=\"tel-val\" id=\"tFuel\">-- L</div><div class=\"tel-sub\" id=\"tCost\">฿0.0 • -- km/L</div></div>\n"
"    </div>\n"
"    <div class=\"song-banner\" id=\"ipadPwrRemote\" style=\"margin-top:10px;margin-bottom:10px;font-size:12px;color:#bfeaff;\">🔋 ไฟเลี้ยงจอ iPad: กำลังอ่านค่าแบตเตอรี่และแรงดันไฟ...</div>\n"
"    <div class=\"grid-4\">\n"
"      <button class=\"rbtn tile\" onclick=\"sendCmd('screen','home')\"><span class=\"ti\">🏠</span>หน้าหลัก</button>\n"
"      <button class=\"rbtn tile\" onclick=\"sendCmd('screen','drive')\"><span class=\"ti\">🏎️</span>Drive</button>\n"
"      <button class=\"rbtn tile\" onclick=\"sendCmd('screen','maps')\"><span class=\"ti\">🗺️</span>แผนที่</button>\n"
"      <button class=\"rbtn tile\" onclick=\"sendCmd('screen','carplay')\"><span class=\"ti\">🎛️</span>CarPlay</button>\n"
"      <button class=\"rbtn tile green\" onclick=\"sendCmd('screen','music')\"><span class=\"ti\">🎵</span>แอปเพลง</button>\n"
"      <button class=\"rbtn tile primary\" onclick=\"sendCmd('screen','youtube')\"><span class=\"ti\">📺</span>YouTube</button>\n"
"      <button class=\"rbtn tile\" onclick=\"sendCmd('screen','camera')\"><span class=\"ti\">📷</span>กล้องรถ</button>\n"
"      <button class=\"rbtn tile\" onclick=\"sendCmd('night_toggle','1')\"><span class=\"ti\">☀️</span>แสงจอ</button>\n"
"    </div>\n"
"    <div class=\"grid-3\" style=\"margin-bottom:0;\">\n"
"      <button class=\"rbtn\" onclick=\"sendCmd('avrcp_reset','1',0,'',function(ok){showToast(ok?'🔄 รีเฟรชปุ่มพวงมาลัย Bluetooth แล้วครับ':'⚠️ ส่งคำสั่งไม่สำเร็จ');})\">🔄 พวงมาลัย BT</button>\n"
"      <button class=\"rbtn\" onclick=\"sendCmd('blackout','1',0,'',function(ok){showToast(ok?'🌙 สลับโหมดพักหน้าจอ iPad แล้วครับ':'⚠️ ส่งคำสั่งไม่สำเร็จ');})\">🌙 พักหน้าจอ</button>\n"
"      <button class=\"rbtn\" onclick=\"sendCmd('force_peeput','1',0,'',function(ok){showToast(ok?'📶 กำลังสลับจับฮอตสปอต PeePuT...':'⚠️ ส่งคำสั่งไม่สำเร็จ');})\">📶 PeePuT</button>\n"
"    </div>\n"
"    <div class=\"hint\" id=\"ipHintBanner\" style=\"margin-top:8px;\">🌐 เข้าผ่าน <b>http://cardash.local</b> หรือเลข IP ตรงของไอแพด (ไม่ต้องมี s หลัง http) ได้ทันที!</div>\n"
"  </div>\n"
"\n"
"  <div class=\"card\">\n"
"    <div class=\"card-hdr\">\n"
"      <div class=\"card-title\">📍 ส่งพิกัด Google Maps ขึ้นจอรถทันที</div>\n"
"      <div class=\"live-pill\" id=\"carConnBadge\">● เชื่อมต่อรถแล้ว</div>\n"
"    </div>\n"
"    <input class=\"inp\" id=\"mapInput\" type=\"text\" placeholder=\"วางลิงก์ Google Maps หรือพิมพ์ชื่อสถานที่...\" autocomplete=\"off\">\n"
"    <div class=\"grid-2\">\n"
"      <button class=\"rbtn green\" onclick=\"pasteAndSendMap('carplay')\">📋 วางลิงก์ → CarPlay</button>\n"
"      <button class=\"rbtn primary\" onclick=\"sendMap(1,'carplay')\">🎛️ นำทาง CarPlay</button>\n"
"      <button class=\"rbtn\" onclick=\"sendMap(1,'maps')\">🗺️ นำทางเต็มจอ</button>\n"
"      <button class=\"rbtn\" id=\"gpsBoostBtn\" onclick=\"togglePhoneGPS()\">🛰️ GPS มือถือ: OFF</button>\n"
"    </div>\n"
"    <div class=\"chips\" id=\"quickMapChips\">\n"
"      <span class=\"chip\" id=\"pinHomeChip\" style=\"border-color:rgba(34,255,136,0.55);color:#aef9ce;background:rgba(0,184,98,0.20);\" onclick=\"goSavedPlace('home','🏠 บ้าน')\">🏠 กลับบ้าน</span>\n"
"      <span class=\"chip\" id=\"pinWorkChip\" style=\"border-color:rgba(0,229,255,0.55);color:#bfeaff;background:rgba(0,180,255,0.20);\" onclick=\"goSavedPlace('work','🏢 ที่ทำงาน')\">🏢 ไปที่ทำงาน</span>\n"
"      <span class=\"chip\" onclick=\"configSavedPlaces()\">📌 ตั้งหมุดบ้าน/งาน</span>\n"
"      <span class=\"chip\" onclick=\"quickDest('ปั๊มน้ำมัน')\">⛽ ปั๊มน้ำมันใกล้ฉัน</span>\n"
"      <span class=\"chip\" onclick=\"quickDest('7-Eleven')\">🏪 7-Eleven</span>\n"
"      <span class=\"chip\" onclick=\"quickDest('Cafe Amazon')\">☕ คาเฟ่ / จุดพักรถ</span>\n"
"      <span class=\"chip\" onclick=\"quickDest('ร้านอาหาร')\">🍜 ร้านอาหาร</span>\n"
"    </div>\n"
"    <div class=\"chips\" id=\"recentChips\" style=\"margin-top:6px;\"></div>\n"
"    <div class=\"toast\" id=\"mapToast\"></div>\n"
"    <div class=\"hint\">💡 วิธีใช้: เปิดแอป <b>Google Maps</b> ในมือถือ → กด <b>แชร์ (Share)</b> → <b>คัดลอกลิงก์</b> แล้วกดปุ่มสีเขียวด้านบน พิกัดจริงจะเด้งนำทางบนจอ CarDash ทันที!</div>\n"
"  </div>\n"
"</div>\n"
"\n"
"<div id=\"carView\" style=\"padding-top:10px;\">\n"
"  <div class=\"card\">\n"
"    <div class=\"card-hdr\">\n"
"      <div class=\"card-title\">🔋 สุขภาพแบตไฮบริด 14 บล็อก & OBD2</div>\n"
"      <div class=\"live-pill\" id=\"obdLivePill\">○ รอสวิตช์รถ</div>\n"
"    </div>\n"
"    <div class=\"tel-grid\">\n"
"      <div class=\"tel-box\"><div class=\"tel-lbl\">แรงดันรวม / กระแสไฟ</div><div class=\"tel-val\" id=\"hvPackTxt\">-- V</div><div class=\"tel-sub\" id=\"hvAmpTxt\">+0.0 A • SOC --%</div></div>\n"
"      <div class=\"tel-box\"><div class=\"tel-lbl\">ความสมดุลเซลล์ (ΔV)</div><div class=\"tel-val\" id=\"hvDeltaTxt\">-- V</div><div class=\"tel-sub\" id=\"hvGradeTxt\">รอวัดค่า 14 บล็อก</div></div>\n"
"      <div class=\"tel-box\"><div class=\"tel-lbl\">อุณหภูมิแบต / ลมดูด</div><div class=\"tel-val\" id=\"hvTempBig\">-- °C</div><div class=\"tel-sub\" id=\"hvInletTxt\">ลมเข้า --°C • พัดลม AUTO</div></div>\n"
"      <div class=\"tel-box\"><div class=\"tel-lbl\">แบต 12V / น้ำหล่อเย็น</div><div class=\"tel-val\" id=\"auxBigTxt\">-- V</div><div class=\"tel-sub\" id=\"ectInvTxt\">เครื่อง --°C • INV --°C</div></div>\n"
"      <div class=\"tel-box\" style=\"grid-column:span 2;\"><div class=\"tel-lbl\">🔋 แบตเตอรี่ & แรงดันไฟจอ iPad mini 2</div><div class=\"tel-val\" id=\"ipadBigTxt\" style=\"font-size:17px;\">--% • -- V</div><div class=\"tel-sub\" id=\"ipadSubTxt\">สถานะไฟชาร์จ -- • อุณหภูมิแบต --°C</div></div>\n"
"    </div>\n"
"    <div class=\"blk-grid\" id=\"hvBlocksGrid\"></div>\n"
"    <div class=\"row\" style=\"margin-top:8px;\">\n"
"      <button class=\"rbtn\" onclick=\"setFanRemote(0)\">🌀 พัดลม AUTO</button>\n"
"      <button class=\"rbtn\" onclick=\"setFanRemote(4)\">❄️ พัดลมระดับ 4</button>\n"
"      <button class=\"rbtn green\" onclick=\"setFanRemote(6)\">🚀 พัดลมแรงสุด</button>\n"
"    </div>\n"
"    <div class=\"row\" style=\"margin-bottom:0;\">\n"
"      <button class=\"rbtn\" onclick=\"scanDTCRemote()\">🔍 สแกนโค้ดไฟโชว์ (DTC)</button>\n"
"      <button class=\"rbtn primary\" onclick=\"clearDTCRemote()\">🧹 ลบโค้ดไฟโชว์</button>\n"
"    </div>\n"
"    <div class=\"song-banner\" id=\"dtcResultBox\" style=\"margin-top:9px;margin-bottom:0;white-space:normal;line-height:1.4;\">✅ ระบบพร้อมสแกนโค้ดเครื่องยนต์ / ไฮบริด / แบต HV / ABS</div>\n"
"    <div class=\"toast\" id=\"carToast\"></div>\n"
"  </div>\n"
"\n"
"  <div class=\"card\">\n"
"    <div class=\"card-hdr\">\n"
"      <div class=\"card-title\">📊 สรุปทริป & ค่าน้ำมันรายวัน / 30 วัน</div>\n"
"      <div style=\"font-size:11px;color:#00e5ff;font-weight:800;\" id=\"tripDaysBadge\">ซิงก์จากรถ</div>\n"
"    </div>\n"
"    <div class=\"tel-grid\" style=\"margin-bottom:10px;\">\n"
"      <div class=\"tel-box\"><div class=\"tel-lbl\">ระยะทางสะสม (30 วัน)</div><div class=\"tel-val\" id=\"sum30Km\">0.0 กม.</div><div class=\"tel-sub\" id=\"sum30Trips\">0 ทริป</div></div>\n"
"      <div class=\"tel-box\"><div class=\"tel-lbl\">ค่าน้ำมันตามทริป (30 วัน)</div><div class=\"tel-val\" id=\"sum30Cost\">฿0</div><div class=\"tel-sub\" id=\"sum30Fuel\">0.0 ลิตร • -- km/L</div></div>\n"
"    </div>\n"
"    <div class=\"q-wrap\" style=\"margin-top:0;margin-bottom:10px;\">\n"
"      <div class=\"q-hdr\"><span>⛽ บันทึกบิลเติมน้ำมันตามใบเสร็จ</span><span id=\"refuelRateBadge\" style=\"color:#22ff88;font-size:11px;\">E20 / 95 / 91</span></div>\n"
"      <div class=\"chips\" id=\"fuelTypeChips\" style=\"margin:2px 0 8px;\">\n"
"        <span class=\"chip\" id=\"ft_E20\" onclick=\"selectRefuelType('E20','E20')\">🌿 E20</span>\n"
"        <span class=\"chip\" id=\"ft_G95\" onclick=\"selectRefuelType('G95','แก๊สโซฮอล์ 95')\" style=\"border-color:#00e5ff;color:#fff;background:rgba(0,180,255,0.28);\">⛽ แก๊สโซฮอล์ 95</span>\n"
"        <span class=\"chip\" id=\"ft_G91\" onclick=\"selectRefuelType('G91','แก๊สโซฮอล์ 91')\">🟢 แก๊สโซฮอล์ 91</span>\n"
"        <span class=\"chip\" id=\"ft_P95\" onclick=\"selectRefuelType('P95','พรีเมียม 95')\">✨ พรีเมียม 95</span>\n"
"      </div>\n"
"      <div class=\"row\" style=\"margin-bottom:6px;\">\n"
"        <input class=\"inp\" id=\"refuelBaht\" type=\"number\" step=\"any\" inputmode=\"decimal\" placeholder=\"ยอดรวม (บาท) เช่น 500\" style=\"margin-bottom:0;-webkit-flex:1.15;flex:1.15;font-size:13px;padding:10px 8px;\" oninput=\"onRefuelFieldEdit('baht')\">\n"
"        <input class=\"inp\" id=\"refuelPpl\" type=\"number\" step=\"any\" inputmode=\"decimal\" placeholder=\"ราคา/ลิตร\" style=\"margin-bottom:0;-webkit-flex:1;flex:1;font-size:13px;padding:10px 8px;\" oninput=\"onRefuelFieldEdit('ppl')\">\n"
"        <input class=\"inp\" id=\"refuelLiters\" type=\"number\" step=\"any\" inputmode=\"decimal\" placeholder=\"จำนวนลิตร\" style=\"margin-bottom:0;-webkit-flex:1;flex:1;font-size:13px;padding:10px 8px;\" oninput=\"onRefuelFieldEdit('liters')\">\n"
"      </div>\n"
"      <div class=\"hint\" style=\"margin:0 0 6px;font-size:11px;\">💡 เลือกชนิดน้ำมันด้านบน แล้วกรอก <b>ยอดเงิน + ราคา/ลิตร</b> หรือ <b>จำนวนลิตร</b> ตามใบเสร็จ ช่องที่เหลือจะคำนวณให้อัตโนมัติครับ</div>\n"
"      <div class=\"row\" style=\"margin-bottom:4px;\">\n"
"        <button class=\"rbtn green\" onclick=\"saveRefuelLog()\">💾 บันทึกบิลใบเสร็จ & ซิงก์เรตราคาขึ้นจอรถ</button>\n"
"      </div>\n"
"      <div id=\"refuelSummaryTxt\" class=\"hint\" style=\"margin:4px 0 4px;color:#bfeaff;\">ยอดเติมจริง 30 วัน: ฿0 (0 ครั้ง)</div>\n"
"      <div id=\"refuelListBox\"></div>\n"
"    </div>\n"
"    <div class=\"q-wrap\" id=\"monthlyWrap\" style=\"margin-top:0;margin-bottom:10px;display:none;border-color:rgba(110,235,255,0.24);\">\n"
"      <div class=\"q-hdr\" style=\"color:#78f0ff;\"><span>📊 สรุปยอดสะสมรายเดือน (ระยะทาง & ค่าน้ำมัน)</span><span id=\"monthlyCountBadge\" style=\"color:#4dffaa;font-size:11px;\"></span></div>\n"
"      <div id=\"monthlySummaryList\"></div>\n"
"    </div>\n"
"    <div id=\"dailyTripList\"><div class=\"hint\">กำลังโหลดประวัติการเดินทางรายวัน...</div></div>\n"
"  </div>\n"
"\n"
"  <div class=\"card\">\n"
"    <div class=\"card-hdr\">\n"
"      <div class=\"card-title\">🛠️ แจ้งเตือนเช็กระยะตามเลขไมล์จริง</div>\n"
"      <div style=\"font-size:12px;color:#22ff88;font-weight:900;\" id=\"curOdoTxt\">ไมล์รถ -- กม.</div>\n"
"    </div>\n"
"    <div class=\"row\" style=\"margin-bottom:10px;\">\n"
"      <input class=\"inp\" id=\"odoInput\" type=\"number\" inputmode=\"numeric\" placeholder=\"ใส่เลขไมล์หน้าปัดรถปัจจุบัน (กม.)...\" style=\"margin-bottom:0;-webkit-flex:1;flex:1;\">\n"
"      <button class=\"rbtn\" style=\"-webkit-flex:0 0 112px;flex:0 0 112px;\" onclick=\"saveRealOdo()\">💾 ตั้งไมล์รถ</button>\n"
"    </div>\n"
"    <div id=\"maintListBox\"></div>\n"
"  </div>\n"
"</div>\n"
"\n"
"<div id=\"hudView\" class=\"t-cyan\">\n"
"  <div class=\"topbar\">\n"
"    <div class=\"status-left acc\"><span class=\"dot\" id=\"connDot\"></span><span>PRIUS TRD • HUD</span></div>\n"
"    <div class=\"clock-big\" id=\"clockTxt\">--:--</div>\n"
"    <div class=\"trip-txt acc\" id=\"wifiTxt\">TRD LIVE</div>\n"
"  </div>\n"
"  <div class=\"stage\">\n"
"    <div class=\"zone z-nav\">\n"
"      <div class=\"nav-row\">\n"
"        <div class=\"nav-arrow acc\" id=\"navArrow\">↑</div>\n"
"        <div><div class=\"nav-dist\" id=\"navDist\">GPS LIVE</div><div class=\"nav-sub acc\" id=\"navSub\">AUTO SYNC</div></div>\n"
"      </div>\n"
"      <div class=\"nav-street\" id=\"navStreet\">ซิงก์พิกัดสดจาก iPad อัตโนมัติ</div>\n"
"    </div>\n"
"    <div class=\"zone z-spd\">\n"
"      <div id=\"digitalWrap\">\n"
"        <div class=\"speed-num\" id=\"speedNum\">0</div>\n"
"        <div><div class=\"gear-badge\" id=\"gearBox\">P</div><div class=\"unit-txt acc\">KM/H</div></div>\n"
"      </div>\n"
"    </div>\n"
"    <div class=\"zone z-hyb\">\n"
"      <div class=\"ev-tag\" id=\"modePill\">⚡ EV ELECTRIC</div>\n"
"      <div class=\"soc-big\">HV <span id=\"socVal\">--%</span></div>\n"
"      <div class=\"hyb-metrics\"><span id=\"ectTxt\">--°C</span> • <span id=\"auxTxt\">--V</span></div>\n"
"      <div class=\"hyb-metrics\" style=\"margin-top:5px;color:#ffcf56;\" id=\"fuelCostTxt\">⛽ ฿0.0</div>\n"
"    </div>\n"
"  </div>\n"
"  <div class=\"botbar\">\n"
"    <div>\n"
"      <button class=\"btn\" id=\"modeBtn\" onclick=\"toggleMirror()\">📱 มองตรง</button>\n"
"      <button class=\"btn\" id=\"themeBtn\" onclick=\"cycleTheme()\">🎨 สลับสี</button>\n"
"    </div>\n"
"    <div style=\"font-size:13px;color:#7cb8d4;max-width:48%;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;\" id=\"songTxt\">🎵 PRIUS TRD</div>\n"
"  </div>\n"
"</div>\n"
"\n"
"<script>\n"
"var curView = 'remote', isMirror = false, themeIdx = 0, gpsWatchId = null, lastGpsSent = 0;\n"
"var themes = ['t-cyan','t-green','t-red'];\n"
"function toggleRadioPanel(){\n"
"  var b = document.getElementById('radioPanelBox');\n"
"  if(!b) return;\n"
"  b.style.display = (b.style.display === 'none' || !b.style.display) ? 'block' : 'none';\n"
"}\n"
"function playRemoteRadio(urlOrOp, label){\n"
"  sendCmd('radio', urlOrOp, 0, label || '', function(ok){\n"
"    if(urlOrOp === 'stop') showMediaToast(ok ? '⏹️ หยุดวิทยุแล้วครับ' : '⚠️ ส่งคำสั่งไม่สำเร็จ');\n"
"    else if(urlOrOp === 'menu') showMediaToast(ok ? '📻 เปิดเมนูวิทยุบนจอ iPad แล้วครับ' : '⚠️ ส่งคำสั่งไม่สำเร็จ');\n"
"    else showMediaToast(ok ? ('📻 กำลังเปิดคลื่น ' + label + ' บนจอรถ...') : '⚠️ ส่งคำสั่งไม่สำเร็จ');\n"
"  });\n"
"}\n"
"function setView(v){\n"
"  curView = v;\n"
"  var tq = document.getElementById('topQuickWrap');\n"
"  if(tq) tq.style.display = (v === 'hud') ? 'none' : 'block';\n"
"  document.getElementById('remoteView').style.display = (v === 'remote') ? 'block' : 'none';\n"
"  document.getElementById('carView').style.display = (v === 'car') ? 'block' : 'none';\n"
"  document.getElementById('hudView').style.display = (v === 'hud') ? '-webkit-flex' : 'none';\n"
"  if(v === 'hud') document.getElementById('hudView').style.display = 'flex';\n"
"  document.getElementById('tabRemote').className = 'ms-btn' + (v === 'remote' ? ' active' : '');\n"
"  document.getElementById('tabCar').className = 'ms-btn' + (v === 'car' ? ' active' : '');\n"
"  document.getElementById('tabHud').className = 'ms-btn' + (v === 'hud' ? ' active' : '');\n"
"  if(v === 'car') loadCarHealthDetail();\n"
"}\n"
"function showTopActionToast(msg){\n"
"  var t = document.getElementById('topCacheToast');\n"
"  if(!t){ showCarToast(msg); return; }\n"
"  t.innerText = msg; t.style.display = 'block';\n"
"  setTimeout(function(){ t.style.display = 'none'; }, 4500);\n"
"}\n"
"function showCarToast(msg){\n"
"  var t = document.getElementById('carToast');\n"
"  if(!t){ showToast(msg); return; }\n"
"  t.innerText = msg; t.style.display = 'block';\n"
"  setTimeout(function(){ t.style.display = 'none'; }, 4200);\n"
"}\n"
"function setFanRemote(lvl){\n"
"  sendCmd('hv_fan', String(lvl), 1);\n"
"  showCarToast(lvl === 0 ? '🌀 ตั้งพัดลมแบตไฮบริดเป็นโหมด AUTO แล้วครับ' : ('🚀 สั่งเร่งพัดลมแบตไฮบริดระดับ ' + lvl + ' แล้วครับ'));\n"
"}\n"
"function scanDTCRemote(){\n"
"  sendCmd('dtc_scan', '1', 1);\n"
"  document.getElementById('dtcResultBox').innerText = '🔍 กำลังสแกนกล่องเครื่องยนต์, ไฮบริด, แบต HV และ ABS...';\n"
"  showCarToast('🔍 ส่งคำสั่งสแกนโค้ดไฟโชว์ไปที่รถแล้วครับ');\n"
"}\n"
"function clearDTCRemote(){\n"
"  if(!confirm('ยืนยันส่งคำสั่งลบโค้ดไฟโชว์ (Clear Prius DTCs) ทั้งหมดหรือไม่ครับ?')) return;\n"
"  sendCmd('dtc_clear', '1', 1);\n"
"  showCarToast('🧹 ส่งคำสั่งลบโค้ดไฟโชว์เรียบร้อยครับ');\n"
"}\n"
"function render14Blocks(blocks){\n"
"  var g = document.getElementById('hvBlocksGrid');\n"
"  if(!g) return;\n"
"  var arr = (Array.isArray(blocks) && blocks.length >= 14) ? blocks : [];\n"
"  var html = '';\n"
"  for(var i=0;i<14;i++){\n"
"    var v = arr.length ? Number(arr[i] || 0) : 0;\n"
"    var pct = v > 10 ? Math.max(12, Math.min(100, Math.round(((v - 14.2) / 2.6) * 100))) : 18;\n"
"    html += '<div class=\"blk-cell\"><div class=\"blk-id\">B' + (i+1) + '</div><div class=\"blk-bar-bg\"><div class=\"blk-bar-fill\" style=\"height:' + pct + '%;\"></div></div><div class=\"blk-v\">' + (v > 1 ? v.toFixed(2) : '--') + '</div></div>';\n"
"  }\n"
"  g.innerHTML = html;\n"
"}\n"
"function saveRealOdo(){\n"
"  var v = Number((document.getElementById('odoInput').value || '').trim());\n"
"  if(!v || v < 0){ showCarToast('⚠️ กรุณาพิมพ์ตัวเลขไมล์รถปัจจุบันก่อนครับ'); return; }\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/carhealth?op=set_odo&km=' + encodeURIComponent(v) + '&t=' + Date.now(), true);\n"
"  x.onload = function(){ document.getElementById('odoInput').value = ''; showCarToast('✅ บันทึกเลขไมล์รถ ' + v.toLocaleString() + ' กม. เรียบร้อย!'); loadCarHealthDetail(); };\n"
"  x.send();\n"
"}\n"
"var selFuelCode = 'G95', selFuelLabel = 'แก๊สโซฮอล์ 95', knownFuelPrices = {}, userInitializedRefuelUI = false;\n"
"function selectRefuelType(code, label, skipPriceFill){\n"
"  selFuelCode = code; selFuelLabel = label;\n"
"  ['E20','G95','G91','P95'].forEach(function(k){\n"
"    var el = document.getElementById('ft_' + k);\n"
"    if(!el) return;\n"
"    if(k === code){ el.style.borderColor = '#00e5ff'; el.style.color = '#fff'; el.style.background = 'rgba(0,180,255,0.28)'; }\n"
"    else { el.style.borderColor = 'rgba(130,200,255,0.28)'; el.style.color = '#bfeaff'; el.style.background = 'rgba(20,34,52,0.9)'; }\n"
"  });\n"
"  var pEl = document.getElementById('refuelPpl');\n"
"  if(!skipPriceFill && pEl && knownFuelPrices[code] && Number(knownFuelPrices[code]) >= 10){\n"
"    pEl.value = Number(knownFuelPrices[code]).toFixed(2);\n"
"    onRefuelFieldEdit('ppl');\n"
"  }\n"
"}\n"
"function onRefuelFieldEdit(changed){\n"
"  var bEl = document.getElementById('refuelBaht');\n"
"  var pEl = document.getElementById('refuelPpl');\n"
"  var lEl = document.getElementById('refuelLiters');\n"
"  var b = Number((bEl.value || '').trim());\n"
"  var p = Number((pEl.value || '').trim());\n"
"  var l = Number((lEl.value || '').trim());\n"
"  if(changed === 'baht'){\n"
"    if(b > 0 && p >= 10) lEl.value = (b / p).toFixed(2);\n"
"    else if(b > 0 && l > 0.1) pEl.value = (b / l).toFixed(2);\n"
"  } else if(changed === 'ppl'){\n"
"    if(b > 0 && p >= 10) lEl.value = (b / p).toFixed(2);\n"
"    else if(l > 0.1 && p >= 10) bEl.value = (l * p).toFixed(1);\n"
"  } else if(changed === 'liters'){\n"
"    if(b > 0 && l > 0.1) pEl.value = (b / l).toFixed(2);\n"
"    else if(l > 0.1 && p >= 10) bEl.value = (l * p).toFixed(1);\n"
"  }\n"
"}\n"
"function saveRefuelLog(){\n"
"  var b = Number((document.getElementById('refuelBaht').value || '').trim());\n"
"  var p = Number((document.getElementById('refuelPpl').value || '').trim());\n"
"  var l = Number((document.getElementById('refuelLiters').value || '').trim());\n"
"  if((!b || b <= 0) && p >= 10 && l > 0.1) b = Number((p * l).toFixed(2));\n"
"  if(!b || b <= 0){ showCarToast('⚠️ กรุณาใส่ยอดเงินรวม (บาท) หรือ ราคา/ลิตร คู่กับจำนวนลิตรครับ'); return; }\n"
"  var u = '/api/carhealth?op=add_refuel&ftype=' + encodeURIComponent(selFuelLabel) + '&fcode=' + encodeURIComponent(selFuelCode) + '&baht=' + encodeURIComponent(b) + '&ppl=' + encodeURIComponent(p || 0) + '&liters=' + encodeURIComponent(l || 0) + '&t=' + Date.now();\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', u, true);\n"
"  x.onload = function(){\n"
"    document.getElementById('refuelBaht').value = '';\n"
"    document.getElementById('refuelLiters').value = '';\n"
"    try {\n"
"      var r = JSON.parse(x.responseText);\n"
"      if(r.syncedPrice && Number(r.syncedPrice) >= 10) sendCmd('set_fuel_price', String(r.syncedPrice), 1, selFuelCode);\n"
"    } catch(e){}\n"
"    showCarToast('✅ บันทึกบิล ' + selFuelLabel + ' ฿' + Math.round(b).toLocaleString() + ' เรียบร้อย!');\n"
"    loadCarHealthDetail();\n"
"  };\n"
"  x.send();\n"
"}\n"
"function delRefuelItem(id){\n"
"  if(!confirm('ลบบิลเติมน้ำมันรายการนี้ใช่ไหมครับ?')) return;\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/carhealth?op=del_refuel&id=' + encodeURIComponent(id) + '&t=' + Date.now(), true);\n"
"  x.onload = function(){ showCarToast('🗑️ ลบรายการเติมน้ำมันแล้วครับ'); loadCarHealthDetail(); };\n"
"  x.send();\n"
"}\n"
"function resetMaintItem(key, label){\n"
"  if(!confirm('บันทึกว่าเพิ่งเปลี่ยน/ทำรายการ \"' + label + '\" ที่เลขไมล์ปัจจุบันใช่ไหมครับ?')) return;\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/carhealth?op=reset&item=' + encodeURIComponent(key) + '&t=' + Date.now(), true);\n"
"  x.onload = function(){ showCarToast('✅ เริ่มนับระยะ ' + label + ' ใหม่เรียบร้อย!'); loadCarHealthDetail(); };\n"
"  x.send();\n"
"}\n"
"function cleanIpadCacheRemote(){\n"
"  var btn = document.getElementById('topCacheBtn');\n"
"  if(btn) btn.innerText = '⏳ กำลังล้างแคช & คืนแรม...';\n"
"  showTopActionToast('🧹 กำลังล้างไฟล์แคชชั่วคราวและคืนแรมบน iPad...');\n"
"  sendCmd('clean_cache', '1', 1);\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/carhealth?op=clean_cache&t=' + Date.now(), true);\n"
"  x.onload = function(){\n"
"    if(btn) btn.innerText = '✅ ล้างแคช & คืนแรมแล้ว!';\n"
"    showTopActionToast('✅ เคลียร์แคชและคืนแรม iPad เรียบร้อย! (ประวัติทริป/คิวเพลง/หมุดแผนที่อยู่ครบ 100%)');\n"
"    setTimeout(function(){ if(btn) btn.innerText = '🧹 เคลียร์แคช & คืนแรม iPad ทันที'; }, 3500);\n"
"  };\n"
"  x.onerror = function(){ if(btn) btn.innerText = '🧹 เคลียร์แคช & คืนแรม iPad ทันที'; };\n"
"  x.send();\n"
"}\n"
"function pushTelegramNow(){\n"
"  showTopActionToast('📲 กำลังส่งสรุปสถานะรถและค่าน้ำมันเข้า Telegram...');\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/carhealth?op=tg_push&t=' + Date.now(), true);\n"
"  x.onload = function(){\n"
"    try {\n"
"      var r = JSON.parse(x.responseText);\n"
"      if(r.tgSent) showTopActionToast('✅ ส่งรายงานเข้าแชต @cardash_monitor_bot เรียบร้อยครับ!');\n"
"      else showTopActionToast('⚠️ เปิดบอท @cardash_monitor_bot ใน Telegram แล้วกด Start 1 ครั้งเพื่อผูกบัญชีครับ');\n"
"    } catch(e){ showTopActionToast('📲 ส่งคำสั่งเข้า Telegram แล้วครับ'); }\n"
"  };\n"
"  x.send();\n"
"}\n"
"function loadCarHealthDetail(){\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/carhealth?t=' + Date.now(), true);\n"
"  x.onload = function(){\n"
"    if(x.status !== 200) return;\n"
"    try {\n"
"      var r = JSON.parse(x.responseText);\n"
"      document.getElementById('curOdoTxt').innerText = 'ไมล์รถ ' + Math.round(r.currentOdo || 0).toLocaleString() + ' กม.';\n"
"      document.getElementById('sum30Km').innerText = Number(r.sum30Km || 0).toFixed(1) + ' กม.';\n"
"      document.getElementById('sum30Trips').innerText = (r.sum30Trips || 0) + ' ทริป • ' + (r.activeDays || 0) + ' วันที่มีขับ';\n"
"      document.getElementById('sum30Cost').innerText = '฿' + Math.round(Number(r.sum30Cost || 0)).toLocaleString();\n"
"      document.getElementById('sum30Fuel').innerText = Number(r.sum30Fuel || 0).toFixed(1) + ' L • เฉลี่ย ' + (r.avgKmL || '--') + ' km/L';\n"
"      if(r.fuelPrices) knownFuelPrices = r.fuelPrices;\n"
"      var rb = document.getElementById('refuelRateBadge');\n"
"      if(rb) rb.innerText = (r.fuelType || selFuelLabel) + ' • ' + (r.fuelPrice || '30.50') + ' ฿/L';\n"
"      if(!userInitializedRefuelUI){\n"
"        userInitializedRefuelUI = true;\n"
"        var ft = r.fuelType || '';\n"
"        if(ft.indexOf('E20') >= 0) selectRefuelType('E20','E20',true);\n"
"        else if(ft.indexOf('91') >= 0) selectRefuelType('G91','แก๊สโซฮอล์ 91',true);\n"
"        else if(ft.indexOf('พรีเมียม') >= 0) selectRefuelType('P95','พรีเมียม 95',true);\n"
"        else selectRefuelType('G95','แก๊สโซฮอล์ 95',true);\n"
"        var pInp = document.getElementById('refuelPpl');\n"
"        if(pInp && !pInp.value && r.fuelPrice) pInp.value = Number(r.fuelPrice).toFixed(2);\n"
"      }\n"
"      var rs = document.getElementById('refuelSummaryTxt');\n"
"      if(rs) rs.innerText = 'ยอดบิลเติมจริง 30 วัน: ฿' + Math.round(Number(r.refuel30Baht || 0)).toLocaleString() + ' (' + Number(r.refuel30Liters || 0).toFixed(2) + ' L • ' + (r.refuel30Count || 0) + ' ครั้ง)';\n"
"      var rBox = document.getElementById('refuelListBox');\n"
"      if(rBox){\n"
"        if(Array.isArray(r.refuels) && r.refuels.length > 0){\n"
"          rBox.innerHTML = r.refuels.map(function(rf){\n"
"            var ftTag = rf.ftype ? ('[' + rf.ftype + '] ') : '';\n"
"            return '<div class=\"tlog-row\" style=\"padding:5px 0;\"><span style=\"color:#ffe082;font-weight:800;\">⛽ ' + rf.date + ' • ' + ftTag + '฿' + Math.round(rf.baht).toLocaleString() + ' (' + Number(rf.liters).toFixed(2) + 'L @ ' + Number(rf.ppl).toFixed(2) + ')</span><button class=\"q-mini del\" onclick=\"delRefuelItem(\\'' + rf.id + '\\')\">✕</button></div>';\n"
"          }).join('');\n"
"        } else { rBox.innerHTML = ''; }\n"
"      }\n"
"      var mWrap = document.getElementById('monthlyWrap');\n"
"      var mList = document.getElementById('monthlySummaryList');\n"
"      var mBadge = document.getElementById('monthlyCountBadge');\n"
"      var dBox = document.getElementById('dailyTripList');\n"
"      if(Array.isArray(r.days) && r.days.length > 0){\n"
"        if(mWrap && mList){\n"
"          var thMon = ['','ม.ค.','ก.พ.','มี.ค.','เม.ย.','พ.ค.','มิ.ย.','ก.ค.','ส.ค.','ก.ย.','ต.ค.','พ.ย.','ธ.ค.'];\n"
"          var mMap = {}, mKeys = [];\n"
"          r.days.forEach(function(dy){\n"
"            var ds = String(dy.date || '');\n"
"            var ym = (ds.length >= 7) ? ds.slice(0, 7) : 'อื่นๆ';\n"
"            if(!mMap[ym]){ mMap[ym] = {ym:ym, km:0, cost:0, fuelL:0, trips:0}; mKeys.push(ym); }\n"
"            mMap[ym].km += Number(dy.km || 0);\n"
"            mMap[ym].cost += Number(dy.cost || 0);\n"
"            mMap[ym].fuelL += Number(dy.fuelL || 0);\n"
"            mMap[ym].trips += Number(dy.trips || 0);\n"
"          });\n"
"          mKeys.sort(function(a,b){ return a < b ? 1 : (a > b ? -1 : 0); });\n"
"          mWrap.style.display = mKeys.length ? 'block' : 'none';\n"
"          if(mBadge) mBadge.innerText = mKeys.length + ' เดือน';\n"
"          mList.innerHTML = mKeys.map(function(k, idx){\n"
"            var o = mMap[k];\n"
"            var pts = k.split('-');\n"
"            var lbl = (pts.length === 2 && Number(pts[1]) >= 1 && Number(pts[1]) <= 12) ? (thMon[Number(pts[1])] + ' ' + (Number(pts[0]) + 543)) : k;\n"
"            var kml = (o.fuelL > 0.05) ? (o.km / o.fuelL).toFixed(1) : '--';\n"
"            var hi = (idx === 0) ? 'color:#4dffaa;' : 'color:#bfeaff;';\n"
"            return '<div class=\"tlog-row\" style=\"padding:7px 2px;\"><span style=\"' + hi + 'font-weight:900;\">📆 ' + lbl + ' <span style=\"color:#8fb8d4;font-weight:700;\">(' + o.trips + ' ทริป • ' + kml + ' km/L)</span></span><span style=\"color:#fff;font-weight:900;\">' + o.km.toFixed(1) + ' กม. • <span style=\"color:#4dffaa;\">฿' + Math.round(o.cost).toLocaleString() + '</span></span></div>';\n"
"          }).join('');\n"
"        }\n"
"        dBox.innerHTML = r.days.map(function(dy){\n"
"          return '<div class=\"tlog-row\"><span style=\"color:#bfeaff;font-weight:800;\">📅 ' + dy.date + ' (' + dy.trips + ' ทริป)</span><span style=\"color:#fff;font-weight:900;\">' + Number(dy.km).toFixed(1) + ' กม. • <span style=\"color:#22ff88;\">฿' + Math.round(dy.cost) + '</span> (' + Number(dy.fuelL).toFixed(2) + 'L)</span></div>';\n"
"        }).join('');\n"
"      } else {\n"
"        if(mWrap) mWrap.style.display = 'none';\n"
"        dBox.innerHTML = '<div class=\"hint\">ยังไม่มีประวัติการวิ่งที่มีระยะทางบันทึกไว้</div>';\n"
"      }\n"
"      var mBox = document.getElementById('maintListBox');\n"
"      if(Array.isArray(r.maint)){\n"
"        mBox.innerHTML = r.maint.map(function(m){\n"
"          var used = Math.max(0, (r.currentOdo || 0) - (m.lastOdo || 0));\n"
"          var rem = Math.max(0, m.interval - used);\n"
"          var pct = Math.min(100, Math.round((used / m.interval) * 100));\n"
"          var warn = rem <= 1000;\n"
"          return '<div class=\"m-row\"><div class=\"m-top\"><div class=\"m-title\">' + m.title + '</div><button class=\"q-mini\" onclick=\"resetMaintItem(\\'' + m.key + '\\',\\'' + m.title + '\\')\">🔄 รีเซ็ต</button></div><div class=\"m-sub\">วิ่งไป ' + Math.round(used).toLocaleString() + ' / ' + m.interval.toLocaleString() + ' กม. • <span style=\"color:' + (warn ? '#ff6b7a' : '#22ff88') + ';\">' + (rem > 0 ? ('เหลืออีก ' + Math.round(rem).toLocaleString() + ' กม.') : '⚠️ ถึงกำหนดเช็กระยะแล้ว!') + '</span></div><div class=\"pbar\"><div class=\"pfill' + (warn ? ' warn' : '') + '\" style=\"width:' + pct + '%;\"></div></div></div>';\n"
"        }).join('');\n"
"      }\n"
"    } catch(e){}\n"
"  };\n"
"  x.send();\n"
"}\n"
"function toggleMirror(){\n"
"  isMirror = !isMirror;\n"
"  document.getElementById('hudView').className = themes[themeIdx] + (isMirror ? ' mirror' : '');\n"
"  document.getElementById('modeBtn').innerText = isMirror ? '🪞 สะท้อนกระจก' : '📱 มองตรง';\n"
"}\n"
"function cycleTheme(){\n"
"  themeIdx = (themeIdx + 1) % 3;\n"
"  document.getElementById('hudView').className = themes[themeIdx] + (isMirror ? ' mirror' : '');\n"
"}\n"
"function showToast(msg){\n"
"  var t = document.getElementById('mapToast');\n"
"  t.innerText = msg; t.style.display = 'block';\n"
"  setTimeout(function(){ t.style.display = 'none'; }, 4500);\n"
"}\n"
"function saveRecent(q){\n"
"  try {\n"
"    var arr = JSON.parse(localStorage.getItem('trd_recent_places') || '[]');\n"
"    var label = q.length > 34 ? (q.indexOf('http') >= 0 ? ('📍 ลิงก์หมุด (' + q.slice(-8) + ')') : (q.slice(0,32) + '…')) : q;\n"
"    arr = arr.filter(function(x){ return x.q !== q; });\n"
"    arr.unshift({q:q, l:label});\n"
"    if(arr.length > 5) arr = arr.slice(0,5);\n"
"    localStorage.setItem('trd_recent_places', JSON.stringify(arr));\n"
"    renderRecents();\n"
"  } catch(e){}\n"
"}\n"
"function renderRecents(){\n"
"  try {\n"
"    var arr = JSON.parse(localStorage.getItem('trd_recent_places') || '[]');\n"
"    var box = document.getElementById('recentChips');\n"
"    box.innerHTML = '';\n"
"    arr.forEach(function(it){\n"
"      var s = document.createElement('span');\n"
"      s.className = 'chip';\n"
"      s.innerText = '🕘 ' + it.l;\n"
"      s.onclick = function(){ document.getElementById('mapInput').value = it.q; sendMap(1); };\n"
"      box.appendChild(s);\n"
"    });\n"
"  } catch(e){}\n"
"}\n"
"function sendCmd(action, value, autoStart, mode, cb){\n"
"  var xhr = new XMLHttpRequest();\n"
"  var url = '/api/cmd?action=' + encodeURIComponent(action) + '&value=' + encodeURIComponent(value || '') + '&auto=' + (autoStart ? '1' : '0') + '&mode=' + encodeURIComponent(mode || '') + '&t=' + Date.now();\n"
"  xhr.open('GET', url, true);\n"
"  xhr.onload = function(){ if(cb) cb(xhr.status === 200); };\n"
"  xhr.onerror = function(){ if(cb) cb(false); };\n"
"  xhr.send();\n"
"}\n"
"function sendMap(autoStart, mode){\n"
"  var v = (document.getElementById('mapInput').value || '').trim();\n"
"  if(!v){ showToast('⚠️ กรุณาวางลิงก์ Google Maps หรือพิมพ์ชื่อสถานที่ก่อนครับ'); return; }\n"
"  saveRecent(v);\n"
"  showToast('🚀 ส่งเข้าจอ CarDash แล้ว! ปิดจอมือถือได้เลยครับ');\n"
"  sendCmd('nav', v, autoStart, mode || 'carplay', function(ok){\n"
"    if(ok) showToast('✅ เส้นทาง Apple CarPlay ขึ้นจอรถเรียบร้อย! ปิดมือถือได้เลย');\n"
"  });\n"
"}\n"
"function quickDest(q){\n"
"  document.getElementById('mapInput').value = q;\n"
"  sendMap(1, 'carplay');\n"
"}\n"
"var savedPlaces = {home:'', work:''};\n"
"try { var spLoc = JSON.parse(localStorage.getItem('trd_saved_places_v1') || '{}'); if(spLoc && typeof spLoc === 'object'){ savedPlaces.home = spLoc.home || ''; savedPlaces.work = spLoc.work || ''; } } catch(e){}\n"
"function updateSavedPinUI(){\n"
"  var h = document.getElementById('pinHomeChip');\n"
"  var w = document.getElementById('pinWorkChip');\n"
"  if(h) h.innerText = savedPlaces.home ? '🏠 กลับบ้าน ✓' : '🏠 กลับบ้าน (แตะตั้ง)';\n"
"  if(w) w.innerText = savedPlaces.work ? '🏢 ไปที่ทำงาน ✓' : '🏢 ไปที่ทำงาน (แตะตั้ง)';\n"
"}\n"
"function savePlaceSlot(slot, val, cb){\n"
"  savedPlaces[slot] = val || '';\n"
"  try { localStorage.setItem('trd_saved_places_v1', JSON.stringify(savedPlaces)); } catch(e){}\n"
"  updateSavedPinUI();\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/places?op=set&slot=' + encodeURIComponent(slot) + '&val=' + encodeURIComponent(val || '') + '&t=' + Date.now(), true);\n"
"  x.onload = function(){ if(cb) cb(true); };\n"
"  x.onerror = function(){ if(cb) cb(false); };\n"
"  x.send();\n"
"}\n"
"function goSavedPlace(slot, label){\n"
"  var cur = (savedPlaces[slot] || '').trim();\n"
"  if(cur){\n"
"    document.getElementById('mapInput').value = cur;\n"
"    sendMap(1, 'carplay');\n"
"    return;\n"
"  }\n"
"  var typed = (document.getElementById('mapInput').value || '').trim();\n"
"  var nv = prompt('📌 ตั้งหมุด ' + label + ' ครั้งแรก (วางลิงก์ Google Maps หรือพิมพ์ชื่อสถานที่):', typed);\n"
"  if(nv !== null && nv.trim().length > 0){\n"
"    var clean = nv.trim();\n"
"    savePlaceSlot(slot, clean);\n"
"    document.getElementById('mapInput').value = clean;\n"
"    sendMap(1, 'carplay');\n"
"  }\n"
"}\n"
"function configSavedPlaces(){\n"
"  var nh = prompt('🏠 ลิงก์ Google Maps หรือชื่อพิกัด \"บ้าน\" (เว้นว่างหากต้องการลบหมุด):', savedPlaces.home || '');\n"
"  if(nh !== null) savePlaceSlot('home', nh.trim());\n"
"  var nw = prompt('🏢 ลิงก์ Google Maps หรือชื่อพิกัด \"ที่ทำงาน\" (เว้นว่างหากต้องการลบหมุด):', savedPlaces.work || '');\n"
"  if(nw !== null) savePlaceSlot('work', nw.trim());\n"
"  if(nh !== null || nw !== null) showToast('✅ บันทึกหมุดด่วน บ้าน / ที่ทำงาน ลงกล่องรถเรียบร้อยครับ!');\n"
"}\n"
"updateSavedPinUI();\n"
"function pasteAndSendMap(mode){\n"
"  if(navigator.clipboard && navigator.clipboard.readText){\n"
"    navigator.clipboard.readText().then(function(txt){\n"
"      if(txt && txt.trim().length > 0){\n"
"        document.getElementById('mapInput').value = txt.trim();\n"
"        sendMap(1, mode || 'carplay');\n"
"      } else {\n"
"        document.getElementById('mapInput').focus();\n"
"        showToast('📋 แตะค้างที่ช่องด้านบนแล้วกด วาง (Paste) ได้เลยครับ');\n"
"      }\n"
"    }).catch(function(){\n"
"      var v = (document.getElementById('mapInput').value || '').trim();\n"
"      if(v.length > 0){ sendMap(1, mode || 'carplay'); return; }\n"
"      document.getElementById('mapInput').focus();\n"
"      showToast('📋 แตะค้างในช่องข้อความเพื่อวางลิงก์ Google Maps แล้วกดนำทางครับ');\n"
"    });\n"
"  } else {\n"
"    var v = (document.getElementById('mapInput').value || '').trim();\n"
"    if(v.length > 0){ sendMap(1, mode || 'carplay'); return; }\n"
"    document.getElementById('mapInput').focus();\n"
"    showToast('📋 แตะค้างในช่องข้อความเพื่อวางลิงก์ Google Maps แล้วกดนำทางครับ');\n"
"  }\n"
"}\n"
"var songQueue = [];\n"
"var activeQueueIdx = -1;\n"
"var lastSyncedRev = -1;\n"
"var importedLocalOnce = false;\n"
"try { songQueue = JSON.parse(localStorage.getItem('trd_song_queue_v1') || '[]'); } catch(e){ songQueue = []; }\n"
"function pushQueueOp(qs){\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/queue?' + qs + '&t=' + Date.now(), true);\n"
"  x.onload = function(){\n"
"    if(x.status === 200){\n"
"      try {\n"
"        var r = JSON.parse(x.responseText);\n"
"        if(r && Array.isArray(r.queue)){ songQueue = r.queue; activeQueueIdx = (typeof r.queueIdx === 'number') ? r.queueIdx : -1; lastSyncedRev = r.queueRev || 0; try { localStorage.setItem('trd_song_queue_v1', JSON.stringify(songQueue)); } catch(e){} renderSongQueue(); }\n"
"      } catch(e){}\n"
"    }\n"
"  };\n"
"  x.send();\n"
"}\n"
"function saveSongQueue(){ try { localStorage.setItem('trd_song_queue_v1', JSON.stringify(songQueue)); } catch(e){} renderSongQueue(); }\n"
"function renderSongQueue(){\n"
"  var box = document.getElementById('queueListBox');\n"
"  var cnt = document.getElementById('queueCountTxt');\n"
"  var prow = document.getElementById('queuePlayRow');\n"
"  cnt.innerText = '📋 คิวเพลงเล่นต่อเนื่อง (' + songQueue.length + ' เพลง)';\n"
"  if(!songQueue.length){\n"
"    box.innerHTML = '<div class=\"hint\" style=\"margin:2px 0 4px;\">กด 🔍 ค้นหา แล้วแตะ <b>+คิว</b> เรียงเพลง 1, 2, 3, 4 เพื่อเล่นต่อเนื่องโดยไม่ต้องค้นหาซ้ำครับ</div>';\n"
"    prow.style.display = 'none';\n"
"    return;\n"
"  }\n"
"  prow.style.display = '-webkit-flex'; prow.style.display = 'flex';\n"
"  box.innerHTML = '';\n"
"  songQueue.forEach(function(it, idx){\n"
"    var row = document.createElement('div');\n"
"    row.className = 'q-item' + (idx === activeQueueIdx ? ' playing' : '');\n"
"    var num = document.createElement('span');\n"
"    num.className = 'q-num';\n"
"    num.innerText = (idx === activeQueueIdx ? '▶' : (idx + 1) + '.');\n"
"    var nm = document.createElement('div');\n"
"    nm.className = 'q-name';\n"
"    nm.innerText = it.title;\n"
"    nm.onclick = function(){ playFullQueue(lastQueueMode || 'yt', idx); };\n"
"    var ytB = document.createElement('button');\n"
"    ytB.className = 'q-mini yt';\n"
"    ytB.innerText = '📺';\n"
"    ytB.onclick = function(){ playFullQueue('yt', idx); };\n"
"    var del = document.createElement('button');\n"
"    del.className = 'q-del';\n"
"    del.innerText = '✕';\n"
"    del.onclick = function(){ songQueue.splice(idx, 1); saveSongQueue(); pushQueueOp('op=del&idx=' + idx); };\n"
"    row.appendChild(num); row.appendChild(nm); row.appendChild(ytB); row.appendChild(del);\n"
"    box.appendChild(row);\n"
"  });\n"
"}\n"
"var lastQueueMode = 'yt';\n"
"function addTrackObjToQueue(id, title){\n"
"  if(songQueue.length >= 25){ showMediaToast('⚠️ คิวเต็ม 25 เพลงแล้วครับ'); return; }\n"
"  songQueue.push({id: id || '', title: title});\n"
"  saveSongQueue();\n"
"  pushQueueOp('op=add&id=' + encodeURIComponent(id || '') + '&title=' + encodeURIComponent(title || ''));\n"
"  showMediaToast('➕ เพิ่มลำดับที่ ' + songQueue.length + ': ' + title);\n"
"}\n"
"var sugTimer = null;\n"
"function onSongTyping(){\n"
"  if(sugTimer) clearTimeout(sugTimer);\n"
"  var v = (document.getElementById('songInput').value || '').trim();\n"
"  var sbox = document.getElementById('ytSuggestChips');\n"
"  if(v.length < 2 || v.indexOf('http') === 0){ sbox.style.display = 'none'; return; }\n"
"  sugTimer = setTimeout(function(){\n"
"    var x = new XMLHttpRequest();\n"
"    x.open('GET', '/api/ytsuggest?q=' + encodeURIComponent(v) + '&t=' + Date.now(), true);\n"
"    x.onload = function(){\n"
"      if(x.status === 200){\n"
"        try {\n"
"          var arr = JSON.parse(x.responseText);\n"
"          if(!arr || !arr.length){ sbox.style.display = 'none'; return; }\n"
"          sbox.innerHTML = '';\n"
"          arr.slice(0, 6).forEach(function(w){\n"
"            var c = document.createElement('span'); c.className = 'chip'; c.innerText = '✨ ' + w;\n"
"            c.onclick = function(){ document.getElementById('songInput').value = w; sbox.style.display = 'none'; searchYTList(); };\n"
"            sbox.appendChild(c);\n"
"          });\n"
"          sbox.style.display = '-webkit-flex'; sbox.style.display = 'flex';\n"
"        } catch(e){}\n"
"      }\n"
"    };\n"
"    x.send();\n"
"  }, 220);\n"
"}\n"
"function addInputToQueue(){\n"
"  var s = (document.getElementById('songInput').value || '').trim();\n"
"  if(!s){ showMediaToast('⚠️ พิมพ์ชื่อเพลงก่อนกด +เพิ่มคิว ครับ'); document.getElementById('songInput').focus(); return; }\n"
"  document.getElementById('songInput').value = '';\n"
"  document.getElementById('ytSuggestChips').style.display = 'none';\n"
"  showMediaToast('🔍 กำลังเทียบชื่อเพลงที่ถูกต้องเข้าคิว...');\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/ytsearch?q=' + encodeURIComponent(s) + '&t=' + Date.now(), true);\n"
"  x.onload = function(){\n"
"    try {\n"
"      var arr = JSON.parse(x.responseText);\n"
"      if(arr && arr.length > 0){ addTrackObjToQueue(arr[0].id, arr[0].title); return; }\n"
"    } catch(e){}\n"
"    addTrackObjToQueue('', s);\n"
"  };\n"
"  x.onerror = function(){ addTrackObjToQueue('', s); };\n"
"  x.send();\n"
"}\n"
"function clearSongQueue(){\n"
"  songQueue = []; activeQueueIdx = -1; saveSongQueue();\n"
"  pushQueueOp('op=clear');\n"
"  showMediaToast('🗑️ ล้างคิวเพลงเรียบร้อยครับ');\n"
"}\n"
"function playFullQueue(target, startIdx){\n"
"  if(!songQueue.length) return;\n"
"  lastQueueMode = target;\n"
"  var idx = startIdx || 0;\n"
"  activeQueueIdx = idx;\n"
"  renderSongQueue();\n"
"  pushQueueOp('op=setidx&idx=' + idx);\n"
"  if(target === 'yt'){\n"
"    sendCmd('youtube_queue', 'shared', 1, String(idx));\n"
"    showMediaToast('📺 เริ่มเล่นคิว YouTube เพลงที่ ' + (idx + 1) + '/' + songQueue.length + ' ต่อเนื่องครับ!');\n"
"  } else {\n"
"    sendCmd('music_queue', 'shared', 1, String(idx));\n"
"    showMediaToast('🎵 เริ่มเล่นคิวแอปเพลง ' + (idx + 1) + '/' + songQueue.length + ' ต่อเนื่องครับ!');\n"
"  }\n"
"}\n"
"function searchYTList(){\n"
"  var s = (document.getElementById('songInput').value || '').trim();\n"
"  if(!s){ showMediaToast('⚠️ พิมพ์ชื่อเพลงหรือศิลปินที่ต้องการค้นหาก่อนครับ'); document.getElementById('songInput').focus(); return; }\n"
"  var box = document.getElementById('ytResultsBox');\n"
"  box.style.display = 'block';\n"
"  box.innerHTML = '<div class=\"sr-row\"><div class=\"sr-txt\">🔍 กำลังค้นหา \"' + s + '\"...</div></div>';\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/ytsearch?q=' + encodeURIComponent(s) + '&t=' + Date.now(), true);\n"
"  x.onload = function(){\n"
"    if(x.status === 200){\n"
"      try {\n"
"        var arr = JSON.parse(x.responseText);\n"
"        if(!arr || !arr.length){ box.innerHTML = '<div class=\"sr-row\"><div class=\"sr-txt\">ไม่พบรายการ ลองพิมพ์คำอื่นครับ</div></div>'; return; }\n"
"        box.innerHTML = '';\n"
"        arr.forEach(function(it){\n"
"          var r = document.createElement('div'); r.className = 'sr-row';\n"
"          var tx = document.createElement('div'); tx.className = 'sr-txt';\n"
"          tx.innerText = it.title;\n"
"          if(it.sub){ var sb = document.createElement('div'); sb.className = 'sr-sub'; sb.innerText = it.sub; tx.appendChild(sb); }\n"
"          var bAdd = document.createElement('button'); bAdd.className = 'q-mini'; bAdd.innerText = '➕ คิว';\n"
"          bAdd.onclick = function(){ addTrackObjToQueue(it.id, it.title); };\n"
"          var bYT = document.createElement('button'); bYT.className = 'q-mini yt'; bYT.innerText = '📺 เล่น';\n"
"          bYT.onclick = function(){ sendCmd('youtube_search', it.id, 1); showMediaToast('📺 เล่นบน YouTube: ' + it.title); box.style.display = 'none'; };\n"
"          r.appendChild(tx); r.appendChild(bAdd); r.appendChild(bYT);\n"
"          box.appendChild(r);\n"
"        });\n"
"      } catch(e){ box.innerHTML = '<div class=\"sr-row\"><div class=\"sr-txt\">เกิดข้อผิดพลาดในการอ่านผลลัพธ์</div></div>'; }\n"
"    }\n"
"  };\n"
"  x.onerror = function(){ box.innerHTML = '<div class=\"sr-row\"><div class=\"sr-txt\">เชื่อมต่อค้นหาไม่สำเร็จ</div></div>'; };\n"
"  x.send();\n"
"}\n"
"function showMediaToast(msg){\n"
"  var t = document.getElementById('mediaToast');\n"
"  if(!t){ showToast(msg); return; }\n"
"  t.innerText = msg; t.style.display = 'block';\n"
"  setTimeout(function(){ t.style.display = 'none'; }, 4200);\n"
"}\n"
"function sendSongSearch(){\n"
"  var s = (document.getElementById('songInput').value || '').trim();\n"
"  if(!s){ if(songQueue.length > 0){ playFullQueue('music', 0); return; } showMediaToast('⚠️ พิมพ์ชื่อเพลงหรือเลือกเข้าคิวก่อนครับ'); document.getElementById('songInput').focus(); return; }\n"
"  sendCmd('music_search', s, 1);\n"
"  showMediaToast('🎵 ส่งไปเล่นเพลงบน audioNINJA แล้ว: ' + s);\n"
"  document.getElementById('songInput').value = '';\n"
"}\n"
"function setYTAudioLang(lang, label){\n"
"  ['orig','th','en'].forEach(function(k){\n"
"    var el = document.getElementById('ytLang_' + k);\n"
"    if(!el) return;\n"
"    if(k === lang){ el.style.borderColor = '#00e5ff'; el.style.color = '#fff'; el.style.background = 'rgba(0,180,255,0.28)'; }\n"
"    else { el.style.borderColor = 'rgba(255,255,255,0.18)'; el.style.color = '#d8ecff'; el.style.background = 'rgba(255,255,255,0.07)'; }\n"
"  });\n"
"  sendCmd('yt_lang', lang, 1);\n"
"  showMediaToast('🗣️ ตั้งแทร็กเสียง YouTube เป็น ' + label + ' แล้วครับ (สลับอัตโนมัติในคลิปที่มีหลายภาษา)');\n"
"}\n"
"function sendYouTubeSearch(){\n"
"  var s = (document.getElementById('songInput').value || '').trim();\n"
"  if(!s){ if(songQueue.length > 0){ playFullQueue('yt', 0); return; } sendCmd('screen','youtube'); showMediaToast('📺 เปิดหน้าแอป YouTube บนไอแพดแล้วครับ'); return; }\n"
"  sendCmd('youtube_search', s, 1);\n"
"  showMediaToast('📺 กำลังเปิดวิดีโอ YouTube บนไอแพด: ' + s);\n"
"  document.getElementById('songInput').value = '';\n"
"}\n"
"renderSongQueue();\n"
"var deckSyncData = { favorites:[], offline:[], queue:[], recent:[], queueIndex:0 };\n"
"var deckSyncTab = 'fav';\n"
"function fmtSec(s){ s = Math.round(Number(s)||0); if(s<=0) return ''; var m = Math.floor(s/60), r = s%60; return m + ':' + (r<10?'0':'') + r; }\n"
"function setDeckTab(t){\n"
"  deckSyncTab = t;\n"
"  ['fav','offline','queue','recent'].forEach(function(k){\n"
"    var el = document.getElementById('deckTab_' + k);\n"
"    if(!el) return;\n"
"    if(k === t){ el.style.borderColor = (k==='fav'?'#ff5577':(k==='offline'?'#22ee88':'#00e5ff')); el.style.color='#fff'; el.style.background = (k==='fav'?'rgba(255,60,100,0.28)':(k==='offline'?'rgba(20,210,110,0.26)':'rgba(0,180,255,0.26)')); }\n"
"    else { el.style.borderColor='rgba(255,255,255,0.18)'; el.style.color='#d8ecff'; el.style.background='rgba(255,255,255,0.07)'; }\n"
"  });\n"
"  renderDeckSync();\n"
"}\n"
"function loadDeckSync(){\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/deck?t=' + Date.now(), true);\n"
"  x.onload = function(){\n"
"    if(x.status === 200){\n"
"      try { deckSyncData = JSON.parse(x.responseText) || deckSyncData; renderDeckSync(); } catch(e){}\n"
"    }\n"
"  };\n"
"  x.send();\n"
"}\n"
"function jumpDeckIdx(idx, title){\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/deck?op=jump&idx=' + idx + '&t=' + Date.now(), true);\n"
"  x.onload = function(){ showMediaToast('🎵 ข้ามไปเล่นเพลงที่ ' + (idx+1) + ': ' + title); setTimeout(loadDeckSync, 1200); };\n"
"  x.send();\n"
"}\n"
"function playDeckTrack(title, artist){\n"
"  var bad = (!artist || artist==='NOW PLAYING' || artist==='audioNINJA' || artist==='YouTube / audioNINJA');\n"
"  var q = bad ? title : (title + ' ' + artist);\n"
"  sendCmd('music_search', q, 1);\n"
"  showMediaToast('❤️ กำลังเปิดบน iPad: ' + title);\n"
"}\n"
"function toggleRemoteFav(title, artist, vid, dur, el){\n"
"  if(!title || title==='Choose your music'){ showMediaToast('⚠️ ยังไม่มีเพลงที่กำลังเล่นครับ'); return; }\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/deck?op=toggle_fav&title=' + encodeURIComponent(title) + '&artist=' + encodeURIComponent(artist||'') + '&vid=' + encodeURIComponent(vid||'') + '&dur=' + encodeURIComponent(dur||0) + '&t=' + Date.now(), true);\n"
"  x.onload = function(){\n"
"    try {\n"
"      var r = JSON.parse(x.responseText);\n"
"      if(r && r.fav){ if(el) el.textContent = '❤️'; showMediaToast('❤️ บันทึกเพลงโปรดแล้ว: ' + title); }\n"
"      else { if(el) el.textContent = '♡'; showMediaToast('💔 ลบออกจากเพลงโปรดแล้ว: ' + title); }\n"
"      setTimeout(loadDeckSync, 400);\n"
"    } catch(e){}\n"
"  };\n"
"  x.send();\n"
"}\n"
"function favCurrentPlaying(){\n"
"  var el = document.getElementById('remoteSongTxt');\n"
"  var raw = el ? (el.textContent || '').replace(/^🎵\\s*/, '').trim() : '';\n"
"  var parts = raw.split(' • ');\n"
"  var tt = (parts[0] || '').trim();\n"
"  var ar = (parts[1] || '').trim();\n"
"  toggleRemoteFav(tt, ar, '', 0, null);\n"
"}\n"
"function downloadOfflineTrack(vid, title, artist, el){\n"
"  if(!vid){ showMediaToast('⚠️ เพลงนี้ไม่มีรหัส videoId สำหรับโหลดออฟไลน์ครับ'); return; }\n"
"  if(el){ el.textContent = '⏳'; }\n"
"  var x = new XMLHttpRequest();\n"
"  x.open('GET', '/api/offline_dl?vid=' + encodeURIComponent(vid) + '&title=' + encodeURIComponent(title||'') + '&artist=' + encodeURIComponent(artist||'') + '&t=' + Date.now(), true);\n"
"  x.onload = function(){\n"
"    try {\n"
"      var r = JSON.parse(x.responseText);\n"
"      if(r && r.status === 'exists'){ if(el) el.textContent = '✅'; showMediaToast('✅ มีไฟล์ออฟไลน์ในเครื่องแล้ว: ' + title); }\n"
"      else if(r && r.ok){ if(el) el.textContent = '⬇️'; showMediaToast('⬇️ กำลังโหลดลงเครื่อง iPad: ' + title); }\n"
"      else { if(el) el.textContent = '⬇️'; showMediaToast('⚠️ โหลดไม่สำเร็จ: ' + (r&&r.err?r.err:'')); }\n"
"    } catch(e){ if(el) el.textContent = '⬇️'; }\n"
"  };\n"
"  x.send();\n"
"}\n"
"function renderDeckSync(){\n"
"  var box = document.getElementById('deckSyncList');\n"
"  if(!box) return;\n"
"  var arr = (deckSyncTab==='fav') ? (deckSyncData.favorites||[]) : ((deckSyncTab==='offline') ? (deckSyncData.offline||[]) : ((deckSyncTab==='queue') ? (deckSyncData.queue||[]) : (deckSyncData.recent||[])));\n"
"  if(!arr.length){\n"
"    box.innerHTML = '<div class=\"hint\">' + (deckSyncTab==='fav'?'ยังไม่มีเพลงโปรด (กด ♡ SAVE บนหน้าจอ iPad ได้เลยครับ)':(deckSyncTab==='offline'?'ยังไม่มีเพลงออฟไลน์ (กดปุ่ม ⬇️ ข้างเพลงเพื่อโหลดลงเครื่องครับ)':(deckSyncTab==='queue'?'ยังไม่มีคิวเพลงบน iPad':'ยังไม่มีประวัติเพลงที่เพิ่งฟัง'))) + '</div>';\n"
"    return;\n"
"  }\n"
"  box.innerHTML = '';\n"
"  arr.slice(0, 60).forEach(function(it, i){\n"
"    var isCur = (deckSyncTab==='queue' && i === deckSyncData.queueIndex);\n"
"    var row = document.createElement('div');\n"
"    row.style.cssText = 'display:flex;align-items:center;justify-content:space-between;padding:8px 10px;margin-bottom:5px;border-radius:10px;cursor:pointer;background:' + (isCur?'rgba(0,229,255,0.16)':'rgba(255,255,255,0.05)') + ';border:1px solid ' + (isCur?'rgba(0,229,255,0.55)':'rgba(255,255,255,0.09)') + ';';\n"
"    var left = document.createElement('div');\n"
"    left.style.cssText = 'flex:1;min-width:0;padding-right:8px;';\n"
"    var tt = document.createElement('div');\n"
"    tt.style.cssText = 'font-size:13px;font-weight:700;color:' + (isCur?'#00e5ff':'#fff') + ';white-space:nowrap;overflow:hidden;text-overflow:ellipsis;';\n"
"    tt.textContent = (isCur ? '▶ ' : ((i+1) + '. ')) + (it.title || 'Unknown');\n"
"    var ar = document.createElement('div');\n"
"    ar.style.cssText = 'font-size:11px;color:#9db4cc;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;';\n"
"    var ds = fmtSec(it.duration);\n"
"    ar.textContent = (it.artist || 'audioNINJA') + (ds ? (' • ' + ds) : '');\n"
"    left.appendChild(tt); left.appendChild(ar);\n"
"    var acts = document.createElement('div');\n"
"    acts.style.cssText = 'display:flex;align-items:center;gap:6px;flex-shrink:0;';\n"
"    var isFavItem = (deckSyncData.favorites||[]).some(function(f){ return f && f.title === it.title; });\n"
"    var favBtn = document.createElement('span');\n"
"    favBtn.style.cssText = 'font-size:12px;font-weight:800;padding:5px 7px;border-radius:8px;background:' + (isFavItem?'rgba(255,50,90,0.28)':'rgba(255,255,255,0.08)') + ';border:1px solid ' + (isFavItem?'rgba(255,80,120,0.65)':'rgba(255,255,255,0.18)') + ';color:' + (isFavItem?'#ff6b8b':'#ccc') + ';flex-shrink:0;';\n"
"    favBtn.textContent = isFavItem ? '❤️' : '♡';\n"
"    favBtn.onclick = function(ev){ ev.stopPropagation(); toggleRemoteFav(it.title || '', it.artist || '', it.videoId || '', it.duration || 0, favBtn); };\n"
"    acts.appendChild(favBtn);\n"
"    if(it.videoId){\n"
"      var dlBtn = document.createElement('span');\n"
"      dlBtn.style.cssText = 'font-size:11px;font-weight:800;padding:5px 8px;border-radius:8px;background:rgba(0,180,255,0.18);border:1px solid rgba(0,210,255,0.45);color:#7fe8ff;flex-shrink:0;';\n"
"      dlBtn.textContent = '⬇️';\n"
"      dlBtn.onclick = function(ev){ ev.stopPropagation(); downloadOfflineTrack(it.videoId, it.title || '', it.artist || '', dlBtn); };\n"
"      acts.appendChild(dlBtn);\n"
"    }\n"
"    var btn = document.createElement('span');\n"
"    btn.style.cssText = 'font-size:11px;font-weight:800;padding:5px 9px;border-radius:8px;background:rgba(0,210,120,0.22);border:1px solid rgba(0,230,130,0.55);color:#fff;flex-shrink:0;';\n"
"    btn.textContent = '▶ เล่น';\n"
"    acts.appendChild(btn);\n"
"    row.onclick = function(){\n"
"      if(deckSyncTab === 'queue') jumpDeckIdx(i, it.title || '');\n"
"      else if(deckSyncTab === 'offline'){\n"
"        var x = new XMLHttpRequest();\n"
"        x.open('GET', '/api/deck?op=play_offline&idx=' + i + '&t=' + Date.now(), true);\n"
"        x.onload = function(){ showMediaToast('💾 เล่นเพลงออฟไลน์บน iPad: ' + (it.title||'')); };\n"
"        x.send();\n"
"      }\n"
"      else if(deckSyncTab === 'fav'){\n"
"        var x = new XMLHttpRequest();\n"
"        x.open('GET', '/api/deck?op=play_fav&idx=' + i + '&t=' + Date.now(), true);\n"
"        x.onload = function(){ showMediaToast('❤️ เล่นคิวเพลงโปรดต่อเนื่อง: ' + (it.title||'')); setTimeout(loadDeckSync, 1500); };\n"
"        x.send();\n"
"      }\n"
"      else playDeckTrack(it.title || '', it.artist || '');\n"
"    };\n"
"    row.appendChild(left); row.appendChild(acts);\n"
"    box.appendChild(row);\n"
"  });\n"
"}\n"
"setTimeout(loadDeckSync, 500);\n"
"function togglePhoneGPS(){\n"
"  var btn = document.getElementById('gpsBoostBtn');\n"
"  if(gpsWatchId !== null){\n"
"    navigator.geolocation.clearWatch(gpsWatchId);\n"
"    gpsWatchId = null;\n"
"    btn.className = 'rbtn';\n"
"    btn.innerText = '🛰️ ส่ง GPS มือถือช่วยนำทาง: OFF';\n"
"    return;\n"
"  }\n"
"  if(!navigator.geolocation){\n"
"    showToast('⚠️ เบราว์เซอร์นี้ต้องเปิดผ่าน HTTPS หรืออนุญาต Location ก่อนครับ');\n"
"    return;\n"
"  }\n"
"  btn.className = 'rbtn gps-on';\n"
"  btn.innerText = '🛰️ กำลังซิงก์ GPS มือถือเข้าจอรถ...';\n"
"  gpsWatchId = navigator.geolocation.watchPosition(function(pos){\n"
"    var now = Date.now();\n"
"    if(now - lastGpsSent < 1100) return;\n"
"    lastGpsSent = now;\n"
"    var c = pos.coords;\n"
"    var u = '/api/gps?lat=' + c.latitude + '&lon=' + c.longitude + '&spd=' + (c.speed || 0) + '&crs=' + (c.heading || -1) + '&acc=' + (c.accuracy || 10) + '&t=' + now;\n"
"    var x = new XMLHttpRequest(); x.open('GET', u, true); x.send();\n"
"    btn.innerText = '🛰️ GPS มือถือซิงก์สด (±' + Math.round(c.accuracy || 5) + 'm)';\n"
"  }, function(){\n"
"    gpsWatchId = null;\n"
"    btn.className = 'rbtn';\n"
"    btn.innerText = '🛰️ ส่ง GPS มือถือช่วยนำทาง: OFF';\n"
"    showToast('⚠️ ไม่สามารถอ่าน GPS จากเบราว์เซอร์ได้ (แต่ส่งลิงก์หมุด Google Maps ได้ 100% ครับ)');\n"
"  }, {enableHighAccuracy:true, maximumAge:1500, timeout:6000});\n"
"}\n"
"renderRecents();\n"
"var pollBusy = false;\n"
"function poll(){\n"
"  if(pollBusy) return;\n"
"  pollBusy = true;\n"
"  var xhr = new XMLHttpRequest();\n"
"  xhr.open('GET', '/api/hud?t=' + Date.now(), true);\n"
"  xhr.timeout = 1400;\n"
"  xhr.onloadend = function(){ pollBusy = false; };\n"
"  xhr.onload = function(){\n"
"    if(xhr.status === 200){\n"
"      try {\n"
"        var d = JSON.parse(xhr.responseText);\n"
"        var badge = document.getElementById('carConnBadge');\n"
"        badge.className = 'live-pill'; badge.innerText = '● เชื่อมต่อรถสด';\n"
"        document.getElementById('connDot').style.background = '#22ff88';\n"
"        var spd = Math.max(0, Math.round(Number(d.speed || 0)));\n"
"        var gear = d.gear || 'P';\n"
"        var soc = Math.max(0, Math.min(100, Math.round(Number(d.soc || 0))));\n"
"        var ipPct = Number(d.ipadPct || 0);\n"
"        var ipV = d.ipadV || '--';\n"
"        var ipC = d.ipadC || '--';\n"
"        var ipSt = d.ipadState || '--';\n"
"        document.getElementById('clockMini').innerText = d.clock || '--:--';\n"
"        document.getElementById('clockTxt').innerText = d.clock || '--:--';\n"
"        document.getElementById('gearMini').innerText = 'GEAR ' + gear + (ipPct > 0 ? (' • 🔋 iPad ' + ipPct + '%') : '');\n"
"        var ipRem = document.getElementById('ipadPwrRemote');\n"
"        if(ipRem) ipRem.innerText = '🔋 จอ iPad: แบต ' + (ipPct > 0 ? ipPct : '--') + '% • แรงดัน ' + ipV + 'V • แบตอุ่น ' + ipC + '°C (' + ipSt + ')';\n"
"        var ipBig = document.getElementById('ipadBigTxt');\n"
"        if(ipBig) ipBig.innerText = (ipPct > 0 ? ipPct : '--') + '% • ' + ipV + ' V (' + ipSt + ')';\n"
"        var ipSub = document.getElementById('ipadSubTxt');\n"
"        if(ipSub) ipSub.innerText = 'อุณหภูมิแบต iPad ' + ipC + '°C • แบตรถ 12V ' + (d.aux12v || '--') + 'V';\n"
"        var ipHint = document.getElementById('ipHintBanner');\n"
"        if(ipHint && d.lanIp) ipHint.innerHTML = '🌐 เข้าผ่าน <b>http://' + d.lanIp + '</b> หรือ <b>http://cardash.local</b> ได้ทันที! (ใช้ http ไม่มี s)';\n"
"        document.getElementById('tSpd').innerText = spd + ' km/h';\n"
"        document.getElementById('tMode').innerText = d.hybridMode || 'EV READY';\n"
"        document.getElementById('tSoc').innerText = soc + '%';\n"
"        document.getElementById('tHvT').innerText = 'HV ' + (d.hvC || '--') + '°C • พัดลม ' + (d.fan || 'AUTO');\n"
"        document.getElementById('tEct').innerText = (d.ect || '--') + '°C';\n"
"        document.getElementById('tInv').innerText = 'INV ' + (d.invC || '--') + '°C • 12V ' + (d.aux12v || '--') + 'V';\n"
"        document.getElementById('tFuel').innerText = (d.fuelL || '--') + ' L (~' + (d.rangeKm || '--') + ' กม.)';\n"
"        document.getElementById('tCost').innerText = '฿' + (d.fuelCost || '0.0') + ' • ' + (d.kmPerL || '--') + ' km/L';\n"
"        var obdP = document.getElementById('obdLivePill');\n"
"        if(obdP){ obdP.className = 'live-pill' + (d.obdOk ? '' : ' off'); obdP.innerText = d.obdOk ? '● OBD2 เชื่อมต่อสด' : '○ รอบิดสวิตช์รถ'; }\n"
"        document.getElementById('hvPackTxt').innerText = (Number(d.hvPackV || 0) > 10 ? d.hvPackV : '--') + ' V';\n"
"        document.getElementById('hvAmpTxt').innerText = (d.hvPackA || '+0.0') + ' A • SOC ' + soc + '%';\n"
"        var dv = Number(d.hvDeltaV || 0);\n"
"        document.getElementById('hvDeltaTxt').innerText = (Array.isArray(d.hvBlocks) && d.hvBlocks.length >= 14 && Number(d.hvBlocks[0]) > 1) ? (dv.toFixed(2) + ' V') : '-- V';\n"
"        document.getElementById('hvGradeTxt').innerText = (Array.isArray(d.hvBlocks) && d.hvBlocks.length >= 14 && Number(d.hvBlocks[0]) > 1) ? (dv <= 0.15 ? '✅ สมดุลดีเยี่ยม' : (dv <= 0.30 ? '👍 ปกติดี' : '⚠️ ควรตรวจเช็กเซลล์')) : 'รออ่านค่า 14 บล็อกตอนติดเครื่อง';\n"
"        document.getElementById('hvTempBig').innerText = (d.hvC || '--') + ' °C';\n"
"        document.getElementById('hvInletTxt').innerText = 'ลมเข้า ' + (d.hvInC || '--') + '°C • พัดลม ' + (d.fan || 'AUTO');\n"
"        document.getElementById('auxBigTxt').innerText = (d.aux12v || '--') + ' V';\n"
"        document.getElementById('ectInvTxt').innerText = 'เครื่อง ' + (d.ect || '--') + '°C • INV ' + (d.invC || '--') + '°C';\n"
"        render14Blocks(d.hvBlocks);\n"
"        var dtcBox = document.getElementById('dtcResultBox');\n"
"        if(dtcBox){\n"
"          if(d.dtcBusy) dtcBox.innerText = '🔍 กำลังสแกนโค้ดไฟโชว์ Prius ทุกกล่อง...';\n"
"          else if(Array.isArray(d.dtcList) && d.dtcList.length > 0) dtcBox.innerText = '🚨 พบโค้ดแจ้งเตือน (' + d.dtcList.length + '): ' + d.dtcList.join(' | ');\n"
"          else if(d.dtcTime) dtcBox.innerText = '✅ ไม่พบรหัสไฟโชว์ผิดปกติ (สแกนล่าสุด ' + d.dtcTime + ')';\n"
"        }\n"
"        var songStr = d.song ? ('🎵 ' + d.song) : '🎵 พร้อมเล่นเพลง (audioNINJA / YouTube)';\n"
"        document.getElementById('remoteSongTxt').innerText = songStr;\n"
"        document.getElementById('songTxt').innerText = songStr;\n"
"        if(d.savedPlaces && typeof d.savedPlaces === 'object'){\n"
"          var sh = d.savedPlaces.home || '', sw = d.savedPlaces.work || '';\n"
"          if(!sh && savedPlaces.home) savePlaceSlot('home', savedPlaces.home);\n"
"          if(!sw && savedPlaces.work) savePlaceSlot('work', savedPlaces.work);\n"
"          if(sh !== savedPlaces.home || sw !== savedPlaces.work){\n"
"            if(sh) savedPlaces.home = sh;\n"
"            if(sw) savedPlaces.work = sw;\n"
"            try { localStorage.setItem('trd_saved_places_v1', JSON.stringify(savedPlaces)); } catch(e){}\n"
"            updateSavedPinUI();\n"
"          }\n"
"        }\n"
"        if(Array.isArray(d.queue)){\n"
"          if(!importedLocalOnce && d.queue.length === 0 && songQueue.length > 0){\n"
"            importedLocalOnce = true;\n"
"            songQueue.forEach(function(it){ pushQueueOp('op=add&id=' + encodeURIComponent(it.id || '') + '&title=' + encodeURIComponent(it.title || '')); });\n"
"          } else if(d.queueRev !== lastSyncedRev || d.queueIdx !== activeQueueIdx){\n"
"            importedLocalOnce = true;\n"
"            lastSyncedRev = d.queueRev || 0;\n"
"            songQueue = d.queue;\n"
"            activeQueueIdx = (typeof d.queueIdx === 'number') ? d.queueIdx : -1;\n"
"            try { localStorage.setItem('trd_song_queue_v1', JSON.stringify(songQueue)); } catch(e){}\n"
"            renderSongQueue();\n"
"          }\n"
"        }\n"
"        var sn = document.getElementById('speedNum');\n"
"        sn.innerText = spd;\n"
"        sn.className = 'speed-num' + (spd >= 120 ? ' warn120' : (spd >= 90 ? ' warn90' : ''));\n"
"        document.getElementById('gearBox').innerText = gear;\n"
"        document.getElementById('wifiTxt').innerText = (d.trip || 'TRD LIVE') + (d.weather ? (' • ' + d.weather) : '');\n"
"        document.getElementById('navArrow').innerText = d.navArrow || '↑';\n"
"        document.getElementById('navDist').innerText = d.navDist || 'GPS LIVE';\n"
"        document.getElementById('navSub').innerText = d.navSub || 'AUTO SYNC';\n"
"        document.getElementById('navStreet').innerText = d.navStreet || 'พร้อมนำทาง';\n"
"        document.getElementById('socVal').innerText = soc + '%';\n"
"        document.getElementById('modePill').innerText = '⚡ ' + (d.hybridMode || 'EV');\n"
"        document.getElementById('ectTxt').innerText = (d.ect || '--') + '°C';\n"
"        document.getElementById('auxTxt').innerText = (d.aux12v || '--') + 'V';\n"
"        document.getElementById('fuelCostTxt').innerText = '⛽ ฿' + (d.fuelCost || '0.0') + ' • ' + (d.kmPerL || '--') + ' km/L';\n"
"      } catch(e){}\n"
"    }\n"
"  };\n"
"  xhr.onerror = function(){\n"
"    var badge = document.getElementById('carConnBadge');\n"
"    badge.className = 'live-pill off'; badge.innerText = '○ รอสัญญาณรถ';\n"
"    document.getElementById('connDot').style.background = '#ff3344';\n"
"  };\n"
"  xhr.send();\n"
"}\n"
"setInterval(poll, 650);\n"
"poll();\n"
"</script>\n"
"</body>\n"
"</html>\n";

static BOOL sendAllBytes(int fd, const void *buf, size_t len) {
  const uint8_t *p = (const uint8_t *)buf;
  size_t remaining = len;
  while (remaining > 0) {
    ssize_t sent = send(fd, p, remaining, 0);
    if (sent < 0) {
      if (errno == EINTR) continue;
      if (errno == EAGAIN || errno == EWOULDBLOCK) {
        usleep(5000);
        continue;
      }
      return NO;
    }
    if (sent == 0) return NO;
    p += sent;
    remaining -= (size_t)sent;
  }
  return YES;
}

static NSDictionary *parseQueryParams(NSString *query) {
  NSMutableDictionary *dict = [NSMutableDictionary dictionary];
  if (!query.length) return dict;
  for (NSString *pair in [query componentsSeparatedByString:@"&"]) {
    NSRange eq = [pair rangeOfString:@"="];
    if (eq.location == NSNotFound) continue;
    NSString *k = [pair substringToIndex:eq.location];
    NSString *v = [[pair substringFromIndex:eq.location + 1] stringByReplacingOccurrencesOfString:@"+" withString:@" "];
    v = [v stringByRemovingPercentEncoding] ?: v;
    if (k.length) dict[k] = v ?: @"";
  }
  return dict;
}

static void collectYTVideoRenderers(id node, NSMutableArray *out, NSMutableSet *seen) {
  if (!node || out.count >= 8) return;
  if ([node isKindOfClass:[NSDictionary class]]) {
    NSDictionary *d = (NSDictionary *)node;
    NSDictionary *vr = [d[@"videoRenderer"] isKindOfClass:[NSDictionary class]] ? d[@"videoRenderer"] : nil;
    if (vr) {
      NSString *vid = [vr[@"videoId"] isKindOfClass:[NSString class]] ? vr[@"videoId"] : @"";
      if (vid.length == 11 && ![seen containsObject:vid]) {
        NSString *title = @"";
        NSDictionary *tDict = [vr[@"title"] isKindOfClass:[NSDictionary class]] ? vr[@"title"] : nil;
        if ([tDict[@"simpleText"] isKindOfClass:[NSString class]]) {
          title = tDict[@"simpleText"];
        } else if ([tDict[@"runs"] isKindOfClass:[NSArray class]] && [tDict[@"runs"] count] > 0) {
          NSMutableString *ms = [NSMutableString string];
          for (id r in tDict[@"runs"]) {
            if ([r isKindOfClass:[NSDictionary class]] && [r[@"text"] isKindOfClass:[NSString class]]) [ms appendString:r[@"text"]];
          }
          title = ms;
        }
        NSString *dur = @"";
        NSDictionary *lDict = [vr[@"lengthText"] isKindOfClass:[NSDictionary class]] ? vr[@"lengthText"] : nil;
        if ([lDict[@"simpleText"] isKindOfClass:[NSString class]]) dur = lDict[@"simpleText"];
        NSString *chan = @"";
        NSDictionary *oDict = [vr[@"ownerText"] isKindOfClass:[NSDictionary class]] ? vr[@"ownerText"] : nil;
        if ([oDict[@"runs"] isKindOfClass:[NSArray class]] && [oDict[@"runs"] count] > 0) {
          id r0 = oDict[@"runs"][0];
          if ([r0 isKindOfClass:[NSDictionary class]] && [r0[@"text"] isKindOfClass:[NSString class]]) chan = r0[@"text"];
        }
        if (title.length > 0) {
          [seen addObject:vid];
          NSString *sub = (chan.length && dur.length) ? [NSString stringWithFormat:@"%@ • %@", chan, dur] : (chan.length ? chan : dur);
          [out addObject:@{@"id": vid, @"title": title, @"sub": sub ?: @""}];
        }
      }
      return;
    }
    for (id k in d) {
      collectYTVideoRenderers(d[k], out, seen);
      if (out.count >= 8) return;
    }
  } else if ([node isKindOfClass:[NSArray class]]) {
    for (id it in (NSArray *)node) {
      collectYTVideoRenderers(it, out, seen);
      if (out.count >= 8) return;
    }
  }
}

static NSString *performYTSearchJSON(NSString *q) {
  NSString *clean = [q stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if (!clean.length) return @"[]";
  NSURL *u = [NSURL URLWithString:@"https://www.youtube.com/youtubei/v1/search?prettyPrint=false"];
  NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:5.0];
  req.HTTPMethod = @"POST";
  [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  [req setValue:@"contents.twoColumnSearchResultsRenderer.primaryContents.sectionListRenderer.contents.itemSectionRenderer.contents.videoRenderer(videoId,title,lengthText,ownerText)" forHTTPHeaderField:@"X-Goog-FieldMask"];
  NSDictionary *body = @{
    @"context": @{@"client": @{@"clientName": @"WEB", @"clientVersion": @"2.20240726.00.00", @"hl": @"th", @"gl": @"TH"}},
    @"query": clean
  };
  req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
  dispatch_semaphore_t sem = dispatch_semaphore_create(0);
  __block NSData *respData = nil;
  [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e){
    respData = d;
    dispatch_semaphore_signal(sem);
  }] resume];
  dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.2 * NSEC_PER_SEC)));
  if (!respData.length) return @"[]";
  id root = [NSJSONSerialization JSONObjectWithData:respData options:0 error:nil];
  NSMutableArray *items = [NSMutableArray array];
  collectYTVideoRenderers(root, items, [NSMutableSet set]);
  NSData *out = [NSJSONSerialization dataWithJSONObject:items options:0 error:nil];
  return out ? ([[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] ?: @"[]") : @"[]";
}

static NSString *performYTSuggestJSON(NSString *q) {
  NSString *clean = [q stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if (!clean.length) return @"[]";
  NSString *enc = [clean stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]] ?: @"";
  NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&hl=th&q=%@", enc]];
  if (!u) return @"[]";
  NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:2.5];
  dispatch_semaphore_t sem = dispatch_semaphore_create(0);
  __block NSData *respData = nil;
  [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e){
    respData = d;
    dispatch_semaphore_signal(sem);
  }] resume];
  dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.7 * NSEC_PER_SEC)));
  if (!respData.length) return @"[]";
  id root = [NSJSONSerialization JSONObjectWithData:respData options:0 error:nil];
  if ([root isKindOfClass:[NSArray class]] && [root count] >= 2 && [root[1] isKindOfClass:[NSArray class]]) {
    NSData *out = [NSJSONSerialization dataWithJSONObject:root[1] options:0 error:nil];
    if (out) return [[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] ?: @"[]";
  }
  return @"[]";
}

static NSString *const kSharedQueuePath = @"/var/mobile/codex-car/shared-song-queue.plist";
static dispatch_once_t sQueueLockOnce;
static NSObject *sQueueLock = nil;

static NSDictionary *readSharedQueueState(void) {
  dispatch_once(&sQueueLockOnce, ^{ sQueueLock = [NSObject new]; });
  @synchronized(sQueueLock) {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:kSharedQueuePath];
    NSArray *items = [d[@"items"] isKindOfClass:[NSArray class]] ? d[@"items"] : @[];
    NSInteger idx = d[@"activeIdx"] ? [d[@"activeIdx"] integerValue] : -1;
    NSInteger rev = [d[@"rev"] integerValue];
    NSDictionary *ytSt = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/youtube-search-state.plist"];
    if ([ytSt[@"queueCount"] integerValue] == (NSInteger)items.count && items.count > 0 && ytSt[@"queueIdx"]) {
      NSInteger yIdx = [ytSt[@"queueIdx"] integerValue];
      if (yIdx >= 0 && yIdx < (NSInteger)items.count) idx = yIdx;
    }
    return @{@"items": items, @"activeIdx": @(idx), @"rev": @(rev)};
  }
}

static NSString *mutateSharedQueueJSON(NSDictionary *params) {
  dispatch_once(&sQueueLockOnce, ^{ sQueueLock = [NSObject new]; });
  @synchronized(sQueueLock) {
    NSDictionary *cur = [NSDictionary dictionaryWithContentsOfFile:kSharedQueuePath];
    NSMutableArray *items = [cur[@"items"] isKindOfClass:[NSArray class]] ? [cur[@"items"] mutableCopy] : [NSMutableArray array];
    NSInteger idx = cur[@"activeIdx"] ? [cur[@"activeIdx"] integerValue] : -1;
    NSInteger rev = [cur[@"rev"] integerValue] + 1;
    NSString *op = params[@"op"] ?: @"";
    if ([op isEqualToString:@"add"]) {
      NSString *vid = params[@"id"] ?: @"";
      NSString *title = [params[@"title"] ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
      if (title.length > 0 && items.count < 25) {
        [items addObject:@{@"id": vid, @"title": title}];
      }
    } else if ([op isEqualToString:@"del"]) {
      NSInteger delIdx = [params[@"idx"] integerValue];
      if (delIdx >= 0 && delIdx < (NSInteger)items.count) {
        [items removeObjectAtIndex:(NSUInteger)delIdx];
        if (idx == delIdx) idx = -1;
        else if (idx > delIdx) idx--;
      }
    } else if ([op isEqualToString:@"clear"]) {
      [items removeAllObjects];
      idx = -1;
    } else if ([op isEqualToString:@"setidx"]) {
      idx = [params[@"idx"] integerValue];
    }
    NSDictionary *saved = @{@"items": items, @"activeIdx": @(idx), @"rev": @(rev)};
    [saved writeToFile:kSharedQueuePath atomically:YES];
    NSDictionary *resp = @{@"ok": @YES, @"queue": items, @"queueIdx": @(idx), @"queueRev": @(rev)};
    NSData *jd = [NSJSONSerialization dataWithJSONObject:resp options:0 error:nil];
    return jd ? ([[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] ?: @"{}") : @"{}";
  }
}

static NSString *const kMaintStatePath = @"/var/mobile/codex-car/maintenance-state.plist";
static NSString *const kFuelRefillPath = @"/var/mobile/codex-car/fuel-refills.plist";
static NSString *const kTelegramCfgPath = @"/var/mobile/codex-car/telegram-config.plist";
static NSString *const kSavedPlacesPath = @"/var/mobile/codex-car/saved-places.plist";
static dispatch_once_t sPlacesLockOnce;
static NSObject *sPlacesLock = nil;

static NSDictionary *readSavedPlacesDict(void) {
  dispatch_once(&sPlacesLockOnce, ^{ sPlacesLock = [NSObject new]; });
  @synchronized(sPlacesLock) {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:kSavedPlacesPath];
    NSString *home = [d[@"home"] isKindOfClass:[NSString class]] ? d[@"home"] : @"";
    NSString *work = [d[@"work"] isKindOfClass:[NSString class]] ? d[@"work"] : @"";
    return @{@"home": home, @"work": work};
  }
}

static NSString *mutateSavedPlacesJSON(NSDictionary *params) {
  dispatch_once(&sPlacesLockOnce, ^{ sPlacesLock = [NSObject new]; });
  @synchronized(sPlacesLock) {
    NSMutableDictionary *mut = [[NSDictionary dictionaryWithContentsOfFile:kSavedPlacesPath] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *op = params[@"op"] ?: @"get";
    if ([op isEqualToString:@"set"]) {
      NSString *slot = params[@"slot"] ?: @"";
      NSString *val = [params[@"val"] ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
      if ([slot isEqualToString:@"home"] || [slot isEqualToString:@"work"]) {
        mut[slot] = val ?: @"";
        [mut writeToFile:kSavedPlacesPath atomically:YES];
      }
    }
    NSString *home = [mut[@"home"] isKindOfClass:[NSString class]] ? mut[@"home"] : @"";
    NSString *work = [mut[@"work"] isKindOfClass:[NSString class]] ? mut[@"work"] : @"";
    NSDictionary *resp = @{@"ok": @YES, @"home": home, @"work": work};
    NSData *jd = [NSJSONSerialization dataWithJSONObject:resp options:0 error:nil];
    return jd ? ([[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] ?: @"{}") : @"{}";
  }
}
static BOOL sendTelegramSummaryPush(NSString *kind);
static BOOL getCurrentEn0IPv4(struct in_addr *outAddr);

static NSString *buildCarHealthJSON(NSDictionary *params) {
  @autoreleasepool {
    NSDictionary *live = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/hud-live.plist"] ?: @{};
    double trackedOdo = [live[@"odoKm"] doubleValue];
    double curFuelPrice = [live[@"fuelPrice"] doubleValue] > 10.0 ? [live[@"fuelPrice"] doubleValue] : 38.14;
    NSMutableDictionary *mState = [[NSDictionary dictionaryWithContentsOfFile:kMaintStatePath] mutableCopy] ?: [NSMutableDictionary dictionary];
    if ([mState[@"lastSyncedPpl"] doubleValue] >= 10.0 && [live[@"fuelPrice"] doubleValue] <= 10.0) {
      curFuelPrice = [mState[@"lastSyncedPpl"] doubleValue];
    }
    if (!mState[@"baseOdo"]) {
      mState[@"baseOdo"] = @180000.0;
      mState[@"trackedAtSet"] = @(trackedOdo);
      mState[@"oilLastOdo"] = @180000.0;
      mState[@"fanLastOdo"] = @180000.0;
      mState[@"atfLastOdo"] = @180000.0;
      [mState writeToFile:kMaintStatePath atomically:YES];
    }
    double currentOdo = [mState[@"baseOdo"] doubleValue] + MAX(0.0, trackedOdo - [mState[@"trackedAtSet"] doubleValue]);
    NSDictionary *rfDoc = [NSDictionary dictionaryWithContentsOfFile:kFuelRefillPath];
    NSMutableArray *rfItems = [rfDoc[@"items"] isKindOfClass:[NSArray class]] ? [rfDoc[@"items"] mutableCopy] : [NSMutableArray array];
    NSString *syncedPrice = nil;

    NSString *op = params[@"op"] ?: @"";
    if ([op isEqualToString:@"set_odo"]) {
      double newOdo = [params[@"km"] doubleValue];
      if (newOdo > 0) {
        double prevOdo = currentOdo;
        currentOdo = newOdo;
        mState[@"baseOdo"] = @(newOdo);
        mState[@"trackedAtSet"] = @(trackedOdo);
        if (fabs(prevOdo - 180000.0) < 1.0) {
          mState[@"oilLastOdo"] = @(newOdo);
          mState[@"fanLastOdo"] = @(newOdo);
          mState[@"atfLastOdo"] = @(newOdo);
        }
        [mState writeToFile:kMaintStatePath atomically:YES];
      }
    } else if ([op isEqualToString:@"add_refuel"]) {
      double baht = [params[@"baht"] doubleValue];
      double explicitPpl = [params[@"ppl"] doubleValue];
      double liters = [params[@"liters"] doubleValue];
      NSString *ftype = [params[@"ftype"] isKindOfClass:[NSString class]] && [params[@"ftype"] length] > 0 ? params[@"ftype"] : (live[@"fuelType"] ?: @"แก๊สโซฮอล์ 95");
      NSString *fcode = [params[@"fcode"] isKindOfClass:[NSString class]] ? params[@"fcode"] : @"";
      if (baht <= 0.0 && explicitPpl >= 10.0 && liters > 0.1) {
        baht = explicitPpl * liters;
      }
      if (baht > 0.0) {
        double ppl = curFuelPrice;
        if (explicitPpl >= 10.0 && explicitPpl <= 120.0) {
          ppl = explicitPpl;
          if (liters <= 0.05) liters = baht / ppl;
        } else if (liters > 0.1) {
          double calcPpl = baht / liters;
          if (calcPpl >= 10.0 && calcPpl <= 120.0) ppl = calcPpl;
        } else {
          liters = baht / MAX(10.0, curFuelPrice);
        }
        if (ppl >= 10.0 && ppl <= 120.0) {
          curFuelPrice = ppl;
          mState[@"lastSyncedPpl"] = @(ppl);
          mState[@"lastSyncedFuelType"] = ftype;
          [mState writeToFile:kMaintStatePath atomically:YES];
          syncedPrice = [NSString stringWithFormat:@"%.2f", ppl];
        }
        NSDateFormatter *rfDf = [[NSDateFormatter alloc] init];
        rfDf.calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        rfDf.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        rfDf.dateFormat = @"yyyy-MM-dd HH:mm";
        NSDictionary *entry = @{
          @"id": [NSUUID UUID].UUIDString ?: @"rf",
          @"ts": @([[NSDate date] timeIntervalSince1970]),
          @"date": [rfDf stringFromDate:[NSDate date]] ?: @"",
          @"ftype": ftype,
          @"fcode": fcode,
          @"baht": @(baht),
          @"liters": @(liters),
          @"ppl": @(ppl),
          @"odo": @(currentOdo)
        };
        [rfItems insertObject:entry atIndex:0];
        if (rfItems.count > 60) [rfItems removeObjectsInRange:NSMakeRange(60, rfItems.count - 60)];
        [@{@"items": rfItems} writeToFile:kFuelRefillPath atomically:YES];
      }
    } else if ([op isEqualToString:@"del_refuel"]) {
      NSString *delId = params[@"id"] ?: @"";
      if (delId.length > 0) {
        NSMutableArray *kept = [NSMutableArray array];
        for (NSDictionary *it in rfItems) {
          if (![it[@"id"] isEqualToString:delId]) [kept addObject:it];
        }
        rfItems = kept;
        [@{@"items": rfItems} writeToFile:kFuelRefillPath atomically:YES];
      }
    } else if ([op isEqualToString:@"reset"]) {
      NSString *item = params[@"item"] ?: @"";
      if ([item isEqualToString:@"oil"]) mState[@"oilLastOdo"] = @(currentOdo);
      else if ([item isEqualToString:@"fan"]) mState[@"fanLastOdo"] = @(currentOdo);
      else if ([item isEqualToString:@"atf"]) mState[@"atfLastOdo"] = @(currentOdo);
      [mState writeToFile:kMaintStatePath atomically:YES];
    } else if ([op isEqualToString:@"clean_cache"]) {
      dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        pid_t pid = 0;
        char *argv[] = { (char *)"/bin/sh", (char *)"/usr/local/bin/trd-clean-cache", NULL };
        posix_spawn(&pid, "/bin/sh", NULL, NULL, argv, environ);
      });
    }
    BOOL tgSent = NO;
    if ([op isEqualToString:@"tg_push"]) {
      tgSent = sendTelegramSummaryPush(@"manual");
    }

    NSDictionary *hist = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/trip-daily-history.plist"];
    NSDictionary *daysDict = [hist[@"days"] isKindOfClass:[NSDictionary class]] ? hist[@"days"] : @{};
    NSArray *sortedKeys = [[daysDict allKeys] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray *recentDays = [NSMutableArray array];
    double sum30Km = 0, sum30Fuel = 0, sum30Cost = 0;
    NSInteger sum30Trips = 0, activeDays = 0;
    NSInteger startK = MAX(0, (NSInteger)sortedKeys.count - 30);
    for (NSInteger i = (NSInteger)sortedKeys.count - 1; i >= startK; i--) {
      NSString *k = sortedKeys[(NSUInteger)i];
      NSDictionary *rec = [daysDict[k] isKindOfClass:[NSDictionary class]] ? daysDict[k] : nil;
      double km = [rec[@"km"] doubleValue];
      double fl = [rec[@"fuelL"] doubleValue];
      double cs = [rec[@"cost"] doubleValue];
      NSInteger tr = [rec[@"trips"] integerValue];
      if (km >= 0.05 || tr > 0) {
        sum30Km += km; sum30Fuel += fl; sum30Cost += cs; sum30Trips += MAX(1, tr); activeDays++;
        if (recentDays.count < 14) {
          [recentDays addObject:@{@"date": k, @"km": @(km), @"fuelL": @(fl), @"cost": @(cs), @"trips": @(MAX(1, tr))}];
        }
      }
    }
    NSString *avgKmL = (sum30Fuel > 0.05) ? [NSString stringWithFormat:@"%.1f", sum30Km / sum30Fuel] : @"--";
    NSArray *maint = @[
      @{@"key": @"oil", @"title": @"🛢️ น้ำมันเครื่องสังเคราะห์แท้", @"interval": @10000, @"lastOdo": mState[@"oilLastOdo"] ?: @(currentOdo)},
      @{@"key": @"fan", @"title": @"🌀 ล้างพัดลม & กรองแบตไฮบริด HV", @"interval": @20000, @"lastOdo": mState[@"fanLastOdo"] ?: @(currentOdo)},
      @{@"key": @"atf", @"title": @"⚙️ น้ำมันเกียร์ไฮบริด Toyota ATF WS", @"interval": @40000, @"lastOdo": mState[@"atfLastOdo"] ?: @(currentOdo)}
    ];
    double refuel30Baht = 0.0, refuel30Liters = 0.0;
    NSInteger refuel30Count = 0;
    double cutoff30 = [[NSDate date] timeIntervalSince1970] - (30.0 * 86400.0);
    NSMutableArray *recentRefuels = [NSMutableArray array];
    for (NSDictionary *rf in rfItems) {
      if (![rf isKindOfClass:[NSDictionary class]]) continue;
      double ts = [rf[@"ts"] doubleValue];
      if (ts <= 0 || ts >= cutoff30) {
        refuel30Baht += [rf[@"baht"] doubleValue];
        refuel30Liters += [rf[@"liters"] doubleValue];
        refuel30Count++;
      }
      if (recentRefuels.count < 8) [recentRefuels addObject:rf];
    }
    NSString *curFuelType = mState[@"lastSyncedFuelType"] ?: (live[@"fuelType"] ?: @"แก๊สโซฮอล์ 95");
    NSDictionary *fuelPricesMap = [live[@"fuelPrices"] isKindOfClass:[NSDictionary class]] ? live[@"fuelPrices"] : @{};
    NSDictionary *out = @{
      @"currentOdo": @(currentOdo),
      @"fuelPrice": [NSString stringWithFormat:@"%.2f", curFuelPrice],
      @"fuelType": curFuelType,
      @"fuelPrices": fuelPricesMap,
      @"syncedPrice": syncedPrice ?: @"",
      @"sum30Km": @(sum30Km),
      @"sum30Fuel": @(sum30Fuel),
      @"sum30Cost": @(sum30Cost),
      @"sum30Trips": @(sum30Trips),
      @"activeDays": @(activeDays),
      @"avgKmL": avgKmL,
      @"days": recentDays,
      @"refuel30Baht": @(refuel30Baht),
      @"refuel30Liters": @(refuel30Liters),
      @"refuel30Count": @(refuel30Count),
      @"refuels": recentRefuels,
      @"maint": maint,
      @"tgSent": @(tgSent)
    };
    NSData *jd = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
    return jd ? ([[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] ?: @"{}") : @"{}";
  }
}

static NSString *buildLiveHUDJSON(void) {
  @autoreleasepool {
    static NSDateFormatter *df = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      df = [[NSDateFormatter alloc] init];
      df.dateFormat = @"HH:mm";
    });
    NSDictionary *live = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/hud-live.plist"] ?: @{};
    NSDictionary *state = (live.count > 0) ? @{} : ([NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/h109-build/cardash-state.plist"] ?: @{});

    double spd = [live[@"speed"] ?: (state[@"speed"] ?: @0) doubleValue];
    NSString *clockStr = live[@"clock"] ?: @"";
    if (clockStr.length == 0) {
      @synchronized(df) { clockStr = [df stringFromDate:[NSDate date]]; }
    }
    NSString *song = live[@"song"] ?: (state[@"song"] ?: @"");
    NSString *artist = live[@"artist"] ?: (state[@"artist"] ?: @"");
    NSString *fullSong = (song.length > 0 && ![song isEqualToString:@"Choose your music"] && artist.length > 0)
      ? [NSString stringWithFormat:@"%@ — %@", song, artist]
      : (song.length > 0 ? song : @"พร้อมเล่นเพลง");

    NSDictionary *qState = readSharedQueueState();
    NSDictionary *pmu = readIPadPMUPowerSnapshot();
    NSInteger ipadPct = [pmu[@"pct"] integerValue] > 0 ? [pmu[@"pct"] integerValue] : [live[@"ipadPct"] integerValue];
    NSString *ipadState = ([pmu[@"state"] isKindOfClass:[NSString class]] && ![pmu[@"state"] isEqualToString:@"--"]) ? pmu[@"state"] : (live[@"ipadState"] ?: @"--");
    struct in_addr curIpAddr;
    NSString *lanIpStr = getCurrentEn0IPv4(&curIpAddr) ? [NSString stringWithUTF8String:inet_ntoa(curIpAddr)] : @"";
    NSDictionary *payload = @{
      @"lanIp": lanIpStr ?: @"",
      @"speed": @(spd),
      @"gear": live[@"gear"] ?: @"P",
      @"clock": clockStr,
      @"trip": live[@"trip"] ?: @"TRD LIVE",
      @"fuelCost": live[@"fuelCost"] ?: @"0.0",
      @"kmPerL": live[@"kmPerL"] ?: @"--",
      @"weather": live[@"weather"] ?: @"",
      @"navArrow": live[@"navArrow"] ?: @"↑",
      @"navDist": live[@"navDist"] ?: @"GPS LIVE",
      @"navSub": live[@"navSub"] ?: @"AUTO SYNC",
      @"navStreet": live[@"navStreet"] ?: @"พร้อมนำทาง",
      @"soc": live[@"soc"] ?: @0,
      @"ect": live[@"ect"] ?: @0,
      @"invC": live[@"invC"] ?: @0,
      @"hvC": live[@"hvC"] ?: @"--",
      @"hvInC": live[@"hvInC"] ?: @"--",
      @"hvPackV": live[@"hvPackV"] ?: @"0.0",
      @"hvPackA": live[@"hvPackA"] ?: @"+0.0",
      @"hvDeltaV": live[@"hvDeltaV"] ?: @"0.00",
      @"hvBlocks": live[@"hvBlocks"] ?: @[],
      @"obdOk": live[@"obdOk"] ?: @NO,
      @"dtcBusy": live[@"dtcBusy"] ?: @NO,
      @"dtcList": live[@"dtcList"] ?: @[],
      @"dtcTime": live[@"dtcTime"] ?: @"",
      @"fan": live[@"fan"] ?: @"AUTO",
      @"fuelL": live[@"fuelL"] ?: @"--",
      @"rangeKm": live[@"rangeKm"] ?: @"--",
      @"aux12v": live[@"aux12v"] ?: @"--",
      @"ipadPct": @(ipadPct),
      @"ipadV": pmu[@"v"] ?: @"--",
      @"ipadC": pmu[@"c"] ?: @"--",
      @"ipadState": ipadState,
      @"hybridMode": live[@"hybridMode"] ?: @"EV READY",
      @"song": fullSong,
      @"savedPlaces": readSavedPlacesDict(),
      @"queue": qState[@"items"] ?: @[],
      @"queueIdx": qState[@"activeIdx"] ?: @(-1),
      @"queueRev": qState[@"rev"] ?: @0
    };
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!jsonData) return @"{}";
    return [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding] ?: @"{}";
  }
}

static void handleClientSocket(int clientFd) {
  @autoreleasepool {
    fcntl(clientFd, F_SETFD, FD_CLOEXEC);
    int nodelay = 1;
    setsockopt(clientFd, IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));
    struct timeval tv = { .tv_sec = 4, .tv_usec = 0 };
    setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, (const char *)&tv, sizeof(tv));
    setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, (const char *)&tv, sizeof(tv));

    char buf[8192];
    ssize_t n = recv(clientFd, buf, sizeof(buf) - 1, 0);
    if (n <= 0) {
      close(clientFd);
      return;
    }
    buf[n] = '\0';
    NSString *req = [NSString stringWithUTF8String:buf];
    if (!req) req = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSISOLatin1StringEncoding] ?: @"";
    NSString *firstLine = [[req componentsSeparatedByString:@"\r\n"] firstObject] ?: @"";
    NSArray *parts = [firstLine componentsSeparatedByString:@" "];
    NSString *pathAndQuery = (parts.count >= 2) ? parts[1] : @"/";
    NSRange qRange = [pathAndQuery rangeOfString:@"?"];
    NSString *path = (qRange.location == NSNotFound) ? pathAndQuery : [pathAndQuery substringToIndex:qRange.location];
    NSString *query = (qRange.location == NSNotFound) ? @"" : [pathAndQuery substringFromIndex:qRange.location + 1];

    NSData *bodyData = nil;
    NSString *contentType = @"text/html; charset=utf-8";

    if ([path isEqualToString:@"/api/hud"]) {
      contentType = @"application/json; charset=utf-8";
      bodyData = [buildLiveHUDJSON() dataUsingEncoding:NSUTF8StringEncoding];
    } else if ([path isEqualToString:@"/api/ytsearch"]) {
      contentType = @"application/json; charset=utf-8";
      NSDictionary *params = parseQueryParams(query);
      bodyData = [performYTSearchJSON(params[@"q"] ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
    } else if ([path isEqualToString:@"/api/ytsuggest"]) {
      contentType = @"application/json; charset=utf-8";
      NSDictionary *params = parseQueryParams(query);
      bodyData = [performYTSuggestJSON(params[@"q"] ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
    } else if ([path isEqualToString:@"/api/offline_dl"]) {
      contentType = @"application/json; charset=utf-8";
      NSDictionary *params = parseQueryParams(query);
      NSString *vid = params[@"vid"] ?: @"";
      NSString *dlTitle = params[@"title"] ?: @"Offline Track";
      NSString *dlArtist = params[@"artist"] ?: @"audioNINJA";
      if (vid.length != 11) {
        bodyData = [@"{\"ok\":false,\"err\":\"invalid_vid\"}" dataUsingEncoding:NSUTF8StringEncoding];
      } else {
        NSString *dir = @"/var/mobile/Documents/LegacyMusic/audio";
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *dest = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.aac", vid]];
        if ([[NSFileManager defaultManager] fileExistsAtPath:dest]) {
          bodyData = [@"{\"ok\":true,\"status\":\"exists\"}" dataUsingEncoding:NSUTF8StringEncoding];
        } else {
          dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSString *vrUA = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
            NSDictionary *vrCli = @{@"clientName": @"VISIONOS", @"clientVersion": @"1.02", @"deviceMake": @"Apple", @"deviceModel": @"RealityDevice17,1", @"userAgent": vrUA, @"osName": @"visionOS", @"osVersion": @"26.5.23O471", @"hl": @"th", @"gl": @"TH"};
            NSURLSession *s = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]];
            NSMutableURLRequest *vdReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://youtubei.googleapis.com/youtubei/v1/visitor_id?prettyPrint=false"] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10.0];
            vdReq.HTTPMethod = @"POST";
            [vdReq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
            [vdReq setValue:vrUA forHTTPHeaderField:@"User-Agent"];
            [vdReq setValue:@"101" forHTTPHeaderField:@"X-YouTube-Client-Name"];
            [vdReq setValue:@"1.02" forHTTPHeaderField:@"X-YouTube-Client-Version"];
            vdReq.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"context": @{@"client": vrCli}} options:0 error:nil];
            [[s dataTaskWithRequest:vdReq completionHandler:^(NSData *vdD, NSURLResponse *vdR, NSError *vdE) {
              NSString *vd = nil;
              if (!vdE && vdD.length > 10) {
                NSDictionary *vj = [NSJSONSerialization JSONObjectWithData:vdD options:0 error:nil];
                if ([vj isKindOfClass:[NSDictionary class]]) vd = vj[@"responseContext"][@"visitorData"];
              }
              NSMutableDictionary *cli2 = [vrCli mutableCopy];
              if (vd.length > 4) cli2[@"visitorData"] = vd;
              NSDictionary *pBody = @{@"videoId": vid, @"contentCheckOk": @YES, @"racyCheckOk": @YES, @"context": @{@"client": cli2}};
              NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://youtubei.googleapis.com/youtubei/v1/player?prettyPrint=false"] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15.0];
              req.HTTPMethod = @"POST";
              [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
              [req setValue:vrUA forHTTPHeaderField:@"User-Agent"];
              if (vd.length > 4) [req setValue:vd forHTTPHeaderField:@"X-Goog-Visitor-Id"];
              [req setValue:@"101" forHTTPHeaderField:@"X-YouTube-Client-Name"];
              [req setValue:@"1.02" forHTTPHeaderField:@"X-YouTube-Client-Version"];
              req.HTTPBody = [NSJSONSerialization dataWithJSONObject:pBody options:0 error:nil];
              [[s dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
              NSString *hlsMaster = nil;
              double durSec = 240.0;
              if (!e && d.length > 20) {
                NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
                if ([j[@"videoDetails"][@"lengthSeconds"] respondsToSelector:@selector(doubleValue)]) {
                  double ds = [j[@"videoDetails"][@"lengthSeconds"] doubleValue];
                  if (ds > 10.0) durSec = ds;
                }
                if ([j[@"streamingData"][@"hlsManifestUrl"] isKindOfClass:[NSString class]]) {
                  hlsMaster = j[@"streamingData"][@"hlsManifestUrl"];
                }
              }
              if (hlsMaster.length > 20) {
                NSMutableURLRequest *mReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:hlsMaster] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15.0];
                [mReq setValue:vrUA forHTTPHeaderField:@"User-Agent"];
                [[s dataTaskWithRequest:mReq completionHandler:^(NSData *mData, NSURLResponse *mr, NSError *me) {
                  NSString *audioM3U = nil;
                  if (!me && mData.length > 20) {
                    NSString *m3u = [[NSString alloc] initWithData:mData encoding:NSUTF8StringEncoding];
                    for (NSString *ln in [m3u componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
                      if ([ln containsString:@"TYPE=AUDIO"] && [ln containsString:@"URI=\""]) {
                        NSRange r1 = [ln rangeOfString:@"URI=\""];
                        NSString *tail = [ln substringFromIndex:r1.location + 5];
                        NSRange r2 = [tail rangeOfString:@"\""];
                        if (r2.location != NSNotFound) {
                          NSString *u = [tail substringToIndex:r2.location];
                          if ([u containsString:@"/itag/234/"]) { audioM3U = u; break; }
                          if (!audioM3U) audioM3U = u;
                        }
                      }
                    }
                  }
                  if (audioM3U.length > 20) {
                    NSMutableURLRequest *pReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:audioM3U] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15.0];
                    [pReq setValue:vrUA forHTTPHeaderField:@"User-Agent"];
                    [[s dataTaskWithRequest:pReq completionHandler:^(NSData *plData, NSURLResponse *pr, NSError *pe) {
                      NSMutableArray *segs = [NSMutableArray array];
                      if (!pe && plData.length > 20) {
                        NSString *pl = [[NSString alloc] initWithData:plData encoding:NSUTF8StringEncoding];
                        for (NSString *ln in [pl componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
                          NSString *t = [ln stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                          if ([t hasPrefix:@"#EXT-X-MAP:URI=\""]) {
                            NSRange r1 = [t rangeOfString:@"URI=\""];
                            NSString *tail = [t substringFromIndex:r1.location + 5];
                            NSRange r2 = [tail rangeOfString:@"\""];
                            if (r2.location != NSNotFound) [segs addObject:[tail substringToIndex:r2.location]];
                          } else if ([t hasPrefix:@"https://"]) {
                            [segs addObject:t];
                          }
                        }
                      }
                      if (segs.count > 0) {
                        NSMutableData *fullData = [NSMutableData data];
                        for (NSString *su in segs) {
                          NSData *chunk = [NSData dataWithContentsOfURL:[NSURL URLWithString:su]];
                          if (chunk.length > 0) [fullData appendData:chunk];
                        }
                        [[NSString stringWithFormat:@"vid=%@ hls_segs=%lu bytes=%lu\n", vid, (unsigned long)segs.count, (unsigned long)fullData.length] writeToFile:@"/tmp/offline_dl_last.txt" atomically:YES encoding:NSUTF8StringEncoding error:nil];
                        if (fullData.length > 50000) {
                          NSString *tmp = [dest stringByAppendingString:@".tmp"];
                          if ([fullData writeToFile:tmp atomically:YES]) {
                            [[NSFileManager defaultManager] moveItemAtPath:tmp toPath:dest error:nil];
                            chown(dest.UTF8String, 501, 501);
                            [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @(0644)} ofItemAtPath:dest error:nil];
                            NSString *libPath = @"/var/mobile/Documents/LegacyMusic/library.plist";
                            NSMutableArray *lib = [[NSArray arrayWithContentsOfFile:libPath] mutableCopy] ?: [NSMutableArray array];
                            BOOL dup = NO;
                            for (NSDictionary *item in lib) {
                              if ([item isKindOfClass:[NSDictionary class]] && [item[@"videoId"] isEqualToString:vid]) { dup = YES; break; }
                            }
                            if (!dup) {
                              [lib addObject:@{
                                @"album": @"Offline Remote",
                                @"artist": dlArtist.length ? dlArtist : @"audioNINJA",
                                @"duration": @(durSec),
                                @"thumbnail": [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", vid],
                                @"title": dlTitle.length ? dlTitle : vid,
                                @"videoId": vid
                              }];
                              [lib writeToFile:libPath atomically:YES];
                              chown(libPath.UTF8String, 501, 501);
                            }
                          }
                        }
                      }
                      [s finishTasksAndInvalidate];
                    }] resume];
                  } else {
                    [[NSString stringWithFormat:@"vid=%@ no_audioM3U\n", vid] writeToFile:@"/tmp/offline_dl_last.txt" atomically:YES encoding:NSUTF8StringEncoding error:nil];
                    [s finishTasksAndInvalidate];
                  }
                }] resume];
              } else {
                [[NSString stringWithFormat:@"vid=%@ no_hlsMaster vd=%lu err=%@\n", vid, (unsigned long)vd.length, e.localizedDescription ?: @"none"] writeToFile:@"/tmp/offline_dl_last.txt" atomically:YES encoding:NSUTF8StringEncoding error:nil];
                [s finishTasksAndInvalidate];
              }
            }] resume];
            }] resume];
          });
          bodyData = [@"{\"ok\":true,\"status\":\"downloading\"}" dataUsingEncoding:NSUTF8StringEncoding];
        }
      }
    } else if ([path isEqualToString:@"/api/deck"]) {
      contentType = @"application/json; charset=utf-8";
      NSDictionary *params = parseQueryParams(query);
      NSString *op = params[@"op"] ?: @"";
      if ([op isEqualToString:@"jump"] && params[@"idx"]) {
        notify_post("com.codex.trd.radio.stop");
        NSInteger idx = [params[@"idx"] integerValue];
        [@{@"action":@"jump", @"index":@(idx), @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/ninja-cmd.plist" atomically:YES];
        notify_post("com.codex.trd.ninja.cmd");
        bodyData = [@"{\"ok\":true}" dataUsingEncoding:NSUTF8StringEncoding];
      } else if ([op isEqualToString:@"play_fav"] && params[@"idx"]) {
        notify_post("com.codex.trd.radio.stop");
        NSInteger idx = [params[@"idx"] integerValue];
        NSArray *favArr = [NSArray arrayWithContentsOfFile:@"/var/mobile/codex-car/music-favorites.plist"];
        NSMutableArray *items = [NSMutableArray array];
        NSString *pickedTitle = @"Favorites";
        for (NSInteger fi = 0; fi < (NSInteger)favArr.count; fi++) {
          NSDictionary *ft = favArr[fi];
          if (![ft isKindOfClass:[NSDictionary class]]) continue;
          NSString *ftTitle = [ft[@"title"] isKindOfClass:[NSString class]] ? ft[@"title"] : @"";
          NSString *ftArtist = [ft[@"artist"] isKindOfClass:[NSString class]] ? ft[@"artist"] : @"";
          NSString *ftVid = [ft[@"videoId"] isKindOfClass:[NSString class]] ? ft[@"videoId"] : @"";
          if (fi == idx && ftTitle.length) pickedTitle = ftTitle;
          BOOL badA = (!ftArtist.length || [ftArtist isEqualToString:@"NOW PLAYING"] || [ftArtist isEqualToString:@"audioNINJA"] || [ftArtist isEqualToString:@"YouTube / audioNINJA"]);
          NSString *qStr = badA ? ftTitle : [NSString stringWithFormat:@"%@ %@", ftTitle, ftArtist];
          if (ftVid.length == 11 && ftTitle.length > 0) [items addObject:[NSString stringWithFormat:@"%@::%@", ftVid, qStr]];
          else if (qStr.length > 0) [items addObject:qStr];
        }
        if (items.count > 0) {
          [@{@"items": items, @"startIndex": @(MAX(0, idx)), @"query": pickedTitle, @"pending": @YES, @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/voice-search.plist" atomically:YES];
          notify_post("com.codex.trd.music.voicesearch");
        }
        bodyData = [@"{\"ok\":true}" dataUsingEncoding:NSUTF8StringEncoding];
      } else if ([op isEqualToString:@"toggle_fav"] && params[@"title"]) {
        NSString *ftTitle = params[@"title"] ?: @"";
        NSString *ftArtist = params[@"artist"] ?: @"";
        NSString *ftVid = params[@"vid"] ?: @"";
        double ftDur = [params[@"dur"] doubleValue];
        NSString *fp = @"/var/mobile/codex-car/music-favorites.plist";
        NSMutableArray *list = [[NSArray arrayWithContentsOfFile:fp] mutableCopy] ?: [NSMutableArray array];
        NSInteger found = -1;
        for (NSInteger fi = 0; fi < (NSInteger)list.count; fi++) {
          NSDictionary *d = list[fi];
          if ([d isKindOfClass:[NSDictionary class]] && [d[@"title"] isEqualToString:ftTitle]) { found = fi; break; }
        }
        BOOL nowFav = NO;
        if (found >= 0) {
          [list removeObjectAtIndex:found];
          nowFav = NO;
        } else if (ftTitle.length > 0) {
          [list insertObject:@{
            @"title": ftTitle,
            @"artist": ftArtist,
            @"videoId": ftVid,
            @"thumbnail": (ftVid.length == 11 ? [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", ftVid] : @""),
            @"duration": @(ftDur),
            @"at": [NSDate date]
          } atIndex:0];
          nowFav = YES;
        }
        [list writeToFile:fp atomically:YES];
        chown(fp.UTF8String, 501, 501);
        bodyData = [[NSString stringWithFormat:@"{\"ok\":true,\"fav\":%@}", nowFav ? @"true" : @"false"] dataUsingEncoding:NSUTF8StringEncoding];
      } else if ([op isEqualToString:@"play_offline"] && params[@"idx"]) {
        NSInteger idx = [params[@"idx"] integerValue];
        [@{@"index": @(MAX(0, idx)), @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/offline-play-idx.plist" atomically:YES];
        notify_post("com.codex.trd.offline.play");
        bodyData = [@"{\"ok\":true}" dataUsingEncoding:NSUTF8StringEncoding];
      } else {
        NSArray *(^cleanTracks)(NSArray *) = ^NSArray *(NSArray *src) {
          NSMutableArray *out = [NSMutableArray array];
          if (![src isKindOfClass:[NSArray class]]) return out;
          for (NSDictionary *d in src) {
            if (![d isKindOfClass:[NSDictionary class]]) continue;
            [out addObject:@{
              @"title": [d[@"title"] isKindOfClass:[NSString class]] ? d[@"title"] : @"",
              @"artist": [d[@"artist"] isKindOfClass:[NSString class]] ? d[@"artist"] : @"",
              @"videoId": [d[@"videoId"] isKindOfClass:[NSString class]] ? d[@"videoId"] : @"",
              @"duration": [d[@"duration"] isKindOfClass:[NSNumber class]] ? d[@"duration"] : @(0)
            }];
            if (out.count >= 60) break;
          }
          return out;
        };
        NSDictionary *qDict = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/last-queue.plist"];
        NSArray *favArr = [NSArray arrayWithContentsOfFile:@"/var/mobile/codex-car/music-favorites.plist"];
        NSArray *offArr = [NSArray arrayWithContentsOfFile:@"/var/mobile/Documents/LegacyMusic/library.plist"];
        NSArray *recArr = [NSArray arrayWithContentsOfFile:@"/var/mobile/codex-car/music-recent.plist"];
        NSDictionary *respObj = @{
          @"queue": cleanTracks(qDict[@"tracks"]),
          @"queueIndex": [qDict[@"index"] isKindOfClass:[NSNumber class]] ? qDict[@"index"] : @(0),
          @"favorites": cleanTracks(favArr),
          @"offline": cleanTracks(offArr),
          @"recent": cleanTracks(recArr)
        };
        NSData *jd = [NSJSONSerialization dataWithJSONObject:respObj options:0 error:nil];
        bodyData = jd ?: [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
      }
    } else if ([path isEqualToString:@"/api/queue"]) {
      contentType = @"application/json; charset=utf-8";
      NSDictionary *params = parseQueryParams(query);
      bodyData = [mutateSharedQueueJSON(params) dataUsingEncoding:NSUTF8StringEncoding];
    } else if ([path isEqualToString:@"/api/places"]) {
      contentType = @"application/json; charset=utf-8";
      NSDictionary *params = parseQueryParams(query);
      bodyData = [mutateSavedPlacesJSON(params) dataUsingEncoding:NSUTF8StringEncoding];
    } else if ([path isEqualToString:@"/api/carhealth"]) {
      contentType = @"application/json; charset=utf-8";
      NSDictionary *params = parseQueryParams(query);
      bodyData = [buildCarHealthJSON(params) dataUsingEncoding:NSUTF8StringEncoding];
    } else if ([path isEqualToString:@"/api/cmd"]) {
      contentType = @"application/json; charset=utf-8";
      NSDictionary *params = parseQueryParams(query);
      NSString *action = params[@"action"] ?: @"";
      NSString *value = params[@"value"] ?: @"";
      NSString *mode = params[@"mode"] ?: @"";
      BOOL autoStart = [params[@"auto"] isEqualToString:@"1"];
      BOOL needStopCam = NO;
      if (action.length > 0) {
        if ([action isEqualToString:@"avrcp_reset"]) {
          dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            pid_t ch = 0;
            char *av[] = {(char *)"/usr/bin/killall", (char *)"BTAvrcp", NULL};
            if (posix_spawn(&ch, "/usr/bin/killall", NULL, NULL, av, NULL) == 0 && ch > 0) {
              int st = 0; waitpid(ch, &st, 0);
            }
          });
        } else if ([action isEqualToString:@"vol_up"]) {
          notify_post("com.codex.trd.vol.up");
        } else if ([action isEqualToString:@"vol_down"]) {
          notify_post("com.codex.trd.vol.down");
        } else if ([action isEqualToString:@"force_peeput"]) {
          notify_post("com.codex.trd.network.internet.force");
        } else if ([action isEqualToString:@"yt_lang"] && value.length > 0) {
          [@{@"lang": value, @"trackId": @"", @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/yt-audio-lang.plist" atomically:YES];
          notify_post("com.codex.trd.youtube.audiolang");
        } else if (([action isEqualToString:@"youtube_search"] || [action isEqualToString:@"youtube_queue"]) && value.length > 0) {
          notify_post("com.codex.trd.radio.stop");
          needStopCam = YES;
          notify_post("com.codex.trd.network.internet.force");
          notify_post("com.codex.trd.music.pause");
          [@{@"bundle": @"com.himais0giiiin.ytnine", @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/last-media.plist" atomically:YES];
          if ([action isEqualToString:@"youtube_queue"]) {
            NSMutableArray *items = [NSMutableArray array];
            NSDictionary *sq = readSharedQueueState();
            NSArray *sqArr = [sq[@"items"] isKindOfClass:[NSArray class]] ? sq[@"items"] : @[];
            if (sqArr.count > 0 && [value isEqualToString:@"shared"]) {
              for (NSDictionary *it in sqArr) {
                NSString *vid = [it[@"id"] isKindOfClass:[NSString class]] ? it[@"id"] : @"";
                NSString *ttl = [it[@"title"] isKindOfClass:[NSString class]] ? it[@"title"] : @"";
                if (vid.length == 11 && ttl.length > 0) [items addObject:[NSString stringWithFormat:@"%@::%@", vid, ttl]];
                else if (vid.length == 11) [items addObject:vid];
                else if (ttl.length > 0) [items addObject:ttl];
              }
            } else {
              [items addObjectsFromArray:[value componentsSeparatedByString:@"||"]];
            }
            NSInteger startIdx = MAX(0, [mode integerValue]);
            [@{@"pending": @YES, @"items": items, @"startIndex": @(startIdx), @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/youtube-search.plist" atomically:YES];
          } else {
            NSString *vid = extractDirectYTVideoID(value) ?: @"";
            [@{@"pending": @YES, @"videoId": vid, @"query": value, @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/youtube-search.plist" atomically:YES];
          }
          notify_post("com.codex.trd.launch.ytnine");
          notify_post("com.codex.trd.youtube.search");
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            notify_post("com.codex.trd.youtube.search");
          });
        } else if (([action isEqualToString:@"music_search"] || [action isEqualToString:@"music_queue"]) && value.length > 0) {
          notify_post("com.codex.trd.radio.stop");
          // Direct zero-bounce dispatch straight to audioNINJA!
          needStopCam = YES;
          notify_post("com.codex.trd.network.internet.force");
          notify_post("com.codex.trd.youtube.pause");
          [@{@"bundle": @"com.legacymusic.app", @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/last-media.plist" atomically:YES];
          if ([action isEqualToString:@"music_queue"]) {
            NSMutableArray *items = [NSMutableArray array];
            NSDictionary *sq = readSharedQueueState();
            NSArray *sqArr = [sq[@"items"] isKindOfClass:[NSArray class]] ? sq[@"items"] : @[];
            if (sqArr.count > 0 && [value isEqualToString:@"shared"]) {
              for (NSDictionary *it in sqArr) {
                NSString *vid = [it[@"id"] isKindOfClass:[NSString class]] ? it[@"id"] : @"";
                NSString *ttl = [it[@"title"] isKindOfClass:[NSString class]] ? it[@"title"] : @"";
                if (vid.length == 11 && ttl.length > 0) [items addObject:[NSString stringWithFormat:@"%@::%@", vid, ttl]];
                else if (vid.length == 11) [items addObject:vid];
                else if (ttl.length > 0) [items addObject:ttl];
              }
            } else {
              [items addObjectsFromArray:[value componentsSeparatedByString:@"||"]];
            }
            NSInteger startIdx = MAX(0, [mode integerValue]);
            [@{@"pending": @YES, @"items": items, @"startIndex": @(startIdx), @"query": items.firstObject ?: value, @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/voice-search.plist" atomically:YES];
          } else {
            [@{@"pending": @YES, @"query": value, @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/voice-search.plist" atomically:YES];
          }
          notify_post("com.codex.trd.launch.legacymusic");
          notify_post("com.codex.trd.music.voicesearch");
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.95 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            notify_post("com.codex.trd.music.voicesearch");
          });
        } else {
          NSDictionary *cmdDict = @{
            @"token": [NSUUID UUID].UUIDString ?: @"cmd",
            @"action": action,
            @"value": value,
            @"mode": mode,
            @"autoStart": @(autoStart),
            @"at": @([[NSDate date] timeIntervalSince1970])
          };
          [cmdDict writeToFile:@"/var/mobile/codex-car/mobile-cmd.plist" atomically:YES];
          notify_post("com.codex.trd.mobile.cmd");

          if ([action isEqualToString:@"screen"]) {
            if ([value isEqualToString:@"camera"]) {
              notify_post("com.codex.trd.launch.h109viewer");
            } else {
              needStopCam = YES;
              notify_post("com.codex.trd.network.internet.force");
              if ([value isEqualToString:@"youtube"]) {
                notify_post("com.codex.trd.music.pause");
                [@{@"bundle": @"com.himais0giiiin.ytnine", @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/last-media.plist" atomically:YES];
                notify_post("com.codex.trd.launch.ytnine");
              } else if ([value isEqualToString:@"music"]) {
                notify_post("com.codex.trd.youtube.pause");
                [@{@"bundle": @"com.legacymusic.app", @"at": [NSDate date]} writeToFile:@"/var/mobile/codex-car/last-media.plist" atomically:YES];
                notify_post("com.codex.trd.launch.legacymusic");
              } else {
                notify_post("com.codex.trd.launch.cardash");
              }
            }
          } else if ([action isEqualToString:@"nav"]) {
            needStopCam = YES;
            notify_post("com.codex.trd.network.internet.force");
            notify_post("com.codex.trd.launch.cardash");
          } else if ([action isEqualToString:@"music_cmd"]) {
            NSDictionary *lm = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/last-media.plist"];
            BOOL isYT = [lm[@"bundle"] isEqualToString:@"com.himais0giiiin.ytnine"];
            if (isYT) {
              if ([value isEqualToString:@"next"]) notify_post("com.codex.trd.youtube.next");
              else if ([value isEqualToString:@"prev"]) notify_post("com.codex.trd.youtube.previous");
              else notify_post("com.codex.trd.youtube.toggle");
            }
          }
        }
      }
      bodyData = [@"{\"ok\":true}" dataUsingEncoding:NSUTF8StringEncoding];
      NSString *cmdHdr = [NSString stringWithFormat:
        @"HTTP/1.1 200 OK\r\n"
        "Content-Type: %@\r\n"
        "Content-Length: %lu\r\n"
        "Cache-Control: no-store, no-cache, must-revalidate, max-age=0\r\n"
        "Pragma: no-cache\r\n"
        "Expires: 0\r\n"
        "Access-Control-Allow-Origin: *\r\n"
        "Connection: close\r\n\r\n",
        contentType, (unsigned long)bodyData.length];
      NSData *cmdHdrData = [cmdHdr dataUsingEncoding:NSUTF8StringEncoding];
      if (sendAllBytes(clientFd, cmdHdrData.bytes, cmdHdrData.length)) {
        sendAllBytes(clientFd, bodyData.bytes, bodyData.length);
      }
      shutdown(clientFd, SHUT_WR);
      close(clientFd);
      if (needStopCam) stopH109ViewerIfRunning();
      return;
    } else if ([path isEqualToString:@"/api/gps"]) {
      contentType = @"application/json; charset=utf-8";
      NSDictionary *params = parseQueryParams(query);
      double lat = [params[@"lat"] doubleValue];
      double lon = [params[@"lon"] doubleValue];
      if (fabs(lat) > 0.001 && fabs(lon) > 0.001) {
        NSDictionary *gpsDict = @{
          @"lat": @(lat),
          @"lon": @(lon),
          @"spd": @([params[@"spd"] doubleValue]),
          @"crs": @([params[@"crs"] doubleValue]),
          @"acc": @([params[@"acc"] doubleValue]),
          @"at": @([[NSDate date] timeIntervalSince1970])
        };
        [gpsDict writeToFile:@"/var/mobile/codex-car/phone-gps.plist" atomically:YES];
        notify_post("com.codex.trd.mobile.gps");
      }
      bodyData = [@"{\"ok\":true}" dataUsingEncoding:NSUTF8StringEncoding];
    } else {
      bodyData = [kHUDHTML dataUsingEncoding:NSUTF8StringEncoding];
    }

    NSString *header = [NSString stringWithFormat:
      @"HTTP/1.1 200 OK\r\n"
      "Content-Type: %@\r\n"
      "Content-Length: %lu\r\n"
      "Cache-Control: no-store, no-cache, must-revalidate, max-age=0\r\n"
      "Pragma: no-cache\r\n"
      "Expires: 0\r\n"
      "Access-Control-Allow-Origin: *\r\n"
      "Connection: close\r\n\r\n",
      contentType, (unsigned long)bodyData.length];

    NSData *headerData = [header dataUsingEncoding:NSUTF8StringEncoding];
    if (sendAllBytes(clientFd, headerData.bytes, headerData.length) && bodyData.length > 0) {
      sendAllBytes(clientFd, bodyData.bytes, bodyData.length);
    }
    shutdown(clientFd, SHUT_WR);
    close(clientFd);
  }
}

static void startListenerOnPort(uint16_t port) {
  dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
    int srv = socket(AF_INET, SOCK_STREAM, 0);
    if (srv < 0) return;
    int yes = 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_ANY);
    addr.sin_port = htons(port);
    if (bind(srv, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
      close(srv);
      return;
    }
    if (listen(srv, 32) < 0) {
      close(srv);
      return;
    }
    while (1) {
      struct sockaddr_in cliAddr;
      socklen_t cliLen = sizeof(cliAddr);
      int cli = accept(srv, (struct sockaddr *)&cliAddr, &cliLen);
      if (cli < 0) continue;
      dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        handleClientSocket(cli);
      });
    }
  });
}

static BOOL getCurrentEn0IPv4(struct in_addr *outAddr) {
  struct ifaddrs *ifaddr = NULL;
  BOOL found = NO;
  if (getifaddrs(&ifaddr) == 0) {
    for (struct ifaddrs *ifa = ifaddr; ifa != NULL; ifa = ifa->ifa_next) {
      if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET || !ifa->ifa_name) continue;
      if (strcmp(ifa->ifa_name, "en0") == 0 || strcmp(ifa->ifa_name, "bridge100") == 0) {
        struct in_addr a = ((struct sockaddr_in *)ifa->ifa_addr)->sin_addr;
        uint32_t h = ntohl(a.s_addr);
        if (h != 0 && (h >> 16) != 0xA9FE && (h >> 24) != 127) {
          if (outAddr) *outAddr = a;
          found = YES;
          if (strcmp(ifa->ifa_name, "en0") == 0) break;
        }
      }
    }
    freeifaddrs(ifaddr);
  }
  return found;
}

static void dnssdRecordCallback(DNSServiceRef sdRef, DNSRecordRef RecordRef, DNSServiceFlags flags, DNSServiceErrorType errorCode, void *context) {
  // Callback required by DNSServiceRegisterRecord
}

static void startDynamicHostnameResponders(void) {
  // 1. Official Apple mDNSResponder registration for cardash.local (port 5353 owned by mDNSResponder)
  dispatch_queue_t mdnsQ = dispatch_queue_create("com.codex.trd.dnssd", DISPATCH_QUEUE_SERIAL);
  dispatch_async(mdnsQ, ^{
    __block DNSServiceRef sdConn = NULL;
    __block DNSRecordRef aRec = NULL;
    __block uint32_t registeredIP = 0;

    void (^syncDNSSD)(void) = ^{
      struct in_addr cur;
      if (!getCurrentEn0IPv4(&cur)) return;
      if (!sdConn) {
        if (DNSServiceCreateConnection(&sdConn) == kDNSServiceErr_NoError && sdConn) {
          DNSServiceSetDispatchQueue(sdConn, mdnsQ);
        } else {
          sdConn = NULL;
          return;
        }
      }
      if (!aRec) {
        DNSServiceErrorType err = DNSServiceRegisterRecord(
          sdConn, &aRec, kDNSServiceFlagsUnique, 0,
          "cardash.local.", kDNSServiceType_A, kDNSServiceClass_IN,
          4, &cur.s_addr, 120, dnssdRecordCallback, NULL
        );
        if (err != kDNSServiceErr_NoError) {
          err = DNSServiceRegisterRecord(
            sdConn, &aRec, kDNSServiceFlagsShared, 0,
            "cardash.local.", kDNSServiceType_A, kDNSServiceClass_IN,
            4, &cur.s_addr, 120, dnssdRecordCallback, NULL
          );
        }
        if (err == kDNSServiceErr_NoError) {
          registeredIP = cur.s_addr;
        } else {
          aRec = NULL;
        }
      } else if (cur.s_addr != registeredIP) {
        if (DNSServiceUpdateRecord(sdConn, aRec, 0, 4, &cur.s_addr, 120) == kDNSServiceErr_NoError) {
          registeredIP = cur.s_addr;
        } else {
          DNSServiceRefDeallocate(sdConn);
          sdConn = NULL;
          aRec = NULL;
          registeredIP = 0;
        }
      }
    };

    syncDNSSD();
    static int netTok = 0;
    notify_register_dispatch("com.codex.trd.network.changed", &netTok, mdnsQ, ^(int t){
      syncDNSSD();
    });
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, mdnsQ);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), 4 * NSEC_PER_SEC, 1 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, ^{ syncDNSSD(); });
    dispatch_resume(timer);
    // Retain timer forever in daemon lifetime
    static dispatch_source_t sKeepTimer;
    sKeepTimer = timer;
  });

  // 2. LLMNR Responder on UDP 224.0.0.252:5355 (for http://cardash/ on Windows & Android!)
  dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) return;
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
#ifdef SO_REUSEPORT
    setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, sizeof(yes));
#endif
    struct sockaddr_in baddr;
    memset(&baddr, 0, sizeof(baddr));
    baddr.sin_family = AF_INET;
    baddr.sin_addr.s_addr = htonl(INADDR_ANY);
    baddr.sin_port = htons(5355);
    if (bind(fd, (struct sockaddr *)&baddr, sizeof(baddr)) < 0) {
      close(fd);
      return;
    }
    __block uint32_t llmnrJoined = 0;
    void (^joinLLMNR)(void) = ^{
      struct in_addr c;
      if (!getCurrentEn0IPv4(&c) || c.s_addr == llmnrJoined) return;
      if (llmnrJoined != 0) {
        struct ip_mreq oldM = { .imr_multiaddr.s_addr = inet_addr("224.0.0.252"), .imr_interface.s_addr = llmnrJoined };
        setsockopt(fd, IPPROTO_IP, IP_DROP_MEMBERSHIP, &oldM, sizeof(oldM));
      }
      struct ip_mreq m = { .imr_multiaddr.s_addr = inet_addr("224.0.0.252"), .imr_interface = c };
      setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &m, sizeof(m));
      llmnrJoined = c.s_addr;
    };
    joinLLMNR();

    uint8_t rx[512];
    while (1) {
      struct sockaddr_in src;
      socklen_t slen = sizeof(src);
      ssize_t n = recvfrom(fd, rx, sizeof(rx), 0, (struct sockaddr *)&src, &slen);
      if (n < 18) continue;
      joinLLMNR();
      uint16_t flags = (uint16_t)((rx[2] << 8) | rx[3]);
      uint16_t qdc = (uint16_t)((rx[4] << 8) | rx[5]);
      if ((flags & 0x8000) != 0 || qdc != 1) continue;
      uint8_t l = rx[12];
      if (l == 0 || 13 + l + 5 > (size_t)n || rx[13 + l] != 0) continue;
      char name[64];
      if (l >= sizeof(name)) continue;
      for (uint8_t i = 0; i < l; i++) {
        char ch = (char)rx[13 + i];
        name[i] = (ch >= 'A' && ch <= 'Z') ? (char)(ch + 32) : ch;
      }
      name[l] = '\0';
      size_t qend = 13 + l + 1;
      uint16_t qtype = (uint16_t)((rx[qend] << 8) | rx[qend + 1]);
      if ((strcmp(name, "cardash") == 0 || strcmp(name, "cardash.local") == 0) && (qtype == 1 || qtype == 255)) {
        struct in_addr cur;
        if (!getCurrentEn0IPv4(&cur)) continue;
        uint8_t resp[256];
        size_t qsecLen = (qend + 4) - 12;
        resp[0] = rx[0]; resp[1] = rx[1];
        resp[2] = 0x80; resp[3] = 0x00;
        resp[4] = 0x00; resp[5] = 0x01;
        resp[6] = 0x00; resp[7] = 0x01;
        resp[8] = 0x00; resp[9] = 0x00;
        resp[10] = 0x00; resp[11] = 0x00;
        memcpy(resp + 12, rx + 12, qsecLen);
        uint8_t *p = resp + 12 + qsecLen;
        *p++ = 0xC0; *p++ = 0x0C; // pointer to QNAME
        *p++ = 0x00; *p++ = 0x01; // TYPE A
        *p++ = 0x00; *p++ = 0x01; // CLASS IN
        *p++ = 0x00; *p++ = 0x00; *p++ = 0x00; *p++ = 0x1E; // TTL 30s
        *p++ = 0x00; *p++ = 0x04;
        memcpy(p, &cur.s_addr, 4);
        p += 4;
        sendto(fd, resp, (size_t)(p - resp), 0, (struct sockaddr *)&src, slen);
      }
    }
  });
}

static BOOL postTelegramMessage(NSString *token, NSString *chatId, NSString *text) {
  if (!token.length || !chatId.length || !text.length) return NO;
  NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.telegram.org/bot%@/sendMessage", token]];
  if (!u) return NO;
  NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:6.0];
  req.HTTPMethod = @"POST";
  [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  NSDictionary *kb = @{
    @"keyboard": @[
      @[@{@"text": @"🚗 สถานะรถสด"}, @{@"text": @"📊 สรุปค่าน้ำมัน"}],
      @[@{@"text": @"🛠️ เช็กระยะรถ"}]
    ],
    @"resize_keyboard": @YES
  };
  NSDictionary *body = @{@"chat_id": chatId, @"text": text, @"reply_markup": kb};
  req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
  dispatch_semaphore_t sem = dispatch_semaphore_create(0);
  __block BOOL ok = NO;
  [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e){
    if (d.length > 0 && !e) {
      NSDictionary *jr = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
      ok = [jr[@"ok"] boolValue];
    }
    dispatch_semaphore_signal(sem);
  }] resume];
  dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.5 * NSEC_PER_SEC)));
  return ok;
}

static NSString *tryAutoDiscoverTelegramChatId(NSString *token) {
  if (!token.length) return nil;
  NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.telegram.org/bot%@/getUpdates?limit=10&timeout=0", token]];
  if (!u) return nil;
  dispatch_semaphore_t sem = dispatch_semaphore_create(0);
  __block NSString *foundChat = nil;
  __block NSInteger lastUpdId = 0;
  [[[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *e){
    if (d.length > 0 && !e) {
      NSDictionary *jr = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
      NSArray *res = [jr[@"result"] isKindOfClass:[NSArray class]] ? jr[@"result"] : @[];
      for (NSDictionary *upd in res) {
        if (![upd isKindOfClass:[NSDictionary class]]) continue;
        NSInteger uid = [upd[@"update_id"] integerValue];
        if (uid > lastUpdId) lastUpdId = uid;
        NSDictionary *msg = [upd[@"message"] isKindOfClass:[NSDictionary class]] ? upd[@"message"] : nil;
        NSDictionary *chat = [msg[@"chat"] isKindOfClass:[NSDictionary class]] ? msg[@"chat"] : nil;
        if (chat[@"id"]) foundChat = [NSString stringWithFormat:@"%@", chat[@"id"]];
      }
    }
    dispatch_semaphore_signal(sem);
  }] resume];
  dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)));
  if (foundChat.length > 0) {
    NSMutableDictionary *cfg = [[NSDictionary dictionaryWithContentsOfFile:kTelegramCfgPath] mutableCopy] ?: [NSMutableDictionary dictionary];
    cfg[@"chatId"] = foundChat;
    if (lastUpdId > 0) cfg[@"offset"] = @(lastUpdId + 1);
    [cfg writeToFile:kTelegramCfgPath atomically:YES];
  }
  return foundChat;
}

static NSString *formatPriusReportText(NSString *kind) {
  NSDictionary *live = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/hud-live.plist"] ?: @{};
  NSDictionary *ch = [NSJSONSerialization JSONObjectWithData:[buildCarHealthJSON(@{}) dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] ?: @{};
  double lat = [live[@"lat"] doubleValue];
  double lon = [live[@"lon"] doubleValue];
  NSString *mapUrl = (fabs(lat) > 0.5 && fabs(lon) > 0.5) ? [NSString stringWithFormat:@"\n📍 พิกัดรถ: https://maps.google.com/?q=%.6f,%.6f", lat, lon] : @"";

  struct in_addr curIpA;
  NSString *ipLine = getCurrentEn0IPv4(&curIpA) ? [NSString stringWithFormat:@"\n🌐 รีโมตมือถือ: http://%s (หรือ http://cardash.local)", inet_ntoa(curIpA)] : @"";
  if ([kind isEqualToString:@"trips"]) {
    NSMutableString *ms = [NSMutableString stringWithFormat:
      @"📊 สรุปค่าน้ำมัน & การเดินทาง (30 วัน)\n"
      "• ระยะทางรวม: %.1f กม. (%ld ทริป)\n"
      "• ค่าน้ำมันคำนวณตามทริป: ฿%.0f (%.1f ลิตร)\n"
      "• บิลเติมน้ำมันจริง (30 วัน): ฿%.0f (%.2f ลิตร • %ld ครั้ง)\n"
      "• ประหยัดเฉลี่ย: %@ km/L (%@ • %@ ฿/L)\n",
      [ch[@"sum30Km"] doubleValue], (long)[ch[@"sum30Trips"] integerValue],
      [ch[@"sum30Cost"] doubleValue], [ch[@"sum30Fuel"] doubleValue],
      [ch[@"refuel30Baht"] doubleValue], [ch[@"refuel30Liters"] doubleValue], (long)[ch[@"refuel30Count"] integerValue],
      ch[@"avgKmL"] ?: @"--", ch[@"fuelType"] ?: @"แก๊สโซฮอล์ 95", ch[@"fuelPrice"] ?: @"30.50"];
    NSArray *rfs = [ch[@"refuels"] isKindOfClass:[NSArray class]] ? ch[@"refuels"] : @[];
    for (NSUInteger i = 0; i < MIN((NSUInteger)3, rfs.count); i++) {
      NSDictionary *rf = rfs[i];
      [ms appendFormat:@"⛽ %@ [%@]: ฿%.0f (%.2fL @ %.2f)\n", rf[@"date"], rf[@"ftype"] ?: @"น้ำมัน", [rf[@"baht"] doubleValue], [rf[@"liters"] doubleValue], [rf[@"ppl"] doubleValue]];
    }
    NSArray *days = [ch[@"days"] isKindOfClass:[NSArray class]] ? ch[@"days"] : @[];
    for (NSUInteger i = 0; i < MIN((NSUInteger)5, days.count); i++) {
      NSDictionary *dy = days[i];
      [ms appendFormat:@"📅 %@: %.1f กม. • ฿%.0f\n", dy[@"date"], [dy[@"km"] doubleValue], [dy[@"cost"] doubleValue]];
    }
    return ms;
  }
  if ([kind isEqualToString:@"maint"]) {
    double curOdo = [ch[@"currentOdo"] doubleValue];
    NSMutableString *ms = [NSMutableString stringWithFormat:@"🛠️ เช็กระยะ PRIUS TRD (ไมล์ %.0f กม.)\n", curOdo];
    for (NSDictionary *m in (ch[@"maint"] ?: @[])) {
      double used = MAX(0.0, curOdo - [m[@"lastOdo"] doubleValue]);
      double rem = MAX(0.0, [m[@"interval"] doubleValue] - used);
      [ms appendFormat:@"• %@: เหลืออีก %.0f กม.\n", m[@"title"], rem];
    }
    return ms;
  }
  NSDictionary *pmu = readIPadPMUPowerSnapshot();
  NSInteger ipPct = [pmu[@"pct"] integerValue] > 0 ? [pmu[@"pct"] integerValue] : [live[@"ipadPct"] integerValue];
  NSString *ipSt = ([pmu[@"state"] isKindOfClass:[NSString class]] && ![pmu[@"state"] isEqualToString:@"--"]) ? pmu[@"state"] : (live[@"ipadState"] ?: @"--");
  double tripSec = [live[@"tripSec"] doubleValue];
  if (tripSec <= 0.0) {
    NSDictionary *cdPrefs = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/Library/Preferences/com.codex.cardash.plist"];
    NSDictionary *slot0 = [cdPrefs[@"TRDTripSlot_0"] isKindOfClass:[NSDictionary class]] ? cdPrefs[@"TRDTripSlot_0"] : nil;
    if (slot0) tripSec = [slot0[@"sec"] doubleValue];
  }
  NSInteger totalMin = (tripSec > 0.0 && tripSec < 60.0) ? 1 : (NSInteger)llround(tripSec / 60.0);
  NSString *baseDurStr = (totalMin >= 60)
    ? ((totalMin % 60 > 0)
        ? [NSString stringWithFormat:@"%ld ชม. %ld นาที", (long)(totalMin / 60), (long)(totalMin % 60)]
        : [NSString stringWithFormat:@"%ld ชม.", (long)(totalMin / 60)])
    : [NSString stringWithFormat:@"%ld นาที", (long)MAX(0, totalMin)];
  NSString *startClk = [live[@"startClock"] isKindOfClass:[NSString class]] ? live[@"startClock"] : @"";
  NSString *durStr = startClk.length
    ? [NSString stringWithFormat:@"%@ • สตาร์ท %@ น.", baseDurStr, startClk]
    : baseDurStr;
  NSString *hdr = [kind isEqualToString:@"park"] ? @"🏁 สรุปทริปหลังจอดรถ PRIUS TRD" : @"🚗 สถานะ PRIUS TRD ล่าสุด";
  return [NSString stringWithFormat:
    @"%@\n"
    "• ทริปนี้: %@ (%@) • ค่าน้ำมัน ฿%@ (%@ km/L)\n"
    "• แบตไฮบริด: SOC %@%% • ΔV %@V • %@°C (พัดลม %@)\n"
    "• เครื่องยนต์: %@°C • INV %@°C • แบต 12V %@V\n"
    "• จอ iPad: แบต %ld%% • %@V • %@°C (%@)\n"
    "• น้ำมันคงเหลือ: %@ L (วิ่งได้ ~%@ กม.)%@%@",
    hdr,
    live[@"trip"] ?: @"0.0 KM", durStr, live[@"fuelCost"] ?: @"0.0", live[@"kmPerL"] ?: @"--",
    live[@"soc"] ?: @"--", live[@"hvDeltaV"] ?: @"0.00", live[@"hvC"] ?: @"--", live[@"fan"] ?: @"AUTO",
    live[@"ect"] ?: @"--", live[@"invC"] ?: @"--", live[@"aux12v"] ?: @"--",
    (long)ipPct, pmu[@"v"] ?: @"--", pmu[@"c"] ?: @"--", ipSt,
    live[@"fuelL"] ?: @"--", live[@"rangeKm"] ?: @"--", ipLine, mapUrl];
}

static BOOL sendTelegramSummaryPush(NSString *kind) {
  NSDictionary *cfg = [NSDictionary dictionaryWithContentsOfFile:kTelegramCfgPath];
  NSString *token = [cfg[@"token"] isKindOfClass:[NSString class]] ? cfg[@"token"] : @"";
  if (!token.length) return NO;
  NSString *chatId = [cfg[@"chatId"] isKindOfClass:[NSString class]] ? cfg[@"chatId"] : @"";
  if (!chatId.length) chatId = tryAutoDiscoverTelegramChatId(token);
  if (!chatId.length) return NO;
  return postTelegramMessage(token, chatId, formatPriusReportText(kind ?: @"status"));
}

static void startTelegramNotifierService(void) {
  static int sParkTok = 0;
  notify_register_dispatch("com.codex.trd.telegram.park", &sParkTok, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(int t){
    sendTelegramSummaryPush(@"park");
  });
  dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
    while (1) {
      @autoreleasepool {
        NSDictionary *pwr = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/sb-power-state.plist"];
        if (pwr && pwr[@"screenIsOn"] && ![pwr[@"screenIsOn"] boolValue]) {
          sleep(12);
          continue;
        }
        NSDictionary *cfg = [NSDictionary dictionaryWithContentsOfFile:kTelegramCfgPath];
        NSString *token = [cfg[@"token"] isKindOfClass:[NSString class]] ? cfg[@"token"] : @"";
        if (!token.length) {
          sleep(15);
          continue;
        }
        NSString *savedChat = [cfg[@"chatId"] isKindOfClass:[NSString class]] ? cfg[@"chatId"] : @"";
        NSInteger offset = [cfg[@"offset"] integerValue];
        NSString *uStr = [NSString stringWithFormat:@"https://api.telegram.org/bot%@/getUpdates?offset=%ld&timeout=10", token, (long)offset];
        NSURL *u = [NSURL URLWithString:uStr];
        if (u) {
          dispatch_semaphore_t sem = dispatch_semaphore_create(0);
          __block NSData *respData = nil;
          [[[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *e){
            respData = d;
            dispatch_semaphore_signal(sem);
          }] resume];
          dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(13.0 * NSEC_PER_SEC)));
          if (respData.length > 0) {
            NSDictionary *jr = [NSJSONSerialization JSONObjectWithData:respData options:0 error:nil];
            NSArray *res = [jr[@"result"] isKindOfClass:[NSArray class]] ? jr[@"result"] : @[];
            if (res.count > 0) {
              NSMutableDictionary *mut = [cfg mutableCopy] ?: [NSMutableDictionary dictionary];
              for (NSDictionary *upd in res) {
                if (![upd isKindOfClass:[NSDictionary class]]) continue;
                NSInteger uid = [upd[@"update_id"] integerValue];
                if (uid >= offset) offset = uid + 1;
                NSDictionary *msg = [upd[@"message"] isKindOfClass:[NSDictionary class]] ? upd[@"message"] : nil;
                NSDictionary *chat = [msg[@"chat"] isKindOfClass:[NSDictionary class]] ? msg[@"chat"] : nil;
                NSString *cid = chat[@"id"] ? [NSString stringWithFormat:@"%@", chat[@"id"]] : @"";
                if (!cid.length) continue;
                if (!savedChat.length) {
                  savedChat = cid;
                  mut[@"chatId"] = cid;
                }
                if (![cid isEqualToString:savedChat]) continue;
                NSString *txt = [msg[@"text"] isKindOfClass:[NSString class]] ? msg[@"text"] : @"";
                if ([txt hasPrefix:@"/start"]) {
                  postTelegramMessage(token, cid, [@"✅ เชื่อมต่อ PRIUS TRD CarDash สำเร็จ!\nระบบจะส่งสรุปทริปและพิกัดจุดจอดให้อัตโนมัติเมื่อดับเครื่อง หรือกดปุ่มด้านล่างดูข้อมูลได้ตลอดเวลาครับ\n\n" stringByAppendingString:formatPriusReportText(@"status")]);
                } else if ([txt containsString:@"ค่าน้ำมัน"] || [txt hasPrefix:@"/trips"]) {
                  postTelegramMessage(token, cid, formatPriusReportText(@"trips"));
                } else if ([txt containsString:@"เช็กระยะ"] || [txt hasPrefix:@"/maint"]) {
                  postTelegramMessage(token, cid, formatPriusReportText(@"maint"));
                } else if ([txt containsString:@"maps.app.goo.gl"] || [txt containsString:@"google.com/maps"]) {
                  NSDictionary *cmdDict = @{@"token": [NSUUID UUID].UUIDString ?: @"tg", @"action": @"nav", @"value": txt, @"mode": @"carplay", @"autoStart": @YES, @"at": @([[NSDate date] timeIntervalSince1970])};
                  [cmdDict writeToFile:@"/var/mobile/codex-car/mobile-cmd.plist" atomically:YES];
                  notify_post("com.codex.trd.mobile.cmd");
                  notify_post("com.codex.trd.launch.cardash");
                  postTelegramMessage(token, cid, @"📍 ส่งลิงก์ Google Maps ขึ้นจอ CarDash เริ่มนำทางแล้วครับ!");
                } else {
                  postTelegramMessage(token, cid, formatPriusReportText(@"status"));
                }
              }
              mut[@"offset"] = @(offset);
              [mut writeToFile:kTelegramCfgPath atomically:YES];
            }
          }
        }
      }
      sleep(3);
    }
  });
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    signal(SIGPIPE, SIG_IGN);
    signal(SIGCHLD, SIG_IGN);
    startListenerOnPort(80);
    startListenerOnPort(8080);
    startListenerOnPort(8088);
    startDynamicHostnameResponders();
    startTelegramNotifierService();
    NSNetService *bonjour = [[NSNetService alloc] initWithDomain:@"local." type:@"_http._tcp." name:@"cardash" port:80];
    [bonjour scheduleInRunLoop:[NSRunLoop mainRunLoop] forMode:NSDefaultRunLoopMode];
    [bonjour publish];
    [[NSRunLoop mainRunLoop] run];
  }
  return 0;
}
