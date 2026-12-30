#import <UIKit/UIKit.h>

@protocol TRDMusicDeckDelegate <NSObject>
- (void)musicDeckJumpToQueueIndex:(NSInteger)index title:(NSString *)title;
- (void)musicDeckPlayQuery:(NSString *)query displayTitle:(NSString *)displayTitle;
- (void)musicDeckPlayFavoriteQueueAtIndex:(NSInteger)startIdx items:(NSArray<NSString *> *)items displayTitle:(NSString *)displayTitle;
- (void)musicDeckPlayOfflineAtIndex:(NSInteger)index title:(NSString *)title;
- (void)musicDeckTransportCommand:(NSInteger)tag;
- (void)musicDeckDidToggleFavorite:(BOOL)isFav title:(NSString *)title;
- (void)musicDeckDidTapVoiceMic;
- (void)musicDeckDidDismiss;
@end

static NSString *const kTRDFavoritesPath = @"/var/mobile/codex-car/music-favorites.plist";
static NSString *const kTRDRecentTracksPath = @"/var/mobile/codex-car/music-recent.plist";

static inline NSArray<NSDictionary *> *TRDLoadTrackStore(NSString *path) {
    NSArray *arr = [NSArray arrayWithContentsOfFile:path];
    return [arr isKindOfClass:[NSArray class]] ? arr : @[];
}

static inline void TRDSaveTrackStore(NSString *path, NSArray<NSDictionary *> *arr) {
    if (!arr) arr = @[];
    [arr writeToFile:path atomically:YES];
}

static inline BOOL TRDIsTrackFavorited(NSString *title) {
    if (!title.length) return NO;
    for (NSDictionary *d in TRDLoadTrackStore(kTRDFavoritesPath)) {
        if ([d isKindOfClass:[NSDictionary class]] && [d[@"title"] isEqualToString:title]) return YES;
    }
    return NO;
}

static inline BOOL TRDToggleFavoriteTrack(NSString *title, NSString *artist, NSString *vid, NSString *thumb, double duration) {
    if (!title.length || [title isEqualToString:@"Choose your music"]) return NO;
    NSMutableArray *list = [TRDLoadTrackStore(kTRDFavoritesPath) mutableCopy];
    NSInteger found = -1;
    for (NSInteger i = 0; i < (NSInteger)list.count; i++) {
        NSDictionary *d = list[i];
        if ([d isKindOfClass:[NSDictionary class]] && [d[@"title"] isEqualToString:title]) {
            found = i;
            break;
        }
    }
    if (found >= 0) {
        [list removeObjectAtIndex:found];
        TRDSaveTrackStore(kTRDFavoritesPath, list);
        return NO;
    }
    NSDictionary *entry = @{
        @"title": title ?: @"",
        @"artist": artist ?: @"",
        @"videoId": vid ?: @"",
        @"thumbnail": thumb ?: @"",
        @"duration": @(MAX(0.0, duration)),
        @"at": [NSDate date]
    };
    [list insertObject:entry atIndex:0];
    if (list.count > 60) [list removeObjectsInRange:NSMakeRange(60, list.count - 60)];
    TRDSaveTrackStore(kTRDFavoritesPath, list);
    return YES;
}

static inline void TRDRecordRecentTrack(NSString *title, NSString *artist, NSString *vid, NSString *thumb, double duration) {
    if (!title.length || [title isEqualToString:@"Choose your music"]) return;
    NSMutableArray *list = [TRDLoadTrackStore(kTRDRecentTracksPath) mutableCopy];
    for (NSInteger i = (NSInteger)list.count - 1; i >= 0; i--) {
        NSDictionary *d = list[i];
        if ([d isKindOfClass:[NSDictionary class]] && [d[@"title"] isEqualToString:title]) {
            [list removeObjectAtIndex:i];
        }
    }
    NSDictionary *entry = @{
        @"title": title ?: @"",
        @"artist": artist ?: @"",
        @"videoId": vid ?: @"",
        @"thumbnail": thumb ?: @"",
        @"duration": @(MAX(0.0, duration)),
        @"at": [NSDate date]
    };
    [list insertObject:entry atIndex:0];
    if (list.count > 200) [list removeObjectsInRange:NSMakeRange(200, list.count - 200)];
    TRDSaveTrackStore(kTRDRecentTracksPath, list);
}

// 100% Crisp Retina Vector Icon Kit (Zero Emojis — Lexus / Apple Music Ultra Aesthetic)
// kind: 1=Queue, 2=HeartOutline, 3=HeartFilled, 4=RecentClock, 5=MoodSparkle,
//       6=Search, 7=Mic, 8=Lyrics, 9=CloseX, 10=Prev, 11=Play, 12=Pause, 13=Next, 14=MiniEQ
static inline UIImage *TRDDeckVectorIcon(NSInteger kind, CGFloat sz, UIColor *col) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(sz, sz), NO, 0.0);
    CGContextRef c = UIGraphicsGetCurrentContext();
    UIColor *ink = col ?: [UIColor whiteColor];
    CGContextSetStrokeColorWithColor(c, ink.CGColor);
    CGContextSetFillColorWithColor(c, ink.CGColor);
    CGContextSetLineWidth(c, MAX(1.4, sz * 0.105));
    CGContextSetLineCap(c, kCGLineCapRound);
    CGContextSetLineJoin(c, kCGLineJoinRound);

    if (kind == 1) { // Queue
        CGContextMoveToPoint(c, sz * 0.12, sz * 0.24); CGContextAddLineToPoint(c, sz * 0.86, sz * 0.24);
        CGContextMoveToPoint(c, sz * 0.12, sz * 0.50); CGContextAddLineToPoint(c, sz * 0.86, sz * 0.50);
        CGContextMoveToPoint(c, sz * 0.12, sz * 0.76); CGContextAddLineToPoint(c, sz * 0.54, sz * 0.76);
        CGContextStrokePath(c);
        CGContextMoveToPoint(c, sz * 0.66, sz * 0.62);
        CGContextAddLineToPoint(c, sz * 0.89, sz * 0.76);
        CGContextAddLineToPoint(c, sz * 0.66, sz * 0.90);
        CGContextClosePath(c);
        CGContextFillPath(c);
    } else if (kind == 2 || kind == 3) { // Heart Outline / Filled
        UIBezierPath *hp = [UIBezierPath bezierPath];
        [hp moveToPoint:CGPointMake(sz * 0.50, sz * 0.84)];
        [hp addCurveToPoint:CGPointMake(sz * 0.14, sz * 0.42) controlPoint1:CGPointMake(sz * 0.30, sz * 0.70) controlPoint2:CGPointMake(sz * 0.14, sz * 0.56)];
        [hp addCurveToPoint:CGPointMake(sz * 0.50, sz * 0.30) controlPoint1:CGPointMake(sz * 0.14, sz * 0.20) controlPoint2:CGPointMake(sz * 0.38, sz * 0.16)];
        [hp addCurveToPoint:CGPointMake(sz * 0.86, sz * 0.42) controlPoint1:CGPointMake(sz * 0.62, sz * 0.16) controlPoint2:CGPointMake(sz * 0.86, sz * 0.20)];
        [hp addCurveToPoint:CGPointMake(sz * 0.50, sz * 0.84) controlPoint1:CGPointMake(sz * 0.86, sz * 0.56) controlPoint2:CGPointMake(sz * 0.70, sz * 0.70)];
        [hp closePath];
        hp.lineWidth = MAX(1.5, sz * 0.105);
        if (kind == 3) { [hp fill]; }
        [hp stroke];
    } else if (kind == 4) { // Clock / Recent
        CGContextAddEllipseInRect(c, CGRectMake(sz * 0.14, sz * 0.14, sz * 0.72, sz * 0.72));
        CGContextMoveToPoint(c, sz * 0.50, sz * 0.28);
        CGContextAddLineToPoint(c, sz * 0.50, sz * 0.52);
        CGContextAddLineToPoint(c, sz * 0.68, sz * 0.62);
        CGContextStrokePath(c);
    } else if (kind == 5) { // Mood Sparkle
        UIBezierPath *sp = [UIBezierPath bezierPath];
        [sp moveToPoint:CGPointMake(sz * 0.50, sz * 0.10)];
        [sp addQuadCurveToPoint:CGPointMake(sz * 0.90, sz * 0.50) controlPoint:CGPointMake(sz * 0.56, sz * 0.44)];
        [sp addQuadCurveToPoint:CGPointMake(sz * 0.50, sz * 0.90) controlPoint:CGPointMake(sz * 0.56, sz * 0.56)];
        [sp addQuadCurveToPoint:CGPointMake(sz * 0.10, sz * 0.50) controlPoint:CGPointMake(sz * 0.44, sz * 0.56)];
        [sp addQuadCurveToPoint:CGPointMake(sz * 0.50, sz * 0.10) controlPoint:CGPointMake(sz * 0.44, sz * 0.44)];
        [sp closePath];
        [sp fill];
    } else if (kind == 6) { // Search
        CGContextAddEllipseInRect(c, CGRectMake(sz * 0.14, sz * 0.14, sz * 0.52, sz * 0.52));
        CGContextMoveToPoint(c, sz * 0.60, sz * 0.60);
        CGContextAddLineToPoint(c, sz * 0.86, sz * 0.86);
        CGContextStrokePath(c);
    } else if (kind == 7) { // Mic
        UIBezierPath *cap = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(sz * 0.34, sz * 0.12, sz * 0.32, sz * 0.46) cornerRadius:sz * 0.16];
        cap.lineWidth = MAX(1.5, sz * 0.10);
        [cap stroke];
        CGContextAddArc(c, sz * 0.50, sz * 0.46, sz * 0.27, 0.05 * M_PI, 0.95 * M_PI, 0);
        CGContextMoveToPoint(c, sz * 0.50, sz * 0.73);
        CGContextAddLineToPoint(c, sz * 0.50, sz * 0.88);
        CGContextMoveToPoint(c, sz * 0.34, sz * 0.88);
        CGContextAddLineToPoint(c, sz * 0.66, sz * 0.88);
        CGContextStrokePath(c);
    } else if (kind == 8) { // Lyrics
        UIBezierPath *box = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(sz * 0.12, sz * 0.16, sz * 0.76, sz * 0.58) cornerRadius:sz * 0.14];
        box.lineWidth = MAX(1.4, sz * 0.095);
        [box stroke];
        CGContextMoveToPoint(c, sz * 0.28, sz * 0.36); CGContextAddLineToPoint(c, sz * 0.72, sz * 0.36);
        CGContextMoveToPoint(c, sz * 0.28, sz * 0.54); CGContextAddLineToPoint(c, sz * 0.58, sz * 0.54);
        CGContextMoveToPoint(c, sz * 0.36, sz * 0.74); CGContextAddLineToPoint(c, sz * 0.24, sz * 0.88);
        CGContextStrokePath(c);
    } else if (kind == 9) { // Close X
        CGContextMoveToPoint(c, sz * 0.22, sz * 0.22); CGContextAddLineToPoint(c, sz * 0.78, sz * 0.78);
        CGContextMoveToPoint(c, sz * 0.78, sz * 0.22); CGContextAddLineToPoint(c, sz * 0.22, sz * 0.78);
        CGContextStrokePath(c);
    } else if (kind == 10) { // Prev
        CGContextFillRect(c, CGRectMake(sz * 0.16, sz * 0.22, sz * 0.11, sz * 0.56));
        CGContextMoveToPoint(c, sz * 0.82, sz * 0.22);
        CGContextAddLineToPoint(c, sz * 0.32, sz * 0.50);
        CGContextAddLineToPoint(c, sz * 0.82, sz * 0.78);
        CGContextClosePath(c);
        CGContextFillPath(c);
    } else if (kind == 11) { // Play
        CGContextMoveToPoint(c, sz * 0.28, sz * 0.18);
        CGContextAddLineToPoint(c, sz * 0.82, sz * 0.50);
        CGContextAddLineToPoint(c, sz * 0.28, sz * 0.82);
        CGContextClosePath(c);
        CGContextFillPath(c);
    } else if (kind == 12) { // Pause
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(sz * 0.24, sz * 0.20, sz * 0.18, sz * 0.60) cornerRadius:sz * 0.06] fill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(sz * 0.58, sz * 0.20, sz * 0.18, sz * 0.60) cornerRadius:sz * 0.06] fill];
    } else if (kind == 13) { // Next
        CGContextMoveToPoint(c, sz * 0.18, sz * 0.22);
        CGContextAddLineToPoint(c, sz * 0.68, sz * 0.50);
        CGContextAddLineToPoint(c, sz * 0.18, sz * 0.78);
        CGContextClosePath(c);
        CGContextFillPath(c);
        CGContextFillRect(c, CGRectMake(sz * 0.73, sz * 0.22, sz * 0.11, sz * 0.56));
    } else if (kind == 14) { // Mini 3-Bar EQ
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(sz * 0.14, sz * 0.44, sz * 0.18, sz * 0.42) cornerRadius:sz * 0.08] fill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(sz * 0.41, sz * 0.16, sz * 0.18, sz * 0.70) cornerRadius:sz * 0.08] fill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(sz * 0.68, sz * 0.32, sz * 0.18, sz * 0.54) cornerRadius:sz * 0.08] fill];
    }

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

static inline UIImage *TRDQueueVectorIcon(CGFloat sz, UIColor *col) {
    return TRDDeckVectorIcon(1, sz, col);
}

static inline UIImage *TRDMakeSoftBackdropImage(UIImage *src) {
    if (!src) return nil;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20, 20), YES, 1.0);
    CGContextRef c1 = UIGraphicsGetCurrentContext();
    CGContextSetInterpolationQuality(c1, kCGInterpolationLow);
    [src drawInRect:CGRectMake(0, 0, 20, 20)];
    UIImage *tiny = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (!tiny) return nil;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(140, 140), YES, 1.0);
    CGContextRef c2 = UIGraphicsGetCurrentContext();
    CGContextSetInterpolationQuality(c2, kCGInterpolationHigh);
    [tiny drawInRect:CGRectMake(0, 0, 140, 140)];
    UIImage *soft = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return soft;
}

static inline NSString *TRDDeckFormatDuration(double sec) {
    if (!isfinite(sec) || sec <= 0.5) return @"";
    long long s = (long long)llround(sec);
    if (s >= 3600) return [NSString stringWithFormat:@"%lld:%02lld:%02lld", s / 3600, (s / 60) % 60, s % 60];
    return [NSString stringWithFormat:@"%lld:%02lld", s / 60, s % 60];
}

@interface TRDMusicDeckView : UIView <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate>
@property (nonatomic, weak) id<TRDMusicDeckDelegate> delegate;
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UIImageView *backdropArtView;
@property (nonatomic, strong) CAGradientLayer *cardGlow;
@property (nonatomic, strong) NSArray<UIButton *> *tabButtons;
@property (nonatomic, strong) UIView *tabUnderline;
@property (nonatomic, assign) NSInteger selectedTab; // 0=UP NEXT, 1=FAVORITES, 2=RECENT, 3=MOOD MIX
@property (nonatomic, strong) UITextField *searchField;
@property (nonatomic, strong) UIButton *searchGoBtn;
@property (nonatomic, strong) UIButton *voiceMicBtn;
@property (nonatomic, strong) UIView *leftArtShadow;
@property (nonatomic, strong) UIImageView *leftArt;
@property (nonatomic, strong) UILabel *leftTitle;
@property (nonatomic, strong) UILabel *leftArtist;
@property (nonatomic, strong) UIButton *favBtn;
@property (nonatomic, strong) UILabel *lyricPrev;
@property (nonatomic, strong) UILabel *lyricCur;
@property (nonatomic, strong) UILabel *lyricNext;
@property (nonatomic, strong) UIButton *playPauseBtn;
@property (nonatomic, strong) UIButton *clearRecentBtn;
@property (nonatomic, strong) UIButton *shuffleTabBtn;
@property (nonatomic, strong) UIButton *soundStageBtn;
@property (nonatomic, assign) NSInteger soundStageIdx;
@property (nonatomic, assign) double lyricSyncOffset;
@property (nonatomic, strong) UILabel *lyricSyncBadge;
@property (nonatomic, strong) UIButton *repeatOneBtn;
@property (nonatomic, strong) UIView *cinemaOverlay;
@property (nonatomic, strong) UIImageView *cinemaBackdrop;
@property (nonatomic, strong) UIImageView *cinemaVinyl;
@property (nonatomic, strong) UILabel *cinemaTitleLbl;
@property (nonatomic, strong) UILabel *cinemaArtistLbl;
@property (nonatomic, strong) UILabel *cinemaLyricPrev;
@property (nonatomic, strong) UILabel *cinemaLyricCur;
@property (nonatomic, strong) UILabel *cinemaLyricNext;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIScrollView *moodGrid;
@property (nonatomic, strong) UILabel *emptyHint;
@property (nonatomic, strong) UIColor *glowColor;
@property (nonatomic, copy) NSString *currentTitle;
@property (nonatomic, copy) NSString *currentArtist;
@property (nonatomic, copy) NSString *currentVid;
@property (nonatomic, copy) NSString *currentThumb;
@property (nonatomic, assign) double currentDuration;
@property (nonatomic, assign) BOOL isPlaying;
@property (nonatomic, strong) NSArray<NSDictionary *> *queueTracks;
@property (nonatomic, assign) NSInteger queueIndex;
@property (nonatomic, strong) NSArray<NSDictionary *> *favTracks;
@property (nonatomic, strong) NSArray<NSDictionary *> *offlineTracks;
@property (nonatomic, strong) NSArray<NSDictionary *> *recentTracks;
@property (nonatomic, strong) NSArray<NSDictionary *> *moodPresets;
@property (nonatomic, strong) NSCache *thumbCache;
- (void)presentInView:(UIView *)hostView initialTab:(NSInteger)tab glowColor:(UIColor *)glow title:(NSString *)title artist:(NSString *)artist artwork:(UIImage *)art duration:(double)dur playing:(BOOL)playing;
- (void)presentInView:(UIView *)hostView glowColor:(UIColor *)glow title:(NSString *)title artist:(NSString *)artist artwork:(UIImage *)art duration:(double)dur playing:(BOOL)playing;
- (void)updateNowPlayingTitle:(NSString *)title artist:(NSString *)artist artwork:(UIImage *)art glow:(UIColor *)glow duration:(double)dur playing:(BOOL)playing;
- (void)updateLyricsLines:(NSArray<NSDictionary *> *)lines atTime:(double)elapsed;
- (void)dismiss;
@end

@implementation TRDMusicDeckView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.72];
        self.thumbCache = [[NSCache alloc] init];
        self.thumbCache.countLimit = 40;
        self.glowColor = [UIColor colorWithRed:0.18 green:0.86 blue:1.0 alpha:1.0];
        self.moodPresets = @[
            @{@"tag":@"LATE NIGHT", @"name":@"Night Drive", @"sub":@"เพลงขับรถกลางคืน ฟังสบาย", @"q":@"เพลงขับรถกลางคืน ฟังสบาย", @"c":@[ @(0.28), @(0.52), @(1.00) ]},
            @{@"tag":@"LOUNGE", @"name":@"Chill & Relax", @"sub":@"เพลงไทยฟังสบาย ชิล ๆ", @"q":@"เพลงไทย ฟังสบาย ชิลๆ", @"c":@[ @(0.14), @(0.84), @(0.78) ]},
            @{@"tag":@"CLASSIC", @"name":@"90s Thai Hits", @"sub":@"รวมเพลงฮิตยุค 90 ตลอดกาล", @"q":@"เพลงฮิต ยุค 90", @"c":@[ @(0.96), @(0.56), @(0.22) ]},
            @{@"tag":@"ENERGY", @"name":@"High-Energy Rock", @"sub":@"เพลงร็อกมันส์ ๆ แก้ง่วง", @"q":@"เพลงร็อกไทย มันส์ๆ แก้ง่วง", @"c":@[ @(0.96), @(0.26), @(0.38) ]},
            @{@"tag":@"ACOUSTIC", @"name":@"Deep & Acoustic", @"sub":@"เพลงซึ้ง ๆ อะคูสติก", @"q":@"เพลงเศร้า ซึ้งๆ ฮิต", @"c":@[ @(0.56), @(0.44), @(0.96) ]},
            @{@"tag":@"GLOBAL", @"name":@"Inter Driving", @"sub":@"Best English Driving Hits", @"q":@"best english driving songs hits", @"c":@[ @(0.20), @(0.74), @(1.00) ]},
            @{@"tag":@"HI-FI", @"name":@"Smooth Jazz Cafe", @"sub":@"แจ๊สเบา ๆ สไตล์ห้องโดยสารหรู", @"q":@"smooth jazz cafe driving music", @"c":@[ @(0.88), @(0.68), @(0.26) ]},
            @{@"tag":@"ROADTRIP", @"name":@"Thai Pop Roadtrip", @"sub":@"เพลงป๊อปไทยร้องตามได้", @"q":@"เพลงป๊อปไทย ฮิต ขับรถ", @"c":@[ @(0.22), @(0.88), @(0.54) ]}
        ];

        UIView *bgTap = [[UIView alloc] initWithFrame:self.bounds];
        bgTap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [bgTap addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)]];
        [self addSubview:bgTap];

        CGFloat W = frame.size.width, H = frame.size.height;
        CGFloat cw = MIN(956.0, W - 40.0), ch = MIN(626.0, H - 58.0);
        self.card = [[UIView alloc] initWithFrame:CGRectMake((W - cw) * 0.5, (H - ch) * 0.5, cw, ch)];
        self.card.backgroundColor = [UIColor colorWithRed:0.045 green:0.055 blue:0.080 alpha:0.96];
        self.card.layer.cornerRadius = 26.0;
        self.card.layer.borderWidth = 1.0;
        self.card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
        self.card.clipsToBounds = YES;
        [self addSubview:self.card];

        // Blurred Album Art Glass Backdrop (Apple Music Ultra style)
        self.backdropArtView = [[UIImageView alloc] initWithFrame:self.card.bounds];
        self.backdropArtView.contentMode = UIViewContentModeScaleAspectFill;
        self.backdropArtView.alpha = 0.34;
        [self.card addSubview:self.backdropArtView];

        UIView *frostedTint = [[UIView alloc] initWithFrame:self.card.bounds];
        frostedTint.backgroundColor = [UIColor colorWithRed:0.04 green:0.05 blue:0.08 alpha:0.74];
        frostedTint.userInteractionEnabled = NO;
        [self.card addSubview:frostedTint];

        self.cardGlow = [CAGradientLayer layer];
        self.cardGlow.frame = self.card.bounds;
        self.cardGlow.startPoint = CGPointMake(0.0, 0.0);
        self.cardGlow.endPoint = CGPointMake(0.85, 0.85);
        self.cardGlow.locations = @[@0.0, @0.45, @1.0];
        [frostedTint.layer addSublayer:self.cardGlow];

        // Top Specular Glass Rim
        UIView *topRim = [[UIView alloc] initWithFrame:CGRectMake(24, 0, cw - 48, 1.0)];
        topRim.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
        [self.card addSubview:topRim];

        // Header Bar — Clean Underline Tabs (full breathing room for all 5 tabs)
        NSArray *tabTitles = @[@"UP NEXT", @"FAVORITES", @"OFFLINE", @"RECENT", @"MOOD"];
        NSInteger tabIcons[5] = {1, 3, 14, 4, 5};
        NSMutableArray *tbs = [NSMutableArray array];
        CGFloat tabX = 24.0;
        for (NSInteger i = 0; i < (NSInteger)tabTitles.count; i++) {
            UIButton *tb = [UIButton buttonWithType:UIButtonTypeCustom];
            CGFloat tw = (i == 0) ? 112.0 : ((i == 1) ? 124.0 : ((i == 2) ? 108.0 : ((i == 3) ? 106.0 : 98.0)));
            tb.frame = CGRectMake(tabX, 11, tw, 40);
            tb.tag = i;
            tb.layer.cornerRadius = 11.0;
            tb.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
            [tb setTitle:tabTitles[i] forState:UIControlStateNormal];
            [tb setImage:TRDDeckVectorIcon(tabIcons[i], 14.0, [UIColor colorWithWhite:0.85 alpha:1.0]) forState:UIControlStateNormal];
            tb.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 6);
            [tb addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.card addSubview:tb];
            [tbs addObject:tb];
            tabX += tw + 8.0;
        }
        self.tabButtons = tbs;

        self.tabUnderline = [[UIView alloc] initWithFrame:CGRectMake(24, 56, 112, 2.5)];
        self.tabUnderline.layer.cornerRadius = 1.25;
        self.tabUnderline.backgroundColor = self.glowColor;
        [self.card addSubview:self.tabUnderline];

        // Hi-Fi Audio Quality Glass Badge (Mark Levinson / Burmester style)
        UILabel *hifiBadge = [[UILabel alloc] initWithFrame:CGRectMake(cw - 186, 17, 118, 24)];
        hifiBadge.text = @"HLS • 128k AAC";
        hifiBadge.font = [UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightHeavy];
        hifiBadge.textColor = [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:0.95];
        hifiBadge.textAlignment = NSTextAlignmentCenter;
        hifiBadge.backgroundColor = [UIColor colorWithRed:0.10 green:0.65 blue:0.85 alpha:0.14];
        hifiBadge.layer.cornerRadius = 12.0;
        hifiBadge.layer.borderWidth = 0.8;
        hifiBadge.layer.borderColor = [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:0.35].CGColor;
        hifiBadge.clipsToBounds = YES;
        [self.card addSubview:hifiBadge];

        // 1-Tap Clear Recent Button (visible on RECENT tab)
        self.clearRecentBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        self.clearRecentBtn.frame = CGRectMake(cw - 252, 17, 58, 24);
        self.clearRecentBtn.layer.cornerRadius = 12.0;
        self.clearRecentBtn.backgroundColor = [UIColor colorWithRed:0.95 green:0.22 blue:0.28 alpha:0.18];
        self.clearRecentBtn.layer.borderWidth = 0.8;
        self.clearRecentBtn.layer.borderColor = [UIColor colorWithRed:1.0 green:0.36 blue:0.40 alpha:0.45].CGColor;
        [self.clearRecentBtn setTitle:@"CLEAR" forState:UIControlStateNormal];
        [self.clearRecentBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.62 blue:0.65 alpha:1.0] forState:UIControlStateNormal];
        self.clearRecentBtn.titleLabel.font = [UIFont systemFontOfSize:10.0 weight:UIFontWeightHeavy];
        self.clearRecentBtn.hidden = YES;
        [self.clearRecentBtn addTarget:self action:@selector(clearRecentTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:self.clearRecentBtn];

        // 1-Tap Shuffle Button (visible on FAVORITES & OFFLINE tabs)
        self.shuffleTabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        self.shuffleTabBtn.frame = CGRectMake(cw - 254, 17, 60, 24);
        self.shuffleTabBtn.layer.cornerRadius = 12.0;
        self.shuffleTabBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.78 blue:0.52 alpha:0.20];
        self.shuffleTabBtn.layer.borderWidth = 0.8;
        self.shuffleTabBtn.layer.borderColor = [UIColor colorWithRed:0.25 green:0.92 blue:0.62 alpha:0.50].CGColor;
        [self.shuffleTabBtn setTitle:@"🔀 MIX" forState:UIControlStateNormal];
        [self.shuffleTabBtn setTitleColor:[UIColor colorWithRed:0.55 green:1.0 blue:0.78 alpha:1.0] forState:UIControlStateNormal];
        self.shuffleTabBtn.titleLabel.font = [UIFont systemFontOfSize:10.0 weight:UIFontWeightHeavy];
        self.shuffleTabBtn.hidden = YES;
        [self.shuffleTabBtn addTarget:self action:@selector(shuffleActiveTabTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:self.shuffleTabBtn];

        // Circular Minimal Close Button
        UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        closeBtn.frame = CGRectMake(cw - 56, 12, 36, 36);
        closeBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
        closeBtn.layer.cornerRadius = 18.0;
        closeBtn.layer.borderWidth = 0.85;
        closeBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
        [closeBtn setImage:TRDDeckVectorIcon(9, 14.0, [UIColor colorWithWhite:0.92 alpha:1.0]) forState:UIControlStateNormal];
        [closeBtn addTarget:self action:@selector(dismiss) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:closeBtn];

        UIView *hdrLine = [[UIView alloc] initWithFrame:CGRectMake(24, 58, cw - 48, 0.8)];
        hdrLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        [self.card addSubview:hdrLine];

        // LEFT PANE (520pt — HERO SING-ALONG LIVE LYRICS STAGE!)
        CGFloat leftW = 520.0;
        self.leftArtShadow = [[UIView alloc] initWithFrame:CGRectMake(26, 74, 108, 108)];
        self.leftArtShadow.backgroundColor = [UIColor clearColor];
        self.leftArtShadow.layer.shadowColor = self.glowColor.CGColor;
        self.leftArtShadow.layer.shadowRadius = 18.0;
        self.leftArtShadow.layer.shadowOpacity = 0.50;
        self.leftArtShadow.layer.shadowOffset = CGSizeMake(0, 6);
        [self.card addSubview:self.leftArtShadow];

        self.leftArt = [[UIImageView alloc] initWithFrame:self.leftArtShadow.bounds];
        self.leftArt.contentMode = UIViewContentModeScaleAspectFill;
        self.leftArt.clipsToBounds = YES;
        self.leftArt.layer.cornerRadius = 15.0;
        self.leftArt.layer.borderWidth = 1.0;
        self.leftArt.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
        self.leftArt.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
        [self.leftArtShadow addSubview:self.leftArt];

        self.leftTitle = [[UILabel alloc] initWithFrame:CGRectMake(148, 86, leftW - 178, 30)];
        self.leftTitle.font = [UIFont systemFontOfSize:21.0 weight:UIFontWeightHeavy];
        self.leftTitle.textColor = [UIColor whiteColor];
        [self.card addSubview:self.leftTitle];

        self.leftArtist = [[UILabel alloc] initWithFrame:CGRectMake(148, 118, leftW - 178, 22)];
        self.leftArtist.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
        self.leftArtist.textColor = [UIColor colorWithWhite:1.0 alpha:0.70];
        [self.card addSubview:self.leftArtist];

        // Circular Ruby Vector Heart Button beside Title
        self.favBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        self.favBtn.frame = CGRectMake(26 + leftW - 44, 96, 42, 42);
        self.favBtn.layer.cornerRadius = 21.0;
        self.favBtn.layer.borderWidth = 0.9;
        [self.favBtn addTarget:self action:@selector(favTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:self.favBtn];

        // HUGE 3-Line Apple Music Sing-Along Live Lyrics Stage (520 x 320 pt!)
        UIView *lyBox = [[UIView alloc] initWithFrame:CGRectMake(26, 196, leftW, ch - 294)];
        lyBox.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
        lyBox.layer.cornerRadius = 20.0;
        lyBox.layer.borderWidth = 0.9;
        lyBox.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.13].CGColor;
        [self.card addSubview:lyBox];

        CGFloat lyH = lyBox.bounds.size.height;
        UIImageView *lyIc = [[UIImageView alloc] initWithFrame:CGRectMake(18, 14, 15, 15)];
        lyIc.image = TRDDeckVectorIcon(8, 15.0, [UIColor colorWithWhite:1.0 alpha:0.55]);
        [lyBox addSubview:lyIc];

        UILabel *lyHdr = [[UILabel alloc] initWithFrame:CGRectMake(38, 13, leftW - 56, 17)];
        lyHdr.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];
        lyHdr.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
        lyHdr.attributedText = [[NSAttributedString alloc] initWithString:@"LIVE LYRICS  •  SING ALONG" attributes:@{NSKernAttributeName: @(1.6)}];
        [lyBox addSubview:lyHdr];

        self.lyricPrev = [[UILabel alloc] initWithFrame:CGRectMake(20, 44, leftW - 40, 56)];
        self.lyricPrev.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightSemibold];
        self.lyricPrev.textColor = [UIColor colorWithWhite:1.0 alpha:0.40];
        self.lyricPrev.textAlignment = NSTextAlignmentCenter;
        self.lyricPrev.numberOfLines = 2;
        self.lyricPrev.adjustsFontSizeToFitWidth = YES;
        self.lyricPrev.minimumScaleFactor = 0.78;
        [lyBox addSubview:self.lyricPrev];

        self.lyricCur = [[UILabel alloc] initWithFrame:CGRectMake(18, (lyH - 116) * 0.5 + 8, leftW - 36, 116)];
        self.lyricCur.font = [UIFont systemFontOfSize:28.0 weight:UIFontWeightHeavy];
        self.lyricCur.textColor = [UIColor whiteColor];
        self.lyricCur.textAlignment = NSTextAlignmentCenter;
        self.lyricCur.numberOfLines = 3;
        self.lyricCur.adjustsFontSizeToFitWidth = YES;
        self.lyricCur.minimumScaleFactor = 0.72;
        self.lyricCur.text = @"Playing via audioNINJA";
        [lyBox addSubview:self.lyricCur];

        self.lyricNext = [[UILabel alloc] initWithFrame:CGRectMake(20, lyH - 68, leftW - 40, 56)];
        self.lyricNext.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightSemibold];
        self.lyricNext.textColor = [UIColor colorWithWhite:1.0 alpha:0.40];
        self.lyricNext.textAlignment = NSTextAlignmentCenter;
        self.lyricNext.numberOfLines = 2;
        self.lyricNext.adjustsFontSizeToFitWidth = YES;
        self.lyricNext.minimumScaleFactor = 0.78;
        [lyBox addSubview:self.lyricNext];

        // Repeat-1 Loop Toggle (top-left of Lyrics box)
        self.repeatOneBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        self.repeatOneBtn.frame = CGRectMake(10, 6, 52, 22);
        self.repeatOneBtn.layer.cornerRadius = 7.0;
        self.repeatOneBtn.layer.borderWidth = 0.8;
        [self.repeatOneBtn setTitle:@"🔁 1" forState:UIControlStateNormal];
        self.repeatOneBtn.titleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightHeavy];
        [self.repeatOneBtn addTarget:self action:@selector(toggleRepeatOneTapped) forControlEvents:UIControlEventTouchUpInside];
        [lyBox addSubview:self.repeatOneBtn];
        [self refreshRepeatOneButton];

        // Live Lyrics Timing Nudge Controls (-1s / 0.0s / +1s) for MV intros
        UIButton *syncMinus = [UIButton buttonWithType:UIButtonTypeCustom];
        syncMinus.frame = CGRectMake(leftW - 122, 6, 34, 22);
        syncMinus.layer.cornerRadius = 7.0;
        syncMinus.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        [syncMinus setTitle:@"-1s" forState:UIControlStateNormal];
        [syncMinus setTitleColor:[UIColor colorWithWhite:0.85 alpha:1.0] forState:UIControlStateNormal];
        syncMinus.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightBold];
        [syncMinus addTarget:self action:@selector(lyricSyncMinusTapped) forControlEvents:UIControlEventTouchUpInside];
        [lyBox addSubview:syncMinus];

        self.lyricSyncBadge = [[UILabel alloc] initWithFrame:CGRectMake(leftW - 86, 6, 44, 22)];
        self.lyricSyncBadge.font = [UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightBold];
        self.lyricSyncBadge.textColor = [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:0.90];
        self.lyricSyncBadge.textAlignment = NSTextAlignmentCenter;
        self.lyricSyncBadge.text = @"0.0s";
        [lyBox addSubview:self.lyricSyncBadge];

        UIButton *syncPlus = [UIButton buttonWithType:UIButtonTypeCustom];
        syncPlus.frame = CGRectMake(leftW - 40, 6, 34, 22);
        syncPlus.layer.cornerRadius = 7.0;
        syncPlus.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        [syncPlus setTitle:@"+1s" forState:UIControlStateNormal];
        [syncPlus setTitleColor:[UIColor colorWithWhite:0.85 alpha:1.0] forState:UIControlStateNormal];
        syncPlus.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightBold];
        [syncPlus addTarget:self action:@selector(lyricSyncPlusTapped) forControlEvents:UIControlEventTouchUpInside];
        [lyBox addSubview:syncPlus];

        // Circular Apple-Music Style Transport Row (Prev · Pure White Play Orb · Next)
        CGFloat trMidX = 26 + leftW * 0.5;
        CGFloat trMidY = ch - 52.0;

        UIButton *autoDjBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        autoDjBtn.frame = CGRectMake(26, trMidY - 18, 76, 36);
        autoDjBtn.layer.cornerRadius = 18.0;
        autoDjBtn.backgroundColor = [UIColor colorWithRed:0.42 green:0.25 blue:0.95 alpha:0.22];
        autoDjBtn.layer.borderWidth = 1.0;
        autoDjBtn.layer.borderColor = [UIColor colorWithRed:0.62 green:0.48 blue:1.0 alpha:0.55].CGColor;
        [autoDjBtn setTitle:@"AUTO-DJ" forState:UIControlStateNormal];
        [autoDjBtn setTitleColor:[UIColor colorWithRed:0.82 green:0.74 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
        autoDjBtn.titleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightHeavy];
        [autoDjBtn addTarget:self action:@selector(autoDJTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:autoDjBtn];

        UIButton *cinemaBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        cinemaBtn.frame = CGRectMake(108, trMidY - 18, 68, 36);
        cinemaBtn.layer.cornerRadius = 18.0;
        cinemaBtn.backgroundColor = [UIColor colorWithRed:0.95 green:0.72 blue:0.22 alpha:0.18];
        cinemaBtn.layer.borderWidth = 1.0;
        cinemaBtn.layer.borderColor = [UIColor colorWithRed:1.0 green:0.82 blue:0.38 alpha:0.55].CGColor;
        [cinemaBtn setTitle:@"CINEMA" forState:UIControlStateNormal];
        [cinemaBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.88 blue:0.55 alpha:1.0] forState:UIControlStateNormal];
        cinemaBtn.titleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightHeavy];
        [cinemaBtn addTarget:self action:@selector(openCinemaModeTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:cinemaBtn];

        UIButton *prevBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        prevBtn.frame = CGRectMake(trMidX - 102, trMidY - 24, 48, 48);
        prevBtn.tag = 20;
        prevBtn.layer.cornerRadius = 24.0;
        prevBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
        prevBtn.layer.borderWidth = 0.85;
        prevBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
        [prevBtn setImage:TRDDeckVectorIcon(10, 18.0, [UIColor whiteColor]) forState:UIControlStateNormal];
        [prevBtn addTarget:self action:@selector(transportTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:prevBtn];

        UIButton *mvBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        mvBtn.frame = CGRectMake(trMidX + 114, trMidY - 18, 66, 36);
        mvBtn.layer.cornerRadius = 18.0;
        mvBtn.backgroundColor = [UIColor colorWithRed:0.95 green:0.18 blue:0.24 alpha:0.20];
        mvBtn.layer.borderWidth = 1.0;
        mvBtn.layer.borderColor = [UIColor colorWithRed:1.0 green:0.32 blue:0.36 alpha:0.55].CGColor;
        [mvBtn setTitle:@"▶ MV" forState:UIControlStateNormal];
        [mvBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.65 blue:0.68 alpha:1.0] forState:UIControlStateNormal];
        mvBtn.titleLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightHeavy];
        [mvBtn addTarget:self action:@selector(watchCurrentMVTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:mvBtn];

        self.soundStageBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        self.soundStageBtn.frame = CGRectMake(trMidX + 186, trMidY - 18, 74, 36);
        self.soundStageBtn.layer.cornerRadius = 18.0;
        self.soundStageBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.76 blue:0.95 alpha:0.18];
        self.soundStageBtn.layer.borderWidth = 1.0;
        self.soundStageBtn.layer.borderColor = [UIColor colorWithRed:0.30 green:0.88 blue:1.0 alpha:0.55].CGColor;
        [self.soundStageBtn setTitle:@"PURE" forState:UIControlStateNormal];
        [self.soundStageBtn setTitleColor:[UIColor colorWithRed:0.55 green:0.94 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
        self.soundStageBtn.titleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightHeavy];
        [self.soundStageBtn addTarget:self action:@selector(cycleSoundStageTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:self.soundStageBtn];

        UIButton *playBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        playBtn.frame = CGRectMake(trMidX - 30, trMidY - 30, 60, 60);
        playBtn.tag = 21;
        playBtn.layer.cornerRadius = 30.0;
        playBtn.backgroundColor = [UIColor whiteColor];
        playBtn.layer.shadowColor = [UIColor whiteColor].CGColor;
        playBtn.layer.shadowRadius = 12.0;
        playBtn.layer.shadowOpacity = 0.25;
        playBtn.layer.shadowOffset = CGSizeZero;
        [playBtn setImage:TRDDeckVectorIcon(11, 22.0, [UIColor colorWithRed:0.05 green:0.06 blue:0.09 alpha:1.0]) forState:UIControlStateNormal];
        [playBtn addTarget:self action:@selector(transportTapped:) forControlEvents:UIControlEventTouchUpInside];
        self.playPauseBtn = playBtn;
        [self.card addSubview:playBtn];

        UIButton *nextBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        nextBtn.frame = CGRectMake(trMidX + 54, trMidY - 24, 48, 48);
        nextBtn.tag = 22;
        nextBtn.layer.cornerRadius = 24.0;
        nextBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
        nextBtn.layer.borderWidth = 0.85;
        nextBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
        [nextBtn setImage:TRDDeckVectorIcon(13, 18.0, [UIColor whiteColor]) forState:UIControlStateNormal];
        [nextBtn addTarget:self action:@selector(transportTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:nextBtn];

        // Subtle Vertical Divider
        UIView *vDiv = [[UIView alloc] initWithFrame:CGRectMake(26 + leftW + 18, 72, 0.8, ch - 94)];
        vDiv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
        [self.card addSubview:vDiv];

        // RIGHT PANE: Vector Search Bar + Voice Mic + Clean Track Table / Mood Mix Grid
        CGFloat rx = 26 + leftW + 34;
        CGFloat rw = cw - rx - 24;

        CGFloat micW = 40.0, goW = 76.0, sGap = 8.0;
        self.searchField = [[UITextField alloc] initWithFrame:CGRectMake(rx, 72, rw - micW - goW - sGap * 2, 40)];
        self.searchField.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.075];
        self.searchField.textColor = [UIColor whiteColor];
        self.searchField.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
        self.searchField.layer.cornerRadius = 12.0;
        self.searchField.layer.borderWidth = 0.85;
        self.searchField.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
        UIView *sLeft = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 34, 40)];
        UIImageView *sIc = [[UIImageView alloc] initWithFrame:CGRectMake(11, 12, 16, 16)];
        sIc.image = TRDDeckVectorIcon(6, 16.0, [UIColor colorWithWhite:1.0 alpha:0.55]);
        [sLeft addSubview:sIc];
        self.searchField.leftView = sLeft;
        self.searchField.leftViewMode = UITextFieldViewModeAlways;
        self.searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
        self.searchField.returnKeyType = UIReturnKeySearch;
        self.searchField.keyboardAppearance = UIKeyboardAppearanceDark;
        self.searchField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"Search song or artist..." attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.42]}];
        self.searchField.delegate = self;
        [self.card addSubview:self.searchField];

        self.searchGoBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        self.searchGoBtn.frame = CGRectMake(CGRectGetMaxX(self.searchField.frame) + sGap, 72, goW, 40);
        self.searchGoBtn.layer.cornerRadius = 12.0;
        self.searchGoBtn.layer.borderWidth = 0.9;
        [self.searchGoBtn setTitle:@"PLAY" forState:UIControlStateNormal];
        [self.searchGoBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        self.searchGoBtn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightHeavy];
        [self.searchGoBtn addTarget:self action:@selector(searchGoTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:self.searchGoBtn];

        self.voiceMicBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        self.voiceMicBtn.frame = CGRectMake(CGRectGetMaxX(self.searchGoBtn.frame) + sGap, 72, micW, 40);
        self.voiceMicBtn.layer.cornerRadius = 20.0;
        self.voiceMicBtn.layer.borderWidth = 0.9;
        self.voiceMicBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
        self.voiceMicBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
        [self.voiceMicBtn setImage:TRDDeckVectorIcon(7, 17.0, [UIColor whiteColor]) forState:UIControlStateNormal];
        [self.voiceMicBtn addTarget:self action:@selector(voiceMicTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:self.voiceMicBtn];

        CGFloat listY = 122.0;
        CGFloat rh = ch - listY - 18.0;

        self.tableView = [[UITableView alloc] initWithFrame:CGRectMake(rx, listY, rw, rh) style:UITableViewStylePlain];
        self.tableView.backgroundColor = [UIColor clearColor];
        self.tableView.separatorColor = [UIColor colorWithWhite:1.0 alpha:0.06];
        self.tableView.separatorInset = UIEdgeInsetsMake(0, 52, 0, 10);
        self.tableView.rowHeight = 62.0;
        self.tableView.dataSource = self;
        self.tableView.delegate = self;
        self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
        [self.card addSubview:self.tableView];

        self.emptyHint = [[UILabel alloc] initWithFrame:self.tableView.frame];
        self.emptyHint.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightMedium];
        self.emptyHint.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
        self.emptyHint.textAlignment = NSTextAlignmentCenter;
        self.emptyHint.numberOfLines = 3;
        self.emptyHint.hidden = YES;
        [self.card addSubview:self.emptyHint];

        self.moodGrid = [[UIScrollView alloc] initWithFrame:self.tableView.frame];
        self.moodGrid.hidden = YES;
        [self buildMoodGridWithWidth:rw];
        [self.card addSubview:self.moodGrid];
    }
    return self;
}

- (void)buildMoodGridWithWidth:(CGFloat)rw {
    CGFloat gap = 12.0;
    CGFloat bw = (rw - gap) * 0.5;
    CGFloat bh = 98.0;
    for (NSInteger i = 0; i < (NSInteger)self.moodPresets.count; i++) {
        NSDictionary *m = self.moodPresets[i];
        NSInteger col = i % 2, row = i / 2;
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(col * (bw + gap), row * (bh + gap), bw, bh);
        btn.tag = i;
        btn.layer.cornerRadius = 15.0;
        btn.layer.borderWidth = 0.85;
        NSArray *c = m[@"c"];
        UIColor *accent = [UIColor colorWithRed:[c[0] doubleValue] green:[c[1] doubleValue] blue:[c[2] doubleValue] alpha:1.0];
        btn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
        btn.layer.borderColor = [accent colorWithAlphaComponent:0.42].CGColor;
        btn.clipsToBounds = YES;
        [btn addTarget:self action:@selector(moodTapped:) forControlEvents:UIControlEventTouchUpInside];

        // Luxury Left Accent Bar
        UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 14, 4.0, bh - 28)];
        bar.backgroundColor = accent;
        bar.layer.cornerRadius = 2.0;
        bar.userInteractionEnabled = NO;
        [btn addSubview:bar];

        UILabel *tg = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, bw - 30, 14)];
        tg.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
        tg.textColor = accent;
        tg.attributedText = [[NSAttributedString alloc] initWithString:(m[@"tag"] ?: @"MIX") attributes:@{NSKernAttributeName: @(1.6)}];
        tg.userInteractionEnabled = NO;
        [btn addSubview:tg];

        UILabel *nm = [[UILabel alloc] initWithFrame:CGRectMake(16, 30, bw - 30, 24)];
        nm.font = [UIFont systemFontOfSize:16.5 weight:UIFontWeightHeavy];
        nm.textColor = [UIColor whiteColor];
        nm.text = m[@"name"];
        nm.userInteractionEnabled = NO;
        [btn addSubview:nm];

        UILabel *sb = [[UILabel alloc] initWithFrame:CGRectMake(16, 56, bw - 30, 32)];
        sb.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
        sb.textColor = [UIColor colorWithWhite:1.0 alpha:0.65];
        sb.numberOfLines = 2;
        sb.text = m[@"sub"];
        sb.userInteractionEnabled = NO;
        [btn addSubview:sb];

        [self.moodGrid addSubview:btn];
    }
    NSInteger rows = (self.moodPresets.count + 1) / 2;
    self.moodGrid.contentSize = CGSizeMake(rw, rows * (bh + gap));
}

- (void)reloadAllData {
    NSDictionary *qDict = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/last-queue.plist"];
    self.queueTracks = [qDict[@"tracks"] isKindOfClass:[NSArray class]] ? qDict[@"tracks"] : @[];
    self.queueIndex = [qDict[@"index"] isKindOfClass:[NSNumber class]] ? [qDict[@"index"] integerValue] : 0;
    if (self.queueIndex >= 0 && self.queueIndex < (NSInteger)self.queueTracks.count) {
        NSDictionary *cur = self.queueTracks[self.queueIndex];
        if ([cur isKindOfClass:[NSDictionary class]]) {
            self.currentVid = cur[@"videoId"] ?: @"";
            self.currentThumb = cur[@"thumbnail"] ?: @"";
        }
    }
    self.favTracks = TRDLoadTrackStore(kTRDFavoritesPath);
    self.offlineTracks = TRDLoadTrackStore(@"/var/mobile/Documents/LegacyMusic/library.plist");
    self.recentTracks = TRDLoadTrackStore(kTRDRecentTracksPath);
    [self refreshTabStyling];
    [self refreshFavoriteButton];
    [self.tableView reloadData];
}

- (void)refreshTabStyling {
    UIColor *g = self.glowColor ?: [UIColor colorWithRed:0.18 green:0.86 blue:1.0 alpha:1.0];
    NSInteger tabIcons[5] = {1, 3, 14, 4, 5};
    for (UIButton *tb in self.tabButtons) {
        BOOL active = (tb.tag == self.selectedTab);
        if (tb.tag == 1) {
            [tb setTitle:(self.favTracks.count > 0 ? [NSString stringWithFormat:@"FAVORITES (%lu)", (unsigned long)self.favTracks.count] : @"FAVORITES") forState:UIControlStateNormal];
        }
        UIColor *icCol = active ? (tb.tag == 1 ? [UIColor colorWithRed:1.0 green:0.32 blue:0.46 alpha:1.0] : g) : [UIColor colorWithWhite:1.0 alpha:0.50];
        [tb setImage:TRDDeckVectorIcon(tabIcons[tb.tag], 14.0, icCol) forState:UIControlStateNormal];
        tb.backgroundColor = active ? [UIColor colorWithWhite:1.0 alpha:0.08] : [UIColor clearColor];
        [tb setTitleColor:(active ? [UIColor whiteColor] : [UIColor colorWithWhite:1.0 alpha:0.54]) forState:UIControlStateNormal];
        if (active && self.tabUnderline) {
            UIColor *barCol = (tb.tag == 1) ? [UIColor colorWithRed:1.0 green:0.32 blue:0.46 alpha:1.0] : g;
            [UIView animateWithDuration:0.22 animations:^{
                self.tabUnderline.frame = CGRectMake(tb.frame.origin.x + 12, 56, tb.frame.size.width - 24, 2.5);
                self.tabUnderline.backgroundColor = barCol;
            }];
        }
    }
    BOOL isMood = (self.selectedTab == 4);
    self.moodGrid.hidden = !isMood;
    self.tableView.hidden = isMood;
    self.clearRecentBtn.hidden = (self.selectedTab != 3);
    self.shuffleTabBtn.hidden = (self.selectedTab != 1 && self.selectedTab != 2);
    if (!isMood) {
        NSArray *list = [self activeTrackList];
        self.emptyHint.hidden = (list.count > 0);
        if (self.selectedTab == 0) self.emptyHint.text = @"ยังไม่มีคิวเพลงในขณะนี้\nพิมพ์ค้นหาด้านบนหรือเลือกแท็บ MOOD MIX ได้เลยครับ";
        else if (self.selectedTab == 1) self.emptyHint.text = @"ยังไม่มีเพลงโปรด\nแตะปุ่มหัวใจด้านซ้ายหรือท้ายเพลงเพื่อเก็บเพลงที่ชอบได้เลยครับ";
        else self.emptyHint.text = @"ยังไม่มีประวัติเพลงที่เพิ่งฟัง\nเมื่อเริ่มเล่นเพลง ระบบจะบันทึกให้อัตโนมัติครับ";
    } else {
        self.emptyHint.hidden = YES;
    }
}

- (void)refreshFavoriteButton {
    BOOL fav = TRDIsTrackFavorited(self.currentTitle);
    UIColor *ruby = [UIColor colorWithRed:1.0 green:0.28 blue:0.44 alpha:1.0];
    [self.favBtn setImage:TRDDeckVectorIcon(fav ? 3 : 2, 18.0, fav ? ruby : [UIColor colorWithWhite:1.0 alpha:0.75]) forState:UIControlStateNormal];
    self.favBtn.backgroundColor = fav ? [ruby colorWithAlphaComponent:0.22] : [UIColor colorWithWhite:1.0 alpha:0.07];
    self.favBtn.layer.borderColor = (fav ? [ruby colorWithAlphaComponent:0.75] : [UIColor colorWithWhite:1.0 alpha:0.16]).CGColor;
}

- (void)applyGlow:(UIColor *)glow {
    self.glowColor = glow ?: [UIColor colorWithRed:0.18 green:0.86 blue:1.0 alpha:1.0];
    self.leftArtShadow.layer.shadowColor = self.glowColor.CGColor;
    self.cardGlow.colors = @[
        (id)[self.glowColor colorWithAlphaComponent:0.22].CGColor,
        (id)[self.glowColor colorWithAlphaComponent:0.05].CGColor,
        (id)[UIColor clearColor].CGColor
    ];
    if (self.searchGoBtn) {
        self.searchGoBtn.backgroundColor = [self.glowColor colorWithAlphaComponent:0.24];
        self.searchGoBtn.layer.borderColor = [self.glowColor colorWithAlphaComponent:0.75].CGColor;
    }
    [self refreshTabStyling];
}

- (void)presentInView:(UIView *)hostView glowColor:(UIColor *)glow title:(NSString *)title artist:(NSString *)artist artwork:(UIImage *)art duration:(double)dur playing:(BOOL)playing {
    [self presentInView:hostView initialTab:0 glowColor:glow title:title artist:artist artwork:art duration:dur playing:playing];
}

- (void)presentInView:(UIView *)hostView initialTab:(NSInteger)tab glowColor:(UIColor *)glow title:(NSString *)title artist:(NSString *)artist artwork:(UIImage *)art duration:(double)dur playing:(BOOL)playing {
    self.selectedTab = (tab >= 0 && tab <= 3) ? tab : 0;
    [self updateNowPlayingTitle:title artist:artist artwork:art glow:glow duration:dur playing:playing];
    [self reloadAllData];
    self.alpha = 0.0;
    self.card.transform = CGAffineTransformMakeTranslation(0, 42.0);
    self.layer.zPosition = 99995.0;
    [hostView addSubview:self];
    [hostView bringSubviewToFront:self];
    [UIView animateWithDuration:0.30 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0.35 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        self.alpha = 1.0;
        self.card.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)updateNowPlayingTitle:(NSString *)title artist:(NSString *)artist artwork:(UIImage *)art glow:(UIColor *)glow duration:(double)dur playing:(BOOL)playing {
    self.currentTitle = title ?: @"Choose your music";
    self.currentArtist = artist ?: @"audioNINJA";
    self.currentDuration = dur;
    self.isPlaying = playing;
    self.leftTitle.text = self.currentTitle;
    self.leftArtist.text = self.currentArtist;
    if (art) {
        self.leftArt.image = art;
        self.backdropArtView.image = TRDMakeSoftBackdropImage(art);
    }
    UIColor *darkInk = [UIColor colorWithRed:0.05 green:0.06 blue:0.09 alpha:1.0];
    [self.playPauseBtn setImage:TRDDeckVectorIcon(playing ? 12 : 11, 22.0, darkInk) forState:UIControlStateNormal];
    [self applyGlow:glow];
    [self refreshFavoriteButton];
}

- (void)updateLyricsLines:(NSArray<NSDictionary *> *)lines atTime:(double)elapsed {
    if (!lines.count) {
        self.lyricPrev.text = @"";
        self.lyricCur.text = @"Playing via audioNINJA";
        self.lyricNext.text = @"";
        if (self.cinemaOverlay && !self.cinemaOverlay.hidden) {
            self.cinemaLyricPrev.text = @"";
            self.cinemaLyricCur.text = self.leftTitle.text ?: @"PRIUS AUDIO CINEMA";
            self.cinemaLyricNext.text = self.leftArtist.text ?: @"";
        }
        return;
    }
    double t = MAX(0.0, elapsed + self.lyricSyncOffset);
    NSInteger activeIdx = -1;
    for (NSInteger i = 0; i < (NSInteger)lines.count; i++) {
        if ([lines[i][@"t"] doubleValue] <= t) activeIdx = i;
        else break;
    }
    if (activeIdx < 0) activeIdx = 0;
    self.lyricPrev.text = (activeIdx > 0) ? (lines[activeIdx - 1][@"text"] ?: @"") : @"";
    self.lyricCur.text = lines[activeIdx][@"text"] ?: @"";
    self.lyricNext.text = (activeIdx + 1 < (NSInteger)lines.count) ? (lines[activeIdx + 1][@"text"] ?: @"") : @"";
    if (self.cinemaOverlay && !self.cinemaOverlay.hidden) {
        self.cinemaLyricPrev.text = self.lyricPrev.text;
        self.cinemaLyricCur.text = self.lyricCur.text;
        self.cinemaLyricNext.text = self.lyricNext.text;
    }
}

- (void)tabTapped:(UIButton *)sender {
    self.selectedTab = sender.tag;
    [self reloadAllData];
}

- (void)favTapped {
    BOOL nowFav = TRDToggleFavoriteTrack(self.currentTitle, self.currentArtist, self.currentVid, self.currentThumb, self.currentDuration);
    [self reloadAllData];
    if ([self.delegate respondsToSelector:@selector(musicDeckDidToggleFavorite:title:)]) {
        [self.delegate musicDeckDidToggleFavorite:nowFav title:self.currentTitle];
    }
}

- (void)transportTapped:(UIButton *)sender {
    if ([self.delegate respondsToSelector:@selector(musicDeckTransportCommand:)]) {
        [self.delegate musicDeckTransportCommand:sender.tag];
    }
}

- (void)moodTapped:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= (NSInteger)self.moodPresets.count) return;
    NSDictionary *m = self.moodPresets[idx];
    if ([self.delegate respondsToSelector:@selector(musicDeckPlayQuery:displayTitle:)]) {
        [self.delegate musicDeckPlayQuery:m[@"q"] displayTitle:m[@"name"]];
    }
    [self dismiss];
}

- (void)searchGoTapped {
    NSString *q = [self.searchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self.searchField resignFirstResponder];
    if (!q.length) return;
    if ([self.delegate respondsToSelector:@selector(musicDeckPlayQuery:displayTitle:)]) {
        [self.delegate musicDeckPlayQuery:q displayTitle:q];
    }
    [self dismiss];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self searchGoTapped];
    return YES;
}

- (void)voiceMicTapped {
    [self.searchField resignFirstResponder];
    id<TRDMusicDeckDelegate> del = self.delegate;
    [self dismiss];
    if ([del respondsToSelector:@selector(musicDeckDidTapVoiceMic)]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.24 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [del musicDeckDidTapVoiceMic];
        });
    }
    if (self.cinemaOverlay && !self.cinemaOverlay.hidden) {
        BOOL hasLy = (self.lyricCur.text.length > 0 && ![self.lyricCur.text isEqualToString:@"Playing via audioNINJA"]);
        self.cinemaLyricPrev.text = hasLy ? (self.lyricPrev.text ?: @"") : @"";
        self.cinemaLyricCur.text = hasLy ? (self.lyricCur.text ?: @"") : (self.leftTitle.text ?: @"PRIUS AUDIO CINEMA");
        self.cinemaLyricNext.text = hasLy ? (self.lyricNext.text ?: @"") : (self.leftArtist.text ?: @"");
    }
}

- (void)refreshRepeatOneButton {
    BOOL on = [[NSUserDefaults standardUserDefaults] boolForKey:@"TRD_REPEAT_ONE"];
    self.repeatOneBtn.backgroundColor = on ? [UIColor colorWithRed:0.12 green:0.78 blue:0.96 alpha:0.28] : [UIColor colorWithWhite:1.0 alpha:0.08];
    self.repeatOneBtn.layer.borderColor = (on ? [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:0.75] : [UIColor colorWithWhite:1.0 alpha:0.14]).CGColor;
    [self.repeatOneBtn setTitleColor:(on ? [UIColor colorWithRed:0.55 green:0.96 blue:1.0 alpha:1.0] : [UIColor colorWithWhite:0.72 alpha:1.0]) forState:UIControlStateNormal];
}

- (void)toggleRepeatOneTapped {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    BOOL next = ![ud boolForKey:@"TRD_REPEAT_ONE"];
    [ud setBool:next forKey:@"TRD_REPEAT_ONE"];
    [ud synchronize];
    [self refreshRepeatOneButton];
}

- (void)lyricSyncMinusTapped {
    self.lyricSyncOffset -= 1.0;
    self.lyricSyncBadge.text = [NSString stringWithFormat:@"%+.0fs", self.lyricSyncOffset];
}

- (void)lyricSyncPlusTapped {
    self.lyricSyncOffset += 1.0;
    self.lyricSyncBadge.text = [NSString stringWithFormat:@"%+.0fs", self.lyricSyncOffset];
}

- (void)cycleSoundStageTapped:(id)sender {
    NSArray *labels = @[@"PURE", @"LOUNGE", @"CLUB", @"LIVE"];
    NSArray *presets = @[@"Flat", @"Jazz", @"Dance", @"Rock"];
    self.soundStageIdx = (self.soundStageIdx + 1) % 4;
    NSString *lbl = labels[self.soundStageIdx];
    NSString *pre = presets[self.soundStageIdx];
    [self.soundStageBtn setTitle:lbl forState:UIControlStateNormal];
    NSMutableDictionary *src = [[NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/sound-source.plist"] mutableCopy] ?: [NSMutableDictionary dictionary];
    src[@"preset"] = pre;
    [src writeToFile:@"/var/mobile/codex-car/sound-source.plist" atomically:YES];
    notify_post("com.codex.trd.eqe.apply");
}

- (void)autoDJTapped:(id)sender {
    NSInteger hr = [[NSCalendar currentCalendar] component:NSCalendarUnitHour fromDate:[NSDate date]];
    NSString *q = @"เพลงป๊อปไทย ฮิต ขับรถ";
    NSString *disp = @"AUTO-DJ • Afternoon Drive";
    if (hr >= 5 && hr < 12) { q = @"เพลงไทยฟังสบาย ตอนเช้า สดใส"; disp = @"AUTO-DJ • Morning Fresh"; }
    else if (hr >= 18 && hr < 22) { q = @"เพลงไทย ฟังสบาย ชิลๆ"; disp = @"AUTO-DJ • Sunset Chill"; }
    else if (hr >= 22 || hr < 5) { q = @"เพลงขับรถกลางคืน ฟังสบาย"; disp = @"AUTO-DJ • Night Drive"; }
    if ([self.delegate respondsToSelector:@selector(musicDeckPlayQuery:displayTitle:)]) {
        [self.delegate musicDeckPlayQuery:q displayTitle:disp];
    }
    [self dismiss];
}

- (void)closeCinemaModeTapped:(id)sender {
    [UIView animateWithDuration:0.20 animations:^{ self.cinemaOverlay.alpha = 0.0; } completion:^(BOOL f){
        [self.cinemaOverlay removeFromSuperview];
        self.cinemaOverlay = nil;
    }];
}

- (void)openCinemaModeTapped:(id)sender {
    if (self.cinemaOverlay) return;
    UIView *ov = [[UIView alloc] initWithFrame:self.bounds];
    ov.backgroundColor = [UIColor colorWithRed:0.03 green:0.04 blue:0.07 alpha:0.98];
    ov.alpha = 0.0;
    [ov addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(closeCinemaModeTapped:)]];

    self.cinemaBackdrop = [[UIImageView alloc] initWithFrame:ov.bounds];
    self.cinemaBackdrop.contentMode = UIViewContentModeScaleAspectFill;
    self.cinemaBackdrop.image = self.leftArt.image;
    self.cinemaBackdrop.alpha = 0.26;
    [ov addSubview:self.cinemaBackdrop];

    CGFloat W = ov.bounds.size.width, H = ov.bounds.size.height;
    UIView *vinylWrap = [[UIView alloc] initWithFrame:CGRectMake(64, (H - 240)*0.5, 240, 240)];
    vinylWrap.layer.cornerRadius = 120.0;
    vinylWrap.layer.borderWidth = 3.0;
    vinylWrap.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    vinylWrap.clipsToBounds = YES;
    [ov addSubview:vinylWrap];

    self.cinemaVinyl = [[UIImageView alloc] initWithFrame:vinylWrap.bounds];
    self.cinemaVinyl.contentMode = UIViewContentModeScaleAspectFill;
    self.cinemaVinyl.image = self.leftArt.image;
    [vinylWrap addSubview:self.cinemaVinyl];

    UIView *spindle = [[UIView alloc] initWithFrame:CGRectMake(106, 106, 28, 28)];
    spindle.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.09 alpha:0.95];
    spindle.layer.cornerRadius = 14.0;
    spindle.layer.borderWidth = 2.0;
    spindle.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
    [vinylWrap addSubview:spindle];

    CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    spin.toValue = @(M_PI * 2.0);
    spin.duration = 14.0;
    spin.repeatCount = HUGE_VALF;
    [vinylWrap.layer addAnimation:spin forKey:@"trdVinylSpin"];

    CGFloat lx = 340, lw = W - lx - 48;
    self.cinemaTitleLbl = [[UILabel alloc] initWithFrame:CGRectMake(lx, 56, lw, 30)];
    self.cinemaTitleLbl.font = [UIFont systemFontOfSize:22.0 weight:UIFontWeightHeavy];
    self.cinemaTitleLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
    self.cinemaTitleLbl.text = self.leftTitle.text ?: @"";
    [ov addSubview:self.cinemaTitleLbl];

    self.cinemaArtistLbl = [[UILabel alloc] initWithFrame:CGRectMake(lx, 88, lw, 22)];
    self.cinemaArtistLbl.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    self.cinemaArtistLbl.textColor = self.glowColor ?: [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:1.0];
    self.cinemaArtistLbl.text = [NSString stringWithFormat:@"%@  •  แตะหน้าจอเพื่อกลับ", self.leftArtist.text ?: @"audioNINJA"];
    [ov addSubview:self.cinemaArtistLbl];

    self.cinemaLyricPrev = [[UILabel alloc] initWithFrame:CGRectMake(lx, H*0.5 - 118, lw, 56)];
    self.cinemaLyricPrev.font = [UIFont systemFontOfSize:22.0 weight:UIFontWeightSemibold];
    self.cinemaLyricPrev.textColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    self.cinemaLyricPrev.numberOfLines = 2;
    [ov addSubview:self.cinemaLyricPrev];

    self.cinemaLyricCur = [[UILabel alloc] initWithFrame:CGRectMake(lx, H*0.5 - 52, lw, 120)];
    self.cinemaLyricCur.font = [UIFont systemFontOfSize:36.0 weight:UIFontWeightHeavy];
    self.cinemaLyricCur.textColor = [UIColor whiteColor];
    self.cinemaLyricCur.numberOfLines = 3;
    self.cinemaLyricCur.adjustsFontSizeToFitWidth = YES;
    self.cinemaLyricCur.minimumScaleFactor = 0.65;
    self.cinemaLyricCur.text = self.lyricCur.text.length ? self.lyricCur.text : (self.leftTitle.text ?: @"");
    [ov addSubview:self.cinemaLyricCur];

    self.cinemaLyricNext = [[UILabel alloc] initWithFrame:CGRectMake(lx, H*0.5 + 78, lw, 56)];
    self.cinemaLyricNext.font = [UIFont systemFontOfSize:22.0 weight:UIFontWeightSemibold];
    self.cinemaLyricNext.textColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    self.cinemaLyricNext.numberOfLines = 2;
    [ov addSubview:self.cinemaLyricNext];

    self.cinemaOverlay = ov;
    [self addSubview:ov];
    [UIView animateWithDuration:0.22 animations:^{ ov.alpha = 1.0; }];
}

- (void)shuffleActiveTabTapped:(id)sender {
    NSArray *list = (self.selectedTab == 1) ? self.favTracks : ((self.selectedTab == 2) ? self.offlineTracks : nil);
    if (!list.count) return;
    NSInteger rnd = (NSInteger)arc4random_uniform((uint32_t)list.count);
    NSDictionary *tr = list[rnd];
    NSString *title = [tr[@"title"] isKindOfClass:[NSString class]] ? tr[@"title"] : @"";
    if (self.selectedTab == 1) {
        if ([self.delegate respondsToSelector:@selector(musicDeckPlayFavoriteQueueAtIndex:items:displayTitle:)]) {
            [self.delegate musicDeckPlayFavoriteQueueAtIndex:rnd items:@[title] displayTitle:title];
        }
    } else if (self.selectedTab == 2) {
        if ([self.delegate respondsToSelector:@selector(musicDeckPlayOfflineAtIndex:title:)]) {
            [self.delegate musicDeckPlayOfflineAtIndex:rnd title:title];
        }
    }
    [self dismiss];
}

- (void)rowDownloadTapped:(UIButton *)sender {
    NSInteger row = [sender.accessibilityValue integerValue];
    NSArray *list = [self activeTrackList];
    if (row < 0 || row >= (NSInteger)list.count) return;
    NSDictionary *tr = list[row];
    NSString *vid = [tr[@"videoId"] isKindOfClass:[NSString class]] ? tr[@"videoId"] : @"";
    if (self.selectedTab == 2) {
        // Delete offline track file + remove from library.plist
        NSFileManager *fm = [NSFileManager defaultManager];
        if (vid.length > 0) {
            [fm removeItemAtPath:[NSString stringWithFormat:@"/var/mobile/Documents/LegacyMusic/audio/%@.aac", vid] error:nil];
            [fm removeItemAtPath:[NSString stringWithFormat:@"/var/mobile/Documents/LegacyMusic/audio/%@.mp4", vid] error:nil];
        }
        NSString *libPath = @"/var/mobile/Documents/LegacyMusic/library.plist";
        NSMutableArray *lib = [[NSArray arrayWithContentsOfFile:libPath] mutableCopy];
        if (lib && row < (NSInteger)lib.count) {
            [lib removeObjectAtIndex:row];
            [lib writeToFile:libPath atomically:YES];
        }
        self.offlineTracks = TRDLoadTrackStore(libPath);
        [self.tableView reloadData];
        return;
    }
    NSString *tt = [tr[@"title"] isKindOfClass:[NSString class]] ? tr[@"title"] : @"";
    NSString *ar = [tr[@"artist"] isKindOfClass:[NSString class]] ? tr[@"artist"] : @"";
    if (vid.length != 11) return;
    [sender setTitle:@"⏳" forState:UIControlStateNormal];
    NSCharacterSet *cs = [NSCharacterSet URLQueryAllowedCharacterSet];
    NSString *uStr = [NSString stringWithFormat:@"http://127.0.0.1/api/offline_dl?vid=%@&title=%@&artist=%@",
                      [vid stringByAddingPercentEncodingWithAllowedCharacters:cs] ?: @"",
                      [tt stringByAddingPercentEncodingWithAllowedCharacters:cs] ?: @"",
                      [ar stringByAddingPercentEncodingWithAllowedCharacters:cs] ?: @""];
    NSURL *u = [NSURL URLWithString:uStr];
    if (!u) return;
    [[[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [sender setTitle:(!e ? @"✅" : @"⬇️") forState:UIControlStateNormal];
        });
    }] resume];
}

- (void)clearRecentTapped:(id)sender {
    self.recentTracks = @[];
    TRDSaveTrackStore(kTRDRecentTracksPath, @[]);
    [self.tableView reloadData];
}

- (void)watchCurrentMVTapped:(id)sender {
    NSString *vid = nil;
    if (self.queueIndex >= 0 && self.queueIndex < (NSInteger)self.queueTracks.count) {
        vid = self.queueTracks[self.queueIndex][@"videoId"];
    }
    if (!vid.length) {
        NSDictionary *q = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/codex-car/music-queue.plist"];
        vid = q[@"currentVideoId"];
    }
    notify_post("com.codex.trd.music.pause");
    notify_post("com.codex.trd.radio.stop");
    [self dismiss];
    if (vid.length) {
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"ytnine://watch?v=%@", vid]];
        if (![[UIApplication sharedApplication] canOpenURL:u]) {
            u = [NSURL URLWithString:[NSString stringWithFormat:@"youtube://watch?v=%@", vid]];
        }
        if (u) [[UIApplication sharedApplication] openURL:u];
    } else {
        notify_post("com.codex.trd.launch.ytnine");
    }
}

- (void)dismiss {
    [self.searchField resignFirstResponder];
    [UIView animateWithDuration:0.22 animations:^{
        self.alpha = 0.0;
        self.card.transform = CGAffineTransformMakeTranslation(0, 32.0);
    } completion:^(BOOL fin) {
        [self removeFromSuperview];
        if ([self.delegate respondsToSelector:@selector(musicDeckDidDismiss)]) {
            [self.delegate musicDeckDidDismiss];
        }
    }];
}

- (NSArray<NSDictionary *> *)activeTrackList {
    if (self.selectedTab == 0) return self.queueTracks;
    if (self.selectedTab == 1) return self.favTracks;
    if (self.selectedTab == 2) return self.offlineTracks;
    if (self.selectedTab == 3) return self.recentTracks;
    return @[];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self activeTrackList].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cid = @"TRDDeckCellV2";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
        cell.backgroundColor = [UIColor clearColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        UIView *hl = [[UIView alloc] initWithFrame:CGRectMake(2, 3, tableView.bounds.size.width - 4, 56)];
        hl.tag = 99100;
        hl.layer.cornerRadius = 12.0;
        hl.layer.borderWidth = 0.85;
        [cell.contentView addSubview:hl];

        UIView *accentBar = [[UIView alloc] initWithFrame:CGRectMake(3, 13, 3.0, 36.0)];
        accentBar.tag = 99108;
        accentBar.layer.cornerRadius = 1.5;
        accentBar.hidden = YES;
        [cell.contentView addSubview:accentBar];

        UILabel *num = [[UILabel alloc] initWithFrame:CGRectMake(6, 19, 22, 24)];
        num.tag = 99101;
        num.font = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightBold];
        num.textAlignment = NSTextAlignmentCenter;
        [cell.contentView addSubview:num];

        UIImageView *eqIv = [[UIImageView alloc] initWithFrame:CGRectMake(10, 24, 14, 14)];
        eqIv.tag = 99107;
        eqIv.hidden = YES;
        [cell.contentView addSubview:eqIv];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake(32, 13, 36, 36)];
        iv.tag = 99102;
        iv.contentMode = UIViewContentModeScaleAspectFill;
        iv.clipsToBounds = YES;
        iv.layer.cornerRadius = 8.0;
        iv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        [cell.contentView addSubview:iv];

        UILabel *tt = [[UILabel alloc] initWithFrame:CGRectMake(76, 10, tableView.bounds.size.width - 186, 22)];
        tt.tag = 99103;
        tt.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightBold];
        [cell.contentView addSubview:tt];

        UILabel *ar = [[UILabel alloc] initWithFrame:CGRectMake(76, 34, tableView.bounds.size.width - 186, 18)];
        ar.tag = 99104;
        ar.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium];
        ar.textColor = [UIColor colorWithWhite:1.0 alpha:0.56];
        [cell.contentView addSubview:ar];

        UILabel *du = [[UILabel alloc] initWithFrame:CGRectMake(tableView.bounds.size.width - 108, 20, 38, 22)];
        du.tag = 99105;
        du.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightSemibold];
        du.textColor = [UIColor colorWithWhite:1.0 alpha:0.52];
        du.textAlignment = NSTextAlignmentRight;
        [cell.contentView addSubview:du];

        UIButton *rowDl = [UIButton buttonWithType:UIButtonTypeCustom];
        rowDl.tag = 99109;
        rowDl.frame = CGRectMake(tableView.bounds.size.width - 68, 16, 28, 28);
        rowDl.layer.cornerRadius = 14.0;
        rowDl.backgroundColor = [UIColor colorWithRed:0.10 green:0.68 blue:0.95 alpha:0.16];
        rowDl.titleLabel.font = [UIFont systemFontOfSize:12.0];
        [rowDl setTitle:@"⬇️" forState:UIControlStateNormal];
        [rowDl addTarget:self action:@selector(rowDownloadTapped:) forControlEvents:UIControlEventTouchUpInside];
        [cell.contentView addSubview:rowDl];

        UIButton *rowFav = [UIButton buttonWithType:UIButtonTypeCustom];
        rowFav.tag = 99106;
        rowFav.frame = CGRectMake(tableView.bounds.size.width - 36, 15, 32, 32);
        rowFav.layer.cornerRadius = 16.0;
        [rowFav addTarget:self action:@selector(rowFavTapped:) forControlEvents:UIControlEventTouchUpInside];
        [cell.contentView addSubview:rowFav];
    }

    NSArray *list = [self activeTrackList];
    NSDictionary *tr = (indexPath.row < (NSInteger)list.count) ? list[indexPath.row] : @{};
    NSString *title = [tr[@"title"] isKindOfClass:[NSString class]] ? tr[@"title"] : @"Unknown";
    NSString *artist = [tr[@"artist"] isKindOfClass:[NSString class]] ? tr[@"artist"] : @"";
    double dur = [tr[@"duration"] isKindOfClass:[NSNumber class]] ? [tr[@"duration"] doubleValue] : 0;
    BOOL isCurrent = (self.selectedTab == 0 && indexPath.row == self.queueIndex) || ([title isEqualToString:self.currentTitle]);
    BOOL isFavRow = TRDIsTrackFavorited(title);

    UIView *hl = [cell.contentView viewWithTag:99100];
    UIView *accentBar = [cell.contentView viewWithTag:99108];
    UILabel *num = (UILabel *)[cell.contentView viewWithTag:99101];
    UIImageView *eqIv = (UIImageView *)[cell.contentView viewWithTag:99107];
    UIImageView *iv = (UIImageView *)[cell.contentView viewWithTag:99102];
    UILabel *tt = (UILabel *)[cell.contentView viewWithTag:99103];
    UILabel *ar = (UILabel *)[cell.contentView viewWithTag:99104];
    UILabel *du = (UILabel *)[cell.contentView viewWithTag:99105];
    UIButton *rowFav = (UIButton *)[cell.contentView viewWithTag:99106];

    UIColor *g = self.glowColor ?: [UIColor colorWithRed:0.18 green:0.86 blue:1.0 alpha:1.0];
    UIColor *ruby = [UIColor colorWithRed:1.0 green:0.28 blue:0.44 alpha:1.0];
    hl.backgroundColor = isCurrent ? [g colorWithAlphaComponent:0.16] : [UIColor clearColor];
    hl.layer.borderColor = (isCurrent ? [g colorWithAlphaComponent:0.55] : [UIColor clearColor]).CGColor;
    accentBar.hidden = !isCurrent;
    accentBar.backgroundColor = g;
    num.hidden = isCurrent;
    num.text = [NSString stringWithFormat:@"%02ld", (long)(indexPath.row + 1)];
    num.textColor = [UIColor colorWithWhite:1.0 alpha:0.42];
    eqIv.hidden = !isCurrent;
    if (isCurrent) eqIv.image = TRDDeckVectorIcon(14, 16.0, g);

    tt.text = title;
    tt.textColor = isCurrent ? g : [UIColor whiteColor];
    ar.text = artist.length ? artist : @"audioNINJA";
    du.text = TRDDeckFormatDuration(dur);

    rowFav.accessibilityValue = [NSString stringWithFormat:@"%ld", (long)indexPath.row];
    [rowFav setImage:TRDDeckVectorIcon(isFavRow ? 3 : 2, 16.0, isFavRow ? ruby : [UIColor colorWithWhite:1.0 alpha:0.42]) forState:UIControlStateNormal];
    rowFav.backgroundColor = isFavRow ? [ruby colorWithAlphaComponent:0.18] : [UIColor clearColor];

    UIButton *rowDl = (UIButton *)[cell.contentView viewWithTag:99109];
    if (rowDl) {
        NSString *rVid = [tr[@"videoId"] isKindOfClass:[NSString class]] ? tr[@"videoId"] : @"";
        BOOL isOffTab = (self.selectedTab == 2);
        BOOL showDl = isOffTab || (rVid.length == 11);
        rowDl.hidden = !showDl;
        rowDl.accessibilityValue = [NSString stringWithFormat:@"%ld", (long)indexPath.row];
        if (isOffTab) {
            rowDl.backgroundColor = [UIColor colorWithRed:0.95 green:0.20 blue:0.28 alpha:0.20];
            [rowDl setTitle:@"🗑️" forState:UIControlStateNormal];
        } else if (showDl) {
            rowDl.backgroundColor = [UIColor colorWithRed:0.10 green:0.68 blue:0.95 alpha:0.16];
            NSFileManager *fm = [NSFileManager defaultManager];
            BOOL hasOff = [fm fileExistsAtPath:[NSString stringWithFormat:@"/var/mobile/Documents/LegacyMusic/audio/%@.aac", rVid]] ||
                          [fm fileExistsAtPath:[NSString stringWithFormat:@"/var/mobile/Documents/LegacyMusic/audio/%@.mp4", rVid]];
            [rowDl setTitle:(hasOff ? @"✅" : @"⬇️") forState:UIControlStateNormal];
        }
    }

    NSString *thumbURL = [tr[@"thumbnail"] isKindOfClass:[NSString class]] ? tr[@"thumbnail"] : @"";
    NSString *vid = [tr[@"videoId"] isKindOfClass:[NSString class]] ? tr[@"videoId"] : @"";
    if (!thumbURL.length && vid.length == 11) {
        thumbURL = [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/mqdefault.jpg", vid];
    }
    iv.image = nil;
    if (thumbURL.length) {
        UIImage *cached = [self.thumbCache objectForKey:thumbURL];
        if (cached) {
            iv.image = cached;
        } else {
            NSURL *u = [NSURL URLWithString:thumbURL];
            if (u) {
                __weak typeof(self) ws = self;
                NSIndexPath *targetIP = indexPath;
                NSString *key = [thumbURL copy];
                [[[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                    if (e || !d.length) return;
                    UIImage *img = [UIImage imageWithData:d];
                    if (!img) return;
                    [ws.thumbCache setObject:img forKey:key];
                    dispatch_async(dispatch_get_main_queue(), ^{
                        UITableViewCell *vis = [ws.tableView cellForRowAtIndexPath:targetIP];
                        UIImageView *visIv = (UIImageView *)[vis.contentView viewWithTag:99102];
                        if (visIv) visIv.image = img;
                    });
                }] resume];
            }
        }
    }
    return cell;
}

- (void)rowFavTapped:(UIButton *)sender {
    NSInteger idx = [sender.accessibilityValue integerValue];
    NSArray *list = [self activeTrackList];
    if (idx < 0 || idx >= (NSInteger)list.count) return;
    NSDictionary *tr = list[idx];
    NSString *tt = [tr[@"title"] isKindOfClass:[NSString class]] ? tr[@"title"] : @"";
    NSString *ar = [tr[@"artist"] isKindOfClass:[NSString class]] ? tr[@"artist"] : @"";
    NSString *vid = [tr[@"videoId"] isKindOfClass:[NSString class]] ? tr[@"videoId"] : @"";
    NSString *thumb = [tr[@"thumbnail"] isKindOfClass:[NSString class]] ? tr[@"thumbnail"] : @"";
    double dur = [tr[@"duration"] isKindOfClass:[NSNumber class]] ? [tr[@"duration"] doubleValue] : 0;
    BOOL nowFav = TRDToggleFavoriteTrack(tt, ar, vid, thumb, dur);
    [self reloadAllData];
    if ([self.delegate respondsToSelector:@selector(musicDeckDidToggleFavorite:title:)]) {
        [self.delegate musicDeckDidToggleFavorite:nowFav title:tt];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSArray *list = [self activeTrackList];
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)list.count) return;
    NSDictionary *tr = list[indexPath.row];
    NSString *title = [tr[@"title"] isKindOfClass:[NSString class]] ? tr[@"title"] : @"";
    NSString *artist = [tr[@"artist"] isKindOfClass:[NSString class]] ? tr[@"artist"] : @"";
    if (self.selectedTab == 0) {
        if ([self.delegate respondsToSelector:@selector(musicDeckJumpToQueueIndex:title:)]) {
            [self.delegate musicDeckJumpToQueueIndex:indexPath.row title:title];
        }
        [self dismiss];
    } else if (self.selectedTab == 1 && self.favTracks.count > 0) {
        NSMutableArray *items = [NSMutableArray array];
        for (NSDictionary *ft in self.favTracks) {
            if (![ft isKindOfClass:[NSDictionary class]]) continue;
            NSString *ftTitle = [ft[@"title"] isKindOfClass:[NSString class]] ? ft[@"title"] : @"";
            NSString *ftArtist = [ft[@"artist"] isKindOfClass:[NSString class]] ? ft[@"artist"] : @"";
            NSString *ftVid = [ft[@"videoId"] isKindOfClass:[NSString class]] ? ft[@"videoId"] : @"";
            BOOL badA = (!ftArtist.length || [ftArtist isEqualToString:@"NOW PLAYING"] || [ftArtist isEqualToString:@"audioNINJA"] || [ftArtist isEqualToString:@"YouTube / audioNINJA"]);
            NSString *qStr = badA ? ftTitle : [NSString stringWithFormat:@"%@ %@", ftTitle, ftArtist];
            if (ftVid.length == 11 && ftTitle.length > 0) [items addObject:[NSString stringWithFormat:@"%@::%@", ftVid, qStr]];
            else if (qStr.length > 0) [items addObject:qStr];
        }
        if (items.count > 0 && [self.delegate respondsToSelector:@selector(musicDeckPlayFavoriteQueueAtIndex:items:displayTitle:)]) {
            [self.delegate musicDeckPlayFavoriteQueueAtIndex:indexPath.row items:items displayTitle:title];
        } else if ([self.delegate respondsToSelector:@selector(musicDeckPlayQuery:displayTitle:)]) {
            [self.delegate musicDeckPlayQuery:title displayTitle:title];
        }
        [self dismiss];
    } else if (self.selectedTab == 2 && self.offlineTracks.count > 0) {
        if ([self.delegate respondsToSelector:@selector(musicDeckPlayOfflineAtIndex:title:)]) {
            [self.delegate musicDeckPlayOfflineAtIndex:indexPath.row title:title];
        }
        [self dismiss];
    } else {
        BOOL badArtist = (!artist.length || [artist isEqualToString:@"NOW PLAYING"] || [artist isEqualToString:@"audioNINJA"] || [artist isEqualToString:@"YouTube / audioNINJA"]);
        NSString *q = badArtist ? title : [NSString stringWithFormat:@"%@ %@", title, artist];
        if ([self.delegate respondsToSelector:@selector(musicDeckPlayQuery:displayTitle:)]) {
            [self.delegate musicDeckPlayQuery:q displayTitle:title];
        }
        [self dismiss];
    }
}

@end
