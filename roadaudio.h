// Recovered selectors from the installed ARMv7 apps; no SpringBoard hooks.

@interface NSObject(TRDRoadSelectors)

+(id)sharedController;

+(id)sharedStore;

+(id)shared;

-(NSString *)title;

-(id)playlist;

-(NSArray *)playlists;

-(NSArray *)tracks;

-(NSArray *)downloadedTracks;

-(NSArray *)recentTracks;

-(NSArray *)tracksFromResults;

-(NSArray *)libraryTracks;

-(NSArray *)mostPlayedTracks;

-(UIView *)sidebarView;

-(UIViewController *)tabController;

-(NSArray *)queue;

-(NSString *)videoId;

-(NSInteger)currentIndex;

-(NSInteger)repeatMode;

-(BOOL)isPlaying;
-(BOOL)hasActivePlayer;
-(void)playQueue:(id)queue atIndex:(NSUInteger)index;
-(void)nextTrack;

-(void)previousTrack;

-(void)playNextVideo;

-(void)playPreviousVideo;

-(void)playNext;

-(void)playPrevious;

-(BOOL)hasNext;

-(BOOL)hasPrevious;

-(id)audioPlayer;

-(id)nextVideo;

-(void)play;
-(void)pause;
-(void)toggle;
-(void)stop;
-(BOOL)playing;
-(BOOL)shouldPlay;
-(void)updateNowPlaying;
-(id)player;

@end

static UIViewController *TRDFindController(NSString *name){

 NSMutableArray *pending=[NSMutableArray array];UIViewController *root=[UIApplication sharedApplication].keyWindow.rootViewController;if(root)[pending addObject:root];unsigned visited=0;

 while(pending.count&&visited++<64){UIViewController *v=pending.lastObject;[pending removeLastObject];if([NSStringFromClass([v class])isEqual:name])return v;[pending addObjectsFromArray:v.childViewControllers];if(v.presentedViewController)[pending addObject:v.presentedViewController];}return nil;

}

static NSArray *TRDExpandQueue(id owner,NSArray *queue,NSUInteger *index){

 if(![queue isKindOfClass:[NSArray class]]||queue.count==0)return queue;

 if(queue.count>1){

  [@{@"event":@"already-multi-track",@"count":@(queue.count),@"index":@(*index)}writeToFile:@"/var/mobile/codex-car/ninja-continuous.plist" atomically:YES];

  return queue;

 }

 id selected=queue[0];

 NSString *key=[selected respondsToSelector:@selector(videoId)]?[selected videoId]:nil;

 NSString *selTitle=[selected respondsToSelector:@selector(title)]?[selected title]:nil;

 if(!key.length&&!selTitle.length)return queue;



 Class cls=NSClassFromString(@"LTPlaylistStore");

 id store=[cls respondsToSelector:@selector(sharedStore)]?[cls sharedStore]:nil;



 NSMutableArray *candidates=[NSMutableArray array];



 // 1. Current active view controller

 UIViewController *playlistVC=TRDFindController(@"LTLocalPlaylistDetailViewController");

 if(playlistVC&&[playlistVC respondsToSelector:@selector(playlist)]){

  id pl=[playlistVC playlist];

  if(pl&&[pl respondsToSelector:@selector(tracks)]){

   NSArray *tr=[pl tracks];

   if(tr.count>=2)[candidates addObject:tr];

  }

 }

 UIViewController *searchVC=TRDFindController(@"LTSearchViewController");

 if(searchVC&&[searchVC respondsToSelector:@selector(tracksFromResults)]){

  NSArray *tr=[searchVC tracksFromResults];

  if(tr.count>=2)[candidates addObject:tr];

 }



 // 2. Playlists in store

 if(store&&[store respondsToSelector:@selector(playlists)]){

  NSArray *playlists=[store playlists];

  for(id pl in playlists){

   if([pl respondsToSelector:@selector(tracks)]){

    NSArray *tr=[pl tracks];

    if(tr.count>=2)[candidates addObject:tr];

   }

  }

 }



 // 3. Downloaded / offline tracks

 if(store&&[store respondsToSelector:@selector(downloadedTracks)]){

  NSArray *tr=[store downloadedTracks];

  if(tr.count>=2)[candidates addObject:tr];

 }



 // 4. Recent tracks

 if(store&&[store respondsToSelector:@selector(recentTracks)]){

  NSArray *tr=[store recentTracks];

  if(tr.count>=2)[candidates addObject:tr];

 }



 // 5. Library tracks

 if(store&&[store respondsToSelector:@selector(libraryTracks)]){

  NSArray *tr=[store libraryTracks];

  if(tr.count>=2)[candidates addObject:tr];

 }



 // Search candidates for matching song

 for(NSArray *list in candidates){

  for(NSUInteger i=0;i<list.count;i++){

   id track=list[i];

   NSString *candId=[track respondsToSelector:@selector(videoId)]?[track videoId]:nil;

   NSString *candTitle=[track respondsToSelector:@selector(title)]?[track title]:nil;



   BOOL match=NO;

   if(key.length&&candId.length&&[candId isEqual:key])match=YES;

   else if(selTitle.length&&candTitle.length&&[candTitle isEqual:selTitle])match=YES;



   if(match){

    *index=i;

    [@{@"event":@"expanded-to-list",@"count":@(list.count),@"index":@(i),@"title":selTitle?:@""}writeToFile:@"/var/mobile/codex-car/ninja-continuous.plist" atomically:YES];

    return list;

   }

  }

 }



 // Fallback composite: selected song + recent or library tracks

 NSMutableArray *composite=[NSMutableArray arrayWithObject:selected];

 NSArray *fallback=nil;

 if(store&&[store respondsToSelector:@selector(recentTracks)])fallback=[store recentTracks];

 if((!fallback||fallback.count<2)&&store&&[store respondsToSelector:@selector(libraryTracks)])fallback=[store libraryTracks];



 if(fallback.count>0){

  for(id t in fallback){

   NSString *candId=[t respondsToSelector:@selector(videoId)]?[t videoId]:nil;

   if(!candId.length||!key.length||![candId isEqual:key]){

    [composite addObject:t];

   }

  }

  *index=0;

  [@{@"event":@"expanded-to-composite-list",@"count":@(composite.count),@"index":@0,@"title":selTitle?:@""}writeToFile:@"/var/mobile/codex-car/ninja-continuous.plist" atomically:YES];

  return composite;

 }



 return queue;

}

static void TRDInstallCarControls(void);
static void TRDCarRefreshMetadata(NSString *reason);

@interface TRDRoadAudio:NSObject

@property double lastCommand;

@property NSInteger lastDirection;

-(MPRemoteCommandHandlerStatus)next:(id)event;

-(MPRemoteCommandHandlerStatus)previous:(id)event;

+(void)install;

+(void)captureMusic;

+(void)captureYT;

+(void)testNext;

+(void)testPrevious;

@end

static TRDRoadAudio *roadAudio;

static BOOL TRDRoadSkipInFlight = NO;
static UIBackgroundTaskIdentifier gTRDRoadBgTask = 0;

static void TRDHoldMediaAppAwakeInBackground(double seconds){
 dispatch_async(dispatch_get_main_queue(), ^{
  UIApplication *app = [UIApplication sharedApplication];
  if(!app) return;
  UIBackgroundTaskIdentifier oldTask = gTRDRoadBgTask;
  __block UIBackgroundTaskIdentifier newTask = UIBackgroundTaskInvalid;
  newTask = [app beginBackgroundTaskWithName:@"TRDRoadTrackTransition" expirationHandler:^{
   if(newTask != UIBackgroundTaskInvalid){
    if(gTRDRoadBgTask == newTask) gTRDRoadBgTask = UIBackgroundTaskInvalid;
    [app endBackgroundTask:newTask];
    newTask = UIBackgroundTaskInvalid;
   }
  }];
  if(newTask != UIBackgroundTaskInvalid){
   gTRDRoadBgTask = newTask;
   if(oldTask != UIBackgroundTaskInvalid && oldTask != 0){
    [app endBackgroundTask:oldTask];
   }
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if(newTask != UIBackgroundTaskInvalid){
     if(gTRDRoadBgTask == newTask) gTRDRoadBgTask = UIBackgroundTaskInvalid;
     [app endBackgroundTask:newTask];
     newTask = UIBackgroundTaskInvalid;
    }
   });
  }
 });
}

static void TRDEnsureNinjaPlaybackResumedRetries(id player, int retriesLeft){
 if(!player || retriesLeft <= 0) return;
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.65 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
  @try {
   AVAudioSession *audSess = [AVAudioSession sharedInstance];
   [audSess setCategory:AVAudioSessionCategoryPlayback error:nil];
   [audSess setActive:YES error:nil];
  } @catch(NSException *e){}
  BOOL playing = [player respondsToSelector:@selector(isPlaying)] && [player isPlaying];
  if(!playing){
   if([player respondsToSelector:@selector(play)]) [(id)player performSelector:@selector(play)];
   TRDEnsureNinjaPlaybackResumedRetries(player, retriesLeft - 1);
  } else {
   TRDCarRefreshMetadata(@"skip-playing-confirmed");
  }
 });
}

static NSArray *TRDBuildFullNinjaFallbackList(id currentTrack, NSUInteger *outCurrentIdx){
 if(outCurrentIdx) *outCurrentIdx = 0;
 Class sc = NSClassFromString(@"LTPlaylistStore");
 id store = [sc respondsToSelector:@selector(sharedStore)] ? [sc sharedStore] : nil;
 NSMutableArray *all = [NSMutableArray array];
 NSMutableSet *seenIds = [NSMutableSet set];
 void (^appendList)(NSArray *) = ^(NSArray *arr){
  if(![arr isKindOfClass:[NSArray class]]) return;
  for(id t in arr){
   NSString *vid = ([t respondsToSelector:@selector(videoId)] && [[t videoId] isKindOfClass:[NSString class]]) ? [t videoId] : @"";
   if(vid.length > 0){
    if([seenIds containsObject:vid]) continue;
    [seenIds addObject:vid];
   }
   [all addObject:t];
  }
 };
 if(currentTrack) appendList(@[currentTrack]);
 if(store){
  if([store respondsToSelector:@selector(downloadedTracks)]) appendList([store downloadedTracks]);
  if([store respondsToSelector:@selector(recentTracks)]) appendList([store recentTracks]);
  if([store respondsToSelector:@selector(libraryTracks)]) appendList([store libraryTracks]);
  if([store respondsToSelector:@selector(playlists)]){
   for(id pl in [store playlists]){
    if([pl respondsToSelector:@selector(tracks)]) appendList([pl tracks]);
   }
  }
 }
 if(currentTrack && outCurrentIdx){
  NSString *curVid = ([currentTrack respondsToSelector:@selector(videoId)] && [[currentTrack videoId] isKindOfClass:[NSString class]]) ? [currentTrack videoId] : @"";
  for(NSUInteger i = 0; i < all.count; i++){
   id t = all[i];
   NSString *vid = ([t respondsToSelector:@selector(videoId)] && [[t videoId] isKindOfClass:[NSString class]]) ? [t videoId] : @"";
   if(t == currentTrack || (curVid.length > 0 && [vid isEqualToString:curVid])){
    *outCurrentIdx = i;
    break;
   }
  }
 }
 return all;
}

@implementation TRDRoadAudio

-(MPRemoteCommandHandlerStatus)move:(BOOL)next{__block BOOL delivered=NO;void(^action)(void)=^{double now=[NSDate timeIntervalSinceReferenceDate];NSInteger direction=next?1:-1;if(self.lastDirection==direction&&now-self.lastCommand<.35){delivered=YES;return;}self.lastCommand=now;self.lastDirection=direction;
TRDHoldMediaAppAwakeInBackground(28.0);
Class pc=NSClassFromString(@"LTPlayerController");
id player=[pc respondsToSelector:@selector(sharedController)]?[pc sharedController]:nil;
if(player){
 @try {
  AVAudioSession *audSess=[AVAudioSession sharedInstance];
  [audSess setCategory:AVAudioSessionCategoryPlayback error:nil];
  [audSess setActive:YES error:nil];
 } @catch(NSException *e){}
 NSArray *q=[player respondsToSelector:@selector(queue)]?[player queue]:nil;
 NSInteger curIdx=[player respondsToSelector:@selector(currentIndex)]?[player currentIndex]:0;
 if(curIdx < 0 || (q.count > 0 && curIdx >= (NSInteger)q.count)) curIdx = 0;

 // If queue has <= 1 track (e.g. single-song search or resumed 1-track state), expand automatically into full library/downloaded/recent list!
 if(!q || q.count <= 1 || ([player respondsToSelector:@selector(hasActivePlayer)] && ![player hasActivePlayer])){
  id curTrack = (q.count > 0) ? q[curIdx] : nil;
  NSUInteger expIdx = 0;
  NSArray *expanded = TRDBuildFullNinjaFallbackList(curTrack, &expIdx);
  if((!expanded || expanded.count <= 1) && q.count == 1){
   expanded = TRDExpandQueue(player, q, &expIdx);
  }
  if(expanded.count > 0 && [player respondsToSelector:@selector(playQueue:atIndex:)]){
   NSUInteger targetIdx = 0;
   if(expanded.count > 1){
    targetIdx = next
     ? ((expIdx + 1) % expanded.count)
     : ((expIdx + expanded.count - 1) % expanded.count);
   }
   TRDRoadSkipInFlight = YES;
   [player playQueue:expanded atIndex:targetIdx];
   TRDRoadSkipInFlight = NO;
   TRDEnsureNinjaPlaybackResumedRetries(player, 8);
   delivered = YES;
   [@{@"command":next?@"next-expanded":@"prev-expanded",@"count":@(expanded.count),@"index":@(targetIdx),@"target":@"audioNINJA",@"at":[NSDate date]} writeToFile:@"/var/mobile/codex-car/ninja-remote.plist" atomically:YES];
   return;
  }
 }

 // Multi-track queue: wrap cleanly at ends and force index advance if nextTrack/previousTrack rewinds or stalls!
 if(q.count > 1){
  NSUInteger targetIdx = next
   ? (NSUInteger)((curIdx + 1) % (NSInteger)q.count)
   : (NSUInteger)((curIdx + (NSInteger)q.count - 1) % (NSInteger)q.count);
  if([player respondsToSelector:@selector(playQueue:atIndex:)]){
   TRDRoadSkipInFlight = YES;
   [player playQueue:q atIndex:targetIdx];
   TRDRoadSkipInFlight = NO;
   TRDEnsureNinjaPlaybackResumedRetries(player, 8);
   delivered = YES;
  } else if([player respondsToSelector:next?@selector(nextTrack):@selector(previousTrack)]){
   if(next)[player nextTrack];else [player previousTrack];
   TRDEnsureNinjaPlaybackResumedRetries(player, 8);
   delivered = YES;
  }
  if(delivered){
   [@{@"command":next?@"next":@"previous",@"fromIdx":@(curIdx),@"toIdx":@(targetIdx),@"count":@(q.count),@"delivered":@YES,@"target":@"audioNINJA",@"at":[NSDate date]}writeToFile:@"/var/mobile/codex-car/ninja-remote.plist" atomically:YES];
   return;
  }
 }
}
id vc=TRDFindController(@"YTPlayerViewController");if(vc&&[vc respondsToSelector:next?@selector(playNextVideo):@selector(playPreviousVideo)]){if(next)[vc playNextVideo];else [vc playPreviousVideo];delivered=YES;}else{Class cls=NSClassFromString(@"YTQueue");id q=[cls respondsToSelector:@selector(shared)]?[cls shared]:nil;if(q&&((next&&[q hasNext])||(!next&&[q hasPrevious]))){if(next)[q playNext];else [q playPrevious];delivered=YES;}}
if(!delivered && [NSBundle.mainBundle.bundleIdentifier isEqual:@"com.himais0giiiin.ytnine"]){
 notify_post(next ? "com.codex.trd.youtube.next.hw" : "com.codex.trd.youtube.previous.hw");
 delivered=YES;
}
[@{@"command":next?@"next":@"previous",@"delivered":@(delivered),@"at":[NSDate date]}writeToFile:@"/var/mobile/codex-car/ytnine-remote.plist" atomically:YES];};if([NSThread isMainThread])action();else dispatch_sync(dispatch_get_main_queue(),action);return delivered?MPRemoteCommandHandlerStatusSuccess:MPRemoteCommandHandlerStatusNoActionableNowPlayingItem;}

-(MPRemoteCommandHandlerStatus)next:(id)event{MPRemoteCommandHandlerStatus result=[self move:YES];if([NSBundle.mainBundle.bundleIdentifier isEqual:@"com.legacymusic.app"]){dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.35*NSEC_PER_SEC)),dispatch_get_main_queue(),^{TRDCarRefreshMetadata(@"next");});dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.15*NSEC_PER_SEC)),dispatch_get_main_queue(),^{TRDCarRefreshMetadata(@"next-settled");});}return result;}

-(MPRemoteCommandHandlerStatus)previous:(id)event{MPRemoteCommandHandlerStatus result=[self move:NO];if([NSBundle.mainBundle.bundleIdentifier isEqual:@"com.legacymusic.app"]){dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.35*NSEC_PER_SEC)),dispatch_get_main_queue(),^{TRDCarRefreshMetadata(@"previous");});dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.15*NSEC_PER_SEC)),dispatch_get_main_queue(),^{TRDCarRefreshMetadata(@"previous-settled");});}return result;}

+(void)install{if(!roadAudio)roadAudio=[TRDRoadAudio new];MPRemoteCommandCenter *center=[MPRemoteCommandCenter sharedCommandCenter];[center.nextTrackCommand removeTarget:nil];[center.previousTrackCommand removeTarget:nil];[center.nextTrackCommand addTarget:roadAudio action:@selector(next:)];[center.previousTrackCommand addTarget:roadAudio action:@selector(previous:)];center.nextTrackCommand.enabled=YES;center.previousTrackCommand.enabled=YES;[[UIApplication sharedApplication]beginReceivingRemoteControlEvents];TRDInstallCarControls();
 if([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.legacymusic.app"]){
  static BOOL sEndObsInstalled = NO;
  if(!sEndObsInstalled){
   sEndObsInstalled = YES;
   [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n){
    TRDHoldMediaAppAwakeInBackground(28.0);
    Class pc = NSClassFromString(@"LTPlayerController");
    id pl = [pc respondsToSelector:@selector(sharedController)] ? [pc sharedController] : nil;
    if(pl) TRDEnsureNinjaPlaybackResumedRetries(pl, 8);
   }];
  }
 }
}

+(void)captureYT{MPRemoteCommandCenter *c=[MPRemoteCommandCenter sharedCommandCenter];id vc=TRDFindController(@"YTPlayerViewController");NSDictionary *info=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;[@{@"nextEnabled":@(c.nextTrackCommand.enabled),@"previousEnabled":@(c.previousTrackCommand.enabled),@"controller":@(vc!=nil),@"nextModel":@([vc respondsToSelector:@selector(nextVideo)]&&[vc nextVideo]!=nil),@"title":info[MPMediaItemPropertyTitle]?:@"",@"rate":info[MPNowPlayingInfoPropertyPlaybackRate]?:@0}writeToFile:@"/var/mobile/h109-build/yt-road-state.plist" atomically:YES];}

+(void)testNext{[roadAudio next:nil];}

+(void)testPrevious{[roadAudio previous:nil];}

+(void)captureMusic{Class cls=NSClassFromString(@"LTPlayerController");id p=[cls respondsToSelector:@selector(sharedController)]?[cls sharedController]:nil;Class storeClass=NSClassFromString(@"LTPlaylistStore");id store=[storeClass respondsToSelector:@selector(sharedStore)]?[storeClass sharedStore]:nil;[@{@"queue":@([[p queue]count]),@"index":@([p currentIndex]),@"repeat":@([p repeatMode]),@"playing":@([p isPlaying]),@"library":@([[store libraryTracks]count])}writeToFile:@"/var/mobile/h109-build/ninja-road-state.plist" atomically:YES];}

@end

#import "TRDCarMedia.h"

static void(*oldRemote)(id,SEL,UIEvent *);

static void RoadRemote(id obj,SEL sel,UIEvent *event){
 NSString *bundle=NSBundle.mainBundle.bundleIdentifier;
 if([bundle isEqual:@"com.legacymusic.app"]){
  if(event.subtype==UIEventSubtypeRemoteControlPlay){[roadAudio carPlay:nil];return;}
  if(event.subtype==UIEventSubtypeRemoteControlPause||event.subtype==UIEventSubtypeRemoteControlStop){[roadAudio carPause:nil];return;}
  if(event.subtype==UIEventSubtypeRemoteControlTogglePlayPause){[roadAudio carToggle:nil];return;}
 }else if([bundle isEqual:@"com.himais0giiiin.ytnine"]){
  if(event.subtype==UIEventSubtypeRemoteControlPlay){[roadAudio ytPlay:nil];return;}
  if(event.subtype==UIEventSubtypeRemoteControlPause||event.subtype==UIEventSubtypeRemoteControlStop){[roadAudio ytPause:nil];return;}
  if(event.subtype==UIEventSubtypeRemoteControlTogglePlayPause){[roadAudio ytToggle:nil];return;}
 }
 if(event.subtype==UIEventSubtypeRemoteControlNextTrack){[roadAudio next:event];return;}
 if(event.subtype==UIEventSubtypeRemoteControlPreviousTrack){[roadAudio previous:event];return;}
 oldRemote(obj,sel,event);
}

