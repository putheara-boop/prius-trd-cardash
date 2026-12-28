#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <unistd.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <notify.h>

@interface UIApplication (TRDiOS10OpenURL)
- (void)openURL:(NSURL *)url options:(NSDictionary *)options completionHandler:(void (^)(BOOL success))completion;
@end
static NSString *const Arm=@"/var/mobile/codex-car/browse-return.plist";
static NSString *const Log=@"/var/mobile/codex-car/browse-return-state.plist";
static NSString *const VoiceSearchPlist=@"/var/mobile/codex-car/voice-search.plist";
static NSString *const VoiceSearchLog=@"/var/mobile/codex-car/voice-search-state.plist";

@protocol TRDLTYouTubeClient <NSObject>
+(instancetype)sharedClient;
-(void)searchVideosWithQuery:(NSString *)query completion:(void (^)(NSArray *tracks, NSError *error))completion;
-(void)invalidateCachedStreamURLForVideo:(NSString *)videoId;
-(void)streamURLForVideo:(NSString *)videoId completion:(void (^)(NSString *streamURL, BOOL muxedStream, NSInteger audioBitrateKbps, NSError *error))completion;
@end
@protocol TRDLTPlayerController <NSObject>
+(instancetype)sharedController;
-(void)playQueue:(NSArray *)tracks atIndex:(NSInteger)index;
-(BOOL)isPlaying;
-(double)currentTime;
-(void)downloadAndPlayURL:(NSString *)urlString videoId:(NSString *)videoId;
-(void)processPendingResourceRequestsOnStreamQueue;
-(void)startProgressiveAVPlayer;
-(void)showError:(NSError *)error;
@end

@interface TRDFloatingHome: UIButton <UIGestureRecognizerDelegate>
+(void)installIfNeeded;
+(void)goHome;
+(void)onGesture:(UIGestureRecognizer *)g;
+(void)openYTAudioMenu;
@end
static void TRDPresentYTAudioTrackSelector(void);
static void TRDInstallYTAudioPillOnWindow(UIWindow *window, CGRect homeFrame);

@implementation TRDFloatingHome
static CFAbsoluteTime gTRDLastGoHomeAt = 0;
static const void *kTRDGesturesInstalledKey = &kTRDGesturesInstalledKey;

+(void)goHome{
 dispatch_async(dispatch_get_main_queue(),^{
  CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
  if(now - gTRDLastGoHomeAt < 0.55) return;
  gTRDLastGoHomeAt = now;
  NSURL *dashURL = [NSURL URLWithString:@"cardash://home"];
  UIApplication *app = [UIApplication sharedApplication];
  if(dashURL && [app respondsToSelector:@selector(openURL:options:completionHandler:)]){
   [app openURL:dashURL options:@{} completionHandler:^(BOOL success){
    if(!success){
     notify_post("com.codex.trd.launch.cardash");
    }
   }];
  } else if(dashURL){
   [app openURL:dashURL];
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   if([UIApplication sharedApplication].applicationState == UIApplicationStateActive){
    notify_post("com.codex.trd.launch.cardash");
   }
  });
 });
}
-(void)goHome{
 [[self class] goHome];
}
+(void)onGesture:(UIGestureRecognizer *)g{
 if([g isKindOfClass:[UIScreenEdgePanGestureRecognizer class]]){
  UIScreenEdgePanGestureRecognizer *ep = (UIScreenEdgePanGestureRecognizer *)g;
  CGPoint trans = [ep translationInView:ep.view];
  if(ep.state == UIGestureRecognizerStateEnded ||
     (ep.state == UIGestureRecognizerStateChanged && fabs(trans.x) >= 24.0)){
   [self goHome];
  }
 } else if([g isKindOfClass:[UISwipeGestureRecognizer class]]){
  if(g.state==UIGestureRecognizerStateRecognized){
   [self goHome];
  }
 }
}
+(BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g{
 NSString *bid = NSBundle.mainBundle.bundleIdentifier ?: @"";
 // Inside YouTube opened from Home, disable accidental 1-finger swipe-to-home so watching videos never bounces out!
 if([bid isEqualToString:@"com.himais0giiiin.ytnine"] || [bid isEqualToString:@"com.google.ios.youtube"]){
  if([g isKindOfClass:[UISwipeGestureRecognizer class]]) return NO;
 }
 if([g isKindOfClass:[UISwipeGestureRecognizer class]]){
  UISwipeGestureRecognizer *sw = (UISwipeGestureRecognizer *)g;
  if(sw.numberOfTouchesRequired == 1 && sw.view){
   CGPoint pt = [sw locationInView:sw.view];
   CGFloat w = sw.view.bounds.size.width;
   BOOL inSideZone = (pt.x <= 140.0 || pt.x >= (w - 140.0));
   UIView *hit = [sw.view hitTest:pt withEvent:nil];
   for(UIView *v = hit; v && v != sw.view; v = v.superview){
    if([v isKindOfClass:[UISlider class]] || [NSStringFromClass([v class]) containsString:@"Scrubber"]){
     return inSideZone;
    }
    if([v isKindOfClass:[UIScrollView class]]){
     UIScrollView *sv = (UIScrollView *)v;
     if(sv.contentSize.width > sv.bounds.size.width + 24.0){
      return inSideZone;
     }
    }
   }
  }
 }
 return YES;
}
+(BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer{
 return YES;
}
+(void)attachGesturesToWindow:(UIWindow *)window{
 if(!window)return;
 if([objc_getAssociatedObject(window, kTRDGesturesInstalledKey) boolValue])return;
 objc_setAssociatedObject(window, kTRDGesturesInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

 // 1. Edge Pan Left (ปัดขวาจากขอบซ้ายเข้ามา)
 UIScreenEdgePanGestureRecognizer *edgeLeft=[[UIScreenEdgePanGestureRecognizer alloc]initWithTarget:[TRDFloatingHome class] action:@selector(onGesture:)];
 edgeLeft.edges=UIRectEdgeLeft;
 edgeLeft.cancelsTouchesInView=NO;
 edgeLeft.delegate=(id<UIGestureRecognizerDelegate>)[TRDFloatingHome class];
 [window addGestureRecognizer:edgeLeft];

 // 2. Edge Pan Right (ปัดซ้ายจากขอบขวาเข้ามา)
 UIScreenEdgePanGestureRecognizer *edgeRight=[[UIScreenEdgePanGestureRecognizer alloc]initWithTarget:[TRDFloatingHome class] action:@selector(onGesture:)];
 edgeRight.edges=UIRectEdgeRight;
 edgeRight.cancelsTouchesInView=NO;
 edgeRight.delegate=(id<UIGestureRecognizerDelegate>)[TRDFloatingHome class];
 [window addGestureRecognizer:edgeRight];

 // 3. One-Finger Swipe Left & Right (1 นิ้วปัดซ้าย / ปัดขวา กลับเข้า Dashboard)
 UISwipeGestureRecognizer *swipe1Left=[[UISwipeGestureRecognizer alloc]initWithTarget:[TRDFloatingHome class] action:@selector(onGesture:)];
 swipe1Left.numberOfTouchesRequired=1;
 swipe1Left.direction=UISwipeGestureRecognizerDirectionLeft;
 swipe1Left.cancelsTouchesInView=NO;
 swipe1Left.delegate=(id<UIGestureRecognizerDelegate>)[TRDFloatingHome class];
 [window addGestureRecognizer:swipe1Left];

 UISwipeGestureRecognizer *swipe1Right=[[UISwipeGestureRecognizer alloc]initWithTarget:[TRDFloatingHome class] action:@selector(onGesture:)];
 swipe1Right.numberOfTouchesRequired=1;
 swipe1Right.direction=UISwipeGestureRecognizerDirectionRight;
 swipe1Right.cancelsTouchesInView=NO;
 swipe1Right.delegate=(id<UIGestureRecognizerDelegate>)[TRDFloatingHome class];
 [window addGestureRecognizer:swipe1Right];

 // 4. Two-Finger Swipe Down / Left / Right (2 นิ้วปัดเป็นทางลัดเสริมทุกจุดบนหน้าจอ)
 UISwipeGestureRecognizer *swipe2Down=[[UISwipeGestureRecognizer alloc]initWithTarget:[TRDFloatingHome class] action:@selector(onGesture:)];
 swipe2Down.numberOfTouchesRequired=2;
 swipe2Down.direction=UISwipeGestureRecognizerDirectionDown;
 swipe2Down.cancelsTouchesInView=NO;
 swipe2Down.delegate=(id<UIGestureRecognizerDelegate>)[TRDFloatingHome class];
 [window addGestureRecognizer:swipe2Down];

 UISwipeGestureRecognizer *swipe2Left=[[UISwipeGestureRecognizer alloc]initWithTarget:[TRDFloatingHome class] action:@selector(onGesture:)];
 swipe2Left.numberOfTouchesRequired=2;
 swipe2Left.direction=UISwipeGestureRecognizerDirectionLeft;
 swipe2Left.cancelsTouchesInView=NO;
 swipe2Left.delegate=(id<UIGestureRecognizerDelegate>)[TRDFloatingHome class];
 [window addGestureRecognizer:swipe2Left];

 UISwipeGestureRecognizer *swipe2Right=[[UISwipeGestureRecognizer alloc]initWithTarget:[TRDFloatingHome class] action:@selector(onGesture:)];
 swipe2Right.numberOfTouchesRequired=2;
 swipe2Right.direction=UISwipeGestureRecognizerDirectionRight;
 swipe2Right.cancelsTouchesInView=NO;
 swipe2Right.delegate=(id<UIGestureRecognizerDelegate>)[TRDFloatingHome class];
 [window addGestureRecognizer:swipe2Right];
}
+(void)installIfNeeded{
 dispatch_async(dispatch_get_main_queue(),^{
  UIWindow *window=[UIApplication sharedApplication].keyWindow;
  if(!window || window.windowLevel > UIWindowLevelNormal){
   for(UIWindow *w in [UIApplication sharedApplication].windows){
    if(w.windowLevel == UIWindowLevelNormal && ([w class]==[UIWindow class]||w.rootViewController)){window=w;break;}
   }
  }
  if(!window)return;

  [self attachGesturesToWindow:window];

  static TRDFloatingHome *btn;
  if(!btn){
   btn=[TRDFloatingHome buttonWithType:UIButtonTypeCustom];
   CGRect screen = window.bounds;
   CGFloat sw = screen.size.width;
   CGFloat sh = screen.size.height;
   NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
   CGFloat bx = [ud objectForKey:@"TRDFloatingHomeX"] ? [ud floatForKey:@"TRDFloatingHomeX"] : (sw - 134);
   CGFloat by = [ud objectForKey:@"TRDFloatingHomeY"] ? [ud floatForKey:@"TRDFloatingHomeY"] : (sh - 108);
   btn.frame=CGRectMake(bx, by, 122, 42);
   btn.backgroundColor=[UIColor colorWithRed:.08 green:.02 blue:.04 alpha:0.94];
   btn.layer.cornerRadius=21;
   btn.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin|UIViewAutoresizingFlexibleTopMargin;
   btn.layer.borderWidth=1.5;
   btn.layer.borderColor=[UIColor colorWithRed:1.0 green:.20 blue:.26 alpha:0.92].CGColor;
   btn.layer.shadowColor=[UIColor blackColor].CGColor;
   btn.layer.shadowOpacity=0.65;
   btn.layer.shadowRadius=6;
   btn.layer.shadowOffset=CGSizeMake(0,2);
   btn.layer.zPosition=99999;
   [btn setTitle:@"\xE2\x80\xB9 DASHBOARD" forState:UIControlStateNormal];
   [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
   btn.titleLabel.font=[UIFont boldSystemFontOfSize:13.5];
   btn.accessibilityLabel=@"Return to TRD dashboard";btn.accessibilityIdentifier=@"trd.return.home";
   [btn addTarget:btn action:@selector(goHome) forControlEvents:UIControlEventTouchUpInside];

   // Allow left/right swipe directly on the shortcut button too; hold 0.30s to reposition it cleanly.
   UISwipeGestureRecognizer *btnSwL=[[UISwipeGestureRecognizer alloc]initWithTarget:btn action:@selector(goHome)];
   btnSwL.direction=UISwipeGestureRecognizerDirectionLeft;
   [btn addGestureRecognizer:btnSwL];
   UISwipeGestureRecognizer *btnSwR=[[UISwipeGestureRecognizer alloc]initWithTarget:btn action:@selector(goHome)];
   btnSwR.direction=UISwipeGestureRecognizerDirectionRight;
   [btn addGestureRecognizer:btnSwR];

   UILongPressGestureRecognizer *holdDrag=[[UILongPressGestureRecognizer alloc]initWithTarget:btn action:@selector(dragged:)];
   holdDrag.minimumPressDuration=0.30;
   [btn addGestureRecognizer:holdDrag];
  }
  btn.hidden=NO;
  if(btn.superview!=window)[window addSubview:btn];
  CGRect frame=btn.frame;frame.origin.x=MAX(12,MIN(frame.origin.x,window.bounds.size.width-frame.size.width-12));frame.origin.y=MAX(24,MIN(frame.origin.y,window.bounds.size.height-frame.size.height-58));btn.frame=frame;
  [window bringSubviewToFront:btn];
   TRDInstallYTAudioPillOnWindow(window, btn.frame);
  });
 }
+(void)openYTAudioMenu{
 TRDPresentYTAudioTrackSelector();
}
-(void)dragged:(UILongPressGestureRecognizer *)p{
 if(!self.superview)return;
 static CGPoint grabOffset;
 CGPoint pt = [p locationInView:self.superview];
 if(p.state == UIGestureRecognizerStateBegan){
  grabOffset = CGPointMake(self.center.x - pt.x, self.center.y - pt.y);
  self.transform = CGAffineTransformMakeScale(1.06, 1.06);
 }else if(p.state == UIGestureRecognizerStateChanged){
  CGPoint c = CGPointMake(pt.x + grabOffset.x, pt.y + grabOffset.y);
  CGRect bounds=self.superview.bounds;
  CGFloat hw=self.bounds.size.width/2.0,hh=self.bounds.size.height/2.0;
  c.x=MAX(12+hw,MIN(bounds.size.width-hw-12,c.x));
  c.y=MAX(24+hh,MIN(bounds.size.height-hh-58,c.y));
  self.center=c;
 }else if(p.state == UIGestureRecognizerStateEnded || p.state == UIGestureRecognizerStateCancelled){
  self.transform = CGAffineTransformIdentity;
  NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
  [ud setFloat:self.frame.origin.x forKey:@"TRDFloatingHomeX"];
  [ud setFloat:self.frame.origin.y forKey:@"TRDFloatingHomeY"];
  [ud synchronize];
 }
}
@end

@interface NSObject(TRDBrowsePlayer)
-(id)player;
@end
@protocol TRDBrowseNinjaPlayer<NSObject>
-(BOOL)isPlaying;
-(double)currentTime;
-(NSInteger)currentIndex;
-(NSArray *)queue;
@end

@interface NSObject(TRDYTAudioProto)
-(NSInteger)itag;
-(NSInteger)height;
-(BOOL)progressive;
-(NSString *)videoId;
-(NSString *)mimeType;
-(NSString *)codec;
-(NSString *)audioTrackId;
-(NSString *)audioTrackName;
-(BOOL)audioIsDefault;
-(void)setAudioIsDefault:(BOOL)v;
-(BOOL)audioIsAutoDubbed;
-(void)setAudioIsAutoDubbed:(BOOL)v;
-(NSArray *)formats;
-(void)setFormats:(NSArray *)f;
-(id)watch;
-(id)currentFormat;
+(id)shared;
+(NSArray *)playableFormatsForWatch:(id)w;
-(void)purgeCache;
-(void)purgeQualityCache;
-(void)selectQualityFormat:(id)fmt;
+(id)itemWithTitle:(NSString *)title icon:(NSInteger)icon action:(void (^)(void))action;
-(void)setDetail:(NSString *)d;
-(NSString *)detail;
@end

static NSString *const kTRDYTAudioPrefPath = @"/var/mobile/codex-car/yt-audio-lang.plist";
static NSString *const kTRDYTAudioLivePath = @"/var/mobile/codex-car/yt-audio-tracks-live.plist";
static const void *kTRDRawFormatsKey = &kTRDRawFormatsKey;
static const void *kTRDOrigDefKey = &kTRDOrigDefKey;
static const void *kTRDOrigDubKey = &kTRDOrigDubKey;
static const void *kTRDAutoSwitchedVidKey = &kTRDAutoSwitchedVidKey;
static const void *kTRDMenuInjectedKey = &kTRDMenuInjectedKey;
static void (*orig_YTWatch_setFormats)(id, SEL, NSArray *) = NULL;
static void (*orig_YTMenuSheet_setItems)(id, SEL, NSArray *) = NULL;
static UIButton *gTRDYTAudioPill = nil;

static BOOL TRDIsCompatibleAudioFormat(id f){
 if(!f || ![f respondsToSelector:@selector(itag)]) return NO;
 if([f respondsToSelector:@selector(progressive)] && [f progressive]) return NO;
 NSInteger w = 0;
 @try { w = [[f valueForKey:@"width"] integerValue]; } @catch(NSException *e){}
 NSInteger h = [f respondsToSelector:@selector(height)] ? [f height] : 0;
 if(w > 0 || h > 0) return NO;
 NSInteger itag = [f itag];
 NSString *codec = ([f respondsToSelector:@selector(codec)] && [[f codec] isKindOfClass:[NSString class]]) ? [f codec] : @"";
 NSString *mime = ([f respondsToSelector:@selector(mimeType)] && [[f mimeType] isKindOfClass:[NSString class]]) ? [f mimeType] : @"";
 return (itag == 140 || itag == 139 || [codec.lowercaseString hasPrefix:@"mp4a"] || [mime.lowercaseString containsString:@"audio/mp4"]);
}

static void TRDSnapshotOrigAudioFlags(NSArray *formats){
 for(id f in formats){
  if(!TRDIsCompatibleAudioFormat(f)) continue;
  if(!objc_getAssociatedObject(f, kTRDOrigDefKey)){
   BOOL def = [f respondsToSelector:@selector(audioIsDefault)] ? [f audioIsDefault] : NO;
   BOOL dub = [f respondsToSelector:@selector(audioIsAutoDubbed)] ? [f audioIsAutoDubbed] : NO;
   objc_setAssociatedObject(f, kTRDOrigDefKey, @(def), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
   objc_setAssociatedObject(f, kTRDOrigDubKey, @(dub), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
 }
}

static NSString *TRDTrackKeyForFormat(id f){
 NSString *tid = ([f respondsToSelector:@selector(audioTrackId)] && [[f audioTrackId] isKindOfClass:[NSString class]]) ? [f audioTrackId] : @"";
 NSString *tnm = ([f respondsToSelector:@selector(audioTrackName)] && [[f audioTrackName] isKindOfClass:[NSString class]]) ? [f audioTrackName] : @"";
 if(tid.length > 0) return tid;
 if(tnm.length > 0) return tnm;
 return @"default";
}

static NSArray<NSDictionary *> *TRDAudioTracksForWatch(id watch){
 if(!watch) return @[];
 NSArray *raw = objc_getAssociatedObject(watch, kTRDRawFormatsKey);
 if(!raw && [watch respondsToSelector:@selector(formats)]){
  raw = [[watch formats] copy];
  if(raw.count > 0){
   TRDSnapshotOrigAudioFlags(raw);
   objc_setAssociatedObject(watch, kTRDRawFormatsKey, raw, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
 }
 if(!raw.count) return @[];
 NSMutableOrderedSet *keys = [NSMutableOrderedSet orderedSet];
 NSMutableDictionary *meta = [NSMutableDictionary dictionary];
 for(id f in raw){
  if(!TRDIsCompatibleAudioFormat(f)) continue;
  NSString *k = TRDTrackKeyForFormat(f);
  NSString *tid = ([f respondsToSelector:@selector(audioTrackId)] && [[f audioTrackId] isKindOfClass:[NSString class]]) ? [f audioTrackId] : @"";
  NSString *tnm = ([f respondsToSelector:@selector(audioTrackName)] && [[f audioTrackName] isKindOfClass:[NSString class]]) ? [f audioTrackName] : @"";
  BOOL origDef = [objc_getAssociatedObject(f, kTRDOrigDefKey) boolValue];
  BOOL origDub = [objc_getAssociatedObject(f, kTRDOrigDubKey) boolValue];
  if(![keys containsObject:k]){
   [keys addObject:k];
   NSString *disp = tnm.length ? tnm : (tid.length ? tid : @"เสียงต้นฉบับ (Original)");
   meta[k] = @{@"key": k, @"id": tid, @"name": disp, @"origDefault": @(origDef), @"autoDub": @(origDub)};
  }
 }
 NSMutableArray *sorted = [NSMutableArray array];
 BOOL anyExplicitOriginal = NO;
 for(NSString *k in keys){
  NSDictionary *m = meta[k];
  NSString *nmLow = [m[@"name"] lowercaseString] ?: @"";
  if([nmLow containsString:@"original"] || [m[@"name"] containsString:@"ต้นฉบับ"]) anyExplicitOriginal = YES;
 }
 for(NSString *k in keys){
  NSMutableDictionary *m = [meta[k] mutableCopy];
  NSString *nmLow = [m[@"name"] lowercaseString] ?: @"";
  BOOL isTrueOrig = anyExplicitOriginal
   ? ([nmLow containsString:@"original"] || [m[@"name"] containsString:@"ต้นฉบับ"])
   : ([m[@"origDefault"] boolValue] && ![m[@"autoDub"] boolValue]);
  m[@"isOrig"] = @(isTrueOrig);
  [sorted addObject:m];
 }
 [sorted sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b){
  BOOL aOrig = [a[@"isOrig"] boolValue];
  BOOL bOrig = [b[@"isOrig"] boolValue];
  if(aOrig != bOrig) return aOrig ? NSOrderedAscending : NSOrderedDescending;
  BOOL aTh = [[a[@"id"] lowercaseString] hasPrefix:@"th"] || [[a[@"name"] lowercaseString] containsString:@"thai"] || [a[@"name"] containsString:@"ไทย"];
  BOOL bTh = [[b[@"id"] lowercaseString] hasPrefix:@"th"] || [[b[@"name"] lowercaseString] containsString:@"thai"] || [b[@"name"] containsString:@"ไทย"];
  if(aTh != bTh) return aTh ? NSOrderedAscending : NSOrderedDescending;
  return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
 }];
 return sorted;
}

static BOOL TRDTrackMatchesLang(NSDictionary *tr, NSString *lang){
 if(!lang.length || [lang isEqualToString:@"orig"]){
  return [tr[@"isOrig"] boolValue];
 }
 NSString *tid = [tr[@"id"] lowercaseString] ?: @"";
 NSString *nm = [tr[@"name"] lowercaseString] ?: @"";
 if([lang isEqualToString:@"th"]){
  return [tid hasPrefix:@"th"] || [nm containsString:@"thai"] || [tr[@"name"] containsString:@"ไทย"];
 }
 if([lang isEqualToString:@"en"]){
  return [tid hasPrefix:@"en"] || [nm containsString:@"english"] || [tr[@"name"] containsString:@"อังกฤษ"];
 }
 return [tid hasPrefix:lang.lowercaseString] || [nm containsString:lang.lowercaseString];
}

static UIViewController *TRDFindVCOfClass(UIViewController *vc, Class targetCls){
 if(!vc) return nil;
 if([vc isKindOfClass:targetCls]) return vc;
 if(vc.presentedViewController){
  UIViewController *found = TRDFindVCOfClass(vc.presentedViewController, targetCls);
  if(found) return found;
 }
 if([vc isKindOfClass:[UINavigationController class]]){
  for(UIViewController *c in ((UINavigationController *)vc).viewControllers.reverseObjectEnumerator){
   UIViewController *found = TRDFindVCOfClass(c, targetCls);
   if(found) return found;
  }
 }
 if([vc isKindOfClass:[UITabBarController class]]){
  UIViewController *sel = ((UITabBarController *)vc).selectedViewController;
  UIViewController *found = TRDFindVCOfClass(sel, targetCls);
  if(found) return found;
 }
 for(UIViewController *child in vc.childViewControllers){
  UIViewController *found = TRDFindVCOfClass(child, targetCls);
  if(found) return found;
 }
 return nil;
}

static UIViewController *TRDFindViewResponderVC(UIView *v, Class targetCls){
 for(UIResponder *r = v; r; r = [r nextResponder]){
  if([r isKindOfClass:targetCls]) return (UIViewController *)r;
 }
 for(UIView *sub in v.subviews){
  UIViewController *f = TRDFindViewResponderVC(sub, targetCls);
  if(f) return f;
 }
 return nil;
}

static UIViewController *TRDFindActiveYTPlayerVC(void){
 Class pvcCls = NSClassFromString(@"YTPlayerViewController");
 if(!pvcCls) return nil;
 for(UIWindow *w in [UIApplication sharedApplication].windows){
  UIViewController *f = TRDFindVCOfClass(w.rootViewController, pvcCls);
  if(f) return f;
  f = TRDFindViewResponderVC(w, pvcCls);
  if(f) return f;
 }
 return nil;
}

static void TRDShowYTToast(NSString *msg){
 dispatch_async(dispatch_get_main_queue(), ^{
  UIWindow *w = [UIApplication sharedApplication].keyWindow;
  if(!w) return;
  UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake((w.bounds.size.width - 420)/2.0, 52, 420, 38)];
  lbl.backgroundColor = [UIColor colorWithRed:0.04 green:0.12 blue:0.20 alpha:0.94];
  lbl.textColor = [UIColor colorWithRed:0.45 green:1.0 blue:0.75 alpha:1.0];
  lbl.font = [UIFont boldSystemFontOfSize:13.5];
  lbl.textAlignment = NSTextAlignmentCenter;
  lbl.layer.cornerRadius = 19;
  lbl.layer.masksToBounds = YES;
  lbl.layer.borderWidth = 1.2;
  lbl.layer.borderColor = [UIColor colorWithRed:0.0 green:0.85 blue:1.0 alpha:0.75].CGColor;
  lbl.text = msg;
  lbl.layer.zPosition = 100005;
  [w addSubview:lbl];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   [UIView animateWithDuration:0.25 animations:^{ lbl.alpha = 0; } completion:^(BOOL fin){ [lbl removeFromSuperview]; }];
  });
 });
}

static void TRDUpdateYTAudioPillTitle(void){
 if(!gTRDYTAudioPill) return;
 NSDictionary *pref = [NSDictionary dictionaryWithContentsOfFile:kTRDYTAudioPrefPath];
 NSString *lang = [pref[@"lang"] isKindOfClass:[NSString class]] ? pref[@"lang"] : @"orig";
 NSString *title = @"🗣️ เสียงพากย์";
 if([lang isEqualToString:@"th"]) title = @"🇹🇭 พากย์ไทย";
 else if([lang isEqualToString:@"en"]) title = @"🇬🇧 เสียง EN";
 [gTRDYTAudioPill setTitle:title forState:UIControlStateNormal];
}

static void TRDInstallYTAudioPillOnWindow(UIWindow *window, CGRect homeFrame){
 if(![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.himais0giiiin.ytnine"] || !window) return;
 if(!gTRDYTAudioPill){
  gTRDYTAudioPill = [UIButton buttonWithType:UIButtonTypeCustom];
  gTRDYTAudioPill.backgroundColor = [UIColor colorWithRed:0.03 green:0.12 blue:0.20 alpha:0.94];
  gTRDYTAudioPill.layer.cornerRadius = 21;
  gTRDYTAudioPill.layer.borderWidth = 1.5;
  gTRDYTAudioPill.layer.borderColor = [UIColor colorWithRed:0.0 green:0.85 blue:1.0 alpha:0.92].CGColor;
  gTRDYTAudioPill.layer.shadowColor = [UIColor blackColor].CGColor;
  gTRDYTAudioPill.layer.shadowOpacity = 0.65;
  gTRDYTAudioPill.layer.shadowRadius = 6;
  gTRDYTAudioPill.layer.shadowOffset = CGSizeMake(0,2);
  gTRDYTAudioPill.layer.zPosition = 99999;
  [gTRDYTAudioPill setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
  gTRDYTAudioPill.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
  [gTRDYTAudioPill addTarget:[TRDFloatingHome class] action:@selector(openYTAudioMenu) forControlEvents:UIControlEventTouchUpInside];
 }
 TRDUpdateYTAudioPillTitle();
 CGFloat px = MAX(12.0, homeFrame.origin.x - 120.0);
 gTRDYTAudioPill.frame = CGRectMake(px, homeFrame.origin.y, 112.0, 42.0);
 gTRDYTAudioPill.hidden = NO;
 if(gTRDYTAudioPill.superview != window) [window addSubview:gTRDYTAudioPill];
 [window bringSubviewToFront:gTRDYTAudioPill];
}

static NSDictionary *TRDApplyAudioPrefToWatch(id watch, BOOL *outMatchedNonOrig){
 if(outMatchedNonOrig) *outMatchedNonOrig = NO;
 if(!watch || !orig_YTWatch_setFormats) return nil;
 NSArray *raw = objc_getAssociatedObject(watch, kTRDRawFormatsKey);
 if(!raw.count) return nil;
 for(id f in raw){
  if(!TRDIsCompatibleAudioFormat(f)) continue;
  BOOL oDef = [objc_getAssociatedObject(f, kTRDOrigDefKey) boolValue];
  BOOL oDub = [objc_getAssociatedObject(f, kTRDOrigDubKey) boolValue];
  if([f respondsToSelector:@selector(setAudioIsDefault:)]) [f setAudioIsDefault:oDef];
  if([f respondsToSelector:@selector(setAudioIsAutoDubbed:)]) [f setAudioIsAutoDubbed:oDub];
 }
 NSArray<NSDictionary *> *tracks = TRDAudioTracksForWatch(watch);
 NSDictionary *pref = [NSDictionary dictionaryWithContentsOfFile:kTRDYTAudioPrefPath] ?: @{};
 NSString *lang = [pref[@"lang"] isKindOfClass:[NSString class]] && [pref[@"lang"] length] ? pref[@"lang"] : @"orig";
 NSString *prefVid = [pref[@"videoId"] isKindOfClass:[NSString class]] ? pref[@"videoId"] : @"";
 NSString *prefKey = [pref[@"trackId"] isKindOfClass:[NSString class]] ? pref[@"trackId"] : @"";
 NSString *curVid = ([watch respondsToSelector:@selector(videoId)] && [[watch videoId] isKindOfClass:[NSString class]]) ? [watch videoId] : @"";

 NSDictionary *chosen = nil;
 if(prefKey.length > 0 && [prefVid isEqualToString:curVid]){
  for(NSDictionary *tr in tracks){ if([tr[@"key"] isEqualToString:prefKey]){ chosen = tr; break; } }
 }
 if(!chosen && ![lang isEqualToString:@"orig"]){
  for(NSDictionary *tr in tracks){ if(TRDTrackMatchesLang(tr, lang)){ chosen = tr; break; } }
 }
 if(!chosen && [lang isEqualToString:@"orig"] && tracks.count > 1){
  for(NSDictionary *tr in tracks){ if(TRDTrackMatchesLang(tr, @"orig")){ chosen = tr; break; } }
 }

 [@{@"videoId": curVid, @"tracks": tracks, @"prefLang": lang, @"matched": chosen ?: @{}, @"at": [NSDate date]} writeToFile:kTRDYTAudioLivePath atomically:YES];

 if(!chosen || tracks.count <= 1){
  orig_YTWatch_setFormats(watch, @selector(setFormats:), raw);
  return chosen;
 }

 BOOL isOrig = [chosen[@"isOrig"] boolValue];
 if(outMatchedNonOrig) *outMatchedNonOrig = !isOrig;

 NSString *targetKey = chosen[@"key"];
 NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:raw.count];
 for(id f in raw){
  if(!TRDIsCompatibleAudioFormat(f)){
   [filtered addObject:f];
   continue;
  }
  if([TRDTrackKeyForFormat(f) isEqualToString:targetKey]){
   if([f respondsToSelector:@selector(setAudioIsDefault:)]) [f setAudioIsDefault:YES];
   if([f respondsToSelector:@selector(setAudioIsAutoDubbed:)]) [f setAudioIsAutoDubbed:NO];
   [filtered addObject:f];
  }
 }
 orig_YTWatch_setFormats(watch, @selector(setFormats:), filtered.count ? filtered : raw);
 return chosen;
}

static void TRDSwitchLiveYTAudioNow(BOOL userInitiated){
 dispatch_async(dispatch_get_main_queue(), ^{
  TRDUpdateYTAudioPillTitle();
  UIViewController *pvc = TRDFindActiveYTPlayerVC();
  id pb = [NSClassFromString(@"YTPlayback") respondsToSelector:@selector(shared)] ? [NSClassFromString(@"YTPlayback") shared] : nil;
  id watch = nil;
  if(pvc){ @try { watch = [pvc valueForKey:@"_watch"]; } @catch(NSException *e){} }
  if(!watch && pb && [pb respondsToSelector:@selector(watch)]) watch = [pb watch];
  if(!watch) return;

  BOOL matchedNonOrig = NO;
  NSDictionary *chosen = TRDApplyAudioPrefToWatch(watch, &matchedNonOrig);
  NSArray *tracks = TRDAudioTracksForWatch(watch);
  NSDictionary *pref = [NSDictionary dictionaryWithContentsOfFile:kTRDYTAudioPrefPath] ?: @{};
  NSString *lang = [pref[@"lang"] isKindOfClass:[NSString class]] ? pref[@"lang"] : @"orig";

  if(tracks.count <= 1){
   if(userInitiated) TRDShowYTToast(@"ℹ️ คลิปนี้มีเฉพาะแทร็กเสียงต้นฉบับภาษาเดียวครับ");
   return;
  }
  if(!chosen && ![lang isEqualToString:@"orig"]){
   if(userInitiated) TRDShowYTToast([NSString stringWithFormat:@"ℹ️ คลิปนี้ไม่มีเสียงพากย์ %@ (มี %lu ภาษาให้เลือกในปุ่มเสียงพากย์)", [lang uppercaseString], (unsigned long)tracks.count]);
   return;
  }
  if(!userInitiated && !matchedNonOrig) return;

  id se = [NSClassFromString(@"YTStreamingEngine") respondsToSelector:@selector(shared)] ? [NSClassFromString(@"YTStreamingEngine") shared] : nil;
  if(se && [se respondsToSelector:@selector(purgeCache)]) [se purgeCache];
  id qm = [NSClassFromString(@"YTQualityManager") respondsToSelector:@selector(shared)] ? [NSClassFromString(@"YTQualityManager") shared] : nil;
  if(qm && [qm respondsToSelector:@selector(purgeQualityCache)]) [qm purgeQualityCache];

  Class qmCls = NSClassFromString(@"YTQualityManager");
  NSArray *playable = (qmCls && [qmCls respondsToSelector:@selector(playableFormatsForWatch:)]) ? [qmCls playableFormatsForWatch:watch] : nil;
  id targetVideoFmt = nil;
  id sameHeightFmt = nil;
  NSInteger curH = 0;
  NSInteger curItag = 0;
  id curFmt = (pb && [pb respondsToSelector:@selector(currentFormat)]) ? [pb currentFormat] : nil;
  if(curFmt && [curFmt respondsToSelector:@selector(progressive)] && ![curFmt progressive] && [curFmt respondsToSelector:@selector(height)]){
   curH = [curFmt height];
   curItag = [curFmt respondsToSelector:@selector(itag)] ? [curFmt itag] : 0;
  }
  // Prefer a DIFFERENT H.264 adaptive format first so YTNine reloads audio cleanly and never picks VP9/AV1 on iPad mini 1
  for(NSNumber *prefH in @[@360, @480, @240, @720]){
   for(id vf in playable){
    if([vf respondsToSelector:@selector(progressive)] && [vf progressive]) continue;
    NSString *codec = ([vf respondsToSelector:@selector(codec)] && [[vf codec] isKindOfClass:[NSString class]]) ? [[vf codec] lowercaseString] : @"";
    NSString *mime = ([vf respondsToSelector:@selector(mimeType)] && [[vf mimeType] isKindOfClass:[NSString class]]) ? [[vf mimeType] lowercaseString] : @"";
    if(codec.length > 0 && ![codec hasPrefix:@"avc1"] && ![mime containsString:@"video/mp4"]) continue;
    NSInteger h = [vf respondsToSelector:@selector(height)] ? [vf height] : 0;
    NSInteger itag = [vf respondsToSelector:@selector(itag)] ? [vf itag] : 0;
    if(h != prefH.integerValue) continue;
    if(curH > 0 && h == curH && (curItag == 0 || itag == curItag)){
     if(!sameHeightFmt) sameHeightFmt = vf;
    } else {
     targetVideoFmt = vf;
     break;
    }
   }
   if(targetVideoFmt) break;
  }
  if(!targetVideoFmt) targetVideoFmt = sameHeightFmt;
  if(!targetVideoFmt){
   for(id vf in playable){
    if(![vf respondsToSelector:@selector(progressive)] || ![vf progressive]){ targetVideoFmt = vf; break; }
   }
  }
  if(pvc && targetVideoFmt && [pvc respondsToSelector:@selector(selectQualityFormat:)]){
   NSString *swVid = ([watch respondsToSelector:@selector(videoId)] && [[watch videoId] isKindOfClass:[NSString class]]) ? [watch videoId] : @"1";
   objc_setAssociatedObject(watch, kTRDAutoSwitchedVidKey, swVid, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
   [pvc selectQualityFormat:targetVideoFmt];
   if(chosen[@"name"]){
    TRDShowYTToast([NSString stringWithFormat:@"🗣️ สลับแทร็กเสียงเป็น: %@", chosen[@"name"]]);
   }
  }
  NSString *dbg = [NSString stringWithFormat:@"at=%@ pvc=%d playable=%lu target=%@ cur=%@ chosen=%@\n",
                   [NSDate date], pvc != nil, (unsigned long)playable.count, targetVideoFmt, curFmt, chosen[@"key"]];
  [dbg writeToFile:@"/var/mobile/codex-car/yt-audio-debug.txt" atomically:YES encoding:NSUTF8StringEncoding error:nil];
 });
}

static void TRDKickAdaptiveIfNoProgressive(id pvc, id watch, const char *fromTag);
static void (*orig_YTApi_watchCompletion)(id, SEL, NSString *, id) = NULL;
static NSMutableDictionary *gTRDLastWatchByVid = nil;

static NSString *gTRDLastAdaptiveKickVid = nil;
static NSTimeInterval gTRDLastAdaptiveKickAt = 0;

static void Hook_YTApi_watchCompletion(id self, SEL _cmd, NSString *videoId, void (^completion)(id, NSError *)){
 if(!orig_YTApi_watchCompletion) return;
 NSString *vidCopy = [videoId copy] ?: @"";
 void (^wrapped)(id, NSError *) = ^(id w, NSError *err){
  if(!w && err && vidCopy.length > 0){
   id rescued = gTRDLastWatchByVid[vidCopy];
   Class qmCls = NSClassFromString(@"YTQualityManager");
   NSArray *pl = (rescued && qmCls && [qmCls respondsToSelector:@selector(playableFormatsForWatch:)]) ? [qmCls playableFormatsForWatch:rescued] : nil;
   if(rescued && pl.count > 0){
    if(completion) completion(rescued, nil);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
     UIViewController *pvc = TRDFindActiveYTPlayerVC();
     // Trigger YTDirect enrichWatch: so right-hand related videos (20+) & comments load cleanly!
     Class dirCls = NSClassFromString(@"YTDirect");
     id dirInst = (dirCls && [dirCls respondsToSelector:@selector(shared)]) ? [dirCls performSelector:@selector(shared)] : nil;
     if(dirInst && [dirInst respondsToSelector:@selector(enrichWatch:)]){
      ((void(*)(id,SEL,id))objc_msgSend)(dirInst, @selector(enrichWatch:), rescued);
     }
     TRDKickAdaptiveIfNoProgressive(pvc, rescued, "rescuedWatch");
     dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      UIViewController *pvc2 = TRDFindActiveYTPlayerVC() ?: pvc;
      if([pvc2 respondsToSelector:@selector(reloadWatchTables)]) [pvc2 performSelector:@selector(reloadWatchTables)];
      @try {
       UITableView *rtv = [pvc2 valueForKey:@"_relatedTableView"];
       if([rtv isKindOfClass:[UITableView class]]) [rtv reloadData];
      } @catch(NSException *e){}
     });
    });
    return;
   }
  }
  if(completion) completion(w, err);
 };
 orig_YTApi_watchCompletion(self, _cmd, videoId, wrapped);
}

static void (*orig_YTPlayer_showWatch)(id, SEL, id) = NULL;
static void (*orig_YTPlayer_startWatch)(id, SEL, id) = NULL;

static void TRDPublishRescuedYTNowPlaying(id pb, id watch, id asset){
 if(!watch) return;
 @try {
  if(pb){
   @try { [pb setValue:watch forKey:@"_watch"]; } @catch(NSException *e){}
   if([pb respondsToSelector:@selector(updateNowPlaying)]) [pb performSelector:@selector(updateNowPlaying)];
  }
  NSString *title = nil, *artist = nil, *vid = nil;
  @try { title = [watch valueForKey:@"title"]; } @catch(NSException *e){}
  @try { artist = [watch valueForKey:@"channel"]; } @catch(NSException *e){}
  if(![artist isKindOfClass:[NSString class]] || !artist.length){
   @try { artist = [watch valueForKey:@"author"]; } @catch(NSException *e){}
  }
  @try { vid = [watch valueForKey:@"videoId"]; } @catch(NSException *e){}
  double dur = 0;
  if([asset isKindOfClass:[AVAsset class]]){
   CMTime d = [(AVAsset *)asset duration];
   if(CMTIME_IS_NUMERIC(d) && d.timescale > 0) dur = CMTimeGetSeconds(d);
  }
  if(dur <= 0){
   @try {
    NSNumber *ms = [watch valueForKey:@"durationMilliseconds"];
    if([ms isKindOfClass:[NSNumber class]]) dur = [ms doubleValue] / 1000.0;
   } @catch(NSException *e){}
  }
  NSMutableDictionary *info = [([MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo ?: @{}) mutableCopy];
  if([title isKindOfClass:[NSString class]] && title.length) info[MPMediaItemPropertyTitle] = title;
  info[MPMediaItemPropertyArtist] = ([artist isKindOfClass:[NSString class]] && artist.length) ? artist : @"YouTube";
  if(dur > 0) info[MPMediaItemPropertyPlaybackDuration] = @(dur);
  info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(0.0);
  info[MPNowPlayingInfoPropertyPlaybackRate] = @(1.0);
  [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
  [@{@"bundle":@"com.himais0giiiin.ytnine",@"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/last-media.plist" atomically:YES];
  notify_post("com.codex.trd.music.refresh");

  if([vid isKindOfClass:[NSString class]] && vid.length >= 8){
   NSString *vCopy = [vid copy];
   NSURL *imgURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", vCopy]];
   if(imgURL){
    [[[NSURLSession sharedSession] dataTaskWithURL:imgURL completionHandler:^(NSData *d, NSURLResponse *r, NSError *e){
     if(d.length > 500 && !e){
      UIImage *img = [UIImage imageWithData:d];
      if(img){
       dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableDictionary *cur = [([MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo ?: @{}) mutableCopy];
        if(!title.length || [cur[MPMediaItemPropertyTitle] isEqualToString:title]){
         cur[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithImage:img];
         [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = cur;
         notify_post("com.codex.trd.music.refresh");
        }
       });
      }
     }
    }] resume];
   }
  }
 } @catch(NSException *ex){}
}

static void TRDKickAdaptiveIfNoProgressive(id pvc, id watch, const char *fromTag){
 if(!pvc || !watch) return;
 NSArray *fmts = [watch respondsToSelector:@selector(formats)] ? [watch formats] : nil;
 NSInteger pCnt = 0;
 for(id f in fmts){ if([f respondsToSelector:@selector(progressive)] && [f progressive]) pCnt++; }
 id hls = [watch respondsToSelector:@selector(hlsURL)] ? [watch performSelector:@selector(hlsURL)] : nil;
 if(pCnt > 0 || hls != nil) return;

 Class qmCls = NSClassFromString(@"YTQualityManager");
 NSArray *playable = (qmCls && [qmCls respondsToSelector:@selector(playableFormatsForWatch:)]) ? [qmCls playableFormatsForWatch:watch] : nil;
 id targetFmt = nil;
 for(NSNumber *prefH in @[@360, @480, @240, @720]){
  for(id vf in playable){
   if([vf respondsToSelector:@selector(progressive)] && [vf progressive]) continue;
   NSString *codec = ([vf respondsToSelector:@selector(codec)] && [[vf codec] isKindOfClass:[NSString class]]) ? [[vf codec] lowercaseString] : @"";
   NSString *mime = ([vf respondsToSelector:@selector(mimeType)] && [[vf mimeType] isKindOfClass:[NSString class]]) ? [[vf mimeType] lowercaseString] : @"";
   if(codec.length > 0 && ![codec hasPrefix:@"avc1"] && ![mime containsString:@"video/mp4"]) continue;
   NSInteger h = [vf respondsToSelector:@selector(height)] ? [vf height] : 0;
   if(h == prefH.integerValue){ targetFmt = vf; break; }
  }
  if(targetFmt) break;
 }
 if(!targetFmt && playable.count > 0) targetFmt = playable.firstObject;

 NSString *vid = ([watch respondsToSelector:@selector(videoId)] && [[watch videoId] isKindOfClass:[NSString class]]) ? [watch videoId] : @"?";
 NSTimeInterval nowKick = [NSProcessInfo processInfo].systemUptime;
 if(gTRDLastAdaptiveKickVid && [gTRDLastAdaptiveKickVid isEqualToString:vid] && (nowKick - gTRDLastAdaptiveKickAt) < 4.0) return;
 gTRDLastAdaptiveKickVid = [vid copy];
 gTRDLastAdaptiveKickAt = nowKick;

 if(!targetFmt) return;
 dispatch_async(dispatch_get_main_queue(), ^{
  @try {
   TRDShowYTToast(@"⚡ กำลังโหลดสตรีม H.264+AAC (Adaptive)...");
   id pb = [NSClassFromString(@"YTPlayback") respondsToSelector:@selector(shared)] ? [NSClassFromString(@"YTPlayback") shared] : nil;
   id qm = [NSClassFromString(@"YTQualityManager") respondsToSelector:@selector(shared)] ? [NSClassFromString(@"YTQualityManager") shared] : nil;
   id se = [NSClassFromString(@"YTStreamingEngine") respondsToSelector:@selector(shared)] ? [NSClassFromString(@"YTStreamingEngine") shared] : nil;
   id errLbl = nil;
   @try { errLbl = [pvc valueForKey:@"_errorLabel"]; } @catch(NSException *e){}
   if([errLbl isKindOfClass:[UIView class]]) ((UIView *)errLbl).hidden = YES;

   SEL prepSel = @selector(prepareFormat:forWatch:progress:completion:);
   id prepHost = ([qm respondsToSelector:prepSel]) ? qm : (([se respondsToSelector:prepSel]) ? se : nil);
   BOOL pbHasSwitch = [pb respondsToSelector:@selector(switchToAsset:sourceIdentifier:format:completion:)];
   if(prepHost && pbHasSwitch){
    void (^progBlk)(double) = ^(double p){};
    void (^doneBlk)(id, id, id, NSError *) = ^(id asset, id srcId, id fmt, NSError *err){
     dispatch_async(dispatch_get_main_queue(), ^{
      if(asset && pb){
       NSUInteger vTrk = [asset isKindOfClass:[AVAsset class]] ? [[(AVAsset *)asset tracksWithMediaType:AVMediaTypeVideo] count] : 0;
       NSUInteger aTrk = [asset isKindOfClass:[AVAsset class]] ? [[(AVAsset *)asset tracksWithMediaType:AVMediaTypeAudio] count] : 0;
       ((void(*)(id,SEL,id,id,id,id))objc_msgSend)(pb, @selector(switchToAsset:sourceIdentifier:format:completion:), asset, srcId ?: @"adaptive", fmt ?: targetFmt, ^(BOOL ok, NSError *swErr){
        dispatch_async(dispatch_get_main_queue(), ^{
         @try {
          UIViewController *curPvc = TRDFindActiveYTPlayerVC() ?: pvc;
          UIView *holder = nil;
          @try { holder = [curPvc valueForKey:@"_videoHolder"]; } @catch(NSException *e){}
          if(!holder){ @try { holder = [curPvc valueForKey:@"_playerContainer"]; } @catch(NSException *e){} }
          if(holder){
           holder.hidden = NO;
           holder.alpha = 1.0;
           if([pb respondsToSelector:@selector(attachLayerTo:)]){
            ((void(*)(id,SEL,id))objc_msgSend)(pb, @selector(attachLayerTo:), holder);
           }
           AVPlayer *pl = [pb respondsToSelector:@selector(player)] ? (AVPlayer *)[pb player] : nil;
           AVPlayerLayer *pLayer = nil;
           @try { pLayer = [pb valueForKey:@"_layer"]; } @catch(NSException *e){}
           if(pLayer && [pLayer isKindOfClass:[AVPlayerLayer class]]){
            if(pl && pLayer.player != pl) pLayer.player = pl;
            pLayer.hidden = NO;
            pLayer.opacity = 1.0;
            [pLayer removeFromSuperlayer];
            UIView *ctrlV = nil;
            @try { ctrlV = [curPvc valueForKey:@"_controls"]; } @catch(NSException *e){}
            if(ctrlV && [ctrlV isKindOfClass:[UIView class]] && ctrlV.superview == holder){
             [holder.layer insertSublayer:pLayer below:ctrlV.layer];
            } else {
             [holder.layer addSublayer:pLayer];
            }
            pLayer.frame = holder.bounds;
            pLayer.videoGravity = AVLayerVideoGravityResizeAspect;
           }
           // Hide poster/spinner/error overlays that block the video surface
           for(NSString *k in @[@"_posterView", @"_errorLabel", @"_spinner"]){
            @try {
             id ov = [curPvc valueForKey:k];
             if([ov isKindOfClass:[UIActivityIndicatorView class]]) [(UIActivityIndicatorView *)ov stopAnimating];
             if([ov isKindOfClass:[UIView class]]) ((UIView *)ov).hidden = YES;
            } @catch(NSException *e){}
           }
           id plObj = [pb respondsToSelector:@selector(player)] ? [pb player] : nil;
           if([plObj isKindOfClass:[AVPlayer class]]) [(AVPlayer *)plObj play];
           TRDPublishRescuedYTNowPlaying(pb, watch, asset);
          }
         } @catch(NSException *ex){}
        });
       });
      }
     });
    };
    ((void(*)(id,SEL,id,id,id,id))objc_msgSend)(prepHost, prepSel, targetFmt, watch, progBlk, doneBlk);
   } else if([pvc respondsToSelector:@selector(selectQualityFormat:)]){
    [pvc selectQualityFormat:targetFmt];
   }
  } @catch(NSException *ex){}
 });
}

static void Hook_YTPlayer_showWatch(id self, SEL _cmd, id watch){
 if(orig_YTPlayer_showWatch) orig_YTPlayer_showWatch(self, _cmd, watch);
 TRDKickAdaptiveIfNoProgressive(self, watch, "showWatch");
 Class brCls = NSClassFromString(@"TRDBrowseReturn");
 if(brCls && [brCls respondsToSelector:@selector(selected:)]){
  ((void(*)(id,SEL,id))objc_msgSend)(brCls, @selector(selected:), self);
 }
}

static void Hook_YTPlayer_startWatch(id self, SEL _cmd, id watch){
 if(orig_YTPlayer_startWatch) orig_YTPlayer_startWatch(self, _cmd, watch);
 TRDKickAdaptiveIfNoProgressive(self, watch, "startWatch");
 Class brCls = NSClassFromString(@"TRDBrowseReturn");
 if(brCls && [brCls respondsToSelector:@selector(selected:)]){
  ((void(*)(id,SEL,id))objc_msgSend)(brCls, @selector(selected:), self);
 }
}

static id (*orig_YTHTTPSession_dataTask)(id, SEL, NSURLRequest *, id) = NULL;
static id (*orig_NSURLSession_dataTask)(id, SEL, NSURLRequest *, id) = NULL;

static NSURLRequest *TRDRewriteYTPlayerRequest(NSURLRequest *req){
 if(!req || !req.URL) return req;
 NSString *urlStr = req.URL.absoluteString ?: @"";
 if(![urlStr containsString:@"/youtubei/v1/player"] || req.HTTPBody.length < 10) return req;
 NSError *jErr = nil;
 id obj = [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:NSJSONReadingMutableContainers error:&jErr];
 if(jErr || ![obj isKindOfClass:[NSMutableDictionary class]]) return req;
 NSMutableDictionary *root = (NSMutableDictionary *)obj;
 NSMutableDictionary *ctx = [root[@"context"] isKindOfClass:[NSMutableDictionary class]] ? root[@"context"] : nil;
 NSMutableDictionary *cli = [ctx[@"client"] isKindOfClass:[NSMutableDictionary class]] ? ctx[@"client"] : nil;
 NSString *cName = [cli[@"clientName"] isKindOfClass:[NSString class]] ? cli[@"clientName"] : @"";
 if(![cName isEqualToString:@"ANDROID_VR"]) return req;

 cli[@"clientName"] = @"ANDROID";
 cli[@"clientVersion"] = @"20.10.38";
 cli[@"osName"] = @"Android";
 cli[@"osVersion"] = @"14";
 cli[@"androidSdkVersion"] = @34;
 [cli removeObjectForKey:@"deviceMake"];
 [cli removeObjectForKey:@"deviceModel"];
 [cli removeObjectForKey:@"clientFormFactor"];
 NSData *newBody = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
 if(!newBody.length) return req;

 NSMutableURLRequest *mut = [req mutableCopy];
 mut.HTTPBody = newBody;
 [mut setValue:@"com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip" forHTTPHeaderField:@"User-Agent"];
 [mut setValue:@"3" forHTTPHeaderField:@"X-YouTube-Client-Name"];
 [mut setValue:@"20.10.38" forHTTPHeaderField:@"X-YouTube-Client-Version"];
 [mut setValue:[NSString stringWithFormat:@"%lu", (unsigned long)newBody.length] forHTTPHeaderField:@"Content-Length"];
 return mut;
}

static NSString *gTRDCachedProxyBase = nil;
static NSTimeInterval gTRDLastProxyCheckAt = 0;
static BOOL gTRDLastProxyOK = NO;
static BOOL gTRDProxyCheckInFlight = NO;

static NSString *TRDGetReachableProxyBase(void){
 NSDictionary *proxyCfg = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/yt-proxy.plist"];
 NSString *proxyBase = [proxyCfg[@"baseURL"] isKindOfClass:[NSString class]] ? proxyCfg[@"baseURL"] : nil;
 if(proxyBase.length <= 8) return nil;
 NSString *cleanBase = [proxyBase hasSuffix:@"/"] ? [proxyBase substringToIndex:proxyBase.length - 1] : proxyBase;
 NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
 BOOL needsCheck = (![cleanBase isEqualToString:gTRDCachedProxyBase] || (now - gTRDLastProxyCheckAt) >= 120.0);
 if(needsCheck && !gTRDProxyCheckInFlight){
  gTRDCachedProxyBase = cleanBase;
  gTRDLastProxyCheckAt = now;
  gTRDProxyCheckInFlight = YES;
  NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
  cfg.timeoutIntervalForRequest = 0.6;
  cfg.timeoutIntervalForResource = 0.8;
  NSURLSession *sess = [NSURLSession sessionWithConfiguration:cfg];
  NSURL *hu = [NSURL URLWithString:[cleanBase stringByAppendingString:@"/health"]];
  if(hu){
   [[sess dataTaskWithURL:hu completionHandler:^(NSData *d, NSURLResponse *r, NSError *e){
    NSInteger st = [r isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)r statusCode] : 0;
    gTRDLastProxyOK = (!e && st == 200);
    gTRDProxyCheckInFlight = NO;
    [sess finishTasksAndInvalidate];
   }] resume];
  } else {
   gTRDLastProxyOK = NO;
   gTRDProxyCheckInFlight = NO;
   [sess finishTasksAndInvalidate];
  }
 }
 return gTRDLastProxyOK ? cleanBase : nil;
}

static id TRDWrapYTPlayerCompletion(NSURLRequest *req, id completion){
 if(!completion || !req || !req.URL) return completion;
 NSString *urlStr = req.URL.absoluteString ?: @"";
 if(![urlStr containsString:@"/youtubei/v1/player"] || req.HTTPBody.length < 10) return completion;
 NSDictionary *reqObj = [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:0 error:nil];
 NSString *vid = [reqObj isKindOfClass:[NSDictionary class]] ? reqObj[@"videoId"] : nil;
 if(![vid isKindOfClass:[NSString class]] || vid.length != 11) return completion;
 NSString *cleanBase = TRDGetReachableProxyBase();
 void (^origComp)(NSData *, NSURLResponse *, NSError *) = [completion copy];

 if(cleanBase.length > 8){
  NSString *proxyHlsURL = [NSString stringWithFormat:@"%@/hls/%@.m3u8", cleanBase, vid];
  return [^(NSData *data, NSURLResponse *resp, NSError *err){
   if(!err && data.length > 20){
    id obj = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    if([obj isKindOfClass:[NSMutableDictionary class]]){
     NSMutableDictionary *sd = [obj[@"streamingData"] isKindOfClass:[NSMutableDictionary class]] ? obj[@"streamingData"] : nil;
     if(sd){
      sd[@"hlsManifestUrl"] = proxyHlsURL;
      sd[@"formats"] = @[@{
       @"itag": @18,
       @"url": proxyHlsURL,
       @"mimeType": @"video/mp4; codecs=\"avc1.42001E, mp4a.40.2\"",
       @"width": @1280,
       @"height": @720,
       @"fps": @30,
       @"quality": @"hd720",
       @"qualityLabel": @"720p",
       @"audioQuality": @"AUDIO_QUALITY_MEDIUM"
      }];
      NSData *newData = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
      if(newData.length){ origComp(newData, resp, err); return; }
     }
    }
   }
   origComp(data, resp, err);
  } copy];
 }

 // Away from home PC (in car on 4G/5G): fetch direct VISIONOS 1.02 native HLS .m3u8 with fresh visitor_id!
 return [^(NSData *data, NSURLResponse *resp, NSError *err){
  if(err || data.length <= 20){ origComp(data, resp, err); return; }
  id obj = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
  NSMutableDictionary *sd = ([obj isKindOfClass:[NSMutableDictionary class]] && [obj[@"streamingData"] isKindOfClass:[NSMutableDictionary class]]) ? obj[@"streamingData"] : nil;
  if(!sd){ origComp(data, resp, err); return; }

  NSString *vosUA = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
  NSDictionary *vosCliBase = @{
   @"clientName": @"VISIONOS",
   @"clientVersion": @"1.02",
   @"deviceMake": @"Apple",
   @"deviceModel": @"RealityDevice17,1",
   @"userAgent": vosUA,
   @"osName": @"visionOS",
   @"osVersion": @"26.5.23O471",
   @"hl": @"th",
   @"gl": @"TH"
  };
  NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
  cfg.timeoutIntervalForRequest = 6.0;
  cfg.timeoutIntervalForResource = 8.0;
  NSURLSession *sess = [NSURLSession sessionWithConfiguration:cfg];
  NSMutableURLRequest *vdReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://youtubei.googleapis.com/youtubei/v1/visitor_id?prettyPrint=false"]];
  vdReq.HTTPMethod = @"POST";
  [vdReq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  [vdReq setValue:vosUA forHTTPHeaderField:@"User-Agent"];
  [vdReq setValue:@"101" forHTTPHeaderField:@"X-YouTube-Client-Name"];
  [vdReq setValue:@"1.02" forHTTPHeaderField:@"X-YouTube-Client-Version"];
  vdReq.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"context":@{@"client":vosCliBase}} options:0 error:nil];
  [[sess dataTaskWithRequest:vdReq completionHandler:^(NSData *vdData, NSURLResponse *vdResp, NSError *vdErr){
   NSString *vd = nil;
   if(!vdErr && vdData.length){
    NSDictionary *vdObj = [NSJSONSerialization JSONObjectWithData:vdData options:0 error:nil];
    if([vdObj isKindOfClass:[NSDictionary class]]) vd = vdObj[@"responseContext"][@"visitorData"];
   }
   if(![vd isKindOfClass:[NSString class]] || vd.length < 6){
    [sess finishTasksAndInvalidate];
    origComp(data, resp, err);
    return;
   }
   NSMutableDictionary *cli = [vosCliBase mutableCopy];
   cli[@"visitorData"] = vd;
   NSMutableURLRequest *pReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://youtubei.googleapis.com/youtubei/v1/player?prettyPrint=false"]];
   pReq.HTTPMethod = @"POST";
   [pReq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
   [pReq setValue:vosUA forHTTPHeaderField:@"User-Agent"];
   [pReq setValue:vd forHTTPHeaderField:@"X-Goog-Visitor-Id"];
   [pReq setValue:@"101" forHTTPHeaderField:@"X-YouTube-Client-Name"];
   [pReq setValue:@"1.02" forHTTPHeaderField:@"X-YouTube-Client-Version"];
   pReq.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"videoId":vid, @"contentCheckOk":@YES, @"racyCheckOk":@YES, @"context":@{@"client":cli}} options:0 error:nil];
   [[sess dataTaskWithRequest:pReq completionHandler:^(NSData *pData, NSURLResponse *pResp, NSError *pErr){
    [sess finishTasksAndInvalidate];
    if(!pErr && pData.length > 20){
     NSDictionary *vosObj = [NSJSONSerialization JSONObjectWithData:pData options:0 error:nil];
     NSString *hls = ([vosObj isKindOfClass:[NSDictionary class]] && [vosObj[@"playabilityStatus"][@"status"] isEqualToString:@"OK"]) ? vosObj[@"streamingData"][@"hlsManifestUrl"] : nil;
     if([hls isKindOfClass:[NSString class]] && hls.length > 20){
      sd[@"hlsManifestUrl"] = hls;
      sd[@"formats"] = @[@{
       @"itag": @18,
       @"url": hls,
       @"mimeType": @"video/mp4; codecs=\"avc1.42001E, mp4a.40.2\"",
       @"width": @1280,
       @"height": @720,
       @"fps": @30,
       @"quality": @"hd720",
       @"qualityLabel": @"720p",
       @"audioQuality": @"AUDIO_QUALITY_MEDIUM"
      }];
      NSData *newData = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
      if(newData.length){ origComp(newData, resp, err); return; }
     }
    }
    origComp(data, resp, err);
   }] resume];
  }] resume];
 } copy];
}

static id Hook_YTHTTPSession_dataTask(id self, SEL _cmd, NSURLRequest *req, id completion){
 NSURLRequest *patched = TRDRewriteYTPlayerRequest(req);
 id wrapped = TRDWrapYTPlayerCompletion(patched, completion);
 return orig_YTHTTPSession_dataTask ? orig_YTHTTPSession_dataTask(self, _cmd, patched, wrapped) : nil;
}

static id Hook_NSURLSession_dataTask(id self, SEL _cmd, NSURLRequest *req, id completion){
 NSURLRequest *patched = TRDRewriteYTPlayerRequest(req);
 id wrapped = TRDWrapYTPlayerCompletion(patched, completion);
 return orig_NSURLSession_dataTask ? orig_NSURLSession_dataTask(self, _cmd, patched, wrapped) : nil;
}

static NSArray *TRDSanitizeFormatsForIPadMini1(NSArray *formats){
 if(!formats.count) return formats;
 NSMutableArray *clean = [NSMutableArray arrayWithCapacity:formats.count];
 BOOL hasPlayableVideo = NO;
 for(id f in formats){
  if(TRDIsCompatibleAudioFormat(f)){
   [clean addObject:f];
   continue;
  }
  NSInteger h = [f respondsToSelector:@selector(height)] ? [f height] : 0;
  NSInteger itag = [f respondsToSelector:@selector(itag)] ? [f itag] : 0;
  NSString *codec = ([f respondsToSelector:@selector(codec)] && [[f codec] isKindOfClass:[NSString class]]) ? [[f codec] lowercaseString] : @"";
  NSString *mime = ([f respondsToSelector:@selector(mimeType)] && [[f mimeType] isKindOfClass:[NSString class]]) ? [[f mimeType] lowercaseString] : @"";
  if(h > 0){
   // Drop VP9/AV1/WebM (unsupported on iPad mini 1 A5)
   if([mime containsString:@"webm"] || [codec hasPrefix:@"vp"] || [codec hasPrefix:@"av01"]) continue;
   // Drop >720p and 60fps High-Profile (itag 298=720p60, 299=1080p60) which fail on A5 hardware decoder
   if(h > 720 || itag == 298 || itag == 299) continue;
   hasPlayableVideo = YES;
   [clean addObject:f];
  } else {
   // Drop opus/webm audio so YTNine always pairs with AAC mp4a (itag 140/139)
   if([mime containsString:@"webm"] || [codec containsString:@"opus"]) continue;
   [clean addObject:f];
  }
 }
 return hasPlayableVideo ? clean : formats;
}

static void Hook_YTWatch_setFormats(id self, SEL _cmd, NSArray *formats){
 if(formats.count > 0){
  formats = TRDSanitizeFormatsForIPadMini1(formats);
  TRDSnapshotOrigAudioFlags(formats);
  objc_setAssociatedObject(self, kTRDRawFormatsKey, [formats copy], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  BOOL matchedNonOrig = NO;
  TRDApplyAudioPrefToWatch(self, &matchedNonOrig);
  {
   NSString *vid = ([self respondsToSelector:@selector(videoId)] && [[self videoId] isKindOfClass:[NSString class]]) ? [self videoId] : @"?";
   if(vid.length > 1){
    if(!gTRDLastWatchByVid) gTRDLastWatchByVid = [NSMutableDictionary dictionary];
    gTRDLastWatchByVid[vid] = self;
   }
  }
  if(matchedNonOrig){
   NSString *vid = ([self respondsToSelector:@selector(videoId)] && [[self videoId] isKindOfClass:[NSString class]]) ? [self videoId] : @"";
   NSString *already = objc_getAssociatedObject(self, kTRDAutoSwitchedVidKey);
   if(![already isEqualToString:vid]){
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
     NSString *doneNow = objc_getAssociatedObject(self, kTRDAutoSwitchedVidKey);
     if(![doneNow isEqualToString:vid]){
      TRDSwitchLiveYTAudioNow(NO);
     }
    });
   }
  }
  return;
 }
 orig_YTWatch_setFormats(self, _cmd, formats);
}

static void TRDPresentYTAudioTrackSelector(void){
 dispatch_async(dispatch_get_main_queue(), ^{
  UIViewController *pvc = TRDFindActiveYTPlayerVC();
  id pb = [NSClassFromString(@"YTPlayback") respondsToSelector:@selector(shared)] ? [NSClassFromString(@"YTPlayback") shared] : nil;
  id watch = nil;
  if(pvc){ @try { watch = [pvc valueForKey:@"_watch"]; } @catch(NSException *e){} }
  if(!watch && pb && [pb respondsToSelector:@selector(watch)]) watch = [pb watch];

  NSArray<NSDictionary *> *tracks = TRDAudioTracksForWatch(watch);
  NSString *curVid = (watch && [watch respondsToSelector:@selector(videoId)]) ? ([watch videoId] ?: @"") : @"";
  NSDictionary *pref = [NSDictionary dictionaryWithContentsOfFile:kTRDYTAudioPrefPath] ?: @{};
  NSString *curLang = [pref[@"lang"] isKindOfClass:[NSString class]] ? pref[@"lang"] : @"orig";
  NSString *curKey = ([pref[@"videoId"] isEqualToString:curVid] && [pref[@"trackId"] isKindOfClass:[NSString class]]) ? pref[@"trackId"] : @"";

  NSString *subMsg = tracks.count > 1
   ? [NSString stringWithFormat:@"วิดีโอนี้มีแทร็กเสียง %lu ภาษา เลือกสลับเสียงพากย์ได้ทันทีครับ", (unsigned long)tracks.count]
   : @"วิดีโอนี้ผู้สร้างอัปโหลดไว้เฉพาะเสียงต้นฉบับ 1 ภาษาครับ (ตั้งค่าพากย์ไทยอัตโนมัติไว้สำหรับคลิปที่มีหลายภาษาได้ด้านล่าง)";

  UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"🗣️ แทร็กเสียงพากย์ (YouTube Audio Track)" message:subMsg preferredStyle:UIAlertControllerStyleAlert];

  if(tracks.count > 1){
   for(NSDictionary *tr in tracks){
    BOOL isSelected = curKey.length ? [tr[@"key"] isEqualToString:curKey] : TRDTrackMatchesLang(tr, curLang);
    NSString *tag = [tr[@"isOrig"] boolValue] ? @" (ต้นฉบับ)" : ([tr[@"autoDub"] boolValue] ? @" (พากย์อัตโนมัติ)" : @" (เสียงพากย์)");
    NSString *rowTitle = [NSString stringWithFormat:@"%@%@%@", isSelected ? @"✅ " : @"🔊 ", tr[@"name"], tag];
    [ac addAction:[UIAlertAction actionWithTitle:rowTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *act){
     NSString *autoLang = curLang;
     if(TRDTrackMatchesLang(tr, @"th")) autoLang = @"th";
     else if([tr[@"isOrig"] boolValue]) autoLang = @"orig";
     [@{@"lang": autoLang, @"videoId": curVid, @"trackId": tr[@"key"], @"at": [NSDate date]} writeToFile:kTRDYTAudioPrefPath atomically:YES];
     TRDSwitchLiveYTAudioNow(YES);
    }]];
   }
  }

  [ac addAction:[UIAlertAction actionWithTitle:([curLang isEqualToString:@"th"] ? @"✅ โหมดอัตโนมัติ: พากย์ไทยทุกคลิปที่มี" : @"🇹🇭 ตั้งเป็น: พากย์ไทยอัตโนมัติทุกคลิปที่มี") style:UIAlertActionStyleDefault handler:^(UIAlertAction *act){
   [@{@"lang": @"th", @"videoId": @"", @"trackId": @"", @"at": [NSDate date]} writeToFile:kTRDYTAudioPrefPath atomically:YES];
   TRDSwitchLiveYTAudioNow(YES);
  }]];
  [ac addAction:[UIAlertAction actionWithTitle:([curLang isEqualToString:@"orig"] ? @"✅ โหมดอัตโนมัติ: เสียงต้นฉบับเสมอ" : @"🎬 ตั้งเป็น: เสียงต้นฉบับเสมอ") style:UIAlertActionStyleDefault handler:^(UIAlertAction *act){
   [@{@"lang": @"orig", @"videoId": @"", @"trackId": @"", @"at": [NSDate date]} writeToFile:kTRDYTAudioPrefPath atomically:YES];
   TRDSwitchLiveYTAudioNow(YES);
  }]];
  [ac addAction:[UIAlertAction actionWithTitle:@"ปิดหน้าต่าง" style:UIAlertActionStyleCancel handler:nil]];

  UIViewController *top = [UIApplication sharedApplication].keyWindow.rootViewController;
  while(top.presentedViewController) top = top.presentedViewController;
  if(top) [top presentViewController:ac animated:YES completion:nil];
 });
}

static void Hook_YTMenuSheet_setItems(id self, SEL _cmd, NSArray *items){
 if(items.count >= 3 && items.count <= 7 && ![objc_getAssociatedObject(items, kTRDMenuInjectedKey) boolValue]){
  UIViewController *pvc = TRDFindActiveYTPlayerVC();
  id watch = nil;
  if(pvc){ @try { watch = [pvc valueForKey:@"_watch"]; } @catch(NSException *e){} }
  Class miCls = NSClassFromString(@"YTMenuItem");
  if(pvc && watch && miCls && [miCls respondsToSelector:@selector(itemWithTitle:icon:action:)]){
   BOOL looksLikePlayerMenu = NO;
   for(id it in items){
    NSString *t = ([it respondsToSelector:@selector(title)] && [[it title] isKindOfClass:[NSString class]]) ? [[it title] lowercaseString] : @"";
    if([t containsString:@"quality"] || [t containsString:@"speed"] || [t containsString:@"caption"] || [t containsString:@"subtitle"] || [t containsString:@"sleep"] || [t containsString:@"ความชัด"] || [t containsString:@"ความเร็ว"] || [t containsString:@"คำบรรยาย"]){
     looksLikePlayerMenu = YES;
     break;
    }
   }
   if(looksLikePlayerMenu){
    NSArray<NSDictionary *> *tracks = TRDAudioTracksForWatch(watch);
    NSDictionary *pref = [NSDictionary dictionaryWithContentsOfFile:kTRDYTAudioPrefPath] ?: @{};
    NSString *lang = [pref[@"lang"] isKindOfClass:[NSString class]] ? pref[@"lang"] : @"orig";
    NSString *det = (tracks.count > 1)
     ? [NSString stringWithFormat:@"%lu ภาษา (%@)", (unsigned long)tracks.count, [lang isEqualToString:@"th"] ? @"พากย์ไทย" : @"เลือกได้"]
     : @"ต้นฉบับ (1 ภาษา)";
    id audioItem = [miCls itemWithTitle:@"🗣️ แทร็กเสียงพากย์ (Audio Track)" icon:0 action:^{
     dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.22 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TRDPresentYTAudioTrackSelector();
     });
    }];
    if([audioItem respondsToSelector:@selector(setDetail:)]) [audioItem setDetail:det];
    NSMutableArray *aug = [NSMutableArray arrayWithCapacity:items.count + 1];
    [aug addObject:audioItem];
    [aug addObjectsFromArray:items];
    objc_setAssociatedObject(aug, kTRDMenuInjectedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    orig_YTMenuSheet_setItems(self, _cmd, aug);
    return;
   }
  }
 }
 orig_YTMenuSheet_setItems(self, _cmd, items);
}
@interface NSObject(TRDBrowseTrack)
-(NSString *)videoId;
@end
@interface TRDBrowseReturn:NSObject
@property NSTimer *timer;
@property id source;
@property NSString *token,*oldTitle;
@property NSString *expectedTrackID;
@property id item;
@property double lastTime;
@property NSDate *deadline;
+(void)selected:(id)source;
-(void)tick;
-(void)stop;
@end
static TRDBrowseReturn *bridge;
static id networkRouteObserver;
@implementation TRDBrowseReturn
+(void)selected:(id)source{dispatch_async(dispatch_get_main_queue(),^{
 NSDictionary *arm=[NSDictionary dictionaryWithContentsOfFile:Arm];NSString *bundle=NSBundle.mainBundle.bundleIdentifier;
 BOOL isYT=([bundle isEqual:@"com.himais0giiiin.ytnine"]||[bundle isEqual:@"com.google.ios.youtube"]);
 BOOL ytFromDrive=NO;
 if(isYT){
  NSDictionary *ytMode=[NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/yt-launch-mode.plist"];
  NSDate *at=[ytMode isKindOfClass:[NSDictionary class]] && [ytMode[@"at"] isKindOfClass:[NSDate class]] ? ytMode[@"at"] : nil;
  ytFromDrive=([ytMode isKindOfClass:[NSDictionary class]] && [ytMode[@"fromDrive"] boolValue] && (!at || -[at timeIntervalSinceNow] < 600.0));
  if(!ytFromDrive) return; // Opened from Home: stay in YouTube forever, NEVER auto-return!
 }
 if([UIApplication sharedApplication].applicationState!=UIApplicationStateActive)return;
 BOOL isNinja=[bundle isEqual:@"com.legacymusic.app"];
 if(!isNinja && !ytFromDrive && (![arm[@"pending"]boolValue]||![arm[@"bundle"]isEqual:bundle]||![arm[@"expires"]isKindOfClass:[NSDate class]]||[arm[@"expires"]timeIntervalSinceNow]<=0))return;
 if(!bridge){bridge=[TRDBrowseReturn new];[[NSNotificationCenter defaultCenter]addObserver:bridge selector:@selector(stop) name:UIApplicationDidEnterBackgroundNotification object:nil];}[bridge stop];bridge.source=source;bridge.token=arm[@"token"]?:@"auto-ninja";bridge.oldTitle=arm[@"baselineTitle"]?:@"";bridge.lastTime=-1;bridge.deadline=[NSDate dateWithTimeIntervalSinceNow:25];
 if(isNinja){NSArray *queue=[(id<TRDBrowseNinjaPlayer>)source queue];NSInteger index=[(id<TRDBrowseNinjaPlayer>)source currentIndex];id track=index>=0&&index<(NSInteger)queue.count?queue[index]:nil;bridge.expectedTrackID=[track respondsToSelector:@selector(videoId)]?[track videoId]:nil;}
 bridge.timer=[NSTimer scheduledTimerWithTimeInterval:.45 target:bridge selector:@selector(tick) userInfo:nil repeats:YES];
 [@{@"event":@"selection",@"bundle":bundle,@"token":bridge.token?:@""}writeToFile:Log atomically:YES];
 });}
-(void)stop{[self.timer invalidate];self.timer=nil;self.source=nil;self.item=nil;self.expectedTrackID=nil;}
-(void)tick{
 NSDictionary *arm=[NSDictionary dictionaryWithContentsOfFile:Arm];NSString *bundle=NSBundle.mainBundle.bundleIdentifier;
 BOOL isNinja=[bundle isEqual:@"com.legacymusic.app"];
 BOOL isYT=([bundle isEqual:@"com.himais0giiiin.ytnine"]||[bundle isEqual:@"com.google.ios.youtube"]);
 BOOL ytFromDrive=NO;
 if(isYT){
  NSDictionary *ytMode=[NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/yt-launch-mode.plist"];
  NSDate *at=[ytMode isKindOfClass:[NSDictionary class]] && [ytMode[@"at"] isKindOfClass:[NSDate class]] ? ytMode[@"at"] : nil;
  ytFromDrive=([ytMode isKindOfClass:[NSDictionary class]] && [ytMode[@"fromDrive"] boolValue] && (!at || -[at timeIntervalSinceNow] < 600.0));
  if(!ytFromDrive){[self stop];return;}
 }
 if([UIApplication sharedApplication].applicationState!=UIApplicationStateActive||[self.deadline timeIntervalSinceNow]<=0){[self stop];return;}
 if(!isNinja && !ytFromDrive && (![arm[@"pending"]boolValue]||![arm[@"token"]isEqual:self.token]||![arm[@"bundle"]isEqual:bundle]||[arm[@"expires"]timeIntervalSinceNow]<=0)){[self stop];return;}
 BOOL ready=NO;
 if(isNinja){id<TRDBrowseNinjaPlayer> player=self.source;NSArray *queue=[player queue];NSInteger index=[player currentIndex];id track=index>=0&&index<(NSInteger)queue.count?queue[index]:nil;NSString *key=[track respondsToSelector:@selector(videoId)]?[track videoId]:nil;double time=[player currentTime];ready=(!self.expectedTrackID.length||[key isEqual:self.expectedTrackID])&&[player isPlaying]&&isfinite(time)&&time>=0.45&&self.lastTime>=0&&time>self.lastTime+.02;self.lastTime=isfinite(time)?time:-1;}
 else {
 id candidate=[self.source respondsToSelector:@selector(player)]?[self.source player]:nil;
 if(isYT && ![candidate isKindOfClass:[AVPlayer class]]){
  @try {
   id pb=[self.source valueForKey:@"_playback"];
   if(pb && [pb respondsToSelector:@selector(player)]) candidate=[pb player];
  } @catch(NSException *e){}
 }
 if(![candidate isKindOfClass:[AVPlayer class]]&&![candidate isKindOfClass:[AVAudioPlayer class]]){unsigned count=0;Ivar *vars=class_copyIvarList([self.source class],&count);for(unsigned i=0;i<count;i++){const char *type=ivar_getTypeEncoding(vars[i]);NSString *name=[NSString stringWithUTF8String:ivar_getName(vars[i])];if(type&&type[0]=='@'&&[name.lowercaseString containsString:@"player"]){id object=object_getIvar(self.source,vars[i]);if([object isKindOfClass:[AVPlayer class]]||[object isKindOfClass:[AVAudioPlayer class]]){candidate=object;break;}}}free(vars);}

 if([candidate isKindOfClass:[AVPlayer class]]){AVPlayer *p=candidate;AVPlayerItem *item=p.currentItem;double time=CMTimeGetSeconds(p.currentTime);if(item!=self.item){self.item=item;self.lastTime=-1;}ready=item.status==AVPlayerItemStatusReadyToPlay&&p.rate>0&&isfinite(time)&&self.lastTime>=0&&time>self.lastTime+.05;self.lastTime=isfinite(time)?time:-1;}
 else if([candidate isKindOfClass:[AVAudioPlayer class]]){AVAudioPlayer *p=candidate;double time=p.currentTime;if(self.item!=p){self.item=p;self.lastTime=-1;}ready=p.playing&&isfinite(time)&&self.lastTime>=0&&time>self.lastTime+.05;self.lastTime=time;}
 else {NSDictionary *info=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;NSString *title=info[MPMediaItemPropertyTitle];ready=[info[MPNowPlayingInfoPropertyPlaybackRate]doubleValue]>0&&title.length&&![title isEqual:self.oldTitle];}
 }

 if(!ready)return;
 if([arm isKindOfClass:[NSDictionary class]] && [arm[@"pending"] boolValue]){
  NSMutableDictionary *done=[arm mutableCopy];done[@"pending"]=@NO;done[@"returned"]=@YES;done[@"returnedAt"]=[NSDate date];[done writeToFile:Arm atomically:YES];
 }
 [@{@"event":@"returned",@"bundle":bundle,@"token":self.token?:@""}writeToFile:Log atomically:YES];
 [self stop];
 if(isNinja || ytFromDrive){
  if(ytFromDrive){
   [@{@"fromDrive":@NO, @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/yt-launch-mode.plist" atomically:YES];
  }
  @try {
   AVAudioSession *s = [AVAudioSession sharedInstance];
   [s setCategory:AVAudioSessionCategoryPlayback error:nil];
   [s setActive:YES error:nil];
  } @catch(NSException *e) {}
  __block UIBackgroundTaskIdentifier holdBg = [[UIApplication sharedApplication] beginBackgroundTaskWithExpirationHandler:^{
   if(holdBg != UIBackgroundTaskInvalid){
    [[UIApplication sharedApplication] endBackgroundTask:holdBg];
    holdBg = UIBackgroundTaskInvalid;
   }
  }];
  if(holdBg != UIBackgroundTaskInvalid){
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(25.0*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
    if(holdBg != UIBackgroundTaskInvalid){
     [[UIApplication sharedApplication] endBackgroundTask:holdBg];
     holdBg = UIBackgroundTaskInvalid;
    }
   });
  }
  notify_post("com.codex.trd.launch.cardash");
 }
 [[UIApplication sharedApplication]openURL:[NSURL URLWithString:ytFromDrive?@"cardash://drive/enter":(isNinja?@"cardash://home":@"cardash://music")]];
}
@end
#import "RoadAudio.h"
#import "TRDNinjaAutoplay.h"
static BOOL TRDVoiceSearchInFlight = NO;
static void(*oldMusic)(id,SEL,id,NSUInteger);
static void Music(id obj,SEL sel,id queue,NSUInteger index){if(!TRDAutoStarting && !TRDRoadSkipInFlight)TRDManualPlaybackOverride(@"manual-selection");if(!TRDRoadSkipInFlight && (!TRDAutoStarting || ([queue isKindOfClass:[NSArray class]] && [(NSArray *)queue count] <= 1)) && !TRDVoiceSearchInFlight)queue=TRDExpandQueue(obj,queue,&index);oldMusic(obj,sel,queue,index);if(!TRDAutoStarting && !TRDVoiceSearchInFlight && !TRDRoadSkipInFlight){TRDSaveQueue();[TRDBrowseReturn selected:obj];}else if(TRDRoadSkipInFlight){TRDSaveQueue();}[TRDRoadAudio install];}
static void(*oldPause)(id,SEL);
static BOOL TRDReversePaused = NO;
static void AutoPause(id obj,SEL sel){if(!TRDAutoStarting && !TRDReversePaused)TRDManualPlaybackOverride(@"manual-pause");oldPause(obj,sel);TRDSaveQueue();}
static void(*oldSeek)(id,SEL,double);
static void AutoSeek(id obj,SEL sel,double seconds){if(!TRDAutoStarting)TRDManualPlaybackOverride(@"manual-seek");oldSeek(obj,sel,seconds);dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{TRDSaveQueue();});}
static void(*oldToggle)(id,SEL);
static void NinjaToggle(id obj,SEL sel){oldToggle(obj,sel);}
static void(*oldYT)(id,SEL,id,double);
static void YouTube(id obj,SEL sel,id watch,double at){
 gYTPlaybackInstance=obj;
 oldYT(obj,sel,watch,at);
 [TRDBrowseReturn selected:obj];
 [TRDRoadAudio install];[TRDFloatingHome installIfNeeded];[@{@"bundle":@"com.himais0giiiin.ytnine",@"at":[NSDate date]}writeToFile:@"/var/mobile/codex-car/last-media.plist" atomically:YES];
}
static void(*oldPod)(id,SEL,NSInteger);
static void Podcast(id obj,SEL sel,NSInteger index){oldPod(obj,sel,index);[TRDBrowseReturn selected:obj];}
static BOOL TypeIs(const char *allowed,char value){for(const char *p=allowed;*p;p++)if(*p==value)return YES;return NO;}
static BOOL Signature(Method method,const char *a,const char *b){if(!method||method_getNumberOfArguments(method)!=(b?4:3))return NO;char *r=method_copyReturnType(method),*x=method_copyArgumentType(method,2),*y=b?method_copyArgumentType(method,3):NULL;BOOL ok=r&&r[0]=='v'&&x&&TypeIs(a,x[0])&&(!b||(y&&TypeIs(b,y[0])));free(r);free(x);free(y);return ok;}

// Ninja Fullscreen Landscape Hooks
static void (*orig_SplitContainer_viewDidLayoutSubviews)(id, SEL);
static void Hook_SplitContainer_viewDidLayoutSubviews(id self, SEL _cmd) {
 if(orig_SplitContainer_viewDidLayoutSubviews) orig_SplitContainer_viewDidLayoutSubviews(self, _cmd);
 UIViewController *vc = (UIViewController *)self;
 UIWindow *win = vc.view.window ?: [UIApplication sharedApplication].keyWindow;
 CGRect bounds = win ? win.bounds : [UIScreen mainScreen].bounds;
 if(bounds.size.width < bounds.size.height) bounds = CGRectMake(0, 0, bounds.size.height, bounds.size.width);
 vc.view.frame = bounds;

 UIView *sidebar = [self respondsToSelector:@selector(sidebarView)] ? [self sidebarView] : nil;
 if(sidebar){
  sidebar.hidden = YES;
  sidebar.frame = CGRectMake(0, 0, 0, 0);
 }

 UIViewController *tab = [self respondsToSelector:@selector(tabController)] ? [self tabController] : nil;
 if(tab && tab.view){
  tab.view.frame = bounds;
  if([tab isKindOfClass:[UITabBarController class]]){
   UITabBarController *tbc = (UITabBarController *)tab;
   if(tbc.selectedViewController && tbc.selectedViewController.view){
    tbc.selectedViewController.view.frame = bounds;
    if([tbc.selectedViewController isKindOfClass:[UINavigationController class]]){
     UINavigationController *nav = (UINavigationController *)tbc.selectedViewController;
     if(nav.topViewController && nav.topViewController.view){
      nav.topViewController.view.frame = bounds;
     }
    }
   }
  }
 }
}

static void (*orig_TabBar_viewDidLayoutSubviews)(id, SEL);
static void Hook_TabBar_viewDidLayoutSubviews(id self, SEL _cmd) {
 if(orig_TabBar_viewDidLayoutSubviews) orig_TabBar_viewDidLayoutSubviews(self, _cmd);
 UITabBarController *tbc = (UITabBarController *)self;
 UIWindow *win = tbc.view.window ?: [UIApplication sharedApplication].keyWindow;
 CGRect bounds = win ? win.bounds : [UIScreen mainScreen].bounds;
 if(bounds.size.width < bounds.size.height) bounds = CGRectMake(0, 0, bounds.size.height, bounds.size.width);
 tbc.view.frame = bounds;

 CGFloat barH = (tbc.tabBar.frame.size.height > 20 ? tbc.tabBar.frame.size.height : 49.0);
 CGRect barFrame = CGRectMake(0, bounds.size.height - barH, bounds.size.width, barH);
 tbc.tabBar.frame = barFrame;
 tbc.tabBar.hidden = NO;
 [tbc.view bringSubviewToFront:tbc.tabBar];

 CGRect contentFrame = CGRectMake(0, 0, bounds.size.width, bounds.size.height - barH);
 if(tbc.selectedViewController && tbc.selectedViewController.view){
  tbc.selectedViewController.view.frame = contentFrame;
  if([tbc.selectedViewController isKindOfClass:[UINavigationController class]]){
   UINavigationController *nav = (UINavigationController *)tbc.selectedViewController;
   if(nav.topViewController && nav.topViewController.view){
    nav.topViewController.view.frame = contentFrame;
   }
  }
 }
}

static BOOL Hook_ShouldForcePortrait(id self, SEL _cmd, int index) {
 return NO;
}

static void Hook_EnforcePortrait(id self, SEL _cmd, int index) {
}

static NSUInteger Hook_SupportedOrientations(id self, SEL _cmd) {
 return UIInterfaceOrientationMaskLandscapeLeft | UIInterfaceOrientationMaskLandscapeRight;
}

static BOOL Hook_ShouldAutorotate(id self, SEL _cmd) {
 return YES;
}

static void TRDReturnToCarDashNowWithBgTask(UIBackgroundTaskIdentifier bgTask){
 @try {
  AVAudioSession *s = [AVAudioSession sharedInstance];
  [s setCategory:AVAudioSessionCategoryPlayback error:nil];
  [s setActive:YES error:nil];
 } @catch(NSException *e) {}
 void (^fireReturn)(void) = ^{
  if([UIApplication sharedApplication].applicationState == UIApplicationStateActive){
   notify_post("com.codex.trd.launch.cardash");
   [[UIApplication sharedApplication] openURL:[NSURL URLWithString:@"cardash://home"] options:@{} completionHandler:nil];
  }
 };
 fireReturn();
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.85*NSEC_PER_SEC)),dispatch_get_main_queue(),fireReturn);
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.90*NSEC_PER_SEC)),dispatch_get_main_queue(),fireReturn);
 if(bgTask != UIBackgroundTaskInvalid){
  UIBackgroundTaskIdentifier holdTask = bgTask;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(165.0*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
   [[UIApplication sharedApplication] endBackgroundTask:holdTask];
  });
 }
}

static void TRDWaitAndReturnToCarDash(id<TRDLTPlayerController> player, int triesLeft, UIBackgroundTaskIdentifier bgTask){
 if(triesLeft <= 0){
  // Only return to CarDash if audio is actually playing; if still buffering, give AVPlayer time so iOS never suspends silent app!
  BOOL playingNow = [player respondsToSelector:@selector(isPlaying)] && [player isPlaying];
  if(playingNow) TRDReturnToCarDashNowWithBgTask(bgTask);
  else if(bgTask != UIBackgroundTaskInvalid) [[UIApplication sharedApplication] endBackgroundTask:bgTask];
  return;
 }
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.35*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
  BOOL playing = [player respondsToSelector:@selector(isPlaying)] && [player isPlaying];
  double ct = [player respondsToSelector:@selector(currentTime)] ? [player currentTime] : 0.0;
  if(playing && isfinite(ct) && ct >= 0.85){
   TRDReturnToCarDashNowWithBgTask(bgTask);
  } else {
   TRDWaitAndReturnToCarDash(player, triesLeft - 1, bgTask);
  }
 });
}

static void TRDEnsurePlaybackAudioSession(id player, int retriesLeft);
static BOOL gVoiceSearchHandling = NO;
static void TRDHandleVoiceSearchIfPending(void){
 dispatch_async(dispatch_get_main_queue(),^{
  if(gVoiceSearchHandling) return;
  NSDictionary *req=[NSDictionary dictionaryWithContentsOfFile:VoiceSearchPlist];
  if(![req isKindOfClass:[NSDictionary class]])return;
  if(![req[@"pending"] boolValue])return;
  NSArray *rawItems = [req[@"items"] isKindOfClass:[NSArray class]] ? req[@"items"] : nil;
  NSInteger startIdx = [req[@"startIndex"] integerValue];
  NSString *q=[req[@"query"] isKindOfClass:[NSString class]]?req[@"query"]:@"";
  q=[q stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  NSDate *at=[req[@"at"] isKindOfClass:[NSDate class]]?req[@"at"]:nil;
  if((!q.length && !rawItems.count) || (at && [at timeIntervalSinceNow] < -40.0))return;

  gVoiceSearchHandling = YES;
  NSMutableDictionary *done=[req mutableCopy];
  done[@"pending"]=@NO;
  done[@"pickedAt"]=[NSDate date];
  [done writeToFile:VoiceSearchPlist atomically:YES];
  [@{@"status":@"searching",@"query":q?:@"queue",@"at":[NSDate date]} writeToFile:VoiceSearchLog atomically:YES];

  __block UIBackgroundTaskIdentifier bgTask = UIBackgroundTaskInvalid;
  bgTask = [[UIApplication sharedApplication] beginBackgroundTaskWithExpirationHandler:^{
   if(bgTask != UIBackgroundTaskInvalid){
    [[UIApplication sharedApplication] endBackgroundTask:bgTask];
    bgTask = UIBackgroundTaskInvalid;
   }
  }];

  Class ytCls=NSClassFromString(@"LTYouTubeClient");
  if(!ytCls || ![ytCls respondsToSelector:@selector(sharedClient)]){
   gVoiceSearchHandling = NO;
   [@{@"status":@"no_yt_client",@"query":q?:@"",@"at":[NSDate date]} writeToFile:VoiceSearchLog atomically:YES];
   TRDReturnToCarDashNowWithBgTask(bgTask);
   return;
  }
  id<TRDLTYouTubeClient> yt=[ytCls sharedClient];

  // Multi-song Playlist Queue Mode (1, 2, 3, 4 continuous playback!)
  if(rawItems.count > 0){
   NSUInteger cap = MIN((NSUInteger)25, rawItems.count);
   NSMutableArray *slots = [NSMutableArray arrayWithCapacity:cap];
   for(NSUInteger i=0; i<cap; i++) [slots addObject:[NSNull null]];
   dispatch_group_t grp = dispatch_group_create();
   Class trackCls = NSClassFromString(@"LTTrack");
   for(NSUInteger i=0; i<cap; i++){
    NSString *entry = [rawItems[i] isKindOfClass:[NSString class]] ? rawItems[i] : @"";
    NSString *vid = nil, *title = entry;
    NSRange sep = [entry rangeOfString:@"::"];
    if(sep.location == 11){
     vid = [entry substringToIndex:11];
     title = [entry substringFromIndex:13];
    } else if(entry.length == 11 && [[NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9_-]{11}$" options:0 error:nil] numberOfMatchesInString:entry options:0 range:NSMakeRange(0, 11)] == 1){
     vid = entry;
     title = @"";
    }
    NSString *searchQ = title.length ? title : (vid ?: entry);
    if(!searchQ.length) continue;
    dispatch_group_enter(grp);
    [yt searchVideosWithQuery:searchQ completion:^(NSArray *tracks, NSError *err){
     dispatch_async(dispatch_get_main_queue(), ^{
      id chosen = nil;
      if(tracks.count > 0){
       if(vid.length == 11){
        for(id cand in tracks){
         NSString *cVid = ([cand respondsToSelector:@selector(videoId)] && [[cand videoId] isKindOfClass:[NSString class]]) ? [cand videoId] : @"";
         if([cVid isEqualToString:vid]){ chosen = cand; break; }
        }
       }
       if(!chosen) chosen = tracks[0];
      }
      if(!chosen && vid.length == 11 && trackCls && [trackCls instancesRespondToSelector:NSSelectorFromString(@"setVideoId:")]){
       @try {
        id tr = [trackCls new];
        [tr setValue:vid forKey:@"videoId"];
        [tr setValue:(title.length ? title : vid) forKey:@"title"];
        [tr setValue:@"audioNINJA Queue" forKey:@"artist"];
        [tr setValue:@(210.0) forKey:@"duration"];
        [tr setValue:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", vid] forKey:@"thumbnail"];
        chosen = tr;
       } @catch(NSException *e){}
      }
      if(chosen) slots[i] = chosen;
      dispatch_group_leave(grp);
     });
    }];
   }
   dispatch_group_notify(grp, dispatch_get_main_queue(), ^{
    gVoiceSearchHandling = NO;
    NSMutableArray *finalTracks = [NSMutableArray array];
    NSInteger mappedStart = 0;
    for(NSUInteger i=0; i<cap; i++){
     if((NSInteger)i == startIdx) mappedStart = (NSInteger)finalTracks.count;
     if(slots[i] != [NSNull null]) [finalTracks addObject:slots[i]];
    }
    if(finalTracks.count > 0){
     if(mappedStart >= (NSInteger)finalTracks.count) mappedStart = 0;
     TRDNormalizeNinjaOutput();
     Class plCls=NSClassFromString(@"LTPlayerController");
     id<TRDLTPlayerController> player=(plCls && [plCls respondsToSelector:@selector(sharedController)])?[plCls sharedController]:nil;
     TRDEnsurePlaybackAudioSession(player, 3);
     if(player && [player respondsToSelector:@selector(playQueue:atIndex:)]){
      TRDVoiceSearchInFlight = YES;
      [player playQueue:finalTracks atIndex:mappedStart];
      TRDVoiceSearchInFlight = NO;
      TRDEnsurePlaybackAudioSession(player, 3);
      TRDSaveQueue();
      [@{@"status":@"playing_queue",@"count":@(finalTracks.count),@"index":@(mappedStart),@"at":[NSDate date]} writeToFile:VoiceSearchLog atomically:YES];
      TRDWaitAndReturnToCarDash(player, 28, bgTask);
      return;
     }
    }
    if(bgTask != UIBackgroundTaskInvalid) [[UIApplication sharedApplication] endBackgroundTask:bgTask];
   });
   return;
  }

  __block BOOL searchFinished = NO;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(10.0*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
   if(!searchFinished){
    searchFinished = YES;
    gVoiceSearchHandling = NO;
    [@{@"status":@"timeout",@"query":q,@"at":[NSDate date]} writeToFile:VoiceSearchLog atomically:YES];
    if(bgTask != UIBackgroundTaskInvalid) [[UIApplication sharedApplication] endBackgroundTask:bgTask];
   }
  });
  [yt searchVideosWithQuery:q completion:^(NSArray *tracks, NSError *error){
   dispatch_async(dispatch_get_main_queue(),^{
    if(searchFinished) return;
    searchFinished = YES;
    gVoiceSearchHandling = NO;
    if(tracks && tracks.count > 0){
     TRDNormalizeNinjaOutput();
     Class plCls=NSClassFromString(@"LTPlayerController");
     id<TRDLTPlayerController> player=(plCls && [plCls respondsToSelector:@selector(sharedController)])?[plCls sharedController]:nil;
     TRDEnsurePlaybackAudioSession(player, 3);
     if(player && [player respondsToSelector:@selector(playQueue:atIndex:)]){
      TRDVoiceSearchInFlight = YES;
      [player playQueue:tracks atIndex:0];
      TRDVoiceSearchInFlight = NO;
      TRDEnsurePlaybackAudioSession(player, 3);
      TRDSaveQueue();
      [@{@"status":@"playing",@"query":q,@"count":@(tracks.count),@"at":[NSDate date]} writeToFile:VoiceSearchLog atomically:YES];
      TRDWaitAndReturnToCarDash(player, 28, bgTask);
      return;
     }
    }
    [@{@"status":@"not_found",@"query":q,@"error":error.localizedDescription?:@"empty",@"at":[NSDate date]} writeToFile:VoiceSearchLog atomically:YES];
    if(bgTask != UIBackgroundTaskInvalid) [[UIApplication sharedApplication] endBackgroundTask:bgTask];
   });
  }];
 });
}

static void (*orig_LTPlayer_downloadAndPlayURL)(id, SEL, NSString *, NSString *) = NULL;
static NSURLSessionDataTask *gTRDActiveChunkTask = nil;
static NSURLSession *gTRDAndroidPlayerSession = nil;
static NSMutableDictionary *gTRDRealDurationByVid = nil;

static NSString *TRDCurrentNinjaVid(id player){
 if(!player){
  Class plCls = NSClassFromString(@"LTPlayerController");
  if(plCls && [plCls respondsToSelector:@selector(sharedController)]) player = [plCls sharedController];
 }
 if(!player) return nil;
 @try {
  NSString *v = [player valueForKey:@"streamVideoId"];
  if([v isKindOfClass:[NSString class]] && v.length == 11) return v;
  v = [player valueForKey:@"pendingVideoId"];
  if([v isKindOfClass:[NSString class]] && v.length == 11) return v;
  NSArray *q = [player respondsToSelector:@selector(queue)] ? [(id<TRDBrowseNinjaPlayer>)player queue] : nil;
  NSInteger idx = [player respondsToSelector:@selector(currentIndex)] ? [(id<TRDBrowseNinjaPlayer>)player currentIndex] : -1;
  if([q isKindOfClass:[NSArray class]] && idx >= 0 && idx < (NSInteger)q.count){
   id tr = q[idx];
   if([tr respondsToSelector:@selector(videoId)]){
    NSString *qv = [tr videoId];
    if([qv isKindOfClass:[NSString class]] && qv.length == 11) return qv;
   }
  }
 } @catch(NSException *e){}
 return nil;
}

static double (*orig_LTPlayer_duration)(id, SEL) = NULL;
static double Hook_LTPlayer_duration(id self, SEL _cmd){
 double origDur = orig_LTPlayer_duration ? orig_LTPlayer_duration(self, _cmd) : 0.0;
 NSString *vid = TRDCurrentNinjaVid(self);
 double realDur = (vid.length && gTRDRealDurationByVid) ? [gTRDRealDurationByVid[vid] doubleValue] : 0.0;
 if(realDur > 5.0 && (!isfinite(origDur) || origDur <= 0.0 || origDur > realDur * 1.15 || origDur < realDur * 0.65)){
  return realDur;
 }
 return origDur;
}

static void (*orig_MPNowPlaying_setInfo)(id, SEL, NSDictionary *) = NULL;
static void Hook_MPNowPlaying_setInfo(id self, SEL _cmd, NSDictionary *info){
 NSDictionary *outInfo = info;
 if([info isKindOfClass:[NSDictionary class]] && gTRDRealDurationByVid.count > 0){
  NSString *vid = TRDCurrentNinjaVid(nil);
  double realDur = (vid.length) ? [gTRDRealDurationByVid[vid] doubleValue] : 0.0;
  if(realDur > 5.0){
   double curDur = [info[MPMediaItemPropertyPlaybackDuration] doubleValue];
   if(!isfinite(curDur) || curDur <= 0.0 || curDur > realDur * 1.15 || curDur < realDur * 0.65){
    NSMutableDictionary *m = [info mutableCopy];
    m[MPMediaItemPropertyPlaybackDuration] = @(realDur);
    outInfo = m;
   }
  }
 }
 if(orig_MPNowPlaying_setInfo) orig_MPNowPlaying_setInfo(self, _cmd, outInfo);
}

static void TRDFetchStreamChunk(id player, NSString *urlString, NSString *vid, NSUInteger gen, dispatch_queue_t sq, long long offset, long long knownTotal){
 dispatch_async(sq, ^{
  if([[player valueForKey:@"streamGeneration"] unsignedIntegerValue] != gen) return;
  // 0.15s fast start on chunk 0, 1MB chunks afterward for muxed itag=18 (512KB for non-muxed fallback)
  BOOL isMuxed = NO;
  @try { isMuxed = [[player valueForKey:@"pendingMuxed"] boolValue]; } @catch(NSException *e) {}
  long long chunkSize = (offset == 0 || !isMuxed) ? 524288 : 1048576;
  long long endByte = (knownTotal > 0) ? MIN(knownTotal - 1, offset + chunkSize - 1) : (offset + chunkSize - 1);
  NSURL *u = [NSURL URLWithString:urlString];
  if(!u) return;
  NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30.0];
  [req setValue:[NSString stringWithFormat:@"bytes=%lld-%lld", offset, endByte] forHTTPHeaderField:@"Range"];
  NSString *chunkUA = @"com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip";
  if([urlString containsString:@"c=VISIONOS"]){
   chunkUA = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
  } else if([urlString containsString:@"c=ANDROID_VR"]){
   chunkUA = @"com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip";
  } else if([urlString containsString:@"c=IOS"]){
   chunkUA = @"com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";
  }
  [req setValue:chunkUA forHTTPHeaderField:@"User-Agent"];
  NSURLSession *chunkSess = gTRDAndroidPlayerSession ?: [NSURLSession sharedSession];
  NSURLSessionDataTask *task = [chunkSess dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err){
   NSInteger status = [resp isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)resp statusCode] : 0;
   long long totalLen = knownTotal;
   if([resp isKindOfClass:[NSHTTPURLResponse class]]){
    NSString *cr = [[(NSHTTPURLResponse *)resp allHeaderFields] objectForKey:@"Content-Range"] ?: [[(NSHTTPURLResponse *)resp allHeaderFields] objectForKey:@"content-range"];
    if([cr isKindOfClass:[NSString class]]){
     NSRange sl = [cr rangeOfString:@"/"];
     if(sl.location != NSNotFound){
      long long parsed = [[cr substringFromIndex:sl.location + 1] longLongValue];
      if(parsed > 0) totalLen = parsed;
     }
    }
    if(totalLen <= 0 && status == 200 && data.length > 0) totalLen = (long long)data.length;
   }
   dispatch_async(sq, ^{
    if([[player valueForKey:@"streamGeneration"] unsignedIntegerValue] != gen) return;
    {
     NSString *trLine = [NSString stringWithFormat:@"vid=%@ off=%lld st=%ld len=%lu tot=%lld err=%@\n", vid?:@"", offset, (long)status, (unsigned long)data.length, totalLen, err.localizedDescription?:@""];
     NSString *trPath = @"/var/mobile/codex-car/stream-chunk-trace.txt";
     if(offset == 0){
      [trLine writeToFile:trPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
     } else {
      NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:trPath];
      if(fh){ [fh seekToEndOfFile]; [fh writeData:[trLine dataUsingEncoding:NSUTF8StringEncoding]]; [fh closeFile]; }
     }
    }
    if(err || status >= 400 || !data.length){
     NSMutableData *curSd = [player valueForKey:@"streamData"];
     static NSUInteger sLastMidRetryGen = 0;
     static int sMidRetryCount = 0;
     if(sLastMidRetryGen != gen){ sLastMidRetryGen = gen; sMidRetryCount = 0; }
     if(status == 403 && offset > 0 && curSd && curSd.length >= 524288 && sMidRetryCount < 2){
      sMidRetryCount++;
      [@{@"status":@(status), @"offset":@(offset), @"retry":@(sMidRetryCount), @"vid":vid?:@"", @"err":@"403-mid-refresh", @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/stream-chunk-error.plist" atomically:YES];
      dispatch_async(dispatch_get_main_queue(), ^{
       if([[player valueForKey:@"streamGeneration"] unsignedIntegerValue] != gen) return;
       id yt = [NSClassFromString(@"LTYouTubeClient") respondsToSelector:@selector(sharedClient)] ? [NSClassFromString(@"LTYouTubeClient") sharedClient] : nil;
       if([yt respondsToSelector:@selector(invalidateCachedStreamURLForVideo:)]){
        [yt invalidateCachedStreamURLForVideo:vid];
       }
       if(yt && [yt respondsToSelector:@selector(streamURLForVideo:completion:)]){
        [yt performSelector:@selector(streamURLForVideo:completion:) withObject:vid withObject:^(NSString *freshURL, BOOL muxed, NSInteger kbps, NSError *fetchErr){
         if([[player valueForKey:@"streamGeneration"] unsignedIntegerValue] != gen) return;
         if(!fetchErr && freshURL.length){
          TRDFetchStreamChunk(player, freshURL, vid, gen, sq, offset, totalLen);
         } else {
          dispatch_async(sq, ^{
           if([[player valueForKey:@"streamGeneration"] unsignedIntegerValue] != gen) return;
           NSMutableData *sdNow = [player valueForKey:@"streamData"];
           [player setValue:@((long long)sdNow.length) forKey:@"streamExpectedLength"];
           [player setValue:@YES forKey:@"streamDownloadFinished"];
           if([player respondsToSelector:@selector(processPendingResourceRequestsOnStreamQueue)]){
            [player performSelector:@selector(processPendingResourceRequestsOnStreamQueue)];
           }
          });
         }
        }];
       }
      });
      return;
     }
     if(!isMuxed && status == 403 && curSd && curSd.length >= 524288){
      [@{@"status":@(status), @"offset":@(offset), @"started":@([[player valueForKey:@"streamPlayerStarted"] boolValue]), @"vid":vid?:@"", @"err":@"403-truncated", @"bytes":@(curSd.length), @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/stream-chunk-error.plist" atomically:YES];
      [player setValue:@((long long)curSd.length) forKey:@"streamExpectedLength"];
      [player setValue:@YES forKey:@"streamDownloadFinished"];
      if([player respondsToSelector:@selector(processPendingResourceRequestsOnStreamQueue)]){
       [player performSelector:@selector(processPendingResourceRequestsOnStreamQueue)];
      }
      return;
     }
     [@{@"status":@(status ?: -1), @"offset":@(offset), @"started":@([[player valueForKey:@"streamPlayerStarted"] boolValue]), @"vid":vid?:@"", @"err":err.localizedDescription?:@"http", @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/stream-chunk-error.plist" atomically:YES];
     [player setValue:@(status ?: -1) forKey:@"streamHTTPStatus"];
     NSError *dlErr = err ?: [NSError errorWithDomain:NSURLErrorDomain code:(status ?: -1) userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"Stream HTTP %ld", (long)status]}];
     [player setValue:dlErr forKey:@"streamDownloadError"];
     if([player respondsToSelector:@selector(processPendingResourceRequestsOnStreamQueue)]){
      [player performSelector:@selector(processPendingResourceRequestsOnStreamQueue)];
     }
     dispatch_async(dispatch_get_main_queue(), ^{
      if([[player valueForKey:@"streamGeneration"] unsignedIntegerValue] != gen) return;
      id yt = [NSClassFromString(@"LTYouTubeClient") respondsToSelector:@selector(sharedClient)] ? [NSClassFromString(@"LTYouTubeClient") sharedClient] : nil;
      if([yt respondsToSelector:@selector(invalidateCachedStreamURLForVideo:)]){
       [yt invalidateCachedStreamURLForVideo:vid];
      }
      BOOL started = [[player valueForKey:@"streamPlayerStarted"] boolValue];
      BOOL retried = [[player valueForKey:@"streamRetriedAfterFailure"] boolValue];
      if(!started && !retried && yt && [yt respondsToSelector:@selector(streamURLForVideo:completion:)]){
       [player setValue:@YES forKey:@"streamRetriedAfterFailure"];
       NSMutableData *sdReset = [player valueForKey:@"streamData"];
       dispatch_async(sq, ^{ if([[player valueForKey:@"streamGeneration"] unsignedIntegerValue] == gen) [sdReset setLength:0]; });
       [yt performSelector:@selector(streamURLForVideo:completion:) withObject:vid withObject:^(NSString *newURL, BOOL muxed, NSInteger kbps, NSError *fetchErr){
        if([[player valueForKey:@"streamGeneration"] unsignedIntegerValue] != gen) return;
        if(fetchErr || !newURL.length){
         [player setValue:@NO forKey:@"isLoading"];
         if([player respondsToSelector:@selector(showError:)]) [player performSelector:@selector(showError:) withObject:(fetchErr ?: dlErr)];
         [[NSNotificationCenter defaultCenter] postNotificationName:@"LTPlayerStateDidChangeNotification" object:player];
         return;
        }
        [player setValue:@(muxed) forKey:@"pendingMuxed"];
        [player setValue:@(kbps) forKey:@"audioBitrateKbps"];
        ((void(*)(id,SEL,NSString *,NSString *))objc_msgSend)(player, @selector(downloadAndPlayURL:videoId:), newURL, vid);
       }];
       return;
      }
      [player setValue:@NO forKey:@"isLoading"];
      [[NSNotificationCenter defaultCenter] postNotificationName:@"LTPlayerStateDidChangeNotification" object:player];
      if(!started && [player respondsToSelector:@selector(showError:)]){
       [player performSelector:@selector(showError:) withObject:dlErr];
      }
     });
     return;
    }

    [player setValue:@(206) forKey:@"streamHTTPStatus"];
    if(totalLen > 0) [player setValue:@(totalLen) forKey:@"streamExpectedLength"];
    NSMutableData *sd = [player valueForKey:@"streamData"];
    if(sd) [sd appendData:data];
    long long nextOffset = offset + (long long)data.length;
    BOOL done = (status == 200) || (totalLen > 0 && nextOffset >= totalLen) || (data.length < chunkSize && totalLen <= 0);
    if(done){
     [player setValue:@YES forKey:@"streamDownloadFinished"];
     [@{@"vid":vid?:@"", @"bytes":@(sd.length), @"expected":@(totalLen), @"status":@(status), @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/stream-chunk-ok.plist" atomically:YES];
    }
    if([player respondsToSelector:@selector(processPendingResourceRequestsOnStreamQueue)]){
     [player performSelector:@selector(processPendingResourceRequestsOnStreamQueue)];
    }
    NSUInteger curLen = sd.length;
    BOOL started = [[player valueForKey:@"streamPlayerStarted"] boolValue];
    if((curLen >= 163840 || done) && !started){
     dispatch_async(dispatch_get_main_queue(), ^{
      if([[player valueForKey:@"streamGeneration"] unsignedIntegerValue] == gen &&
         ![[player valueForKey:@"streamPlayerStarted"] boolValue] &&
         [[player valueForKey:@"pendingVideoId"] isEqualToString:vid]){
       if([player respondsToSelector:@selector(startProgressiveAVPlayer)]){
        [player performSelector:@selector(startProgressiveAVPlayer)];
       }
      }
     });
    }
    if(!done){
     TRDFetchStreamChunk(player, urlString, vid, gen, sq, nextOffset, totalLen);
    }
   });
  }];
  gTRDActiveChunkTask = task;
  [task resume];
 });
}

static id gTRDHlsEndObserver = nil;

static void Hook_LTPlayer_downloadAndPlayURL(id self, SEL _cmd, NSString *urlString, NSString *videoId){
 if(![urlString isKindOfClass:[NSString class]] || !urlString.length || [urlString hasPrefix:@"file:"]){
  if(orig_LTPlayer_downloadAndPlayURL) orig_LTPlayer_downloadAndPlayURL(self, _cmd, urlString, videoId);
  return;
 }
 NSUInteger gen = [[self valueForKey:@"streamGeneration"] unsignedIntegerValue] + 1;
 [self setValue:@(gen) forKey:@"streamGeneration"];
 NSString *vid = [self valueForKey:@"pendingVideoId"] ?: videoId;
 [self setValue:vid forKey:@"streamVideoId"];
 [self setValue:urlString forKey:@"streamURLString"];
 [self setValue:@NO forKey:@"streamPlayerStarted"];
 [self setValue:@NO forKey:@"streamAudioLogged"];
 id oldConn = [self valueForKey:@"streamConnection"];
 if([oldConn respondsToSelector:@selector(cancel)]) [oldConn cancel];
 [self setValue:nil forKey:@"streamConnection"];
 if(gTRDActiveChunkTask){ [gTRDActiveChunkTask cancel]; gTRDActiveChunkTask = nil; }

 // Native HLS audio (.m3u8 / itag=234) — ZERO 1MB 403 cutoff, exact duration, works in car on 4G/5G!
 if([urlString containsString:@"/hls_playlist/"] || [urlString containsString:@".m3u8"]){
  if(gTRDHlsEndObserver){
   [[NSNotificationCenter defaultCenter] removeObserver:gTRDHlsEndObserver];
   gTRDHlsEndObserver = nil;
  }
  @try {
   AVPlayer *oldMP = [self valueForKey:@"moviePlayer"];
   if([oldMP isKindOfClass:[AVPlayer class]]){ [oldMP pause]; [oldMP replaceCurrentItemWithPlayerItem:nil]; }
  } @catch(NSException *e){}
  @try {
   AVAudioPlayer *oldAP = [self valueForKey:@"audioPlayer"];
   if([oldAP isKindOfClass:[AVAudioPlayer class]]){ [oldAP stop]; }
  } @catch(NSException *e){}

  NSString *vosUA = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
  NSURL *hlsURL = [NSURL URLWithString:urlString];
  AVURLAsset *asset = [AVURLAsset URLAssetWithURL:hlsURL options:@{@"AVURLAssetHTTPHeaderFieldsKey": @{@"User-Agent": vosUA}}];
  AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:asset];
  AVPlayer *mp = [AVPlayer playerWithPlayerItem:item];
  mp.volume = 1.0f;
  mp.muted = NO;
  @try { [self setValue:mp forKey:@"moviePlayer"]; } @catch(NSException *e){}
  @try { [self setValue:item forKey:@"playerItem"]; } @catch(NSException *e){}
  @try { [self setValue:@YES forKey:@"streamPlayerStarted"]; } @catch(NSException *e){}
  @try { [self setValue:@NO forKey:@"isLoading"]; } @catch(NSException *e){}
  @try { [self setValue:@(200) forKey:@"streamHTTPStatus"]; } @catch(NSException *e){}

  __weak id weakPlayer = self;
  gTRDHlsEndObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:item queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note){
   id p = weakPlayer;
   if(!p) return;
   if([[p valueForKey:@"streamGeneration"] unsignedIntegerValue] != gen) return;
   SEL nextSel = NSSelectorFromString(@"nextTrack");
   if([p respondsToSelector:nextSel]){
    ((void(*)(id,SEL))objc_msgSend)(p, nextSel);
   }
  }];

  TRDEnsurePlaybackAudioSession(self, 3);
  [mp play];
  [[NSNotificationCenter defaultCenter] postNotificationName:@"LTPlayerStateDidChangeNotification" object:self];
  SEL updNP = NSSelectorFromString(@"updateNowPlayingInfo");
  if([self respondsToSelector:updNP]) ((void(*)(id,SEL))objc_msgSend)(self, updNP);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
   id p = weakPlayer;
   if(!p || [[p valueForKey:@"streamGeneration"] unsignedIntegerValue] != gen) return;
   if([p respondsToSelector:updNP]) ((void(*)(id,SEL))objc_msgSend)(p, updNP);
   notify_post("com.codex.trd.music.refresh");
  });
  [@{@"vid":vid?:@"", @"mode":@"visionos-hls-234", @"status":@(200), @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/stream-chunk-ok.plist" atomically:YES];
  return;
 }

 Ivar qIvar = class_getInstanceVariable([self class], "_streamQueue");
 dispatch_queue_t sq = qIvar ? (dispatch_queue_t)object_getIvar(self, qIvar) : nil;
 if(!sq) sq = dispatch_get_main_queue();

 dispatch_async(sq, ^{
  if([[self valueForKey:@"streamGeneration"] unsignedIntegerValue] != gen) return;
  [self setValue:@(0) forKey:@"streamHTTPStatus"];
  [self setValue:@(0LL) forKey:@"streamExpectedLength"];
  [self setValue:@NO forKey:@"streamDownloadFinished"];
  [self setValue:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil] forKey:@"streamDownloadError"];
  if([self respondsToSelector:@selector(processPendingResourceRequestsOnStreamQueue)]){
   [self performSelector:@selector(processPendingResourceRequestsOnStreamQueue)];
  }
  NSMutableArray *reqs = [self valueForKey:@"pendingResourceRequests"];
  if(!reqs) [self setValue:[NSMutableArray array] forKey:@"pendingResourceRequests"];
  else [reqs removeAllObjects];
  [self setValue:nil forKey:@"streamDownloadError"];
  [self setValue:[NSMutableData data] forKey:@"streamData"];
 });

 TRDFetchStreamChunk(self, urlString, vid, gen, sq, 0, 0);
}

static void TRDEnsurePlaybackAudioSession(id player, int retriesLeft){
 @try {
  AVAudioSession *sess = [AVAudioSession sharedInstance];
  NSError *catErr = nil, *actErr = nil;
  [sess setCategory:AVAudioSessionCategoryPlayback error:&catErr];
  BOOL ok = [sess setActive:YES error:&actErr];
  AVPlayer *mp = nil;
  @try { mp = [player valueForKey:@"moviePlayer"]; } @catch(NSException *e) {}
  AVAudioPlayer *ap = nil;
  @try { ap = [player valueForKey:@"audioPlayer"]; } @catch(NSException *e) {}
  if(mp){
   if([mp respondsToSelector:@selector(setVolume:)]) mp.volume = 1.0f;
   if([mp respondsToSelector:@selector(setMuted:)]) mp.muted = NO;
  }
  if(ap) ap.volume = 1.0f;
  [@{
   @"ok":@(ok),
   @"code":@(actErr ? actErr.code : 0),
   @"catErr":catErr.localizedDescription?:@"",
   @"actErr":actErr.localizedDescription?:@"",
   @"category":sess.category?:@"",
   @"outVol":@(sess.outputVolume),
   @"mpVol":@(mp ? mp.volume : -1.0f),
   @"mpMuted":@(mp ? mp.muted : NO),
   @"mpRate":@(mp ? mp.rate : -1.0f),
   @"appState":@((long)[UIApplication sharedApplication].applicationState),
   @"at":[NSDate date]
  } writeToFile:@"/var/mobile/codex-car/ninja-audio-session.plist" atomically:YES];
  if(!ok){
   if(retriesLeft > 0){
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.25*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
     TRDEnsurePlaybackAudioSession(player, retriesLeft - 1);
    });
   } else if([UIApplication sharedApplication].applicationState != UIApplicationStateActive){
    notify_post("com.codex.trd.music.needfg");
   }
  }
 } @catch(NSException *e) {}
}

static void (*orig_LTPlayer_configureAudioSession)(id, SEL) = NULL;
static void Hook_LTPlayer_configureAudioSession(id self, SEL _cmd){
 if(orig_LTPlayer_configureAudioSession) orig_LTPlayer_configureAudioSession(self, _cmd);
 TRDEnsurePlaybackAudioSession(self, 3);
}

static void (*orig_LTPlayer_playMovie)(id, SEL) = NULL;
static void Hook_LTPlayer_playMovie(id self, SEL _cmd){
 if(orig_LTPlayer_playMovie) orig_LTPlayer_playMovie(self, _cmd);
 TRDEnsurePlaybackAudioSession(self, 3);
}

static void (*orig_LTYouTube_postToHost)(id, SEL, NSString *, NSString *, NSDictionary *, void (^)(id, NSError *)) = NULL;
static void Hook_LTYouTube_postToHost(id self, SEL _cmd, NSString *host, NSString *path, NSDictionary *body, void (^completion)(id, NSError *)){
 if([path isEqualToString:@"player"] && completion){
  NSString *cliName = [body isKindOfClass:[NSDictionary class]] ? (body[@"context"][@"client"][@"clientName"] ?: @"") : @"";
  void (^origComp)(id, NSError *) = [completion copy];
  void (^processPlayerJson)(id, NSError *) = ^(id json, NSError *err){
   id outJson = json;
   NSUInteger fmCount = 0;
   BOOL hasItag18 = NO;
   BOOL stripped = NO;
   NSString *reqVid = [body isKindOfClass:[NSDictionary class]] ? (body[@"videoId"] ?: @"") : @"";
   BOOL hasVisionOS140 = NO;
   NSDictionary *vosFmt140 = nil;
   if(!err && [json isKindOfClass:[NSDictionary class]]){
    double realSec = 0.0;
    NSDictionary *vDet = [json[@"videoDetails"] isKindOfClass:[NSDictionary class]] ? json[@"videoDetails"] : nil;
    if(vDet[@"lengthSeconds"]) realSec = [vDet[@"lengthSeconds"] doubleValue];
    NSDictionary *sd = json[@"streamingData"];
    if([sd isKindOfClass:[NSDictionary class]]){
     for(NSDictionary *af in (sd[@"adaptiveFormats"] ?: @[])){
      if([af isKindOfClass:[NSDictionary class]] && [af[@"itag"] intValue] == 140 && [af[@"url"] isKindOfClass:[NSString class]] && ([af[@"url"] containsString:@"c=VISIONOS"] || [af[@"url"] containsString:@"/hls_playlist/"])){
       hasVisionOS140 = YES;
       vosFmt140 = af;
       if(realSec <= 0.0 && af[@"approxDurationMs"]) realSec = [af[@"approxDurationMs"] doubleValue] / 1000.0;
       fmCount = 1;
       break;
      }
     }
     if(reqVid.length == 11 && realSec > 5.0){
      if(!gTRDRealDurationByVid) gTRDRealDurationByVid = [NSMutableDictionary dictionary];
      gTRDRealDurationByVid[reqVid] = @(realSec);
     }
     if(hasVisionOS140 && vosFmt140){
      NSMutableDictionary *mj = [json mutableCopy];
      NSMutableDictionary *msd = [sd mutableCopy];
      [msd removeObjectForKey:@"formats"];
      [msd removeObjectForKey:@"hlsManifestUrl"];
      [msd removeObjectForKey:@"dashManifestUrl"];
      msd[@"adaptiveFormats"] = @[vosFmt140];
      mj[@"streamingData"] = msd;
      outJson = mj;
      stripped = YES;
     } else {
     NSString *cleanBase = TRDGetReachableProxyBase();
     if(cleanBase.length > 8 && reqVid.length == 11){
      NSString *proxyStreamURL = [NSString stringWithFormat:@"%@/stream/%@", cleanBase, reqVid];
      NSString *origDurMs = nil;
      for(NSDictionary *af in (sd[@"adaptiveFormats"] ?: @[])){
       if([af isKindOfClass:[NSDictionary class]] && [af[@"itag"] intValue] == 140 && [af[@"approxDurationMs"] isKindOfClass:[NSString class]]){
        origDurMs = af[@"approxDurationMs"];
        break;
       }
      }
      NSMutableDictionary *fmt140 = [@{@"itag":@140, @"url":proxyStreamURL, @"mimeType":@"audio/mp4; codecs=\"mp4a.40.2\"", @"audioQuality":@"AUDIO_QUALITY_MEDIUM", @"averageBitrate":@128000, @"bitrate":@128000} mutableCopy];
      if(origDurMs.length) fmt140[@"approxDurationMs"] = origDurMs;
      NSMutableDictionary *mj = [json mutableCopy];
      NSMutableDictionary *msd = [sd mutableCopy];
      [msd removeObjectForKey:@"formats"];
      msd[@"adaptiveFormats"] = @[fmt140];
      mj[@"streamingData"] = msd;
      outJson = mj;
      hasItag18 = NO;
      stripped = YES;
      fmCount = 1;
     } else {
      NSArray *formats = sd[@"formats"];
      if([formats isKindOfClass:[NSArray class]]){
       fmCount = formats.count;
       for(NSDictionary *f in formats){
        if([f isKindOfClass:[NSDictionary class]] && [f[@"itag"] intValue] == 18 && [f[@"url"] isKindOfClass:[NSString class]] && [f[@"url"] length] > 0){
         hasItag18 = YES;
         break;
        }
       }
      }
      // YouTube ANDROID adaptiveFormats (itag=140) returns HTTP 403 past 1 MB without PO-token,
      // whereas progressive muxed itag=18 downloads 100% cleanly over Range 206! Prefer itag=18 whenever present.
      if(hasItag18){
       NSMutableDictionary *mj = [json mutableCopy];
       NSMutableDictionary *msd = [sd mutableCopy];
       [msd removeObjectForKey:@"adaptiveFormats"];
       mj[@"streamingData"] = msd;
       outJson = mj;
       stripped = YES;
      }
     }
     }
    }
   }
   [@{@"vid":reqVid, @"client":(hasVisionOS140 ? @"VISIONOS" : cliName), @"fmCount":@(fmCount), @"has18":@(hasItag18), @"stripped":@(stripped), @"host":(hasVisionOS140 ? @"visionos-direct" : ([cliName isEqualToString:@"ANDROID"] ? @"youtubei.googleapis.com" : (host ?: @""))), @"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/yt-player-hook.plist" atomically:YES];
   origComp(outJson, err);
  };

  if([cliName isEqualToString:@"ANDROID"]){
   if(!gTRDAndroidPlayerSession){
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.HTTPMaximumConnectionsPerHost = 6;
    cfg.timeoutIntervalForRequest = 12.0;
    cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    gTRDAndroidPlayerSession = [NSURLSession sessionWithConfiguration:cfg];
   }
   NSMutableDictionary *sendBody = [body mutableCopy];
   @try {
    NSMutableDictionary *mc = [body[@"context"] mutableCopy];
    NSMutableDictionary *ml = [body[@"context"][@"client"] mutableCopy];
    [ml removeObjectForKey:@"visitorData"];
    mc[@"client"] = ml;
    sendBody[@"context"] = mc;
   } @catch(NSException *e) {}

   void (^sendAndroidFallback)(void) = ^{
    void (^sendGapi)(NSDictionary *, void (^)(id, NSError *)) = ^(NSDictionary *reqDict, void (^cb)(id, NSError *)){
     NSData *payload = [NSJSONSerialization dataWithJSONObject:reqDict options:0 error:nil];
     NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://youtubei.googleapis.com/youtubei/v1/player?prettyPrint=false"] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:12.0];
     req.HTTPMethod = @"POST";
     [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
     [req setValue:@"com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip" forHTTPHeaderField:@"User-Agent"];
     [req setValue:@"3" forHTTPHeaderField:@"X-YouTube-Client-Name"];
     [req setValue:@"20.10.38" forHTTPHeaderField:@"X-YouTube-Client-Version"];
     req.HTTPBody = payload;
     [[gTRDAndroidPlayerSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *connErr){
      id obj = (!connErr && data.length) ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
      dispatch_async(dispatch_get_main_queue(), ^{
       cb(obj, connErr);
      });
     }] resume];
    };

    sendGapi(sendBody, ^(id obj, NSError *connErr){
     BOOL has18 = NO;
     if([obj isKindOfClass:[NSDictionary class]]){
      for(NSDictionary *f in (obj[@"streamingData"][@"formats"] ?: @[])){
       if([f isKindOfClass:[NSDictionary class]] && [f[@"itag"] intValue] == 18 && [f[@"url"] length] > 0){ has18 = YES; break; }
      }
     }
     if(has18 || connErr || !obj){
      processPlayerJson(obj, connErr);
      return;
     }
     // Retry once with gl=US if gl=TH had fm=0 (and vice versa)
     NSMutableDictionary *altBody = [sendBody mutableCopy];
     NSMutableDictionary *altCtx = [sendBody[@"context"] mutableCopy];
     NSMutableDictionary *altCli = [sendBody[@"context"][@"client"] mutableCopy];
     altCli[@"gl"] = [altCli[@"gl"] isEqualToString:@"TH"] ? @"US" : @"TH";
     altCtx[@"client"] = altCli;
     altBody[@"context"] = altCtx;
     sendGapi(altBody, ^(id obj2, NSError *connErr2){
      BOOL altHas18 = NO;
      if([obj2 isKindOfClass:[NSDictionary class]]){
       for(NSDictionary *f in (obj2[@"streamingData"][@"formats"] ?: @[])){
        if([f isKindOfClass:[NSDictionary class]] && [f[@"itag"] intValue] == 18 && [f[@"url"] length] > 0){ altHas18 = YES; break; }
       }
      }
      processPlayerJson((altHas18 && obj2) ? obj2 : obj, connErr);
     });
    });
   };

   // Stage 1 (PRIMARY — works in car on 4G/5G hotspot AND at home without PC!):
   // VISIONOS 1.02 + visitorData returns full-length direct itag=140 M4A past 1MB (0% 403 cutoff!)
   static NSString *gTRDVisionOSVD = nil;
   static NSTimeInterval gTRDVisionOSVDAt = 0;
   NSString *vosUA = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
   NSDictionary *vosClientBase = @{
    @"clientName": @"VISIONOS",
    @"clientVersion": @"1.02",
    @"deviceMake": @"Apple",
    @"deviceModel": @"RealityDevice17,1",
    @"userAgent": vosUA,
    @"osName": @"visionOS",
    @"osVersion": @"26.5.23O471",
    @"hl": @"th",
    @"gl": @"TH"
   };
   NSString *vidForVOS = [body isKindOfClass:[NSDictionary class]] ? (body[@"videoId"] ?: @"") : @"";
   void (^runVisionOSPlayer)(NSString *) = ^(NSString *vdStr){
    NSMutableDictionary *vosCli = [vosClientBase mutableCopy];
    vosCli[@"visitorData"] = vdStr;
    NSDictionary *vosBody = @{@"videoId":vidForVOS, @"contentCheckOk":@YES, @"racyCheckOk":@YES, @"context":@{@"client":vosCli}};
    NSMutableURLRequest *vosReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://youtubei.googleapis.com/youtubei/v1/player?prettyPrint=false"] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:8.0];
    vosReq.HTTPMethod = @"POST";
    [vosReq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [vosReq setValue:vosUA forHTTPHeaderField:@"User-Agent"];
    [vosReq setValue:vdStr forHTTPHeaderField:@"X-Goog-Visitor-Id"];
    [vosReq setValue:@"101" forHTTPHeaderField:@"X-YouTube-Client-Name"];
    [vosReq setValue:@"1.02" forHTTPHeaderField:@"X-YouTube-Client-Version"];
    vosReq.HTTPBody = [NSJSONSerialization dataWithJSONObject:vosBody options:0 error:nil];
    [[gTRDAndroidPlayerSession dataTaskWithRequest:vosReq completionHandler:^(NSData *pData, NSURLResponse *pResp, NSError *pErr){
     id vosObj = (!pErr && pData.length) ? [NSJSONSerialization JSONObjectWithData:pData options:NSJSONReadingMutableContainers error:nil] : nil;
     NSString *hlsMaster = ([vosObj isKindOfClass:[NSMutableDictionary class]] && [vosObj[@"playabilityStatus"][@"status"] isEqualToString:@"OK"]) ? vosObj[@"streamingData"][@"hlsManifestUrl"] : nil;
     if([hlsMaster isKindOfClass:[NSString class]] && hlsMaster.length > 20){
      NSMutableURLRequest *hReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:hlsMaster] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:8.0];
      [hReq setValue:vosUA forHTTPHeaderField:@"User-Agent"];
      [[gTRDAndroidPlayerSession dataTaskWithRequest:hReq completionHandler:^(NSData *hData, NSURLResponse *hResp, NSError *hErr){
       NSString *bestAudioHLS = nil;
       if(!hErr && hData.length > 20){
        NSString *m3u = [[NSString alloc] initWithData:hData encoding:NSUTF8StringEncoding];
        for(NSString *ln in [m3u componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]){
         if([ln containsString:@"TYPE=AUDIO"] && [ln containsString:@"URI=\""]){
          NSRange r1 = [ln rangeOfString:@"URI=\""];
          if(r1.location != NSNotFound){
           NSString *tail = [ln substringFromIndex:r1.location + 5];
           NSRange r2 = [tail rangeOfString:@"\""];
           if(r2.location != NSNotFound){
            NSString *u = [tail substringToIndex:r2.location];
            if([u containsString:@"/itag/234/"]){ bestAudioHLS = u; break; }
            if(!bestAudioHLS) bestAudioHLS = u;
           }
          }
         }
        }
       }
       dispatch_async(dispatch_get_main_queue(), ^{
        if(bestAudioHLS.length > 20){
         NSMutableDictionary *sd = [vosObj[@"streamingData"] mutableCopy];
         NSString *durMs = nil;
         for(NSDictionary *af in (sd[@"adaptiveFormats"] ?: @[])){
          if([af isKindOfClass:[NSDictionary class]] && [af[@"itag"] intValue] == 140 && [af[@"approxDurationMs"] isKindOfClass:[NSString class]]){
           durMs = af[@"approxDurationMs"]; break;
          }
         }
         NSMutableDictionary *hlsFmt = [@{@"itag":@140, @"url":bestAudioHLS, @"mimeType":@"audio/mp4; codecs=\"mp4a.40.2\"", @"audioQuality":@"AUDIO_QUALITY_MEDIUM", @"averageBitrate":@128000, @"bitrate":@128000} mutableCopy];
         if(durMs.length) hlsFmt[@"approxDurationMs"] = durMs;
         [sd removeObjectForKey:@"formats"];
         [sd removeObjectForKey:@"hlsManifestUrl"];
         [sd removeObjectForKey:@"dashManifestUrl"];
         sd[@"adaptiveFormats"] = @[hlsFmt];
         vosObj[@"streamingData"] = sd;
         processPlayerJson(vosObj, nil);
        } else {
         // Fallback to direct VISIONOS itag=140 if HLS audio parse failed
         processPlayerJson(vosObj, nil);
        }
       });
      }] resume];
      return;
     }
     BOOL ok140 = NO;
     if([vosObj isKindOfClass:[NSDictionary class]] && [vosObj[@"playabilityStatus"][@"status"] isEqualToString:@"OK"]){
      for(NSDictionary *af in (vosObj[@"streamingData"][@"adaptiveFormats"] ?: @[])){
       if([af isKindOfClass:[NSDictionary class]] && [af[@"itag"] intValue] == 140 && [af[@"url"] isKindOfClass:[NSString class]] && [af[@"url"] length] > 20){
        ok140 = YES;
        break;
       }
      }
     }
     dispatch_async(dispatch_get_main_queue(), ^{
      if(ok140){
       processPlayerJson(vosObj, nil);
      } else {
       sendAndroidFallback();
      }
     });
    }] resume];
   };

   // Always fetch a fresh visitor_id per song so YouTube never rate-limits reused visitorData past 1MB!
   NSMutableURLRequest *vdReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://youtubei.googleapis.com/youtubei/v1/visitor_id?prettyPrint=false"] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:6.0];
   vdReq.HTTPMethod = @"POST";
   [vdReq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
   [vdReq setValue:vosUA forHTTPHeaderField:@"User-Agent"];
   [vdReq setValue:@"101" forHTTPHeaderField:@"X-YouTube-Client-Name"];
   [vdReq setValue:@"1.02" forHTTPHeaderField:@"X-YouTube-Client-Version"];
   vdReq.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"context":@{@"client":vosClientBase}} options:0 error:nil];
   [[gTRDAndroidPlayerSession dataTaskWithRequest:vdReq completionHandler:^(NSData *vdData, NSURLResponse *vdResp, NSError *vdErr){
    NSString *freshVD = nil;
    if(!vdErr && vdData.length){
     NSDictionary *vdObj = [NSJSONSerialization JSONObjectWithData:vdData options:0 error:nil];
     if([vdObj isKindOfClass:[NSDictionary class]]) freshVD = vdObj[@"responseContext"][@"visitorData"];
    }
    if(![freshVD isKindOfClass:[NSString class]] || freshVD.length < 6){
     dispatch_async(dispatch_get_main_queue(), sendAndroidFallback);
     return;
    }
    runVisionOSPlayer(freshVD);
   }] resume];
   return;
  }

  if(orig_LTYouTube_postToHost) orig_LTYouTube_postToHost(self, _cmd, host, path, body, processPlayerJson);
  return;
 }
 if(orig_LTYouTube_postToHost) orig_LTYouTube_postToHost(self, _cmd, host, path, body, completion);
}

static NSString *TRDNormalizeYouTubeArtworkURL(NSString *urlString){
 if(![urlString isKindOfClass:[NSString class]] || urlString.length < 12) return urlString;
 // Rewrite YouTube ?sqp= / vi_webp / hq720 WebP thumbnails to lightweight native JPEG (480x360, ~18 KB) for iOS 12
 static NSRegularExpression *ytThumbRe = nil;
 static NSRegularExpression *ggEqRe = nil;
 static NSRegularExpression *ggSlRe = nil;
 static dispatch_once_t onceToken;
 dispatch_once(&onceToken, ^{
  ytThumbRe = [NSRegularExpression regularExpressionWithPattern:@"i\\.ytimg\\.com/vi(?:_webp)?/([A-Za-z0-9_-]{11})/" options:0 error:nil];
  ggEqRe = [NSRegularExpression regularExpressionWithPattern:@"=w\\d+-h\\d+" options:0 error:nil];
  ggSlRe = [NSRegularExpression regularExpressionWithPattern:@"/w\\d+-h\\d+" options:0 error:nil];
 });
 NSTextCheckingResult *m = [ytThumbRe firstMatchInString:urlString options:0 range:NSMakeRange(0, urlString.length)];
 if(m && m.numberOfRanges > 1){
  NSString *vid = [urlString substringWithRange:[m rangeAtIndex:1]];
  if(vid.length == 11){
   return [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", vid];
  }
 }
 // Cap googleusercontent / ggpht artwork at 480x480 instead of 1200x1200 (saves 84% RAM & CPU on iPad mini 2)
 if([urlString rangeOfString:@"googleusercontent.com"].location != NSNotFound || [urlString rangeOfString:@"ggpht.com"].location != NSNotFound){
  NSMutableString *ms = [urlString mutableCopy];
  [ggEqRe replaceMatchesInString:ms options:0 range:NSMakeRange(0, ms.length) withTemplate:@"=w480-h480"];
  [ggSlRe replaceMatchesInString:ms options:0 range:NSMakeRange(0, ms.length) withTemplate:@"/w480-h480"];
  return ms;
 }
 return urlString;
}

static BOOL TRDBorderRowUniform(const UInt8 *px, size_t W, size_t y, size_t x0, size_t x1, const UInt8 *ref){
 const UInt8 *row = px + y * W * 4;
 for(size_t x = x0; x < x1; x++){
  const UInt8 *p = row + x * 4;
  if(abs((int)p[0] - (int)ref[0]) > 18 || abs((int)p[1] - (int)ref[1]) > 18 || abs((int)p[2] - (int)ref[2]) > 18) return NO;
 }
 return YES;
}

static BOOL TRDBorderColUniform(const UInt8 *px, size_t W, size_t x, size_t y0, size_t y1, const UInt8 *ref){
 for(size_t y = y0; y < y1; y++){
  const UInt8 *p = px + (y * W + x) * 4;
  if(abs((int)p[0] - (int)ref[0]) > 18 || abs((int)p[1] - (int)ref[1]) > 18 || abs((int)p[2] - (int)ref[2]) > 18) return NO;
 }
 return YES;
}

// Peels ONLY uniform solid letterbox/pillarbox bars (never chops real artwork/text!),
// then fits widescreen 16:9 covers full-width onto a sleek 360x360 square with soft ambient backdrop.
static UIImage *TRDPrepareFullUncroppedArtwork(UIImage *image){
 CGImageRef cg = image.CGImage;
 if(!cg) return image;
 size_t W = CGImageGetWidth(cg), H = CGImageGetHeight(cg);
 if(W < 48 || H < 48) return image;

 UIImage *trimmed = image;
 NSUInteger bpr = W * 4;
 UInt8 *px = (UInt8 *)malloc(bpr * H);
 if(px){
  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
  CGContextRef ctx = CGBitmapContextCreate(px, W, H, 8, bpr, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  CGColorSpaceRelease(cs);
  if(ctx){
   CGContextDrawImage(ctx, CGRectMake(0, 0, W, H), cg);
   CGContextRelease(ctx);
   size_t top = 0, bottom = H, left = 0, right = W;
   for(int pass = 0; pass < 3; pass++){
    const UInt8 *ref = px + (top * W + left) * 4;
    size_t ot = top, ob = bottom, ol = left, orr = right;
    while(top < bottom - 1 && TRDBorderRowUniform(px, W, top, left, right, ref)) top++;
    while(bottom > top + 1 && TRDBorderRowUniform(px, W, bottom - 1, left, right, ref)) bottom--;
    while(left < right - 1 && TRDBorderColUniform(px, W, left, top, bottom, ref)) left++;
    while(right > left + 1 && TRDBorderColUniform(px, W, right - 1, top, bottom, ref)) right--;
    if(top == ot && bottom == ob && left == ol && orr == right) break;
    size_t cw = right - left, ch = bottom - top;
    if(cw < 48 || ch < 48 || cw * 2 < W || ch * 2 < H){
     top = ot; bottom = ob; left = ol; right = orr;
     break;
    }
   }
   size_t cw = right - left, ch = bottom - top;
   if(cw < W || ch < H){
    CGImageRef sub = CGImageCreateWithImageInRect(cg, CGRectMake((CGFloat)left, (CGFloat)top, (CGFloat)cw, (CGFloat)ch));
    if(sub){
     trimmed = [UIImage imageWithCGImage:sub scale:1.0 orientation:image.imageOrientation] ?: image;
     CGImageRelease(sub);
    }
   }
  }
  free(px);
 }

 CGSize sz = trimmed.size;
 if(sz.width <= sz.height * 1.12f || sz.height < 1.0f){
  return trimmed;
 }

 // Widescreen 16:9 MV / Lyric cover: keep 100% full width uncropped on a 360x360 square with soft darkened ambient backdrop
 CGFloat box = 360.0f;
 UIGraphicsBeginImageContextWithOptions(CGSizeMake(20, 20), YES, 1.0);
 CGFloat bgFillScale = MAX(20.0f / sz.width, 20.0f / sz.height);
 CGFloat bgW = sz.width * bgFillScale, bgH = sz.height * bgFillScale;
 [trimmed drawInRect:CGRectMake((20.0f - bgW) * 0.5f, (20.0f - bgH) * 0.5f, bgW, bgH)];
 UIImage *tinyBlur = UIGraphicsGetImageFromCurrentImageContext();
 UIGraphicsEndImageContext();

 UIGraphicsBeginImageContextWithOptions(CGSizeMake(box, box), YES, 1.0);
 CGContextRef c = UIGraphicsGetCurrentContext();
 if(tinyBlur){
  CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
  [tinyBlur drawInRect:CGRectMake(0, 0, box, box)];
 }
 [[UIColor colorWithWhite:0.04f alpha:0.64f] setFill];
 CGContextFillRect(c, CGRectMake(0, 0, box, box));

 CGFloat fitH = roundf(box * (sz.height / sz.width));
 CGFloat fitY = roundf((box - fitH) * 0.5f);
 [trimmed drawInRect:CGRectMake(0, fitY, box, fitH)];
 [[UIColor colorWithWhite:1.0f alpha:0.14f] setStroke];
 CGContextSetLineWidth(c, 1.0f);
 CGContextStrokeRect(c, CGRectMake(0.5f, fitY + 0.5f, box - 1.0f, fitH - 1.0f));
 UIImage *fullSq = UIGraphicsGetImageFromCurrentImageContext();
 UIGraphicsEndImageContext();
 return fullSq ?: trimmed;
}

static NSString *(*orig_LTYouTube_highResThumbnailURL)(id, SEL, NSString *) = NULL;
static NSString *Hook_LTYouTube_highResThumbnailURL(id self, SEL _cmd, NSString *urlString){
 return TRDNormalizeYouTubeArtworkURL(urlString);
}

static void (*orig_LTYouTube_loadImageWithURL)(id, SEL, NSString *, void (^)(UIImage *)) = NULL;
static void Hook_LTYouTube_loadImageWithURL(id self, SEL _cmd, NSString *urlString, void (^completion)(UIImage *)){
 NSString *cleanURL = TRDNormalizeYouTubeArtworkURL(urlString);
 if(!cleanURL.length){
  if(completion) completion(nil);
  return;
 }
 NSString *cacheKey = [cleanURL stringByAppendingString:@"#fullv2"];
 NSCache *memCache = nil;
 @try { memCache = [self valueForKey:@"imageCache"]; } @catch(NSException *e) {}
 UIImage *cached = [memCache isKindOfClass:[NSCache class]] ? [memCache objectForKey:cacheKey] : nil;
 if(cached){
  if(completion) completion(cached);
  return;
 }
 NSString *diskPath = nil;
 if([self respondsToSelector:@selector(diskCachePathForURL:)]){
  diskPath = ((NSString *(*)(id, SEL, NSString *))objc_msgSend)(self, @selector(diskCachePathForURL:), cacheKey);
 }
 if(diskPath.length){
  UIImage *diskImg = [UIImage imageWithContentsOfFile:diskPath];
  if(diskImg){
   if([memCache isKindOfClass:[NSCache class]]) [memCache setObject:diskImg forKey:cacheKey];
   if(completion) completion(diskImg);
   return;
  }
 }
 NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:cleanURL] cachePolicy:NSURLRequestReturnCacheDataElseLoad timeoutInterval:20.0];
 [req setValue:@"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36" forHTTPHeaderField:@"User-Agent"];
 [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err){
  UIImage *raw = (!err && data.length) ? [UIImage imageWithData:data] : nil;
  UIImage *ready = raw ? TRDPrepareFullUncroppedArtwork(raw) : nil;
  if(ready){
   if([memCache isKindOfClass:[NSCache class]]) [memCache setObject:ready forKey:cacheKey];
   if(diskPath.length){
    NSData *jpg = UIImageJPEGRepresentation(ready, 0.86);
    if(jpg) [jpg writeToFile:diskPath atomically:YES];
   }
  }
  dispatch_async(dispatch_get_main_queue(), ^{
   if(completion) completion(ready);
  });
 }] resume];
}

static id (*orig_LTYouTube_androidContext)(id, SEL) = NULL;
static id Hook_LTYouTube_androidContext(id self, SEL _cmd){
 return @{@"client": @{
  @"clientName": @"ANDROID",
  @"clientVersion": @"20.10.38",
  @"gl": @"TH",
  @"hl": @"th",
  @"androidSdkVersion": @34,
  @"osName": @"Android",
  @"osVersion": @"14",
  @"userAgent": @"com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip",
 }};
}

__attribute__((constructor))static void Install(void){@autoreleasepool{
 NSString *bundle=NSBundle.mainBundle.bundleIdentifier;NSString *name=nil,*selector=nil;IMP replacement=NULL;IMP *original=NULL;const char *a=NULL,*b=NULL;
 if([@[@"com.legacymusic.app",@"com.himais0giiiin.ytnine",@"com.codex.poddash",@"com.google.ios.youtube"]containsObject:bundle]){
  networkRouteObserver=[[NSNotificationCenter defaultCenter]addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note){
   [UIDevice currentDevice].batteryMonitoringEnabled = YES;
   UIDeviceBatteryState bst = [UIDevice currentDevice].batteryState;
   [UIApplication sharedApplication].idleTimerDisabled = (bst == UIDeviceBatteryStateCharging || bst == UIDeviceBatteryStateFull);
   if((bst == UIDeviceBatteryStateCharging || bst == UIDeviceBatteryStateFull) && [UIScreen mainScreen].brightness < 0.35f){
    [UIScreen mainScreen].brightness = 0.90f;
   }
   [@{@"bundle":NSBundle.mainBundle.bundleIdentifier,@"at":[NSDate date]}writeToFile:@"/var/mobile/codex-car/last-media.plist" atomically:YES];
   notify_post("com.codex.trd.network.internet");
   [TRDFloatingHome installIfNeeded];
   if([bundle isEqual:@"com.legacymusic.app"]){TRDNormalizeNinjaOutput();TRDAutoPlayIfRequested();[TRDRoadAudio install];TRDHandleVoiceSearchIfPending();}
   if([bundle isEqual:@"com.legacymusic.app"]){
    dispatch_async(dispatch_get_main_queue(),^{
     NSDictionary *arm=[NSDictionary dictionaryWithContentsOfFile:Arm];
     if([arm[@"pending"] boolValue] && [arm[@"bundle"] isEqual:@"com.legacymusic.app"]){
      UIWindow *w = [UIApplication sharedApplication].keyWindow;
      UIViewController *root = w.rootViewController;
      if([root respondsToSelector:@selector(tabController)]){
       UITabBarController *tbc = (UITabBarController *)[root performSelector:@selector(tabController)];
       if(tbc && [tbc isKindOfClass:[UITabBarController class]]){
        if(tbc.selectedIndex == 4){
         [tbc setSelectedIndex:1];
        }
        if([tbc.selectedViewController isKindOfClass:[UINavigationController class]]){
         UINavigationController *nav = (UINavigationController *)tbc.selectedViewController;
         if(nav.viewControllers.count > 1){
          [nav popToRootViewControllerAnimated:NO];
         }
        }
       }
      }
     }
    });
   }
  }];
  [[NSNotificationCenter defaultCenter]addObserverForName:UIApplicationDidChangeStatusBarOrientationNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note){
   [TRDFloatingHome installIfNeeded];
  }];
  [[NSNotificationCenter defaultCenter]addObserverForName:UIWindowDidBecomeKeyNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note){
   [TRDFloatingHome installIfNeeded];
  }];
  dispatch_async(dispatch_get_main_queue(),^{
   if([UIApplication sharedApplication].applicationState==UIApplicationStateActive){
    if([bundle isEqual:@"com.legacymusic.app"])TRDNormalizeNinjaOutput();
    [@{@"bundle":NSBundle.mainBundle.bundleIdentifier,@"at":[NSDate date]}writeToFile:@"/var/mobile/codex-car/last-media.plist" atomically:YES];
    notify_post("com.codex.trd.network.internet");
   }
   [TRDFloatingHome installIfNeeded];
  });
 }
 if([bundle isEqual:@"com.legacymusic.app"]){
  static int musicPlayTok=0,musicPauseTok=0,musicNextTok=0,musicPrevTok=0,musicToggleTok=0,voiceSearchTok=0,musicRefreshTok=0;
  notify_register_dispatch("com.codex.trd.music.refresh",&musicRefreshTok,dispatch_get_main_queue(),^(int t){
   id p=TRDCarPlayer();
   if(p && [p respondsToSelector:@selector(hasActivePlayer)] && [p hasActivePlayer]){
    if([p respondsToSelector:@selector(playerIsPlaying)] && [p playerIsPlaying]){
     @try {
      AVAudioSession *audSess=[AVAudioSession sharedInstance];
      [audSess setCategory:AVAudioSessionCategoryPlayback error:nil];
      [audSess setActive:YES error:nil];
     } @catch(NSException *e){}
    }
    [TRDRoadAudio install];
    TRDCarRefreshMetadata(@"cardash-refresh");
   }
  });
  notify_register_dispatch("com.codex.trd.music.voicesearch",&voiceSearchTok,dispatch_get_main_queue(),^(int t){
   TRDHandleVoiceSearchIfPending();
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.9*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
   TRDHandleVoiceSearchIfPending();
  });
  notify_register_dispatch("com.codex.trd.music.next",&musicNextTok,dispatch_get_main_queue(),^(int t){
   TRDNormalizeNinjaOutput();
   [roadAudio next:nil];
  });
  notify_register_dispatch("com.codex.trd.music.previous",&musicPrevTok,dispatch_get_main_queue(),^(int t){
   TRDNormalizeNinjaOutput();
   [roadAudio previous:nil];
  });
  notify_register_dispatch("com.codex.trd.music.toggle",&musicToggleTok,dispatch_get_main_queue(),^(int t){
   TRDNormalizeNinjaOutput();
   id p=TRDCarPlayer();
   if(p && [p respondsToSelector:@selector(playerIsPlaying)] && [p playerIsPlaying]){[roadAudio carPause:nil];}
   else{[roadAudio carPlay:nil];}
  });
  notify_register_dispatch("com.codex.trd.music.pause",&musicPauseTok,dispatch_get_main_queue(),^(int t){
   TRDReversePaused=YES;
   [roadAudio carPause:nil];
   TRDReversePaused=NO;
  });
  notify_register_dispatch("com.codex.trd.music.play",&musicPlayTok,dispatch_get_main_queue(),^(int t){
   TRDAudioInterrupted=NO;
   TRDNormalizeNinjaOutput();
   [roadAudio carPlay:nil];
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.55*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
    id p=TRDCarPlayer();
    if(p && [p respondsToSelector:@selector(hasActivePlayer)] && [p hasActivePlayer] &&
       [p respondsToSelector:@selector(playerIsPlaying)] && ![p playerIsPlaying]){
     TRDNormalizeNinjaOutput();
     [roadAudio carPlay:nil];
    }
   });
  });
  static int ninjaCmdTok=0;
  notify_register_dispatch("com.codex.trd.ninja.cmd",&ninjaCmdTok,dispatch_get_main_queue(),^(int t){
   NSDictionary *cmd=[NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/ninja-cmd.plist"];
   if(![cmd isKindOfClass:[NSDictionary class]]) return;
   NSString *act=[cmd[@"action"] isKindOfClass:[NSString class]] ? cmd[@"action"] : nil;
   Class plCls=NSClassFromString(@"LTPlayerController");
   id player=(plCls && [plCls respondsToSelector:@selector(sharedController)]) ? [plCls sharedController] : nil;
   if(!player || !act.length) return;
   if([act isEqualToString:@"seek"] && [cmd[@"seconds"] isKindOfClass:[NSNumber class]]){
    double sec=[cmd[@"seconds"] doubleValue];
    if(isfinite(sec) && sec >= 0.0 && [player respondsToSelector:@selector(seekToTime:)]){
     ((void(*)(id,SEL,double))objc_msgSend)(player, @selector(seekToTime:), sec);
    }
   } else if([act isEqualToString:@"jump"] && [cmd[@"index"] isKindOfClass:[NSNumber class]]){
    NSInteger idx=[cmd[@"index"] integerValue];
    NSArray *q=[player respondsToSelector:@selector(queue)] ? [(id<TRDBrowseNinjaPlayer>)player queue] : nil;
    if([q isKindOfClass:[NSArray class]] && idx >= 0 && idx < (NSInteger)q.count && [player respondsToSelector:@selector(playQueue:atIndex:)]){
     TRDNormalizeNinjaOutput();
     TRDRoadSkipInFlight=YES;
     [(id<TRDLTPlayerController>)player playQueue:q atIndex:(NSUInteger)idx];
     TRDRoadSkipInFlight=NO;
     TRDEnsurePlaybackAudioSession(player, 3);
     TRDSaveQueue();
    }
   }
  });
  TRDAutoPlayIfRequested();TRDSaveQueueLoop();
  for(NSString *event in @[UIApplicationWillResignActiveNotification,UIApplicationDidEnterBackgroundNotification,UIApplicationWillTerminateNotification])[[NSNotificationCenter defaultCenter]addObserverForName:event object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note){TRDSaveQueue();}];
  [[NSNotificationCenter defaultCenter]addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note){TRDAudioInterrupted=[note.userInfo[AVAudioSessionInterruptionTypeKey]unsignedIntegerValue]==AVAudioSessionInterruptionTypeBegan;if(TRDAudioInterrupted)TRDCancelAutoResume(@"audio-interrupted");TRDSaveQueue();}];
  Class playerClass=NSClassFromString(@"LTPlayerController");Method pause=class_getInstanceMethod(playerClass,@selector(pausePlayback));if(pause&&method_getNumberOfArguments(pause)==2){char *type=method_copyReturnType(pause);if(type&&type[0]=='v')oldPause=(void(*)(id,SEL))method_setImplementation(pause,(IMP)AutoPause);free(type);}
  Method seek=class_getInstanceMethod(playerClass,@selector(seekToTime:));if(Signature(seek,"d",NULL))oldSeek=(void(*)(id,SEL,double))method_setImplementation(seek,(IMP)AutoSeek);
  Method toggle=class_getInstanceMethod(playerClass,NSSelectorFromString(@"togglePlayPause"));if(toggle&&method_getNumberOfArguments(toggle)==2){char *type=method_copyReturnType(toggle);if(type&&type[0]=='v')oldToggle=(void(*)(id,SEL))method_setImplementation(toggle,(IMP)NinjaToggle);free(type);}
  Class ltYtCls = NSClassFromString(@"LTYouTubeClient");
  Method mAndroidCtx = ltYtCls ? class_getInstanceMethod(ltYtCls, NSSelectorFromString(@"androidContext")) : NULL;
  if(mAndroidCtx){
   orig_LTYouTube_androidContext = (id (*)(id, SEL))method_setImplementation(mAndroidCtx, (IMP)Hook_LTYouTube_androidContext);
  }
  Method mPostToHost = ltYtCls ? class_getInstanceMethod(ltYtCls, NSSelectorFromString(@"postToHost:path:body:completion:")) : NULL;
  if(mPostToHost){
   orig_LTYouTube_postToHost = (void (*)(id, SEL, NSString *, NSString *, NSDictionary *, void (^)(id, NSError *)))method_setImplementation(mPostToHost, (IMP)Hook_LTYouTube_postToHost);
  }
  Method mHighResThumb = ltYtCls ? class_getInstanceMethod(ltYtCls, NSSelectorFromString(@"highResThumbnailURL:")) : NULL;
  if(mHighResThumb){
   orig_LTYouTube_highResThumbnailURL = (NSString *(*)(id, SEL, NSString *))method_setImplementation(mHighResThumb, (IMP)Hook_LTYouTube_highResThumbnailURL);
  }
  Method mLoadImg = ltYtCls ? class_getInstanceMethod(ltYtCls, NSSelectorFromString(@"loadImageWithURL:completion:")) : NULL;
  if(mLoadImg){
   orig_LTYouTube_loadImageWithURL = (void (*)(id, SEL, NSString *, void (^)(UIImage *)))method_setImplementation(mLoadImg, (IMP)Hook_LTYouTube_loadImageWithURL);
  }
  Method mCfgAudio = playerClass ? class_getInstanceMethod(playerClass, NSSelectorFromString(@"configureAudioSession")) : NULL;
  if(mCfgAudio){
   orig_LTPlayer_configureAudioSession = (void (*)(id, SEL))method_setImplementation(mCfgAudio, (IMP)Hook_LTPlayer_configureAudioSession);
  }
  Method mPlayMovie = playerClass ? class_getInstanceMethod(playerClass, NSSelectorFromString(@"playMovie")) : NULL;
  if(mPlayMovie){
   orig_LTPlayer_playMovie = (void (*)(id, SEL))method_setImplementation(mPlayMovie, (IMP)Hook_LTPlayer_playMovie);
  }
  Method mDlPlay = playerClass ? class_getInstanceMethod(playerClass, NSSelectorFromString(@"downloadAndPlayURL:videoId:")) : NULL;
  if(mDlPlay){
   orig_LTPlayer_downloadAndPlayURL = (void (*)(id, SEL, NSString *, NSString *))method_setImplementation(mDlPlay, (IMP)Hook_LTPlayer_downloadAndPlayURL);
  }
  Method mDur = playerClass ? class_getInstanceMethod(playerClass, @selector(duration)) : NULL;
  if(mDur && method_getNumberOfArguments(mDur) == 2){
   char *rt = method_copyReturnType(mDur);
   if(rt && rt[0] == 'd'){
    orig_LTPlayer_duration = (double (*)(id, SEL))method_setImplementation(mDur, (IMP)Hook_LTPlayer_duration);
   }
   free(rt);
  }
  Method mNP = class_getInstanceMethod([MPNowPlayingInfoCenter class], @selector(setNowPlayingInfo:));
  if(mNP){
   orig_MPNowPlaying_setInfo = (void (*)(id, SEL, NSDictionary *))method_setImplementation(mNP, (IMP)Hook_MPNowPlaying_setInfo);
  }

   name=@"LTPlayerController";selector=@"playQueue:atIndex:";replacement=(IMP)Music;original=(IMP *)&oldMusic;a="@";b="iIqQ";
  
  Class tabCls = NSClassFromString(@"LTTabBarController");
  if(tabCls){
   Method mForce = class_getInstanceMethod(tabCls, NSSelectorFromString(@"shouldForcePortraitForIndex:"));
   if(mForce) method_setImplementation(mForce, (IMP)Hook_ShouldForcePortrait);
   Method mEnforce = class_getInstanceMethod(tabCls, NSSelectorFromString(@"enforcePortraitAwayFromPlayerForIndex:"));
   if(mEnforce) method_setImplementation(mEnforce, (IMP)Hook_EnforcePortrait);
   Method mOri = class_getInstanceMethod(tabCls, @selector(supportedInterfaceOrientations));
   if(mOri) method_setImplementation(mOri, (IMP)Hook_SupportedOrientations);
   Method mAuto = class_getInstanceMethod(tabCls, @selector(shouldAutorotate));
   if(mAuto) method_setImplementation(mAuto, (IMP)Hook_ShouldAutorotate);
  }
  Class splitCls = NSClassFromString(@"LTSplitContainerViewController");
  if(splitCls){
   Method mOri = class_getInstanceMethod(splitCls, @selector(supportedInterfaceOrientations));
   if(mOri) method_setImplementation(mOri, (IMP)Hook_SupportedOrientations);
   Method mAuto = class_getInstanceMethod(splitCls, @selector(shouldAutorotate));
   if(mAuto) method_setImplementation(mAuto, (IMP)Hook_ShouldAutorotate);
  }
  dispatch_async(dispatch_get_main_queue(),^{
   [[UIDevice currentDevice] setValue:@(UIInterfaceOrientationLandscapeRight) forKey:@"orientation"];
   [UIViewController attemptRotationToDeviceOrientation];
   UIWindow *w = [UIApplication sharedApplication].keyWindow;
   if(w){
    CGRect b = [UIScreen mainScreen].bounds;
    if(b.size.width < b.size.height) b = CGRectMake(0, 0, b.size.height, b.size.width);
    w.frame = b;
    if(w.rootViewController){
     w.rootViewController.view.frame = b;
     [w.rootViewController.view setNeedsLayout];
     [w.rootViewController.view layoutIfNeeded];
     if([w.rootViewController respondsToSelector:@selector(tabController)]){
      UITabBarController *tbc = (UITabBarController *)[w.rootViewController performSelector:@selector(tabController)];
      if(tbc && [tbc isKindOfClass:[UITabBarController class]]){
       NSDictionary *arm=[NSDictionary dictionaryWithContentsOfFile:Arm];
       if([arm[@"pending"] boolValue] && [arm[@"bundle"] isEqual:@"com.legacymusic.app"]){
        if(tbc.selectedIndex == 4){
         [tbc setSelectedIndex:1];
        }
       }
      }
     }
    }
   }
  });
 }
 else if([bundle isEqual:@"com.himais0giiiin.ytnine"]){
  static int ytToggleTok=0,ytPauseTok=0,ytPlayTok=0,ytNextTok=0,ytPrevTok=0,ytNextHwTok=0,ytPrevHwTok=0,ytRefreshTok=0,ytSearchTok=0;
  static BOOL sYTSearchInFlight = NO;
  static NSMutableArray *sYTQueueItems = nil;
  static NSInteger sYTQueueIdx = -1;
  void (^playYTVideoID)(NSString *) = ^(NSString *vid){
   if(vid.length != 11) return;
   dispatch_async(dispatch_get_main_queue(), ^{
    @try {
     AVAudioSession *ytSess=[AVAudioSession sharedInstance];
     [ytSess setCategory:AVAudioSessionCategoryPlayback error:nil];
     [ytSess setActive:YES error:nil];
    } @catch(NSException *e){}
    NSURL *u=[NSURL URLWithString:[NSString stringWithFormat:@"ytnine://watch?v=%@", vid]];
    UIApplication *app=[UIApplication sharedApplication];
    id appDel=app.delegate;
    if(u && [appDel respondsToSelector:@selector(application:openURL:sourceApplication:annotation:)]){
     [appDel application:app openURL:u sourceApplication:@"com.codex.cardash" annotation:@{}];
    } else if(u && [appDel respondsToSelector:@selector(application:openURL:options:)]){
     [appDel application:app openURL:u options:@{}];
    } else if(u){
     [app openURL:u];
    }
    [@{@"status":@"playing",@"videoId":vid,@"queueIdx":@(sYTQueueIdx),@"queueCount":@(sYTQueueItems ? sYTQueueItems.count : 0),@"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/youtube-search-state.plist" atomically:YES];
   });
  };
  void (^playYTQueueEntry)(NSString *) = ^(NSString *entry){
   NSString *clean = [entry stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
   if(!clean.length) return;
   NSRange sep = [clean rangeOfString:@"::"];
   if(sep.location == 11){
    playYTVideoID([clean substringToIndex:11]);
    return;
   }
   if(clean.length == 11 && [[NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9_-]{11}$" options:0 error:nil] numberOfMatchesInString:clean options:0 range:NSMakeRange(0, 11)] == 1){
    playYTVideoID(clean);
    return;
   }
   sYTSearchInFlight = YES;
   NSURL *apiURL = [NSURL URLWithString:@"https://www.youtube.com/youtubei/v1/search?prettyPrint=false"];
   NSMutableURLRequest *ytReq = [NSMutableURLRequest requestWithURL:apiURL cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:6.0];
   ytReq.HTTPMethod = @"POST";
   [ytReq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
   [ytReq setValue:@"contents.twoColumnSearchResultsRenderer.primaryContents.sectionListRenderer.contents.itemSectionRenderer.contents.videoRenderer(videoId)" forHTTPHeaderField:@"X-Goog-FieldMask"];
   NSDictionary *body = @{
    @"context": @{@"client": @{@"clientName": @"WEB", @"clientVersion": @"2.20240726.00.00", @"hl": @"th", @"gl": @"TH"}},
    @"query": clean
   };
   ytReq.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
   [[[NSURLSession sharedSession] dataTaskWithRequest:ytReq completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err){
    sYTSearchInFlight = NO;
    NSString *foundVid = nil;
    if(data.length > 0){
     NSString *jsonStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
     if(jsonStr.length > 0){
      NSRegularExpression *re1 = [NSRegularExpression regularExpressionWithPattern:@"\"videoRenderer\":\\{\"videoId\":\"([A-Za-z0-9_-]{11})\"" options:0 error:nil];
      NSTextCheckingResult *m1 = [re1 firstMatchInString:jsonStr options:0 range:NSMakeRange(0, jsonStr.length)];
      if(m1 && m1.numberOfRanges >= 2){
       foundVid = [jsonStr substringWithRange:[m1 rangeAtIndex:1]];
      } else {
       NSRegularExpression *re2 = [NSRegularExpression regularExpressionWithPattern:@"\"videoId\":\"([A-Za-z0-9_-]{11})\"" options:0 error:nil];
       NSTextCheckingResult *m2 = [re2 firstMatchInString:jsonStr options:0 range:NSMakeRange(0, jsonStr.length)];
       if(m2 && m2.numberOfRanges >= 2) foundVid = [jsonStr substringWithRange:[m2 rangeAtIndex:1]];
      }
     }
    }
    if(foundVid.length == 11){
     playYTVideoID(foundVid);
    } else {
     [@{@"status":@"not_found",@"query":clean,@"error":err.localizedDescription?:@"empty",@"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/youtube-search-state.plist" atomically:YES];
    }
   }] resume];
  };
  void (^handlePendingYTSearch)(void) = ^{
   if(sYTSearchInFlight) return;
   NSDictionary *req=[NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/youtube-search.plist"];
   if(![req isKindOfClass:[NSDictionary class]] || ![req[@"pending"] boolValue]) return;
   NSDate *at=[req[@"at"] isKindOfClass:[NSDate class]]?req[@"at"]:nil;
   if(at && [at timeIntervalSinceNow] < -35.0) return;
   NSMutableDictionary *done=[req mutableCopy];
   done[@"pending"]=@NO;
   [done writeToFile:@"/var/mobile/codex-car/youtube-search.plist" atomically:YES];
   NSArray *items=[req[@"items"] isKindOfClass:[NSArray class]]?req[@"items"]:nil;
   if(items.count > 0){
    sYTQueueItems = [items mutableCopy];
    sYTQueueIdx = MAX(0, MIN((NSInteger)items.count - 1, [req[@"startIndex"] integerValue]));
    playYTQueueEntry(sYTQueueItems[sYTQueueIdx]);
    return;
   }
   sYTQueueItems = nil;
   sYTQueueIdx = -1;
   NSString *vid=[req[@"videoId"] isKindOfClass:[NSString class]]?req[@"videoId"]:@"";
   NSString *q=[req[@"query"] isKindOfClass:[NSString class]]?[req[@"query"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]:@"";
   if(vid.length == 11){
    playYTVideoID(vid);
   } else if(q.length > 0){
    playYTQueueEntry(q);
   }
  };
  // Auto-advance to next song in custom YouTube queue when current MV finishes!
  [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n){
   if(sYTQueueItems.count > 0 && sYTQueueIdx + 1 < (NSInteger)sYTQueueItems.count){
    id yt = TRDYouTubePlayback();
    id avp = (yt && [yt respondsToSelector:@selector(player)]) ? [yt player] : nil;
    if([avp isKindOfClass:[AVPlayer class]] && ((AVPlayer *)avp).currentItem == n.object){
     sYTQueueIdx++;
     playYTQueueEntry(sYTQueueItems[sYTQueueIdx]);
    }
   }
  }];
  notify_register_dispatch("com.codex.trd.youtube.search",&ytSearchTok,dispatch_get_main_queue(),^(int t){
   handlePendingYTSearch();
  });
  [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n){
   handlePendingYTSearch();
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.75*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
   handlePendingYTSearch();
  });
  notify_register_dispatch("com.codex.trd.music.refresh",&ytRefreshTok,dispatch_get_main_queue(),^(int t){
   id yt=TRDYouTubePlayback();
   if(yt && TRDYouTubeIsCurrentlyPlaying(yt)){
    @try {
     AVAudioSession *ytSess=[AVAudioSession sharedInstance];
     [ytSess setCategory:AVAudioSessionCategoryPlayback error:nil];
     [ytSess setActive:YES error:nil];
    } @catch(NSException *e){}
    [TRDRoadAudio install];
    id<TRDYTPlaybackProto> pb=(id<TRDYTPlaybackProto>)yt;
    if([pb respondsToSelector:@selector(updateNowPlaying)])[pb updateNowPlaying];
   }
  });
  notify_register_dispatch("com.codex.trd.youtube.toggle",&ytToggleTok,dispatch_get_main_queue(),^(int t){TRDYouTubeTransport(2,@"darwin-toggle");});
  notify_register_dispatch("com.codex.trd.youtube.pause",&ytPauseTok,dispatch_get_main_queue(),^(int t){TRDYouTubeTransport(1,@"darwin-pause");});
  notify_register_dispatch("com.codex.trd.youtube.play",&ytPlayTok,dispatch_get_main_queue(),^(int t){TRDYouTubeTransport(0,@"darwin-play");});
  void (^stepYTQueue)(BOOL, BOOL) = ^(BOOL fwd, BOOL fromHw){
   if(!sYTQueueItems || sYTQueueItems.count == 0){
    NSDictionary *sq = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/shared-song-queue.plist"];
    NSArray *sqItems = [sq[@"items"] isKindOfClass:[NSArray class]] ? sq[@"items"] : nil;
    if(sqItems.count > 0){
     NSMutableArray *built = [NSMutableArray array];
     for(NSDictionary *it in sqItems){
      NSString *vid = [it[@"id"] isKindOfClass:[NSString class]] ? it[@"id"] : @"";
      NSString *ttl = [it[@"title"] isKindOfClass:[NSString class]] ? it[@"title"] : @"";
      if(vid.length == 11) [built addObject:vid];
      else if(ttl.length > 0) [built addObject:ttl];
     }
     if(built.count > 0){
      sYTQueueItems = built;
      sYTQueueIdx = [sq[@"activeIdx"] integerValue];
      if(sYTQueueIdx < 0 || sYTQueueIdx >= (NSInteger)built.count) sYTQueueIdx = 0;
     }
    }
   }
   if(sYTQueueItems.count > 0){
    if(fwd){
     sYTQueueIdx = (sYTQueueIdx + 1) % (NSInteger)sYTQueueItems.count;
    } else {
     sYTQueueIdx = (sYTQueueIdx - 1 + (NSInteger)sYTQueueItems.count) % (NSInteger)sYTQueueItems.count;
    }
    playYTQueueEntry(sYTQueueItems[sYTQueueIdx]);
   } else if(!fromHw){
    if(fwd) [roadAudio next:nil]; else [roadAudio previous:nil];
   }
  };
  notify_register_dispatch("com.codex.trd.youtube.next",&ytNextTok,dispatch_get_main_queue(),^(int t){ stepYTQueue(YES, NO); });
  notify_register_dispatch("com.codex.trd.youtube.previous",&ytPrevTok,dispatch_get_main_queue(),^(int t){ stepYTQueue(NO, NO); });
  notify_register_dispatch("com.codex.trd.youtube.next.hw",&ytNextHwTok,dispatch_get_main_queue(),^(int t){ stepYTQueue(YES, YES); });
  notify_register_dispatch("com.codex.trd.youtube.previous.hw",&ytPrevHwTok,dispatch_get_main_queue(),^(int t){ stepYTQueue(NO, YES); });
  static int ytAudioLangTok = 0;
  notify_register_dispatch("com.codex.trd.youtube.audiolang",&ytAudioLangTok,dispatch_get_main_queue(),^(int t){
   TRDSwitchLiveYTAudioNow(YES);
  });
  Method mWatchFmt = class_getInstanceMethod(NSClassFromString(@"YTWatch"), @selector(setFormats:));
  if(mWatchFmt){
   orig_YTWatch_setFormats = (void (*)(id, SEL, NSArray *))method_setImplementation(mWatchFmt, (IMP)Hook_YTWatch_setFormats);
  }
  Method mMenuItems = class_getInstanceMethod(NSClassFromString(@"YTMenuSheetController"), @selector(setItems:));
  if(mMenuItems){
   orig_YTMenuSheet_setItems = (void (*)(id, SEL, NSArray *))method_setImplementation(mMenuItems, (IMP)Hook_YTMenuSheet_setItems);
  }
  // Enable adaptive H.264+AAC playback in YTNine so videos without progressive itag=18 (prog=0) play cleanly!
  NSUserDefaults *ytUd = [NSUserDefaults standardUserDefaults];
  if(![ytUd boolForKey:@"YTNineAllowAdaptiveQuality"]){
   [ytUd setBool:YES forKey:@"YTNineAllowAdaptiveQuality"];
   [ytUd synchronize];
  }
  Method mApiWatch = class_getInstanceMethod(NSClassFromString(@"YTApi"), @selector(watch:completion:));
  if(mApiWatch){
   orig_YTApi_watchCompletion = (void (*)(id, SEL, NSString *, id))method_setImplementation(mApiWatch, (IMP)Hook_YTApi_watchCompletion);
  }
  Method mShowW = class_getInstanceMethod(NSClassFromString(@"YTPlayerViewController"), @selector(showWatch:));
  if(mShowW){
   orig_YTPlayer_showWatch = (void (*)(id, SEL, id))method_setImplementation(mShowW, (IMP)Hook_YTPlayer_showWatch);
  }
  Method mStartW = class_getInstanceMethod(NSClassFromString(@"YTPlayerViewController"), @selector(startWatch:));
  if(mStartW){
   orig_YTPlayer_startWatch = (void (*)(id, SEL, id))method_setImplementation(mStartW, (IMP)Hook_YTPlayer_startWatch);
  }
  Method mYTHttp = class_getInstanceMethod(NSClassFromString(@"YTHTTPSession"), @selector(dataTaskWithRequest:completion:));
  if(mYTHttp){
   orig_YTHTTPSession_dataTask = (id (*)(id, SEL, NSURLRequest *, id))method_setImplementation(mYTHttp, (IMP)Hook_YTHTTPSession_dataTask);
  }
  Class sessCls = [[NSURLSession sharedSession] class] ?: [NSURLSession class];
  Method mNSUrl = class_getInstanceMethod(sessCls, @selector(dataTaskWithRequest:completionHandler:));
  if(mNSUrl){
   orig_NSURLSession_dataTask = (id (*)(id, SEL, NSURLRequest *, id))method_setImplementation(mNSUrl, (IMP)Hook_NSURLSession_dataTask);
  }
  dispatch_async(dispatch_get_main_queue(),^{[TRDRoadAudio install];});
  name=@"YTPlayback";selector=@"loadWatch:startAt:";replacement=(IMP)YouTube;original=(IMP *)&oldYT;a="@";b="d";
 }
 else if([bundle isEqual:@"com.codex.poddash"]){name=@"Podcasts";selector=@"playIndex:";replacement=(IMP)Podcast;original=(IMP *)&oldPod;a="iq";}
 else if([bundle isEqual:@"com.google.ios.youtube"]){return;}
 else return;
 Class cls=NSClassFromString(name);SEL sel=NSSelectorFromString(selector);Method method=class_getInstanceMethod(cls,sel);BOOL valid=Signature(method,a,b);BOOL installed=valid;
 if(installed)*original=method_setImplementation(method,replacement);
 if([bundle isEqual:@"com.himais0giiiin.ytnine"]){Method remote=class_getInstanceMethod(NSClassFromString(@"YTAppDelegate"),@selector(remoteControlReceivedWithEvent:));if(Signature(remote,"@",NULL))oldRemote=(void(*)(id,SEL,UIEvent *))method_setImplementation(remote,(IMP)RoadRemote);}
if([bundle isEqual:@"com.legacymusic.app"]){Method remote=class_getInstanceMethod(NSClassFromString(@"LTAppDelegate"),@selector(remoteControlReceivedWithEvent:));if(Signature(remote,"@",NULL))oldRemote=(void(*)(id,SEL,UIEvent *))method_setImplementation(remote,(IMP)RoadRemote);[TRDRoadAudio install];}
 NSString *path=[NSString stringWithFormat:@"/var/mobile/codex-car/browse-hook-%@.plist",name];[@{@"installed":@(installed),@"signature":method?[NSString stringWithUTF8String:method_getTypeEncoding(method)]:@"missing",@"class":name,@"selector":selector,@"bundle":bundle}writeToFile:path atomically:YES];
}}
