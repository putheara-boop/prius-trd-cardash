#import <UIKit/UIKit.h>

@protocol TRDMusicDeckDelegate <NSObject>
- (void)musicDeckJumpToQueueIndex:(NSInteger)index title:(NSString *)title;
- (void)musicDeckPlayQuery:(NSString *)query displayTitle:(NSString *)displayTitle;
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
    if (list.count > 20) [list removeObjectsInRange:NSMakeRange(20, list.count - 20)];
    TRDSaveTrackStore(kTRDRecentTracksPath, list);
}

static inline UIImage *TRDQueueVectorIcon(CGFloat sz, UIColor *col) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(sz, sz), NO, 0.0);
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(c, col.CGColor);
    CGContextSetFillColorWithColor(c, col.CGColor);
    CGContextSetLineWidth(c, 1.8);
    CGContextSetLineCap(c, kCGLineCapRound);
    CGContextMoveToPoint(c, sz * 0.12, sz * 0.24); CGContextAddLineToPoint(c, sz * 0.86, sz * 0.24);
    CGContextMoveToPoint(c, sz * 0.12, sz * 0.50); CGContextAddLineToPoint(c, sz * 0.86, sz * 0.50);
    CGContextMoveToPoint(c, sz * 0.12, sz * 0.76); CGContextAddLineToPoint(c, sz * 0.54, sz * 0.76);
    CGContextStrokePath(c);
    CGContextMoveToPoint(c, sz * 0.66, sz * 0.64);
    CGContextAddLineToPoint(c, sz * 0.88, sz * 0.76);
    CGContextAddLineToPoint(c, sz * 0.66, sz * 0.88);
    CGContextClosePath(c);
    CGContextFillPath(c);
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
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
@property (nonatomic, strong) CAGradientLayer *cardGlow;
@property (nonatomic, strong) NSArray<UIButton *> *tabButtons;
@property (nonatomic, assign) NSInteger selectedTab; // 0=UP NEXT, 1=FAVORITES, 2=RECENT, 3=MOOD MIX
@property (nonatomic, strong) UITextField *searchField;
@property (nonatomic, strong) UIButton *searchGoBtn;
@property (nonatomic, strong) UIButton *voiceMicBtn;
@property (nonatomic, strong) UIImageView *leftArt;
@property (nonatomic, strong) UILabel *leftTitle;
@property (nonatomic, strong) UILabel *leftArtist;
@property (nonatomic, strong) UIButton *favBtn;
@property (nonatomic, strong) UILabel *lyricPrev;
@property (nonatomic, strong) UILabel *lyricCur;
@property (nonatomic, strong) UILabel *lyricNext;
@property (nonatomic, strong) UIButton *playPauseBtn;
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
        self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.66];
        self.thumbCache = [[NSCache alloc] init];
        self.thumbCache.countLimit = 40;
        self.glowColor = [UIColor colorWithRed:0.15 green:0.88 blue:1.0 alpha:1.0];
        self.moodPresets = @[
            @{@"icon":@"🌙", @"name":@"Night Drive", @"sub":@"เพลงขับรถกลางคืน ฟังสบาย", @"q":@"เพลงขับรถกลางคืน ฟังสบาย", @"c":@[ @(0.22), @(0.42), @(0.96) ]},
            @{@"icon":@"☕", @"name":@"Chill & Relax", @"sub":@"เพลงไทยฟังสบาย ชิล ๆ", @"q":@"เพลงไทย ฟังสบาย ชิลๆ", @"c":@[ @(0.12), @(0.76), @(0.72) ]},
            @{@"icon":@"🎸", @"name":@"90s Thai Hits", @"sub":@"รวมเพลงฮิตยุค 90 ตลอดกาล", @"q":@"เพลงฮิต ยุค 90", @"c":@[ @(0.92), @(0.48), @(0.18) ]},
            @{@"icon":@"🔥", @"name":@"High-Energy Rock", @"sub":@"เพลงร็อกมันส์ ๆ แก้ง่วง", @"q":@"เพลงร็อกไทย มันส์ๆ แก้ง่วง", @"c":@[ @(0.92), @(0.22), @(0.32) ]},
            @{@"icon":@"🌧️", @"name":@"Acoustic & Sad", @"sub":@"เพลงซึ้ง ๆ อะคูสติก", @"q":@"เพลงเศร้า ซึ้งๆ ฮิต", @"c":@[ @(0.46), @(0.38), @(0.88) ]},
            @{@"icon":@"🌍", @"name":@"Inter Driving", @"sub":@"Best English Driving Hits", @"q":@"best english driving songs hits", @"c":@[ @(0.18), @(0.68), @(0.98) ]},
            @{@"icon":@"🎷", @"name":@"Smooth Jazz Cafe", @"sub":@"แจ๊สเบา ๆ สไตล์รถหรู", @"q":@"smooth jazz cafe driving music", @"c":@[ @(0.84), @(0.64), @(0.22) ]},
            @{@"icon":@"🚗", @"name":@"Thai Pop Roadtrip", @"sub":@"เพลงป๊อปไทยร้องตามได้", @"q":@"เพลงป๊อปไทย ฮิต ขับรถ", @"c":@[ @(0.20), @(0.82), @(0.48) ]}
        ];

        UIView *bgTap = [[UIView alloc] initWithFrame:self.bounds];
        bgTap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [bgTap addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)]];
        [self addSubview:bgTap];

        CGFloat W = frame.size.width, H = frame.size.height;
        CGFloat cw = MIN(952.0, W - 44.0), ch = MIN(620.0, H - 64.0);
        self.card = [[UIView alloc] initWithFrame:CGRectMake((W - cw) * 0.5, (H - ch) * 0.5, cw, ch)];
        self.card.backgroundColor = [UIColor colorWithRed:0.045 green:0.060 blue:0.095 alpha:0.97];
        self.card.layer.cornerRadius = 24.0;
        self.card.layer.borderWidth = 1.25;
        self.card.layer.borderColor = [self.glowColor colorWithAlphaComponent:0.55].CGColor;
        self.card.clipsToBounds = YES;
        [self addSubview:self.card];

        self.cardGlow = [CAGradientLayer layer];
        self.cardGlow.frame = self.card.bounds;
        self.cardGlow.startPoint = CGPointMake(0.0, 0.0);
        self.cardGlow.endPoint = CGPointMake(0.85, 0.85);
        self.cardGlow.locations = @[@0.0, @0.42, @1.0];
        [self.card.layer insertSublayer:self.cardGlow atIndex:0];

        // Header Bar
        UILabel *brand = [[UILabel alloc] initWithFrame:CGRectMake(24, 16, 210, 28)];
        brand.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightHeavy];
        brand.textColor = [UIColor whiteColor];
        brand.text = @"🎵 PRO MUSIC DECK";
        [self.card addSubview:brand];

        NSArray *tabTitles = @[@"UP NEXT", @"❤️ FAVORITES", @"🕘 RECENT", @"🎧 MOOD MIX"];
        NSMutableArray *tbs = [NSMutableArray array];
        CGFloat tabX = 244.0;
        for (NSInteger i = 0; i < (NSInteger)tabTitles.count; i++) {
            UIButton *tb = [UIButton buttonWithType:UIButtonTypeCustom];
            CGFloat tw = (i == 0) ? 106.0 : ((i == 1) ? 132.0 : ((i == 2) ? 116.0 : 132.0));
            tb.frame = CGRectMake(tabX, 13, tw, 34);
            tb.tag = i;
            tb.layer.cornerRadius = 11.0;
            tb.layer.borderWidth = 0.9;
            tb.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
            [tb setTitle:tabTitles[i] forState:UIControlStateNormal];
            [tb addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.card addSubview:tb];
            [tbs addObject:tb];
            tabX += tw + 8.0;
        }
        self.tabButtons = tbs;

        UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        closeBtn.frame = CGRectMake(cw - 56, 12, 38, 36);
        closeBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        closeBtn.layer.cornerRadius = 11.0;
        closeBtn.layer.borderWidth = 0.85;
        closeBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
        [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
        [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:16.0];
        [closeBtn addTarget:self action:@selector(dismiss) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:closeBtn];

        UIView *hdrLine = [[UIView alloc] initWithFrame:CGRectMake(20, 58, cw - 40, 1)];
        hdrLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
        [self.card addSubview:hdrLine];

        // LEFT PANE (350pt): Artwork + Title/Artist + Fav + 3-Line Lyrics + Transport
        CGFloat leftW = 344.0;
        self.leftArt = [[UIImageView alloc] initWithFrame:CGRectMake(24 + (leftW - 216) * 0.5, 76, 216, 216)];
        self.leftArt.contentMode = UIViewContentModeScaleAspectFill;
        self.leftArt.clipsToBounds = YES;
        self.leftArt.layer.cornerRadius = 18.0;
        self.leftArt.layer.borderWidth = 1.4;
        self.leftArt.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
        [self.card addSubview:self.leftArt];

        self.leftTitle = [[UILabel alloc] initWithFrame:CGRectMake(24, 304, leftW - 96, 26)];
        self.leftTitle.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightHeavy];
        self.leftTitle.textColor = [UIColor whiteColor];
        [self.card addSubview:self.leftTitle];

        self.leftArtist = [[UILabel alloc] initWithFrame:CGRectMake(24, 331, leftW - 96, 20)];
        self.leftArtist.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        self.leftArtist.textColor = [UIColor colorWithWhite:0.74 alpha:1.0];
        [self.card addSubview:self.leftArtist];

        self.favBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        self.favBtn.frame = CGRectMake(24 + leftW - 88, 308, 88, 36);
        self.favBtn.layer.cornerRadius = 11.0;
        self.favBtn.layer.borderWidth = 0.9;
        self.favBtn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
        [self.favBtn addTarget:self action:@selector(favTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:self.favBtn];

        // 3-Line Apple Music Style Live Lyrics Box
        UIView *lyBox = [[UIView alloc] initWithFrame:CGRectMake(24, 366, leftW, 134)];
        lyBox.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
        lyBox.layer.cornerRadius = 14.0;
        lyBox.layer.borderWidth = 0.85;
        lyBox.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
        [self.card addSubview:lyBox];

        UILabel *lyHdr = [[UILabel alloc] initWithFrame:CGRectMake(14, 8, leftW - 28, 14)];
        lyHdr.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
        lyHdr.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
        lyHdr.text = @"🎤 LIVE LYRICS";
        [lyBox addSubview:lyHdr];

        self.lyricPrev = [[UILabel alloc] initWithFrame:CGRectMake(14, 28, leftW - 28, 22)];
        self.lyricPrev.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
        self.lyricPrev.textColor = [UIColor colorWithWhite:1.0 alpha:0.38];
        self.lyricPrev.textAlignment = NSTextAlignmentCenter;
        [lyBox addSubview:self.lyricPrev];

        self.lyricCur = [[UILabel alloc] initWithFrame:CGRectMake(12, 54, leftW - 24, 42)];
        self.lyricCur.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightHeavy];
        self.lyricCur.textColor = [UIColor whiteColor];
        self.lyricCur.textAlignment = NSTextAlignmentCenter;
        self.lyricCur.numberOfLines = 2;
        self.lyricCur.adjustsFontSizeToFitWidth = YES;
        self.lyricCur.minimumScaleFactor = 0.78;
        self.lyricCur.text = @"กำลังฟังเพลงบน audioNINJA";
        [lyBox addSubview:self.lyricCur];

        self.lyricNext = [[UILabel alloc] initWithFrame:CGRectMake(14, 100, leftW - 28, 22)];
        self.lyricNext.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
        self.lyricNext.textColor = [UIColor colorWithWhite:1.0 alpha:0.38];
        self.lyricNext.textAlignment = NSTextAlignmentCenter;
        [lyBox addSubview:self.lyricNext];

        // Transport Controls Row
        CGFloat trY = ch - 72.0;
        CGFloat trW = (leftW - 20.0) / 3.0;
        NSArray *trIcons = @[@"⏮", @"▶", @"⏭"];
        NSInteger trTags[3] = {20, 21, 22};
        for (int i = 0; i < 3; i++) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
            b.frame = CGRectMake(24 + i * (trW + 10.0), trY, trW, 48);
            b.tag = trTags[i];
            b.layer.cornerRadius = 13.0;
            b.layer.borderWidth = 0.9;
            b.titleLabel.font = [UIFont boldSystemFontOfSize:20.0];
            [b setTitle:trIcons[i] forState:UIControlStateNormal];
            [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            if (i == 1) {
                b.backgroundColor = [UIColor colorWithRed:0.0 green:0.74 blue:0.42 alpha:1.0];
                b.layer.borderColor = [UIColor colorWithRed:0.25 green:0.95 blue:0.55 alpha:0.85].CGColor;
                self.playPauseBtn = b;
            } else {
                b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
                b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
            }
            [b addTarget:self action:@selector(transportTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.card addSubview:b];
        }

        // Divider between Left & Right Panes
        UIView *vDiv = [[UIView alloc] initWithFrame:CGRectMake(24 + leftW + 18, 72, 1, ch - 92)];
        vDiv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        [self.card addSubview:vDiv];

        // RIGHT PANE: In-Deck Search Bar (Text + Voice Mic) + Scrollable Track Table + Mood Mix Grid
        CGFloat rx = 24 + leftW + 34;
        CGFloat rw = cw - rx - 22;

        CGFloat micW = 44.0, goW = 70.0, sGap = 8.0;
        self.searchField = [[UITextField alloc] initWithFrame:CGRectMake(rx, 70, rw - micW - goW - sGap * 2, 38)];
        self.searchField.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        self.searchField.textColor = [UIColor whiteColor];
        self.searchField.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
        self.searchField.layer.cornerRadius = 11.0;
        self.searchField.layer.borderWidth = 0.9;
        self.searchField.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
        self.searchField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 38)];
        self.searchField.leftViewMode = UITextFieldViewModeAlways;
        self.searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
        self.searchField.returnKeyType = UIReturnKeySearch;
        self.searchField.keyboardAppearance = UIKeyboardAppearanceDark;
        self.searchField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"🔍 พิมพ์ชื่อเพลง / ศิลปิน..." attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.56 alpha:1.0]}];
        self.searchField.delegate = self;
        [self.card addSubview:self.searchField];

        self.searchGoBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        self.searchGoBtn.frame = CGRectMake(CGRectGetMaxX(self.searchField.frame) + sGap, 70, goW, 38);
        self.searchGoBtn.layer.cornerRadius = 11.0;
        self.searchGoBtn.layer.borderWidth = 1.0;
        self.searchGoBtn.backgroundColor = [self.glowColor colorWithAlphaComponent:0.26];
        self.searchGoBtn.layer.borderColor = [self.glowColor colorWithAlphaComponent:0.75].CGColor;
        [self.searchGoBtn setTitle:@"🔍 เล่น" forState:UIControlStateNormal];
        [self.searchGoBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        self.searchGoBtn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightHeavy];
        [self.searchGoBtn addTarget:self action:@selector(searchGoTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:self.searchGoBtn];

        self.voiceMicBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        self.voiceMicBtn.frame = CGRectMake(CGRectGetMaxX(self.searchGoBtn.frame) + sGap, 70, micW, 38);
        self.voiceMicBtn.layer.cornerRadius = 11.0;
        self.voiceMicBtn.layer.borderWidth = 1.0;
        self.voiceMicBtn.backgroundColor = [UIColor colorWithRed:0.0 green:0.72 blue:0.46 alpha:0.28];
        self.voiceMicBtn.layer.borderColor = [UIColor colorWithRed:0.20 green:0.95 blue:0.60 alpha:0.80].CGColor;
        [self.voiceMicBtn setTitle:@"🎙️" forState:UIControlStateNormal];
        self.voiceMicBtn.titleLabel.font = [UIFont systemFontOfSize:18.0];
        [self.voiceMicBtn addTarget:self action:@selector(voiceMicTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.card addSubview:self.voiceMicBtn];

        CGFloat listY = 116.0;
        CGFloat rh = ch - listY - 18.0;

        self.tableView = [[UITableView alloc] initWithFrame:CGRectMake(rx, listY, rw, rh) style:UITableViewStylePlain];
        self.tableView.backgroundColor = [UIColor clearColor];
        self.tableView.separatorColor = [UIColor colorWithWhite:1.0 alpha:0.07];
        self.tableView.separatorInset = UIEdgeInsetsMake(0, 62, 0, 12);
        self.tableView.rowHeight = 64.0;
        self.tableView.dataSource = self;
        self.tableView.delegate = self;
        self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
        [self.card addSubview:self.tableView];

        self.emptyHint = [[UILabel alloc] initWithFrame:self.tableView.frame];
        self.emptyHint.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
        self.emptyHint.textColor = [UIColor colorWithWhite:0.62 alpha:1.0];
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
    CGFloat bh = 104.0;
    for (NSInteger i = 0; i < (NSInteger)self.moodPresets.count; i++) {
        NSDictionary *m = self.moodPresets[i];
        NSInteger col = i % 2, row = i / 2;
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(col * (bw + gap), row * (bh + gap), bw, bh);
        btn.tag = i;
        btn.layer.cornerRadius = 16.0;
        btn.layer.borderWidth = 1.0;
        NSArray *c = m[@"c"];
        UIColor *accent = [UIColor colorWithRed:[c[0] doubleValue] green:[c[1] doubleValue] blue:[c[2] doubleValue] alpha:1.0];
        btn.backgroundColor = [accent colorWithAlphaComponent:0.18];
        btn.layer.borderColor = [accent colorWithAlphaComponent:0.55].CGColor;
        [btn addTarget:self action:@selector(moodTapped:) forControlEvents:UIControlEventTouchUpInside];

        UILabel *ic = [[UILabel alloc] initWithFrame:CGRectMake(14, 14, 38, 38)];
        ic.font = [UIFont systemFontOfSize:28.0];
        ic.text = m[@"icon"];
        ic.userInteractionEnabled = NO;
        [btn addSubview:ic];

        UILabel *nm = [[UILabel alloc] initWithFrame:CGRectMake(56, 18, bw - 68, 24)];
        nm.font = [UIFont systemFontOfSize:16.5 weight:UIFontWeightHeavy];
        nm.textColor = [UIColor whiteColor];
        nm.text = m[@"name"];
        nm.userInteractionEnabled = NO;
        [btn addSubview:nm];

        UILabel *sb = [[UILabel alloc] initWithFrame:CGRectMake(14, 58, bw - 28, 34)];
        sb.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
        sb.textColor = [UIColor colorWithWhite:0.84 alpha:1.0];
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
    self.recentTracks = TRDLoadTrackStore(kTRDRecentTracksPath);
    [self refreshTabStyling];
    [self refreshFavoriteButton];
    [self.tableView reloadData];
}

- (void)refreshTabStyling {
    UIColor *g = self.glowColor ?: [UIColor colorWithRed:0.15 green:0.88 blue:1.0 alpha:1.0];
    for (UIButton *tb in self.tabButtons) {
        BOOL active = (tb.tag == self.selectedTab);
        if (tb.tag == 1) {
            [tb setTitle:(self.favTracks.count > 0 ? [NSString stringWithFormat:@"❤️ FAV (%lu)", (unsigned long)self.favTracks.count] : @"❤️ FAVORITES") forState:UIControlStateNormal];
        }
        tb.backgroundColor = active ? [g colorWithAlphaComponent:0.26] : [UIColor colorWithWhite:1.0 alpha:0.06];
        tb.layer.borderColor = (active ? [g colorWithAlphaComponent:0.82] : [UIColor colorWithWhite:1.0 alpha:0.14]).CGColor;
        [tb setTitleColor:(active ? [UIColor whiteColor] : [UIColor colorWithWhite:0.70 alpha:1.0]) forState:UIControlStateNormal];
    }
    BOOL isMood = (self.selectedTab == 3);
    self.moodGrid.hidden = !isMood;
    self.tableView.hidden = isMood;
    if (!isMood) {
        NSArray *list = [self activeTrackList];
        self.emptyHint.hidden = (list.count > 0);
        if (self.selectedTab == 0) self.emptyHint.text = @"ยังไม่มีคิวเพลงในขณะนี้\nลองสั่งค้นหาเพลงผ่านไมค์หรือเลือกแท็บ 🎧 MOOD MIX ครับ";
        else if (self.selectedTab == 1) self.emptyHint.text = @"ยังไม่มีเพลงโปรด\nกดปุ่ม ♡ SAVE ด้านซ้ายเพื่อเก็บเพลงที่ชอบได้เลยครับ";
        else self.emptyHint.text = @"ยังไม่มีประวัติเพลงที่เพิ่งฟัง\nเมื่อเริ่มเล่นเพลง ระบบจะบันทึกให้อัตโนมัติครับ";
    } else {
        self.emptyHint.hidden = YES;
    }
}

- (void)refreshFavoriteButton {
    BOOL fav = TRDIsTrackFavorited(self.currentTitle);
    [self.favBtn setTitle:(fav ? @"❤️ SAVED" : @"♡ SAVE") forState:UIControlStateNormal];
    self.favBtn.backgroundColor = fav ? [UIColor colorWithRed:0.88 green:0.16 blue:0.32 alpha:0.32] : [UIColor colorWithWhite:1.0 alpha:0.08];
    self.favBtn.layer.borderColor = (fav ? [UIColor colorWithRed:1.0 green:0.32 blue:0.46 alpha:0.85] : [UIColor colorWithWhite:1.0 alpha:0.18]).CGColor;
    [self.favBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
}

- (void)applyGlow:(UIColor *)glow {
    self.glowColor = glow ?: [UIColor colorWithRed:0.15 green:0.88 blue:1.0 alpha:1.0];
    self.card.layer.borderColor = [self.glowColor colorWithAlphaComponent:0.55].CGColor;
    self.leftArt.layer.borderColor = [self.glowColor colorWithAlphaComponent:0.80].CGColor;
    self.cardGlow.colors = @[
        (id)[self.glowColor colorWithAlphaComponent:0.24].CGColor,
        (id)[self.glowColor colorWithAlphaComponent:0.06].CGColor,
        (id)[UIColor clearColor].CGColor
    ];
    if (self.searchGoBtn) {
        self.searchGoBtn.backgroundColor = [self.glowColor colorWithAlphaComponent:0.26];
        self.searchGoBtn.layer.borderColor = [self.glowColor colorWithAlphaComponent:0.78].CGColor;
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
    self.card.transform = CGAffineTransformMakeTranslation(0, 48.0);
    self.layer.zPosition = 99995.0;
    [hostView addSubview:self];
    [hostView bringSubviewToFront:self];
    [UIView animateWithDuration:0.30 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.4 options:UIViewAnimationOptionAllowUserInteraction animations:^{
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
    if (art) self.leftArt.image = art;
    [self.playPauseBtn setTitle:(playing ? @"❚❚" : @"▶") forState:UIControlStateNormal];
    [self applyGlow:glow];
    [self refreshFavoriteButton];
}

- (void)updateLyricsLines:(NSArray<NSDictionary *> *)lines atTime:(double)elapsed {
    if (!lines.count) {
        self.lyricPrev.text = @"";
        self.lyricCur.text = @"กำลังเล่นเพลงจาก audioNINJA";
        self.lyricNext.text = @"";
        return;
    }
    double t = elapsed + 0.35;
    NSInteger activeIdx = -1;
    for (NSInteger i = 0; i < (NSInteger)lines.count; i++) {
        if ([lines[i][@"t"] doubleValue] <= t) activeIdx = i;
        else break;
    }
    if (activeIdx < 0) activeIdx = 0;
    self.lyricPrev.text = (activeIdx > 0) ? (lines[activeIdx - 1][@"text"] ?: @"") : @"";
    self.lyricCur.text = lines[activeIdx][@"text"] ?: @"";
    self.lyricNext.text = (activeIdx + 1 < (NSInteger)lines.count) ? (lines[activeIdx + 1][@"text"] ?: @"") : @"";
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
        [self.delegate musicDeckPlayQuery:m[@"q"] displayTitle:[NSString stringWithFormat:@"%@ %@", m[@"icon"], m[@"name"]]];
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
}

- (void)dismiss {
    [self.searchField resignFirstResponder];
    [UIView animateWithDuration:0.22 animations:^{
        self.alpha = 0.0;
        self.card.transform = CGAffineTransformMakeTranslation(0, 36.0);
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
    if (self.selectedTab == 2) return self.recentTracks;
    return @[];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self activeTrackList].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cid = @"TRDDeckCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
        cell.backgroundColor = [UIColor clearColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        UIView *hl = [[UIView alloc] initWithFrame:CGRectMake(2, 4, tableView.bounds.size.width - 4, 56)];
        hl.tag = 99100;
        hl.layer.cornerRadius = 12.0;
        hl.layer.borderWidth = 0.9;
        [cell.contentView addSubview:hl];

        UILabel *num = [[UILabel alloc] initWithFrame:CGRectMake(8, 18, 28, 28)];
        num.tag = 99101;
        num.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightBold];
        num.textAlignment = NSTextAlignmentCenter;
        [cell.contentView addSubview:num];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake(40, 10, 44, 44)];
        iv.tag = 99102;
        iv.contentMode = UIViewContentModeScaleAspectFill;
        iv.clipsToBounds = YES;
        iv.layer.cornerRadius = 9.0;
        iv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        [cell.contentView addSubview:iv];

        UILabel *tt = [[UILabel alloc] initWithFrame:CGRectMake(96, 11, tableView.bounds.size.width - 196, 22)];
        tt.tag = 99103;
        tt.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightBold];
        [cell.contentView addSubview:tt];

        UILabel *ar = [[UILabel alloc] initWithFrame:CGRectMake(96, 35, tableView.bounds.size.width - 196, 18)];
        ar.tag = 99104;
        ar.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
        ar.textColor = [UIColor colorWithWhite:0.65 alpha:1.0];
        [cell.contentView addSubview:ar];

        UILabel *du = [[UILabel alloc] initWithFrame:CGRectMake(tableView.bounds.size.width - 96, 20, 46, 24)];
        du.tag = 99105;
        du.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightSemibold];
        du.textColor = [UIColor colorWithWhite:0.68 alpha:1.0];
        du.textAlignment = NSTextAlignmentRight;
        [cell.contentView addSubview:du];

        UIButton *rowFav = [UIButton buttonWithType:UIButtonTypeCustom];
        rowFav.tag = 99106;
        rowFav.frame = CGRectMake(tableView.bounds.size.width - 44, 14, 36, 36);
        rowFav.layer.cornerRadius = 10.0;
        rowFav.layer.borderWidth = 0.85;
        rowFav.titleLabel.font = [UIFont boldSystemFontOfSize:16.0];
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
    UILabel *num = (UILabel *)[cell.contentView viewWithTag:99101];
    UIImageView *iv = (UIImageView *)[cell.contentView viewWithTag:99102];
    UILabel *tt = (UILabel *)[cell.contentView viewWithTag:99103];
    UILabel *ar = (UILabel *)[cell.contentView viewWithTag:99104];
    UILabel *du = (UILabel *)[cell.contentView viewWithTag:99105];
    UIButton *rowFav = (UIButton *)[cell.contentView viewWithTag:99106];
    rowFav.accessibilityValue = [NSString stringWithFormat:@"%ld", (long)indexPath.row];
    [rowFav setTitle:(isFavRow ? @"❤️" : @"♡") forState:UIControlStateNormal];
    rowFav.backgroundColor = isFavRow ? [UIColor colorWithRed:0.88 green:0.16 blue:0.32 alpha:0.28] : [UIColor colorWithWhite:1.0 alpha:0.06];
    rowFav.layer.borderColor = (isFavRow ? [UIColor colorWithRed:1.0 green:0.32 blue:0.46 alpha:0.85] : [UIColor colorWithWhite:1.0 alpha:0.15]).CGColor;
    [rowFav setTitleColor:(isFavRow ? [UIColor whiteColor] : [UIColor colorWithWhite:0.70 alpha:1.0]) forState:UIControlStateNormal];

    UIColor *g = self.glowColor ?: [UIColor colorWithRed:0.15 green:0.88 blue:1.0 alpha:1.0];
    hl.backgroundColor = isCurrent ? [g colorWithAlphaComponent:0.18] : [UIColor clearColor];
    hl.layer.borderColor = (isCurrent ? [g colorWithAlphaComponent:0.62] : [UIColor clearColor]).CGColor;
    num.text = isCurrent ? @"▶" : [NSString stringWithFormat:@"%02ld", (long)(indexPath.row + 1)];
    num.textColor = isCurrent ? g : [UIColor colorWithWhite:0.55 alpha:1.0];
    tt.text = title;
    tt.textColor = isCurrent ? g : [UIColor whiteColor];
    ar.text = artist.length ? artist : @"audioNINJA";
    du.text = TRDDeckFormatDuration(dur);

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
